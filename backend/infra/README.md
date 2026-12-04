# Backend infrastructure

Bicep templates and GitHub Actions workflows that deploy the backend to Azure: the API as a container on Azure Container Apps, the sync worker on Azure Functions (Flex Consumption), and the Cosmos DB account, Key Vault, Storage account and monitoring they use. Everything goes into one resource group in West Europe, on free tiers where Azure has them and the cheapest SKU otherwise.

Nothing here uses keys or connection strings. The apps reach Cosmos DB, Key Vault and Storage with their own managed identities, and GitHub Actions signs in to Azure with OpenID Connect, so GitHub holds no Azure password.

## What gets deployed

| Resource | Name | Settings | Estimated cost a month |
| --- | --- | --- | --- |
| Cosmos DB for NoSQL | `cosmos-psig-<suffix>` | Free tier; database `portfolio-signals` with 1000 RU/s shared by `accounts` and `portfolio`; throughput capped at 1000 RU/s | $0 (1000 RU/s and 25 GB free) |
| Container Apps environment and app | `cae-psig-<suffix>`, `ca-psig-api` | Consumption profile only; 0.25 vCPU, 0.5 GiB; 0 to 1 replicas | $0 within the monthly free grant (180,000 vCPU-s, 360,000 GiB-s, 2 million requests) |
| Function app and plan | `func-psig-<suffix>`, `plan-psig-func` | Flex Consumption, 2048 MB, at most one instance per function, no always-ready instances | $0 within the monthly free grant (100,000 GB-s, 250,000 executions) |
| Storage account | `stpsig<suffix>` | Standard LRS; the `sync-requests` queue, the Functions host's leases and its deployment package; no shared keys | cents |
| Key Vault | `kv-psig-<suffix>` | Standard, Azure RBAC, 7-day soft delete | cents |
| Log Analytics and Application Insights | `log-psig-<suffix>`, `appi-psig-<suffix>` | Pay as you go, 30-day retention | $0 under 5 GB a month |
| Managed identities | `id-psig-api`, `id-psig-func`, `id-github-deploy` | User-assigned | $0 |
| Container image | `ghcr.io/martin-david/portfolio-signals-api` | Public package in GitHub Packages | $0 |

`<suffix>` is `uniqueString` of the resource group's ID, so names stay the same for the group and differ between groups. The total is about $0 to $1 a month at hobby scale. Free grants are per subscription, so other workloads in the same subscription use them up too, and a subscription can have only one free-tier Cosmos DB account.

The API scales to zero when idle. The first request after that waits a few seconds for a cold start; keeping one replica warm (`minReplicas: 1` in [modules/containerapp.bicep](modules/containerapp.bicep)) would cost a few dollars a month.

## Files

| File | What it does |
| --- | --- |
| [main.bicep](main.bicep) | Everything in the resource group. Deployed by every run of the deploy workflow. |
| [main.bicepparam](main.bicepparam) | Its parameters. It reads the image and the API settings from environment variables, so the workflow and a local `what-if` use the same file. |
| [modules/](modules) | One module per service: `monitoring`, `storage`, `cosmos`, `keyvault`, `functions`, `containerapp`, and `deploy-identity` for the bootstrap. |
| [bootstrap.bicep](bootstrap.bicep), [bootstrap.ps1](bootstrap.ps1) | One-time setup: the resource group, the identity GitHub Actions deploys as, and the GitHub environment. |
| [bicepconfig.json](bicepconfig.json) | Linter rules. CI fails on any warning. |
| [../../.github/workflows/backend-ci.yml](../../.github/workflows/backend-ci.yml) | On pull requests that change the backend: build, test, build the API image, compile the Bicep files, lint the workflows. |
| [../../.github/workflows/backend-deploy.yml](../../.github/workflows/backend-deploy.yml) | Builds and tests, pushes the API image, deploys `main.bicep`, deploys the Functions app and checks that both run. |

## Before the first deployment

You need:

