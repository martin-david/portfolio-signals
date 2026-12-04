metadata description = 'Functions app on the Flex Consumption plan: the timer that queues due syncs and the queue trigger that runs them.'

@description('Region of the plan and the app.')
param location string

@description('Name of the function app.')
param name string

@description('Name of the Flex Consumption plan.')
param planName string

@description('Resource ID of the app\'s user-assigned identity.')
param identityId string

@description('Client ID of the app\'s identity.')
param identityClientId string

@description('Principal ID of the app\'s identity.')
param identityPrincipalId string

@description('Storage account for the host, the deployment packages and the sync queue.')
param storageAccountName string

@description('Blob container that holds the deployment packages.')
param deploymentContainerName string

@description('Application Insights resource that receives the telemetry.')
param appInsightsName string

@description('Cosmos DB account endpoint.')
param cosmosEndpoint string

@description('Key Vault URI.')
param keyVaultUri string

@description('Queue that carries sync requests.')
param syncQueueName string

@description('NCRONTAB schedule of the timer that queues due syncs.')
param syncSchedule string

@description('Memory per instance in MB.')
param instanceMemoryMB int

@description('Most instances at once.')
param maximumInstanceCount int

// Storage Blob Data Owner: host storage (AzureWebJobsStorage) and the deployment container.
var blobDataOwnerRoleId = 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b'

// Storage Queue Data Contributor: the queue trigger, its poison queue and the timer's enqueue.
var queueDataContributorRoleId = '974c5e8b-45b9-4653-ba55-5f855dd0fb88'

resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' existing = {
  name: storageAccountName
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: appInsightsName
}

resource blobDataOwner 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: storage
  name: guid(storage.id, identityId, blobDataOwnerRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', blobDataOwnerRoleId)
    principalId: identityPrincipalId
    principalType: 'ServicePrincipal'
  }
}

resource queueDataContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: storage
  name: guid(storage.id, identityId, queueDataContributorRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', queueDataContributorRoleId)
    principalId: identityPrincipalId
    principalType: 'ServicePrincipal'
  }
}

resource plan 'Microsoft.Web/serverfarms@2024-04-01' = {
  name: planName
  location: location
  kind: 'functionapp'
  sku: {
    name: 'FC1'
    tier: 'FlexConsumption'
  }
  properties: {
    reserved: true
  }
}

// functionAppConfig replaces FUNCTIONS_WORKER_RUNTIME, FUNCTIONS_EXTENSION_VERSION, WEBSITE_RUN_FROM_PACKAGE and the
// content share settings; Flex Consumption rejects them, so they are not set.
resource site 'Microsoft.Web/sites@2024-04-01' = {
  name: name
  location: location
  kind: 'functionapp,linux'
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${identityId}': {}
    }
  }
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    functionAppConfig: {
      deployment: {
        storage: {
          type: 'blobContainer'
          value: '${storage.properties.primaryEndpoints.blob}${deploymentContainerName}'
          authentication: {
            type: 'UserAssignedIdentity'
            userAssignedIdentityResourceId: identityId
          }
        }
      }
      scaleAndConcurrency: {
        instanceMemoryMB: instanceMemoryMB
        maximumInstanceCount: maximumInstanceCount
      }
      runtime: {
        name: 'dotnet-isolated'
        version: '10.0'
      }
    }
    siteConfig: {
      minTlsVersion: '1.2'
      appSettings: [
        // Host storage through the identity.
        {
          name: 'AzureWebJobsStorage__blobServiceUri'
          value: storage.properties.primaryEndpoints.blob
        }
        {
          name: 'AzureWebJobsStorage__credential'
          value: 'managedidentity'
        }
        {
          name: 'AzureWebJobsStorage__clientId'
          value: identityClientId
        }
        // The queue trigger's connection (Connection = "SyncQueueStorage").
        {
          name: 'SyncQueueStorage__queueServiceUri'
          value: storage.properties.primaryEndpoints.queue
        }
        {
          name: 'SyncQueueStorage__credential'
          value: 'managedidentity'
        }
        {
          name: 'SyncQueueStorage__clientId'
          value: identityClientId
        }
        // Application settings. The Functions app has no appsettings.json, so every value it needs is here.
        {
          name: 'SyncQueue__ServiceUri'
          value: storage.properties.primaryEndpoints.queue
        }
        {
          name: 'SyncQueue__QueueName'
          value: syncQueueName
        }
        {
          name: 'SyncScheduler__Schedule'
          value: syncSchedule
        }
        {
          name: 'Cosmos__Endpoint'
          value: cosmosEndpoint
        }
        {
          name: 'CredentialStore__KeyVaultUri'
          value: keyVaultUri
        }
        // Tells DefaultAzureCredential which user-assigned identity to use.
        {
          name: 'AZURE_CLIENT_ID'
          value: identityClientId
        }
        {
          name: 'APPLICATIONINSIGHTS_CONNECTION_STRING'
          value: appInsights.properties.ConnectionString
        }
      ]
    }
  }
  dependsOn: [
    blobDataOwner
    queueDataContributor
  ]

  // Deployments sign in with Entra ID; publishing user names and passwords are off. Flex Consumption has no FTP, so
  // there is no ftp policy to set.
  resource scmPublishing 'basicPublishingCredentialsPolicies' = {
    name: 'scm'
    properties: {
      allow: false
    }
  }
}
