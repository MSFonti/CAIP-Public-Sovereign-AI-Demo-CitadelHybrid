// Hybrid Citadel configuration inside API Management:
// named values, backends, the "healthcare-ai" API (OpenAI-compatible chat completions), policy as code,
// access contracts (products + subscriptions), the self-hosted gateway and diagnostics.

@description('Name of the existing API Management instance.')
param apimName string

@description('Name of the AI Services account of the C2 model.')
param chAccountName string

@description('Name of the AI Services account in the EU region (C0/C1).')
param euAccountName string

@description('Azure OpenAI v1 base URL of the C2 account, e.g. https://<name>.openai.azure.com/openai/v1')
param chBaseUrl string

@description('Azure OpenAI v1 base URL for the EU Data Zone account.')
param euBaseUrl string

@description('Deployment name of the C2 model.')
param chDeploymentName string

@description('Deployment name of the EU Data Zone deployment.')
param euDeploymentName string

@description('Where the C2 model is processed as deployed, e.g. "westeurope, EU data zone" or "switzerlandnorth, regional".')
param chZone string

@description('Where the C0/C1 model is processed as deployed.')
param euZone string

@description('reasoning_effort sent to the C2 model (gpt-5.1 supports "none").')
param chReasoningEffort string

@description('reasoning_effort sent to the EU Data Zone model.')
param euReasoningEffort string

@description('Base URL of the local OpenAI-compatible model as seen FROM THE SELF-HOSTED GATEWAY (Docker network alias).')
param localLlmBaseUrl string

@description('Model name of the local runtime (Ollama tag or Foundry Local model id).')
param localModelName string

@description('Name of the self-hosted gateway resource.')
param selfHostedGatewayName string

@description('Store account keys in secret named values for the self-hosted gateway (Docker demo).')
param useKeyAuthForSelfHostedGateway bool

@description('Token budget (tokens per minute) of the access contract "klinik-assistent".')
param klinikTokensPerMinute int

@description('Token budget (tokens per minute) of the access contract "budget-demo" (deliberately tiny).')
param budgetDemoTokensPerMinute int

@description('Enable LLM logs (token usage, no message content) in the API-level Azure Monitor diagnostic.')
param enableLlmLogs bool = true

@description('Audience for the optional Entra ID validation block in the policy.')
param entraAudience string = 'api://hybrid-citadel-demo'

var apiName = 'healthcare-ai'

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = {
  name: apimName
}

resource chAccount 'Microsoft.CognitiveServices/accounts@2024-10-01' existing = {
  name: chAccountName
}

resource euAccount 'Microsoft.CognitiveServices/accounts@2024-10-01' existing = {
  name: euAccountName
}

resource appInsightsLogger 'Microsoft.ApiManagement/service/loggers@2024-05-01' existing = {
  parent: apim
  name: 'appinsights-logger'
}

resource azureMonitorLogger 'Microsoft.ApiManagement/service/loggers@2024-05-01' existing = {
  parent: apim
  name: 'azuremonitor'
}

// ---------------------------------------------------------------------------------------------
// Named values (referenced in policies/api-healthcare-ai.xml as {{name}})
// ---------------------------------------------------------------------------------------------
resource nvLocalModel 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'local-model-name'
  properties: {
    displayName: 'local-model-name'
    value: localModelName
    secret: false
  }
}

resource nvChDeployment 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'ch-deployment-name'
  properties: {
    displayName: 'ch-deployment-name'
    value: chDeploymentName
    secret: false
  }
}

resource nvEuDeployment 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'eu-deployment-name'
  properties: {
    displayName: 'eu-deployment-name'
    value: euDeploymentName
    secret: false
  }
}

resource nvChEffort 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'ch-reasoning-effort'
  properties: {
    displayName: 'ch-reasoning-effort'
    value: chReasoningEffort
    secret: false
  }
}

