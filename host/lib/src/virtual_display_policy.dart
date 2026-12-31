import 'dart:convert';

import 'adb_client.dart';
import 'app_data_paths.dart';

/// Root/shell policy for scrcpy virtual displays on a connected Android device.
///
/// Each Flutter app window is one virtual display. The Android activity must be
/// fullscreen on that display (not a freeform phone-sized window centered in it).
///
/// Phone-parallel rules:
///  - the engine (`--flex-display`) owns display *geometry*; this class never
///    writes `wm size` for flex windows;
///  - device-wide globals are applied at most once per session, snapshotted
///    first, and auto-restored on the next host start after an unclean exit
///    (dirty-flag file);
///  - every shell failure is logged instead of swallowed.
class VirtualDisplayPolicy {
  VirtualDisplayPolicy(this.adb, [this._onLog]);

  final AdbClient adb;
  final void Function(String line)? _onLog;

  /// scrcpy's server prints `New display: 1024x640/160 (id=2)`.
  static final displayLogPattern =
      RegExp(r'New display:\s*(\d+)x(\d+)/(\d+)\s*\(id=(\d+)\)');

  /// The fork's machine-readable companion line.
  static final machineDisplayPattern = RegExp(r'ANRDDX display=(\d+)');

  static int? parseDisplayId(String line) {
    final match = machineDisplayPattern.firstMatch(line);
    if (match != null) return int.tryParse(match.group(1)!);
    final legacy = displayLogPattern.firstMatch(line);
    if (legacy != null) return int.tryParse(legacy.group(4)!);
    return null;
  }

  Future<List<int>> findScrcpyDisplayIds(String deviceId) async {
    try {
      final out = await adb.shell(deviceId, 'dumpsys display');
      // Works across dumpsys formats: `displayId=2` tokens on lines that also
      // carry a `virtual:` uniqueId mentioning scrcpy (any quoting style).
      final ids = <int>[];
      for (final rawLine in const LineSplitter().convert(out)) {
        if (!rawLine.contains('scrcpy')) continue;
        for (final match in RegExp(r'displayId="?(\d+)"?').allMatches(rawLine)) {
          final id = int.tryParse(match.group(1)!);
          if (id != null && id != 0 && !ids.contains(id)) {
            ids.add(id);
          }
        }
      }
      return ids;
    } catch (_) {
      return const [];
    }
  }

  static const _managedGlobalSettings = <String>[
    'force_desktop_mode_on_external_displays',
    'enable_freeform_support',
    'force_resizable_activities',
    'enable_non_resizable_multi_window',
  ];

  /// Devices whose defaults were applied in this host session. Globals are
  /// written at most once per session per device — not on every refresh and
  /// every launch.
  final _defaultsApplied = <String>{};
  final _uncleanChecked = <String>{};

  Future<void> _snapshotGlobals(String deviceId) async {
    final file = AppDataPaths.windowingSnapshot(deviceId);
    if (await file.exists()) return; // preserve first pre-AndroidDesktop snapshot
    final snapshot = <String, String?>{};
    for (final key in _managedGlobalSettings) {
      try {
        final value = (await adb.shell(deviceId, 'settings get global $key')).trim();
        snapshot[key] = (value.isEmpty || value == 'null') ? null : value;
      } catch (_) {
        snapshot[key] = null;
      }
    }
    try {
      await file.writeAsString(jsonEncode({'deviceId': deviceId, 'savedAt': DateTime.now().toIso8601String(), 'globals': snapshot}));
    } catch (_) {}
  }

  Future<void> applyDeviceDefaults(String deviceId) async {
    if (_defaultsApplied.contains(deviceId)) return;
    _defaultsApplied.add(deviceId);
    _uncleanChecked.add(deviceId);
    await _snapshotGlobals(deviceId);
    const commands = [
      'settings put global force_desktop_mode_on_external_displays 0',
      'settings put global enable_freeform_support 1',
      'settings put global force_resizable_activities 1',
      'settings put global enable_non_resizable_multi_window 1',
      'cmd window set-multi-window-config --supportsNonResizable 1 --respectsActivityMinWidthHeight 0 2>/dev/null || wm set-multi-window-config --supportsNonResizable 1 --respectsActivityMinWidthHeight 0',
    ];
    // Batch into a single adb shell round-trip; fall back to per-command
    // execution if any subcommand fails on this Android build.
    try {
      await adb.shellOrRoot(deviceId, commands.join(' && '));
    } catch (_) {
      for (final command in commands) {
        await _tryShell(deviceId, command);
      }
    }
    await _markDirty(deviceId);
  }

  /// If the previous host run died before restoring device globals (unclean
  /// exit), restore them now. Called at most once per session per device before
  /// applying defaults so live 60s polls never reset an active session.
  Future<void> restoreAfterUncleanShutdown(String deviceId) async {
    if (_uncleanChecked.contains(deviceId) || _defaultsApplied.contains(deviceId)) return;
    _uncleanChecked.add(deviceId);
    final dirty = AppDataPaths.windowingDirty(deviceId);
    if (!await dirty.exists()) return;
    _log('windowing: previous session did not exit cleanly; restoring device defaults');
    await restoreDeviceDefaults(deviceId);
  }

