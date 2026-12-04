metadata description = 'One-time setup, run by bootstrap.ps1: the resource group and the identity that GitHub Actions deploys as.'

targetScope = 'subscription'

@description('Name of the resource group that holds everything.')
param resourceGroupName string = 'rg-portfolio-signals'

@description('Region of the resource group and the deployment identity. main.bicep deploys to the resource group\'s region.')
param location string = deployment().location

@description('Subject of the GitHub Actions token that may sign in, e.g. repo:owner/name:environment:production.')
param githubSubject string

resource rg 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: resourceGroupName
  location: location
}

module deployIdentity 'modules/deploy-identity.bicep' = {
  name: 'deployIdentity'
  scope: rg
  params: {
    location: location
    githubSubject: githubSubject
  }
}

@description('AZURE_CLIENT_ID for GitHub Actions.')
output clientId string = deployIdentity.outputs.clientId

@description('AZURE_TENANT_ID for GitHub Actions.')
output tenantId string = tenant().tenantId

@description('AZURE_SUBSCRIPTION_ID for GitHub Actions.')
output subscriptionId string = subscription().subscriptionId
