# Independent Android Desktop — Parity Blueprint

**Goal:** evolve `host/` into an independent Windows desktop environment for Android devices, using the `scrcpy/` fork and FFmpeg as the streaming foundation. The result should feel like a complete Android desktop: boot/recovery flow, home screen, app drawer, resizable app windows, taskbar, notifications, media, settings, and gaming controls.

**IP boundary:** this is a clean-room implementation. We study the original project’s public docs, repository images, and high-level binary metadata to understand behavior and compatibility needs. We do **not** copy its source code, Rust/Flutter/Dart/Kotlin implementations, artwork, wallpapers, icons, fonts, trademarks, or branding. The independent app uses original assets and its own implementation.

---

## 1. What the original does publicly and technically

The original repository documents a three-layer system:

1. **Windows host**
   - Flutter desktop UI and orchestrator.
   - Starts ADB, selects a device, sets reverse tunnels, and starts local servers.
   - Deploys and launches Android-side service components.
   - Owns the boot screen, desktop shell, window manager, reconnection overlay, and app drawer.

2. **Android shell-side service**
   - Runs through ADB shell/`app_process` rather than as a normal app when privileged operations are required.
   - Handles shell-level actions such as app launch/force-stop, power/display operations, volume and other system commands.

3. **Android companion app**
   - Runs as a normal Android app with listener permissions.
   - Streams notifications, media metadata/artwork, battery/device state, and permission status.

### Binary-level findings relevant to architecture

The official Windows package contains:

- A Flutter Windows application and launcher.
- A native Rust library bridged to Flutter.
- FFmpeg shared libraries and WASAPI-related imports.
- SDL/window-manager-related Flutter plugins.
- Multiple Android-side components named for main/companion/screen/audio servers.
- Bundled wallpapers, device-brand icons, app icons, fonts, and setup images.

The Rust library exports helpers for:

- scrcpy connection/reset/video/audio/input operations.
- Video decode and audio decode through FFmpeg.
- Recording, display resize, dimensions, and first-frame tracking.
- Gyro-style cursor lock/recenter/position.
- Flutter Rust Bridge integration.

This means the original is not merely “spawn scrcpy.exe and show its window.” Its performance path embeds and controls the stream pipeline directly. Our implementation can reach similar results in phases, beginning with the existing fork as a subprocess and later integrating a dedicated stream component when required.

### UI/layout findings from the published images

The public screenshots show:

- Full-bleed wallpaper background.
- Top-left search/assistant pills.
- Large analog clock widget at upper right.
- Desktop icon grid with labels.
- Bottom taskbar with app launcher, back/home/search controls, media controls, running-app indicators, tray, and clock.
- Frosted/blurred panels with translucent dark glass.
- App drawer grouped into system/user apps with search.
- Android app windows with custom titlebars, resize controls, and a taskbar/dock presence.

Our UI should be an **inspired original**, not a pixel-for-pixel clone.

---

## 2. Licensing and content rules

### We may use

- scrcpy (Apache-2.0), including our fork’s changes.
- Android SDK APIs and platform tools.
- Flutter, Dart, Material 3, Rust, C++, Kotlin/Gradle, FFmpeg/LGPL components.
- Public behavior and interaction concepts.
- Independent artwork, wallpapers, icons, fonts, names, and logos.

### We must not use

- Original APK/JAR/EXE/DLL code or decompiled output.
- Original wallpapers, fonts, icon artwork, logos, or brand marks.
- The official name/logo as if this were the original product.
- Any asset extraction from the original package.

### Practical naming

Use repository name `AndroidDexOpen` if desired, but the displayed product should avoid presenting itself as the official original. Recommended display names:

- **Android Desktop**
- **Dex Open**
- **Open Android Desktop**

`Android Dex` may remain as a historical project reference only when clearly labeled as an independent rebuild.

---

## 3. Target architecture

