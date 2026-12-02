// =================================================================================================
// Hybrid AI Citadel demo kit (resource-group scope)
// Control plane in Azure Switzerland North: API Management (managed gateway + self-hosted gateway
// resource), two Azure OpenAI / AI Services accounts (CH regional, EU Data Zone), Log Analytics,
// Application Insights. Optional: Ubuntu VM that simulates the hospital data centre.
// SYNTHETIC DATA ONLY. Not for production.
// =================================================================================================
targetScope = 'resourceGroup'

// ----- General -----
@description('Region of the control plane (API Management, monitoring, C2 model). Default: Switzerland North.')
param location string = resourceGroup().location

@description('EU region for the C0/C1 Data Zone deployment.')
param euLocation string = 'swedencentral'

@description('Short prefix for resource names (lowercase letters and digits).')
@minLength(3)
@maxLength(10)
param namePrefix string = 'citadel'

@description('Tags applied to all resources.')
param tags object = {
  workload: 'hybrid-citadel-demo'
  'data-classification': 'synthetic-only'
  lifecycle: 'delete-after-demo'
}

// ----- API Management -----
@description('API Management tier. Developer: self-hosted gateway for non-production, no SLA. Premium: production.')
@allowed([
  'Developer'
  'Premium'
])
param apimSku string = 'Developer'

@description('Publisher e-mail for API Management (system notifications).')
param apimPublisherEmail string

@description('Publisher name for API Management.')
param apimPublisherName string = 'Hybrid Citadel Demo'

@description('LLM gateway logs (token usage, no prompts) to Log Analytics. Set false if the category is not available for the chosen tier.')
param enableLlmLogs bool = true

@description('Name of the self-hosted gateway resource (simulated hospital data centre).')
param selfHostedGatewayName string = 'spital-rz-gateway'

// ----- Models -----
@description('Account kind for both model accounts.')
@allowed([
  'AIServices'
  'OpenAI'
])
param aiServicesKind string = 'AIServices'

@description('C2 model in Switzerland North (regional Standard). Check region availability before changing.')
param chModelName string = 'gpt-5.1'

@description('Version of the C2 model.')
param chModelVersion string = '2025-11-13'

@description('Deployment type of the C2 model. Standard = processing in the deployment region; DataZoneStandard = processing within the EU data zone (use where Standard is not offered, e.g. westeurope).')
@allowed([
  'Standard'
  'DataZoneStandard'
])
param chDeploymentSku string = 'Standard'

@description('Capacity of the C2 deployment in 1,000 TPM units.')
@minValue(1)
param chCapacity int = 10

@description('reasoning_effort for the C2 model (gpt-5.1 supports none).')
param chReasoningEffort string = 'none'

@description('C0/C1 model in the EU region (DataZoneStandard).')
param euModelName string = 'gpt-5.4-mini'

@description('Version of the C0/C1 model.')
param euModelVersion string = '2026-03-17'

@description('Deployment type of the C0/C1 model. DataZoneStandard = processing within the EU data zone.')
@allowed([
  'DataZoneStandard'
])
param euDeploymentSku string = 'DataZoneStandard'

@description('Capacity of the C0/C1 deployment in 1,000 TPM units.')
@minValue(1)
param euCapacity int = 10

@description('reasoning_effort for the C0/C1 model.')
param euReasoningEffort string = 'low'

@description('true: account keys are stored as secret named values so the self-hosted gateway (Docker) can call Azure OpenAI; key auth stays enabled. false: disableLocalAuth=true, only the managed gateway (managed identity) can reach the cloud models.')
param useKeyAuthForSelfHostedGateway bool = true

// ----- Local model (as seen from the self-hosted gateway) -----
@description('OpenAI-compatible base URL of the local model, reachable only from the self-hosted gateway network.')
param localLlmBaseUrl string = 'http://local-llm:11434/v1'

@description('Local model name (Ollama tag, or Foundry Local model id).')
param localModelName string = 'phi4-mini'

// ----- Access contracts -----
@description('Token budget per minute for the access contract "klinik-assistent".')
@minValue(100)
param klinikTokensPerMinute int = 20000

