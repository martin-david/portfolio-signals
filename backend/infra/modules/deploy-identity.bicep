metadata description = 'The identity that GitHub Actions deploys as (OpenID Connect, no stored secrets) and its roles on the resource group.'

@description('Region of the identity.')
param location string

@description('Subject of the GitHub Actions token that may sign in as the identity, e.g. repo:owner/name:environment:production.')
param githubSubject string

// Contributor: creates and updates every resource in main.bicep, and deploys the code.
var contributorRoleId = 'b24988ac-6180-42a0-ab88-20f7382dd24c'

// Role Based Access Control Administrator, limited by the condition below.
var rbacAdministratorRoleId = 'f58310d9-a9f6-439a-9e8d-f62e7b41a168'

// The Azure roles main.bicep gives the apps' identities. The deployment identity can assign and remove only these.
// Cosmos DB data roles are not Azure roles; Contributor covers them.
var assignableRoleIds = [
  'b86a8fe4-44ce-4948-aee5-eccb2c155cd7' // Key Vault Secrets Officer
  '4633458b-17de-408a-b874-0445c86b69e6' // Key Vault Secrets User
  'b7e6dc6d-f1e8-4753-8033-0f276bb0955b' // Storage Blob Data Owner
  '974c5e8b-45b9-4653-ba55-5f855dd0fb88' // Storage Queue Data Contributor
]

var assignableRoleIdSet = '{${join(assignableRoleIds, ', ')}}'

var roleAssignmentCondition = '((!(ActionMatches{\'Microsoft.Authorization/roleAssignments/write\'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals ${assignableRoleIdSet})) AND ((!(ActionMatches{\'Microsoft.Authorization/roleAssignments/delete\'})) OR (@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals ${assignableRoleIdSet}))'

resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-github-deploy'
  location: location

  resource githubCredential 'federatedIdentityCredentials' = {
    name: 'github-production'
    properties: {
      issuer: 'https://token.actions.githubusercontent.com'
      subject: githubSubject
      audiences: [
        'api://AzureADTokenExchange'
      ]
    }
  }
}

resource contributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, identity.id, contributorRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', contributorRoleId)
    principalId: identity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

resource rbacAdministrator 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, identity.id, rbacAdministratorRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', rbacAdministratorRoleId)
    principalId: identity.properties.principalId
    principalType: 'ServicePrincipal'
    description: 'Lets GitHub Actions assign and remove only the data roles that main.bicep gives the apps.'
    condition: roleAssignmentCondition
    conditionVersion: '2.0'
  }
}

@description('Client ID of the identity (AZURE_CLIENT_ID).')
output clientId string = identity.properties.clientId
