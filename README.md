# Android Desktop (open rebuild)

A clean-room rebuild of a Windows desktop shell for Android phones: run Android
apps in desktop windows on Windows, with wireless/USB ADB and a companion
Android APK for notifications, media and audio.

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
| `scrcpy/` | Fork of Genymobile scrcpy v5.0.1 (Apache-2.0). See `scrcpy/ANDROIDDEX-FORK.md`. |
| `host/` | Flutter Windows desktop app (this repo's main UI). |
| `companion/` | Android companion APK (Kotlin, no root required). |
| `dist/scrcpy-win64/` | Prebuilt scrcpy engine (cross-compiled from Kali/Debian-style toolchain) + our server build. |
| `docs/` | Architecture, wire protocol, build instructions. |
| `scripts/` | Windows packaging helpers. |

## Features (v1 milestone)

- Device discovery over ADB (USB + wireless pairing), `adb reverse` setup.
- App drawer: list device apps (`pm list packages -3`), launch any app into
  its own virtual display window (scrcpy `--new-display --start-app`).
- "Mirror phone" mode: primary-display scrcpy window.
- Engine management: spawn/kill scrcpy per window, show engine log.
- Companion APK: foreground WebSocket client (`adb reverse` tunnel),
  notification listener forwarding, media/volume bridge. See `docs/PROTOCOL.md`.

## Status

See `docs/ROADMAP.md`. v1 implements the spine end-to-end; window docking into
the Flutter surface (Win32 reparenting) and audio mirroring are planned.

## Build

Prerequisites: Flutter 3.x (stable, Windows desktop enabled), JDK 21,
Android SDK (platform android-35+), Gradle 8.9 (or run `gradle wrapper`).

1. Engine (prebuilt in `dist/scrcpy-win64`) or rebuild: see `scrcpy/ANDROIDDEX-FORK.md`.
2. Host: `cd host && flutter pub get && flutter run -d windows`
3. Companion: `cd companion && gradle assembleDebug`
4. Package: `powershell scripts/package.ps1` produces `dist/AndroidDex/`

## License

Our code is Apache-2.0 (compatible with scrcpy). See `NOTICE` for third-party
copyright and license attribution. scrcpy remains under its own license
(`scrcpy/LICENSE`).
