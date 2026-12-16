#!/usr/bin/env pwsh
<#
.SYNOPSIS
  Run Cicada-ohos automated core unit tests, upstream fixture parity tests, and localization checks.
#>
param(
  [string]$DevEcoHome = $env:DEVECO_HOME
)

$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ohosDir = Split-Path -Parent $scriptDir
$repoRoot = Split-Path -Parent $ohosDir

if (-not $DevEcoHome) {
  foreach ($cand in @('D:\DevEco-Studio', 'C:\Program Files\Huawei\DevEco Studio', 'D:\Program Files\Huawei\DevEco Studio')) {
    if (Test-Path "$cand\tools\arktsdoc\node_modules\typescript") {
      $DevEcoHome = $cand
      break
    }
  }
}

Write-Host "[1/2] Ensuring upstream resources are synced..."
python "$scriptDir\sync-resources.py"
if ($LASTEXITCODE -ne 0) { throw "sync-resources.py failed" }

Write-Host "[2/2] Running Cicada-ohos core & upstream-fixture test suite..."
$env:CICADA_REPO_ROOT = $repoRoot
if ($DevEcoHome) {
  $env:CICADA_TS_DIR = "$DevEcoHome\tools\arktsdoc\node_modules\typescript"
}
node "$ohosDir\tests\run-tests.mjs"
if ($LASTEXITCODE -ne 0) { throw "Unit tests failed" }