resource nvEuEffort 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'eu-reasoning-effort'
  properties: {
    displayName: 'eu-reasoning-effort'
    value: euReasoningEffort
    secret: false
  }
}

// Auth mode of the self-hosted gateway towards the cloud models: account key, or token of the VM managed identity (IMDS).
resource nvSelfHostedAuth 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'self-hosted-auth'
  properties: {
    displayName: 'self-hosted-auth'
    value: useKeyAuthForSelfHostedGateway ? 'key' : 'imds'
    secret: false
  }
}

// Secret named values: account keys for the self-hosted gateway. Never hard-coded, read at deployment time.
resource nvChKey 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'aoai-ch-key'
  properties: {
    displayName: 'aoai-ch-key'
    secret: true
    value: useKeyAuthForSelfHostedGateway ? chAccount.listKeys().key1 : 'key-auth-disabled'
  }
}

resource nvEuKey 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'aoai-eu-key'
  properties: {
    displayName: 'aoai-eu-key'
    secret: true
    value: useKeyAuthForSelfHostedGateway ? euAccount.listKeys().key1 : 'key-auth-disabled'
  }
}

// Used only by the (commented) validate-azure-ad-token block; created so the policy can be enabled without redeploying.
resource nvTenant 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'entra-tenant-id'
  properties: {
    displayName: 'entra-tenant-id'
    value: tenant().tenantId
    secret: false
  }
}

resource nvAudience 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'entra-audience'
  properties: {
    displayName: 'entra-audience'
    value: entraAudience
    secret: false
  }
}

// ---------------------------------------------------------------------------------------------
// Backends
// ---------------------------------------------------------------------------------------------
resource backendCh 'Microsoft.ApiManagement/service/backends@2024-05-01' = {
  parent: apim
  name: 'foundry-ch-north'
  properties: {
    title: 'Azure OpenAI (${chZone}) - C2'
    description: 'Inference is processed in: ${chZone}. Production: private endpoint, customer-managed keys.'
    protocol: 'http'
    url: chBaseUrl
    tls: {
      validateCertificateChain: true
      validateCertificateName: true
    }
  }
}

resource backendEu 'Microsoft.ApiManagement/service/backends@2024-05-01' = {
  parent: apim
  name: 'foundry-eu-datazone'
  properties: {
    title: 'Azure OpenAI (${euZone}) - C0/C1'
    description: 'Inference is processed in: ${euZone}.'
    protocol: 'http'
    url: euBaseUrl
    tls: {
      validateCertificateChain: true
      validateCertificateName: true
    }
  }
}

resource backendLocal 'Microsoft.ApiManagement/service/backends@2024-05-01' = {
  parent: apim
  name: 'local-llm'
  properties: {
    title: 'Local OpenAI-compatible model (on premises) - C3'
    description: 'Reachable only from the self-hosted gateway network (demo: Ollama container; production: Foundry Local on Azure Local).'
    protocol: 'http'
    url: localLlmBaseUrl
  }
}

// ---------------------------------------------------------------------------------------------
// API "healthcare-ai": one OpenAI-compatible entry point for all apps and agents
// ---------------------------------------------------------------------------------------------
resource api 'Microsoft.ApiManagement/service/apis@2024-05-01' = {
  parent: apim
  name: apiName
  properties: {
    displayName: 'Healthcare AI (Hybrid Citadel)'
    description: 'OpenAI-compatible chat completions. Routing by data class: C3 local, C2 ${chZone}, C0/C1 ${euZone}.'
    path: 'ai'
    // http is needed for the self-hosted gateway on port 8080 inside the hospital network (demo).
    protocols: [
      'http'
      'https'
    ]
    // Fail-safe default backend = local model (the policy always sets the backend explicitly).
    serviceUrl: localLlmBaseUrl
    subscriptionRequired: true
    subscriptionKeyParameterNames: {
      header: 'api-key'
      query: 'api-key'
    }
    type: 'http'
  }
}

