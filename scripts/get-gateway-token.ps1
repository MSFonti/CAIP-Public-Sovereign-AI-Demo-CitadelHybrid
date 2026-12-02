#Requires -Version 7.2
<#
.SYNOPSIS
    Generates an access token for the self-hosted gateway and writes it to onprem/.env.

.DESCRIPTION
    REST: POST .../service/{apim}/gateways/{gateway}/generateToken?api-version=2024-05-01
    Body {"keyType":"primary","expiry":"<UTC, max. 30 days>"} -> {"value":"<token>"}
    The token is never printed. Regenerate before it expires (or switch to Entra ID authentication).

.EXAMPLE
    ./scripts/get-gateway-token.ps1 -Days 7
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 29)]
    [int]$Days = 7,
    [string]$ResourceGroup,
    [string]$ApimName,
    [string]$GatewayName,
    [ValidateSet('primary', 'secondary')]
    [string]$KeyType = 'primary'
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
if (-not $ResourceGroup) { $ResourceGroup = $cfg['CITADEL_RESOURCE_GROUP'] }
if (-not $ApimName) { $ApimName = $cfg['CITADEL_APIM_NAME'] }
if (-not $GatewayName) { $GatewayName = if ($cfg['CITADEL_GATEWAY_NAME']) { $cfg['CITADEL_GATEWAY_NAME'] } else { 'spital-rz-gateway' } }
if (-not $ResourceGroup -or -not $ApimName) { throw 'Ressourcengruppe/APIM-Name fehlen (.citadel.env oder -ResourceGroup/-ApimName).' }

$expiry = (Get-Date).ToUniversalTime().AddDays($Days).ToString('yyyy-MM-ddTHH:mm:ssZ')
$subId = az account show --query id -o tsv
if ($LASTEXITCODE -ne 0 -or -not $subId) { throw 'Nicht bei Azure angemeldet (az login).' }
$subId = "$subId".Trim()

$url = "https://management.azure.com/subscriptions/$subId/resourceGroups/$ResourceGroup/providers/Microsoft.ApiManagement/service/$ApimName/gateways/$GatewayName/generateToken?api-version=2024-05-01"
$workDir = Join-Path $KitDir '.work'
New-Item -ItemType Directory -Force -Path $workDir | Out-Null
$bodyFile = Join-Path $workDir 'gateway-token-request.json'
Set-Content -Path $bodyFile -Value (@{ keyType = $KeyType; expiry = $expiry } | ConvertTo-Json -Compress) -Encoding utf8NoBOM
$token = az rest --method post --url $url --body "@$bodyFile" --query value -o tsv
Remove-Item -Path $bodyFile -Force
if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Kein Token erhalten.' }
$token = "$token".Trim()

$envPath = Join-Path $KitDir 'onprem/.env'
if (-not (Test-Path $envPath)) { Copy-Item (Join-Path $KitDir 'onprem/.env.example') $envPath }
$lines = @(Get-Content -Path $envPath -Encoding utf8 | Where-Object { $_ -notmatch '^(APIM_CONFIG_ENDPOINT|APIM_GATEWAY_TOKEN)=' })
$lines += "APIM_CONFIG_ENDPOINT=$ApimName.configuration.azure-api.net"
$lines += "APIM_GATEWAY_TOKEN=$token"
Set-Content -Path $envPath -Value $lines -Encoding utf8NoBOM
if (-not $IsWindows) { & chmod 600 $envPath }

Write-Host "Gateway-Token für '$GatewayName' geschrieben nach onprem/.env (gültig bis $expiry, Wert wird nicht angezeigt)." -ForegroundColor Green
Write-Host 'Laufendes Gateway aktualisieren: cd onprem; docker compose up -d --force-recreate apim-gateway'
