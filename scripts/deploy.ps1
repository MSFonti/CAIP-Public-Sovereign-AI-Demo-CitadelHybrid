#Requires -Version 7.2
<#
.SYNOPSIS
    Hybrid AI Citadel demo kit: staged deployment of the Azure control plane (Bicep) and the on-prem stack.

.DESCRIPTION
    Stages (run individually or together; completion is tracked in .citadel.state.json):
      0 Prerequisites  ./scripts/check-prerequisites.ps1
      1 Foundation     monitoring + both model accounts/deployments (infra/foundation.bicep)
      2 Platform       API Management, RBAC, gateway, policies, products (infra/main.bicep), .citadel.env, gateway token
      3 OnPrem         docker compose up (simulated hospital data centre on Docker)
      3 Vm             alternative to OnPrem: Ubuntu simulation VM in Azure (-WithVm)
      All              Foundation, Platform and OnPrem (or Vm with -WithVm)
    Writes .citadel.env (names/URLs, no secrets) and onprem/.env (gateway token, gitignored).
    Optional environment variables (see infra/main.bicepparam): CITADEL_PUBLISHER_EMAIL,
    CITADEL_APIM_SKU (Developer|Premium), CITADEL_CH_SKU (Standard|DataZoneStandard), CITADEL_CH_MODEL, CITADEL_EU_MODEL, CITADEL_LOCAL_MODEL ...

.EXAMPLE
    ./scripts/deploy.ps1 -Stage Foundation
.EXAMPLE
    ./scripts/deploy.ps1
    ./scripts/deploy.ps1 -ResourceGroup rg-citadel-demo -WithVm -SshPublicKeyFile ~/.ssh/id_ed25519.pub -AllowedIp 203.0.113.10/32
#>
[CmdletBinding()]
param(
    [ValidateSet('Foundation', 'Platform', 'OnPrem', 'Vm', 'All')]
    [string]$Stage = 'All',
    [string]$ResourceGroup = $(if ($env:CITADEL_RESOURCE_GROUP) { $env:CITADEL_RESOURCE_GROUP } else { 'rg-hybrid-citadel-demo' }),
    [string]$Location = $(if ($env:CITADEL_LOCATION) { $env:CITADEL_LOCATION } else { 'switzerlandnorth' }),
    [string]$EuLocation = $(if ($env:CITADEL_EU_LOCATION) { $env:CITADEL_EU_LOCATION } else { 'swedencentral' }),
    [switch]$WithVm,
    [string]$SshPublicKeyFile,
    [string]$AllowedIp,
    [ValidateRange(1, 29)]
    [int]$TokenDays = 7,
    [switch]$SkipPreflight,
    [switch]$StrictPreflight
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$KitDir = Split-Path -Parent $PSScriptRoot
$WorkDir = Join-Path $KitDir '.work'
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

. (Join-Path $PSScriptRoot 'lib.ps1')

$doFoundation = $Stage -in 'Foundation', 'All'
$doPlatform = $Stage -in 'Platform', 'All'
$doOnPrem = ($Stage -eq 'OnPrem') -or ($Stage -eq 'All' -and -not $WithVm)
$doVm = ($Stage -eq 'Vm') -or ($Stage -eq 'All' -and $WithVm)
if ($doVm) { $WithVm = $true }
Write-Info "Stufe(n): Foundation=$doFoundation Platform=$doPlatform OnPrem=$doOnPrem Vm=$doVm"
if ($doPlatform -or $doFoundation) { Assert-StageDone 'prerequisites' 'Bitte zuerst ./scripts/check-prerequisites.ps1 ausführen.' }
if ($doOnPrem -or $doVm) { Assert-StageDone 'platform' 'Bitte zuerst ./scripts/deploy.ps1 -Stage Platform ausführen.' }

if ($doOnPrem) {
    $OnPremDir = Join-Path $KitDir 'onprem'
    if (-not (Test-Path (Join-Path $OnPremDir '.env'))) { throw 'onprem/.env fehlt. Bitte ./scripts/get-gateway-token.ps1 ausführen.' }
    Write-Info 'Starte simuliertes Spital-RZ (docker compose up -d) ...'
    Push-Location $OnPremDir
    try {
        & docker compose up -d
        if ($LASTEXITCODE -ne 0) { throw 'docker compose up -d ist fehlgeschlagen.' }
        & docker compose ps
    }
    finally { Pop-Location }
    Set-StageDone 'onprem'
    Write-Ok 'Stufe OnPrem abgeschlossen. Modell-Download beobachten: cd onprem; docker compose logs -f model-pull'
    Write-Host '  Danach: ./scripts/demo.ps1'
    return
}

# ---------------------------------------------------------------------------------------------
# 1. Prerequisites
# ---------------------------------------------------------------------------------------------
if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'Azure CLI (az) nicht gefunden.' }
$null = az account show -o none 2>$null
if ($LASTEXITCODE -ne 0) { throw "Nicht bei Azure angemeldet. Bitte zuerst 'az login' ausführen." }
Write-Info "Subscription: $(az account show --query name -o tsv)"
Write-Info "Ressourcengruppe: $ResourceGroup ($Location), EU-Region: $EuLocation"

