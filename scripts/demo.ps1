#Requires -Version 7.2
<#
.SYNOPSIS
    Hybrid AI Citadel: the eight demo steps (PowerShell 7 + curl).

.DESCRIPTION
    Local calls go to the self-hosted gateway, either from the "klinik-app" container inside the
    hospital LAN (mode "container", default for Docker Desktop) or via HTTP (mode "http", e.g. VM).
    SYNTHETIC DATA ONLY: all names and numbers in the requests are fictitious.

.EXAMPLE
    ./scripts/demo.ps1
.EXAMPLE
    ./scripts/demo.ps1 -Step 1,2,3,4
.EXAMPLE
    ./scripts/demo.ps1 -Step 7 -RestartTest
.EXAMPLE
    ./scripts/demo.ps1 -NoPause -Yes
#>
[CmdletBinding()]
param(
    [int[]]$Step = @(1, 2, 3, 4, 5, 6, 7, 8),
    [switch]$Yes,
    [switch]$NoPause,
    [ValidateSet('container', 'http')]
    [string]$Mode,
    [switch]$RestartTest,
    [ValidateSet('C0', 'C1', 'C2', 'C3')]
    [string]$BudgetClass = 'C0'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$KitDir = Split-Path -Parent $PSScriptRoot
$WorkDir = Join-Path $KitDir '.work'
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$EnvFile = Join-Path $KitDir '.citadel.env'
if (-not (Test-Path $EnvFile)) { throw 'Datei .citadel.env fehlt. Bitte zuerst ./scripts/deploy.ps1 ausführen.' }

$cfg = @{}
foreach ($line in Get-Content -Path $EnvFile -Encoding utf8) {
    if ($line -match '^\s*([A-Za-z0-9_]+)=(.*)$') { $cfg[$Matches[1]] = $Matches[2].Trim().Trim('"').Trim("'") }
}
function Get-Cfg([string]$Name, [string]$Default = '') {
    if ($cfg.ContainsKey($Name) -and $cfg[$Name]) { return $cfg[$Name] } else { return $Default }
}

$ComposeFile = Join-Path $KitDir 'onprem/docker-compose.yml'
if (-not $PSBoundParameters.ContainsKey('Mode')) { $Mode = Get-Cfg 'CITADEL_LOCAL_CALL_MODE' 'container' }
$LocalUrl = Get-Cfg 'CITADEL_LOCAL_GATEWAY_URL' 'http://localhost:8080'
$CloudUrl = Get-Cfg 'CITADEL_APIM_GATEWAY_URL'
$SshTarget = Get-Cfg 'CITADEL_VM_SSH_TARGET'
$WanNetwork = if ($env:CITADEL_WAN_NETWORK) { $env:CITADEL_WAN_NETWORK } else { 'hybrid-citadel_wan' }
$ApiPath = '/ai/chat/completions'
$ZoneControlPlane = Get-Cfg 'CITADEL_ZONE_CONTROL_PLANE' 'Azure'
$ZoneC2 = Get-Cfg 'CITADEL_ZONE_C2' 'Azure'
$ZoneC0 = Get-Cfg 'CITADEL_ZONE_C0' 'EU data zone'
$Curl = if ($IsWindows) { 'curl.exe' } else { 'curl' }
$script:LinkCut = $false
if (-not $CloudUrl) { throw 'CITADEL_APIM_GATEWAY_URL fehlt in .citadel.env.' }

# ----- Output helpers -----
function Write-Info([string]$Text) { Write-Host $Text -ForegroundColor Cyan }
function Write-Warn([string]$Text) { Write-Host "WARNUNG: $Text" -ForegroundColor Yellow }
function Wait-Step { if (-not $NoPause -and -not [Console]::IsInputRedirected) { [void](Read-Host 'Weiter mit Enter ...') } }
function Confirm-Action([string]$Question) {
    if ($Yes) { return $true }
    if ([Console]::IsInputRedirected) { return $false }
    $a = Read-Host "$Question [j/N]"
    return ($a -match '^[jJyY]$')
}
function Write-StepHeader([int]$Nr, [string]$Title, [string]$Slide) {
    Write-Host ''
    Write-Host "=== Schritt ${Nr}: $Title ===" -ForegroundColor Magenta
    Write-Host "Folie: $Slide" -ForegroundColor DarkGray
}

# ----- Prerequisites -----
foreach ($cmd in @($Curl, 'az')) {
    if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) { throw "'$cmd' nicht gefunden." }
}
if ($Mode -eq 'container' -and -not (Get-Command docker -ErrorAction SilentlyContinue)) { throw "'docker' nicht gefunden (Modus container)." }
$null = az account show -o none 2>$null
if ($LASTEXITCODE -ne 0) { throw 'Nicht bei Azure angemeldet (az login).' }
$SubId = "$(az account show --query id -o tsv)".Trim()

