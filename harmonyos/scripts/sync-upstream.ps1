#!/usr/bin/env pwsh
<#
.SYNOPSIS
  Sync Cicada-ohos with upstream wquguru/cicada, refresh shared resources, and run tests.
#>
param(
  [string]$UpstreamRemote = 'upstream',
  [string]$UpstreamBranch = 'main',
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = Split-Path -Parent (Split-Path -Parent $scriptDir)

Push-Location $repoRoot
try {
  Write-Host "[1/4] Fetching $UpstreamRemote/$UpstreamBranch..."
  git fetch $UpstreamRemote $UpstreamBranch
  if ($LASTEXITCODE -ne 0) { throw "git fetch failed" }

  $ahead = git rev-list --count "HEAD..$UpstreamRemote/$UpstreamBranch"
  Write-Host "Upstream has $ahead new commit(s)."
  if ([int]$ahead -gt 0) {
    git log --oneline "HEAD..$UpstreamRemote/$UpstreamBranch"
  }

  if ($DryRun) {
    Write-Host "DryRun enabled; skipping merge."
    return
  }

  if ([int]$ahead -gt 0) {
    Write-Host "[2/4] Merging $UpstreamRemote/$UpstreamBranch..."
    git merge --no-edit "$UpstreamRemote/$UpstreamBranch"
    if ($LASTEXITCODE -ne 0) { throw "Merge conflict detected. Resolve conflicts and re-run." }
  } else {
    Write-Host "[2/4] Already up to date with $UpstreamRemote/$UpstreamBranch."
  }

  Write-Host "[3/4] Re-syncing shared upstream resources into harmonyos/..."
  python "$scriptDir\sync-resources.py"
  if ($LASTEXITCODE -ne 0) { throw "sync-resources.py failed" }

  Write-Host "[4/4] Running automated unit & fixture regression tests..."
  & "$scriptDir\test.ps1"
  if ($LASTEXITCODE -ne 0) { throw "test.ps1 failed" }

  Write-Host "Upstream sync and verification completed successfully."
} finally {
  Pop-Location
}