- An Azure subscription where you can assign roles: Owner, or Contributor plus User Access Administrator.
- Admin rights on the GitHub repository.
- The [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli), the [GitHub CLI](https://cli.github.com/) and [PowerShell 7.4](https://learn.microsoft.com/powershell/scripting/install/installing-powershell) or later.
- **An OpenID Connect issuer for sign-in**, such as a Microsoft Entra External ID tenant (free for the first 50,000 monthly active users). The API does not start without `Authentication:Jwt:Authority` and `:Audience`, so this has to exist first.
- **A decision about Cosmos DB.** `main.bicepparam` asks for the subscription's one free-tier account. If the subscription already has one, set `cosmosFreeTier = false` for a serverless account (billed per request, still cents at this scale). If West Europe refuses new accounts ("high demand"), set `cosmosLocation`, for example to `germanywestcentral`. Neither can be changed once the account exists.

## One-time setup

Sign in to both CLIs and run the bootstrap script from a clone of the repository:

```powershell
az login
gh auth login
./backend/infra/bootstrap.ps1 -SubscriptionId <subscription-id> `
    -JwtAuthority https://<issuer>/ -JwtAudience <audience> `
    -CorsAllowedOrigins https://<frontend-address>
```

It:

1. Registers the resource providers the backend uses. The deployment identity can't do this itself.
2. Deploys `bootstrap.bicep`: the resource group `rg-portfolio-signals` in West Europe and the identity `id-github-deploy`. The identity trusts tokens from this repository's `production` environment only and gets the two roles in [Access](#access).
3. Creates the GitHub environment `production` and lets only `develop` deploy to it.
4. Stores the settings below in that environment.

| Name | Kind | Value |
| --- | --- | --- |
| `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` | Secrets | The deployment identity, tenant and subscription. These are identifiers, not passwords. |
| `AZURE_RESOURCE_GROUP` | Variable | `rg-portfolio-signals` |
| `JWT_AUTHORITY`, `JWT_AUDIENCE` | Variables | `-JwtAuthority`, `-JwtAudience` |
| `CORS_ALLOWED_ORIGINS` | Variable | `-CorsAllowedOrigins`: comma-separated browser origins allowed to call the API. Without it, browsers can't call the API; native apps aren't affected. |
| `DEPLOY_ON_PUSH` | Repository variable | `true` with `-DeployOnPush`; see [Deploying](#deploying). |

Run the script again at any time; it updates what exists and leaves the environment's protection rules alone, so required reviewers you add in the environment's settings stay. Use `-ResourceGroup`, `-Location` and `-Repository` to change the defaults. To change a setting later, edit the variable in the repository's **Settings > Environments > production** and run the deploy workflow.

The federated credential has to match the subject of GitHub's token exactly. This repository uses immutable OIDC subjects (`repo:martin-david@<owner-id>/portfolio-signals@<repo-id>:environment:production`), which survive renaming the repository or its owner. The script reads the format from GitHub's API, so re-run it if that setting changes.

## Deploying

Start the deploy workflow on `develop`, from the **Actions** tab or with:

```powershell
gh workflow run backend-deploy.yml --ref develop
```

**The first run stops halfway, by design.** GitHub Packages creates the API image as a private package, and Container Apps pulls it without credentials. The deploy job checks this before touching Azure and fails with a link to the package. Make the package public (**Package settings > Change visibility**), then use **Re-run failed jobs**. The repository is public and the image holds no secrets.

Each run:

1. **Build** builds and tests the solution, publishes the Functions app as an artifact, and pushes the API image tagged with the commit SHA and `latest`.
2. **Deploy** checks the settings and the image, signs in to Azure, prints a `what-if` preview, deploys `main.bicep`, deploys the Functions package, waits until both functions are listed, and calls `/health/live` on the API.

Pushes to `develop` that change `backend/` run the workflow too, but skip both jobs until the repository variable `DEPLOY_ON_PUSH` is `true` (`bootstrap.ps1 -DeployOnPush`, or set it in **Settings > Secrets and variables > Actions > Variables**). Deployments never run in parallel.

On the very first deployment, new role assignments can take a few minutes to reach Storage, Key Vault and Cosmos DB, so the Functions package upload or the first requests can fail with 403. Re-run the job.

## Parameters

Set these in [main.bicepparam](main.bicepparam). The workflow fills `apiImage`, `jwtAuthority`, `jwtAudience` and `corsAllowedOrigins` from the run and the environment's variables.

| Parameter | Default | Purpose |
| --- | --- | --- |
| `location` | The resource group's region | Region of every resource except, optionally, Cosmos DB |
| `cosmosLocation` | `location` | Region of the Cosmos DB account, for when the main region has no capacity |
| `cosmosFreeTier` | `true` | Free-tier account with 1000 RU/s shared by the database, or `false` for serverless |
| `apiImage` | `API_IMAGE` | Container image of the API |
| `jwtAuthority`, `jwtAudience` | `JWT_AUTHORITY`, `JWT_AUDIENCE` | `Authentication:Jwt:Authority` and `:Audience` |
| `corsAllowedOrigins` | `CORS_ALLOWED_ORIGINS` | Comma-separated `Cors:AllowedOrigins` |
| `syncSchedule` | `0 */15 * * * *` | `SyncScheduler:Schedule` of the timer function |
| `functionsInstanceMemoryMB` | `2048` | Memory per Functions instance: 512, 2048 or 4096 |
| `functionsMaximumInstanceCount` | `1` | Most instances per function, which keeps a runaway queue from running up the bill |
| `logAnalyticsDailyQuotaGb` | `-1` (no cap) | Daily Log Analytics ingestion cap |

Both apps get their settings as environment variables, in the form the backend's [configuration](../README.md#configuration) reads: `Cosmos__Endpoint`, `CredentialStore__KeyVaultUri`, `SyncQueue__ServiceUri`, `SyncQueue__QueueName`, `APPLICATIONINSIGHTS_CONNECTION_STRING`, and `AZURE_CLIENT_ID`, which tells `DefaultAzureCredential` which identity to use. The API also gets `Authentication__Jwt__*` and `Cors__AllowedOrigins__<n>`. The Functions app also gets `SyncScheduler__Schedule` and the identity-based connections `AzureWebJobsStorage__*` and `SyncQueueStorage__*`.

## Access

Each app has its own identity with only what it needs. The API can write provider credentials; the Functions app can only read them.

| Identity | Role | Scope | Why |
| --- | --- | --- | --- |
| `id-psig-api` | Cosmos DB Built-in Data Contributor (a Cosmos DB data role, not an Azure role) | Database `portfolio-signals` | Users, connections and portfolios |
| `id-psig-api` | Key Vault Secrets Officer | Vault | Save, delete and recover provider credentials |
| `id-psig-api` | Storage Queue Data Contributor | Queue `sync-requests` | Queue manual syncs. The publisher creates the queue if it is missing, which Message Sender doesn't allow. |
| `id-psig-func` | Cosmos DB Built-in Data Contributor | Database `portfolio-signals` | The sync workflow |
| `id-psig-func` | Key Vault Secrets User | Vault | Read provider credentials |
| `id-psig-func` | Storage Blob Data Owner | Storage account | Host storage and the deployment package |
| `id-psig-func` | Storage Queue Data Contributor | Storage account | Queue trigger, poison queue and the timer's enqueue |
| `id-github-deploy` | Contributor | Resource group | Create and update the resources, including the Cosmos DB role assignments, and deploy the code |
| `id-github-deploy` | Role Based Access Control Administrator, limited by a condition to the four Azure roles above | Resource group | Create the apps' role assignments. It can't grant itself or anyone else any other role. |

## Previewing changes locally

To see what a deployment would change, sign in to Azure with access to the resource group, set the values the workflow would pass, and run `what-if` from the repository root:

```powershell
$env:API_IMAGE = 'ghcr.io/martin-david/portfolio-signals-api:latest'
$env:JWT_AUTHORITY = 'https://<issuer>/'
$env:JWT_AUDIENCE = '<audience>'
az deployment group what-if --resource-group rg-portfolio-signals --parameters backend/infra/main.bicepparam
```

To check the templates without Azure, `az bicep build --file backend/infra/main.bicep --stdout` compiles them and runs the linter, as CI does.

## Removing everything

```powershell
az group delete --name rg-portfolio-signals --yes
az keyvault purge --name kv-psig-<suffix>
```

A deleted vault keeps its name for 7 days, and a re-created group gets the same names, so purge it before deploying again. Deleting the group also deletes `id-github-deploy`: run `bootstrap.ps1` again before the next deployment, because the new identity has a new client ID. The image stays in GitHub Packages until you delete the package.

## Troubleshooting

- **"Anonymous pulls of ghcr.io/… fail"**: the package is private. See [Deploying](#deploying).
- **"The production environment has no …"**: run `bootstrap.ps1`, or add the missing secret or variable to the environment.
- **"No matching federated identity record found"** (`AADSTS70021` or `AADSTS700213`) when signing in to Azure: the token's subject doesn't match the federated credential. The job must run in the `production` environment of this repository. Re-run `bootstrap.ps1` if the repository's OIDC subject settings changed.
- **"Branch … is not allowed to deploy to production"**: start the workflow on `develop`.
- **Cosmos DB "high demand" or free tier already used**: set `cosmosLocation` or `cosmosFreeTier = false` before the account exists. If a failed attempt left an account behind, delete it first.
- **The vault name is already in use**: a deleted vault with the same name is still soft-deleted. Purge it, see [Removing everything](#removing-everything).
- **403 from Storage, Key Vault or Cosmos DB right after the first deployment**: role assignments are still propagating. Wait a few minutes and re-run.
- **The functions are not listed**: check the app's logs in Application Insights. The bindings read `SyncQueue__QueueName` and `SyncScheduler__Schedule`; a missing setting stops a function from loading.
- **The API doesn't start**: the container's logs are in the Log Analytics workspace (`ContainerAppConsoleLogs_CL`). The usual cause is a missing or wrong `JWT_AUTHORITY` or `JWT_AUDIENCE`.

## Not covered

One environment only; no virtual network, private endpoints or custom domains; no budget or alerts. Hosting the frontend is tracked in [#8](https://github.com/martin-david/portfolio-signals/issues/8).
