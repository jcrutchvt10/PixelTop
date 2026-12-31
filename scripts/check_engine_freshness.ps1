## Compares the vendored scrcpy fork base (patches/BASE) with the newest
## upstream release tag. Exits 1 when the fork is behind upstream so CI can
## flag it (use as a warning step; it does not fail the build by itself).
[CmdletBinding()]
param([switch]$FailOnDrift)

$repoRoot = Split-Path -Parent $PSScriptRoot
$baseFile = Join-Path $repoRoot 'patches\BASE'
if (-not (Test-Path $baseFile)) {
    Write-Host "patches/BASE missing - cannot determine fork base"
    exit 2
}
$baseLine = (Get-Content $baseFile -First 1).Trim()
$baseTag = ($baseLine -split '\s+')[0]
Write-Host "fork base: $baseTag"

$tags = git ls-remote --tags --refs https://github.com/genymobile/scrcpy.git 'refs/tags/v[0-9]*' |
    ForEach-Object { ($_ -split "\t")[1] -replace 'refs/tags/', '' }
if (-not $tags) {
    Write-Host 'could not list upstream tags (network?)'
    exit 2
}

# Stable release tags only, sorted by version (v5.10 > v5.2).
$stable = $tags | Where-Object { $_ -match '^v\d+\.\d+(\.\d+)?$' }
$sorted = $stable | Sort-Object {
    $parts = $_.TrimStart('v').Split('.') | ForEach-Object { [int]$_ }
    while ($parts.Count -lt 3) { $parts += 0 }
    [version]("{0}.{1}.{2}" -f $parts[0], $parts[1], $parts[2])
}
$latest = $sorted[-1]
Write-Host "latest upstream: $latest"

if ($baseTag -eq $latest) {
    Write-Host "engine is current"
    exit 0
}

$baseV = [version]((($baseTag.TrimStart('v')).Split('.') + @('0','0','0'))[0..2] -join '.')
$latestV = [version]((($latest.TrimStart('v')).Split('.') + @('0','0','0'))[0..2] -join '.')
if ($baseV -lt $latestV) {
    Write-Host "WARNING: fork base $baseTag is older than upstream $latest"
    if ($FailOnDrift) { exit 1 }
    exit 0
}
Write-Host "fork base is at or ahead of upstream ($baseTag >= $latest)"
exit 0
