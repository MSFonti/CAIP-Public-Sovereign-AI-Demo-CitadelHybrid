# Hybrid AI Citadel – Demo Kit "Sovereign AI in a Regulated Environment"

This kit deploys a working example of the **"Hybrid AI Citadel"** pattern into an Azure subscription:
All applications and agents in the (simulated) hospital data centre call **one** local AI endpoint.
That endpoint – the **self-hosted gateway of Azure API Management** – decides **on site** where a request may go,
**before** data leaves the building: patient data stays local, confidential data goes to Azure Switzerland North,
public and internal content goes to the EU Data Zone. Every decision is logged.

The pattern is built from generally available components and is **not a single product**. The classification and
routing logic is your own "policy as code" and must be validated per customer.

> **Synthetic data only.** All names, case numbers, AHV numbers (e.g. `756.0000.0000.00`) and IBANs in the kit are
> fictitious. Do not use real patient data. Delete the deployment after the demo (see [Clean up](#clean-up)).

Accompanying script for talk and workshop: [DEMO-SCRIPT.md](DEMO-SCRIPT.md).
Proposed next steps: [IMPROVEMENT-PLAN.md](IMPROVEMENT-PLAN.md).
Trackable deployment checklist: [projects/swiss-healthcare-circle.html](projects/swiss-healthcare-circle.html) (open in a browser).

> **Language note:** The documentation is in English. Demo content (prompts, console output of the scripts,
> policy messages, resource names such as `spital-rz-gateway` and `klinik-app`) remains German/Swiss by design,
> because the target audience is Swiss healthcare. Terms: *Spital-RZ* = hospital data centre, *AHV/AVS* = Swiss
> social security number, *Zugriffsvertrag* = access contract.

---

## Contents

- [At a glance](#at-a-glance)
- [Architecture](#architecture)
- [Data classes and routing](#data-classes-and-routing)
- [What is real, what is simulated?](#what-is-real-what-is-simulated)
- [Kit layout](#kit-layout)
- [Prerequisites](#prerequisites)
- [Step-by-step deployment](#step-by-step-deployment)
- [Deployment duration](#deployment-duration)
- [Run the demo](#run-the-demo)
- [Policy as code](#policy-as-code)
- [Models and regions](#models-and-regions)
- [Evidence (KQL)](#evidence-kql)
- [Costs](#costs)
- [Clean up](#clean-up)
- [Known limits and differences from production](#known-limits-and-differences-from-production)
- [Security](#security)
- [Troubleshooting](#troubleshooting)
- [Sources](#sources)

---

## At a glance

| Principle | Implementation in the kit |
|---|---|
| **One controlled entry point** | One API in API Management (`healthcare-ai`, path `/ai`), OpenAI-compatible (`POST /ai/chat/completions`). On site via the self-hosted gateway `spital-rz-gateway`, in the cloud via the managed gateway. |
| **Decision on site** | The policy classifies every request in the gateway: label (`x-data-class`), local PII check (AHV/AVS number, Swiss IBAN), missing label = C3 (fail-safe). |
| **Routing by data class** | C3 → local model, C2 → Azure OpenAI Switzerland North (Standard, regional), C0/C1 → EU Data Zone (DataZoneStandard, Sweden Central). |
| **Control from Switzerland** | Control plane in Azure Switzerland North. Only configuration and telemetry (outbound 443) and the approved C2/C0 calls flow between the hospital and Azure. |
| **Fail static** | If the link fails, the local gateway keeps working with the last configuration; with a configuration backup it also restarts offline. |
| **Access contract** | One API Management product per caller with subscription and token budget (`llm-token-limit`). |
| **Evidence instead of promises** | Every decision as a structured trace (without prompt content) in Application Insights / Log Analytics, token metrics by class and route, KQL queries in `kql/nachweis.kql`. |

## Architecture

```mermaid
flowchart LR
  subgraph RZ["Hospital data centre (simulated: Docker or optional VM)"]
    APP["Clinic apps and agents<br/>(container klinik-app)"] -->|"api-key + x-data-class"| SHGW["Self-hosted gateway<br/>spital-rz-gateway"]
    SHGW -->|"C3, no label, PII"| LLM["Local model<br/>Ollama phi4-mini<br/>(production: Foundry Local on Azure Local)"]
  end
  subgraph CHN["Azure Switzerland North"]
    CP["API Management<br/>control plane + managed gateway"]
    AOAICH["Azure OpenAI<br/>gpt-5.1, Standard (regional)"]
    MON["Log Analytics<br/>Application Insights"]
  end
  subgraph EUDZ["EU Data Zone (resource in Sweden Central)"]
    AOAIEU["Azure OpenAI<br/>gpt-5.4-mini, DataZoneStandard"]
  end
  SHGW -->|"C2 over 443"| AOAICH
  SHGW -->|"C0/C1 over 443"| AOAIEU
  CP -.->|"configuration (polled every 10 s)"| SHGW
  SHGW -.->|"telemetry"| MON
  CLOUDAPP["Cloud apps"] -->|"api-key + x-data-class"| CP
  CP -->|"C2"| AOAICH
  CP -->|"C0/C1"| AOAIEU
  CP -.->|"C3: 403"| CLOUDAPP
  CP -.->|"logs"| MON
```

**Request flow in the gateway** (file `policies/api-healthcare-ai.xml`):

1. **Who?** – Subscription key (header `api-key`) = caller and access contract; token budget at product level.
   A block for Entra ID tokens (`validate-azure-ad-token`) is prepared (commented out).
2. **Classify** – Label from `x-data-class` (C0–C3), local PII check via regex; PII always raises to C3,
   a missing or unknown label results in C3.
3. **Enforce** – The managed gateway (cloud) rejects C3 with **403**: "C3 must not reach the cloud".
4. **Route** – `set-backend-service` to `local-llm`, `foundry-ch-north` or `foundry-eu-datazone`; the body is
   adapted per target (model name, token parameter).
5. **Prove** – `llm-emit-token-metric` (dimensions class, route, subscription, gateway) and one `trace` per
   decision; response headers `x-citadel-class`, `x-citadel-route`, `x-citadel-reason` etc. make the decision visible.

## Data classes and routing

| Class | Meaning | Target (backend) | Default model | Processing location |
|---|---|---|---|---|
| **C3** | secret / professional secrecy / patient data – **and** no label, unknown label, or PII found | `local-llm` | `phi4-mini` (Ollama) | in the hospital data centre |
| **C2** | confidential | `foundry-ch-north` | `gpt-5.1` (2025-11-13), Standard | Azure Switzerland North (default; see note below) |
| **C1** | internal | `foundry-eu-datazone` | `gpt-5.4-mini` (2026-03-17), DataZoneStandard | EU Data Zone |
| **C0** | public | `foundry-eu-datazone` | `gpt-5.4-mini` (2026-03-17), DataZoneStandard | EU Data Zone |

> **Locations are parameters.** The table shows the defaults. The backend name `foundry-ch-north` is a fixed
> identifier, while the real processing location is whatever you deploy (`CITADEL_LOCATION`, `CITADEL_EU_LOCATION`,
> `CITADEL_CH_SKU`, `CITADEL_CH_MODEL`). In a subscription that only allows `westeurope` (for example via an
> "Allowed locations" policy) both models run in `westeurope` with DataZoneStandard, so C2 is **not** processed in
> Switzerland. The deployment records what it actually did in `.citadel.env` (`CITADEL_ZONE_C2`, `CITADEL_ZONE_C0`,
> `CITADEL_ZONE_CONTROL_PLANE`); the demo script, the frontend and the API Management backend titles show these
> values. Adjust the Swiss data-residency wording in your talk accordingly.

Rules: The PII check only escalates **upwards**, never downwards. If a target is unavailable, the request is **not**
redirected to another target (503 instead of silent downgrade). Accepted label values: `C0`–`C3` as well as `PUBLIC`,
`INTERNAL`, `CONFIDENTIAL`, `SECRET`/`HIGHLY-CONFIDENTIAL` and `OEFFENTLICH`, `INTERN`, `VERTRAULICH`, `GEHEIM`.

## What is real, what is simulated?

| Component | In the demo | In production |
|---|---|---|
| API Management, policies, products, token budgets | **real** (Developer tier, Switzerland North) | Premium tier, policies via Git/pipeline (e.g. APIOps) |
| Self-hosted gateway | **real** container image `mcr.microsoft.com/azure-api-management/gateway:v2`, but on **Docker** (laptop or Ubuntu VM) | Azure Local with Arc-enabled AKS (Helm/YAML; Arc extension is preview per Learn), at least 3 replicas, pinned version |
| Local model | Ollama with `phi4-mini` (or Foundry Local on the laptop, see `onprem/foundry-local.md`) | Foundry Local on Azure Local |
| Azure OpenAI Switzerland North / EU Data Zone | **real** (Standard / DataZoneStandard) | additionally private endpoint, ExpressRoute, customer-managed keys |
| Sensitivity label | Header `x-data-class`, set by the demo script | App reads the Microsoft Purview label (MIP SDK); label bound to Entra identity and access contract |
| PII check | Regex in the policy (AHV/AVS, IBAN CH) | additionally Azure AI Language PII container next to the gateway |
| Caller identity | Subscription key | Entra ID per app/agent (`validate-azure-ad-token`) plus access contract |
| Gateway → Azure OpenAI (local) | API key from secret named value | Entra Workload ID (`authentication-managed-identity` with `WorkloadIdentity`), key authentication off |
| Managed gateway → Azure OpenAI | **real** managed identity, role "Cognitive Services OpenAI User" | same |
| Network | public endpoints | private endpoints, ExpressRoute/VPN, private DNS for the configuration endpoint |
| Link interruption | `docker network disconnect`, iptables rule (VM) or Wi-Fi off | real WAN outage |
| Evidence | Application Insights + Log Analytics | durable audit path (e.g. Event Hubs → Sentinel/archive), Purview Audit |

## Kit layout

```
hybrid-citadel-demo-kit/
├── README.md                     ← this file
├── DEMO-SCRIPT.md                ← 90-second and workshop version
├── IMPROVEMENT-PLAN.md           ← proposed roadmap
├── infra/
│   ├── foundation.bicep          ← stage 1: monitoring + model accounts
│   ├── main.bicep                ← stage 2: full orchestration (resource group scope)
│   ├── main.bicepparam           ← parameters (values from environment variables, no secrets)
│   └── modules/
│       ├── monitoring.bicep      ← Log Analytics + Application Insights
│       ├── ai-services.bicep     ← AI Services account + model deployment (used twice)
│       ├── apim.bicep            ← API Management, logger, diagnostic settings
│       ├── role-assignment.bicep ← "Cognitive Services OpenAI User" for the APIM identity
│       ├── apim-ai-gateway.bicep ← named values, backends, API, policies, products, gateway
│       └── onprem-sim-vm.bicep   ← optional: Ubuntu VM as simulated hospital data centre
├── policies/
│   ├── api-healthcare-ai.xml     ← classification, routing, evidence (policy as code)
│   └── product-access-contract.xml ← token budget per access contract
├── onprem/
│   ├── docker-compose.yml        ← gateway, local model, clinic app (simulation)
│   ├── .env.example
│   ├── offline-link.sh           ← simulate WAN interruption on Linux hosts
│   ├── vm-cloud-init.yaml        ← cloud-init for the optional VM
│   └── foundry-local.md          ← variant with Foundry Local on the laptop
├── scripts/
│   ├── check-prerequisites.ps1   ← stage 0
│   ├── deploy.ps1                ← stages Foundation / Platform / OnPrem / Vm / All
│   ├── add-frontend.ps1          ← optional: retrofit chat + routing frontend (see frontend/)
│   ├── get-gateway-token.ps1, get-rest-client-keys.ps1, lib.ps1
│   ├── demo.ps1                  ← the eight demo steps
│   └── cleanup.ps1
├── requests/
│   ├── demo.http                 ← the same requests for the VS Code REST Client
│   └── .env.example
└── kql/
    └── nachweis.kql              ← evidence queries
```

## Prerequisites

- **Azure subscription** with
  - Contributor (or higher) on the target resource group or subscription (the resource group is created),
  - **Permission to assign roles**: Owner, User Access Administrator or Role Based Access Control Administrator
    (for "Cognitive Services OpenAI User" on the API Management managed identity),
  - registered resource providers `Microsoft.ApiManagement`, `Microsoft.CognitiveServices`,
    `Microsoft.OperationalInsights`, `Microsoft.Insights` (the deploy script registers them if needed).
- **Model quota**: `gpt-5.1` (Standard) in `switzerlandnorth` and `gpt-5.4-mini` (DataZoneStandard) in
  `swedencentral`, 10K TPM each (adjustable). The deploy script checks availability and quota up front.
- **Azure CLI** (current) with Bicep (`az bicep install` or `az bicep upgrade`).
- **Docker Desktop** (Windows/macOS) or Docker Engine with Compose v2 (Linux); for the local model about 4–8 GB
  free RAM and about 5 GB disk space.
- **PowerShell 7.2+** (all provisioning scripts are PowerShell; Windows, macOS and Linux).
- Outbound 443 from laptop/VM to: `<apim>.configuration.azure-api.net`, `*.openai.azure.com`, Application Insights
  endpoints, `mcr.microsoft.com`, Docker Hub and the Ollama registry (one-time model download).
- Optional: VS Code with the "REST Client" extension; Foundry Local; an SSH key for the VM variant.

## Step-by-step deployment

1. **Unpack the kit** and open a terminal in the folder `hybrid-citadel-demo-kit`.
2. **Sign in and select the subscription**
   ```bash
   az login
   az account set --subscription "<name of the demo subscription>"
   ```
3. **Optionally customise** (environment variables, see `infra/main.bicepparam`), e.g.:
   ```bash
   export CITADEL_PUBLISHER_EMAIL="your.address@example.com"   # required by API Management
   export CITADEL_CH_CAPACITY=10 CITADEL_EU_CAPACITY=10         # units of 1,000 TPM
   export CITADEL_APIM_SKU=Developer                            # Premium for production-like tests
   export CITADEL_ENABLE_LLM_LOGS=true                          # LLM logs (tokens, no content) of the managed gateway
   ```
   PowerShell: `$env:CITADEL_PUBLISHER_EMAIL = 'your.address@example.com'`
4. **Validate first (recommended)** – compile templates, lint and what-if analysis:
   ```bash
   az bicep build --file infra/main.bicep --stdout > /dev/null
   az bicep lint --file infra/main.bicep
   az group create -n rg-hybrid-citadel-demo -l switzerlandnorth
   az deployment group what-if -g rg-hybrid-citadel-demo --template-file infra/main.bicep --parameters infra/main.bicepparam
   ```
5. **Deploy**
   ```bash
   ./scripts/check-prerequisites.ps1 -RegisterProviders   # stage 0
   ./scripts/deploy.ps1 -Stage Foundation                 # stage 1: monitoring + models
   ./scripts/deploy.ps1 -Stage Platform                   # stage 2: API Management + gateway
   ./scripts/deploy.ps1 -Stage OnPrem                     # stage 3: Docker (or -Stage Vm)
   ./scripts/deploy.ps1                                   # all stages in one go
   ```
   The script checks sign-in, Bicep, model availability and quota, creates the resource group
   `rg-hybrid-citadel-demo` (option `-g` / `-ResourceGroup`), runs `az deployment group create`, writes
   `.citadel.env` (names and URLs only) and generates the gateway token into `onprem/.env` (never printed to the console).
6. **Start the simulated hospital data centre**
   ```bash
   cd onprem
   docker compose up -d
   docker compose logs -f model-pull        # wait for the model download (one-time)
   docker compose ps
   ```
   In the Azure portal under *API Management → Gateways → spital-rz-gateway* the gateway should show as connected
   after a short time (heartbeat every minute).
7. **Run the demo**: `./scripts/demo.ps1` (see below and the demo script).

**Variants**

- **Without laptop Docker – simulation VM in Azure** (separate VNet, Ubuntu 24.04, cloud-init installs Docker and
  starts the stack):
  ```bash
  ./scripts/deploy.ps1 -Stage Vm -SshPublicKeyFile ~/.ssh/id_ed25519.pub -AllowedIp <your-public-IP>/32
  ```
  The demo then calls the gateway at `http://<VM-IP>:8080`; the offline test sets an iptables rule via SSH.
- **Foundry Local** instead of Ollama: see [onprem/foundry-local.md](onprem/foundry-local.md).
- **Premium** instead of Developer: `CITADEL_APIM_SKU=Premium` (significantly higher cost, deployment takes longer).
- **Key authentication off** (`CITADEL_USE_KEY_AUTH=false`): The Azure OpenAI accounts get `disableLocalAuth`.
  The managed gateway uses the APIM managed identity. With the **VM variant** (`-Stage Vm`) the self-hosted gateway
  uses the VM's system-assigned managed identity: the policy requests a token through the `imds-proxy` container
  (nginx relay, needed because IMDS rejects the gateway's `X-Forwarded-For` header), and `main.bicep` grants the VM
  the role "Cognitive Services OpenAI User" on both accounts. With the **local Docker** variant there is no such
  identity: C2/C0 from the local gateway fail with 401 – until the gateway runs in Kubernetes with Entra Workload ID.
- **Restricted subscriptions**: `CITADEL_CH_SKU=DataZoneStandard` (together with `CITADEL_CH_MODEL`,
  `CITADEL_CH_MODEL_VERSION`, `CITADEL_LOCATION`, `CITADEL_EU_LOCATION`) deploys the C2 model with data zone
  processing where `Standard` is not offered in the allowed region. An existing resource group (`-ResourceGroup`) is
  reused unchanged.

## Deployment duration

- **API Management (Developer)**: According to Microsoft Learn, creating and activating this tier takes
  **30 to 40 minutes or more**. Plan about one hour for the first run and deploy
  **at least one day before the event**.
- **Follow-up deployments** (e.g. policy changes) take a few minutes; the self-hosted gateway picks up new
  configuration within seconds (polling every 10 s).
- **Model download** (`phi4-mini`, about 2.5 GB) depends on bandwidth – do it before the event.
- **VM variant**: a few additional minutes for the VM, cloud-init, image and model download.

## Run the demo

```bash
./scripts/demo.ps1                       # all eight steps with pauses
./scripts/demo.ps1 -Step 1,2,3,4         # only the four routing requests
./scripts/demo.ps1 -Step 7 -RestartTest  # offline test incl. restart from the configuration backup
```

| Step | Request | Expected result |
|---|---|---|
| 1 | "Summarise discharge report", label **C3**, local gateway | 200, route `local`, model `phi4-mini` |
| 2 | "Draft a reply to a cost-coverage request", label **C2** | 200, route `azure-ch-north` |
| 3 | "Translate prevention brochure DE → FR/IT", label **C0** | 200, route `azure-eu-datazone` |
| 4 | "E-mail without label, contains an AHV number" | 200, class C3, reason `pii-detected`, route `local` |
| 5 | C3 request to the **cloud** gateway | **403** "C3 must not reach the cloud" |
| 6 | Access contract `budget-demo`, several requests | **429** with `Retry-After` once the budget is reached |
| 7 | Cut the link to Azure | C3 still 200 (last configuration), C2/C0 **503** without redirect |
| 8 | Evidence | KQL table with decision, class, reason, route, gateway |

Every response shows the headers `x-citadel-class`, `x-citadel-declared`, `x-citadel-reason`, `x-citadel-route`,
`x-citadel-model`, `x-citadel-gateway`, `x-citadel-pii` and `x-citadel-request-id`.

**Call mode of the local gateway**: Default is `container` – requests come from the `klinik-app` container
in the internal hospital network (`rz-lan`). This makes the offline test with `docker network disconnect` reliable.
In the VM variant the mode is `http` (directly to `http://<VM-IP>:8080`).

**REST Client (VS Code)**: `deploy.ps1 -Stage Platform` already writes `requests/.env`; to regenerate it run:

```powershell
./scripts/get-rest-client-keys.ps1   # writes requests/.env
```

Note: Before the first local C3 call, a "warm-up" call is worthwhile (run step 1 once), because the model is
loaded into memory on the first call.

### Optional: chat and routing frontend (retrofit after deployment)

A small web UI to ask questions and see where each request went: entry gateway, effective class, route, model,
request ID, plus the matching decision trace from Application Insights / Log Analytics.

The data class is **not selectable and not shown beforehand**: the app derives the label from the content of the
question when it is sent (rule-based, keywords per class, the highest matching class wins) and sends it to the gateway
as `x-data-class`. The example questions are named by topic only. The answer of the model is shown first; "Wie hat das
Gateway entschieden?" (collapsed) reveals class, reason, route, model and request ID afterwards.
Without any indicator the app sends no label and the gateway treats the request as C3 (fail-safe). The gateway checks
independently for AHV numbers and IBANs and escalates to C3, so this classifier does not look for PII. A label sent by
the browser is ignored. The classifier is a stand-in for Purview / content labelling and is deliberately simple;
adjust the keyword lists in `RULES` in `frontend/server.mjs`.

```powershell
./scripts/add-frontend.ps1                 # local Docker: writes frontend/.env, starts the container, open http://localhost:8088
./scripts/add-frontend.ps1 -RefreshToken   # local Docker: renew the Log Analytics token (about 1 h validity)
./scripts/add-frontend.ps1 -Vm             # simulation VM: copies the frontend to the VM and starts it there
./scripts/add-frontend.ps1 -Vm -Tunnel     # SSH tunnel to the VM, then open http://localhost:8088
./scripts/deploy-frontend-cloud.ps1        # public HTTPS URL as Azure Container App (password protected)
./scripts/deploy-frontend-cloud.ps1 -Remove  # remove Container App, environment, registry and NSG rule
./scripts/add-frontend.ps1 -Remove         # stop and remove (add -Vm for the VM)
```

The frontend runs next to the gateway (networks `rz-lan` + `wan`) and calls it server-side, so the subscription
key never reaches the browser. The path shown is derived from the gateway's `x-citadel-*` response headers, not from a
network trace. The processing locations shown in the UI come from the deployment (`CITADEL_ZONE_*` in `.citadel.env`),
not from fixed text. On the VM the port is bound to `127.0.0.1` only (reach it with `-Tunnel`), and the frontend reads
Log Analytics with the VM managed identity (role *Log Analytics Reader*, granted in `main.bicep` for new VMs), so no
token has to be refreshed. With local Docker the telemetry panel needs `az login` with read access to the workspace; for
unattended use set `AZURE_TENANT_ID`, `AZURE_CLIENT_ID`, `AZURE_CLIENT_SECRET` (role *Log Analytics Reader*) in
`frontend/.env`. Telemetry appears after the ingestion delay and is missing for periods when the link was down.

**Public demo URL (Azure Container App).** `deploy-frontend-cloud.ps1` builds the image in Azure Container Registry
(no local Docker), creates a Container Apps environment and a public HTTPS app. Access is protected by a shared
password (HTTP Basic, `BASIC_AUTH_USER` / `BASIC_AUTH_PASSWORD`); the generated URL, user and password are written to
`.work/frontend-cloud.txt` (ignored by Git; pass `-AuthPassword` to choose your own). The subscription key and the
password are Container App secrets, the app reads Log Analytics with its managed identity, and `.env` is excluded from
the image by `frontend/.dockerignore`. `MinReplicas` defaults to 1 (always on); use `-MinReplicas 0` to scale to zero
and save cost (the first request is then slow). The script opens port 8080 of the VM's network security group only for
the app's outbound IP addresses (rule `Allow-Gateway-From-CloudApp`). These addresses can change when the Container
Apps environment is recreated, so re-run the script after such a change.

> **Demo-only trade-off.** The cloud app reaches the self-hosted gateway on the VM over **plain HTTP across the
> internet**, so the subscription key and the questions are not encrypted on that hop. Use synthetic data only. In a real
> setup the application runs inside the hospital network and reaches the gateway privately. Anyone who knows the
> password can use the models (cost), so share it only with the audience and remove the app after the demo.
> A question without an indicator is C3 and is refused at the cloud gateway, so use the local gateway entry for it.

## Policy as code

The policies are stored as XML in the `policies/` folder and deployed via Bicep (`loadTextContent`) – changes
therefore go through Git, pull request and pipeline. The same API policy runs on **both** gateways; where necessary it
branches on `context.Deployment.Gateway.IsManaged`.

**Support of the policies used on the self-hosted gateway** (per the policy reference on Learn):

| Policy | Purpose in the kit | Self-hosted gateway |
|---|---|---|
| `llm-token-limit` | Token budget per access contract (429) | supported (counter per gateway, not aggregated) |
| `llm-emit-token-metric` | Token metrics by class/route | supported |
| `trace` | Decision log | supported |
| `set-backend-service`, `set-body`, `choose`, `return-response`, `set-header` | Routing, normalisation, responses | supported |
| `validate-azure-ad-token` | Entra ID validation (prepared, commented out) | supported |
| `llm-content-safety` | Content Safety (optional, cloud routes only) | supported |
| `authentication-managed-identity` | Managed identity to the backend | only with `authentication-provider="WorkloadIdentity"` (Kubernetes + Entra Workload ID); the Docker demo therefore uses an API key from a named value, the managed gateway uses the managed identity |

**Body adaptation per target**: The cloud models of the GPT-5 family are reasoning models. The policy therefore
replaces `max_tokens` with `max_completion_tokens`, removes `temperature`/`top_p` and sets `reasoning_effort`
(named values `ch-reasoning-effort` = `none`, `eu-reasoning-effort` = `low`). If reasoning is active, a reserve of
1,024 tokens is added because reasoning tokens count towards `max_completion_tokens`. Locally the classic format is kept.

**Azure OpenAI v1 API**: The backends point to `https://<account>.openai.azure.com/openai/v1`; APIM appends
`/chat/completions`. The body is the same for Azure and the local OpenAI-compatible model (`model` in the body,
no `api-version` needed).

## Models and regions

As of the last check (end of November 2026; Learn pages "Region availability for Foundry Models sold by Azure" and
"Model retirement schedule"). **Re-check before every use** – availability and lifecycle change continuously.

| Purpose | Default | Rationale |
|---|---|---|
| C2, Switzerland North, **Standard (regional)** | `gpt-5.1`, version `2025-11-13` | For Standard/Regional, `switzerlandnorth` lists among others `gpt-4.1`, `gpt-4.1-mini`, `gpt-4o (2024-11-20)` and `gpt-5.1`. `gpt-4.1` and `gpt-4.1-mini` are in lifecycle "Deprecated" (no longer deployable for new customers), `gpt-4o 2024-11-20` is "Legacy". `gpt-5.1` is GA (retirement 2027-07-13 per plan) and is named in the retirement plan as the starting point for Regional Standard. A small "mini" model with regional Standard deployment in Switzerland North is currently not listed; limit cost via small capacity and short answers. `reasoning_effort` default for `gpt-5.1`: `none`. |
| C0/C1, EU Data Zone, **DataZoneStandard** | `gpt-5.4-mini`, version `2026-03-17`, resource in `swedencentral` | GA (retirement 2027-09-21 per plan), small and inexpensive model, DataZoneStandard listed in `swedencentral`. |
| C3, local | `phi4-mini` (Ollama, about 2.5 GB) | Small multilingual model for CPU operation; alternatives: `llama3.2:3b`, `qwen2.5:3b` (check licences), Foundry Local, on GPU hosts the Swiss open-weight model **Apertus (8B)** (see `onprem/foundry-local.md`). |

Alternative models via environment variables, e.g. `CITADEL_CH_MODEL=gpt-4o CITADEL_CH_MODEL_VERSION=2024-11-20`.
`az cognitiveservices model list -l switzerlandnorth` and `az cognitiveservices usage list -l switzerlandnorth`
show models and quota respectively (the deploy script does exactly this in its preflight).

Note on the Data Zone: With Data Zone deployments, processing may take place anywhere within the zone defined by
Microsoft (here: EU); stored data remains in the geography of the resource.

## Evidence (KQL)

- **What is written?** One `citadel-decision` trace per request with decision (`routed`, `refused`,
  `backend-unavailable`, `error:*`), declared and effective class, reason, PII types (type only, never the value), route,
  model, gateway, caller and request ID. **Prompt and response texts are not logged** (body logging 0 bytes,
  LLM message logging not configured).
- **Where?** Application Insights (workspace-based) in the demo's Log Analytics workspace for **both** gateways
  (tables `AppTraces`, `AppRequests`, `AppMetrics`); additionally resource logs of the managed gateway
  (`ApiManagementGatewayLogs`, `ApiManagementGatewayLlmLog`) and diagnostic logs of the Azure OpenAI accounts.
- **Queries**: `kql/nachweis.kql` – decisions per class/route, control question "C3 ever in the cloud?" (expected:
  0 rows), rejected C3 requests, PII reclassifications, tokens per caller, 429/503 events.
- **Honest limitations**: According to Learn, Application Insights is **not an audit system**; on the self-hosted
  gateway delivery is not guaranteed (in-memory buffering), and telemetry is lost during a link interruption. For
  regulatory evidence, add a durable path (e.g. `log-to-eventhub` → Sentinel/archive, local logging of the gateway).
  Custom metrics with dimensions in Application Insights may need to be enabled under
  *Usage and estimated costs → Custom metrics → With dimensions*.

## Costs

No prices are quoted; please use the [Azure pricing calculator](https://azure.microsoft.com/pricing/calculator/)
for the Switzerland North and Sweden Central regions. Cost drivers:

- **API Management Developer** – billed by time as long as the instance exists (even without calls).
  The Developer tier is **not intended for production** and has **no SLA**. Premium is significantly more expensive.
- **Azure OpenAI** – usage-based per token (Standard / DataZoneStandard); reasoning tokens count as output.
- **Log Analytics / Application Insights** – data ingestion and retention (demo: 30 days).
- **Optional VM** – VM, disks, public IP, outbound traffic.
- The local model and Docker on the laptop incur no Azure costs.

**Delete everything after the demo** – see the next section.

## Clean up

```bash
./scripts/cleanup.ps1 -Purge        # containers + volumes, resource group, permanently delete soft-deleted resources
./scripts/cleanup.ps1 -LocalOnly    # local containers/volumes only
```

API Management and AI Services accounts are only "soft deleted" at first when removed; their names remain reserved
for some time. `--purge` deletes them permanently. Gateway tokens expire after 30 days at most; cleanup removes
`onprem/.env` and `.citadel.env`.

## Known limits and differences from production

- **Platform**: The hospital data centre is simulated (Docker/VM). Production: **Azure Local** with Arc-enabled AKS
  for the gateway (Helm or YAML; the Arc extension for the gateway is preview per Learn) and **Foundry Local on Azure
  Local** (announced as generally available at Ignite 2026) for the local models. According to Learn, Docker is
  intended for evaluation and development; for production use Kubernetes with at least three replicas, a pinned image
  version, health probes and configuration backup on a persistent volume.
- **Labels**: Here a header set by the script. Production: the app reads the **Microsoft Purview label (MIP SDK)**; the
  gateway only trusts known callers authenticated via Entra ID (access contract).
- **PII**: The regex covers only AHV/AVS number and Swiss IBAN. Production: additionally the
  **Azure AI Language PII container** next to the gateway (check the conditions for disconnected operation) or the
  PII fragments of the Citadel accelerator.
- **Content Safety**: The Content Safety containers (text, image, Prompt Shields) are **preview** and will be
  retired on **30 April 2027** according to Microsoft. For C0–C2 use the cloud API or Foundry guardrails
  (`llm-content-safety` is prepared in the policy for cloud routes); for C3 no cloud check but local guardrails
  (for Foundry Local on Azure Local, preview per the release notes) – verify.
- **Network**: Private endpoints for Azure OpenAI, ExpressRoute/VPN, private resolution of the configuration endpoint;
  API Management with VNet integration (Premium).
- **Keys**: Customer-managed keys (CMK) for the Azure OpenAI accounts; external key management (EKM) outside
  Azure – check availability for the specific service.
- **Identity**: Entra ID instead of keys – for callers (`validate-azure-ad-token`), for the gateway ↔
  configuration endpoint connection (`config.service.auth` with an Entra app) and for backends (Workload Identity).
  The gateway token is valid for 30 days at most and must be rotated.
- **Azure AI Gateway (standalone service)**: GA since Ignite 2026, but per Learn available in 17 regions **without**
  Switzerland North/West. For Swiss data residency use API Management in Switzerland North today.
- **Token budgets** are counted per gateway (no aggregation between cloud and local gateway).
- **403 in the cloud**: The rejected C3 request has reached the managed gateway in Switzerland North (without
  forwarding to a model, without content logging). The primary control is that on-prem apps only know the local
  endpoint; the cloud rejection is the second line of defence.
- **Models**: Observe lifecycles (`gpt-5.1` retirement 2027-07-13, `gpt-5.4-mini` 2027-09-21 per plan).
- **Developer tier**: no SLA, not for production.
- **API type**: The API is created as a regular HTTP API with an OpenAI-compatible operation; `llm-token-limit` and
  `llm-emit-token-metric` evaluate the OpenAI format of the responses. If behaviour differs, import the API
  as a "Language Model API" – verify.

## Security

- Use **synthetic data only**. No real patient data, no real AHV numbers, IBANs or names –
  not even "just for a quick test".
- **No secrets in the kit**: Gateway token (`onprem/.env`), environment values (`.citadel.env`) and REST Client keys
  (`requests/.env`) are in `.gitignore`; the token is never printed; Azure OpenAI keys exist only as secret
  named values in API Management.
- The demo uses **public endpoints** and key authentication for the local gateway – **delete the entire deployment
  after the demo** (`cleanup`), let gateway tokens expire or regenerate them.
- VM variant: SSH and port 8080 only from your own IP (`--allowed-ip`), password login disabled.
- Logs contain metadata only (no prompts/responses).

## Troubleshooting

| Symptom | Cause / remedy |
|---|---|
| Gateway not connected in the portal | Token expired or wrong → `./scripts/get-gateway-token.ps1`, then `docker compose up -d --force-recreate apim-gateway`; check outbound 443 to `<apim>.configuration.azure-api.net`; `docker compose logs apim-gateway`. |
| Local requests 404 | Gateway has not loaded the configuration yet (check status endpoint `/status-0123456789abcdef`) or the API is not assigned to the gateway. |
| C2/C0 from local gateway 401 | `CITADEL_USE_KEY_AUTH=false` with the local Docker variant (no managed identity) → use `true`, or use the VM variant (`-Stage Vm`), which authenticates with the VM identity through `imds-proxy`. |
| C2/C0 400 "unsupported parameter" | A model with different parameters was chosen → adjust named values `ch-reasoning-effort` / `eu-reasoning-effort`. |
| C2/C0 404 DeploymentNotFound | Deployment not ready yet or name changed → check named values `ch-deployment-name` / `eu-deployment-name`. |
| Local model very slow / timeout | The first call loads the model; warm-up call, smaller model or GPU; policy timeout is 120 s. |
| No 429 in step 6 | Raise/lower the budget: `CITADEL_TPM_BUDGET` (default 500) and redeploy. |
| KQL returns nothing | Wait for ingestion delay (a few minutes); check logger `appinsights-logger` and API diagnostics. |
| After the offline test `localhost:8080` does not respond | `docker compose restart apim-gateway` (port forwarding after reconnecting). |
| Deployment error on role assignment | Missing permission to assign roles (see prerequisites). |
| Deployment error on log category `GatewayLlmLogs` | Category not available in the chosen tier → set `CITADEL_ENABLE_LLM_LOGS=false` and redeploy. |
| Name already taken after redeployment | Soft delete → `cleanup --purge` or a different resource group (names depend on the resource group). |

## Sources

Checked on Microsoft Learn and in official repositories (as of end of November 2026):

**API Management – self-hosted gateway**
- Self-hosted gateway overview (tiers Developer/Premium, outbound 443, configuration every 10 s, "fail static", configuration backup): https://learn.microsoft.com/en-us/azure/api-management/self-hosted-gateway-overview
- Self-hosted gateway container settings (`config.service.endpoint`, `config.service.auth`): https://learn.microsoft.com/en-us/azure/api-management/self-hosted-gateway-settings-reference
- Deploy self-hosted gateway to Docker (image, ports 8080/8081; Docker for evaluation): https://learn.microsoft.com/en-us/azure/api-management/how-to-deploy-self-hosted-gateway-docker
- Self-hosted gateway on Kubernetes in production (token max. 30 days, backup path `/apim/config`, group 1001, health probe): https://learn.microsoft.com/en-us/azure/api-management/how-to-self-hosted-gateway-on-kubernetes-in-production
- Self-hosted gateway Azure Arc settings (Arc extension preview): https://learn.microsoft.com/en-us/azure/api-management/self-hosted-gateway-arc-reference
- Example with configuration backup: https://github.com/Azure/api-management-self-hosted-gateway/blob/main/examples/self-hosted-gateway-with-configuration-backup.yaml
- Gateway – Generate Token (REST, api-version 2024-05-01): https://learn.microsoft.com/en-us/rest/api/apimanagement/gateway/generate-token

**API Management – policies, monitoring, deployment**
- Policy reference with gateway support: https://learn.microsoft.com/en-us/azure/api-management/api-management-policies
- llm-token-limit: https://learn.microsoft.com/en-us/azure/api-management/llm-token-limit-policy
- llm-emit-token-metric: https://learn.microsoft.com/en-us/azure/api-management/llm-emit-token-metric-policy
- authentication-managed-identity (WorkloadIdentity on the self-hosted gateway): https://learn.microsoft.com/en-us/azure/api-management/authentication-managed-identity-policy
- trace: https://learn.microsoft.com/en-us/azure/api-management/trace-policy
- Policy expressions (`context.Deployment.Gateway.IsManaged`): https://learn.microsoft.com/en-us/azure/api-management/api-management-policy-expressions
- Application Insights integration (logger with connection string, custom metrics, not an audit system): https://learn.microsoft.com/en-us/azure/api-management/api-management-howto-app-insights
- Monitoring data reference (GatewayLogs, GatewayLlmLogs): https://learn.microsoft.com/en-us/azure/api-management/monitor-api-management-reference
- Tables ApiManagementGatewayLogs / ApiManagementGatewayLlmLog: https://learn.microsoft.com/en-us/azure/azure-monitor/reference/tables/apimanagementgatewaylogs and https://learn.microsoft.com/en-us/azure/azure-monitor/reference/tables/apimanagementgatewayllmlog
- Bicep reference service/diagnostics (largeLanguageModel): https://learn.microsoft.com/en-us/azure/templates/microsoft.apimanagement/service/diagnostics
- Quickstart CLI (Developer tier 30–40 minutes, not for production): https://learn.microsoft.com/en-us/azure/api-management/get-started-create-service-instance-cli

**Models (Microsoft Foundry / Azure OpenAI)**
- Region availability for Foundry Models sold by Azure: https://learn.microsoft.com/en-us/azure/foundry/foundry-models/concepts/models-sold-directly-by-azure-region-availability
- Model retirement schedule: https://learn.microsoft.com/en-us/azure/foundry/openai/concepts/model-retirement-schedule
- Model lifecycle and support policy: https://learn.microsoft.com/en-us/azure/foundry/openai/concepts/model-retirements
- v1 API (no api-version needed): https://learn.microsoft.com/en-us/azure/foundry/openai/api-version-lifecycle
- Reasoning models (max_completion_tokens, reasoning_effort): https://learn.microsoft.com/en-us/azure/foundry/openai/how-to/reasoning
- az cognitiveservices usage: https://learn.microsoft.com/en-us/cli/azure/cognitiveservices/usage

**Local / edge**
- Foundry Local CLI (preview; `foundry server start --port`): https://learn.microsoft.com/en-us/azure/foundry-local/reference/reference-cli
- Foundry Local GA (April 2026): https://devblogs.microsoft.com/foundry/foundry-local-ga/
- Foundry Local on Azure Local – What's new: https://learn.microsoft.com/en-us/azure/azure-sovereign-clouds/private/foundry-local/whats-new
- Sovereign Private Cloud at Ignite 2026 (Foundry Local on Azure Local GA): https://techcommunity.microsoft.com/blog/azurearcblog/whats-new-with-sovereign-private-cloud-at-microsoft-ignite-2026/4573886
- Ollama OpenAI compatibility: https://docs.ollama.com/api/openai-compatibility
- Ollama phi4-mini: https://ollama.com/library/phi4-mini
- Apertus on Azure (GPU VMs, vLLM): https://github.com/Azure-Samples/swiss-llm-quickstart and https://apertus-ai.org/docs/deploy/azure/

**Further building blocks**
- Content Safety containers (preview, retirement 30 April 2027): https://learn.microsoft.com/en-us/azure/ai-services/content-safety/how-to/containers/container-overview
- Azure AI Gateway – regions: https://learn.microsoft.com/en-us/azure/ai-gateway/region-availability
- Azure AI Gateway GA (Ignite 2026): https://techcommunity.microsoft.com/blog/IntegrationsonAzureBlog/azure-ai-gateway-is-now-generally-available-ship-faster-stay-in-control/4572644