```text
Windows host (Flutter)
  ├── Desktop shell UI
  │     home, drawer, windows, taskbar, media, notifications, gaming, settings
  ├── ADB manager
  │     start server, USB/Wi-Fi selection, reverse tunnels, pairing
  ├── Boot orchestrator
  │     progress, validation, retries, recovery
  ├── Companion servers
  │     TCP/WebSocket listeners for Android-side components
  ├── State store
  │     device, battery, volumes, notifications, media, permissions
  ├── Window/stream manager
  │     virtual displays, scrcpy processes, embedding, focus, resize
  └── Gaming profile service
        mappings, macros, layouts, per-game profiles

Android companion APK (Kotlin)
  ├── foreground local-only service
  ├── notification listener
  ├── media session/artwork/state
  ├── battery/device-state broadcaster
  └── command handler: volume, ping, media control, permission reporting

Android shell service (optional privileged component)
  ├── shell-level app launch/force-stop
  ├── power/display/audio commands not available to normal APKs
  └── only for features that cannot be implemented safely through the APK/ADB

Streaming engine (independent phases)
  Phase A: scrcpy fork subprocess per app
  Phase B: scrcpy fork reparenting/embedding in host window
  Phase C: dedicated FFmpeg/rust component using scrcpy protocol/server
```

### Why three Android-side roles?

- A normal APK cannot safely perform every shell-level action.
- ADB commands are powerful but too broad and hard to rate-limit.
- A shell component gives structured responses for app/display/power operations.
- The companion APK already handles permission-bound APIs.

For full parity, implement the privileged shell component only after the APK/ADB path is stable. Do not start with it unless required by a specific feature.

---

## 4. Boot and recovery flow

### Boot sequence

1. Resolve target device from CLI/USB/Wi-Fi selection.
2. Start bundled ADB server.
3. Enumerate devices and require explicit selection when ambiguous.
4. Reverse local ports:
   - `18765` companion control channel
   - `18766` media/artwork channel
   - `18767` notification channel
   - `18768` shell service channel, if implemented
5. Validate bundled engine/server/APK.
6. Install or update the companion APK when needed.
7. Start the companion service through explicit intent.
8. Wait for `companion.hello` handshake with 15-second timeout.
9. Validate notification access/permissions and report limitations.
10. Unlock desktop shell.

The boot UI shows independent progress for:

- ADB/connection
- Companion deployment/handshake
- Optional shell-service startup, if enabled
- Engine/stream readiness for the first app window

### Reconnection state machine

```text
idle
  → transient drop
  → quick reconnect (ADB reconnect + reverse ports + wait for hello)
  → full service restart (one or two attempts)
  → failed with retry/restart options
```

Partial recovery is required:

- Companion down, engine still usable: keep windows, show companion warning.
- Engine down, companion alive: keep settings/status, block app launching.
- ADB unreachable: show full-screen recovery overlay and freeze launch controls.

---

## 5. Data model

Create a typed `DeviceState` with immutable snapshots plus reactive notifiers.

### Connection

- `adbConnected`
- `companionConnected`
- `shellServiceConnected` when implemented
- `lastHelloAt`
- `reconnectPhase`
- `reconnectMessage`

### Battery

- percentage, charging, plugged type, saver, temperature, voltage, health, technology, current mA

### Volume streams

- media/ring/notification/alarm
- current/max/available

### Device state

- Wi-Fi enabled/name, Bluetooth enabled/device, mobile data, airplane, mute, rotation lock, location, torch where safely available

### Permissions

- notification access, foreground service, media access, accessibility if ever required
- level: success/warning/error
- message and timestamp

### Apps

- package, label, icon, launch intent, third-party/system, clone/profile if supported
- launch mode: normal, resizable, flex

### Media

- package, title, artist, album, artwork bytes/handle, duration, position, playing, repeat/shuffle when available
- queue/source name when available

### Notifications

- id, package, title, text, posted-at, removed flag, actions when safe to expose

### Identity and protocol

