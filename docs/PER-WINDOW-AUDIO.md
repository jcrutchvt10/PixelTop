# Per-window audio routing: what is and is not possible

Goal: each Android window's audio plays as an independently controllable
stream on the PC (volume, mute, device), like per-app volume on the phone.

## What Android lets you capture

Since Android 10, `AudioRecord` with an `AudioPlaybackCaptureConfiguration`
can record what apps play, subject to allow/deny lists:

- USAGE filter: you choose which *usages* to capture (MEDIA, GAME, UNKNOWN).
  The API has **no per-package or per-UID filter**. A capturer receives all
  capturable playback audio in that usage set, system-wide.
- Apps can opt out (`USAGE_UNKNOWN` streams are uncapturable unless marked
  capturable; DRM and `playbackCapturePolicy`-private apps are excluded).
- On Android 14+, `MediaProjection` consent is required for capture; pre-14
  media-projection no longer grants playback capture. scrcpy sidesteps this
  entirely: it runs as shell (uid 2000), and shell is exempt from the consent
  flow - that is why the phone's shell can capture audio silently.

Consequence: **the platform cannot give you "audio of window N only"** -
there is no per-window or per-UID capture selector. Any claim otherwise is
wrong.

## What scrcpy does today

scrcpy forks one capture per *virtual display... no, per session*: each
scrcpy process opens its own `AudioPlaybackCaptureConfiguration` with
MEDIA/GAME/UNKNOWN usages. Two app windows = two captures of the **same**
mixed output. The phone-side `AudioManager` routes app audio by usage to
streams, not by window, so per-window volumes do not exist.

## What would be required for real per-window audio

Pick one:

1. **Per-display capture (not possible today).** Android attributes captured
   audio to the capturing *shell*, not to the virtual display that rendered
   it. No public or hidden API ties a playback stream to a display id.
2. **Companion-side mixdown (possible, heavy).** The companion registers a
   `MediaSession` per playing app and reads `PlaybackState`/`VolumeProvider`
   (`MediaController.setVolumeTo`). Android lets a *controller* set per-session
   volume on apps that implement `VolumeProvider` (most major media apps do).
   So: per-app volume, but only for media apps, only to the extent each app
   implements the provider - and it changes the *phone-side* mix, which
   violates the phone-parallel invariant if the phone is in use.
3. **Fork-level spatialization (impractical).** scrcpy would have to demux
   per-app frames inside `AudioCapture` - impossible without per-app capture.

## Pragmatic answers that ship

- **Per-window volume = per-window mute + media-key forwarding.** The dock
  already speaks `AudioManager.setStreamVolume` (phone-global) and media
  `play/pause/next`. Adding a per-window "mute this app" would use
  `AudioManager.adjustStreamVolume`? No - same problem. Honest version: one
  **output-device picker per window is impossible in WASAPI from scrcpy**
  (it opens the default render endpoint only; the option does not exist).
  To get it, patch the fork's audio output to accept
  `--audio-output=<device>` and select the WASAPI endpoint per scrcpy
  process. That is a contained fork patch (~150 lines in
  `AudioMicrosoftAudioOutput.cpp`/CLI parsing), gives each window its own
  Windows volume slider, and is the only path that actually delivers
  "turn Spotify down without touching the game's audio".

## Recommended implementation (when picked up)

1. Fork patch: `--audio-output=<GUID or index>` selecting the WASAPI
   endpoint for that process (enumerate via `IMMDeviceEnumerator`).
2. Host: settings per window, WASAPI device list exposed via a small FFI
   helper or `wmic path Win32_SoundDevice` fallback for enumeration.
3. Keep the default (no flag) identical to today.
4. Leave phone-side mixer untouched - per-window loudness lives on the PC.

Effort: ~1-2 days including rebuild/test; no Android-side changes, no new
permissions, no phone-side side effects. Not done here because it is a
non-trivial fork change and needs per-machine endpoint testing on this
laptop (Speakers vs headphones) rather than CI.
