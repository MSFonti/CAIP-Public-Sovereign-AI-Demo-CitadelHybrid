#Requires -Version 7.2
<#
.SYNOPSIS
    Retrofits the chat + routing frontend onto an existing Hybrid AI Citadel deployment.

.DESCRIPTION
    Reads .citadel.env (written by deploy.ps1), fetches the Klinik subscription key, writes
    frontend/.env (gitignored) and starts the "frontend" container next to the gateway.

    Local Docker (default): open http://localhost:8088. The Log Analytics token is stored in .work/la-token
    (valid for about one hour; refresh with -RefreshToken).

    Simulation VM (-Vm): copies the frontend to the VM and starts it there. The port is bound to 127.0.0.1 on
    the VM; use -Tunnel to forward it to http://localhost:8088. The VM managed identity reads Log Analytics,
    so no token has to be refreshed.

.EXAMPLE
    ./scripts/add-frontend.ps1
.EXAMPLE
    ./scripts/add-frontend.ps1 -Vm
.EXAMPLE
    ./scripts/add-frontend.ps1 -Vm -Tunnel
.EXAMPLE
    ./scripts/add-frontend.ps1 -RefreshToken
.EXAMPLE
    ./scripts/add-frontend.ps1 -Remove
#>
[CmdletBinding()]
param(
    [switch]$RefreshToken,
    [switch]$Remove,
    [switch]$Vm,
    [switch]$Tunnel,
    [int]$Port = 8088
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$KitDir = Split-Path -Parent $PSScriptRoot
$WorkDir = Join-Path $KitDir '.work'
$TokenFile = Join-Path $WorkDir 'la-token'
$FrontendEnv = Join-Path $KitDir 'frontend/.env'
$EnvFile = Join-Path $KitDir '.citadel.env'
$Compose = @('compose', '-f', (Join-Path $KitDir 'onprem/docker-compose.yml'), '-f', (Join-Path $KitDir 'onprem/docker-compose.frontend.yml'))
$env:FRONTEND_PORT = "$Port"

function Update-LaToken {
    $t = "$(az account get-access-token --resource https://api.loganalytics.io --query accessToken -o tsv)".Trim()
    if ($LASTEXITCODE -ne 0 -or -not $t) { throw 'Log Analytics token konnte nicht gelesen werden (az login?).' }
    Set-Content -Path $TokenFile -Value $t -NoNewline -Encoding utf8
    Write-Host 'Log Analytics token aktualisiert (ca. 1 h gültig).' -ForegroundColor Green
}

New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
if (-not (Test-Path $TokenFile)) { New-Item -ItemType File -Path $TokenFile | Out-Null }

if (-not (Test-Path $EnvFile)) { throw 'Datei .citadel.env fehlt. Bitte zuerst ./scripts/deploy.ps1 ausführen.' }
$cfg = @{}
foreach ($line in Get-Content -Path $EnvFile -Encoding utf8) {
    if ($line -match '^\s*([A-Za-z0-9_]+)=(.*)$') { $cfg[$Matches[1]] = $Matches[2].Trim().Trim('"').Trim("'") }
}
$SshTarget = $cfg['CITADEL_VM_SSH_TARGET']
$VmDir = '/opt/hybrid-citadel'
if (($Vm -or $Tunnel) -and -not $SshTarget) { throw 'CITADEL_VM_SSH_TARGET fehlt in .citadel.env (VM-Stufe zuerst ausführen).' }
function Invoke-Ssh([string]$Command) {
    & ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 -o BatchMode=yes $SshTarget $Command
    if ($LASTEXITCODE -ne 0) { throw "ssh '$Command' fehlgeschlagen (Exit-Code $LASTEXITCODE). Ist Port 22 in der NSG offen?" }
}

if ($Tunnel) {
    Write-Host "SSH-Tunnel: http://localhost:$Port -> $SshTarget (127.0.0.1:$Port). Beenden mit Ctrl+C." -ForegroundColor Cyan
    & ssh -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -L "${Port}:127.0.0.1:${Port}" $SshTarget
    return
}

if ($Remove) {
    if ($Vm) { Invoke-Ssh "cd $VmDir && sudo docker compose -f docker-compose.yml -f docker-compose.frontend.yml rm -sf frontend && sudo rm -rf $VmDir/frontend $VmDir/docker-compose.frontend.yml" }
    else { & docker @Compose rm -sf frontend }
    Remove-Item $FrontendEnv, $TokenFile -ErrorAction SilentlyContinue
    return
}

if ($RefreshToken) {
    if ($Vm) { Write-Host 'Mit -Vm ist kein Token nötig: das Frontend liest Log Analytics mit der VM-Identität.' -ForegroundColor Yellow; return }
    Update-LaToken; return
}

foreach ($k in 'CITADEL_RESOURCE_GROUP', 'CITADEL_APIM_NAME', 'CITADEL_APIM_GATEWAY_URL') {
    if (-not $cfg[$k]) { throw "$k fehlt in .citadel.env." }
}
$sub = if ($cfg['CITADEL_SUB_KLINIK']) { $cfg['CITADEL_SUB_KLINIK'] } else { 'sub-klinik-assistent' }

$null = az account show -o none 2>$null
if ($LASTEXITCODE -ne 0) { throw 'Nicht bei Azure angemeldet (az login).' }
$subId = "$(az account show --query id -o tsv)".Trim()
$url = "https://management.azure.com/subscriptions/$subId/resourceGroups/$($cfg['CITADEL_RESOURCE_GROUP'])/providers/Microsoft.ApiManagement/service/$($cfg['CITADEL_APIM_NAME'])/subscriptions/$sub/listSecrets?api-version=2024-05-01"
$key = "$(az rest --method post --url $url --query primaryKey -o tsv)".Trim()
if ($LASTEXITCODE -ne 0 -or -not $key) { throw "Subscription-Key '$sub' nicht lesbar." }

$zoneC2 = if ($cfg['CITADEL_ZONE_C2']) { $cfg['CITADEL_ZONE_C2'] } else { 'Azure' }
$zoneC0 = if ($cfg['CITADEL_ZONE_C0']) { $cfg['CITADEL_ZONE_C0'] } else { 'EU data zone' }
$zoneCp = if ($cfg['CITADEL_ZONE_CONTROL_PLANE']) { $cfg['CITADEL_ZONE_CONTROL_PLANE'] } else { 'Azure' }
# LF line endings: the file is read by Docker on a Linux host
$envLines = @(
    "KEY_KLINIK=$key"
    "CLOUD_GATEWAY_URL=$($cfg['CITADEL_APIM_GATEWAY_URL'])"
    "LAW_CUSTOMER_ID=$($cfg['CITADEL_LAW_CUSTOMER_ID'])"
    "ZONE_CONTROL_PLANE=$zoneCp"
    "ZONE_C2=$zoneC2"
    "ZONE_C0=$zoneC0"
)
[System.IO.File]::WriteAllText($FrontendEnv, (($envLines -join "`n") + "`n"))

if ($Vm) {
    $archive = Join-Path $WorkDir 'frontend.tgz'
    & tar -czf $archive -C (Join-Path $KitDir 'frontend') server.mjs Dockerfile public .env
    if ($LASTEXITCODE -ne 0) { throw 'tar fehlgeschlagen.' }
    & scp -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 -o BatchMode=yes $archive (Join-Path $KitDir 'onprem/docker-compose.frontend.vm.yml') "${SshTarget}:/tmp/"
    if ($LASTEXITCODE -ne 0) { throw 'scp fehlgeschlagen. Ist Port 22 in der NSG offen?' }
    Remove-Item $archive -ErrorAction SilentlyContinue
    Invoke-Ssh ("sudo mkdir -p $VmDir/frontend && sudo tar -xzf /tmp/frontend.tgz -C $VmDir/frontend && sudo chmod 600 $VmDir/frontend/.env && " +
        "sudo cp /tmp/docker-compose.frontend.vm.yml $VmDir/docker-compose.frontend.yml && rm -f /tmp/frontend.tgz /tmp/docker-compose.frontend.vm.yml && " +
        "cd $VmDir && sudo env FRONTEND_PORT=$Port docker compose -f docker-compose.yml -f docker-compose.frontend.yml up -d --build frontend")
    Write-Host "Frontend läuft auf der VM. Tunnel öffnen: ./scripts/add-frontend.ps1 -Vm -Tunnel   (dann http://localhost:$Port)" -ForegroundColor Cyan
    return
}

Update-LaToken
& docker @Compose up -d --build frontend
if ($LASTEXITCODE -ne 0) { throw 'docker compose up fehlgeschlagen.' }
Write-Host "Frontend: http://localhost:$Port" -ForegroundColor Cyan