$null = az bicep version 2>$null
if ($LASTEXITCODE -ne 0) { Write-Info 'Bicep CLI wird installiert (az bicep install) ...'; Invoke-Az bicep install | Out-Null }

if ($WithVm) {
    if (-not $SshPublicKeyFile -or -not (Test-Path $SshPublicKeyFile)) { throw '-WithVm braucht -SshPublicKeyFile <Datei>.' }
    if (-not $AllowedIp) { throw '-WithVm braucht -AllowedIp <öffentliche IP/32> (SSH und Port 8080).' }
}

foreach ($ns in 'Microsoft.ApiManagement', 'Microsoft.CognitiveServices', 'Microsoft.OperationalInsights', 'Microsoft.Insights') {
    $state = az provider show -n $ns --query registrationState -o tsv 2>$null
    if ("$state" -ne 'Registered') { Write-Info "Registriere Resource Provider $ns ..."; Invoke-Az provider register -n $ns -o none | Out-Null }
}
Write-Warn 'Für die Rollenzuweisung (API Management -> Azure OpenAI) braucht Ihr Konto Owner, User Access Administrator oder Role Based Access Control Administrator auf der Ressourcengruppe.'

# Values for infra/main.bicepparam (readEnvironmentVariable)
$env:CITADEL_LOCATION = $Location
$env:CITADEL_EU_LOCATION = $EuLocation
if (-not $env:CITADEL_CH_MODEL) { $env:CITADEL_CH_MODEL = 'gpt-5.1' }
if (-not $env:CITADEL_CH_MODEL_VERSION) { $env:CITADEL_CH_MODEL_VERSION = '2025-11-13' }
if (-not $env:CITADEL_CH_CAPACITY) { $env:CITADEL_CH_CAPACITY = '10' }
if (-not $env:CITADEL_CH_SKU) { $env:CITADEL_CH_SKU = 'Standard' }
if (-not $env:CITADEL_EU_MODEL) { $env:CITADEL_EU_MODEL = 'gpt-5.4-mini' }
if (-not $env:CITADEL_EU_MODEL_VERSION) { $env:CITADEL_EU_MODEL_VERSION = '2026-03-17' }
if (-not $env:CITADEL_EU_CAPACITY) { $env:CITADEL_EU_CAPACITY = '10' }
$env:CITADEL_DEPLOY_VM = 'false'
$env:CITADEL_GATEWAY_TOKEN = ''

