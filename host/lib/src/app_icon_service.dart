import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'apk_manifest_probe.dart';
import 'app_data_paths.dart';
import 'scrcpy_manager.dart';

class AppIconService extends ChangeNotifier {
  AppIconService._();
  static final instance = AppIconService._();

  final _memoryIcons = <String, Uint8List>{};
  final _labels = <String, String>{};
  final _iconHashes = <String, String>{};
  final _orientations = <String, int>{};
  final _launchable = <String, bool>{};
  bool _initialized = false;
  Timer? _persistTimer;
  Future<void> _persistChain = Future.value();

  Directory _cacheDir() => AppDataPaths.icons();

  File _labelsFile() => AppDataPaths.appLabels();

  File _hashesFile() => AppDataPaths.iconHashes();

  File _orientationsFile() => AppDataPaths.appOrientations();

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final file = _labelsFile();
      if (await file.exists()) {
        final content = await file.readAsString();
        final map = jsonDecode(content) as Map<String, dynamic>;
        for (final entry in map.entries) {
          if (entry.value is String) {
            _labels[entry.key] = entry.value as String;
          }
        }
      }
    } catch (_) {}

    try {
      final file = _hashesFile();
      if (await file.exists()) {
        final content = await file.readAsString();
        final map = jsonDecode(content) as Map<String, dynamic>;
        for (final entry in map.entries) {
          if (entry.value is String) {
            _iconHashes[entry.key] = entry.value as String;
          }
        }
      }
    } catch (_) {}

    try {
      final file = _orientationsFile();
      if (await file.exists()) {
        final content = await file.readAsString();
        final map = jsonDecode(content) as Map<String, dynamic>;
        for (final entry in map.entries) {
          if (entry.value is num) {
            _orientations[entry.key] = (entry.value as num).toInt();
          }
        }
      }
    } catch (_) {}

    try {
      final dir = _cacheDir();
      if (await dir.exists()) {
        await for (final entity in dir.list()) {
          if (entity is File && entity.path.endsWith('.png')) {
            final fileName = entity.uri.pathSegments.last;
            final pkg = fileName.substring(0, fileName.length - 4);
            try {
              _memoryIcons[pkg] = await entity.readAsBytes();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    notifyListeners();
  }

  Uint8List? getIconBytes(String package) => _memoryIcons[package];

  String? getLabel(String package) => _labels[package];

  int? getScreenOrientation(String package) => _orientations[package];

  bool? isPortraitLocked(String package) {
    final orientation = _orientations[package];
    if (orientation == null) return null;
    return isPortraitOrientationValue(orientation);
  }

  bool? isLaunchable(String package) => _launchable[package];

  List<String> get packagesWithIcons => _memoryIcons.keys.toList(growable: false);

  Map<String, String> get iconHashes => Map.unmodifiable(_iconHashes);

  void saveOrientation(String package, int orientation) {
    if (!ScrcpyManager.isValidPackage(package)) return;
    if (_orientations[package] == orientation) return;
    _orientations[package] = orientation;
    _schedulePersist();
  }

  void saveApp({required String package, String? label, Uint8List? iconBytes}) {
    if (!ScrcpyManager.isValidPackage(package)) return;
    var changed = false;
    if (label != null && label.trim().isNotEmpty && _labels[package] != label) {
      _labels[package] = label;
      changed = true;
    }
    if (iconBytes != null && iconBytes.isNotEmpty) {
      _memoryIcons[package] = iconBytes;
      changed = true;
      unawaited(_writeIconBytes(package, iconBytes));
    }
    if (changed) {
      _schedulePersist();
      notifyListeners();
    }
  }

  void saveCatalog(List<dynamic> apps) {
    var uiChanged = false;
    var metadataChanged = false;
    for (final item in apps) {
      if (item is! Map) continue;
      final map = item.map((key, value) => MapEntry(key.toString(), value));
      final pkg = map['package']?.toString();
      if (pkg == null || pkg.isEmpty || !ScrcpyManager.isValidPackage(pkg)) continue;
      final label = map['label']?.toString();
      if (label != null && label.isNotEmpty && _labels[pkg] != label) {
        _labels[pkg] = label;
        uiChanged = true;
        metadataChanged = true;
      }
      final iconHash = map['icon_hash']?.toString();
      if (iconHash != null && iconHash.isNotEmpty && _iconHashes[pkg] != iconHash) {
        _iconHashes[pkg] = iconHash;
        metadataChanged = true;
      }
      final rawOrientation = map['screen_orientation'];
      if (rawOrientation is num) {
        final ori = rawOrientation.toInt();
        if (_orientations[pkg] != ori) {
          _orientations[pkg] = ori;
          metadataChanged = true;
        }
      }
      final rawLaunchable = map['is_launchable'];
      if (rawLaunchable is bool) {
        _launchable[pkg] = rawLaunchable;
      }
      final base64Icon = map['icon']?.toString();
      if (base64Icon != null && base64Icon.isNotEmpty) {
        try {
          final bytes = base64Decode(base64Icon);
          final prev = _memoryIcons[pkg];
          if (prev == null || !listEquals(prev, bytes)) {
            _memoryIcons[pkg] = bytes;
            uiChanged = true;
            unawaited(_writeIconBytes(pkg, bytes));
          }
        } catch (_) {}
      }
    }
    if (metadataChanged || uiChanged) {
      _schedulePersist();
    }
    if (uiChanged) {
      notifyListeners();
    }
  }

  Future<void> _writeIconBytes(String package, Uint8List bytes) async {
    try {
      final file = AppDataPaths.iconFile(package);
      await file.writeAsBytes(bytes, flush: false);
    } catch (_) {}
  }

  void _schedulePersist() {
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 300), () {
      _persistChain = _persistChain.then((_) => _persistAllAsync());
    });
  }

  Future<void> _persistAllAsync() async {
    try {
      await _labelsFile().writeAsString(const JsonEncoder.withIndent('  ').convert(Map<String, String>.from(_labels)));
    } catch (_) {}
    try {
      await _hashesFile().writeAsString(const JsonEncoder.withIndent('  ').convert(Map<String, String>.from(_iconHashes)));
    } catch (_) {}
    try {
      await _orientationsFile().writeAsString(const JsonEncoder.withIndent('  ').convert(Map<String, int>.from(_orientations)));
    } catch (_) {}
  }
}