Use versioned JSON envelopes:

```json
{
  "type": "companion.hello",
  "version": 1,
  "device_id": "...",
  "capabilities": ["notifications", "media", "volume", "state"]
}
```

Unknown types are ignored. Breaking changes require a protocol-version bump.

---

## 6. Desktop shell UI

### Visual system

- Full-screen wallpaper with subtle dark/blue ambient tint.
- Frosted panels: 70–85% opacity, blur, thin translucent border.
- Icon grid with 88–112 px cells, labels below icons.
- Bottom dock with grouped navigation, media transport, running-app badges, system tray, and clock/date.
- Search/assistant pill(s) top-left.
- Clock/calendar widget top-right.
- Rounded 18–28 px corners, soft shadows, no heavy skeuomorphism.
- Original iconography: simple Android appliance/phone glyph, neutral system icons, own generated wallpapers.

### Screens and widgets

1. **Init screen**
   - Product mark, boot art, dual progress indicators, actionable errors.
   - Device picker entry point.

2. **Home desktop**
   - Wallpaper, icon grid, clock, optional widgets.
   - Battery/network/media mini indicators.
   - Search and app launch shortcuts.

3. **App drawer**
   - User/system tabs or sections.
   - Search and category filters.
   - Grid scrolling, alphabetical index, recent apps.
   - “Add to desktop” action.

4. **Window chrome**
   - App icon, title, loading state, floating video badge.
   - Minimize, maximize/restore, close, fullscreen.
   - Drag, resize, edge snapping, multi-monitor bounds.
   - Per-app size memory.

5. **Taskbar/dock**
   - Back, home, recents, search, app launcher.
   - Media transport and artwork miniature.
   - Running-window indicators and quick focus.
   - Battery %, volume, Wi-Fi/Bluetooth, settings, clock/date.

6. **Notification center**
   - Grouped by app, clear all, open app, reply when supported and safe.
   - Lock-screen/full-screen overlay style option.

7. **Media center**
   - Per-app cards, artwork, seek, previous/play/next, queue/source, volume.
   - Compact overlay and expanded center view.
   - Optional audio visualizer, disabled by default.

8. **Gaming mode**
   - Toggle from shortcut/button.
   - Per-game profiles.
   - Tap spots, D-pad/joystick, swipe/skill, macros, mouse lock, right-click ADS, gyro sensitivity.
   - Overlay opacity and profile editor.

9. **Settings**
   - Device, display/wallpaper, dock/taskbar, audio, media, notifications, network/ADB, gaming, permissions, advanced engine, logs/about.

### Layout constraints

- Primary target: 1920×1080 at 100% scale; scale through 150% and ultrawide.
- Touch targets: 44 px logical minimum.
- Text contrast against wallpaper behind glass must meet WCAG AA for core labels.
- Keyboard navigation for taskbar, launcher, drawer, dialogs, and settings.
- Respect Windows DPI and multi-monitor work areas.

---

## 7. Engine and window embedding plan

### Phase 1 — external scrcpy windows (current MVP)

- Spawn `scrcpy.exe --new-display=... --start-app=<pkg>`.
- Pass original package names and unique window titles.
- Track process lifetime.
- Show taskbar entries and launch status.
- Limitations: native SDL windows are separate from Flutter shell; focus/minimize integration is incomplete.

### Phase 2 — embedded/reparented app windows

- Continue using the fork for virtual displays and input.
- Use Win32 `EnumWindows`/`SetParent`/`SetWindowPos` through FFI or a native helper.
- Sync host window bounds to scrcpy windows.
- Handle focus, minimize/restore, close, and z-order.
- Persist per-app bounds.
- Add `--flex-display` when virtual display should follow resized host bounds.

### Phase 3 — integrated stream surface