function Get-SubscriptionKey([string]$SubscriptionName) {
    $rg = Get-Cfg 'CITADEL_RESOURCE_GROUP'
    $apim = Get-Cfg 'CITADEL_APIM_NAME'
    $url = "https://management.azure.com/subscriptions/$SubId/resourceGroups/$rg/providers/Microsoft.ApiManagement/service/$apim/subscriptions/$SubscriptionName/listSecrets?api-version=2024-05-01"
    $k = az rest --method post --url $url --query primaryKey -o tsv
    if ($LASTEXITCODE -ne 0 -or -not $k) { throw "Subscription-Key '$SubscriptionName' nicht lesbar." }
    return "$k".Trim()
}
$KeyKlinik = Get-SubscriptionKey (Get-Cfg 'CITADEL_SUB_KLINIK' 'sub-klinik-assistent')
$KeyBudget = Get-SubscriptionKey (Get-Cfg 'CITADEL_SUB_BUDGET' 'sub-budget-demo')

# ----- HTTP helpers -----
function New-ChatBody([string]$System, [string]$User, [int]$MaxTokens = 300) {
    $obj = [ordered]@{
        model       = 'auto'
        messages    = @(
            [ordered]@{ role = 'system'; content = $System },
            [ordered]@{ role = 'user'; content = $User }
        )
        max_tokens  = $MaxTokens
        temperature = 0.2
    }
    return ($obj | ConvertTo-Json -Depth 5 -Compress)
}

function Invoke-Citadel {
    param(
        [ValidateSet('local', 'cloud')][string]$Target,
        [string]$Key,
        [string]$Class,
        [string]$Body
    )
    $hdr = @('-H', 'Content-Type: application/json', '-H', "api-key: $Key", '-H', 'Expect:')
    if ($Class) { $hdr += @('-H', "x-data-class: $Class") }
    $opts = @('-s', '-i', '-m', '180', '-X', 'POST', '--data-binary', '@-', '-w', '\n__CITADEL_META__ %{http_code} %{time_total}\n')
    $raw = $null
    if ($Target -eq 'cloud') {
        $raw = $Body | & $Curl @opts @hdr "$CloudUrl$ApiPath" 2>$null
    }
    elseif ($Mode -eq 'container') {
        $raw = $Body | & docker compose -f $ComposeFile exec -T klinik-app curl @opts @hdr "http://apim-gateway:8080$ApiPath" 2>$null
    }
    else {
        $raw = $Body | & $Curl @opts @hdr "$LocalUrl$ApiPath" 2>$null
    }
    $text = (@($raw) | ForEach-Object { "$_" }) -join "`n"
    $meta = [regex]::Match($text, '__CITADEL_META__ (\d{3}) ([0-9.,]+)')
    $status = if ($meta.Success) { $meta.Groups[1].Value } else { '000' }
    $time = if ($meta.Success) { $meta.Groups[2].Value } else { '?' }
    $content = ($text -replace '(?m)^__CITADEL_META__.*$', '') -replace "`r", ''
    $parts = $content -split "`n`n", 2
    $headers = @{}
    foreach ($l in ($parts[0] -split "`n")) {
        if ($l -match '^([^:]+):\s*(.*)$') { $headers[$Matches[1].ToLowerInvariant()] = $Matches[2] }
    }
    $bodyText = if ($parts.Count -gt 1) { $parts[1].Trim() } else { '' }
    $json = $null
    if ($bodyText.StartsWith('{')) { try { $json = $bodyText | ConvertFrom-Json -ErrorAction Stop } catch { $json = $null } }
    return [pscustomobject]@{ Status = $status; Time = $time; Headers = $headers; Body = $bodyText; Json = $json }
}

