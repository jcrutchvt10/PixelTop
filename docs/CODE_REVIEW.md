# Code review — Android Desktop (`AndroidDexOpen`)

**Date:** 2026-11-27
**Scope:** `host/` (Flutter Windows shell), `companion/` (Kotlin APK), `scrcpy/` fork patches, `scripts/package.ps1`, docs.
**Method:** full read of all Dart/Kotlin sources, the fork diff vs upstream 5.0.1, the option surface of the engine (`scrcpy/app/src/cli.c`), and read-only inspection of the attached Pixel 9 Pro XL (Android 17 / SDK 37). Device facts are in Appendix C.

> **Addendum (same day):** the user added a hard design constraint — *the phone must remain independently usable while the desktop is in use*. A few recommendations here change under that constraint (notably `--stay-awake`, `--no-vd-destroy-content`, mirror mode and the `MULTIPLE_TASK` patch). The revised, authoritative list is in [PROPOSAL-PHONE-PARALLEL.md](PROPOSAL-PHONE-PARALLEL.md); this document remains the full evidence base.

You asked two things: (1) does this work, and (2) how do I make it a *first-class* desktop GUI for a rooted phone. This review answers both, in that order.

---

## 0. TL;DR — the ten actions that move the needle most

| # | Action | Why it matters | Effort |
|---|---|---|---|
| 1 | Drop `+` from `--start-app` (or gate it behind an explicit "Restart app" action) | Today every window launch **force-stops** the app: a second window of the same app kills the first, and launching *any* app kills its phone-side instance and its background work | 10 min |
| 2 | Stop resizing the virtual display on every `SetWindowPos` | Dragging a window currently fires a display-resize request per frame → capture reconfigure, keyframe storm, stutter | ~1 h |
| 3 | Pick one owner of display geometry (`--flex-display` **or** `wm size`, not both) | Two writers fight each other; the flicker you see when resizing is this | ~2 h |
| 4 | Graceful close: `WM_CLOSE` → wait → kill, then verify the server died | `Process.kill()` = `TerminateProcess`; no teardown, risk of orphaned `scrcpy-server` / virtual display / held `--stay-awake` | 30 min |
| 5 | Hide embedded child HWNDs whenever a Flutter overlay opens | Native child windows always paint above Flutter, so the app drawer, settings and notification centre render **under** your app windows | ~1 h |
| 6 | Add `adb track-devices` (or a 3 s poll) + window/device state reconciliation | Unplugging the phone currently leaves a stale desktop with dead windows | ~2 h |
| 7 | Move the focus transfer out of the `WH_MOUSE_LL` hook | Doing `AttachThreadInput` + `SetForegroundWindow` inside a low-level hook is what gets hooks silently dropped by Windows (input lag / dead keyboard) | ~1 h |
| 8 | Fix `EngineLocator` to look for `engine/` next to the exe | The packaged app currently only finds its engine when it still sits inside the repo, or via the `.cmd` shim | 15 min |
| 9 | Use the unprivileged shell for dock navigation + notification auto-grant (`input -d`, `cmd notification allow_listener`) | Back/Home/Recents in the dock and zero-touch permission setup, no root needed | ~3 h |
| 10 | Decode child process output as UTF-8, not `SystemEncoding` | Windows ANSI decoding mangles scrcpy/adb output and your log-based display-ID parsing | 10 min |

Everything else below is detail, grouped by severity.

> **Status, v1.1.** All ten are done. Each one carries a `Status` line below
> with the code that resolves it; the bodies are left as written so the
> reasoning that led to the fix stays readable.

---

## 1. What is already good

Worth saying plainly, because the rest of the document is a defect list:

- **The spine is right.** One `scrcpy` process per virtual display is the correct phase-1 decomposition, and the choice to put the per-window chrome in Flutter while reparenting the SDL child via `SetParent` is the only way to get real z-order inside a Flutter shell today.
- **`VirtualDisplayPolicy` is the smart part of the app.** Discovering that you must clear `force_desktop_mode_on_external_displays`, set `set-display-windowing-mode -d N 1` (fullscreen), and lock orientation per display is exactly the non-obvious knowledge that makes virtual-display windows behave like windows instead of like phone screenshots. I verified every one of those `wm` subcommands exists on your device.
- **Snapshot-then-modify of device globals** (`_snapshotGlobals` / `restoreDeviceDefaults`) is a good citizenship pattern that most projects of this kind skip.
- **The companion is local-only, loopback-bound, token-aware and has a watchdog.** The reconnect backoff, ping/pong and permission report are more than most hobby bridges have.
- **The engine/display-ID handshake** (server logs `New display: WxH/dpi (id=N)`, client parses it) is the right primitive, and the regex matches the server's actual format (`NewDisplayCapture.java:238`).
- **The diagnostics dump** (`buildDiagnostics`) is genuinely useful and should stay.
- **Zero telemetry, Apache-2.0-only dependency graph, clean-room statement.** Keep it that way; it is a real differentiator.

---

## 2. P0 - correctness and lifecycle (fix before daily driving)

> **Status, v1.1:** P0-1 … P0-8 are all fixed and verified in the shipped code.

### P0-1. Every window launch force-stops the app

> **Status, v1.1: fixed.** `scrcpy_manager.dart` builds the value from
> `_startAppValue(package, forceStop:, multiInstance:)`, which emits `+` only
> when `forceStop` is explicitly requested and `&` for a new window. The
> default launch path passes neither, so opening a window no longer kills the
> phone's instance. Force-stop survives as the explicit relaunch action.

`scrcpy_manager.dart:72` builds `'--start-app=+$package'`. In scrcpy, the `+` prefix means *force-stop before start*, and on the server that is literally `am.forceStopPackage(packageName)` before `startActivity` (`scrcpy/server/.../device/Device.java:298-321`).

Consequences, all reachable in normal use:

- Open the same app twice → the second window force-stops the first; window #1 shows the launcher.
- Open Messages in a window while it is the phone's foreground app → the phone's instance is killed.
- Open a music app in a window while it plays on the phone → playback dies.
- Any app with important background work (a download, an upload, a call) is killed by the act of giving it a window.

**Fix:** use `'--start-app=$package'`. Keep force-stop as a separate, explicit affordance ("Relaunch app"), and only for the window you are relaunching.

**Related, and worth documenting in the UI:** without `+`, `startActivity` with `launchDisplayId` will *move* an existing task to the new display (Android allows one task instance on one display). So "same app on phone and in a window at the same time" is impossible without a fork patch. The patch is small and high value:

```java
// Device.startApp(...): give the desktop its own task instance
launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                    | Intent.FLAG_ACTIVITY_MULTIPLE_TASK
                    | Intent.FLAG_ACTIVITY_NEW_DOCUMENT);
```

`MULTIPLE_TASK | NEW_DOCUMENT` is what DeX-class shells use to co-exist with the phone's own task. Test it per app: a few apps (banking, some games) refuse or crash with multiple tasks, so make it a per-app flag with a global default.

### P0-2. Resizing the display on every window move (resize storm)

> **Status, v1.1: fixed.** `embedded_window_layer.dart` calls
> `moveChild(postSizeEvent: !interactive)` — synthetic `WM_SIZE` is suppressed
> while the user is dragging, and one real resize is posted when the drag
> ends. The fork's resize-echo guard (patch 0003/0004) drops the frame-size
> change that the resize itself produces.

Three things stack here:

1. `win32_window_service.dart:187` — `moveChild()` calls `notifyResize()` on **every** call.
2. `notifyResize()` (`:193-199`) posts a synthetic `WM_SIZE` with `SWP`-style client dimensions.
3. Your fork patch (`app/src/screen.c:882-890`) makes `--flex-display` treat the window size as authoritative and send a `resize display` control message whenever content size changes.

So a drag that updates bounds at 60 Hz can push dozens of virtual-display resize requests per second, each of which reconfigures the capture pipeline and normally forces a new keyframe on the device. This is the single largest source of the "feels heavy" quality you are fighting.

**Fix:**
- Split `moveChild` into `moveChildOnly()` (no synthetic `WM_SIZE`) and `resizeChild()`.
- During an interactive drag/resize, never touch the display: let `--render-fit=stretched` scale the existing stream into the new client rect (it already does this — that is what `stretched` is for).
- On drag end only, debounce 250–400 ms (your blueprint already says this) and send a single geometry update.
- In the fork, gate `sc_screen_request_resize_display` in `resize_for_content` on `!screen->resize_pending` and reuse `sc_screen_track_resize()` so the echo of your own request is ignored, exactly like the window-resize path does.

### P0-3. Two owners of display geometry

> **Status, v1.1: fixed.** `--flex-display` is the only writer for flex
> windows: the host never issues `wm size` for them, and
> `VirtualDisplayPolicy._lastAppliedDisplaySetup`
> (`virtual_display_policy.dart:186-195`) caches what was last pushed so an
> identical request is a no-op instead of a second writer. `resize()` still
> exists for the fixed mode but no flex-window path calls it.

`syncVirtualDisplayForWindow()` (`dex_controller.dart:200-220`) calls `wm size WxH -d N`, while the engine is also told `--flex-display` and will issue its own resize. Both write display size, both react to each other's change, and `applyVirtualDisplay()` additionally rewrites density and rotation on every call (`virtual_display_policy.dart:96-115`).

**Fix:** choose one policy per window and record it on `RunningWindow`:

- *Flex mode* (recommended default): engine owns size (`--flex-display`), host sends nothing but a single "commit" event on drag end — and even that can be dropped entirely, because `WM_SIZE` already tells SDL.
- *Fixed mode*: drop `--flex-display`, use `--render-fit=stretched`, and let the host own `wm size` only if the user changes the logical resolution in settings.

Either way, `applyVirtualDisplay` should be **idempotent and cached**: remember the last applied `(displayId, width, height, density)` per window and skip the `adb shell` round-trips when nothing changed. Right now every resize costs 4–5 sequential `adb shell` invocations (each a process spawn on Windows, ~30-80 ms each), which is why resizing feels sluggish even before the capture reconfigures.

### P0-4. `close()` is `TerminateProcess`