- Implement a dedicated component based on our scrcpy fork and public scrcpy protocol documentation.
- Receive encoded video/audio and device control messages.
- Decode through FFmpeg with hardware acceleration where available.
- Render frames directly into a Flutter texture or native child surface.
- Route audio through WASAPI.
- Avoid embedding opaque SDL windows and reduce per-window process overhead if profiling proves it necessary.

### Display modes

- **Normal:** fixed virtual display.
- **Resizable:** fixed virtual display with host-side scaling.
- **Flex:** virtual display resized to match host viewport.
- **Mirror:** primary display mirroring.

---

## 8. Companion APK responsibilities

Extend the existing `companion/` app rather than replacing it.

### Required for parity

- Foreground local-only service.
- Boot receiver gated by explicit user preference.
- Notification listener.
- MediaSessionManager listener with metadata/artwork.
- Battery and device-state broadcasts.
- Audio volume control.
- Permission/capability report.
- Hello handshake and ping/pong.

### Optional for parity

- Bluetooth and Wi-Fi name/state.
- Location/torch state only with explicit permission.
- Camera/torch controls only when deliberately enabled.
- Accessibility-based global actions. Do not add accessibility control unless required and clearly disclosed.
- Language/locale and theme settings integration.

### Release requirements

- Signed release APK/AAB.
- Notification listener setup instructions.
- No root requirement.
- No cloud telemetry.
- Minimal permissions and privacy documentation.

---

## 9. Gaming mode

### Control model

```text
Keyboard/gamepad/mouse
  → host mapping service
  → coordinate transform for active app viewport
  → scrcpy control channel touch/swipe/key/gyro messages
  → Android virtual display
```

### Features

- Tap spots with single/turbo mode.
- D-pad and joystick with deadzone/sprint.
- Swipe gestures and directional skills.
- Multi-tap macros with delays and loops.
- FPS mouse lock, cursor capture, right-click ADS.
- Gyro sensitivity and recenter.
- Per-game profiles stored in local database/JSON.
- Profile import/export.
- Toggle shortcut and per-app auto-enable list.
- On-screen control overlay with edit/lock modes.

### Anti-cheat wording

We should not advertise defeating anti-cheat systems. Accurate wording: “input is delivered to the physical Android device through supported ADB/scrcpy paths, so games run on the phone rather than in an emulator.”

---

## 10. Settings map

The independent settings app should contain:

1. **Device**
   - current device, connection method, device model, Android version, ADB state.

2. **Display & UI**
   - wallpaper, icon shape, grid size, text size, blur/transparency, taskbar placement, auto-hide.

3. **Audio**
   - output device, app audio forwarding, bitrate, buffer size, latency, media/ring/alarm/notification volumes.

4. **Media**
   - artwork cache, progress style, transport shortcuts, visualizer, source priority.

5. **Notifications**
   - listener status, per-app mute/priority, overlay style, auto-dismiss, lock-screen visibility.

6. **Wireless ADB**
   - USB/Wi-Fi mode, pairing, port, trusted networks, auto-reconnect, boot receiver behavior.

7. **Gaming**
   - global/default profile, per-app rules, editor, opacity, mouse options, gyro calibration.

8. **Advanced engine**
   - FFmpeg acceleration, video codec, bitrate, FPS, resolution/flex mode, IME policy, debug logs.

9. **Permissions & safety**
   - permission status, notification listener, foreground service, reset profiles/settings/logs.

10. **About**
   - version, licenses, notices, privacy statement, diagnostics export.

---

## 11. Security and privacy

- Local-only ADB/WebSocket/TCP.
- No analytics or telemetry.
- Bind listeners to loopback/reverse tunnel only.
- Companion messages are not accepted from arbitrary LAN clients by default.
- Validate package names, intent extras, and JSON sizes.
- Rate-limit state broadcasts.
- Do not request accessibility unless a feature explicitly needs it.
- Do not silently install APKs; show explicit installation status and failure.
- Keep device pairing and host trust information local.
- Delete artwork/cache on request.

---

## 12. Delivery phases and acceptance criteria

