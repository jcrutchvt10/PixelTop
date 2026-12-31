# Android Desktop (open rebuild)

A clean-room rebuild of a Windows desktop shell for Android phones: run Android
apps in desktop windows on Windows, with wireless/USB ADB and a companion
Android APK for notifications, media and app icons.

**Clean-room statement.** This project was written from public information
only: the upstream public repository and its documentation
(github.com/Shrey113/Android-Dex, which ships documentation, not source),
and the open-source projects it is built on (scrcpy, android-tools/adb,
Flutter, OkHttp). No proprietary binary from the original application was
decompiled, and no proprietary source code was reproduced. The original
application is a free, closed-source product by Shrey113; Android Desktop is an
independent, API-compatible-inspired implementation and is not affiliated
with or endorsed by that project.

## Layout

| Path | Purpose |
|------|---------|
| `scrcpy/` | Fork of Genymobile scrcpy v5.2 (Apache-2.0), **vendored and not tracked** - see `docs/VENDORED-SCRCPY.md`. |
| `patches/scrcpy-fork/` | The fork as a 10-patch series against upstream `d838d9d`. This is what is versioned. |
| `host/` | Flutter Windows desktop app (this repo's main UI). |
| `companion/` | Android companion APK (Kotlin, no root required). |
| `dist/scrcpy-win64/` | Prebuilt scrcpy engine (cross-compiled from Kali/Debian-style toolchain) + our server build. Build output, not tracked. |
| `docs/` | Architecture, wire protocol, build instructions. |
| `scripts/` | Windows packaging helpers. |

## Features

- Device discovery over ADB (USB + wireless pairing), `adb reverse` setup.
- Wireless debugging: mDNS discovery of `_adb-tls-pairing` and
  `_adb-tls-connect`, `adb pair` with the six-digit code, then the automatic
  connect to the *connect* port (they are different ports, which is the usual
  reason wireless debugging looks broken).
- App drawer: list device apps (`pm list packages -3`), launch any app into
  its own virtual display window (scrcpy `--new-display --start-app=&pkg`).
- Window docking: scrcpy windows are reparented into the Flutter surface
  (`SetParent`), so they take part in the shell's z-order instead of floating
  above it.
- "Mirror phone" mode: primary-display scrcpy window, view-only by default so
  the phone stays usable by hand.
- Back/Home/Recents in the dock, injected per display with `input -d`.
- Optional per-window audio forwarding (scrcpy → WASAPI). Off by default; each
  window is its own audio stream, so three windows means three outputs.
- Engine management: spawn/kill scrcpy per window, show engine log.
- Companion APK: foreground WebSocket client (`adb reverse` tunnel),
  notification listener forwarding, media/volume bridge, app-icon catalogue.
  See `docs/PROTOCOL.md`.
- **Android desktop mode (experimental)**: one dock button opens Android
  16 QPR3+/17's native desktop (taskbar, freeform windows) on a dedicated
  virtual display via the fork's scrcpy 5.2 `--vd-desktop-mode`. The phone's
  own display stays untouched. See `docs/DESKTOP-MODE.md`.
- Engine: scrcpy 5.2 with the fork patches (see `docs/VENDORED-SCRCPY.md`);
  Flutter 3.50 / Material 3, companion on Android SDK 37 / AGP 9.5.

## Status

See `docs/ROADMAP.md`. v1.2 tracks engine rebase onto scrcpy 5.2, Android SDK 37
in the companion (AGP 9), and the experimental desktop-mode window. v1.1
implemented the spine end-to-end: discovery, docking, virtual-display windows,
flex resize, device hotplug, and the companion bridge.

Not shipped: signed release artifacts (the signing config exists but needs a
keystore), taskbar integration, multi-device, game controls, send-to-phone,
installer. Audio *output* is supported; audio *input* (phone microphone into
the desktop) is out of scope.

## Build

Prerequisites: Flutter 3.50+ stable (Dart 3.14+, Windows desktop enabled),
JDK 17 (the companion compiles to Java 17 and AGP 8.7 requires JDK 17+),
Android SDK (compile SDK 36), Gradle 8.9+ via the wrapper in `companion/`.

1. Engine (prebuilt in `dist/scrcpy-win64`) or rebuild: see `docs/VENDORED-SCRCPY.md`.
2. Host: `cd host && flutter pub get && flutter run -d windows`
3. Companion: `cd companion && .\gradlew.bat assembleDebug`
4. Package: `powershell scripts/package.ps1` produces `dist/AndroidDex/`;
   MSIX (unsigned) via `powershell scripts/package_msix.ps1` (winget manifests in `packaging/winget/`)

Tests: `cd host && flutter test`. CI runs analyze, tests and the companion
Android lint on every push (`.github/workflows/ci.yml`).

## License

Our code is Apache-2.0 (compatible with scrcpy). See `NOTICE` for third-party
copyright and license attribution. scrcpy remains under its own license
(`scrcpy/LICENSE`).

