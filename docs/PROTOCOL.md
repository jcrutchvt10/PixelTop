# Host ↔ Companion wire protocol

Transport: WebSocket (`ws://127.0.0.1:18765` when tunneled with
`adb reverse tcp:18765 tcp:18765`; `ws://<host-lan-ip>:18765` in optional LAN
mode). Frames are UTF-8 JSON objects with a `type` string.

## Connection roles

The companion dials the host. The host is a passive listener. Either side may
close the connection at any time; the companion reconnects with exponential
backoff (1 s, 2 s, 4 s, …, max 30 s). After `companion.hello`, the companion
immediately sends battery, volume, device-state and permission snapshots.

## Host → companion

| type | fields | meaning |
|------|--------|---------|
| `host.hello` | `version` | sent right after connect |
| `media.play` / `media.pause` / `media.playpause` | `package?` | control the named (or primary) media session |
| `media.next` / `media.prev` | `package?` | skip track |
| `volume.set` | `stream` (int), `index` (int) | request AudioManager.setStreamVolume |
| `device.ping` | `nonce` (string) | companion answers with `device.pong` |
| `apps.request_catalog` | `known_icon_packages`, `known_icon_hashes` | app/label/icon catalog sync |
| `notification.reply` | `key`, `text` | reply to a notification via its RemoteInput action (the companion holds the PendingIntent for notifications it reported with `replyable: true`) |

## Companion → host

| type | fields | meaning |
|------|--------|---------|
| `companion.hello` | `version`, `device` (Build.MODEL), `android` (SDK int), `capabilities` (string[]) | first frame after connect |
| `battery_small` | `percentage`, `charging`, `plugged`, `battery_saver`, `states` | compact battery + radio snapshot |
| `battery_update` | `battery` object, `states` | detailed battery snapshot (incl. `current_ma` from BATTERY_PROPERTY_CURRENT_NOW) |
| `volume_update` | `streams[]` (`stream_name`, `current`, `max`, `available`) | media/ring/notification/alarm |
| `companion.permissions` | `level`, `message`, `timestamp`, `data` | notification-access and related grants |
| `listener.connected` / `listener.disconnected` | — | NotificationListenerService bind state, reported by the listener itself |
| `notification` | `key` (stable, `StatusBarNotification.getKey()`), `package`, `title`, `text`, `posted_at` (epoch ms), `id`, `removed`, `is_ongoing`, `category?`, `app_label?`, `replyable` | posted or removed; ongoing notifications (media, nav, downloads) are forwarded; the bridge's own notification and group summaries are not; `replyable` means a free-form reply action exists |
| `media.state` | `package`, `title?`, `artist?`, `album?`, `playing`, `position_ms?`, `duration_ms?`, `speed?` (playback rate), `position_updated_at?` (elapsedRealtime anchor), `artwork_base64?` | active media session; the host interpolates position from `position_ms` + `speed` between reports |
| `media.remove` | `package` | session ended |
| `device.pong` | `nonce` | answer to `device.ping` |
| `log` | `level`, `message` | free-form diagnostic from the companion |

`states` includes `wifi`, `wifi_name`, `bluetooth`, `bluetooth_name`,
`mobile_data`, `airplane_mode`, `mute`, `rotation_lock`, `location`, and
`torch` when known.

## Versioning

`version` is an integer. Hosts and companions must ignore messages with a
higher `version` than they understand, and must not fail the connection on
unknown `type`s.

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
