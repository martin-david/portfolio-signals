metadata description = 'Backend of Portfolio Signals in one resource group: the API on Container Apps, the sync worker on Flex Consumption Functions, Cosmos DB, Key Vault, Storage and monitoring.'

@description('Region of every resource except, optionally, Cosmos DB.')
param location string = resourceGroup().location

@description('Region of the Cosmos DB account, for when the main region has no Cosmos DB capacity. Changing it later means a new, empty account.')
param cosmosLocation string = location

@description('Use the subscription\'s one free-tier Cosmos DB account (1000 RU/s and 25 GB free). false creates a serverless account (pay per request). Cannot be changed once the account exists.')
param cosmosFreeTier bool = true

@description('Container image of the API. Container Apps pulls it without credentials, so it must be public.')
param apiImage string

@description('OpenID Connect issuer the API trusts (Authentication:Jwt:Authority). The API does not start without it.')
param jwtAuthority string

@description('Audience the API expects in bearer tokens (Authentication:Jwt:Audience). The API does not start without it.')
param jwtAudience string

@description('Comma-separated browser origins allowed to call the API (Cors:AllowedOrigins), e.g. the frontend\'s address. Empty allows none.')
param corsAllowedOrigins string = ''

@description('NCRONTAB schedule (with seconds) of the timer that queues due syncs.')
param syncSchedule string = '0 */15 * * * *'

@description('Memory per Functions instance in MB.')
@allowed([
  512
  2048
  4096
])
param functionsInstanceMemoryMB int = 2048

@description('Most Functions instances per function at once. Keeps a runaway queue from running up the bill.')
@minValue(1)
@maxValue(1000)
param functionsMaximumInstanceCount int = 1

@description('Daily Log Analytics ingestion cap in GB, -1 for none. The first 5 GB a month are free.')
param logAnalyticsDailyQuotaGb int = -1

// Globally unique names get a suffix that is stable for the resource group.
var suffix = uniqueString(resourceGroup().id)

var storageAccountName = 'stpsig${suffix}'
var keyVaultName = 'kv-psig-${suffix}'
var cosmosAccountName = 'cosmos-psig-${suffix}'
var functionAppName = 'func-psig-${suffix}'
var functionsPlanName = 'plan-psig-func'
var containerAppsEnvironmentName = 'cae-psig-${suffix}'
var apiAppName = 'ca-psig-api'
var logAnalyticsName = 'log-psig-${suffix}'
var appInsightsName = 'appi-psig-${suffix}'

// The application's default SyncQueue:QueueName.
var syncQueueName = 'sync-requests'
var deploymentContainerName = 'app-package'

var corsOrigins = filter(map(split(corsAllowedOrigins, ','), origin => trim(origin)), origin => !empty(origin))

// One identity per app, so each gets only the access it needs. They are declared here rather than in a module so
// that what-if can resolve their IDs.
resource apiIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-psig-api'
  location: location
}

resource functionsIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-psig-func'
  location: location
}

module monitoring 'modules/monitoring.bicep' = {
  name: 'monitoring'
  params: {
    location: location
    logAnalyticsName: logAnalyticsName
    appInsightsName: appInsightsName
    dailyQuotaGb: logAnalyticsDailyQuotaGb
  }
}

module storage 'modules/storage.bicep' = {
  name: 'storage'
  params: {
    location: location
    name: storageAccountName
    deploymentContainerName: deploymentContainerName
    queueName: syncQueueName
  }
}

module cosmos 'modules/cosmos.bicep' = {
  name: 'cosmos'
  params: {
    location: cosmosLocation
    name: cosmosAccountName
    freeTier: cosmosFreeTier
    apiIdentityId: apiIdentity.id
    apiPrincipalId: apiIdentity.properties.principalId
    functionsIdentityId: functionsIdentity.id
    functionsPrincipalId: functionsIdentity.properties.principalId
  }
}

module keyVault 'modules/keyvault.bicep' = {
  name: 'keyVault'
  params: {
    location: location
    name: keyVaultName
    writerIdentityId: apiIdentity.id
    writerPrincipalId: apiIdentity.properties.principalId
    readerIdentityId: functionsIdentity.id
    readerPrincipalId: functionsIdentity.properties.principalId
  }
}

module functionApp 'modules/functions.bicep' = {
  name: 'functionApp'
  params: {
    location: location
    name: functionAppName
    planName: functionsPlanName
    identityId: functionsIdentity.id
    identityClientId: functionsIdentity.properties.clientId
    identityPrincipalId: functionsIdentity.properties.principalId
    storageAccountName: storageAccountName
    deploymentContainerName: deploymentContainerName
    appInsightsName: appInsightsName
    cosmosEndpoint: cosmos.outputs.endpoint
    keyVaultUri: keyVault.outputs.uri
    syncQueueName: syncQueueName
    syncSchedule: syncSchedule
    instanceMemoryMB: functionsInstanceMemoryMB
    maximumInstanceCount: functionsMaximumInstanceCount
  }
  // The module looks these up by name.
  dependsOn: [
    monitoring
    storage
  ]
}

module api 'modules/containerapp.bicep' = {
  name: 'api'
  params: {
    location: location
    environmentName: containerAppsEnvironmentName
    name: apiAppName
    logAnalyticsName: logAnalyticsName
    appInsightsName: appInsightsName
    identityId: apiIdentity.id
    identityClientId: apiIdentity.properties.clientId
    identityPrincipalId: apiIdentity.properties.principalId
    image: apiImage
    jwtAuthority: jwtAuthority
    jwtAudience: jwtAudience
    corsOrigins: corsOrigins
    cosmosEndpoint: cosmos.outputs.endpoint
    keyVaultUri: keyVault.outputs.uri
    storageAccountName: storageAccountName
    syncQueueName: syncQueueName
  }
  // The module looks these up by name.
  dependsOn: [
    monitoring
    storage
  ]
}

@description('HTTPS address of the API.')
output apiUrl string = api.outputs.url

@description('Name of the function app, for the code deployment.')
output functionAppName string = functionAppName

@description('Name of the key vault.')
output keyVaultName string = keyVaultName
