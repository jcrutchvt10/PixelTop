# Architecture

```
Windows host (Flutter)
  │  spawns                                   ┌──────────────────────────┐
  ├──────────────► scrcpy.exe (fork) ────────►│ Android device (one      │
  │   per virtual display / primary display    │  virtual display per     │
  │  adb forward/reverse for reverse tunnels   │  desktop window)         │
  │   127.0.0.1:18765 (host listens)            └──────────▲───────────────┘
  │                                                         │ WebSocket
  │                              companion APK (Kotlin)     │  over adb reverse
  └─────────────────────────────────────────────────────────┘
```

## Layers

1. **Engine** — `scrcpy/` fork. One process per window. Each process creates
   (or attaches to) a *virtual display* on the device, starts the requested
   app (`--start-app`), and renders/encodes it. The Windows host passes
   `--window-title "Android Desktop — <package>"` (mirror windows use
   `AndroidDesktop|mirror|<id>`). See `scrcpy/ANDROIDDEX-FORK.md` and
   `docs/VENDORED-SCRCPY.md`.

2. **Host app (`host/`)** — Flutter desktop shell (`lib/` + `lib/src/` +
   `lib/ui/` + a Win32 `windows/` runner):
   - `lib/src/adb_client.dart` — locates engine adb, starts the adb server,
     enumerates devices (`adb devices` + `adb track-devices`), runs shell
     commands (UTF-8; `adb reverse`; wireless pair/connect; `wm`/`input`/
     `cmd`/`am` helpers). Optional, default-off root accelerator
     (`rootFallback` / `shellOrRoot`): unprivileged shell first, retry a
     *failed* command as `su -c` only when `su` is present. Nothing requires
     root.
   - `lib/src/scrcpy_manager.dart` — tracks engine processes, builds command
     lines, drains stdout/stderr into a UTF-8 log ring buffer, serializes
     launches, graceful `WM_CLOSE` teardown, package-name validation.
   - App listing is done in `DexController.refreshDevices`
     (`pm list packages -3` + `pm list packages -s`), not a separate service.
   - `lib/src/dex_controller.dart` — `DexController` ChangeNotifier used by
     the UI; app discovery, launch, session restore, windowing policy,
     companion setup, send-to-phone, diagnostics.
   - `lib/src/virtual_display_policy.dart` — per-display `wm` policy +
     snapshot/restore of phone-wide windowing globals.
   - `lib/src/companion_server.dart` / `companion_link.dart` /
     `companion_state.dart` — WebSocket server + reconnect + state.
   - `lib/src/win32_window_service.dart` / `win32_job.dart` /
     `win32_window_service` + `ui/embedded_window_layer.dart` — `SetParent`
     embedding, focus, overlay hide, kill-on-close job, single instance.
   - `lib/ui/` — desktop shell, app drawer, dock, dialogs, settings,
     notification/media overlays.

3. **Companion (`companion/`)** — small Kotlin service on the device:
   foreground service with a WebSocket client; forwards notifications
   (NotificationListenerService) and media/volume events. **No root, no shell
   access.** Connects only through `adb reverse` (host-side tunnel,
   `ws://127.0.0.1:18765`). An optional `host_url` can target a LAN address,
   but Android `network_security_config` only permits cleartext to
   `127.0.0.1`/`localhost`, so non-loopback LAN ws:// is blocked by the
   platform; **LAN mode is not actually reachable today** (the docs' earlier
   claim was wrong). Loopback `adb reverse` is the supported transport.

4. **Protocol** — see `PROTOCOL.md`. JSON objects with a `type` field;
   version 1; unknown types ignored; machine-checked contract in
   `protocol/fixtures/`. Nothing here is required for mirroring to work by
   itself.

## Window embedding (docking into Flutter) — shipped in v1.1

scrcpy creates native (SDL) top-level windows. Since v1.1 the host reparents
them into the Flutter window with Win32 `EnumWindows` + `SetParent` +
`SetWindowPos` (`win32_window_service.dart`), tracks SDL sizing, hides
children under shell overlays, manages z-order/focus, and persists bounds.
(A pure Flutter-texture renderer is still a future phase, not required.)
