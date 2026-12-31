import 'dart:io';

/// Single source of truth for the Android Desktop on-disk data directory and
/// the on-disk filenames used by the host services.
///
/// Historically every service hand-rolled the same
/// `$APPDATA/Android Desktop` path. Routing all file access through this helper
/// keeps the on-disk layout in one place so future schema-version work has a
/// single seam to version against.
class AppDataPaths {
  AppDataPaths._();

  static const String folderName = 'Android Desktop';

  static Directory directory() {
    final appData = Platform.environment['APPDATA'] ?? Directory.current.path;
    final dir = Directory('$appData${Platform.pathSeparator}$folderName');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  static Directory icons() {
    final dir = Directory('${directory().path}${Platform.pathSeparator}icons');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  static File file(String name) =>
      File('${directory().path}${Platform.pathSeparator}$name');

  static File settings() => File(
      '${directory().path}${Platform.pathSeparator}settings.json');

  static File prefs() => File(
      '${directory().path}${Platform.pathSeparator}app_prefs.json');

  static File appLabels() => File(
      '${directory().path}${Platform.pathSeparator}app_labels.json');

  static File iconHashes() => File(
      '${directory().path}${Platform.pathSeparator}app_icon_hashes.json');

  static File appOrientations() => File(
      '${directory().path}${Platform.pathSeparator}app_orientations.json');

  static File iconFile(String package) =>
      File('${icons().path}${Platform.pathSeparator}${_safeDeviceId(package)}.png');

  static File lastSession() => File(
      '${directory().path}${Platform.pathSeparator}last-session.json');

  static File windowBounds() => File(
      '${directory().path}${Platform.pathSeparator}window-bounds.json');

  static File diagnostics(int timestamp) => File(
      '${directory().path}${Platform.pathSeparator}diagnostics-$timestamp.txt');

  static File windowingSnapshot(String deviceId) => File(
      '${directory().path}${Platform.pathSeparator}windowing-snapshot-${_safeDeviceId(deviceId)}.json');

  static File windowingDirty(String deviceId) => File(
      '${directory().path}${Platform.pathSeparator}windowing-dirty-${_safeDeviceId(deviceId)}.flag');

  static String _safeDeviceId(String deviceId) => deviceId.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
}
