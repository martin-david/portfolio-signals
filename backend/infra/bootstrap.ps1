#Requires -Version 7.4

<#
.SYNOPSIS
One-time setup that lets the backend and frontend deploy workflows sign in to Azure.

.DESCRIPTION
Run this once before the first deployment, from the repository root or anywhere else. It:

1. Registers the Azure resource providers the deployment uses.
2. Deploys bootstrap.bicep: the resource group and a user-assigned identity, with a federated credential that
   trusts GitHub Actions jobs in the repository's production environment. The identity gets Contributor and a
   Role Based Access Control Administrator assignment limited to the data roles main.bicep hands out.
3. Creates the production environment in GitHub and limits it to the develop branch.
4. Stores the Azure IDs as environment secrets and the deployment settings as environment variables.

Running it again is safe: it updates what already exists.

Needs the Azure CLI and the GitHub CLI, both signed in. The Azure account must be able to assign roles in the
subscription (Owner, or Contributor plus User Access Administrator). The GitHub account must be a repository admin.

.PARAMETER SubscriptionId
Azure subscription to deploy to.

.PARAMETER JwtAuthority
OpenID Connect issuer whose tokens the API accepts (Authentication:Jwt:Authority). The web app signs in there too.

.PARAMETER JwtAudience
Audience the API expects in bearer tokens (Authentication:Jwt:Audience).

.PARAMETER OidcClientId
Client ID of the web app's registration at the issuer: a public client that signs in with PKCE. The frontend deploy
workflow needs it; you can also set the OIDC_CLIENT_ID variable of the production environment later.

.PARAMETER OidcScopes
Scopes the web app requests, separated by spaces. Include the one that gets an access token for the API, for example
'openid profile email offline_access api://<api-client-id>/access_as_user' with Microsoft Entra. The frontend deploy
workflow needs it; you can also set the OIDC_SCOPES variable later.

.PARAMETER CorsAllowedOrigins
Comma-separated browser origins allowed to call the API besides the web app's own addresses (its Static Web App
address and, with -CustomDomain, https://<domain> and https://www.<domain>), which are always allowed. You can set the
CORS_ALLOWED_ORIGINS variable later.

.PARAMETER CustomDomain
Root domain the app is served on: the web app on it and on www.<domain>, the API on api.<domain>. The backend deploy
workflow lists the DNS records to add at the domain's DNS host. Stored as the CUSTOM_DOMAIN variable. The default
applies only while that variable doesn't exist, so a re-run without -CustomDomain keeps the current domain. Pass '' to
delete the variable.

.PARAMETER Repository
GitHub repository, as owner/name.

.PARAMETER ResourceGroup
Resource group to create. Everything is deployed into it.

.PARAMETER Location
Azure region of the resource group, and so of every resource except the Static Web App (-StaticWebAppLocation).

.PARAMETER StaticWebAppLocation
Azure region of the Static Web App, which serves the web app. Static Web Apps is offered only in westus2, centralus,
eastus2, westeurope and eastasia, so it doesn't follow -Location. Only the app's metadata is kept there; the content is
served from Azure's global edge network. Stored as the STATIC_WEB_APP_LOCATION variable. Choose it before the first
deployment: the app can't move once it exists.

.PARAMETER DeployOnPush
Also deploy on every push to develop that changes the backend or the frontend. Without it the deploy workflows run
only when started by hand.

.EXAMPLE
./backend/infra/bootstrap.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -JwtAuthority https://login.example.com/ -JwtAudience portfolio-signals-api -OidcClientId portfolio-signals-web -OidcScopes 'openid profile email offline_access portfolio-signals-api'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $SubscriptionId,

    [Parameter(Mandatory)]
    [string] $JwtAuthority,

    [Parameter(Mandatory)]
    [string] $JwtAudience,

    [string] $OidcClientId = '',

    [string] $OidcScopes = '',

    [string] $CorsAllowedOrigins = '',

    [ValidatePattern('^$|^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z0-9-]{2,63}$', ErrorMessage = '"{0}" is not a domain name such as portfolio-signals.com.')]
    [string] $CustomDomain = 'portfolio-signals.com',

    [string] $Repository = 'martin-david/portfolio-signals',

    [string] $ResourceGroup = 'rg-portfolio-signals',

    [string] $Location = 'westeurope',

    [ValidateSet('westus2', 'centralus', 'eastus2', 'westeurope', 'eastasia', ErrorMessage = 'Static Web Apps is not offered in "{0}". Use one of {1}.')]
    [string] $StaticWebAppLocation = 'westeurope',

    [switch] $DeployOnPush
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

# Both must match .github/workflows/backend-deploy.yml and frontend-deploy.yml.
$environmentName = 'production'
$deployBranch = 'develop'

Write-Host "Selecting subscription $SubscriptionId"
az account set --subscription $SubscriptionId

# The deployment identity can't register providers: that needs subscription-wide rights.
Write-Host 'Registering resource providers (the first time takes a few minutes)'
$providers = @(
    'Microsoft.App'
    'Microsoft.DocumentDB'
    'Microsoft.Insights'
    'Microsoft.KeyVault'
    'Microsoft.ManagedIdentity'
    'Microsoft.OperationalInsights'
    'Microsoft.Storage'
    'Microsoft.Web'
)
foreach ($provider in $providers) {
    az provider register --namespace $provider --wait --output none
}