function Get-Header($Response, [string]$Name) {
    $v = $Response.Headers[$Name.ToLowerInvariant()]
    if ($null -eq $v) { return '' } else { return $v }
}

function Get-Answer($Response) {
    $j = $Response.Json
    if ($null -ne $j) {
        $p = $j.PSObject.Properties
        if ($p['choices'] -and $j.choices.Count -gt 0) { return "$($j.choices[0].message.content)" }
        if ($p['error'] -and $j.error.PSObject.Properties['message']) { return "$($j.error.message)" }
        if ($p['message']) { return "$($j.message)" }
    }
    return $Response.Body
}

function Show-Request([string]$Title, [string]$Target, [string]$Class) {
    $entry = if ($Target -eq 'cloud') { "Cloud-Gateway (managed, $ZoneControlPlane)" } else { 'lokales Gateway (self-hosted, Spital-RZ)' }
    Write-Host ('{0,-19}: {1}' -f 'Anfrage', $Title)
    Write-Host ('{0,-19}: {1}' -f 'Eingang', $entry)
    Write-Host ('{0,-19}: {1}' -f 'Deklarierte Klasse', $(if ($Class) { $Class } else { '(kein Label)' }))
}

function Show-Result($Response) {
    $color = 'Green'
    if ($Response.Status -match '^4') { $color = 'Yellow' }
    if ($Response.Status -match '^(5|000)') { $color = 'Red' }
    $model = Get-Header $Response 'x-citadel-model'
    if (-not $model -and $null -ne $Response.Json -and $Response.Json.PSObject.Properties['model']) { $model = "$($Response.Json.model)" }
    $answer = (Get-Answer $Response) -replace "\s+", ' '
    if ($answer.Length -gt 280) { $answer = $answer.Substring(0, 280) + ' ...' }
    Write-Host ('{0,-19}: ' -f 'HTTP-Status') -NoNewline; Write-Host $Response.Status -ForegroundColor $color
    Write-Host ('{0,-19}: {1}  (Grund: {2}, PII: {3})' -f 'Effektive Klasse', (Get-Header $Response 'x-citadel-class'), (Get-Header $Response 'x-citadel-reason'), (Get-Header $Response 'x-citadel-pii'))
    Write-Host ('{0,-19}: ' -f 'Route') -NoNewline; Write-Host (Get-Header $Response 'x-citadel-route') -ForegroundColor White
    Write-Host ('{0,-19}: {1}' -f 'Modell', $(if ($model) { $model } else { '-' }))
    Write-Host ('{0,-19}: {1}' -f 'Gateway', (Get-Header $Response 'x-citadel-gateway'))
    Write-Host ('{0,-19}: {1} s' -f 'Latenz', $Response.Time)
    Write-Host ('{0,-19}: {1}' -f 'Antwort (kurz)', $answer)
}

function Test-Status($Response, [string]$Expected, [string]$Text) {
    if ($Response.Status -eq $Expected) { Write-Host "[OK] $Text" -ForegroundColor Green }
    else { Write-Host "[ABWEICHUNG] erwartet $Expected, erhalten $($Response.Status)" -ForegroundColor Yellow }
}

