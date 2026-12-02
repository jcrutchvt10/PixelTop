import 'dart:io';

class EngineInfo {
  const EngineInfo({required this.directory, required this.scrcpyPath, required this.source});
  final String directory;
  final String scrcpyPath;
  final String source;
}

class EngineLocator {
  /// Find the directory containing scrcpy.exe (or scrcpy on POSIX).
  ///
  /// Resolution order:
  ///   1. $ANDROID_DESKTOP_ENGINE, or legacy $ANDROIDDEX_ENGINE
  ///   2. engine/ next to the executable (packaged layout: dist/AndroidDex/engine)
  ///   3. scrcpy-win64/ next to the executable
  ///   4. dist/scrcpy-win64 found by walking up from the executable
  ///   5. dist/scrcpy-win64 relative to the current directory
  ///   6. scrcpy on PATH
  static Future<EngineInfo?> locate() async {
    final env = Platform.environment['ANDROID_DESKTOP_ENGINE'] ?? Platform.environment['ANDROIDDEX_ENGINE'];
    if (env != null && env.isNotEmpty) {
      final fromEnv = await _check(Directory(env));
      if (fromEnv != null) return fromEnv;
    }

    final exeDir = File(Platform.resolvedExecutable).parent;
    for (final relative in ['engine', 'scrcpy-win64']) {
      final beside = await _check(Directory('${exeDir.path}${Platform.pathSeparator}$relative'));
      if (beside != null) return beside;
    }

    var dir = exeDir;
    for (var i = 0; i < 8; i++) {
      final candidate = Directory('${dir.path}${Platform.pathSeparator}dist${Platform.pathSeparator}scrcpy-win64');
      final found = await _check(candidate);
      if (found != null) return found;
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }

    final cwd = Directory.current;
    final fromCwd = await _check(Directory('${cwd.path}${Platform.pathSeparator}dist${Platform.pathSeparator}scrcpy-win64'));
    if (fromCwd != null) return fromCwd;

    final fromPath = await _findOnPath('scrcpy${Platform.isWindows ? '.exe' : ''}');
    if (fromPath != null) {
      return EngineInfo(directory: File(fromPath).parent.path, scrcpyPath: fromPath, source: 'PATH');
    }
    return null;
  }

  /// Files the host requires in the engine directory beyond scrcpy itself.
  /// Returns the missing entries (empty when complete).
  static Future<List<String>> verifyEngineFiles(EngineInfo engine) async {
    final missing = <String>[];
    final names = [
      'scrcpy${Platform.isWindows ? '.exe' : ''}',
      'scrcpy-server',
      if (Platform.isWindows) ...['adb.exe'],
    ];
    for (final name in names) {
      final file = File('${engine.directory}${Platform.pathSeparator}$name');
      if (!await file.exists()) {
        missing.add(name);
      }
    }
    return missing;
  }

  static Future<EngineInfo?> _check(Directory dir) async {
    final scrcpy = File('${dir.path}${Platform.pathSeparator}scrcpy${Platform.isWindows ? '.exe' : ''}');
    if (await scrcpy.exists()) {
      return EngineInfo(directory: dir.path, scrcpyPath: scrcpy.path, source: 'filesystem (${dir.path})');
    }
    return null;
  }

  static Future<String?> _findOnPath(String exe) async {
    final pathVar = Platform.environment['PATH'] ?? '';
    final sep = Platform.isWindows ? ';' : ':';
    for (final dir in pathVar.split(sep)) {
      if (dir.isEmpty) continue;
      final candidate = File('$dir${Platform.pathSeparator}$exe');
      if (await candidate.exists()) return candidate.path;
    }
    return null;
  }
}
