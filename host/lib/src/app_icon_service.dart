import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_data_paths.dart';

class AppIconService extends ChangeNotifier {
  AppIconService._();
  static final instance = AppIconService._();

  final _memoryIcons = <String, Uint8List>{};
  final _labels = <String, String>{};
  final _iconHashes = <String, String>{};
  bool _initialized = false;

  Directory _cacheDir() => AppDataPaths.icons();

  File _labelsFile() => AppDataPaths.appLabels();

  File _hashesFile() => AppDataPaths.iconHashes();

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
      final dir = _cacheDir();
      if (await dir.exists()) {
        final list = dir.listSync();
        for (final entity in list) {
          if (entity is File && entity.path.endsWith('.png')) {
            final fileName = entity.uri.pathSegments.last;
            final pkg = fileName.substring(0, fileName.length - 4);
            try {
              _memoryIcons[pkg] = entity.readAsBytesSync();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    notifyListeners();
  }

  Uint8List? getIconBytes(String package) => _memoryIcons[package];

  String? getLabel(String package) => _labels[package];

  List<String> get packagesWithIcons => _memoryIcons.keys.toList(growable: false);

  Map<String, String> get iconHashes => Map.unmodifiable(_iconHashes);

  void saveApp({required String package, String? label, Uint8List? iconBytes}) {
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
      _persistLabels();
      notifyListeners();
    }
  }

  void saveCatalog(List<dynamic> apps) {
    var changed = false;
    for (final item in apps) {
      if (item is! Map) continue;
      final map = item.map((key, value) => MapEntry(key.toString(), value));
      final pkg = map['package']?.toString();
      if (pkg == null || pkg.isEmpty) continue;
      final label = map['label']?.toString();
      if (label != null && label.isNotEmpty && _labels[pkg] != label) {
        _labels[pkg] = label;
        changed = true;
      }
      final iconHash = map['icon_hash']?.toString();
      if (iconHash != null && iconHash.isNotEmpty) {
        _iconHashes[pkg] = iconHash;
        changed = true;
      }
      final base64Icon = map['icon']?.toString();
      if (base64Icon != null && base64Icon.isNotEmpty) {
        try {
          final bytes = base64Decode(base64Icon);
          _memoryIcons[pkg] = bytes;
          changed = true;
          unawaited(_writeIconBytes(pkg, bytes));
        } catch (_) {}
      }
    }
    if (changed) {
      _persistLabels();
      notifyListeners();
    }
  }

  Future<void> _writeIconBytes(String package, Uint8List bytes) async {
    try {
      final file = AppDataPaths.iconFile(package);
      await file.writeAsBytes(bytes, flush: false);
    } catch (_) {}
  }

  void _persistLabels() {
    unawaited(_persistLabelsAsync());
    unawaited(_persistHashesAsync());
  }

  Future<void> _persistLabelsAsync() async {
    try {
      final file = _labelsFile();
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(_labels));
    } catch (_) {}
  }

  Future<void> _persistHashesAsync() async {
    try {
      final file = _hashesFile();
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(_iconHashes));
    } catch (_) {}
  }
}