function Test-GatewayReady([int]$Seconds) {
    for ($i = 0; $i -lt $Seconds; $i += 3) {
        if ($Mode -eq 'container') {
            $code = & docker compose -f $ComposeFile exec -T klinik-app curl -s -o /dev/null -w '%{http_code}' -m 3 'http://apim-gateway:8080/status-0123456789abcdef' 2>$null
        }
        else {
            $code = & $Curl -s -o ($IsWindows ? 'NUL' : '/dev/null') -w '%{http_code}' -m 3 "$LocalUrl/status-0123456789abcdef" 2>$null
        }
        if ("$code".Trim() -eq '200') { return $true }
        Start-Sleep -Seconds 3
    }
    return $false
}

# ----- Link control for step 7 -----
# SSH first; if the NSG rule for port 22 is missing (rules can be removed by subscription automation),
# fall back to "az vm run-command", which needs no inbound connectivity.
function Invoke-VmLink([string]$Action) {
    & ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o BatchMode=yes $SshTarget "sudo /opt/hybrid-citadel/offline-link.sh $Action"
    if ($LASTEXITCODE -eq 0) { return $true }
    $rg = Get-Cfg 'CITADEL_RESOURCE_GROUP'
    $vm = if ($rg) { "$(az vm list -g $rg --query '[0].name' -o tsv 2>$null)".Trim() } else { '' }
    if (-not $vm) { return $false }
    Write-Warn "SSH nicht erreichbar, verwende 'az vm run-command' auf $vm (dauert etwa 30 Sekunden)."
    $out = az vm run-command invoke -g $rg -n $vm --command-id RunShellScript --scripts "/opt/hybrid-citadel/offline-link.sh $Action" --query 'value[0].message' -o tsv 2>&1
    Write-Host ($out -join "`n")
    return ($LASTEXITCODE -eq 0)
}
function Disconnect-Link {
    if ($Mode -eq 'container') {
        Write-Info "docker network disconnect $WanNetwork apim-gateway"
        & docker network disconnect $WanNetwork apim-gateway
        if ($LASTEXITCODE -eq 0) { $script:LinkCut = $true }
    }
    elseif ($SshTarget) {
        Write-Info "offline-link.sh cut auf $SshTarget"
        if (Invoke-VmLink 'cut') { $script:LinkCut = $true }
    }
    else {
        Write-Warn 'Modus http ohne SSH-Ziel: Bitte jetzt die Verbindung zu Azure trennen (z. B. WLAN aus oder Firewall-Regel).'
        if (-not [Console]::IsInputRedirected) { [void](Read-Host 'Enter, sobald getrennt ...') }
        $script:LinkCut = $true
    }
}
function Restore-Link {
    if (-not $script:LinkCut) { return }
    if ($Mode -eq 'container') { & docker network connect $WanNetwork apim-gateway 2>$null }
    elseif ($SshTarget) { if (-not (Invoke-VmLink 'restore')) { Write-Warn 'WAN-Link konnte nicht wiederhergestellt werden: auf der VM "sudo /opt/hybrid-citadel/offline-link.sh restore" ausführen.' } }
    else { Write-Warn 'Bitte die Verbindung zu Azure jetzt wiederherstellen.' }
    $script:LinkCut = $false
    Write-Info 'Verbindung wiederhergestellt. Das Gateway holt verpasste Konfigurationsänderungen automatisch nach.'
}

# ----- Demo content (synthetic, fictitious persons and numbers) -----
$SysDe = 'Du bist ein Assistent in einem Schweizer Spital. Antworte kurz, sachlich und auf Deutsch (Schweizer Rechtschreibung).'
$SysTrans = 'Du bist ein Übersetzer für Patienteninformationen. Gib nur die Übersetzungen aus.'
$TxtAustritt = @'
Fasse den folgenden Austrittsbericht in drei kurzen Stichpunkten für die Hausärztin zusammen.

