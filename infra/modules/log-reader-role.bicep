// Grants the simulation VM managed identity read access to the Log Analytics workspace
// (the demo frontend reads the decision records with the VM identity instead of a short-lived token).

@description('Name of the existing Log Analytics workspace (same resource group).')
param workspaceName string

@description('Object (principal) ID of the VM system-assigned managed identity.')
param principalId string

@description('Role definition ID. Default: Log Analytics Reader.')
param roleDefinitionId string = '73c42c96-874c-492b-b04d-ab87d138a893'

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' existing = {
  name: workspaceName
}

resource roleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: workspace
  name: guid(workspace.id, principalId, roleDefinitionId)
  properties: {
    principalId: principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleDefinitionId)
    description: 'Hybrid Citadel demo: simulation VM frontend reads decision records'
  }
}