resource opChat 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = {
  parent: api
  name: 'chat-completions'
  properties: {
    displayName: 'Chat completions (OpenAI v1 format)'
    method: 'POST'
    urlTemplate: '/chat/completions'
    description: 'Send {"model":"auto","messages":[...]} plus header x-data-class (C0..C3). The gateway decides the target.'
    request: {
      headers: [
        {
          name: 'x-data-class'
          type: 'string'
          required: false
          description: 'Sensitivity label of the grounding data: C0, C1, C2, C3. Missing or unknown = C3.'
        }
      ]
    }
    responses: [
      {
        statusCode: 200
        description: 'Model response; headers x-citadel-* show class and route.'
      }
      {
        statusCode: 403
        description: 'C3 refused on the managed (cloud) gateway.'
      }
      {
        statusCode: 429
        description: 'Token budget of the access contract exceeded.'
      }
      {
        statusCode: 503
        description: 'Target backend unreachable (no silent re-routing).'
      }
    ]
  }
}

resource apiPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = {
  parent: api
  name: 'policy'
  properties: {
    format: 'xml'
    value: loadTextContent('../../policies/api-healthcare-ai.xml')
  }
  dependsOn: [
    nvLocalModel
    nvChDeployment
    nvEuDeployment
    nvChEffort
    nvEuEffort
    nvChKey
    nvEuKey
    nvTenant
    nvAudience
    backendCh
    backendEu
    backendLocal
  ]
}

// ---------------------------------------------------------------------------------------------
// Access contracts: products (token budget) + one subscription per demo caller
// ---------------------------------------------------------------------------------------------
var productPolicyTemplate = loadTextContent('../../policies/product-access-contract.xml')

resource productKlinik 'Microsoft.ApiManagement/service/products@2024-05-01' = {
  parent: apim
  name: 'klinik-assistent'
  properties: {
    displayName: 'Zugriffsvertrag Klinik-Assistent'
    description: 'On-prem clinical assistant (synthetic demo). Token budget per minute, all data classes.'
    subscriptionRequired: true
    approvalRequired: false
    state: 'published'
  }
}

resource productKlinikApi 'Microsoft.ApiManagement/service/products/apis@2024-05-01' = {
  parent: productKlinik
  name: api.name
}

resource productKlinikPolicy 'Microsoft.ApiManagement/service/products/policies@2024-05-01' = {
  parent: productKlinik
  name: 'policy'
  properties: {
    format: 'xml'
    value: replace(productPolicyTemplate, '__TOKENS_PER_MINUTE__', string(klinikTokensPerMinute))
  }
}

resource productBudget 'Microsoft.ApiManagement/service/products@2024-05-01' = {
  parent: apim
  name: 'budget-demo'
  properties: {
    displayName: 'Zugriffsvertrag Budget-Demo'
    description: 'Deliberately tiny token budget to demonstrate 429 Too Many Requests.'
    subscriptionRequired: true
    approvalRequired: false
    state: 'published'
  }
}

resource productBudgetApi 'Microsoft.ApiManagement/service/products/apis@2024-05-01' = {
  parent: productBudget
  name: api.name
}

resource productBudgetPolicy 'Microsoft.ApiManagement/service/products/policies@2024-05-01' = {
  parent: productBudget
  name: 'policy'
  properties: {
    format: 'xml'
    value: replace(productPolicyTemplate, '__TOKENS_PER_MINUTE__', string(budgetDemoTokensPerMinute))
  }
}

resource subKlinik 'Microsoft.ApiManagement/service/subscriptions@2024-05-01' = {
  parent: apim
  name: 'sub-klinik-assistent'
  properties: {
    displayName: 'Klinik-Assistent (Spital-RZ, synthetisch)'
    scope: productKlinik.id
    state: 'active'
    allowTracing: false
  }
}

