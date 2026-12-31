/// Pure session-file codec + per-device session records.
///
/// Extracted from DexController so the encode/decode/validation logic can be
/// tested without a device, and so window/dock state can grow a deviceId key
/// (multi-device prep) without touching controller methods.
library;

import 'dart:convert';

import 'scrcpy_manager.dart' show ScrcpyManager;

/// One device's active windows, keyed by ADB serial.
class DeviceSession {
  DeviceSession({required this.deviceId, required this.packages});
  final String deviceId;
  final List<String> packages;
}

class SessionSnapshot {
  const SessionSnapshot({this.packages = const [], this.byDevice = const {}});
  final List<String> packages;
  final Map<String, List<String>> byDevice;
}

/// Encodes the session. Invalid package names are dropped on both encode and
/// decode: a tampered file must never reach an adb shell string.
String encodeSession(Iterable<String> packages, {DateTime? savedAt}) {
  final clean = <String>[];
  for (final p in packages) {
    if (p.isNotEmpty && ScrcpyManager.isValidPackage(p) && !clean.contains(p)) clean.add(p);
  }
  return jsonEncode({
    'packages': clean,
    'savedAt': (savedAt ?? DateTime.now()).toIso8601String(),
  });
}

/// Parses a session file. Never throws: returns an empty snapshot on malformed
/// input or invalid package names.
SessionSnapshot decodeSession(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return const SessionSnapshot();
    final packages = <String>[];
    final list = decoded['packages'];
    if (list is List) {
      for (final p in list) {
        if (p is String && p.isNotEmpty && ScrcpyManager.isValidPackage(p) && !packages.contains(p)) {
          packages.add(p);
        }
      }
    }
    final byDevice = <String, List<String>>{};
    final dev = decoded['byDevice'];
    if (dev is Map) {
      dev.forEach((k, v) {
        if (k is! String || k.isEmpty || v is! List) return;
        final pkgs = v.whereType<String>().where((p) => p.isNotEmpty && ScrcpyManager.isValidPackage(p)).toSet().toList();
        if (pkgs.isNotEmpty) byDevice[k] = pkgs;
      });
    }
    return SessionSnapshot(packages: packages, byDevice: byDevice);
  } catch (_) {
    return const SessionSnapshot();
  }
}
