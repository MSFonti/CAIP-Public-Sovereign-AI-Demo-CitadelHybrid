# Variant: Foundry Local on the presentation laptop

By default the local model (class C3) runs in the `local-llm` container (Ollama, model `phi4-mini`).
This variant replaces the container with **Foundry Local** directly on the Windows or macOS laptop.
It is closer to the production picture (Foundry Local on Azure Local) but remains a **simulation**:
a laptop is not an Azure Local.

> Status (as of end of November 2026, verify before use):
> Foundry Local has been generally available since April 2026 (SDK, Windows/macOS/Linux); the **Foundry Local CLI**
> is still **preview** according to Microsoft Learn. **Foundry Local on Azure Local** was announced as generally
> available at Ignite 2026.

## 1. Install and verify

```bash
# Windows
winget install Microsoft.FoundryLocal
# macOS (Apple Silicon)
brew tap microsoft/foundrylocal
brew install foundrylocal

foundry --version
foundry --help
```

## 2. Choose a model

```bash
foundry model list --type chat
```

Choose a small model, e.g. the alias `phi-4-mini` (check the name in the list). An alias automatically selects
the matching variant for CPU, GPU or NPU.

## 3. Start the server on a fixed port

Otherwise Foundry Local assigns a dynamic port on every start. The gateway needs a fixed port:

```bash
foundry server start --port 39839 --idle-timeout 0
# if the service is already running:
foundry server restart --port 39839 --idle-timeout 0
foundry server status          # shows the local endpoint URL
```

## 4. Load the model and determine the model ID

```bash
foundry model load phi-4-mini
foundry model list --loaded --verbose     # note the "Model ID" column
```

Test from the laptop (OpenAI-compatible endpoint):

```bash
curl -s http://localhost:39839/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"<MODEL-ID>","messages":[{"role":"user","content":"Sag Hallo auf Deutsch."}],"max_tokens":50}'
```

## 5. Check reachability from the gateway container

The gateway container reaches the laptop via `host.docker.internal` (Docker Desktop; on Linux
`docker-compose.yml` sets `extra_hosts: host.docker.internal:host-gateway` for this):

```bash
docker ps --filter name=apim-gateway        # is the gateway running?
docker run --rm --network hybrid-citadel_wan curlimages/curl -s http://host.docker.internal:39839/v1/models
```

If the call does not respond, check the laptop firewall and the binding of the Foundry Local service
(`foundry server status`).

## 6. Switch API Management to Foundry Local

**Option A – redeploy** (recommended, stays "policy as code"):

```powershell
$env:CITADEL_LOCAL_LLM_URL = 'http://host.docker.internal:39839/v1'
$env:CITADEL_LOCAL_MODEL = '<MODEL-ID>'
./scripts/deploy.ps1 -Stage Platform -SkipPreflight
```

**Option B – quick via Azure CLI** (values from `.citadel.env`):

```powershell
$cfg = Get-Content .citadel.env | Where-Object { $_ -match '=' } | ConvertFrom-StringData
az apim nv update -g $cfg.CITADEL_RESOURCE_GROUP --service-name $cfg.CITADEL_APIM_NAME `
  --named-value-id local-model-name --value '<MODEL-ID>'
$subId = az account show --query id -o tsv
$body = '{"properties":{"url":"http://host.docker.internal:39839/v1"}}'
az rest --method patch `
  --url "https://management.azure.com/subscriptions/$subId/resourceGroups/$($cfg.CITADEL_RESOURCE_GROUP)/providers/Microsoft.ApiManagement/service/$($cfg.CITADEL_APIM_NAME)/backends/local-llm?api-version=2024-05-01" `
  --headers "If-Match=*" --body $body
```

The self-hosted gateway picks up the new configuration within a few seconds (polling every 10 s).
The Ollama container is no longer needed afterwards: `docker compose stop ollama`.

## 7. Offline test in this variant

`host.docker.internal` is reached via the gateway's `wan` network. A `docker network disconnect` would therefore
also cut off Foundry Local. For the offline test in this variant, **switch off the laptop's Wi-Fi/network**
instead: the gateway loses Azure but still reaches Foundry Local. C3 keeps working, C2/C0
fail cleanly with 503.

## Option: Apertus (Swiss open-weight model)

Where enough GPU power is available, **Apertus (8B)** from the Swiss AI Initiative can be used as the local model,
e.g. via an OpenAI-compatible vLLM server (`http://<host>:8000/v1`).
The project documents operation on your own Azure GPU VMs (e.g. `Standard_NC24ads_A100_v4` for 8B) in the repository
[Azure-Samples/swiss-llm-quickstart](https://github.com/Azure-Samples/swiss-llm-quickstart);
newer Apertus versions require an adapted vLLM container according to the project documentation.
Apertus is **not** assumed here to be a serverless Foundry model in Switzerland North.
Switch as in step 6 (`CITADEL_LOCAL_LLM_URL`, `CITADEL_LOCAL_MODEL`).
