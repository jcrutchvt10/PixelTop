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
- [ ] Signed release builds (APK + Windows zip with our own certificates) — signing config wired, needs a keystore

## v1.2

- [ ] Window taskbar integration inside the host (focus, close, minimize)
- [ ] Wireless pairing flow (`adb pair`) with QR/PIN dialog
- [ ] Multi-device support (per-device engine supervisors)
- [ ] Game controls / key remapping presets (XInput → scrcpy gamepad OTG is not suitable; use virtual touch injection via scrcpy control messages)
- [ ] scrcpy Windows client cross-rebuild pipeline for fork patches (screen.c)
- [ ] Send-to-phone / send-to-desktop window actions

## Later

- [ ] Linux/macOS host packages
- [ ] Audio mirroring bridge (host PulseAudio/WASAPI sink fed by scrcpy `--audio` on supported devices)
