// Grants the API Management managed identity data-plane access to one Azure OpenAI / AI Services account.

@description('Name of the existing AI Services / Azure OpenAI account (same resource group).')
param aiAccountName string

@description('Object (principal) ID of the API Management system-assigned managed identity.')
param principalId string

@description('Role definition ID. Default: Cognitive Services OpenAI User.')
param roleDefinitionId string = '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd'

resource account 'Microsoft.CognitiveServices/accounts@2024-10-01' existing = {
  name: aiAccountName
}

resource roleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: account
  name: guid(account.id, principalId, roleDefinitionId)
  properties: {
    principalId: principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleDefinitionId)
    description: 'Hybrid Citadel demo: API Management managed gateway calls Azure OpenAI with its managed identity'
  }
}

output roleAssignmentId string = roleAssignment.id
