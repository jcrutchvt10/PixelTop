<#
.SYNOPSIS
  Fail if the shipped dist/scrcpy-win64/scrcpy-server does not match the
  server built from this checkout's scrcpy/ fork (patches included).

.DESCRIPTION
  Drift between the fork sources and the copied dist server once shipped a
  binary missing patch 0010. This compares SHA256 hashes; it is a warning
  (exit 0) when either side is absent — e.g. a fresh CI checkout without
  dist/ — and an error (exit 1) only on a real mismatch.

.PARAMETER BuiltPath
  Path to the just-built server apk. Defaults to the newest
  scrcpy/server/build/outputs/apk/release/*.apk, or out/scrcpy-server
  (the build-engine workflow artifact dir) when present.

.PARAMETER DistPath
  Path to the shipped server. Defaults to dist/scrcpy-win64/scrcpy-server
  relative to the repo root.
#>
param(
    [string]$BuiltPath,
    [string]$DistPath
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

if (-not $DistPath) {
    $DistPath = Join-Path $root 'dist/scrcpy-win64/scrcpy-server'
}
if (-not $BuiltPath) {
    $candidates = @(
        (Join-Path $root 'out/scrcpy-server')
    )
    $apkDir = Join-Path $root 'scrcpy/server/build/outputs/apk/release'
    if (Test-Path -LiteralPath $apkDir) {
        $candidates += Get-ChildItem -LiteralPath $apkDir -Filter '*.apk' |
            Sort-Object LastWriteTime -Descending | ForEach-Object FullName
    }
    $BuiltPath = $candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
}

if (-not (Test-Path -LiteralPath $DistPath)) {
    Write-Warning "dist server not present ($DistPath); skipping hash check"
    exit 0
}
if (-not $BuiltPath -or -not (Test-Path -LiteralPath $BuiltPath)) {
    Write-Warning "built server not found; skipping hash check (build :server:assembleRelease first)"
    exit 0
}

$distHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $DistPath).Hash
$builtHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $BuiltPath).Hash
Write-Output "dist  ($DistPath): $distHash"
Write-Output "built ($BuiltPath): $builtHash"

if ($distHash -ne $builtHash) {
    Write-Error @"
MISMATCH: dist/scrcpy-win64/scrcpy-server is stale relative to the scrcpy fork sources.
Re-copy the built server over dist:
  copy "$BuiltPath" "$DistPath"
"@
    exit 1
}
Write-Output "OK: dist server matches built server"
exit 0
