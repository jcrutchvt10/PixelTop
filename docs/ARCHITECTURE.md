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
   `--window-title "AndroidDex|<package>"` so windows can be identified for
   future docking/reparenting work. See `scrcpy/ANDROIDDEX-FORK.md`.

2. **Host app (`host/`)** — Flutter desktop shell:
   - `lib/services/adb_service.dart` — locates engine adb, starts the adb
     server, enumerates devices (`adb devices`), runs shell commands.
   - `lib/services/scrcpy_manager.dart` — tracks engine processes, builds
     command lines, drains their stdout/stderr into a log ring buffer.
   - `lib/services/apps_service.dart` — lists launchable packages
     (`pm list packages -3`).
   - `lib/state/dex_controller.dart` — ChangeNotifier used by the UI.
   - `lib/ui/` — home screen (device status + connect), app drawer grid,
     engine log drawer.

3. **Companion (`companion/`)** — small Kotlin service on the device:
   foreground service with a WebSocket client; forwards notifications
   (NotificationListenerService) and media/volume events. No root, no shell
   access. Connects only through `adb reverse` (host-side tunnel), or
   explicitly to `ws://<host-ip>:18765` if the user enables LAN mode.

4. **Protocol** — see `PROTOCOL.md`. Messages are JSON objects with a
   `type` field. Nothing here is required for mirroring to work by itself.

## Window embedding (docking into Flutter)

scrcpy creates native (SDL) top-level windows. A future milestone will use
Win32 `EnumWindows` + `SetParent`/`MoveWindow` to reparent those windows into
the Flutter window for a "task view" layout. This is intentionally not in v1:
it requires tracking SDL's own window sizing and is error-prone. v1 ships
windows side-by-side, like upstream scrcpy.
