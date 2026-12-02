[CmdletBinding()]
param(
    # Package the companion release APK instead of the debug APK.
    [switch]$ReleaseCompanion
)

$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot
$HostRelease = Join-Path $RepoRoot 'host\build\windows\x64\runner\Release'
$HostExe = Join-Path $HostRelease 'androidex_host.exe'
$EngineSource = Join-Path $RepoRoot 'dist\scrcpy-win64'
$EngineExe = Join-Path $EngineSource 'scrcpy.exe'
$CompanionDebug = Join-Path $RepoRoot 'companion\app\build\outputs\apk\debug\app-debug.apk'
$CompanionRelease = Join-Path $RepoRoot 'companion\app\build\outputs\apk\release\app-release.apk'
$CompanionApk = if ($ReleaseCompanion) { $CompanionRelease } else { $CompanionDebug }
$OutRoot = Join-Path $RepoRoot 'dist\AndroidDex'

function Assert-Path([string]$Path, [string]$Description) {
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "$Description not found: $Path"
    }
}

Write-Host 'Checking packaging inputs...'
Assert-Path $HostExe 'Flutter Windows release build'
Assert-Path (Join-Path $HostRelease 'flutter_windows.dll') 'Flutter Windows runtime'
Assert-Path (Join-Path $HostRelease 'data') 'Flutter asset bundle'
Assert-Path $EngineExe 'scrcpy engine'
Assert-Path (Join-Path $EngineSource 'scrcpy-server') 'scrcpy server'
Assert-Path (Join-Path $EngineSource 'adb.exe') 'bundled adb'
Assert-Path $CompanionApk 'Companion APK (build it first)'

if (Test-Path -LiteralPath $OutRoot) {
    Write-Host "Removing previous package: $OutRoot"
    Remove-Item -LiteralPath $OutRoot -Recurse -Force
}

New-Item -ItemType Directory -Force -Path $OutRoot, (Join-Path $OutRoot 'engine') | Out-Null

Write-Host 'Copying Flutter host...'
Copy-Item -Path (Join-Path $HostRelease '*') -Destination $OutRoot -Recurse -Force
Rename-Item -LiteralPath (Join-Path $OutRoot 'androidex_host.exe') -NewName 'Android Desktop.exe'

Write-Host 'Copying scrcpy engine...'
Copy-Item -Path (Join-Path $EngineSource '*') -Destination (Join-Path $OutRoot 'engine') -Recurse -Force
# adb replaces itself in place when it self-updates; never ship the backup.
Remove-Item -LiteralPath (Join-Path $OutRoot 'engine\adb.exe.old') -Force -ErrorAction SilentlyContinue

Write-Host 'Copying licenses and notices...'
New-Item -ItemType Directory -Force -Path (Join-Path $OutRoot 'licenses') | Out-Null
Copy-Item -LiteralPath (Join-Path $RepoRoot 'NOTICE') -Destination (Join-Path $OutRoot 'licenses\NOTICE') -Force
Copy-Item -LiteralPath (Join-Path $RepoRoot 'scrcpy\LICENSE') -Destination (Join-Path $OutRoot 'licenses\LICENSE-scrcpy.txt') -Force
Copy-Item -LiteralPath (Join-Path $EngineSource 'LICENSE.txt') -Destination (Join-Path $OutRoot 'licenses\LICENSE-engine.txt') -Force

Write-Host 'Copying companion APK...'
$CompanionName = if ($ReleaseCompanion) { 'Android Desktop Companion.apk' } else { 'Android Desktop Companion (debug).apk' }
Copy-Item -LiteralPath $CompanionApk -Destination (Join-Path $OutRoot $CompanionName) -Force

# Ask Windows to run the shell on the high-performance GPU (hybrid laptops:
# NVIDIA/AMD dGPU instead of the iGPU). Per-user setting, same as Settings >
# Display > Graphics > High performance. GpuPreference=2.
$HostExePackaged = Join-Path $OutRoot 'Android Desktop.exe'
$GpuKey = 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'
if (-not (Test-Path $GpuKey)) { New-Item -Path $GpuKey -Force | Out-Null }
Set-ItemProperty -Path $GpuKey -Name $HostExePackaged -Value 'GpuPreference=2;' -Type String
Write-Host "GPU preference (high performance) set for $HostExePackaged"

$Launcher = Join-Path $OutRoot 'Android Desktop.cmd'
@'
@echo off
set "ANDROID_DESKTOP_ENGINE=%~dp0engine"
rem If the desktop burns CPU on an Intel/AMD GLES driver, uncomment the next
rem line to force software rendering (flutter #'s Impeller/GLES path can spin).
rem set "ANDROID_DESKTOP_FLUTTER_FLAGS=--enable-software-rendering"
start "" "%~dp0Android Desktop.exe" %ANDROID_DESKTOP_FLUTTER_FLAGS%
'@ | Set-Content -LiteralPath $Launcher -Encoding ASCII

$Readme = Join-Path $OutRoot 'README-DIST.txt'
@"
Android Desktop - quick start
=========================

1. Enable Developer Options and USB debugging on your Android device.
2. Run "Android Desktop.cmd" from this folder. On first launch, plug the phone in
   over USB and accept the debugging prompt.
3. Tap Refresh in the app. Select the device.
4. To use the companion:
   engine\adb.exe install -r "$CompanionName"
   engine\adb.exe reverse tcp:18765 tcp:18765
   Open Android Desktop Companion, grant notification access, then tap Start bridge.

The engine lives in the "engine" folder. Set ANDROID_DESKTOP_ENGINE to that path if
you launch the EXE directly instead of through the launcher.

Package built: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')
Companion APK: $CompanionName
"@ | Set-Content -LiteralPath $Readme -Encoding ASCII

$Version = Join-Path $OutRoot 'BUILD-INFO.txt'
@"
Android Desktop distribution
Built: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')
Host: Flutter Windows release (Android Desktop.exe)
Engine: dist/scrcpy-win64 (scrcpy 5.0.1 fork)
Companion: $CompanionName
"@ | Set-Content -LiteralPath $Version -Encoding ASCII

Write-Host ''
Write-Host "Package created: $OutRoot"
Get-ChildItem -LiteralPath $OutRoot -Force |
    Select-Object Name, Length |
    Format-Table -AutoSize
