metadata description = 'Cosmos DB for NoSQL: the account, the portfolio-signals database with its two containers, and data access for both apps. Entra ID only, no keys.'

@description('Region of the account. Changing it later means a new, empty account.')
param location string

@description('Name of the account.')
param name string

@description('Use the subscription\'s free-tier account (1000 RU/s and 25 GB free). false creates a serverless account instead. Neither can be changed once the account exists.')
param freeTier bool

@description('Resource ID of the API\'s identity. Names its role assignment, so the name is known before deployment.')
param apiIdentityId string

@description('Principal ID of the API\'s identity.')
param apiPrincipalId string

@description('Resource ID of the Functions app\'s identity. Names its role assignment.')
param functionsIdentityId string

@description('Principal ID of the Functions app\'s identity.')
param functionsPrincipalId string

// The application's defaults (Cosmos:DatabaseName, :AccountsContainer, :PortfolioContainer).
var databaseName = 'portfolio-signals'

// Cosmos DB Built-in Data Contributor, a data-plane role of the account (not an Azure RBAC role).
var dataContributorRoleId = '00000000-0000-0000-0000-000000000002'

resource dataContributorRole 'Microsoft.DocumentDB/databaseAccounts/sqlRoleDefinitions@2024-11-15' existing = {
  parent: account
  name: dataContributorRoleId
}

resource account 'Microsoft.DocumentDB/databaseAccounts@2024-11-15' = {
  name: name
  location: location
  kind: 'GlobalDocumentDB'
  properties: union(
    {
      databaseAccountOfferType: 'Standard'
      enableFreeTier: freeTier
      capabilities: freeTier
        ? []
        : [
            {
              name: 'EnableServerless'
            }
          ]
      consistencyPolicy: {
        defaultConsistencyLevel: 'Session'
      }
      locations: [
        {
          locationName: location
          failoverPriority: 0
          isZoneRedundant: false
        }
      ]
      disableLocalAuth: true
      disableKeyBasedMetadataWriteAccess: true
      minimalTlsVersion: 'Tls12'
    },
    // Never bill beyond the free 1000 RU/s. A serverless account has no provisioned throughput to cap.
    freeTier
      ? {
          capacity: {
            totalThroughputLimit: 1000
          }
        }
      : {}
  )
}

// The application does not create these in Azure (Cosmos:CreateIfNotExists is false, and data-plane roles cannot create them).
resource database 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases@2024-11-15' = {
  parent: account
  name: databaseName
  properties: {
    resource: {
      id: databaseName
    }
    // Shared by both containers.
    options: freeTier
      ? {
          throughput: 1000
        }
      : {}
  }
}

// Users and provider connections.
resource accountsContainer 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers@2024-11-15' = {
  parent: database
  name: 'accounts'
  properties: {
    resource: {
      id: 'accounts'
      partitionKey: {
        paths: [
          '/userId'
        ]
        kind: 'Hash'
        version: 2
      }
    }
  }
}

// Snapshots, signals and sync runs. TTL is on without a default, so the items that set a ttl expire.
resource portfolioContainer 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers@2024-11-15' = {
  parent: database
  name: 'portfolio'
  properties: {
    resource: {
      id: 'portfolio'
      partitionKey: {
        paths: [
          '/userId'
        ]
        kind: 'Hash'
        version: 2
      }
      defaultTtl: -1
    }
  }
}

// The account takes one role assignment write at a time, so these run after the containers and one after the other.
resource apiDataContributor 'Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments@2024-11-15' = {
  parent: account
  name: guid(account.id, databaseName, apiIdentityId, dataContributorRoleId)
  properties: {
    roleDefinitionId: dataContributorRole.id
    principalId: apiPrincipalId
    scope: '${account.id}/dbs/${database.name}'
  }
  dependsOn: [
    accountsContainer
    portfolioContainer
  ]
}

resource functionsDataContributor 'Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments@2024-11-15' = {
  parent: account
  name: guid(account.id, databaseName, functionsIdentityId, dataContributorRoleId)
  properties: {
    roleDefinitionId: dataContributorRole.id
    principalId: functionsPrincipalId
    scope: '${account.id}/dbs/${database.name}'
  }
  dependsOn: [
    apiDataContributor
  ]
}

@description('Account endpoint for Cosmos:Endpoint.')
output endpoint string = account.properties.documentEndpoint
