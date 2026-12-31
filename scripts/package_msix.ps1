<#
.SYNOPSIS
  Builds an MSIX package for Android Desktop from the packaged layout.

.DESCRIPTION
  Consumes the output of scripts/package.ps1 (dist\AndroidDex) and produces:
    dist\msix\AndroidDesktop_<version>.msix
  Plus a self-signed certificate (optional, -SelfSign) so the package can be
  installed locally for testing. For distribution, sign with a real cert:

    signtool sign /fd SHA256 /a /tr http://timestamp.digicert.com /td SHA256 \
      dist\msix\AndroidDesktop_<version>.msix

  Requirements: Windows SDK (makeappx.exe), and for -SelfSign an elevated shell.

.PARAMETER Version
  MSIX version (four parts, e.g. 1.0.0.0). Defaults to host pubspec version + .0.

.PARAMETER SelfSign
  Create/trust a self-signed cert (CN=AndroidDesktop.Dev) and sign the package.

.PARAMETER Configuration
  Passed through to the launcher target (informational only).
#>
[CmdletBinding()]
param(
    [string]$Version,
    [switch]$SelfSign
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot
$Packaged = Join-Path $RepoRoot 'dist\AndroidDex'
if (-not (Test-Path (Join-Path $Packaged 'Android Desktop.exe'))) {
    throw "Packaged app not found at $Packaged - run scripts\package.ps1 first."
}

if (-not $Version) {
    $pubspec = Get-Content (Join-Path $RepoRoot 'host\pubspec.yaml') -Raw
    if ($pubspec -match 'version:\s*([0-9.]+)') { $Version = "$($Matches[1]).0" }
    else { throw 'could not read version from host/pubspec.yaml; pass -Version' }
}
Write-Host "MSIX version: $Version"

# --- locate makeappx.exe (newest Windows Kit) -------------------------------
$kits = @("${env:ProgramFiles(x86)}\Windows Kits\10\bin", "$env:ProgramFiles\Windows Kits\10\bin") |
    Where-Object { Test-Path $_ }
$makeappx = $kits | ForEach-Object {
    Get-ChildItem $_ -Directory | Sort-Object Name -Descending |
        ForEach-Object { Join-Path $_.FullName 'x64\makeappx.exe' }
} | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $makeappx) { throw 'makeappx.exe not found - install the Windows SDK (App Certification Kit).' }
Write-Host "makeappx: $makeappx"

# --- stage ------------------------------------------------------------------
$Stage = Join-Path $RepoRoot 'dist\msix\stage'
if (Test-Path $Stage) { Remove-Item $Stage -Recurse -Force }
New-Item -ItemType Directory -Force -Path $Stage | Out-Null
Copy-Item (Join-Path $Packaged '*') $Stage -Recurse -Force
# The launcher .cmd writes per-user env; MSIX has its own shortcut model.
Remove-Item (Join-Path $Stage 'Android Desktop.cmd'), (Join-Path $Stage 'README-DIST.txt') -Force -ErrorAction SilentlyContinue

