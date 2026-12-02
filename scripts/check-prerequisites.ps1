#Requires -Version 7.2
<#
.SYNOPSIS
    Stage 0 "Prerequisites": checks everything needed before the Citadel is deployed.

.DESCRIPTION
    Checks tools (az, Bicep, Docker + Compose), Azure sign-in, resource providers, role-assignment rights,
    model quota hints and outbound reachability. Changes nothing unless -RegisterProviders is given.
    Exit code 0 = all required checks passed (warnings allowed), 1 = at least one required check failed.

.EXAMPLE
    ./scripts/check-prerequisites.ps1
.EXAMPLE
    ./scripts/check-prerequisites.ps1 -RegisterProviders -SkipDocker
#>
[CmdletBinding()]
param(
    [switch]$RegisterProviders,
    [switch]$SkipDocker,
    [string]$Location = $(if ($env:CITADEL_LOCATION) { $env:CITADEL_LOCATION } else { 'switzerlandnorth' }),
    [string]$EuLocation = $(if ($env:CITADEL_EU_LOCATION) { $env:CITADEL_EU_LOCATION } else { 'swedencentral' })
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib.ps1')

$failed = 0
$warned = 0
function Pass([string]$Text) { Write-Host "  [OK]   $Text" -ForegroundColor Green }
function Fail([string]$Text) { Write-Host "  [FEHLT] $Text" -ForegroundColor Red; $script:failed++ }
function Warn([string]$Text) { Write-Host "  [HINWEIS] $Text" -ForegroundColor Yellow; $script:warned++ }

Write-Info 'Stufe 0 - Voraussetzungen'

Write-Info 'Werkzeuge'
Pass "PowerShell $($PSVersionTable.PSVersion)"
if (Get-Command az -ErrorAction SilentlyContinue) { Pass 'Azure CLI vorhanden' } else { Fail 'Azure CLI (az) nicht installiert: https://learn.microsoft.com/cli/azure/install-azure-cli' }
if (Get-Command az -ErrorAction SilentlyContinue) {
    $null = az bicep version 2>$null
    if ($LASTEXITCODE -eq 0) { Pass 'Bicep CLI vorhanden' } else { Fail "Bicep fehlt: 'az bicep install'" }
}
if (-not $SkipDocker) {
    if (Get-Command docker -ErrorAction SilentlyContinue) {
        $null = docker compose version 2>$null
        if ($LASTEXITCODE -eq 0) { Pass 'Docker Compose v2 vorhanden' } else { Fail 'Docker Compose v2 fehlt' }
        $null = docker info 2>$null
        if ($LASTEXITCODE -eq 0) { Pass 'Docker-Daemon läuft' } else { Fail 'Docker-Daemon läuft nicht (Docker Desktop starten)' }
    }
    else { Fail 'Docker nicht installiert (nicht nötig bei der VM-Variante: -SkipDocker)' }
}

if (Get-Command az -ErrorAction SilentlyContinue) {
    Write-Info 'Azure-Anmeldung und Rechte'
    $sub = az account show -o json 2>$null | ConvertFrom-Json
    if ($sub) {
        Pass "Angemeldet: $($sub.user.name), Subscription '$($sub.name)'"
        $upn = $sub.user.name
        $roles = @(az role assignment list --assignee $upn --include-inherited --all --query "[].roleDefinitionName" -o tsv 2>$null)
        if ($LASTEXITCODE -eq 0 -and $roles.Count -gt 0) {
            if ($roles | Where-Object { $_ -in 'Owner', 'User Access Administrator', 'Role Based Access Control Administrator' }) { Pass 'Recht zur Rollenzuweisung vorhanden' }
            else { Fail 'Keine Rolle mit Recht zur Rollenzuweisung gefunden (Owner, User Access Administrator oder RBAC Administrator)' }
            if ($roles | Where-Object { $_ -in 'Owner', 'Contributor' }) { Pass 'Contributor/Owner vorhanden' } else { Warn 'Weder Contributor noch Owner direkt gefunden (evtl. über Gruppen)' }
        }
        else { Warn 'Rollen nicht abfragbar (Gruppenmitgliedschaft?). Rechte im Portal prüfen.' }

        Write-Info 'Resource Provider'
        foreach ($ns in 'Microsoft.ApiManagement', 'Microsoft.CognitiveServices', 'Microsoft.OperationalInsights', 'Microsoft.Insights', 'Microsoft.Network', 'Microsoft.Compute') {
            $state = "$(az provider show -n $ns --query registrationState -o tsv 2>$null)"
            if ($state -eq 'Registered') { Pass "$ns registriert" }
            elseif ($RegisterProviders) { az provider register -n $ns -o none; Warn "$ns wird registriert (kann einige Minuten dauern)" }
            else { Warn "$ns nicht registriert (Status '$state'); mit -RegisterProviders nachholen" }
        }

        Write-Info 'Modell-Quota (Hinweis, Details im Preflight von deploy.ps1)'
        foreach ($c in @(@($Location, 'OpenAI.Standard'), @($EuLocation, 'OpenAI.DataZoneStandard'))) {
            $usage = @(az cognitiveservices usage list -l $c[0] -o json 2>$null | ConvertFrom-Json | Where-Object { $_.name.value -like "$($c[1])*" -and ([double]$_.limit - [double]$_.currentValue) -ge 10 })
            if ($usage.Count -gt 0) { Pass "$($c[0]): freie Quota für $($c[1]).* vorhanden" } else { Warn "$($c[0]): keine freie Quota >= 10K TPM für $($c[1]).* gefunden" }
        }
    }
    else { Fail "Nicht angemeldet: 'az login'" }
}

Write-Info 'Ausgehende Verbindungen (443)'
$targets = @('https://management.azure.com', 'https://mcr.microsoft.com')
if (-not $SkipDocker) { $targets += 'https://registry-1.docker.io', 'https://registry.ollama.ai' }
foreach ($t in $targets) {
    try { $null = Invoke-WebRequest -Uri $t -Method Head -TimeoutSec 10 -SkipHttpErrorCheck; Pass $t }
    catch { Fail "$t nicht erreichbar (Proxy/Firewall?)" }
}

Write-Host ''
if ($failed -eq 0) { Set-StageDone 'prerequisites'; Write-Ok "Stufe 0 bestanden ($warned Hinweis(e)). Weiter: ./scripts/deploy.ps1 -Stage Foundation" }
else { Write-Host "Stufe 0 nicht bestanden: $failed Punkt(e) fehlen." -ForegroundColor Red; exit 1 }