@description('Token budget per minute for the access contract "budget-demo" (small on purpose, demonstrates 429).')
@minValue(100)
param budgetDemoTokensPerMinute int = 500

// ----- Optional simulated hospital data centre VM -----
@description('Deploy an Ubuntu VM in a separate VNet that runs the on-prem stack (simulation, not Azure Local).')
param deployOnPremSimVm bool = false

@description('Gateway token for the VM (value from gateways/generateToken). Required when deployOnPremSimVm is true.')
@secure()
param gatewayToken string = ''

@description('SSH public key for the VM. Required when deployOnPremSimVm is true.')
param vmSshPublicKey string = ''

@description('Public IP/CIDR allowed to reach SSH and port 8080 of the VM. Required when deployOnPremSimVm is true.')
param vmAllowedSourceAddressPrefix string = ''

@description('VM size for the simulation VM.')
param vmSize string = 'Standard_D4s_v5'

@description('Container image tag of the self-hosted gateway on the VM.')
param gatewayImageTag string = 'v2'

// ----- Names -----
var suffix = uniqueString(resourceGroup().id)
var apimName = '${namePrefix}-apim-${suffix}'
var logAnalyticsName = '${namePrefix}-law-${suffix}'
var appInsightsName = '${namePrefix}-appi-${suffix}'
var chAccountName = '${namePrefix}-ch-${suffix}'
var euAccountName = '${namePrefix}-eu-${suffix}'
var chDeploymentName = '${chModelName}-ch'
var euDeploymentName = '${euModelName}-eu'

module monitoring 'modules/monitoring.bicep' = {
  name: 'citadel-monitoring'
  params: {
    location: location
    logAnalyticsName: logAnalyticsName
    appInsightsName: appInsightsName
    tags: tags
  }
}

module aiCh 'modules/ai-services.bicep' = {
  name: 'citadel-ai-ch'
  params: {
    name: chAccountName
    location: location
    kind: aiServicesKind
    disableLocalAuth: !useKeyAuthForSelfHostedGateway
    deploymentName: chDeploymentName
    modelName: chModelName
    modelVersion: chModelVersion
    deploymentSku: chDeploymentSku
    capacity: chCapacity
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    tags: tags
  }
}

module aiEu 'modules/ai-services.bicep' = {
  name: 'citadel-ai-eu'
  params: {
    name: euAccountName
    location: euLocation
    kind: aiServicesKind
    disableLocalAuth: !useKeyAuthForSelfHostedGateway
    deploymentName: euDeploymentName
    modelName: euModelName
    modelVersion: euModelVersion
    deploymentSku: euDeploymentSku
    capacity: euCapacity
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    tags: tags
  }
}

module apim 'modules/apim.bicep' = {
  name: 'citadel-apim'
  params: {
    name: apimName
    location: location
    sku: apimSku
    publisherEmail: apimPublisherEmail
    publisherName: apimPublisherName
    appInsightsName: monitoring.outputs.appInsightsName
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    enableLlmLogs: enableLlmLogs
    tags: tags
  }
}

module rbacCh 'modules/role-assignment.bicep' = {
  name: 'citadel-rbac-ch'
  params: {
    aiAccountName: aiCh.outputs.name
    principalId: apim.outputs.principalId
  }
}

module rbacEu 'modules/role-assignment.bicep' = {
  name: 'citadel-rbac-eu'
  params: {
    aiAccountName: aiEu.outputs.name
    principalId: apim.outputs.principalId
  }
}

module aiGateway 'modules/apim-ai-gateway.bicep' = {
  name: 'citadel-apim-ai-gateway'
  params: {
    apimName: apim.outputs.name
    chAccountName: aiCh.outputs.name
    euAccountName: aiEu.outputs.name
    chBaseUrl: aiCh.outputs.openAiV1BaseUrl
    euBaseUrl: aiEu.outputs.openAiV1BaseUrl
    chDeploymentName: aiCh.outputs.deploymentName
    euDeploymentName: aiEu.outputs.deploymentName
    chZone: '${aiCh.outputs.location}, ${chDeploymentSku == 'DataZoneStandard' ? 'EU data zone' : 'regional'}'
    euZone: '${aiEu.outputs.location}, ${euDeploymentSku == 'DataZoneStandard' ? 'EU data zone' : 'regional'}'
    chReasoningEffort: chReasoningEffort
    euReasoningEffort: euReasoningEffort
    localLlmBaseUrl: localLlmBaseUrl
    localModelName: localModelName
    selfHostedGatewayName: selfHostedGatewayName
    useKeyAuthForSelfHostedGateway: useKeyAuthForSelfHostedGateway
    klinikTokensPerMinute: klinikTokensPerMinute
    budgetDemoTokensPerMinute: budgetDemoTokensPerMinute
    enableLlmLogs: enableLlmLogs
  }
  dependsOn: [
    rbacCh
    rbacEu
  ]
}