# --- assets from the .ico ---------------------------------------------------
Add-Type -AssemblyName System.Drawing
$Assets = Join-Path $Stage 'Assets'
New-Item -ItemType Directory -Force -Path $Assets | Out-Null
$icoPath = Join-Path $RepoRoot 'host\windows\runner\resources\app_icon.ico'
$ico = New-Object System.Drawing.Icon($icoPath, 256, 256)
$src = $ico.ToBitmap()
function Save-Resized([System.Drawing.Image]$img, [int]$w, [int]$h, [string]$name) {
    $bmp = New-Object System.Drawing.Bitmap($w, $h)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.DrawImage($img, 0, 0, $w, $h)
    $g.Dispose()
    $bmp.Save((Join-Path $Assets $name), [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
}
Save-Resized $src 44 44 'Square44x44Logo.png'
Save-Resized $src 150 150 'Square150x150Logo.png'
Save-Resized $src 310 150 'Wide310x150Logo.png'
Save-Resized $src 50 50 'StoreLogo.png'
$src.Dispose(); $ico.Dispose()

# --- manifest ---------------------------------------------------------------
$manifest = @"
<?xml version="1.0" encoding="utf-8"?>
<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10"
         xmlns:uap="http://schemas.microsoft.com/appx/manifest/uap/windows10"
         xmlns:rescap="http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities"
         IgnorableNamespaces="uap rescap">
  <Identity Name="AndroidDesktop.AndroidDex"
            Publisher="CN=AndroidDesktop.Dev"
            Version="$Version" />
  <Properties>
    <DisplayName>Android Desktop</DisplayName>
    <PublisherDisplayName>Android Desktop Contributors</PublisherDisplayName>
    <Description>Android apps in desktop windows on Windows, backed by a scrcpy engine and a companion app.</Description>
    <Logo>Assets\Square150x150Logo.png</Logo>
  </Properties>
  <Resources>
    <Resource Language="en-us" />
  </Resources>
  <Dependencies>
    <TargetDeviceFamily Name="Windows.Desktop" MinVersion="10.0.19041.0" MaxVersionTested="10.0.26100.0" />
  </Dependencies>
  <Capabilities>
    <rescap:Capability Name="runFullTrust" />
  </Capabilities>
  <Applications>
    <Application Id="AndroidDesktop" Executable="Android Desktop.exe" EntryPoint="Windows.FullTrustApplication">
      <uap:VisualElements DisplayName="Android Desktop"
                          Description="Android apps in desktop windows on Windows"
                          Square150x150Logo="Assets\Square150x150Logo.png"
                          Square44x44Logo="Assets\Square44x44Logo.png"
                          BackgroundColor="transparent">
        <uap:DefaultTile Wide310x150Logo="Assets\Wide310x150Logo.png" />
      </uap:VisualElements>
    </Application>
  </Applications>
</Package>
"@
Set-Content -Path (Join-Path $Stage 'AppxManifest.xml') -Value $manifest -Encoding UTF8

# --- pack -------------------------------------------------------------------
$outDir = Join-Path $RepoRoot 'dist\msix'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$msix = Join-Path $outDir "AndroidDesktop_$Version.msix"
if (Test-Path $msix) { Remove-Item $msix -Force }
& $makeappx pack /d $Stage /p $msix /o | Out-Host
if ($LASTEXITCODE -ne 0) { throw "makeappx failed with exit code $LASTEXITCODE" }
Write-Host "Packaged: $msix"

if ($SelfSign) {
    Write-Host 'Creating self-signed certificate (requires an elevated shell)...'
    $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=AndroidDesktop.Dev' `
        -KeyUsage DigitalSignature -CertStoreLocation 'Cert:\LocalMachine\My' `
        -NotAfter (Get-Date).AddYears(3)
    Export-Certificate -Cert $cert -FilePath (Join-Path $outDir 'AndroidDesktop.Dev.cer') | Out-Null
    Import-Certificate -FilePath (Join-Path $outDir 'AndroidDesktop.Dev.cer') -CertStoreLocation 'Cert:\LocalMachine\Root' | Out-Null
    $signtool = ($kits | ForEach-Object {
        Get-ChildItem $_ -Directory | Sort-Object Name -Descending |
            ForEach-Object { Join-Path $_.FullName 'x64\signtool.exe' }
    } | Where-Object { Test-Path $_ } | Select-Object -First 1)
    & $signtool sign /fd SHA256 /a $msix
    Write-Host 'Signed with self-signed cert (CN=AndroidDesktop.Dev).'
    Write-Host 'Install:  double-click the .msix (cert already placed in LocalMachine\Root).'
    Write-Host 'Publish:  remove -SelfSign and use a real code-signing cert + trusted timestamp.'
} else {
    Write-Host 'Unsigned package. For local install either:'
    Write-Host '  - re-run with -SelfSign (elevated), or'
    Write-Host '  - sign with your own certificate:'
    Write-Host '      signtool sign /fd SHA256 /a /tr http://timestamp.digicert.com /td SHA256 "'"$msix"'"'
}
