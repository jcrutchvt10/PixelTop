# Re-proposed recommendations — "phone-parallel desktop"

**Date:** 2026-11-27 · supersedes the affected sections of [CODE_REVIEW.md](CODE_REVIEW.md)
**New design constraint:** the phone stays a fully usable, independent device — its own screen, its own foreground apps, its own touch/keyboard, its own audio — *while* Android Desktop windows are open on the PC.

This re-frames the review. Everything below is organized around four invariants; anything in the original review that violates an invariant is retracted or changed, everything else still stands.

---

## 1. The four invariants

1. **Display 0 is the user's.** The host never changes phone-wide behavior (`stay_on_while_plugged_in`, freeform/resizable globals, rotation, density of display 0) unless the user explicitly asks, and always restores on exit.
2. **Never kill or steal the phone's tasks.** Opening a desktop window must not force-stop an app, and must not silently rip the phone's foreground task onto the virtual display.
3. **Desktop windows live their own life.** They keep rendering and accepting input while the phone is in use, asleep, or locked; closing a window must not kill the phone's copy of the app.
4. **Shared resources get explicit ownership.** Volume, clipboard, media session, and the companion connection are *device-global* — say so in the UI instead of fighting over them implicitly.

The good news: your current engine already satisfies half of this. `NewDisplayCapture.java:215-227` creates displays with `OWN_CONTENT_ONLY` (never mirrors the phone) and `ALWAYS_UNLOCKED` on API 33+ (your device is API 37), so windows keep working with the phone locked. What breaks the invariants today is a handful of specific choices — all small to fix.

---

## 2. What changes vs the original review