# ---------------------------------------------------------------------------------------------
# 2. Preflight: model availability (deployment type) and quota per region
# ---------------------------------------------------------------------------------------------
$script:PreflightProblems = 0
function Test-ModelPreflight([string]$Loc, [string]$Model, [string]$Version, [string]$Sku, [int]$Capacity) {
    Write-Info "Preflight ${Loc}: $Model $Version ($Sku, ${Capacity}K TPM)"
    $modelsJson = az cognitiveservices model list -l $Loc -o json 2>$null
    if ($LASTEXITCODE -eq 0 -and $modelsJson) {
        $models = ($modelsJson -join "`n") | ConvertFrom-Json
        $found = @($models | Where-Object { $_.model.name -eq $Model -and $_.model.version -eq $Version } |
            ForEach-Object { if ($_.model.PSObject.Properties['skus']) { $_.model.skus } } |
            Where-Object { $_.name -eq $Sku }).Count
        if ($found -gt 0) { Write-Ok "  Modell mit Deployment-Typ $Sku in $Loc verfügbar." }
        else { Write-Warn "  $Model $Version mit $Sku in $Loc nicht gefunden. Region availability auf Learn prüfen."; $script:PreflightProblems++ }
    }
    else { Write-Warn "  Modellliste für $Loc nicht abrufbar." }

    $usageJson = az cognitiveservices usage list -l $Loc -o json 2>$null
    if ($LASTEXITCODE -eq 0 -and $usageJson) {
        $usage = @(($usageJson -join "`n") | ConvertFrom-Json | Where-Object { $_.name.value -eq "OpenAI.$Sku.$Model" })
        if ($usage.Count -eq 0) { Write-Warn "  Kein Quota-Eintrag OpenAI.$Sku.$Model gefunden (im Foundry-Portal unter Quotas prüfen)." }
        else {
            $free = [double]$usage[0].limit - [double]$usage[0].currentValue
            if ($free -ge $Capacity) { Write-Ok "  Freie Quota: ${free}K TPM (benötigt: ${Capacity}K)." }
            else { Write-Warn "  Freie Quota nur ${free}K TPM, benötigt ${Capacity}K. Kapazität reduzieren (CITADEL_*_CAPACITY) oder Quota erhöhen."; $script:PreflightProblems++ }
        }
    }
    else { Write-Warn "  Quota für $Loc nicht abrufbar." }
}

if (-not $SkipPreflight -and ($doFoundation -or ($doPlatform -and -not (Get-CitadelState).ContainsKey('foundation')))) {
    foreach ($check in @(
            @($Location, $env:CITADEL_CH_MODEL, $env:CITADEL_CH_MODEL_VERSION, $env:CITADEL_CH_SKU, [int]$env:CITADEL_CH_CAPACITY),
            @($EuLocation, $env:CITADEL_EU_MODEL, $env:CITADEL_EU_MODEL_VERSION, 'DataZoneStandard', [int]$env:CITADEL_EU_CAPACITY))) {
        try { Test-ModelPreflight $check[0] $check[1] $check[2] $check[3] $check[4] }
        catch { Write-Warn "  Preflight für $($check[0]) nicht auswertbar: $($_.Exception.Message)" }
    }
    if ($script:PreflightProblems -gt 0 -and $StrictPreflight) { throw "Preflight hat $($script:PreflightProblems) Problem(e) gefunden (-StrictPreflight)." }
}

# ---------------------------------------------------------------------------------------------
# 3. Resource group + Bicep deployment
# ---------------------------------------------------------------------------------------------
if ((& az group exists -n $ResourceGroup) -eq 'true') { Write-Info "Ressourcengruppe $ResourceGroup existiert bereits und bleibt unverändert." }
else { Invoke-Az group create -n $ResourceGroup -l $Location --tags workload=hybrid-citadel-demo data-classification=synthetic-only lifecycle=delete-after-demo -o none | Out-Null }

function Invoke-CitadelDeployment([string]$Template, $Parameters) {
    $name = 'citadel-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    Write-Info "Starte Deployment $name ($Template) ..."
    $json = Invoke-Az deployment group create -g $ResourceGroup -n $name `
        --template-file (Join-Path $KitDir "infra/$Template") `
        --parameters @Parameters `
        --query properties.outputs -o json
    return (($json -join "`n") | ConvertFrom-Json)
}
function Get-Output($Outputs, [string]$Name) {
    $p = $Outputs.PSObject.Properties[$Name]
    if ($null -eq $p) { return '' } else { return "$($p.Value.value)" }
}