resource subBudget 'Microsoft.ApiManagement/service/subscriptions@2024-05-01' = {
  parent: apim
  name: 'sub-budget-demo'
  properties: {
    displayName: 'Budget-Demo (synthetisch)'
    scope: productBudget.id
    state: 'active'
    allowTracing: false
  }
}

// ---------------------------------------------------------------------------------------------
// Self-hosted gateway "spital-rz-gateway" + API assignment.
// The API is also served by the managed gateway (every API is available there by default).
// ---------------------------------------------------------------------------------------------
resource gateway 'Microsoft.ApiManagement/service/gateways@2024-05-01' = {
  parent: apim
  name: selfHostedGatewayName
  properties: {
    description: 'Simulated hospital data centre (demo: Docker). Production: Azure Local with Arc-enabled AKS.'
    locationData: {
      name: 'Spital-Rechenzentrum (simuliert)'
      countryOrRegion: 'Switzerland'
    }
  }
}

resource gatewayApi 'Microsoft.ApiManagement/service/gateways/apis@2024-05-01' = {
  parent: gateway
  name: api.name
  properties: {
    provisioningState: 'created'
  }
}

// ---------------------------------------------------------------------------------------------
// Diagnostics: Application Insights (both gateways) + Azure Monitor resource logs (managed gateway).
// No request or response bodies are logged (bytes: 0); only decision headers.
// ---------------------------------------------------------------------------------------------
var loggedFrontendResponseHeaders = [
  'x-citadel-class'
  'x-citadel-declared'
  'x-citadel-reason'
  'x-citadel-route'
  'x-citadel-gateway'
  'x-citadel-request-id'
]

resource apiDiagnosticsAppInsights 'Microsoft.ApiManagement/service/apis/diagnostics@2024-05-01' = {
  parent: api
  name: 'applicationinsights'
  properties: {
    loggerId: appInsightsLogger.id
    alwaysLog: 'allErrors'
    httpCorrelationProtocol: 'W3C'
    logClientIp: false
    // Trace policies with severity information or higher are sent to Application Insights.
    verbosity: 'information'
    // Required for llm-emit-token-metric / custom metrics.
    metrics: true
    sampling: {
      samplingType: 'fixed'
      percentage: 100
    }
    frontend: {
      request: {
        headers: [
          'x-data-class'
        ]
        body: {
          bytes: 0
        }
      }
      response: {
        headers: loggedFrontendResponseHeaders
        body: {
          bytes: 0
        }
      }
    }
    backend: {
      request: {
        headers: []
        body: {
          bytes: 0
        }
      }
      response: {
        headers: []
        body: {
          bytes: 0
        }
      }
    }
  }
}

resource apiDiagnosticsAzureMonitor 'Microsoft.ApiManagement/service/apis/diagnostics@2025-09-01-preview' = {
  parent: api
  name: 'azuremonitor'
  properties: {
    loggerId: azureMonitorLogger.id
    alwaysLog: 'allErrors'
    logClientIp: false
    verbosity: 'information'
    sampling: {
      samplingType: 'fixed'
      percentage: 100
    }
    frontend: {
      request: {
        headers: [
          'x-data-class'
        ]
        body: {
          bytes: 0
        }
      }
      response: {
        headers: loggedFrontendResponseHeaders
        body: {
          bytes: 0
        }
      }
    }
    backend: {
      request: {
        headers: []
        body: {
          bytes: 0
        }
      }
      response: {
        headers: []
        body: {
          bytes: 0
        }
      }
    }
    // LLM logs (token usage) for the managed gateway. Prompt and completion messages are NOT logged:
    // "requests" / "responses" message logging is intentionally not configured.
    largeLanguageModel: {
      logs: enableLlmLogs ? 'enabled' : 'disabled'
    }
  }
}

output apiName string = api.name
output apiPath string = api.properties.path
output selfHostedGatewayName string = gateway.name
output subscriptionKlinik string = subKlinik.name
output subscriptionBudget string = subBudget.name
