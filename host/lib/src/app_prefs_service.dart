import 'dart:convert';
import 'dart:io';

import 'app_data_paths.dart';

/// Per-app launch preferences, remembered from the task-conflict dialog.
///
/// `launchMode`: what to do when the app is already open on the phone.
///   ask      — show the consent dialog (default)
///   move     — move the phone's task into the window without asking
///   instance — open an additional instance without asking
///
/// `quitOnClose`: closing the window quits the app instead of returning it to
/// the phone.
class AppPrefsService {
  AppPrefsService._();
  static final instance = AppPrefsService._();

  static const launchAsk = 'ask';
  static const launchMove = 'move';
  static const launchInstance = 'instance';

  final Map<String, Map<String, dynamic>> _prefs = {};
  bool _loaded = false;

  File _file() => AppDataPaths.prefs();

  Future<void> init() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = _file();
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        for (final entry in decoded.entries) {
          final value = entry.value;
          if (value is Map) {
            _prefs[entry.key.toString()] = value.map((k, v) => MapEntry(k.toString(), v));
          }
        }
      }
    } catch (_) {
      // Corrupt prefs must never prevent the desktop from starting.
    }
  }

  String launchMode(String package) =>
      (_prefs[package]?['launch'] as String?) ?? launchAsk;

  bool quitOnClose(String package) => _prefs[package]?['quit_on_close'] == true;

  /// Per-app IME policy override ('hide'/'local'/'fallback'), or null to
  /// inherit the global setting. Stored empty string = cleared/inherit.
  String? imePolicy(String package) {
    final v = _prefs[package]?['ime'] as String?;
    return (v == null || v.isEmpty) ? null : v;
  }

  /// Per-app audio override, or null to inherit the global setting.
  bool? audioEnabled(String package) {
    final v = _prefs[package]?['audio'];
    return v is bool ? v : null;
  }

  /// When true, ignores the app's manifest portrait lock and lets the virtual
  /// display fill the entire desktop window in landscape/responsive layout.
  bool fillWindow(String package) => _prefs[package]?['fill_window'] == true;

  Future<void> setFillWindow(String package, bool value) => _update(package, 'fill_window', value);

  Future<void> setImePolicy(String package, String? value) => _update(package, 'ime', value ?? '');

  Future<void> setAudioEnabled(String package, bool? value) => _update(package, 'audio', value ?? '');

  Future<void> setLaunchMode(String package, String mode) => _update(package, 'launch', mode);

  Future<void> setQuitOnClose(String package, bool value) => _update(package, 'quit_on_close', value);

  Future<void> clear(String package) async {
    _prefs.remove(package);
    await _persist();
  }

  Future<void> _update(String package, String key, Object value) async {
    (_prefs[package] ??= {})[key] = value;
    await _persist();
  }

  Future<void> _persist() async {
    try {
      await _file().writeAsString(const JsonEncoder.withIndent('  ').convert(_prefs));
    } catch (_) {}
  }
}