$mainParams = @((Join-Path $KitDir 'infra/main.bicepparam'))

# --- Stage 1: Foundation -------------------------------------------------------------------
if ($doFoundation) {
    $inline = @(
        "location=$Location", "euLocation=$EuLocation",
        "chModelName=$($env:CITADEL_CH_MODEL)", "chModelVersion=$($env:CITADEL_CH_MODEL_VERSION)",         "chCapacity=$($env:CITADEL_CH_CAPACITY)", "chDeploymentSku=$($env:CITADEL_CH_SKU)",        "euModelName=$($env:CITADEL_EU_MODEL)", "euModelVersion=$($env:CITADEL_EU_MODEL_VERSION)", "euCapacity=$($env:CITADEL_EU_CAPACITY)")
    if ($env:CITADEL_USE_KEY_AUTH) { $inline += "useKeyAuthForSelfHostedGateway=$($env:CITADEL_USE_KEY_AUTH.ToLower())" }
    if ($env:CITADEL_PREFIX) { $inline += "namePrefix=$($env:CITADEL_PREFIX)" }
    $null = Invoke-CitadelDeployment 'foundation.bicep' $inline
    Set-StageDone 'foundation'
    Write-Ok 'Stufe Foundation abgeschlossen (Monitoring und Modelle bereit).'
}

# --- Stage 2: Platform ---------------------------------------------------------------------
$envPath = Join-Path $KitDir '.citadel.env'
$citadelEnv = [ordered]@{}
if (Test-Path $envPath) {
    foreach ($line in Get-Content $envPath -Encoding utf8) { if ($line -match '^\s*([A-Za-z0-9_]+)=(.*)$') { $citadelEnv[$Matches[1]] = $Matches[2].Trim() } }
}
function Save-CitadelEnv {
    $lines = @('# Written by scripts/deploy.ps1 - names and URLs only, no secrets.')
    foreach ($k in $citadelEnv.Keys) { $lines += "$k=$($citadelEnv[$k])" }
    Set-Content -Path $envPath -Value $lines -Encoding utf8NoBOM
}

if ($doPlatform) {
    Write-Info 'API Management (Developer) braucht beim ersten Mal typischerweise 30-40 Minuten oder mehr.'
    $outputs = Invoke-CitadelDeployment 'main.bicep' $mainParams
    $citadelEnv['CITADEL_RESOURCE_GROUP'] = $ResourceGroup
    $citadelEnv['CITADEL_LOCATION'] = $Location
    $citadelEnv['CITADEL_EU_LOCATION'] = $EuLocation
    $citadelEnv['CITADEL_APIM_NAME'] = Get-Output $outputs 'apimName'
    $citadelEnv['CITADEL_APIM_GATEWAY_URL'] = Get-Output $outputs 'apimGatewayUrl'
    $citadelEnv['CITADEL_APIM_CONFIG_ENDPOINT'] = Get-Output $outputs 'apimConfigurationEndpoint'
    $citadelEnv['CITADEL_GATEWAY_NAME'] = Get-Output $outputs 'selfHostedGatewayName'
    $citadelEnv['CITADEL_SUB_KLINIK'] = Get-Output $outputs 'subscriptionKlinik'
    $citadelEnv['CITADEL_SUB_BUDGET'] = Get-Output $outputs 'subscriptionBudget'
    $citadelEnv['CITADEL_LAW_NAME'] = Get-Output $outputs 'logAnalyticsWorkspaceName'
    $citadelEnv['CITADEL_LAW_CUSTOMER_ID'] = Get-Output $outputs 'logAnalyticsCustomerId'
    $citadelEnv['CITADEL_APPI_NAME'] = Get-Output $outputs 'appInsightsName'
    $citadelEnv['CITADEL_AI_CH_NAME'] = Get-Output $outputs 'aiChAccountName'
    $citadelEnv['CITADEL_AI_CH_LOCATION'] = Get-Output $outputs 'aiChLocation'
    $citadelEnv['CITADEL_AI_EU_NAME'] = Get-Output $outputs 'aiEuAccountName'
    $citadelEnv['CITADEL_AI_EU_LOCATION'] = Get-Output $outputs 'aiEuLocation'
    $citadelEnv['CITADEL_ZONE_C2'] = Get-Output $outputs 'zoneC2'
    $citadelEnv['CITADEL_ZONE_C0'] = Get-Output $outputs 'zoneC0'
    $citadelEnv['CITADEL_ZONE_CONTROL_PLANE'] = Get-Output $outputs 'zoneControlPlane'
    if (-not $citadelEnv.Contains('CITADEL_LOCAL_CALL_MODE')) { $citadelEnv['CITADEL_LOCAL_CALL_MODE'] = 'container' }
    if (-not $citadelEnv.Contains('CITADEL_LOCAL_GATEWAY_URL')) { $citadelEnv['CITADEL_LOCAL_GATEWAY_URL'] = 'http://localhost:8080' }
    if (-not $citadelEnv.Contains('CITADEL_VM_SSH_TARGET')) { $citadelEnv['CITADEL_VM_SSH_TARGET'] = '' }
    Save-CitadelEnv
    Write-Ok '.citadel.env geschrieben.'
    & (Join-Path $PSScriptRoot 'get-gateway-token.ps1') -Days $TokenDays
    & (Join-Path $PSScriptRoot 'get-rest-client-keys.ps1')
    Set-StageDone 'platform'
    Write-Ok 'Stufe Platform abgeschlossen.'
}

