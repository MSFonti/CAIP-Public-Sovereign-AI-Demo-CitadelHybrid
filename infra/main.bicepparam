// Parameters for main.bicep.
// Values come from environment variables (set by scripts/deploy.ps1) with safe defaults.
// No secrets, tenant IDs or subscription IDs are stored in this file.
using './main.bicep'

param location = readEnvironmentVariable('CITADEL_LOCATION', 'switzerlandnorth')
param euLocation = readEnvironmentVariable('CITADEL_EU_LOCATION', 'swedencentral')
param namePrefix = readEnvironmentVariable('CITADEL_PREFIX', 'citadel')

// API Management: Developer (no SLA, non-production) supports the self-hosted gateway; switch to Premium for production.
param apimSku = readEnvironmentVariable('CITADEL_APIM_SKU', 'Developer') == 'Premium' ? 'Premium' : 'Developer'
param apimPublisherEmail = readEnvironmentVariable('CITADEL_PUBLISHER_EMAIL', 'citadel-demo@example.com')
param apimPublisherName = readEnvironmentVariable('CITADEL_PUBLISHER_NAME', 'Hybrid Citadel Demo')
param selfHostedGatewayName = readEnvironmentVariable('CITADEL_GATEWAY_NAME', 'spital-rz-gateway')
param enableLlmLogs = bool(readEnvironmentVariable('CITADEL_ENABLE_LLM_LOGS', 'true'))

// Models (verify availability and quota per region before changing; see README "Modelle und Regionen").
param aiServicesKind = readEnvironmentVariable('CITADEL_AI_KIND', 'AIServices') == 'OpenAI' ? 'OpenAI' : 'AIServices'
param chModelName = readEnvironmentVariable('CITADEL_CH_MODEL', 'gpt-5.1')
param chModelVersion = readEnvironmentVariable('CITADEL_CH_MODEL_VERSION', '2025-11-13')
param chDeploymentSku = readEnvironmentVariable('CITADEL_CH_SKU', 'Standard') == 'DataZoneStandard' ? 'DataZoneStandard' : 'Standard'
param chCapacity = int(readEnvironmentVariable('CITADEL_CH_CAPACITY', '10'))
param chReasoningEffort = readEnvironmentVariable('CITADEL_CH_REASONING_EFFORT', 'none')
param euModelName = readEnvironmentVariable('CITADEL_EU_MODEL', 'gpt-5.4-mini')
param euModelVersion = readEnvironmentVariable('CITADEL_EU_MODEL_VERSION', '2026-03-17')
param euCapacity = int(readEnvironmentVariable('CITADEL_EU_CAPACITY', '10'))
param euReasoningEffort = readEnvironmentVariable('CITADEL_EU_REASONING_EFFORT', 'low')
param useKeyAuthForSelfHostedGateway = bool(readEnvironmentVariable('CITADEL_USE_KEY_AUTH', 'true'))

// Local model as seen from the self-hosted gateway container network.
param localLlmBaseUrl = readEnvironmentVariable('CITADEL_LOCAL_LLM_URL', 'http://local-llm:11434/v1')
param localModelName = readEnvironmentVariable('CITADEL_LOCAL_MODEL', 'phi4-mini')

// Access contracts (token budgets per minute).
param klinikTokensPerMinute = int(readEnvironmentVariable('CITADEL_TPM_KLINIK', '20000'))
param budgetDemoTokensPerMinute = int(readEnvironmentVariable('CITADEL_TPM_BUDGET', '500'))

// Optional simulated hospital data centre VM (off by default).
param deployOnPremSimVm = bool(readEnvironmentVariable('CITADEL_DEPLOY_VM', 'false'))
param gatewayToken = readEnvironmentVariable('CITADEL_GATEWAY_TOKEN', '')
param vmSshPublicKey = readEnvironmentVariable('CITADEL_VM_SSH_PUBLIC_KEY', '')
param vmAllowedSourceAddressPrefix = readEnvironmentVariable('CITADEL_VM_ALLOWED_SOURCE', '')
param vmSize = readEnvironmentVariable('CITADEL_VM_SIZE', 'Standard_D4s_v5')
param gatewayImageTag = readEnvironmentVariable('CITADEL_GATEWAY_IMAGE_TAG', 'v2')
