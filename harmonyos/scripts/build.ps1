#!/usr/bin/env pwsh
<#
.SYNOPSIS
  Build Cicada-ohos native HarmonyOS NEXT HAP (debug or release).
.EXAMPLE
  ./harmonyos/scripts/build.ps1
  ./harmonyos/scripts/build.ps1 -Mode release
#>
param(
  [ValidateSet('debug', 'release')]
  [string]$Mode = 'debug',
  [ValidateSet('default', 'official')]
  [string]$Product = 'default',
  [string]$DevEcoHome = $env:DEVECO_HOME
)

$ErrorActionPreference = 'Stop'

if (-not $DevEcoHome) {
  foreach ($cand in @('D:\DevEco-Studio', 'C:\Program Files\Huawei\DevEco Studio', 'D:\Program Files\Huawei\DevEco Studio')) {
    if (Test-Path "$cand\tools\hvigor\bin\hvigorw.bat") {
      $DevEcoHome = $cand
      break
    }
  }
}

if (-not $DevEcoHome -or -not (Test-Path "$DevEcoHome\tools\hvigor\bin\hvigorw.bat")) {
  throw "DevEco Studio not found. Set DEVECO_HOME or pass -DevEcoHome <path>."
}

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ohosDir = Split-Path -Parent $scriptDir

Write-Host "[1/3] Syncing upstream resources (strings, voiceprint model, sample audio, pinyin, VERSION)..."
python "$scriptDir\sync-resources.py"
if ($LASTEXITCODE -ne 0) { throw "sync-resources.py failed" }

$env:DEVECO_SDK_HOME = "$DevEcoHome\sdk"
$env:OHOS_BASE_SDK_HOME = "$DevEcoHome\sdk"
$env:PATH = "$DevEcoHome\tools\node;$DevEcoHome\tools\ohpm\bin;$DevEcoHome\tools\hvigor\bin;$env:PATH"

Push-Location $ohosDir
try {
  Write-Host "[2/3] Installing OHPM dependencies..."
  & "$DevEcoHome\tools\ohpm\bin\ohpm.bat" install --all
  if ($LASTEXITCODE -ne 0) { throw "ohpm install failed" }

  Write-Host "[3/3] Assembling native HAP (product=$Product, mode=$Mode)..."
  & "$DevEcoHome\tools\hvigor\bin\hvigorw.bat" --mode module -p product=$Product -p buildMode=$Mode assembleHap --no-daemon
  if ($LASTEXITCODE -ne 0) { throw "hvigorw assembleHap failed" }

  $hapDir = Join-Path $ohosDir "entry\build\$Product\outputs\default"
  Write-Host "Build succeeded. Artifacts in ${hapDir}:"
  Get-ChildItem $hapDir -Filter "*.hap" | Select-Object Name, Length, FullName | Format-Table -AutoSize
} finally {
  Pop-Location
}
