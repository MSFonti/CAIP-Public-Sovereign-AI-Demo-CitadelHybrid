// =================================================================================================
// Stage 1 "Foundation": everything the Citadel needs before API Management exists.
// Monitoring (Log Analytics + Application Insights) and the two model accounts with deployments.
// Resource names and parameters are identical to main.bicep, so the later full deployment
// (Stage 2 "Platform") finds these resources unchanged and only adds API Management and the gateway.
// SYNTHETIC DATA ONLY. Not for production.
// =================================================================================================
targetScope = 'resourceGroup'

param location string = resourceGroup().location
param euLocation string = 'swedencentral'

@minLength(3)
@maxLength(10)
param namePrefix string = 'citadel'

param tags object = {
  workload: 'hybrid-citadel-demo'
  'data-classification': 'synthetic-only'
  lifecycle: 'delete-after-demo'
}

@allowed([
  'AIServices'
  'OpenAI'
])
param aiServicesKind string = 'AIServices'
param chModelName string = 'gpt-5.1'
param chModelVersion string = '2025-11-13'
@allowed([
  'Standard'
  'DataZoneStandard'
])
param chDeploymentSku string = 'Standard'
@minValue(1)
param chCapacity int = 10
param euModelName string = 'gpt-5.4-mini'
param euModelVersion string = '2026-03-17'
@allowed([
  'DataZoneStandard'
])
param euDeploymentSku string = 'DataZoneStandard'
@minValue(1)
param euCapacity int = 10
param useKeyAuthForSelfHostedGateway bool = true

var suffix = uniqueString(resourceGroup().id)
var logAnalyticsName = '${namePrefix}-law-${suffix}'
var appInsightsName = '${namePrefix}-appi-${suffix}'
var chAccountName = '${namePrefix}-ch-${suffix}'
var euAccountName = '${namePrefix}-eu-${suffix}'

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
    deploymentName: '${chModelName}-ch'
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
    deploymentName: '${euModelName}-eu'
    modelName: euModelName
    modelVersion: euModelVersion
    deploymentSku: euDeploymentSku
    capacity: euCapacity
    logAnalyticsId: monitoring.outputs.logAnalyticsId
    tags: tags
  }
}

output logAnalyticsWorkspaceName string = monitoring.outputs.logAnalyticsName
output appInsightsName string = monitoring.outputs.appInsightsName
output aiChAccountName string = aiCh.outputs.name
output aiEuAccountName string = aiEu.outputs.name
output chDeploymentName string = aiCh.outputs.deploymentName
output euDeploymentName string = aiEu.outputs.deploymentName