> **Status, v1.1: fixed.** `ScrcpyManager.close()` posts `WM_CLOSE` to the
> window, waits for the process to exit on its own, and only kills it if it
> is still alive after the grace period. The server gets its clean-exit flush
> (the fork's `CleanUp` path) in the normal case.

`scrcpy_manager.dart:148-155` kills the process. On Windows that is `TerminateProcess`: SDL never runs its shutdown path, scrcpy never restores `--stay-awake`, and the server is only reaped because its socket drops. In my checks the device was clean, but that is luck plus the server's `finally`, not design.

**Fix:**

```dart
void close(String id) async {
  final w = _windows[id];
  final hwnd = /* hwnd recorded at embed time */;
  if (hwnd != null) Win32WindowService.postClose(hwnd);   // WM_CLOSE → SDL_QUIT
  final code = await w.process.exitCode.timeout(
      const Duration(seconds: 3), onTimeout: () { w.process.kill(); return -1; });
  _verifyNoOrphanServer();   // optional: adb shell ps -A | grep scrcpy
}
```

`WM_CLOSE` also fixes the case where the user closes the *Android* app (window disappears) — you want the host to notice, not the reverse.

### P0-5. No device-state reconciliation

> **Status, v1.1: fixed.** `AdbClient.startTrackDevices()` streams
> `adb track-devices`, restarts itself on exit, and a poll remains as a
> backstop for an adb too old to support it. Unplugging the phone now
> reconciles the device list instead of leaving dead windows behind.

`refreshDevices()` runs on demand only; there is no `adb track-devices` stream, no periodic health check, and no reaction to a device disappearing. Meanwhile `openWindows` keeps reporting windows whose processes are dead-but-not-yet-exited, and `DeviceModel` keeps stale model/package data.

**Fix:** start `adb track-devices` as a long-lived process (`Process.start(adb, ['-s', id, 'track-devices'])` or the global form) and reconcile:

- device gone → mark windows as `orphaned`, show a banner, keep bounds for reconnect;
- device back → re-apply windowing policy, re-`reverse`, restart the companion, optionally relaunch session;
- window process exited → remove the card immediately (`onWindowExited` already fires; wire it to `closeWindow` state too).

This is the difference between "a demo" and "a desktop".

### P0-6. Packaged build cannot find its own engine

> **Status, v1.1: fixed.** `EngineLocator` tries `engine/` next to the
> executable first and then walks the remaining candidates, and
> `verifyEngineFiles` checks that the resolved directory actually contains the
> client and the server jar before it is used.

`EngineLocator.locate()` (`engine_locator.dart:24-45`) only looks for `dist/scrcpy-win64` walking up from the exe, then `PATH`. The packaged layout is `dist/AndroidDex/engine/`. It works today only because walking up three levels from `dist/AndroidDex/` lands on the repo root — i.e. the shipped app is not relocatable. `scripts/package.ps1` papers over it with `Android Desktop.cmd` setting `ANDROID_DESKTOP_ENGINE`.

**Fix:** resolution order should be `1) $ANDROID_DESKTOP_ENGINE 2) <exeDir>/engine 3) <exeDir>/scrcpy-win64 4) dist/scrcpy-win64 walking up 5) PATH`. Add a startup assertion that the resolved directory contains `scrcpy.exe`, `scrcpy-server`, `adb.exe` and show a specific error per missing file (you already have a nice error panel).

### P0-7. Flutter overlays render *under* the app windows

> **Status, v1.1: fixed.** `overlayVisible` is a `ValueNotifier` that the
> window layer observes, and `Win32WindowService.setChildVisible` hides every
> embedded child HWND while any Flutter overlay is open — so the app drawer,
> settings and notification centre render on top.

Child HWNDs are separate windows; Flutter content cannot paint over them. The app drawer, settings dialog, notification centre and media overlay are all Flutter overlays in the root `Stack` (`desktop_screen.dart:126-178`), so each one is visually clipped by every embedded window. You can see the symptom in `ui_pass_drawer.png`: a strip of the previous window is painted over the drawer.

**Fix (immediate, cheap):** an `EmbeddedWindowLayer.hideAll()` / `showAll()` pair driven by "any modal overlay open" — `ShowWindow(SW_HIDE)` all children, repaint Flutter, restore on close. Also hide on `AppLifecycleState.inactive`? No — on minimize of the host.

**Fix (better, later):** reserve a "shell region" (dock + a taskbar) and force-maximize windows into the remaining area while an overlay is open, so the shell never needs to cover a stream.

### P0-8. Title bar detaches from the surface when a window is pushed past an edge

> **Status, v1.1: fixed.** `_setBounds` clamps once, before anything is
> applied, so the Flutter chrome and the native child are positioned from the
> same clamped rectangle instead of being clamped separately.

`build()` clamps the card position (`embedded_window_layer.dart:430-431`) but `_moveNative()` uses the raw `_bounds` (`:233`). Drag a window against the right or bottom edge and the Flutter chrome stays clamped while the Android surface keeps moving — visible tear between the two.

**Fix:** clamp once, in one place, and store the clamped value (`_setBounds(clamped)`); every consumer (card, native move, focus rect, persistence) reads the same rect.

---

## 3. P1 — what "first-class" actually requires

### P1-1. One-second rebuild of the entire shell

> **Status, v1.1: fixed.** The clock is isolated in `_TickingAnalogClock`, so
> the 1 Hz tick rebuilds that widget only. `_syncLayerState` is driven from
> `initState`/`didUpdateWidget` and the timer, not from `build()`.

`desktop_screen.dart:35-36` ticks `setState` every second for the clock. That rebuilds the whole `Scaffold` tree, including `EmbeddedWindowLayer` (whose `build` mutates `_bounds`/`_zOrder` via `_syncLayerState` and schedules post-frame native syncs), the icon grid and the dock.

**Fix:** `ValueListenableBuilder<DateTime>` around the clock and the dock clock text only. Then the 1 Hz tick costs one small widget. Also stop calling `_syncLayerState()` from `build()` — it belongs in `didUpdateWidget`/`initState` + the 750 ms timer.

### P1-2. Focus: the mouse hook is doing too much work

> **Status, v1.1:** fixed. The `WH_MOUSE_LL` hook only records `_pendingFocusHwnd`
> and arms a one-shot timer; `drainPendingFocus()` applies `AttachThreadInput`
> + `SetForegroundWindow` + `SetFocus` outside the hook. (The suggested
> re-install watchdog / "keyboard bridge active" diagnostic line remains a
> polish item.)

`win32_window_service.dart:247-276`: a global `WH_MOUSE_LL` hook calls `applyForeignFocus()` inline, which calls `AttachThreadInput` + `SetForegroundWindow` + `SetFocus`. Inside a low-level hook that is a deadlock risk (the target thread may be waiting on the hook) and a latency risk (Windows drops hooks that exceed `LowLevelHooksTimeout`, default 300 ms — silently, and then keyboard input stops working until restart).

**Fix:** in the hook, only record `_pendingFocusHwnd` and `PostMessage(hostHwnd, WM_NULL, 0, 0)`; do the attach/foreground/focus on the host's message loop. Also add a re-install watchdog (if `UnhookWindowsHookEx` was never called but events stop arriving, reinstall) and a visible "keyboard bridge: active/inactive" line in diagnostics.

Alternative worth prototyping: skip focus transfer entirely and forward keys with `PostMessage(WM_KEYDOWN/WM_CHAR)` to the child. It works for ASCII and is far more robust than `AttachThreadInput`; it is not enough for IME text (see P1-4).

### P1-3. No navigation controls

The dock has launcher, refresh, mirror, settings, pair, log, media, notifications, window chips, tray — but no **Back / Home / Recents**, which is the single most expected control in a DeX-like shell, and which every user will reach for when an app window gets stuck.

**Fix:** no fork work needed; the shell can inject per display:

```dart
Future<void> navKey(int displayId, int keycode) =>
  adb.shell(deviceId, 'input -d $displayId keyevent $keycode');
// BACK=4, HOME=3, APP_SWITCH=187
```

I verified `input [-d DISPLAY_ID]` is supported on your device. Wire the three buttons to the focused window's display, add `Alt+Left` / `Win` / `Alt+Tab` equivalents, and disable the buttons when no window is focused.

### P1-4. Text input and IME

`imePolicy` defaults to `hide` (correct — the Android soft keyboard inside a 1024x640 desktop window is worse than nothing). But that means **no non-ASCII input at all**: scrcpy forwards SDL key events, and composed text (Chinese/Japanese/Korean, emoji, dead keys) needs `SDL_EVENT_TEXT_INPUT` → `inject_text`, which only arrives when the SDL window genuinely owns the keyboard.

**Fix, in order of cost:**
1. Clipboard-paste bridge (works today): host-side Flutter text field → set Windows clipboard → forward `Ctrl+V` to the focused window. scrcpy's clipboard sync carries the text to the device. One hour of work, unlocks every language.
2. `inject_text` over the control socket — requires an in-process client (see §6).
3. Per-window `--display-ime-policy=local` toggle for apps where an on-screen keyboard is genuinely wanted.

### P1-5. Clipboard and shortcut collisions between windows

With N independent `scrcpy` processes, every one of them syncs the clipboard bidirectionally by default. Copy in window A, and window B (and the phone) will overwrite or be overwritten depending on who received the last event. Also `MOD+q` (Alt+Q) quits an app window and `MOD+Left/Right` rotates the display — surprising in a desktop.

**Fix:**
- Pass `--no-clipboard-autosync` to all but the focused window (restart on focus change is too expensive; instead pass it to *all* windows and implement clipboard explicitly through the shell: `Ctrl+C`/`Ctrl+V` are still forwarded as key events, and you can sync host→device by `adb shell am broadcast`/companion or by an explicit "paste as text" action).
- Set `--shortcut-mod=lctrl,lsuper` (verified option name: `--shortcut-mod`, default `lalt,lsuper`) and document the three shortcuts you keep.
- Consider `--no-keyboard-shortcut`-style suppression if the fork can expose it; otherwise document Alt+Q as "close window" consistently in the title bar tooltip.

### P1-6. Audio policy is undefined

`audioEnabled` defaults to true, so each window opens its own audio stream for its own virtual display. Three windows playing = three overlapping outputs, no per-window volume, no "audio follows focus", and no way to mute one app.

**Fix:** define the policy explicitly, and show it in settings:
- default: audio **on for the focused window only** (mute = `Volume` via companion or simply start the window with `--no-audio` and restart? — too heavy; instead keep audio on and expose per-window mute by setting that display's stream volume is not possible either…). Practical compromise: keep audio on for all windows, but expose a per-window mute that uses the companion's `AudioManager` (`setStreamVolume` affects the whole stream, not one app) — so instead: **audio on the primary window only, `--no-audio` for secondary windows**, with an "unmute this window" action that *relaunches* it with audio. A relaunch is user-visible but honest.
- Add `--audio-buffer=50` and, if you see crackle, `--audio-output-buffer`.
- Note in the UI that per-app audio routing is an Android 13+ `playback` capture and lands on the *same* host device; if the user has two windows of Spotify, that will double up.

### P1-7. Notification centre gaps

- Ongoing/foreground notifications are **dropped** (`DexNotificationListenerService.kt:24-27`). That silently removes music players, navigation, calls, and downloads — precisely what a desktop user wants on screen.
- Group summaries dropped: fine for text, but the group *count* is lost.
- Identity is `package:id` (`deviceNotification.dedupeKey`), which collides across users/profiles and across app updates. Android gives you a stable `StatusBarNotification.getKey()` — use it (`sbn.key`), fall back to `package:id` plus `postTime`.
- No icons, no app label, no actions, no inline reply. A desktop notification with a 20 px app icon and a Reply box is table stakes.

**Fix (companion):** send `key`, `app_label`, `small_icon`(base64 image), `group`, `is_ongoing`, `category`, `actions[{title, action_index}]`; implement reply with `RemoteInput.addResultsToIntent` + the notification's `PendingIntent`. **Fix (host):** group by package, collapse, "clear all" via companion (`cancelAllNotifications()`), and hide only *your own* bridge notification.

### P1-8. Media: 5 s polling per session, no interpolation

`MediaBridge.ticker` re-sends the full state for every controller every 5 s. The host has no interpolation, so a progress bar jumps in 5 s steps; and `position` is only as fresh as the last poll even though `PlaybackState.lastPositionUpdateTime` + `getPlaybackSpeed()` lets the companion compute an anchored position.

**Fix:** send `position_ms`, `speed`, `updated_at` (elapsed realtime), `repeat`, `shuffle`; host interpolates at 1 Hz. Send only on change plus a 15 s heartbeat for the *playing* session.

### P1-9. Density / "UI scale" is fixed at 160 dpi

`displayDensity = 160` is a good *default* (1 dp = 1 host pixel at 100 % scaling), but a 4K monitor at 150 % display scaling gives you a 2560 px window and therefore 2560 dp of Android layout — everything looks tiny, and there is no way to compensate.

**Fix:** expose "Android UI scale" (100/125/150 %) that maps to `wm density = round(160 * scale) -d N`, applied together with the size (idempotently, see P0-3). This is exactly what Windows does for legacy apps, and it makes the shell feel native on any monitor.

### P1-10. Single big win for permissions and lifecycle: use the shell

> **Status, v1.1:** done. `_autoSetupCompanion` runs `cmd notification
> allow_listener`, `pm grant POST_NOTIFICATIONS`, `cmd deviceidle whitelist +`,
> `am set-standby-bucket active`, then `am start-foreground-service`.

Not yet exploited, all verified available on your device without root:

```powershell
# grant the notification listener with no user tapping (Android 11+)
adb shell cmd notification allow_listener com.androidex.companion/.DexNotificationListenerService
# grant POST_NOTIFICATIONS
adb shell pm grant com.androidex.companion android.permission.POST_NOTIFICATIONS
# keep the bridge alive
adb shell cmd deviceidle whitelist +com.androidex.companion
adb shell am set-standby-bucket com.androidex.companion active
```

You already start the service with `am start-foreground-service`; combine that with the four commands above and the boot step becomes: install (if version differs) → allow listener → start service → wait for `companion.hello`. No manual settings trip.

---

## 4. P2 — polish, performance, code health

- **`SystemEncoding` for child I/O.** `scrcpy_manager.dart:124-125` and every `adb` read decode with the Windows ANSI codepage; scrcpy and adb emit UTF-8. Use `utf8.decoder` with `allowMalformed: true`. This also protects the display-ID regex from line splitting on a stray high byte.
- **`closeWindow()` doesn't notify.** `dex_controller.dart:196` calls `scrcpy.close(id)` and returns; the dock chip disappears only when the process exit event lands (usually fine, but a hung process leaves a ghost chip).
- **`FrostedPanel` isn't frosted.** *(fixed: `BackdropFilter` blur + `glassOpacity` now reads `DesktopSettingsService.instance.glassOpacity` when not explicitly passed; reacts to the setting.)* It was a translucent `Container`; `glassOpacity` was plumbed but ignored.
- **Contrast.** Desktop icon labels are `Colors.white` with a 3 px shadow on top of the *light* teal wallpaper (`_WallpaperPainter` uses `0xFFEAF6FA` / `0xFFB9DDE7`). Your blueprint asks for WCAG AA; measure and adapt (darken the labels on light wallpapers, or add a scrim behind the icon grid).
- **`_DesktopIcons` "preferred" list is a hard-coded Android-version-specific package list** (`desktop_screen.dart:284-296`), including packages that do not exist on a Pixel (`com.android.messaging`, `com.android.camera2`). Prefer: most-used (from session history) + actually-installed launcher activities from the companion catalogue.
- **Wallpaper picking is a text field for a file path** (`settings_dialog.dart:37`). Use `file_selector`/`file_picker`, plus drag-and-drop onto the desktop.
- **`FrostedPanel` + `Image.memory` per build:** fine (image cache keyed by the same `Uint8List`), but `iconFor()` runs string matching on every build of every tile; hoist to a `Memoized` map or compute once per package.
- **`WindowBounds.copyWith` silently drops `restore`** (`embedded_window_layer.dart:521-529`). It works today because of how it is used, but it is a landmine: add `restore` to `copyWith`.
- **Windows subsystem of the engine.** `dist/scrcpy-win64/scrcpy.exe` is a **console-subsystem** binary (I checked the PE header: subsystem 3). If you see a console flash per launch, fix it at the source: build a second `-mwindows` variant for embedded use (stdout still works when redirected), or spawn through a tiny `CreateProcess` shim with `CREATE_NO_WINDOW`, because Dart's `Process.start` gives you no creation flags.
- **App data path.** Everything writes to `%APPDATA%\Android Desktop` by hand in 5 places (`dex_controller`, `app_icon_service`, `desktop_settings_service`, `virtual_display_policy`, `embedded_window_layer`). Use `path_provider` once, plus a schema version for each file (`window-bounds.json`, `app_labels.json`, ...). Right now a corrupt file is silently ignored — good — but a *stale* file is silently trusted.
- **No single-instance guard.** Two copies of the app fight over port 18765 and over window bounds; the second one fails quietly (`companionError`). Add a named mutex (`CreateMutexW`) or an exclusive lock file.
- **`_startCompanionOnDevice` swallows both failures.** Log the `am` output into the engine log so a failed start is diagnosable; `monkey -p` for `openCompanionApp` is also fragile — use `am start -n com.androidex.companion/.MainActivity`.
- **Test coverage.** Two parser tests (`host/test/`). Add: `VirtualDisplayPolicy.parseDisplayId` against real log lines, `WindowBounds` math (clamp/maximize/restore), `CompanionState` message application, and one golden argv test for the launch spec (this is where P0-1 would have been caught).

---

## 5. The architectural decision that matters most

You have three ways to turn this into a real desktop. They are not equally good, and the choice changes the next three months of work.

| | A. One scrcpy process per app window *(today)* | B. One big "desktop" virtual display, Android owns app windows | C. In-process client, decode into a Flutter texture |
|---|---|---|---|
| Window chrome | Flutter draws it (you control the look) | Android draws it (system title bars, Android taskbar) | Flutter draws it |
| Z-order / overlays | Win32 child windows — the source of every hack in `win32_window_service.dart` | Trivial: one stream | Trivial: one texture per display |
| Cross-app drag & drop | Impossible (separate displays) | Works (same display, Android WM) | Works (same display) |
| Clipboard / IME / shortcuts | Per-window, fighting | Shared, native | Shared, native |
| Cost per window | 1 process, 1 adb session, 1 encoder, ~1 core | 1 stream total | 1 decode surface, shared process |
| Focus hack needed | Yes (`AttachThreadInput` + mouse hook) | No | No |
| Effort | shipped | ~1–2 weeks | ~4–8 weeks |
| Risk | fragile at the edges (P0-2/P0-3/P1-2) | depends on Android's desktop WM quality on your build | FFI + D3D11 + protocol work |

**Recommendation.** Keep A as the default — it is your differentiator, it is shipped, and after P0-2/P0-3/P1-2 it will be solid. Add **B as an opt-in "Full desktop" mode** (one 1920×1080+ display, `wm set-display-windowing-mode -d N 6` or the platform default, Android draws the windows) because it is two weeks of work for a genuinely different and much cheaper experience — and because it is the only way to get drag & drop between apps, which is what people mean by "desktop". Then evaluate **C** only when you need per-window latency below ~30 ms, HDR, or text input via `inject_text`; the scrcpy protocol documentation (`scrcpy/doc/develop.md`) is in-tree and the server is already built.

What I would *not* do is keep investing in the Win32 reparenting layer beyond the fixes above: it is a good phase-2 hack, not a foundation.

On your specific build (Android 17 / SDK 37) it is worth one experiment before committing: create a display with multi-window mode and *without* `--no-vd-system-decorations`, and see whether the platform renders its own desktop taskbar and freeform windows inside that virtual display. If it does, B becomes close to free.

---

## 6. Your rooted Pixel 9 Pro XL: what to actually exploit

### Verified on the device today

| Fact | Value | Consequence |
|---|---|---|
| Model / build | Pixel 9 Pro XL, Android 17, SDK 37, `ro.build.type=user` | Your `targetSdk` 35 companion runs, but you cannot test Android 17 behaviours by targeting 35 |
| Boot state | `ro.boot.verifiedbootstate=orange`, `/data/adb` exists | Root manager installed; but **`su` is not on `adb shell`'s PATH** (`/system/bin/su`, `/debug_ramdisk/su` absent) |
| `wm` surface | `set-display-windowing-mode`, `size`, `density -d`, `user-rotation -d`, `set-ignore-orientation-request -d`, `set-multi-window-config` all present | Every command in `VirtualDisplayPolicy` is valid — good, but you swallow the failures (see below) |
| `input` | `input [-d DISPLAY_ID] <command>` supported | Dock Back/Home/Recents and fallback injection are free |
| `cmd notification` | `allow_listener COMPONENT` supported | Zero-touch notification permission |
| `cmd media_session` | `dispatch`, `list-sessions`, `volume` | Media fallback without the companion |
| Globals right now | `force_desktop_mode_on_external_displays=0`, `enable_freeform_support=1`, `force_resizable_activities=1`, `enable_non_resizable_multi_window=1` | **Your app has left the phone modified**, and there is no automatic restore on exit |
| Companion | not installed at review time | The install/version flow is still manual |
| `dumpsys display` format | `DisplayDeviceInfo{"Built-in Screen": uniqueId="local:…"`, `mUniqueId=`, `DisplayState uniqueId=` | Your fallback regex expects `uniqueId='virtual:…scrcpy'` with single quotes on the same line — it will not match this build |

### Root policy: don't require it, detect it, and use it for exactly four things

Root here is not a single switch: `adb shell` cannot `su` without a prompt, so any root feature must be **probed at runtime** (`adb shell su -c id`, 2 s timeout) and degrade gracefully. With that in place, root buys you four things that are genuinely worth it, and very little else:

1. **Unattended `settings put secure/global` writes** that the shell already mostly has — skip; not worth root.
2. **Notification-listener and permission auto-grant without the settings screen** — already available unprivileged (`cmd notification allow_listener`). Use that first.
3. **Privileged display/input operations** when the shell path fails: `su -c "wm size …"`, `su -c "input -d N …"`, `su -c "settings put global …"`. This is your *fallback layer*, and it is cheap to add: `ShellExecutor.tryShell()` then `tryRoot()`.
4. **Killing/restoring orphaned scrcpy servers and displays** after a host crash: `su -c "killall app_process"` is too broad; better `ps -A -o PID,ARGS | grep scrcpy-server` then kill by PID. On a rooted device you can also clean virtual displays left by a crashed client.

Explicitly **do not** build root-dependent core features (display creation, app launch, input) — the shell path is sufficient, deterministic, and survives a Magisk update. Keep root as an accelerator.

### Things the shell can do that you are not using yet

| Capability | Command | Unlocks |
|---|---|---|
| Per-display key injection | `input -d N keyevent 4/3/187` | Back/Home/Recents buttons on every window |
| Per-display tap/swipe | `input -d N tap x y`, `input -d N swipe …` | Global "touch where I click" fallback when focus is broken; test automation |
| Grant listener | `cmd notification allow_listener …` | Zero-tap companion setup |
| Do-not-kill | `cmd deviceidle whitelist +pkg`, `am set-standby-bucket pkg active` | Companion survives idle |
| Media dispatch | `cmd media_session dispatch play/pause/next` | Media controls without the companion |
| Volume by stream | `cmd media_session volume --stream 3 --set 5` | Volume UI even if the companion is down |
| Structured display inventory | `dumpsys display`, `dumpsys window displays` | Reliable display↔window mapping instead of parsing stdout |
| App→display mapping | `dumpsys activity activities --display N` | Know which app is in which window (for titles, icons, session restore) |
| Resolution/density reset | `wm size reset -d N`, `wm density reset -d N` | Clean teardown when a window closes |

And one policy fix that matters more than any of them: `applyVirtualDisplay`/`_tryShell` swallow every error (`virtual_display_policy.dart:126-132`). Keep them non-fatal but **log the command and the exit status into the engine log**, and surface a "windowing policy: 4/5 applied" chip in the settings dialog. Right now a silently unsupported `wm` subcommand looks identical to success, and that is the hardest class of bug to debug from a screenshot.

---

## 7. Companion APK: protocol and feature gaps

- **Security:** the token is optional, checked *after* `companion.hello`, and compared with `!=`. Any process on the host (or any app on the phone that reaches the reversed port) can connect and drive media/volume, or feed fake notifications. Fix: generate a per-install secret, put it in the WS URL query string, reject the upgrade before any frame is processed, compare in constant time, and expose a "rotate token" action. Add `network_security_config` allowing cleartext to `127.0.0.1` only (you rely on cleartext ws:// — on a targetSdk-28+ app this should be explicit rather than accidental).
- **Protocol versioning:** `hello.version` exists but `PROTOCOL.md` has no `capabilities` negotiation for *new* message types; add a `features` array so the host can degrade (`notifications.reply`, `media.queue`) instead of guessing.
- **Listener reliability:** `notificationListenerEnabled()` checks `Settings.Secure.enabled_notification_listeners.contains(packageName)`. Use `NotificationManager.isNotificationListenerAccessGranted(ComponentName)`. Also override `onListenerConnected/onListenerDisconnected` and report state, otherwise a revoked permission shows as "connected, no notifications".
- **Battery:** `ACTION_BATTERY_CHANGED` is a sticky broadcast — you register a receiver and also call `registerReceiver(null, filter)` per send; that is fine but `current_ma`/`charge_counter` are available from `BatteryManager` properties (`BATTERY_PROPERTY_CURRENT_NOW`), which is what your `current_ma: 0` placeholder should be.
- **`MediaBridge` lifecycle:** `sendState` is called from a 5 s ticker *and* from callbacks, on the main looper; for 3 sessions that is 36 messages/minute of mostly identical JSON. Send deltas.
- **Gradle/release:** there is no `signingConfig`, so `assembleRelease` produces an *unsigned* APK and `scripts/package.ps1 -ReleaseCompanion` would happily ship it. Add a keystore-driven signing config, `versionCode` discipline, `compileSdk = 36/37` (you are on a 37 device), and an `applicationIdSuffix`-free debug/release split.
- **R8:** `isMinifyEnabled = false` in release. Fine for now; note that OkHttp+org.json survive shrinking well if you ever enable it.
- **UI:** `MainActivity` is four buttons and a text view. It is the only place a user can see "connected / notification access / host URL". Add the token field (the prefs already support it), the version, and a "copy diagnostics" button — it is the natural place to debug a LAN-mode session.

---

## 8. Engine (scrcpy fork): recommended argv and patches

Current app spec (`scrcpy_manager.dart:64-82`), annotated:

```
--serial <id>
--new-display=1024x640/160        # good; but should follow the window (P0-3)
--no-vd-system-decorations        # right for desktop windows
--window-borderless               # right, since Flutter draws chrome
--start-app=+<pkg>                # WRONG: force-stops (P0-1)
--flex-display                    # one of two geometry owners (P0-3)
--render-fit=stretched            # right for flex mode
--display-ime-policy=hide         # right default
--video-codec=h264
-b 16M                            # 16 Mbps for a 1024x640 window is generous
--stay-awake
--window-title "Android Desktop — <pkg>"
```

**Suggested builder:**

```dart
List<String> buildArgs({required String serial, required String pkg,
    required int width, required int height, required int density,
    required bool audio, required bool focused}) => [
  '--serial', serial,
  '--new-display=${width}x$height/$density',
  '--no-vd-system-decorations',
  '--window-borderless',
  '--start-app=$pkg',                 // no '+'  (P0-1)
  '--flex-display',                   // engine owns geometry (P0-3)
  '--render-fit=stretched',
  '--display-ime-policy=hide',
  '--video-codec=h264',
  '--max-fps=60',
  '-b', _bitrateFor(width * height),  // e.g. 8M ≤1.3MP, 12M ≤2.1MP, 16M above
  '--audio-buffer=50',
  if (!audio) '--no-audio',
  '--no-clipboard-autosync',          // explicit clipboard transfer, see addendum
  '--shortcut-mod=lctrl,lsuper',
  '--no-vd-destroy-content',          // close = app returns to phone, see addendum
                                       // NOTE: no --stay-awake (see addendum)
  '--window-title', 'Android Desktop — $pkg',
];
```

**Fork patches I would add, in order of value:**

1. `startApp`: `MULTIPLE_TASK | NEW_DOCUMENT` for desktop launches (P0-1 follow-up).
2. `resize_for_content`: reuse `sc_resize_tracker` so the display request is not re-sent on every frame-size change (P0-2).
3. Emit one machine-readable line for the embedder — `ANRDDX display=<id> video=<w>x<h> codec=<c> decoder=<hw|sw>` — instead of parsing human logs. This immediately kills the fragile `dumpsys` fallback and gives the settings dialog a real "engine" panel.
4. `--no-vd-destroy-content` exposure: "closing a window moves the app back to the phone" is a legitimate desktop preference (DeX behaves this way).
5. Keep the rebrand minimal and rebase onto upstream before each release, as `ANDROIDDEX-FORK.md` already says. Three-file rebranding is sustainable; protocol patches are not, so keep the list above short and documented.

Also: your `scrcpy-server` is at v5.0.1. Check it against Android 17 *before* the host, because an incompatible server fails the entire launch path and looks like "the app is broken".

---

## 9. Packaging, CI, distribution

- `scripts/package.ps1` copies the Flutter release, the engine and the APK — but **not `LICENSE`, `NOTICE` or `scrcpy/LICENSE.txt`**, while `docs/PARITY_BLUEPRINT.md` §15 requires Apache-2.0 notices. Ship a `licenses/` folder and an in-app "About → licenses" panel (Flutter's `LicenseRegistry` makes this trivial).
- It also leaves `dist/AndroidDex/androidex_host.exe` next to the renamed `Android Desktop.exe`, and `engine/adb.exe.old`. Harmless, but it confuses users and inflates the zip.
- Add: MSIX or Inno Setup installer, Start-menu entry, an icon, and code signing (unsigned Exe + SmartScreen is a bad first impression).
- CI on `windows-latest`: `flutter analyze`, `flutter test`, `gradle assembleDebug`, plus a packaging smoke test. The scrcpy build is too heavy for every push — build it on tag and cache by commit.
- Keep `docs/` as the source of truth, but move the *device-verified* facts (Appendix C) into a `docs/DEVICE-NOTES.md`, because Android version behaviour is what will break next.

---

## 10. Security & privacy (short)

- Loopback bind ✓, no telemetry ✓, no silent APK install ✓.
- Token handling needs the fixes in §7 (pre-handshake, constant-time, rotate).
- Validate package names before they go into a shell string (`^[a-zA-Z0-9_.]+$`); today they come from `pm list packages`, which is safe, but `launchPackage()` is also reachable from UI paths and session restore reads a JSON file from `%APPDATA%` — a tampered file becomes a shell argument.
- `--stay-awake` keeps the phone display on for the lifetime of any window; document it, and clear it on exit (P0-4 depends on this).
- Add `--no-clipboard-autosync` by default: syncing the device clipboard to the host clipboard is a privacy surface on a phone that holds 2FA codes.

---

## 11. Prioritised backlog

> **Status, v1.1:** items 1-10, 16 and 18 are done. Item 17 is half done -
> the signing config and licence shipping exist, but there is no keystore and
> no installer (deliberately deferred). Items 11-15 and 19-20 are still open.

**Week 1 - "stop the bleeding" (all small)**
1. [x] P0-1 remove `+`, add explicit relaunch.
2. [x] P0-2 split move/resize, no synthetic `WM_SIZE` during drag.
3. [x] P0-4 graceful close.
4. [x] P0-6 engine locator `engine/`.
5. [x] P0-8 clamp in one place.
6. [x] UTF-8 decoding; log `wm` failures.
7. [x] `-b` presets + `--max-fps=60` + `--audio-buffer`.

**Week 2-3 - "feels like a desktop"**
8. [x] P0-5 device tracking + window/device reconciliation.
9. [x] P0-7 hide-all for overlays.
10. [x] P1-1 clock rebuild isolation; P1-3 Back/Home/Recents.
11. [ ] P1-9 UI scale (density follows window).
12. [x] P1-10 zero-touch companion setup (allow_listener + grants + whitelist).
13. [~] P1-2 deferred focus done; hook re-install watchdog + diagnostic line still open.

**Month 2 - "it is a product"**
14. [x] P1-7/P1-8 notification and media parity (keys, app label, ongoing,
   group, `notification.reply`, media speed + position interpolation);
   `frosted` opacity now applied; `notification.clear_all` ->
   `cancelAllNotifications`. Remaining extras (notification small-icon image,
   per-app mute) still open.
15. [ ] P1-5 clipboard/shortcut policy; P1-4 clipboard-paste IME bridge.
16. [x] P0-3 idempotent geometry with a single owner.
17. [~] Signing for APK + Exe, installer, licences, single-instance guard, install/upgrade flow for the companion. Signing config and licence shipping done; keystore and installer deliberately not.
18. [x] Test suite for argv/policy/bounds + CI.

**Quarter — "architecture"**
19. "Full desktop" mode (single display, Android window management) behind a toggle; measure CPU/GPU per window in both modes.
20. Evaluate the in-process client (Flutter texture via D3D11) for the phase-3 path.

---

## Appendix A — verified device facts

Collected read-only on 2026-11-27 from `45171FDAS001XN`:

```text
Pixel 9 Pro XL · Android 17 · SDK 37 · ro.build.type=user
ro.boot.verifiedbootstate=orange · /data/adb present · no su on adb shell PATH
wm help: set-display-windowing-mode, size, density -d, user-rotation -d,
         set-ignore-orientation-request -d, set-multi-window-config
input:   input [<source>] [-d DISPLAY_ID] <command>
cmd notification: allow_listener COMPONENT · cmd media_session: dispatch, volume
globals: force_desktop_mode_on_external_displays=0, enable_freeform_support=1,
         force_resizable_activities=1, enable_non_resizable_multi_window=1
dumpsys display (Android 17): DisplayDeviceInfo{"Built-in Screen": uniqueId="local:…"}
         — no single-quoted uniqueId='virtual:…' form, so findScrcpyDisplayIds()
           cannot match this build.
companion: com.androidex.companion not installed at review time.
```

## Appendix B — the four code sketches worth keeping

```dart
// 1. Deferred focus (replaces the inline call inside the mouse hook)
static int _pendingFocus = 0;
static int _mouseHookProc(int nCode, int wParam, int lParam) {
  if (nCode >= 0 && (wParam == _wmLButtonDown || wParam == _wmLButtonDown2)) {
    final p = Pointer<_MsllHookStruct>.fromAddress(lParam).ref;
    for (final e in _focusRects.entries) {
      final r = e.value;
      if (p.x >= r[0] && p.x < r[2] && p.y >= r[1] && p.y < r[3]) {
        _pendingFocus = e.key;                      // record only
        _postMessage(_hostHwnd, _wmNull, 0, 0);     // wake the loop
        break;
      }
    }
  }
  return _callNextHookEx(0, nCode, wParam, lParam);
}
// host loop drains _pendingFocus → AttachThreadInput + SetForegroundWindow + SetFocus
```

```dart
// 2. One geometry owner + idempotent policy
Future<void> applyVirtualDisplayIfChanged(String device, int displayId,
    {required int width, required int height, required int density}) async {
  final key = '$displayId:$width x $height@$density';
  if (_lastApplied[device] == key) return;          // no adb round-trips
  _lastApplied[device] = key;
  await _tryShell(device, 'wm size ${width}x$height -d $displayId');
  await _tryShell(device, 'wm density $density -d $displayId');
}
```

```kotlin
// 3. Stable notification identity + ongoing support
val message = JSONObject()
    .put("type", "notification")
    .put("key", sbn.key)                       // stable across updates/profiles
    .put("package", sbn.packageName)
    .put("id", sbn.id)
    .put("group", sbn.groupKey ?: JSONObject.NULL)
    .put("is_ongoing", sbn.isOngoing)
    .put("category", notification.category ?: JSONObject.NULL)
```

```powershell
# 4. Zero-touch companion setup from the host, once per device
$c = "com.androidex.companion/.DexNotificationListenerService"
adb -s $id shell "cmd notification allow_listener $c"
adb -s $id shell "pm grant com.androidex.companion android.permission.POST_NOTIFICATIONS"
adb -s $id shell "cmd deviceidle whitelist +com.androidex.companion"
adb -s $id shell "am start-foreground-service -n com.androidex.companion/.DexConnectionService"
```
