// Azure API Management (control plane in Switzerland North) + loggers + resource logs to Log Analytics.

@description('Name of the API Management instance (globally unique).')
@minLength(1)
@maxLength(50)
param name string

@description('Azure region of the API Management instance (control plane and managed gateway).')
param location string

@description('Tier. Developer supports the self-hosted gateway for non-production use (no SLA); Premium for production.')
@allowed([
  'Developer'
  'Premium'
])
param sku string = 'Developer'

@description('Publisher e-mail (required by API Management, receives system notifications).')
param publisherEmail string

@description('Publisher / organisation name.')
param publisherName string

@description('Name of the existing Application Insights component (same resource group).')
param appInsightsName string

@description('Resource ID of the Log Analytics workspace.')
param logAnalyticsId string

@description('Send LLM gateway logs (token usage, category GatewayLlmLogs) to Log Analytics.')
param enableLlmLogs bool = true

@description('Tags applied to all resources.')
param tags object = {}

var gatewayLogCategories = enableLlmLogs ? [
  'GatewayLogs'
  'GatewayLlmLogs'
] : [
  'GatewayLogs'
]

resource appInsights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: appInsightsName
}

resource apim 'Microsoft.ApiManagement/service@2024-05-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: sku
    capacity: 1
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    publisherEmail: publisherEmail
    publisherName: publisherName
    publicNetworkAccess: 'Enabled'
  }
}

// Application Insights logger with connection string. A managed identity for telemetry is not used
// because the self-hosted gateway (outside Azure) shares this logger.
resource appInsightsLogger 'Microsoft.ApiManagement/service/loggers@2024-05-01' = {
  parent: apim
  name: 'appinsights-logger'
  properties: {
    loggerType: 'applicationInsights'
    description: 'Application Insights: evidence for both gateways (managed + self-hosted)'
    resourceId: appInsights.id
    isBuffered: true
    credentials: {
      connectionString: appInsights.properties.ConnectionString
    }
  }
}

// Logger used by API-level "azuremonitor" diagnostics (resource logs of the managed gateway).
resource azureMonitorLogger 'Microsoft.ApiManagement/service/loggers@2024-05-01' = {
  parent: apim
  name: 'azuremonitor'
  properties: {
    loggerType: 'azureMonitor'
    isBuffered: true
  }
}

// Resource logs of the managed gateway (resource-specific tables ApiManagementGatewayLogs and
// ApiManagementGatewayLlmLog). The self-hosted gateway reports via Application Insights and metrics.
resource diagnosticSettings 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: apim
  name: 'to-log-analytics'
  properties: {
    workspaceId: logAnalyticsId
    logAnalyticsDestinationType: 'Dedicated'
    logs: [for category in gatewayLogCategories: {
      category: category
      enabled: true
    }]
    metrics: [
      {
        category: 'AllMetrics'
        enabled: true
      }
    ]
  }
}

output name string = apim.name
output id string = apim.id
output principalId string = apim.identity.principalId
output gatewayUrl string = apim.properties.gatewayUrl
@description('Configuration endpoint for the self-hosted gateway (config.service.endpoint).')
output configurationEndpoint string = '${apim.name}.configuration.azure-api.net'
