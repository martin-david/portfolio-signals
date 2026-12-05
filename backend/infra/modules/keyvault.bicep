metadata description = 'Key Vault for the users\' provider credentials, with Azure RBAC: the API can write secrets, the Functions app can only read them.'

@description('Region of the vault.')
param location string

@description('Name of the vault.')
param name string

@description('Resource ID of the identity that saves, deletes and recovers credentials (the API). Names its role assignment.')
param writerIdentityId string

@description('Principal ID of the identity that saves, deletes and recovers credentials.')
param writerPrincipalId string

@description('Resource ID of the identity that only reads credentials (the Functions app). Names its role assignment.')
param readerIdentityId string

@description('Principal ID of the identity that only reads credentials.')
param readerPrincipalId string

// Key Vault Secrets Officer
var writerRoleId = 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7'

// Key Vault Secrets User
var readerRoleId = '4633458b-17de-408a-b874-0445c86b69e6'

// Purge protection stays off (the property is left out because false is rejected), so teardown can purge the vault.
resource vault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: name
  location: location
  properties: {
    tenantId: tenant().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 7
    accessPolicies: []
  }
}

resource writerRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: vault
  name: guid(vault.id, writerIdentityId, writerRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', writerRoleId)
    principalId: writerPrincipalId
    principalType: 'ServicePrincipal'
  }
}

resource readerRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: vault
  name: guid(vault.id, readerIdentityId, readerRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', readerRoleId)
    principalId: readerPrincipalId
    principalType: 'ServicePrincipal'
  }
}

@description('Vault URI for CredentialStore:KeyVaultUri.')
output uri string = vault.properties.vaultUri
