/// Tracks which display each package currently lives on (0 = phone,
/// N = virtual display). Pure parsing + companion-focus map, injectable adb
/// seam so it is testable without a device.
library;

import 'adb_client.dart';

/// Parser: given `dumpsys activity activities` output, return the set of
/// display ids where [package] appears as a resumed/focused activity.
Set<int> parseDisplaysForPackage(String dumpsys, String package) {
  var currentDisplay = 0;
  final displays = <int>{};
  for (final rawLine in dumpsys.split('\n')) {
    final displayMatch = RegExp(r'Display #(\d+)').firstMatch(rawLine);
    if (displayMatch != null) {
      currentDisplay = int.tryParse(displayMatch.group(1)!) ?? currentDisplay;
      continue;
    }
    if ((rawLine.contains('ResumedActivity') ||
            rawLine.contains('mFocusedApp') ||
            rawLine.contains('topResumedActivity')) &&
        rawLine.contains(package)) {
      displays.add(currentDisplay);
    }
  }
  return displays;
}

class AppLocationTracker {
  AppLocationTracker({this.focusMap});

  /// displayId -> foreground package (companion display.focus frames).
  final Map<int, String>? Function()? focusMap;

  /// Where each app currently lives, refreshed on focus and after launches.
  final Map<String, Set<int>> locations = {};

  bool isOnPhone(String? package) => package != null && (locations[package]?.contains(0) ?? false);

  /// Resolve displays for [package], preferring the companion's per-display
  /// focus map (cheap) and falling back to dumpsys scraping.
  Future<Set<int>> displays(String package, {AdbClient? adbSider, String? deviceId}) async {
    final focusMap = this.focusMap?.call() ?? const <int, String>{};
    if (focusMap.isNotEmpty) {
      final focused = focusMap.entries.where((e) => e.value == package).map((e) => e.key).toSet();
      if (focused.isNotEmpty) return focused;
    }
    if (adbSider == null || deviceId == null) return const {};
    try {
      final out = await adbSider.shell(deviceId, 'dumpsys activity activities');
      return parseDisplaysForPackage(out, package);
    } catch (_) {
      return const {};
    }
  }

  Future<int?> display(String package, {AdbClient? adbSider, String? deviceId}) async {
    final displays = await this.displays(package, adbSider: adbSider, deviceId: deviceId);
    if (displays.isEmpty) return null;
    return displays.contains(0) ? 0 : displays.first;
  }

  Future<void> refresh(String package, {AdbClient? adbSider, String? deviceId}) async {
    final displays = await this.displays(package, adbSider: adbSider, deviceId: deviceId);
    locations[package] = displays;
  }
}
