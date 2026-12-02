#Requires -Version 7.2
<#
.SYNOPSIS
    Writes requests/.env (gitignored) with the gateway URLs and the two subscription keys for the VS Code REST Client.

.EXAMPLE
    ./scripts/get-rest-client-keys.ps1
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib.ps1')

$cfg = @{}
$envFile = Join-Path $KitDir '.citadel.env'
if (-not (Test-Path $envFile)) { throw '.citadel.env fehlt. Bitte zuerst ./scripts/deploy.ps1 -Stage Platform ausführen.' }
foreach ($line in Get-Content -Path $envFile -Encoding utf8) {
    if ($line -match '^\s*([A-Za-z0-9_]+)=(.*)$') { $cfg[$Matches[1]] = $Matches[2].Trim() }
}

$subId = "$(Invoke-Az account show --query id -o tsv)".Trim()
function Get-SubKey([string]$SubscriptionName) {
    $url = "https://management.azure.com/subscriptions/$subId/resourceGroups/$($cfg['CITADEL_RESOURCE_GROUP'])/providers/Microsoft.ApiManagement/service/$($cfg['CITADEL_APIM_NAME'])/subscriptions/$SubscriptionName/listSecrets?api-version=2024-05-01"
    return "$(Invoke-Az rest --method post --url $url --query primaryKey -o tsv)".Trim()
}

$lines = @(
    "LOCAL_GATEWAY=$($cfg['CITADEL_LOCAL_GATEWAY_URL'])",
    "CLOUD_GATEWAY=$($cfg['CITADEL_APIM_GATEWAY_URL'])",
    "KEY_KLINIK=$(Get-SubKey $cfg['CITADEL_SUB_KLINIK'])",
    "KEY_BUDGET=$(Get-SubKey $cfg['CITADEL_SUB_BUDGET'])")
$target = Join-Path $KitDir 'requests/.env'
Set-Content -Path $target -Value $lines -Encoding utf8NoBOM
if (-not $IsWindows) { & chmod 600 $target }
Write-Ok 'requests/.env geschrieben (Schlüssel werden nicht angezeigt).'
