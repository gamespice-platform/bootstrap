# Fetch every repository's content.lock.json in the tree (the all-in-one run); the same as fetch_all.sh.
#   .\tools\fetch_all.ps1 [-Projects DIR] [-Only a,b] [-Except a,b] [-Cdn URL] [-List] [-Strict] [-IncludeStale]
# Each lock is announced with its folder and origin. A lock whose origin host is listed in tools\retired_origins.txt is a stale
# pre-rename clone: SKIPPED with a STALE line (counted as skipped, failed only with -Strict; -IncludeStale fetches it anyway). Only when the lock's origin would really be used: with -Cdn, GS_CDN_URL or
# GS_PACKS_FROM (environment or gs-bootstrap\.env) the origin is never contacted, and nothing is skipped.
# Nothing is ever deleted; the summary lists the stale folders.
param([string]$Projects, [string[]]$Only = @(), [string[]]$Except = @(), [string]$Cdn, [switch]$List, [switch]$Strict, [switch]$IncludeStale)
$ErrorActionPreference = 'Stop'
if (-not $Projects) { $Projects = Split-Path -Parent (Split-Path -Parent $PSScriptRoot) }
$bad = 0; $n = 0; $skipped = 0; $stale = @()
$override = [bool]($Cdn -or $env:GS_CDN_URL -or $env:GS_PACKS_FROM)
$envFile = Join-Path (Split-Path -Parent $PSScriptRoot) '.env'
if (-not $override -and (Test-Path $envFile) -and (Select-String -Path $envFile -Pattern '^\s*(GS_CDN_URL|GS_PACKS_FROM)=\S' -Quiet)) { $override = $true }
$retired = @(Get-Content (Join-Path $PSScriptRoot 'retired_origins.txt') -ErrorAction SilentlyContinue | ForEach-Object { ($_ -replace '#.*', '').Trim() } | Where-Object { $_ })
foreach ($lock in Get-ChildItem -Path $Projects -Directory | ForEach-Object { Join-Path $_.FullName 'content.lock.json' } | Where-Object { Test-Path $_ }) {
    $dir = Split-Path -Parent $lock
    $a = @{}
    if ($Only.Count) { $a.Only = $Only }
    if ($Except.Count) { $a.Except = $Except }
    if ($Cdn) { $a.Cdn = $Cdn }
    if ($List) { $a.List = $true }
    $deploy = Join-Path $Projects 'gs-server-deploy'
    if (Test-Path $deploy) { $a.Packs = Join-Path $deploy 'content\packs' }
    if ((Test-Path (Join-Path $deploy 'cfg')) -and -not (Test-Path (Join-Path $dir 'cfg'))) { $a.Cfg = Join-Path $deploy 'cfg' }
    $origin = ''; try { $origin = [string](Get-Content -Raw $lock | ConvertFrom-Json).origin } catch { }
    $ohost = ($origin -replace '^[a-z]+://', '') -replace '[/:].*$', ''
    Write-Host "== $(Split-Path -Leaf $dir)  (origin $(if ($origin) { $origin } else { 'none' }); $lock)"; $n++
    if (-not $IncludeStale -and -not $override -and $ohost -and ($retired -contains $ohost)) {
        Write-Host "STALE lock in $dir (origin $ohost is retired): git pull / checkout main, or delete this duplicate clone" -ForegroundColor Yellow
        $stale += $dir; $skipped++; if ($Strict) { $bad++ }; continue
    }
    & (Join-Path $PSScriptRoot 'fetch_lock.ps1') $lock @a
    if ($LASTEXITCODE) { Write-Host "fetch_all: FAILED lock $lock" -ForegroundColor Red; $bad++ }
}
if (-not $n) { Write-Host "fetch_all: no content.lock.json under $Projects" }
Write-Host "fetch_all: $n lock files, $bad failed, $skipped skipped as stale"
if ($stale.Count) { Write-Host 'fetch_all: stale folders (retired origin; nothing was deleted):'; $stale | ForEach-Object { Write-Host "  $_" } }
exit ([int]($bad -gt 0))
