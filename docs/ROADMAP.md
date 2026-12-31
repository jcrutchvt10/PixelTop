# Roadmap

## v1 (this milestone)

- [x] scrcpy fork (Android Dex branding), Windows client cross-built, server APK built
- [x] Host: device discovery, app drawer (third-party apps), per-app virtual-display windows
- [x] Host: engine process tracking, launcher for primary-display mirror
- [x] Companion: foreground WebSocket service skeleton, notification forwarding (debug build)
- [x] Packaging script for dist layout

## v1.1

- [x] Win32 docking: reparent scrcpy windows into the Flutter surface (`EnumWindows` + `SetParent`)
- [x] Flex display on window resize forwarded to device (`--flex-display`); engine owns geometry, host posts one resize per interaction
- [x] App icons + labels via the companion app catalog (`AppCatalogBridge`, base64 PNG + hash sync)
- [x] Companion: media session control (play/pause/skip) working end-to-end
- [x] Back/Home/Recents in the dock via `input -d <display> keyevent`
- [x] Device hotplug tracking (`adb track-devices` stream + poll backstop)
- [x] Zero-touch companion setup (`cmd notification allow_listener`, grants, battery whitelist)
- [x] Phone-parallel defaults: no `--stay-awake`, `--no-vd-destroy-content`, `--no-clipboard-autosync`, no force-stop on launch
- [x] Stable notification keys (`sbn.key`), ongoing notifications forwarded, listener bind state reported
- [x] Graceful engine teardown (WM_CLOSE before kill)
- [ ] Signed release builds (APK + Windows zip with our own certificates)

  The signing config is wired in `companion/app/build.gradle.kts` and reads
  `SIGNING_KEYSTORE`, `SIGNING_KEY_ALIAS`, `SIGNING_STORE_PASSWORD` and
  `SIGNING_KEY_PASSWORD` (or `companion/signing.properties`). No keystore
  exists, so release artifacts stay unsigned and `scripts/package.ps1` fails
  loudly instead of shipping silently-unsigned bits. Deferred deliberately:
  it needs a key to be created and kept, not code.

## v1.2 (2026-12-29) - engine & platform refresh

- [x] Engine fork rebased onto upstream **scrcpy v5.2** (from 5.0.1+dev).
      The local PR #7055 backport was dropped (upstream `dfac7773`); fork is
      now 11 patches. See `docs/VENDORED-SCRCPY.md` and `patches/BASE`.
- [x] **Android desktop mode (experimental)**: dock button launches a virtual
      display in Android 16 QPR3+/17 desktop mode via upstream
      `--vd-desktop-mode` (5.2). Verified on Pixel 9 Pro XL / Android 17.
      See `docs/DESKTOP-MODE.md`.
- [x] Companion: AGP 8.7.3 -> 9.5.3, Gradle 8.9 -> 9.9.4, Kotlin plugin
      removed (AGP 9 built-in Kotlin), compile/target SDK 36 -> 37,
      core-ktx 1.13.1 -> 1.20.0, appcompat 1.7.0 -> 1.8.0,
      okhttp 4.12.0 -> 5.5.1, versionCode 4 / versionName 1.3.
- [x] Host: Flutter 3.50.2 -> 3.50.4; fuzz-hardened `CompanionState`
      (adversarial frames no longer throw; regression tests added).
- [x] MSIX packaging script (`scripts/package_msix.ps1`) + winget manifests
      (`packaging/winget/`); engine freshness check
      (`scripts/check_engine_freshness.ps1`) wired into CI; CI also runs
      `flutter test --coverage`.
- [x] Optional KernelSU module to persist the windowing globals at boot
      (`scripts/kernelsu/`) - removes the host's need to write device-wide
      settings on rooted devices.
- [ ] Release signing + hosted MSIX + winget submission (release infra).
- [x] Desktop session mode: dock toggle opens one desktop VD; drawer launches route into it; multi-instance via --activity-multiple-task; query-activities LAUNCHER resolution (no resolver for multi-launcher apps)
- [x] UHID keyboard/mouse input option (Settings > Performance/Input); phone keeps its own display and stays usable
- [x] Launcher resolver disambiguation fixed (query-activities) + launchable-apps filtering in the drawer (no more dead tiles)
- [x] texture->embedded fallback on failure; engine-log.txt diagnostics at %APPDATA%\Android Desktop\engine-log.txt
- [ ] Per-window audio: see `docs/PER-WINDOW-AUDIO.md` - requires a fork
      patch (`--audio-output=<endpoint>`); not yet scheduled.

## v1.3 backlog (unscheduled)

- [x] Wireless pairing flow (`adb pair`) with discovery

  `_adb-tls-pairing._tcp` (the port you type the code for) and
  `_adb-tls-connect._tcp` (the port you connect to afterwards) are different
  ports. The dialog lists discovered pairing services, and after a successful
  pair the host connects to the advertised connect port automatically, so
  pairing actually leaves a usable device.

- [ ] Window taskbar integration inside the host (focus, close, minimize)
- [ ] Multi-device support (per-device engine supervisors)
- [ ] Game controls / key remapping presets (scrcpy >=5.2 ships native gamepad injection; evaluate `--gamepad` before building custom XInput mapping)
- [ ] scrcpy Windows client cross-rebuild pipeline for fork patches (screen.c)
- [ ] Send-to-phone / send-to-desktop window actions

## Later

- [ ] Linux/macOS host packages

## Audio policy

`--no-audio` is passed to every window unless the user turns on *Settings →
Audio & Volume → Forward device audio*, in which case each window gets its own
stream (`--audio-buffer=50`, scrcpy's WASAPI output). The default is off,
because two windows of the same media app would double up.

Audio **output** is therefore in scope and shipped. Out of scope:

- **Audio input** — phone microphone into the desktop. Not planned.
- **Per-app routing / audio-follows-focus / per-window volume** — scrcpy opens
  one capture per window, so this is an Android capture limitation rather than
  missing work here.

## Not planned

- Root-**only** features. The shell runs unprivileged; `adb shell` covers
  navigation, notification grants and companion setup. Nothing requires root.
  *(An optional, default-off accelerator exists for rooted devices:
  `AdbClient.rootFallback` retries a **failed** `wm`/`settings`/`input`/`am`
  command as `su -c` after the unprivileged attempt, only when `su` is
  present. Core behavior is identical without root.)*