  /// Clean-shutdown helper: restores device globals if this session dirtied them.
  Future<void> restoreIfDirty(String deviceId) async {
    if (!await AppDataPaths.windowingDirty(deviceId).exists()) return;
    await restoreDeviceDefaults(deviceId);
  }

  Future<void> restoreDeviceDefaults(String deviceId) async {
    final file = AppDataPaths.windowingSnapshot(deviceId);
    Map<String, dynamic>? globals;
    if (await file.exists()) {
      try {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map && decoded['globals'] is Map) {
          globals = (decoded['globals'] as Map).map((k, v) => MapEntry(k.toString(), v));
        }
      } catch (_) {}
    }
    if (globals != null) {
      for (final key in _managedGlobalSettings) {
        final value = globals[key]?.toString();
        if (value == null || value.isEmpty || value == 'null') {
          await _tryShell(deviceId, 'settings delete global $key');
        } else {
          await _tryShell(deviceId, 'settings put global $key $value');
        }
      }
    } else {
      for (final key in _managedGlobalSettings) {
        await _tryShell(deviceId, 'settings delete global $key');
      }
    }
    await _tryShell(deviceId, 'cmd window set-multi-window-config --supportsNonResizable 0 --respectsActivityMinWidthHeight -1 2>/dev/null || wm set-multi-window-config --supportsNonResizable 0 --respectsActivityMinWidthHeight -1');
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
    await _clearDirty(deviceId);
    _defaultsApplied.remove(deviceId);
  }

  Future<void> _markDirty(String deviceId) async {
    try {
      await AppDataPaths.windowingDirty(deviceId).writeAsString('modified ${DateTime.now().toIso8601String()}');
    } catch (_) {}
  }

  Future<void> _clearDirty(String deviceId) async {
    try {
      final file = AppDataPaths.windowingDirty(deviceId);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  /// Applies the per-display windowing setup. Idempotent: repeats with the
  /// same parameters cost no adb round-trips. Geometry (size) is owned by the
  /// engine's `--flex-display`, so it is intentionally not written here.
  /// True when a `pm dump` excerpt requests a portrait orientation.
  /// Such apps lay out badly when forced into a landscape VD (clipped /
  /// giant text), so the host gives them a portrait VD instead.
  static bool isPortraitLockedOrientation(String dump, {String? package}) {
    const portrait = {'PORTRAIT', 'SENSOR_PORTRAIT', 'USER_PORTRAIT', 'REVERSE_PORTRAIT'};
    final re = RegExp(r'requestedOrientation=SCREEN_ORIENTATION_(\w+)');
    bool anyPortrait(String text) => re.allMatches(text).any((m) => portrait.contains(m.group(1)));
    if (package == null) return anyPortrait(dump);
    // Scope to each ActivityRecord block for this package: the FIRST
    // requestedOrientation after a packageName= line is that record's own
    // request (later matches belong to other activities/apps).
    var idx = dump.indexOf('packageName=$package');
    while (idx >= 0) {
      final end = idx + 8000 < dump.length ? idx + 8000 : dump.length;
      final m = re.firstMatch(dump.substring(idx, end));
      if (m != null && portrait.contains(m.group(1))) return true;
      idx = dump.indexOf('packageName=$package', idx + 1);
    }
    return false;
  }

  Future<void> applyVirtualDisplay(
    String deviceId,
    int displayId, {
    int? width,
    int? height,
    int density = 160,
    int Function()? densityNow,
  }) async {
    final effectiveDensity = densityNow?.call() ?? density;
    final key = '$deviceId|$displayId|$effectiveDensity';
    if (_lastAppliedDisplaySetup[key] == true) return;
    _lastAppliedDisplaySetup[key] = true;
    final commands = [
      'wm set-display-windowing-mode -d $displayId 1',
      'wm set-ignore-orientation-request -d $displayId true',
      'wm user-rotation -d $displayId free',
      'wm density $effectiveDensity -d $displayId',
    ];
    // Single adb shell round-trip saves ~300-500ms per window launch; fall
    // back to individual calls if any command is unsupported on this build.
    try {
      await adb.shellOrRoot(deviceId, commands.join(' && '));
    } catch (_) {
      for (final cmd in commands) {
        await _tryShell(deviceId, cmd);
      }
    }
  }

  final _lastAppliedDisplaySetup = <String, bool>{};

  void clearDisplayCache(String deviceId) {
    _lastAppliedDisplaySetup.removeWhere((key, _) => key.startsWith('$deviceId|'));
  }

  /// Kept for callers that need a fixed (non-flex) display resize.
  Future<void> resize(String deviceId, int displayId, int width, int height) async {
    final w = width < 2 ? 2 : width & ~1;
    final h = height < 2 ? 2 : height & ~1;
    await _tryShell(deviceId, 'wm size ${w}x$h -d $displayId');
  }

  Future<void> _tryShell(String deviceId, String command) async {
    try {
      await adb.shellOrRoot(deviceId, command);
    } catch (e) {
      // Best-effort: not every Android build exposes every wm subcommand —
      // but failures are surfaced instead of silently looking like success.
      _log('windowing: FAILED `$command`: $e');
    }
  }

  void _log(String line) {
    _onLog?.call(line);
  }
}