# The federated credential must match the token's subject exactly, and the subject's format depends on the
# repository's OIDC settings: repo:owner/name by default, or with owner and repository IDs when immutable subjects
# are on.
Write-Host "Reading the OIDC subject format of $Repository"
$oidc = gh api "repos/$Repository/actions/oidc/customization/sub" | ConvertFrom-Json
if (-not $oidc.use_default) {
    throw "The repository uses a custom OIDC subject template ($($oidc.include_claim_keys -join ', ')). Change bootstrap.ps1 to build that subject."
}
$subjectPrefix = if ($oidc.sub_claim_prefix) { $oidc.sub_claim_prefix } else { "repo:$Repository" }
$githubSubject = "${subjectPrefix}:environment:$environmentName"
Write-Host "  $githubSubject"

Write-Host "Deploying bootstrap.bicep: resource group $ResourceGroup in $Location and the deployment identity"
$outputs = az deployment sub create `
    --name portfolio-signals-bootstrap `
    --location $Location `
    --template-file (Join-Path $PSScriptRoot 'bootstrap.bicep') `
    --parameters "resourceGroupName=$ResourceGroup" "githubSubject=$githubSubject" `
    --query properties.outputs `
    --output json | ConvertFrom-Json

Write-Host "Setting up the $environmentName environment, limited to $deployBranch"
# An environment that already deploys only from chosen branches is left as it is, so protection rules added since,
# such as required reviewers, stay untouched.
$environments = gh api "repos/$Repository/environments?per_page=100" | ConvertFrom-Json
$environment = $environments.environments | Where-Object name -EQ $environmentName
if (-not $environment.deployment_branch_policy.custom_branch_policies) {
    @{
        deployment_branch_policy = @{
            protected_branches     = $false
            custom_branch_policies = $true
        }
    } | ConvertTo-Json | gh api --method PUT "repos/$Repository/environments/$environmentName" --input - | Out-Null
}

$branchPolicies = gh api "repos/$Repository/environments/$environmentName/deployment-branch-policies" | ConvertFrom-Json
if (-not ($branchPolicies.branch_policies | Where-Object name -EQ $deployBranch)) {
    gh api --method POST "repos/$Repository/environments/$environmentName/deployment-branch-policies" `
        -f "name=$deployBranch" -f type=branch | Out-Null
}

Write-Host 'Storing the Azure IDs as environment secrets'
gh secret set AZURE_CLIENT_ID --repo $Repository --env $environmentName --body $outputs.clientId.value
gh secret set AZURE_TENANT_ID --repo $Repository --env $environmentName --body $outputs.tenantId.value
gh secret set AZURE_SUBSCRIPTION_ID --repo $Repository --env $environmentName --body $outputs.subscriptionId.value

Write-Host 'Storing the deployment settings as environment variables'
gh variable set AZURE_RESOURCE_GROUP --repo $Repository --env $environmentName --body $ResourceGroup
gh variable set STATIC_WEB_APP_LOCATION --repo $Repository --env $environmentName --body $StaticWebAppLocation
gh variable set JWT_AUTHORITY --repo $Repository --env $environmentName --body $JwtAuthority
gh variable set JWT_AUDIENCE --repo $Repository --env $environmentName --body $JwtAudience
if ($OidcClientId) {
    gh variable set OIDC_CLIENT_ID --repo $Repository --env $environmentName --body $OidcClientId
}
if ($OidcScopes) {
    gh variable set OIDC_SCOPES --repo $Repository --env $environmentName --body $OidcScopes
}
if ($CorsAllowedOrigins) {
    gh variable set CORS_ALLOWED_ORIGINS --repo $Repository --env $environmentName --body $CorsAllowedOrigins
}
# The default applies only while the variable doesn't exist, so a re-run keeps a domain changed since.
$domain = $CustomDomain.ToLowerInvariant()
$currentDomain = (gh variable list --repo $Repository --env $environmentName --json name,value | ConvertFrom-Json |
    Where-Object name -EQ 'CUSTOM_DOMAIN').value
if ($currentDomain -and -not $PSBoundParameters.ContainsKey('CustomDomain')) {
    $domain = $currentDomain
}
elseif ($domain) {
    gh variable set CUSTOM_DOMAIN --repo $Repository --env $environmentName --body $domain
}
elseif ($currentDomain) {
    gh variable delete CUSTOM_DOMAIN --repo $Repository --env $environmentName
}

# Read by the first job of each deploy workflow, which has no environment, so it is a repository variable.
if ($DeployOnPush) {
    gh variable set DEPLOY_ON_PUSH --repo $Repository --body true
}

Write-Host ''
Write-Host 'Done. Next steps:'
Write-Host "  1. Deploy the backend: gh workflow run backend-deploy.yml --repo $Repository --ref $deployBranch"
Write-Host '  2. The first run pushes the API image to GitHub Packages as a private package, and the deploy job stops'
Write-Host "     there. Make the package public (https://github.com/$Repository/pkgs/container/$($Repository.Split('/')[1])-api,"
Write-Host '     Package settings > Change visibility), then re-run the failed job.'
$step = 3
if ($domain) {
    Write-Host "  $step. Add the DNS records listed in the backend deploy run's summary at the DNS host of $domain, then"
    Write-Host "     deploy the backend again: that run serves the API on api.$domain and adds www.$domain to"
    Write-Host '     the web app. See "Custom domain" in backend/infra/README.md.'
    $step++
}
Write-Host "  $step. Once the backend is deployed, deploy the web app: gh workflow run frontend-deploy.yml --repo $Repository --ref $deployBranch"
Write-Host '     It needs the OIDC_CLIENT_ID and OIDC_SCOPES variables (-OidcClientId, -OidcScopes).'
$step++
Write-Host "  $step. Register the redirect URIs listed in the frontend deploy run's summary for the web app at the issuer."
