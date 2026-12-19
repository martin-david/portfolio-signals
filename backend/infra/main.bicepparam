using './main.bicep'

// Every resource but the Static Web App goes to the resource group's region: West Europe, as created by bootstrap.ps1,
// unless it was run with -Location. If West Europe has no Cosmos DB capacity for a new account, add e.g.
// param cosmosLocation = 'germanywestcentral' (or 'northeurope') before the first deployment.

// Static Web Apps is offered only in westus2, centralus, eastus2, westeurope and eastasia, so the web app has its own
// region: STATIC_WEB_APP_LOCATION, which the deploy workflow sets from the production environment's variable
// (bootstrap.ps1 -StaticWebAppLocation). West Europe if it is empty, as it is while that variable doesn't exist.
var staticWebAppLocationSetting = readEnvironmentVariable('STATIC_WEB_APP_LOCATION', '')
param staticWebAppLocation = empty(staticWebAppLocationSetting) ? 'westeurope' : staticWebAppLocationSetting

// A subscription can have one free-tier Cosmos DB account. If it already has one, set false for a serverless account.
// Decide before the first deployment: neither can be changed on an existing account.
param cosmosFreeTier = true

// The deploy workflow sets these from the image it just pushed and the production environment's variables.
// The defaults only make local builds and what-if runs work.
param apiImage = readEnvironmentVariable('API_IMAGE', 'ghcr.io/martin-david/portfolio-signals-api:latest')
param jwtAuthority = readEnvironmentVariable('JWT_AUTHORITY', '')
param jwtAudience = readEnvironmentVariable('JWT_AUDIENCE', '')
param corsAllowedOrigins = readEnvironmentVariable('CORS_ALLOWED_ORIGINS', '')
param customDomain = readEnvironmentVariable('CUSTOM_DOMAIN', '')
// The workflow sets API_CUSTOM_DOMAIN to api.<CUSTOM_DOMAIN> once that hostname's DNS records exist, or once it is
// bound. Deploying without it removes the binding.
param apiCustomDomain = readEnvironmentVariable('API_CUSTOM_DOMAIN', '')
