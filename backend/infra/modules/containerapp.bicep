metadata description = 'Container Apps environment (Consumption profile only) and the API app, which scales to zero.'

@description('Region of the environment and the app.')
param location string

@description('Name of the Container Apps environment.')
param environmentName string

@description('Name of the container app.')
param name string

@description('Log Analytics workspace that receives the container logs.')
param logAnalyticsName string

@description('Application Insights resource that receives the telemetry.')
param appInsightsName string

@description('Resource ID of the app\'s user-assigned identity.')
param identityId string

@description('Client ID of the app\'s identity.')
param identityClientId string

@description('Principal ID of the app\'s identity.')
param identityPrincipalId string

@description('Container image of the API. It is pulled without credentials, so the package must be public.')
param image string

@description('OpenID Connect issuer the API trusts.')
param jwtAuthority string

@description('Audience the API expects in bearer tokens.')
param jwtAudience string

@description('Address of the web frontend, which is always allowed to call the API.')
param webOrigin string

@description('Other browser origins allowed to call the API.')
param corsOrigins string[]

@description('Custom hostname of the API, such as api.example.com, or empty for none. Its CNAME and asuid TXT records must exist before the deployment, which then binds it with a free managed certificate.')
param customDomainName string

@description('Cosmos DB account endpoint.')
param cosmosEndpoint string

@description('Key Vault URI.')
param keyVaultUri string

@description('Storage account that holds the sync queue.')
param storageAccountName string

@description('Queue that carries sync requests.')
param syncQueueName string

// Storage Queue Data Contributor. The API only sends, but it also creates the queue if it is missing, which Message Sender does not allow.
var queueDataContributorRoleId = '974c5e8b-45b9-4653-ba55-5f855dd0fb88'

// The default HTTP port of .NET 8 and later container images.
var port = 8080

// Index 0 is the web frontend's address.
var corsEnvironment = [
  for (origin, index) in corsOrigins: {
    name: 'Cors__AllowedOrigins__${index + 1}'
    value: origin
  }
]

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' existing = {
  name: logAnalyticsName
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: appInsightsName
}

resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' existing = {
  name: storageAccountName
}

resource queueService 'Microsoft.Storage/storageAccounts/queueServices@2023-05-01' existing = {
  parent: storage
  name: 'default'
}

resource queue 'Microsoft.Storage/storageAccounts/queueServices/queues@2023-05-01' existing = {
  parent: queueService
  name: syncQueueName
}

resource queueDataContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: queue
  name: guid(queue.id, identityId, queueDataContributorRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', queueDataContributorRoleId)
    principalId: identityPrincipalId
    principalType: 'ServicePrincipal'
  }
}

// A workload-profiles environment with only the Consumption profile has no fixed charge.
resource managedEnvironment 'Microsoft.App/managedEnvironments@2025-07-01' = {
  name: environmentName
  location: location
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: workspace.properties.customerId
        sharedKey: workspace.listKeys().primarySharedKey
      }
    }
    workloadProfiles: [
      {
        name: 'Consumption'
        workloadProfileType: 'Consumption'
      }
    ]
  }
}

// 2025-07-01 or later: the Auto binding type below needs it.
resource app 'Microsoft.App/containerApps@2025-07-01' = {
  name: name
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${identityId}': {}
    }
  }
  properties: {
    environmentId: managedEnvironment.id
    workloadProfileName: 'Consumption'
    configuration: {
      activeRevisionsMode: 'Single'
      // TLS ends here; plain HTTP requests are redirected to HTTPS.
      ingress: {
        external: true
        targetPort: port
        transport: 'auto'
        allowInsecure: false
        // Auto binds the hostname to the managed certificate below once that is issued, in the same deployment.
        customDomains: empty(customDomainName) ? [] : [
          {
            name: customDomainName
            bindingType: 'Auto'
          }
        ]
      }
      secrets: [
        {
          name: 'appinsights-connection-string'
          value: appInsights.properties.ConnectionString
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'api'
          image: image
          resources: {
            cpu: json('0.25')
            memory: '0.5Gi'
          }
          env: concat(
            [
              // Tells DefaultAzureCredential which user-assigned identity to use.
              {
                name: 'AZURE_CLIENT_ID'
                value: identityClientId
              }
              // The ingress forwards X-Forwarded-Proto, so the app sees HTTPS and does not redirect.
              {
                name: 'ASPNETCORE_FORWARDEDHEADERS_ENABLED'
                value: 'true'
              }
              {
                name: 'Authentication__Jwt__Authority'
                value: jwtAuthority
              }
              {
                name: 'Authentication__Jwt__Audience'
                value: jwtAudience
              }
              {
                name: 'Cosmos__Endpoint'
                value: cosmosEndpoint
              }
              {
                name: 'CredentialStore__KeyVaultUri'
                value: keyVaultUri
              }
              {
                name: 'SyncQueue__ServiceUri'
                value: storage.properties.primaryEndpoints.queue
              }
              {
                name: 'SyncQueue__QueueName'
                value: syncQueueName
              }
              {
                name: 'Cors__AllowedOrigins__0'
                value: webOrigin
              }
              {
                name: 'APPLICATIONINSIGHTS_CONNECTION_STRING'
                secretRef: 'appinsights-connection-string'
              }
            ],
            corsEnvironment
          )
          probes: [
            {
              type: 'Startup'
              httpGet: {
                path: '/health/live'
                port: port
              }
              initialDelaySeconds: 2
              periodSeconds: 3
              timeoutSeconds: 3
              failureThreshold: 10
            }
            {
              type: 'Liveness'
              httpGet: {
                path: '/health/live'
                port: port
              }
              periodSeconds: 30
              timeoutSeconds: 5
              failureThreshold: 3
            }
          ]
        }
      ]
      // Scales to zero when idle; the first request after that waits for a cold start of a few seconds.
      scale: {
        minReplicas: 0
        maxReplicas: 1
        rules: [
          {
            name: 'http'
            http: {
              metadata: {
                concurrentRequests: '10'
              }
            }
          }
        ]
      }
    }
  }
  dependsOn: [
    queueDataContributor
  ]
}

// Free. DigiCert issues it once the hostname's CNAME record points at the app, and it renews automatically.
resource managedCertificate 'Microsoft.App/managedEnvironments/managedCertificates@2025-07-01' = if (!empty(customDomainName)) {
  parent: managedEnvironment
  name: 'mc-${take(replace(customDomainName, '.', '-'), 40)}'
  location: location
  properties: {
    subjectName: customDomainName
    domainControlValidation: 'CNAME'
  }
  // The hostname must be on the app first.
  dependsOn: [
    app
  ]
}

@description('HTTPS address of the API on its Azure hostname, the target of the custom domain\'s CNAME record.')
output url string = 'https://${app.properties.configuration.ingress.fqdn}'

@description('Value of the asuid TXT record that proves ownership of the custom domain.')
output domainVerificationId string = app.properties.customDomainVerificationId
