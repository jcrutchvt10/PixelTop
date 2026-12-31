# Host ↔ Companion wire protocol

Transport: WebSocket (`ws://127.0.0.1:18765` when tunneled with
`adb reverse tcp:18765 tcp:18765`). Frames are UTF-8 JSON objects with a
`type` string. **Loopback only:** the companion's `network_security_config`
permits cleartext solely to `127.0.0.1`/`localhost`; a non-loopback LAN
`host_url` is blocked by Android and is not a supported transport here.
(An optional `companionAuthToken` / companion `auth_token`, when set on both
sides, is required in `companion.hello` and checked in constant time before
any command is accepted.)

## Connection roles

The companion dials the host. The host is a passive listener. Either side may
close the connection at any time; the companion reconnects with exponential
backoff (1 s, 2 s, 4 s, …, max 30 s); a 45 s no-frame watchdog forces
reconnect; host re-`adb reverse`s + restarts the service. After
`companion.hello`, the companion immediately sends a compact `battery_small`,
detailed `battery_update`, volume, device-state and permission snapshots, and
the app catalog. `companion.disconnected` is emitted by the companion just
before it closes the socket (and on service stop); the host also reacts to
socket close.

## Host → companion

| type | fields | meaning |
|------|--------|---------|
| `host.hello` | `version` | sent right after connect |
| `media.play` / `media.pause` / `media.playpause` | `package?` | control the named (or primary) media session |
| `media.next` / `media.prev` | `package?` | skip track |
| `volume.set` | `stream` (int), `index` (int) | request AudioManager.setStreamVolume |
| `device.ping` | `nonce` (string) | companion answers with `device.pong` |
| `apps.request_catalog` | `known_icon_packages` (string[]), `known_icon_hashes` (object map pkg→hash) | app/label/icon catalog sync |
| `notification.reply` | `key`, `text` | reply to a notification via its RemoteInput action (the companion holds the PendingIntent for notifications it reported with `replyable: true`) |
| `notification.cancel` | `key` | dismiss a single device notification (`NotificationListenerService.cancelNotification`) |
| `notification.clear_all` | — | clear all device notifications (`NotificationListenerService.cancelAllNotifications`); host also clears its local list |
| `clipboard.set` | `text`, `nonce?` | set the device clipboard (used by the dock Paste action: companion sets clip, responds with `clipboard.ack`, host injects KEYCODE_PASTE on the focused virtual display; unicode/emoji safe) |

## Companion → host

| type | fields | meaning |
|------|--------|---------|
| `companion.hello` | `version`, `device` (Build.MODEL), `android` (SDK int), `capabilities` (string[]), `token?` | first frame after connect |
| `battery_small` | `percentage`, `charging`, `plugged` (int), `battery_saver`, `states` | compact battery + radio snapshot |
| `battery_update` | `battery` object, `states` | detailed battery snapshot (incl. `current_ma` from BATTERY_PROPERTY_CURRENT_NOW) |
| `volume_update` | `streams[]` (`stream_name`, `current`, `max`, `available`) | media/ring/notification/alarm |
| `companion.permissions` | `level`, `message`, `timestamp`, `data` | notification-access and related grants |
| `listener.connected` / `listener.disconnected` | — | NotificationListenerService bind state, reported by the listener itself |
| `notification` | `key` (stable, `StatusBarNotification.getKey()`), `package`, `title`, `text`, `posted_at` (epoch ms), `id`, `removed`, `is_ongoing`, `category?`, `app_label?`, `group?`, `big_text?`, `sub_text?`, `replyable` | posted or removed; ongoing notifications (media, nav, downloads) are forwarded; the bridge's own notification and group summaries are not; `replyable` means a free-form reply action exists |
| `apps.catalog` | `apps[]` (`package`, `label`, `icon_hash?`, `icon?` base64 PNG, `screen_orientation?`, `is_launchable?`, …) | app/label/icon catalog, batched (12), incremental via hashes |
| `clipboard.ack` | `ok`, `nonce?` | acknowledgement after `clipboard.set` applies on the device |
| `media.state` | `package`, `title?`, `artist?`, `album?`, `playing`, `position_ms?`, `duration_ms?`, `speed?` (playback rate), `position_updated_at?` (device elapsedRealtime anchor), `artwork_base64?` | active media session; the host interpolates position from `position_ms` + `speed` between reports. `position_updated_at` is device-clock and informational; host interpolation anchors on receipt time |
| `media.remove` | `package` | session ended |
| `display.focus` | `package`, `display_id`, `timestamp` | latest foreground package on a display (UsageStats; display 0 = phone), sent on change |
| `device.pong` | `nonce` | answer to `device.ping` |
| `companion.disconnected` | — | companion is closing the socket / stopping |
| `log` | `level`, `message` | free-form diagnostic from the companion |

`states` includes `wifi`, `wifi_name`, `bluetooth`, `bluetooth_name`,
`mobile_data`, `airplane_mode`, `mute`, `rotation_lock`, `location`, and
`torch` when known.

## Versioning

`version` is an integer. Hosts and companions must ignore messages with a
higher `version` than they understand, and must not fail the connection on
unknown `type`s.

History:

- **v2** — `companion.hello` capabilities extended with `shell-rpc` and
  `clipboard` (reserved for the generic shell RPC and explicit clipboard
  transfer channels; older companions simply omit them and the host treats
  them as unsupported via `CompanionState.supports(...)`). No frame shape
  changed, so v1 hosts can still parse v2 hellos.
- **v1** — initial contract: hello/ping/pong, notifications, media, volume,
  device state, display focus, app catalog, clipboard.

The current capability set is the single source of truth in
`host/lib/src/protocol.dart` (`companionCapabilities`) and
`companion/.../Protocol.kt` (`CAPABILITIES`); the contract tests assert both
match `companion.hello.json`.

Capability negotiation rule: the host MUST check
`CompanionState.supports('<cap>')` before sending a capability-gated frame.
A missing capability means "not supported by this companion build", never an
error.

## Contract fixtures

The tables above are prose. The machine-checkable version of them is
`protocol/fixtures/`: `manifest.json` declares every frame's `type`,
direction, required fields and their kinds, and one JSON file per frame holds
a representative sample. Nothing else is authoritative.

Both halves replay the same directory with their own validators —
`host/test/protocol_contract_test.dart` and
`companion/app/src/test/java/com/androidex/companion/ProtocolContractTest.kt`
— so renaming a field, changing a kind, or bumping `version` on one side only
fails that side's suite instead of shipping two binaries that disagree.

Adding a frame means adding the fixture *and* the manifest entry; the tests
also assert the two agree, so a fixture with no manifest row is a failure.