module onPremSimVm 'modules/onprem-sim-vm.bicep' = if (deployOnPremSimVm) {
  name: 'citadel-onprem-sim-vm'
  params: {
    location: location
    namePrefix: namePrefix
    vmSize: vmSize
    sshPublicKey: vmSshPublicKey
    allowedSourceAddressPrefix: vmAllowedSourceAddressPrefix
    apimConfigurationEndpoint: apim.outputs.configurationEndpoint
    gatewayToken: gatewayToken
    localModelName: localModelName
    gatewayImageTag: gatewayImageTag
    tags: tags
  }
  dependsOn: [
    aiGateway
  ]
}

// Without account keys the self-hosted gateway calls the cloud models with the token of the VM managed identity.
module rbacVmCh 'modules/role-assignment.bicep' = if (deployOnPremSimVm && !useKeyAuthForSelfHostedGateway) {
  name: 'citadel-rbac-vm-ch'
  params: {
    aiAccountName: aiCh.outputs.name
    principalId: onPremSimVm.?outputs.vmPrincipalId ?? ''
  }
}

module rbacVmEu 'modules/role-assignment.bicep' = if (deployOnPremSimVm && !useKeyAuthForSelfHostedGateway) {
  name: 'citadel-rbac-vm-eu'
  params: {
    aiAccountName: aiEu.outputs.name
    principalId: onPremSimVm.?outputs.vmPrincipalId ?? ''
  }
}

module rbacVmLogs 'modules/log-reader-role.bicep' = if (deployOnPremSimVm) {
  name: 'citadel-rbac-vm-logs'
  params: {
    workspaceName: monitoring.outputs.logAnalyticsName
    principalId: onPremSimVm.?outputs.vmPrincipalId ?? ''
  }
}

// ----- Outputs (no secrets) -----
output apimName string = apim.outputs.name
output apimGatewayUrl string = apim.outputs.gatewayUrl
output apimConfigurationEndpoint string = apim.outputs.configurationEndpoint
output selfHostedGatewayName string = aiGateway.outputs.selfHostedGatewayName
output apiPath string = aiGateway.outputs.apiPath
output subscriptionKlinik string = aiGateway.outputs.subscriptionKlinik
output subscriptionBudget string = aiGateway.outputs.subscriptionBudget
output logAnalyticsWorkspaceName string = monitoring.outputs.logAnalyticsName
output logAnalyticsCustomerId string = monitoring.outputs.logAnalyticsCustomerId
output appInsightsName string = monitoring.outputs.appInsightsName
output aiChAccountName string = aiCh.outputs.name
output aiChLocation string = aiCh.outputs.location
output aiEuAccountName string = aiEu.outputs.name
output aiEuLocation string = aiEu.outputs.location
output chDeploymentName string = aiCh.outputs.deploymentName
output euDeploymentName string = aiEu.outputs.deploymentName
output zoneC2 string = '${aiCh.outputs.location}, ${chDeploymentSku == 'DataZoneStandard' ? 'EU data zone' : 'regional'}'
output zoneC0 string = '${aiEu.outputs.location}, ${euDeploymentSku == 'DataZoneStandard' ? 'EU data zone' : 'regional'}'
output zoneControlPlane string = location
output vmPublicIp string = onPremSimVm.?outputs.publicIpAddress ?? ''
output vmNsgName string = onPremSimVm.?outputs.nsgName ?? ''
output vmSshTarget string = onPremSimVm.?outputs.sshTarget ?? ''
