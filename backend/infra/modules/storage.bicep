metadata description = 'Storage account for the Functions host, its deployment packages and the sync-requests queue. Entra ID only, no keys.'

@description('Region of the account.')
param location string

@description('Name of the account.')
param name string

@description('Blob container that holds the Functions deployment packages.')
param deploymentContainerName string

@description('Queue that carries sync requests from the API and the timer to the queue trigger.')
param queueName string

resource account 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: name
  location: location
  kind: 'StorageV2'
  sku: {
    name: 'Standard_LRS'
  }
  properties: {
    accessTier: 'Hot'
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    defaultToOAuthAuthentication: true
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
  }

  resource blobService 'blobServices' = {
    name: 'default'

    resource deploymentContainer 'containers' = {
      name: deploymentContainerName
    }
  }

  // The queue trigger creates the poison queue (sync-requests-poison) itself.
  resource queueService 'queueServices' = {
    name: 'default'

    resource queue 'queues' = {
      name: queueName
    }
  }
}
