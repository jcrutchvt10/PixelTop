  --activity-multiple-task is passed when the user chose the 'new instance'
  option; clicking the dock desktop button again focuses the session window
  instead of opening a second one.
The dock's **desktop** button launches Android's *native* desktop experience on
a dedicated virtual display, streamed into a window - a taskbar with pinned
apps, freeform windows, snap, and the app drawer, all rendered by Android
itself instead of emulated by this shell.

![Android desktop mode running on the Pixel via scrcpy 5.2 `--vd-desktop-mode`](vd-desktop-mode.png)

## Requirements

- Device: Android 16 QPR3 or newer (desktop mode is GA there on Pixel 8/9/10;
  Android 17 is fine - tested on Pixel 9 Pro XL, `komodo`, Android 17 DEV).
- Engine: scrcpy 5.2+ with `--vd-desktop-mode` (upstream, `f5922bfd`). The
  vendored fork at `scrcpy/` (v5.2 + patches) provides it. `--vd-desktop-mode`
  is mutually exclusive with `--no-vd-system-decorations` - the desktop mode
  *is* the system decorations.
- The phone itself is untouched: display 0 keeps the phone UI; the desktop
  lives on the new virtual display.

## What it does under the hood

`ScrcpyManager.specForDesktop()` builds:

```
--new-display=<W>x<H>/<density>   (min 1280x720; size follows the window via --flex-display)
--vd-desktop-mode
--flex-display
--render-fit=<fit>
--display-ime-policy=<imePolicy>
--video-codec=<codec> --max-fps=<refresh> -b <auto bitrate>
--no-clipboard-autosync --keyboard=sdk --raw-key-events
--shortcut-mod=lctrl,lsuper
--no-vd-destroy-content          (closing the window returns apps to the phone)
--window-title=Android Desktop - Desktop
```

No `--start-app` is passed: the display boots into the Android desktop. Apps
launched there stay on that display, mirroring what a user sees on a real
external monitor.

## Verified on 2026-12-29 (Pixel 9 Pro XL, Android 17, SDK 37)

- `scrcpy --vd-desktop-mode --new-display=1280x720/160` creates virtual
  display id 3 (`virtual:com.android.shell,2000,scrcpy,1`).
- `FLAG_ALLOWS_CONTENT_MODE_SWITCH` is set on the virtual display (this is
  what lets Android place the desktop content on it - this is the same flag
  the fork's old local PR #7055 backport added, now upstream).
- `screencap` of the VD shows the desktop: status bar, wallpaper, taskbar
  with app icons and navigation buttons.

Known limits:

- Desktop mode on a *virtual* display is new upstream (5.2, Dec 2026); app
  launch behaviour from the desktop on non-retail builds (DEV/CP2) can differ
  from retail QPR3.
- Some apps that refuse freeform/desktop windows may letterbox
  (the fork's `DisplayManager` patch relaxes this on API 34+).
- One desktop per virtual display; like other VD windows, the stream is a
  normal scrcpy pipeline (H.264/HEVC/AV1) with the usual latency.

## Troubleshooting

- Window opens to a black screen: check the engine log in the host (engine
  log panel) for `vd-desktop-mode` errors; ensure the engine binary is 5.2
  (`scrcpy.exe --version`). An older exe rejects the flag with
  `Unexpected additional argument`.
- `vd-desktop-mode is incompatible with --no-vd-system-decorations`: remove
  the latter from the spec (the built-in `specForDesktop` never adds it).
- Taskbar missing on Android 16 QPR3: confirm the build actually has the
  desktop mode feature (Google Pixels only; requires Android 16 QPR3+).

## The desktop session (full-desktop mode)

The dock's desktop button now **toggles a persistent desktop session**:

- Opening it creates **one** virtual display in Android's desktop mode; the
  window shows Android's taskbar, app drawer and freeform windows - all
  rendered by Android, not by this host.
- While the session window is open, tapping an app in the Android Desktop
  drawer (or the 'Open' action on a notification) launches it **inside that
  desktop** via `am start --display <id> -n <component>` instead of opening a
  separate per-app window. OPT-IN via Settings ('Launch apps in the full
  desktop'): when enabled and no session is open, tapping an app opens the
  session first, waits for its VD id (up to ~4 s), then routes the app
  into it. Default off: one window per app, the classic drawer behavior.
  --activity-multiple-task is passed when the user chose the 'new instance'
  option; clicking the dock desktop button again focuses the session window
  instead of opening a second one.
- Task resolution uses \cmd package query-activities\ and takes the first
  LAUNCHER component for the package - this is what makes apps with several
  equal-priority launcher activities (e.g. seasonal variants) open without a
  chooser. If the component can't be determined, the launch falls back to a
  package-scoped \-p\ intent, which can surface the system chooser (by design).
- The session window is a normal embedded window: it resizes/flexes, and its
  title shows 'Android Desktop - Desktop'. Closing it ends the session.
- Apps already running on the phone move to the desktop display when launched
  there (standard Android \--display\ semantics); there is no separate phone
  copy afterwards.