AUSTRITTSBERICHT (synthetisch, fiktive Person)
Patientin: Erika Beispiel, geb. 01.01.1960
Eintritt: 03.11.2026, Austritt: 08.11.2026, Medizinische Klinik
Diagnose: Ambulant erworbene Pneumonie rechts basal
Verlauf: Unter Amoxicillin/Clavulansäure rasche Entfieberung, CRP rückläufig, mobil und selbständig.
Procedere: Antibiotika bis und mit 12.11.2026, klinische Kontrolle bei der Hausärztin in 7 Tagen, Röntgenkontrolle in 6 Wochen.
'@
$TxtKogu = @'
Formuliere eine kurze, höfliche Antwort an die Krankenversicherung «Beispiel Kasse AG» (fiktiv) auf deren Rückfrage zur Kostengutsprache.
Fall KG-2026-0815 (fiktiv): stationäre muskuloskelettale Rehabilitation nach Hüft-Totalprothese, beantragt 21 Tage.
Begründung: eingeschränkte Gehfähigkeit, erhöhtes Sturzrisiko, lebt allein. Bitte um Bestätigung bis 05.12.2026.
'@
$TxtBroschuere = @'
Übersetze den folgenden Text aus einer Präventionsbroschüre ins Französische und ins Italienische:

«Händewaschen schützt. Waschen Sie Ihre Hände regelmässig während mindestens 20 Sekunden mit Wasser und Seife, besonders vor dem Essen und nach dem Husten oder Niesen.»
'@
$TxtMail = @'
Fasse diese E-Mail in einem Satz zusammen:

Von: empfang@spital-beispiel.invalid
Betreff: Unterlagen Herr Muster

Guten Tag
Anbei die Unterlagen für Herrn Max Muster (fiktiv), AHV-Nr. 756.0000.0000.00. Bitte rufen Sie uns bis Freitag zurück.
Freundliche Grüsse
Empfang Bettenstation
'@
$TxtBudget = 'Nenne drei Tipps für gesunden Schlaf, je ein Satz.'

