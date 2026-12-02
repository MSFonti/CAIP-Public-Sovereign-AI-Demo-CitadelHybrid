// Azure AI Services (Microsoft Foundry) / Azure OpenAI account with one chat model deployment.
// Used twice: Switzerland North (regional "Standard") and an EU region ("DataZoneStandard").

@description('Account name; also used as custom subdomain (globally unique).')
@minLength(2)
@maxLength(64)
param name string

@description('Azure region of the account. Inference location depends on the deployment SKU.')
param location string

@description('Account kind: AIServices (Microsoft Foundry resource) or OpenAI (classic Azure OpenAI).')
@allowed([
  'AIServices'
  'OpenAI'
])
param kind string = 'AIServices'

@description('Disable key-based authentication. Keep false while the self-hosted gateway (Docker demo) authenticates with a key.')
param disableLocalAuth bool

@description('Name of the model deployment (used as "model" in v1 API calls).')
param deploymentName string

@description('Model name, for example gpt-5.1.')
param modelName string

@description('Model version, for example 2025-11-13.')
param modelVersion string

@description('Deployment type: Standard = regional processing; DataZoneStandard = processing within the Microsoft data zone (EU).')
@allowed([
  'Standard'
  'DataZoneStandard'
  'GlobalStandard'
])
param deploymentSku string

@description('Capacity in units of 1,000 tokens per minute.')
@minValue(1)
param capacity int

@description('Resource ID of the Log Analytics workspace for diagnostic settings.')
param logAnalyticsId string

@description('Tags applied to all resources.')
param tags object = {}

resource account 'Microsoft.CognitiveServices/accounts@2024-10-01' = {
  name: name
  location: location
  tags: tags
  kind: kind
  sku: {
    name: 'S0'
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    customSubDomainName: name
    disableLocalAuth: disableLocalAuth
    // Demo: public endpoint. Production: private endpoint + ExpressRoute/VPN, publicNetworkAccess Disabled,
    // customer-managed keys (encryption.keySource Microsoft.KeyVault).
    publicNetworkAccess: 'Enabled'
    networkAcls: {
      defaultAction: 'Allow'
    }
  }
}

resource deployment 'Microsoft.CognitiveServices/accounts/deployments@2024-10-01' = {
  parent: account
  name: deploymentName
  sku: {
    name: deploymentSku
    capacity: capacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: modelName
      version: modelVersion
    }
    versionUpgradeOption: 'OnceCurrentVersionExpired'
    raiPolicyName: 'Microsoft.DefaultV2'
  }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: account
  name: 'to-log-analytics'
  properties: {
    workspaceId: logAnalyticsId
    logs: [
      {
        categoryGroup: 'allLogs'
        enabled: true
      }
    ]
    metrics: [
      {
        category: 'AllMetrics'
        enabled: true
      }
    ]
  }
}

output id string = account.id
output name string = account.name
output location string = account.location
output deploymentName string = deployment.name
@description('Base URL of the Azure OpenAI v1 API (no api-version needed); APIM appends /chat/completions.')
output openAiV1BaseUrl string = 'https://${account.properties.customSubDomainName}.openai.azure.com/openai/v1'
