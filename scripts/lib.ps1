# Shared helpers for the Hybrid AI Citadel PowerShell scripts (dot-source: . "$PSScriptRoot/lib.ps1").
Set-StrictMode -Version Latest

$script:KitDir = Split-Path -Parent $PSScriptRoot
$script:StateFile = Join-Path $script:KitDir '.citadel.state.json'

function Write-Info([string]$Text) { Write-Host $Text -ForegroundColor Cyan }
function Write-Ok([string]$Text) { Write-Host $Text -ForegroundColor Green }
function Write-Warn([string]$Text) { Write-Host "WARNUNG: $Text" -ForegroundColor Yellow }

function Invoke-Az {
    # Runs az and throws on a non-zero exit code.
    $out = & az @args
    if ($LASTEXITCODE -ne 0) { throw "az $($args -join ' ') ist fehlgeschlagen (Exit-Code $LASTEXITCODE)." }
    return $out
}

function Get-CitadelState {
    if (Test-Path $script:StateFile) { return Get-Content $script:StateFile -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable }
    return @{}
}

function Set-StageDone([string]$Stage) {
    $state = Get-CitadelState
    $state[$Stage] = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    Set-Content -Path $script:StateFile -Value ($state | ConvertTo-Json) -Encoding utf8NoBOM
}

function Assert-StageDone([string]$Stage, [string]$Hint) {
    if (-not (Get-CitadelState).ContainsKey($Stage)) { throw "Stufe '$Stage' ist noch nicht abgeschlossen. $Hint" }
}
