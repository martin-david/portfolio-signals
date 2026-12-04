#Requires -Version 7.4

<#
.SYNOPSIS
One-time setup that lets the backend deploy workflow sign in to Azure.

.DESCRIPTION
Run this once before the first deployment, from the repository root or anywhere else. It:

1. Registers the Azure resource providers the backend uses.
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
OpenID Connect issuer whose tokens the API accepts (Authentication:Jwt:Authority).

.PARAMETER JwtAudience
Audience the API expects in bearer tokens (Authentication:Jwt:Audience).

.PARAMETER CorsAllowedOrigins
Comma-separated browser origins allowed to call the API, such as the frontend's address. Leave it out to allow none;
you can set the CORS_ALLOWED_ORIGINS variable of the production environment later.

.PARAMETER Repository
GitHub repository, as owner/name.

.PARAMETER ResourceGroup
Resource group to create. Everything is deployed into it.

.PARAMETER Location
Azure region of the resource group, and so of every resource.

.PARAMETER DeployOnPush
Also deploy on every push to develop that changes the backend. Without it the workflow runs only when started by hand.

.EXAMPLE
./backend/infra/bootstrap.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -JwtAuthority https://login.example.com/ -JwtAudience portfolio-signals-api
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $SubscriptionId,

    [Parameter(Mandatory)]
    [string] $JwtAuthority,

    [Parameter(Mandatory)]
    [string] $JwtAudience,

    [string] $CorsAllowedOrigins = '',

    [string] $Repository = 'martin-david/portfolio-signals',

    [string] $ResourceGroup = 'rg-portfolio-signals',

    [string] $Location = 'westeurope',

    [switch] $DeployOnPush
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

# Both must match .github/workflows/backend-deploy.yml.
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
gh variable set JWT_AUTHORITY --repo $Repository --env $environmentName --body $JwtAuthority
gh variable set JWT_AUDIENCE --repo $Repository --env $environmentName --body $JwtAudience
if ($CorsAllowedOrigins) {
    gh variable set CORS_ALLOWED_ORIGINS --repo $Repository --env $environmentName --body $CorsAllowedOrigins
}

# Read by the build job, which has no environment, so it is a repository variable.
if ($DeployOnPush) {
    gh variable set DEPLOY_ON_PUSH --repo $Repository --body true
}

Write-Host ''
Write-Host 'Done. Next steps:'
Write-Host "  1. Start the deployment: gh workflow run backend-deploy.yml --repo $Repository --ref $deployBranch"
Write-Host '  2. The first run pushes the API image to GitHub Packages as a private package, and the deploy job stops'
Write-Host "     there. Make the package public (https://github.com/$Repository/pkgs/container/$($Repository.Split('/')[1])-api,"
Write-Host '     Package settings > Change visibility), then re-run the failed job.'
