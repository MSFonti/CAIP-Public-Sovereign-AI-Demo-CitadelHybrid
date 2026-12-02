#Requires -Version 7.2
<#
.SYNOPSIS
    Runs the chat + routing frontend as an Azure Container App so the demo is reachable from anywhere.

.DESCRIPTION
    Builds frontend/ in Azure Container Registry (no local Docker needed), creates a Container Apps environment and
    a public HTTPS app protected by a shared password (HTTP Basic). The app uses its managed identity to read Log
    Analytics and calls
      - the managed (cloud) gateway over HTTPS, and
      - the self-hosted gateway on the simulation VM (http://<VM-IP>:8080) over the internet.
    For the second path the VM's network security group is opened for the app's outbound IPs only.

    Secrets (subscription key, password) are stored as Container App secrets, never in the image or in Git.
    The generated credentials are written to .work/frontend-cloud.txt (ignored by Git).

    DEMO ONLY: traffic to the VM gateway is plain HTTP and crosses the internet. Use synthetic data only.
    In production the app would sit inside the hospital network and reach the gateway privately.

.EXAMPLE
    ./scripts/deploy-frontend-cloud.ps1
.EXAMPLE
    ./scripts/deploy-frontend-cloud.ps1 -AuthPassword '<your password>' -MinReplicas 0
.EXAMPLE
    ./scripts/deploy-frontend-cloud.ps1 -Remove
#>
[CmdletBinding()]
param(
    [string]$Name = 'citadel-frontend',
    [string]$Location,
    [string]$AuthUser = 'demo',
    [string]$AuthPassword,
    [ValidateRange(0, 3)]
    [int]$MinReplicas = 1,
    [switch]$Remove
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$KitDir = Split-Path -Parent $PSScriptRoot
$WorkDir = Join-Path $KitDir '.work'
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
. (Join-Path $PSScriptRoot 'lib.ps1')

$EnvFile = Join-Path $KitDir '.citadel.env'
if (-not (Test-Path $EnvFile)) { throw 'Datei .citadel.env fehlt. Bitte zuerst ./scripts/deploy.ps1 ausführen.' }
$cfg = @{}
foreach ($line in Get-Content -Path $EnvFile -Encoding utf8) {
    if ($line -match '^\s*([A-Za-z0-9_]+)=(.*)$') { $cfg[$Matches[1]] = $Matches[2].Trim().Trim('"').Trim("'") }
}
foreach ($k in 'CITADEL_RESOURCE_GROUP', 'CITADEL_APIM_NAME', 'CITADEL_APIM_GATEWAY_URL', 'CITADEL_LAW_NAME', 'CITADEL_LOCAL_GATEWAY_URL') {
    if (-not $cfg[$k]) { throw "$k fehlt in .citadel.env (Platform- und VM-Stufe zuerst ausführen)." }
}
$rg = $cfg['CITADEL_RESOURCE_GROUP']
if (-not $Location) { $Location = $cfg['CITADEL_LOCATION'] }
$suffix = (($cfg['CITADEL_APIM_NAME'] -split '-')[-1] -replace '[^a-z0-9]', '').ToLowerInvariant()
$acr = "citadelacr$suffix"
$envName = 'citadel-env'
$ruleName = 'Allow-Gateway-From-CloudApp'
$nsg = "$(@(az network nsg list -g $rg --query '[].name' -o tsv) | Where-Object { $_ -match 'spital' } | Select-Object -First 1)".Trim()

if ($Remove) {
    az containerapp delete -n $Name -g $rg -y -o none
    az containerapp env delete -n $envName -g $rg -y -o none
    az acr delete -n $acr -g $rg -y -o none
    if ($nsg) { az network nsg rule delete -g $rg --nsg-name $nsg -n $ruleName -o none 2>$null }
    Remove-Item (Join-Path $WorkDir 'frontend-cloud.txt') -ErrorAction SilentlyContinue
    Write-Ok 'Container App, Umgebung, Registry und NSG-Regel entfernt.'
    return
}

# --- 0. Prerequisites ---------------------------------------------------------------------
$null = az account show -o none 2>$null
if ($LASTEXITCODE -ne 0) { throw 'Nicht bei Azure angemeldet (az login).' }
if (@(az extension list --query '[].name' -o tsv) -notcontains 'containerapp') {
    Write-Info 'Installiere die Azure-CLI-Erweiterung "containerapp" ...'
    Invoke-Az extension add --name containerapp --yes -o none | Out-Null
}
foreach ($p in 'Microsoft.ContainerRegistry', 'Microsoft.App', 'Microsoft.OperationalInsights') {
    if ("$(az provider show -n $p --query registrationState -o tsv)".Trim() -ne 'Registered') {
        Write-Info "Registriere Resource Provider $p ..."
        Invoke-Az provider register -n $p --wait | Out-Null
    }
}

# --- 1. Secrets (never written into the image) --------------------------------------------
$subId = "$(az account show --query id -o tsv)".Trim()
$sub = if ($cfg['CITADEL_SUB_KLINIK']) { $cfg['CITADEL_SUB_KLINIK'] } else { 'sub-klinik-assistent' }
$url = "https://management.azure.com/subscriptions/$subId/resourceGroups/$rg/providers/Microsoft.ApiManagement/service/$($cfg['CITADEL_APIM_NAME'])/subscriptions/$sub/listSecrets?api-version=2024-05-01"
$key = "$(az rest --method post --url $url --query primaryKey -o tsv)".Trim()
if ($LASTEXITCODE -ne 0 -or -not $key) { throw "Subscription-Key '$sub' nicht lesbar." }
if (-not $AuthPassword) {
    $AuthPassword = ([Convert]::ToBase64String([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(18))) -replace '[+/=]', 'x'
}

# --- 2. Registry + image build (ACR Tasks, no local Docker) --------------------------------
Write-Info "Container Registry $acr ..."
Invoke-Az acr create -n $acr -g $rg -l $Location --sku Basic --admin-enabled false -o none | Out-Null
$image = "$acr.azurecr.io/citadel-frontend:latest"
Write-Info 'Baue das Image in der Registry (frontend/, .env wird per .dockerignore ausgeschlossen) ...'
Invoke-Az acr build -r $acr -t citadel-frontend:latest (Join-Path $KitDir 'frontend') -o none | Out-Null

# --- 3. Container Apps environment + app ---------------------------------------------------
Write-Info "Container-Apps-Umgebung $envName ..."
Invoke-Az containerapp env create -n $envName -g $rg -l $Location --logs-destination none -o none | Out-Null

Write-Info "Container App $Name (Platzhalter-Image, Identität, Rollen) ..."
Invoke-Az containerapp create -n $Name -g $rg --environment $envName --image mcr.microsoft.com/k8se/quickstart:latest `
    --target-port 80 --ingress external --system-assigned --min-replicas $MinReplicas --max-replicas 1 --cpu 0.25 --memory 0.5Gi -o none | Out-Null
$principal = "$(az containerapp show -n $Name -g $rg --query identity.principalId -o tsv)".Trim()
$acrId = "$(az acr show -n $acr -g $rg --query id -o tsv)".Trim()
$lawId = "$(az monitor log-analytics workspace show -g $rg -n $($cfg['CITADEL_LAW_NAME']) --query id -o tsv)".Trim()
Invoke-Az role assignment create --assignee-object-id $principal --assignee-principal-type ServicePrincipal --role AcrPull --scope $acrId -o none | Out-Null
Invoke-Az role assignment create --assignee-object-id $principal --assignee-principal-type ServicePrincipal --role 'Log Analytics Reader' --scope $lawId -o none | Out-Null

Write-Info 'Registry-Zugriff per Managed Identity (Rollenvergabe kann bis zu einer Minute dauern) ...'
$ok = $false
foreach ($i in 1..12) {
    az containerapp registry set -n $Name -g $rg --server "$acr.azurecr.io" --identity system -o none 2>$null
    if ($LASTEXITCODE -eq 0) { $ok = $true; break }
    Start-Sleep -Seconds 15
}
if (-not $ok) { throw 'Registry-Zugriff konnte nicht eingerichtet werden (AcrPull noch nicht wirksam?).' }
Invoke-Az containerapp secret set -n $Name -g $rg --secrets "key-klinik=$key" "basic-auth-password=$AuthPassword" -o none | Out-Null

# Environment via YAML: az.cmd mangles arguments with commas and parentheses.
$zoneC2 = if ($cfg['CITADEL_ZONE_C2']) { $cfg['CITADEL_ZONE_C2'] } else { 'Azure' }
$zoneC0 = if ($cfg['CITADEL_ZONE_C0']) { $cfg['CITADEL_ZONE_C0'] } else { 'EU data zone' }
$zoneCp = if ($cfg['CITADEL_ZONE_CONTROL_PLANE']) { $cfg['CITADEL_ZONE_CONTROL_PLANE'] } else { 'Azure' }
$yaml = @"
properties:
  configuration:
    ingress:
      external: true
      targetPort: 8088
  template:
    containers:
    - name: $Name
      image: $image
      resources:
        cpu: 0.25
        memory: 0.5Gi
      env:
      - name: PORT
        value: "8088"
      - name: LOCAL_GATEWAY_URL
        value: "$($cfg['CITADEL_LOCAL_GATEWAY_URL'])"
      - name: CLOUD_GATEWAY_URL
        value: "$($cfg['CITADEL_APIM_GATEWAY_URL'])"
      - name: LAW_CUSTOMER_ID
        value: "$($cfg['CITADEL_LAW_CUSTOMER_ID'])"
      - name: ZONE_CONTROL_PLANE
        value: "$zoneCp"
      - name: ZONE_C2
        value: "$zoneC2"
      - name: ZONE_C0
        value: "$zoneC0"
      - name: CLIENT_LABEL
        value: "Demo app in Azure Container Apps"
      - name: BASIC_AUTH_USER
        value: "$AuthUser"
      - name: KEY_KLINIK
        secretRef: key-klinik
      - name: BASIC_AUTH_PASSWORD
        secretRef: basic-auth-password
"@
$yamlFile = Join-Path $WorkDir 'frontend-cloud.yaml'
[System.IO.File]::WriteAllText($yamlFile, ($yaml -replace "`r", '') + "`n")
try { Invoke-Az containerapp update -n $Name -g $rg --yaml $yamlFile -o none | Out-Null }
finally { Remove-Item $yamlFile -ErrorAction SilentlyContinue }

# --- 4. Open the VM gateway for the app's outbound IPs only --------------------------------
$fqdn = "$(az containerapp show -n $Name -g $rg --query properties.configuration.ingress.fqdn -o tsv)".Trim()
$ips = @(az containerapp show -n $Name -g $rg --query 'properties.outboundIpAddresses' -o tsv) | ForEach-Object { $_ -split '\s+' } | Where-Object { $_ }
if ($nsg -and $ips.Count -gt 0) {
    Write-Info "NSG $nsg : Port 8080 für $($ips.Count) ausgehende IP-Adresse(n) der App öffnen ..."
    Invoke-Az network nsg rule create -g $rg --nsg-name $nsg -n $ruleName --priority 1020 --direction Inbound --access Allow --protocol Tcp `
        --source-address-prefixes @ips --source-port-ranges '*' --destination-address-prefixes '*' --destination-port-ranges 8080 -o none | Out-Null
}
else { Write-Warn 'Keine NSG oder keine ausgehenden IPs gefunden: das lokale Gateway ist aus der Cloud nicht erreichbar.' }

# --- 5. Wait until the app answers ----------------------------------------------------------
Write-Info 'Warte auf die App ...'
$up = $false
foreach ($i in 1..24) {
    $code = & curl.exe -s -o NUL -w '%{http_code}' -m 8 "https://$fqdn/healthz"
    if ("$code".Trim() -eq '200') { $up = $true; break }
    Start-Sleep -Seconds 10
}

$creds = @("URL:      https://$fqdn", "Benutzer: $AuthUser", "Passwort: $AuthPassword")
Set-Content -Path (Join-Path $WorkDir 'frontend-cloud.txt') -Value $creds -Encoding utf8NoBOM
if ($up) { Write-Ok "Frontend läuft: https://$fqdn" } else { Write-Warn "Die App antwortet noch nicht: az containerapp logs show -n $Name -g $rg --follow" }
Write-Host "Zugangsdaten: $(Join-Path $WorkDir 'frontend-cloud.txt') (nicht in Git)"
Write-Warn 'Demo: Der Verkehr zum lokalen Gateway läuft unverschlüsselt (HTTP) über das Internet. Nur synthetische Daten verwenden.'