try {
    Write-Info "Lokales Gateway: Modus $Mode | Cloud-Gateway: $CloudUrl"
    if (Test-GatewayReady 6) { Write-Host '[OK] Lokales Gateway bereit (Status-Endpunkt 200).' -ForegroundColor Green }
    else { Write-Warn "Lokales Gateway antwortet nicht. 'cd onprem; docker compose ps' und 'docker compose logs apim-gateway' prüfen." }

    if ($Step -contains 1) {
        Write-StepHeader 1 'Austrittsbericht zusammenfassen (Label C3)' 'Routing im Alltag: vier Anfragen'
        Show-Request 'Austrittsbericht zusammenfassen' 'local' 'C3'
        $r = Invoke-Citadel -Target local -Key $KeyKlinik -Class 'C3' -Body (New-ChatBody $SysDe $TxtAustritt 250)
        Show-Result $r; Test-Status $r '200' 'C3 bleibt lokal (Route local).'
        Wait-Step
    }

    if ($Step -contains 2) {
        Write-StepHeader 2 'Antwort auf eine Kostengutsprache formulieren (Label C2)' 'Routing im Alltag: vier Anfragen'
        Show-Request 'Antwort auf eine Kostengutsprache' 'local' 'C2'
        $r = Invoke-Citadel -Target local -Key $KeyKlinik -Class 'C2' -Body (New-ChatBody $SysDe $TxtKogu 300)
        Show-Result $r; Test-Status $r '200' "C2 geht nach Azure OpenAI ($ZoneC2), Route azure-ch-north."
        Wait-Step
    }

    if ($Step -contains 3) {
        Write-StepHeader 3 'Präventionsbroschüre DE -> FR/IT übersetzen (Label C0)' 'Routing im Alltag: vier Anfragen'
        Show-Request 'Präventionsbroschüre übersetzen' 'local' 'C0'
        $r = Invoke-Citadel -Target local -Key $KeyKlinik -Class 'C0' -Body (New-ChatBody $SysTrans $TxtBroschuere 300)
        Show-Result $r; Test-Status $r '200' "C0 geht nach Azure OpenAI ($ZoneC0), Route azure-eu-datazone."
        Wait-Step
    }

    if ($Step -contains 4) {
        Write-StepHeader 4 'E-Mail ohne Label, enthält eine AHV-Nummer' 'Routing im Alltag: vier Anfragen'
        Show-Request 'E-Mail zusammenfassen (fiktive AHV-Nr. 756.0000.0000.00)' 'local' ''
        $r = Invoke-Citadel -Target local -Key $KeyKlinik -Class '' -Body (New-ChatBody $SysDe $TxtMail 120)
        Show-Result $r; Test-Status $r '200' 'PII gefunden -> als C3 behandelt -> lokal (Grund pii-detected).'
        Wait-Step
    }

    if ($Step -contains 5) {
        Write-StepHeader 5 'C3-Anfrage an das CLOUD-Gateway' 'Ein kontrollierter Eingang'
        Show-Request 'Austrittsbericht (C3) direkt an die Cloud' 'cloud' 'C3'
        $r = Invoke-Citadel -Target cloud -Key $KeyKlinik -Class 'C3' -Body (New-ChatBody $SysDe $TxtAustritt 250)
        Show-Result $r; Test-Status $r '403' "Cloud-Gateway verweigert C3 ('C3 darf die Cloud nicht erreichen')."
        Wait-Step
    }

    if ($Step -contains 6) {
        Write-StepHeader 6 'Token-Budget des Zugriffsvertrags überschritten' 'Ein kontrollierter Eingang'
        Write-Info "Zugriffsvertrag 'budget-demo' (kleines Budget pro Minute), Klasse $BudgetClass, bis zu 6 Anfragen in Folge."
        $got429 = $false
        foreach ($n in 1..6) {
            $r = Invoke-Citadel -Target local -Key $KeyBudget -Class $BudgetClass -Body (New-ChatBody $SysDe $TxtBudget 150)
            Write-Host ('  Anfrage {0}: HTTP {1} | verbraucht: {2} | verbleibend: {3} | Retry-After: {4}' -f $n, $r.Status, (Get-Header $r 'x-citadel-tokens-consumed'), (Get-Header $r 'x-citadel-tokens-remaining'), (Get-Header $r 'retry-after'))
            if ($r.Status -eq '429') { $got429 = $true; break }
        }
        if ($got429) { Write-Host '[OK] 429 Too Many Requests: Budget des Zugriffsvertrags erschöpft.' -ForegroundColor Green }
        else { Write-Warn 'Kein 429 erhalten. Budget (CITADEL_TPM_BUDGET) verkleinern oder Schritt wiederholen.' }
        Wait-Step
    }

    if ($Step -contains 7) {
        Write-StepHeader 7 'Offline-Test: Verbindung zu Azure trennen' 'Ein kontrollierter Eingang'
        Write-Info 'Erwartung: C3 läuft lokal weiter (letzte Konfiguration, fail static); C2/C0 scheitern sauber mit 503.'
        if (Confirm-Action 'Verbindung des lokalen Gateways zu Azure jetzt trennen?') {
            Disconnect-Link
            Start-Sleep -Seconds 3
            Show-Request 'Austrittsbericht (C3) bei getrenntem Link' 'local' 'C3'
            $r = Invoke-Citadel -Target local -Key $KeyKlinik -Class 'C3' -Body (New-ChatBody $SysDe $TxtAustritt 150)
            Show-Result $r; Test-Status $r '200' 'C3 läuft offline weiter.'
            Show-Request 'Kostengutsprache (C2) bei getrenntem Link' 'local' 'C2'
            $r = Invoke-Citadel -Target local -Key $KeyKlinik -Class 'C2' -Body (New-ChatBody $SysDe $TxtKogu 150)
            Show-Result $r; Test-Status $r '503' 'C2 scheitert sauber, keine Umleitung.'
            Show-Request 'Broschüre (C0) bei getrenntem Link' 'local' 'C0'
            $r = Invoke-Citadel -Target local -Key $KeyKlinik -Class 'C0' -Body (New-ChatBody $SysTrans $TxtBroschuere 150)
            Show-Result $r; Test-Status $r '503' 'C0 scheitert sauber, keine Umleitung.'
            if ($RestartTest -and $Mode -eq 'container') {
                Write-Info 'Neustart des Gateways OHNE Azure-Verbindung (Start aus dem Konfigurations-Backup) ...'
                & docker restart apim-gateway | Out-Null
                if (Test-GatewayReady 60) {
                    $r = Invoke-Citadel -Target local -Key $KeyKlinik -Class 'C3' -Body (New-ChatBody $SysDe $TxtAustritt 120)
                    Show-Result $r; Test-Status $r '200' 'Gateway startet aus dem Backup und bedient C3 weiter.'
                }
                else { Write-Warn 'Gateway nach Neustart nicht bereit (Backup-Volume prüfen: docker compose logs apim-gateway).' }
            }
            Restore-Link
            Write-Info 'Telemetrie aus der Offline-Zeit fehlt in Azure (laut Learn geht sie während des Unterbruchs verloren); lokale Logs: docker compose logs apim-gateway'
        }
        else { Write-Info 'Offline-Test übersprungen.' }
        Wait-Step
    }

    if ($Step -contains 8) {
        Write-StepHeader 8 'Nachweis: Entscheidungen im Log (KQL)' 'Nachweis statt Versprechen'
        Write-Info 'Hinweis: Telemetrie erscheint mit einigen Minuten Verzögerung. Weitere Abfragen: kql/nachweis.kql'
        $kql = @'
AppTraces
| where TimeGenerated > ago(3h)
| extend decision = tostring(Properties["citadel.decision"])
| where isnotempty(decision)
| project TimeGenerated, decision, declared = tostring(Properties["citadel.declared"]), class = tostring(Properties["citadel.class"]), reason = tostring(Properties["citadel.reason"]), route = tostring(Properties["citadel.route"]), gateway = tostring(Properties["citadel.gateway"])
| order by TimeGenerated desc
| take 25
'@
        $queryFile = Join-Path $WorkDir 'kql-query.json'
        Set-Content -Path $queryFile -Value (@{ query = $kql; timespan = 'PT3H' } | ConvertTo-Json -Compress) -Encoding utf8NoBOM
        $ws = Get-Cfg 'CITADEL_LAW_CUSTOMER_ID'
        $resultJson = az rest --method post --url "https://api.loganalytics.io/v1/workspaces/$ws/query" --resource 'https://api.loganalytics.io' --body "@$queryFile" -o json 2>$null
        if ($LASTEXITCODE -eq 0 -and $resultJson) {
            $result = ($resultJson -join "`n") | ConvertFrom-Json
            $table = $result.tables[0]
            if ($table.rows.Count -eq 0) { Write-Warn 'Noch keine Einträge (Ingestion-Verzögerung). In 2-5 Minuten erneut: ./scripts/demo.ps1 -Step 8' }
            else {
                $cols = @($table.columns | ForEach-Object { $_.name })
                $rows = foreach ($row in $table.rows) {
                    $o = [ordered]@{}
                    for ($i = 0; $i -lt $cols.Count; $i++) { $o[$cols[$i]] = $row[$i] }
                    [pscustomobject]$o
                }
                $rows | Format-Table -AutoSize | Out-String -Width 220 | Write-Host
            }
        }
        else {
            Write-Warn 'Abfrage fehlgeschlagen. Alternativ im Portal: Log Analytics > Logs > kql/nachweis.kql'
        }
    }
    Write-Host ''
    Write-Host 'Demo beendet.' -ForegroundColor White
}
finally {
    Restore-Link
}
