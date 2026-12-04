metadata description = 'Static Web App on the Free plan that serves the web build of the frontend.'

@description('Region of the app\'s metadata. The content itself is served from Azure\'s global edge network.')
param location string

@description('Name of the static web app.')
param name string

// Not linked to the repository: the frontend deploy workflow uploads the build with the app's deployment token.
resource staticWebApp 'Microsoft.Web/staticSites@2024-04-01' = {
  name: name
  location: location
  sku: {
    name: 'Free'
    tier: 'Free'
  }
  properties: {
    // Only develop deploys, so pull request previews are off.
    stagingEnvironmentPolicy: 'Disabled'
  }
}

@description('HTTPS address of the app.')
output url string = 'https://${staticWebApp.properties.defaultHostname}'
