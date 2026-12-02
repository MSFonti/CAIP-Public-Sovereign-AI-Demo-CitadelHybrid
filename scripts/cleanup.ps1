#Requires -Version 7.2
<#
.SYNOPSIS
    Removes the demo: local containers/volumes, the Azure resource group and (optionally) purges
    soft-deleted API Management and AI Services resources so the names can be reused at once.

.EXAMPLE
    ./scripts/cleanup.ps1 -Purge
.EXAMPLE
    ./scripts/cleanup.ps1 -LocalOnly
#>
[CmdletBinding()]
param(
    [switch]$Yes,
    [switch]$Purge,
    [switch]$LocalOnly,
    [string]$ResourceGroup
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$KitDir = Split-Path -Parent $PSScriptRoot
$cfg = @{}
$envFile = Join-Path $KitDir '.citadel.env'
if (Test-Path $envFile) {
    foreach ($line in Get-Content -Path $envFile -Encoding utf8) {
        if ($line -match '^\s*([A-Za-z0-9_]+)=(.*)$') { $cfg[$Matches[1]] = $Matches[2].Trim() }
    }
}
function Get-Cfg([string]$Name, [string]$Default = '') {
    if ($cfg.ContainsKey($Name) -and $cfg[$Name]) { return $cfg[$Name] } else { return $Default }
}
if (-not $ResourceGroup) { $ResourceGroup = Get-Cfg 'CITADEL_RESOURCE_GROUP' 'rg-hybrid-citadel-demo' }

# 1. Local on-prem simulation
if ((Get-Command docker -ErrorAction SilentlyContinue) -and (Test-Path (Join-Path $KitDir 'onprem/.env'))) {
    Write-Host 'Stoppe lokale Container und entferne Volumes (Gateway-Backup, Modelle) ...'
    Push-Location (Join-Path $KitDir 'onprem')
    try { & docker compose down -v --remove-orphans } finally { Pop-Location }
}
if ($LocalOnly) { Write-Host 'Nur lokal aufgeräumt.'; return }

# 2. Azure resource group
if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'Azure CLI (az) nicht gefunden.' }
$exists = "$(az group exists -n $ResourceGroup)".Trim()
if ($exists -ne 'true') {
    Write-Host "Ressourcengruppe $ResourceGroup existiert nicht."
}
else {
    if (-not $Yes) {
        $a = Read-Host "Ressourcengruppe '$ResourceGroup' inkl. aller Ressourcen löschen? [j/N]"
        if ($a -notmatch '^[jJyY]$') { Write-Host 'Abgebrochen.'; return }
    }
    Write-Host "Lösche $ResourceGroup (API Management braucht dafür einige Minuten) ..."
    & az group delete -n $ResourceGroup --yes
    if ($LASTEXITCODE -ne 0) { throw 'Löschen der Ressourcengruppe fehlgeschlagen.' }
    Write-Host 'Ressourcengruppe gelöscht.'
}

# 3. Optional purge of soft-deleted resources
if ($Purge) {
    $apim = Get-Cfg 'CITADEL_APIM_NAME'
    if ($apim) {
        Write-Host "Purge API Management $apim ..."
        & az apim deletedservice purge --service-name $apim --location (Get-Cfg 'CITADEL_LOCATION' 'switzerlandnorth')
    }
    foreach ($acc in @(@((Get-Cfg 'CITADEL_AI_CH_NAME'), (Get-Cfg 'CITADEL_AI_CH_LOCATION' 'switzerlandnorth')),
            @((Get-Cfg 'CITADEL_AI_EU_NAME'), (Get-Cfg 'CITADEL_AI_EU_LOCATION' 'swedencentral')))) {
        if ($acc[0]) {
            Write-Host "Purge AI Services $($acc[0]) ..."
            & az cognitiveservices account purge --name $acc[0] --resource-group $ResourceGroup --location $acc[1]
        }
    }
}

Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $KitDir '.citadel.env'), (Join-Path $KitDir '.citadel.state.json'), (Join-Path $KitDir 'onprem/.env'), (Join-Path $KitDir 'requests/.env')
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue (Join-Path $KitDir '.work')
Write-Host 'Aufräumen abgeschlossen. Bitte im Portal kontrollieren, dass keine Demo-Ressourcen mehr bestehen.'