### Phase 0 — Research and blueprint

**Deliverable:** this document.

**Acceptance:** independent architecture, legal boundary, parity inventory, and milestones reviewed.

### Phase 1 — Shell MVP

**Scope**
- Original wallpapers/icons.
- Home/desktop view.
- App drawer.
- Taskbar with launcher/search/tray/clock.
- Boot/error flow.
- Existing ADB/scrcpy launching.

**Acceptance**
- Pixel ADB flow succeeds.
- User can launch third-party apps into virtual displays.
- Desktop shell runs independently and survives scrcpy window closure.

### Phase 2 — Embedded app windows

**Scope**
- Win32 embedding/reparenting.
- Focus/min/max/close synchronization.
- Per-app bounds.
- Flex-display resize.

**Acceptance**
- Android apps appear inside the shell rather than unmanaged SDL windows.
- Windows are restored at prior size/position.
- Four simultaneous app windows remain stable.

### Phase 3 — Device telemetry

**Scope**
- Companion protocol v1.
- Notification listener.
- Media sessions/artwork.
- Battery/device flags.
- Permission reporting and reconnection.

**Acceptance**
- Notifications appear in shell.
- Media controls target active sessions.
- Battery/volume/Wi-Fi state update within two seconds.
- Recovery after brief USB/Wi-Fi interruption completes automatically.

### Phase 4 — Gaming and advanced input

**Scope**
- Profiles, mapping editor, overlays, macros, D-pad/joystick, mouse lock, gyro.

**Acceptance**
- Profile saves/loads per game.
- Tap actions land at configured viewport coordinates.
- Mouse capture exits correctly on focus loss/Esc.

### Phase 5 — Polish and release

**Scope**
- Signed APK/host build.
- Packaging, license notices, diagnostics, benchmark, accessibility, multi-monitor.

**Acceptance**
- Signed Windows zip and companion APK.
- Fresh-machine install instructions.
- No official original assets/branding bundled.

---

## 13. Immediate implementation plan

1. Add original desktop design tokens and a new `DesktopShellScreen` in `host/lib/ui/`.
2. Add generated/original wallpaper assets under `host/assets/wallpapers/`.
3. Implement home view: wallpaper, icon grid, media tray, dock/taskbar.
4. Implement app drawer overlay with User/System sections and search.
5. Wire window launching into taskbar entries and per-app title routing.
6. Add `window_manager` and Win32 helper for embedded/reparented windows.
7. Extend companion protocol and telemetry store.
8. Add boot progress/recovery UI and state machine.
9. Build and test on the connected Pixel 9 Pro XL.

---

## 14. Open technical risks

| Risk | Mitigation |
|---|---|
| scrcpy SDL windows resist `SetParent` | Fall back to borderless native windows synchronized to host; then integrate native rendering phase |
| Flex display causes rotation/layout churn | Debounce resize events; apply 250–400 ms delay |
| Audio routing varies by Android version | Require Android 11+; offer fallback to normal scrcpy audio path |
| Media artwork is large/memory-heavy | Cap size/decode dimensions; LRU cache |
| Privileged shell actions are fragile | Keep privileged features optional and capability-gated |
| Multi-monitor coordinates incorrect | Normalize through device pixel ratio and display work-area rectangles |
| UI too close to original branding | Use original art and names throughout; keep only interaction concepts |
| Signed-release requirements | Add release signing workflow before public distribution |

---

## 15. Legal/distribution checklist

Before any public release:

- Remove any original assets, strings, icons, wallpapers, and fonts.
- Replace product metadata with independent identity.
- Include Apache-2.0 notices for scrcpy, FFmpeg attribution as applicable, Flutter licenses, and third-party licenses.
- Do not publish original APKs/JARs or extracted components.
- State that the project is independent and not affiliated with the original.
- Do not claim Samsung DeX compatibility or official endorsement.
- Verify companion APK package name and signing keys are your own.