# --- Stage 3 (alternative): Simulation VM in Azure -----------------------------------------
if ($doVm) {
    $tokenLine = Get-Content -Path (Join-Path $KitDir 'onprem/.env') -Encoding utf8 | Where-Object { $_ -like 'APIM_GATEWAY_TOKEN=*' } | Select-Object -First 1
    $env:CITADEL_GATEWAY_TOKEN = $tokenLine.Substring('APIM_GATEWAY_TOKEN='.Length)
    $env:CITADEL_DEPLOY_VM = 'true'
    $env:CITADEL_VM_SSH_PUBLIC_KEY = (Get-Content -Path $SshPublicKeyFile -Raw).Trim()
    $env:CITADEL_VM_ALLOWED_SOURCE = $AllowedIp
    try { $outputs = Invoke-CitadelDeployment 'main.bicep' $mainParams }
    finally { $env:CITADEL_GATEWAY_TOKEN = '' }
    $vmIp = Get-Output $outputs 'vmPublicIp'
    $citadelEnv['CITADEL_LOCAL_CALL_MODE'] = 'http'
    $citadelEnv['CITADEL_LOCAL_GATEWAY_URL'] = "http://${vmIp}:8080"
    $citadelEnv['CITADEL_VM_SSH_TARGET'] = Get-Output $outputs 'vmSshTarget'
    Save-CitadelEnv
    Set-StageDone 'vm'
    Write-Ok "Simulations-VM bereit: $vmIp (cloud-init installiert Docker und startet den Stack; Modell-Download dauert einige Minuten)."
}

# --- Next steps ----------------------------------------------------------------------------
Write-Host ''
Write-Ok 'Fertig. Nächste Schritte:'
if ($doFoundation -and -not $doPlatform) { Write-Host '  ./scripts/deploy.ps1 -Stage Platform' }
elseif ($doPlatform -and -not $doVm) { Write-Host '  ./scripts/deploy.ps1 -Stage OnPrem     # oder: -Stage Vm -SshPublicKeyFile ... -AllowedIp ...' }
elseif ($doVm) { Write-Host "  ssh $($citadelEnv['CITADEL_VM_SSH_TARGET']) 'cd /opt/hybrid-citadel && docker compose ps'" }
Write-Host '  ./scripts/demo.ps1            # alle acht Demo-Schritte'
Write-Host '  Script: DEMO-SCRIPT.md   Nachweis: kql/nachweis.kql'