| # | Original stance | Revised stance | Why |
|---|---|---|---|
| 1 | Drop `+` from `--start-app`; `MULTIPLE_TASK` patch "optional, worth testing" | Drop `+` (unchanged), but the **`MULTIPLE_TASK\|NEW_DOCUMENT` fork patch is now required**, not optional | Without it, `startActivity` with `launchDisplayId` *moves* the existing task: opening an app on the desktop yanks it off the phone's screen. That directly violates invariant 2 |
| 2 | `--stay-awake` kept in the argv sketch | **Remove `--stay-awake` from app windows** | It writes the global `stay_on_while_plugged_in` for the whole phone (`CleanUp.java:68`) — a phone-wide behavior change the user never asked for. And it's redundant: `ALWAYS_UNLOCKED` already keeps virtual-display content alive when the phone sleeps. Keep it only in mirror mode, if at all |
| 3 | `--no-vd-destroy-content` described as "a legitimate preference" | **Make it the default** | Default `DESTROY_CONTENT_ON_REMOVAL` kills the app when its window closes. Under invariant 3, "close the desktop window, app returns to the phone" is the correct default semantics (it's also what DeX users expect). Offer "quit app on close" as a per-app option |
| 4 | Phone-side effects of the windowing policy were noted but tolerated | **Eliminate the global settings writes if possible**; auto-restore the rest | `applyDeviceDefaults` re-writes 4 phone-wide globals on every `refreshDevices` *and* every launch. Test whether `wm set-display-windowing-mode -d N 1` alone suffices on Android 17; keep only what's proven necessary, apply once per session, and restore on app exit — not via a button nobody presses |
| 5 | "Mirror phone" was a first-class dock button | **Demote mirror mode to view-only by default** (`--no-control`), with an explicit "take control" toggle | Mirroring with control injects input on display 0 and fights whoever is physically holding the phone. It's the one feature that is inherently at odds with the constraint |
| 6 | Clipboard: `--no-clipboard-autosync` on unfocused windows | `--no-clipboard-autosync` on **all** windows; add explicit "→ phone" / "← phone" clipboard actions | With the phone in concurrent use, the *phone* is also a clipboard writer. Bidirectional autosync from N windows plus the phone is guaranteed clobbering. Explicit transfer is also nicer UX |
| 7 | Task-conflict handling wasn't called out | **Detect and surface "already running on phone"** before launch (new, see §4.2) | Invariant 2 requires consent: for single-instance apps the user must choose "move it here (phone loses it)" vs "open on phone instead" |
| 8 | Close behavior: `WM_CLOSE` then kill | Unchanged, but now paired with #3: graceful close + `--no-vd-destroy-content` + a final `wm size/density reset -d N` | Guarantees no phone-side residue |

Everything else in [CODE_REVIEW.md](CODE_REVIEW.md) is unaffected by the constraint and still recommended: the resize-storm fix (P0-2), single geometry owner (P0-3), graceful process close (P0-4), device tracking (P0-5), engine locator (P0-6), overlay z-order hides (P0-7), clamp bug (P0-8), UTF-8 decoding, deferred focus, per-display Back/Home/Recents via `input -d N`, zero-touch companion setup, density/UI-scale model, notification & media parity work, and the packaging/testing/security items.

---

## 3. Revised top-10 actions (phone-parallel edition)

Ordered so the invariants hold after item 6 — items 1–3 alone get you most of the way.

1. **`--start-app=$package`** (no `+`) — stop force-stopping apps. *(10 min)*
2. **`--no-vd-destroy-content`** on app windows — closing a window returns the app to the phone instead of killing it. *(10 min)*
3. **Remove `--stay-awake`** from app windows — stop writing `stay_on_while_plugged_in` phone-wide; virtual displays stay unlocked on their own. *(10 min)*
4. **`MULTIPLE_TASK | NEW_DOCUMENT` fork patch** in `Device.startApp` behind a per-app "allow multiple instances" flag — so phone copy and desktop window coexist for apps that support it. *(1–2 h + per-app testing)*
5. **Task-conflict consent UI** — before launching, if the app is running on display 0, offer "Move here (phone will lose it) / New instance (if supported) / Cancel". *(half day, incl. `dumpsys activity` probe)*
6. **Minimal windowing policy** — strip `applyDeviceDefaults` to what's proven needed on Android 17, apply once per session, auto-restore on host exit. *(2–3 h incl. testing)*
7. Resize-storm fix + single geometry owner (unchanged from review). *(half day)*
8. Graceful close: `WM_CLOSE` → timeout → kill → reset `wm size/density -d N`. *(1 h)*
9. Mirror mode → view-only by default. *(30 min)*
10. `--no-clipboard-autosync` everywhere + explicit clipboard send/receive actions in the dock. *(2 h)*

---

## 4. New features the constraint *adds*

### 4.1 "Send to phone" / "Send to desktop" (the DeX killer feature)

Because tasks are single-display, *moving* an app is cheap and native:

```dart
// window title bar / context menu
Future<void> sendToPhone(String pkg) =>
    adb.shell(deviceId, 'am start -a android.intent.action.MAIN '
        '-c android.intent.category.LAUNCHER -p $pkg --display 0');
// then close the desktop window (with --no-vd-destroy-content, the task
// is already home)
```

And the reverse is your existing launch path. This turns "phone and desktop share one brain" into an explicit, user-driven model: *one app instance, wherever you point it* — with `MULTIPLE_TASK` apps getting true two-place instances.

### 4.2 On-phone indicator

The desktop should tell you where an app currently lives:

```dart
// cheap probe, refresh on focus change / 5s
final out = await adb.shell(id, 'dumpsys activity activities');
// parse "mResumedActivity" + per-display blocks → per-package: which display
```

Render it as a small phone glyph in the window title bar and dock chip ("on phone", "here", "here + phone"). This makes task-stealing *visible* instead of mysterious, which matters even after the consent dialog exists.

### 4.3 Per-display navigation, confidently

Still recommended, and it composes with the constraint because every injection is display-scoped: `input -d N keyevent 4/3/187` drives *the window's* stack, never the phone's. Verified supported on your device.

### 4.4 Lock-screen story (verify once)

`ALWAYS_UNLOCKED` means virtual displays keep rendering with the device locked — but do one manual test of the full path: phone locked → desktop windows still update → type/click in a window → unlock phone normally. If injection is blocked while locked on your build, gate a "keep device awake" toggle *per window* rather than phone-wide `--stay-awake`, e.g. `svc power stayon usb` only while a window exists and only on USB.

### 4.5 Audio model, stated plainly

- Each virtual-display window captures its own display's audio stream — phone playback and desktop playback don't bleed into each other.
- **Volume is device-global** (STREAM_MUSIC via the companion). Turning down a desktop window turns down the phone too. Put the volume control in the tray with a "device volume" label, not per-window, so you're not promising something Android can't deliver.
- Mute-per-window ⇒ relaunch with `--no-audio` (honest, rare action).

---

## 5. Revised argv

```
--serial <id>
--new-display=<winW>x<winH>/<density>   # follows the window, one owner
--no-vd-system-decorations              # Flutter draws chrome
--window-borderless
--start-app=<pkg>                       # no '+', no force-stop
--no-vd-destroy-content                 # close = app returns to phone
--flex-display                          # engine owns geometry
--render-fit=stretched
--display-ime-policy=hide
--video-codec=h264  --max-fps=60  -b <preset by pixels>
--no-clipboard-autosync                 # explicit clipboard transfer instead
--shortcut-mod=lctrl,lsuper
                                         # NOTE: no --stay-awake
--window-title "Android Desktop — <pkg>"
```

Mirror mode (view-only default):

```
--serial <id> --no-control --stay-awake --window-title "Android Desktop — Phone (view)"
# "Take control" action relaunches with control enabled
```

---

## 6. Architecture stance, re-checked

- **Per-app virtual displays (current, fixed)** — this model is *unusually well suited* to the phone-parallel constraint: each window is an isolated display with `OWN_CONTENT_ONLY` + `ALWAYS_UNLOCKED`, so independence falls out of the design once invariants 1–2 are fixed. Keep it as the default.
- **"Full desktop" single display (opt-in)** — still compatible: it changes how *desktop-side* windows relate to each other, not how the desktop relates to the phone. Still worth the experiment.
- **In-process client (phase 3)** — unchanged; long-term answer for IME and latency.

---

## 7. Implementation status (2026-11-27)

Landed and verified in this tree:

**Host (`host/`)**
- Launch spec: no `+` force-stop, `--no-vd-destroy-content`, `--no-clipboard-autosync`, `--shortcut-mod=lctrl,lsuper`, `--max-fps=60`, `--audio-buffer=50`, auto bitrate preset by display size, **no `--stay-awake`**.
- Multi-instance and force-stop are explicit opt-ins (`&` / `+` prefixes) chosen through the launch consent dialog.
- One geometry owner: host never writes `wm size` for flex windows; one resize event per drag/release, none per frame.
- Windowing policy is idempotent, logs failures, applies once per session, and auto-restores after an unclean exit (dirty-flag file).
- Graceful teardown: `WM_CLOSE` → 3 s → kill; children hidden while shell overlays are open; single-instance mutex.
- Device hotplug via `adb track-devices` (+15 s poll backstop).
- Dock Back/Home/Recents via `input -d <display> keyevent` — per display, never the phone.
- Zero-touch companion setup (`cmd notification allow_listener`, `pm grant`, `deviceidle whitelist`, `standby-bucket`).
- Mirror mode view-only by default (setting to allow control).
- Send-to-phone button per window, plus an "also running on your phone" badge.
- Companion auth token enforced at accept time with constant-time comparison.
- UTF-8 child output; engine locator checks `engine/` next to the exe and verifies required files.

**Companion APK (`companion/`)**
- Stable `sbn.key` identity, ongoing notifications forwarded, category + app label, listener bind state (`listener.connected/disconnected`), battery `current_ma` from `BATTERY_PROPERTY_CURRENT_NOW`, media `speed` + position anchor, cleartext limited to loopback, `compileSdk 36`, env-driven release signing.

**Engine (`scrcpy/`)**
- Server: `&` multi-instance prefix (`MULTIPLE_TASK|NEW_DOCUMENT`) and the `ANRDDX display=…` machine-readable line — **built and deployed**, verified on the device.
- Client (`screen.c`): resize-echo gating — **source only**, needs the Linux cross-rebuild to reach `scrcpy.exe`.

Inline notification reply is implemented (`notification.reply` + `_ReplySheet`; the fork replays the notification's `RemoteInput` `PendingIntent`). Machine-checked protocol contract additions landed; companion emits `group`, `battery_small`, `log`, `companion.disconnected`. Optional default-off root fallback (`su` retry of *failed* shell-level `wm`/`settings`/`input`/`am`, after unprivileged attempt; `rootFallback`) for rooted devices; nothing requires root. Graceful shutdown restores snapshot globals (dirty-flag + next-launch restore remains as backstop). Wallpaper file picker is implemented (native `Win32FileDialog`, no plugin). Still open: per-window audio mute strategy, WCAG contrast pass, and the scrcpy Windows client rebuild.
## 8. Acceptance test for the whole proposal

A five-minute manual script, runnable on your Pixel today, that fails on current `main` and should pass after items 1–6:

1. Play Spotify on the phone. Open Spotify in a desktop window → **music keeps playing**, phone keeps showing the app. *(fails today: force-stop)*
2. Open a second desktop window of Chrome → both windows work; phone's Chrome unaffected.
3. Press the phone's power button; screen off, device locks → desktop windows keep updating; click into a window → input lands.
4. Close the Spotify window → Spotify reappears on the phone with playback intact. *(fails today: destroy-content + TerminateProcess)*
5. Unlock the phone, use it normally for a minute while typing in a desktop window → zero interference; `settings get global stay_on_while_plugged_in` unchanged from before the session. *(fails today: stay-awake writes it)*
6. Exit the host → `enable_freeform_support`/`force_resizable_activities` are back to their pre-session values, `dumpsys display` has no orphan virtual displays, `ps -A | grep scrcpy` is empty.

Run it before and after every engine/policy change and this project stays honest.

## 9. Renderer note (measured 2026-11-27)

On this machine Flutter's default **Impeller-on-OpenGLES** path idles at ~18–30 % of one core with almost no Dart activity (Dart heap: 18 MB). Confirmed by bisection, not guesswork:

| Configuration | Idle CPU |
|---|---|
| Default (Impeller / GLES) | ~2.9 CPU-s per 10 s |
| `--enable-software-rendering` | ~0.05 CPU-s per 10 s |
| Window minimized | near zero (stops rasterizing) |

The CPU cost is the GLES backend, not the widget tree or the 1 Hz clocks. RSS (~1.3–1.7 GB) is reserved-but-untouched allocator/GPU memory, flat over time, with only ~18 MB of live Dart objects — not a leak.

Escape hatch: `Android Desktop.cmd` has a commented `ANDROID_DESKTOP_FLUTTER_FLAGS=--enable-software-rendering` line. Uncomment it if the desktop burns CPU on your GPU driver. Try Impeller-D3D/Vulkan before settling for software.
