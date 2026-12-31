
import 'package:androidex_host/src/adb_client.dart';
import 'package:androidex_host/src/app_location_tracker.dart';
import 'package:androidex_host/src/session_store.dart';
import 'package:androidex_host/src/stream/quality_controller.dart';
import 'package:androidex_host/src/window_model.dart';
import 'package:flutter_test/flutter_test.dart';

/// Fake shell runner: answers adb shell commands from a map keyed by the
/// command substring. Stands in for a device in unit tests (no Pixel needed).
ShellRunner fakeShell(Map<String, String> answers) {
  return (args, {timeout = const Duration(seconds: 20)}) async {
    final joined = args.join(' ');
    for (final entry in answers.entries) {
      if (joined.contains(entry.key)) {
        return AdbCommandResult(0, entry.value, '');
      }
    }
    return const AdbCommandResult(0, '', '');
  };
}

void main() {
  group('session_store', () {
    test('round-trips valid packages and drops tampered ones', () {
      final raw = encodeSession(['com.a.b', 'bad pkg;rm -rf /', 'com.c.d']);
      final snap = decodeSession(raw);
      expect(snap.packages, ['com.a.b', 'com.c.d']);
    });

    test('malformed json never throws', () {
      expect(decodeSession('{not json').packages, isEmpty);
      expect(decodeSession('').packages, isEmpty);
      expect(decodeSession('[]').packages, isEmpty);
    });

    test('parses per-device map when present', () {
      final snap = decodeSession('{"packages":["com.a"],"byDevice":{"serial1":["com.b","com.c"]}}');
      expect(snap.byDevice['serial1'], ['com.b', 'com.c']);
    });
  });

  group('parseDisplaysForPackage', () {
    test('attributes resumed activities to the current display block', () {
      const dumpsys = '''
Display #0
  mResumedActivity: ActivityRecord{1 com.phone.app/.Main}
Display #3
  mResumedActivity: ActivityRecord{2 com.desktop.app/.Main}
  mFocusedApp: com.desktop.app/.Main
''';
      expect(parseDisplaysForPackage(dumpsys, 'com.desktop.app'), {3});
      expect(parseDisplaysForPackage(dumpsys, 'com.phone.app'), {0});
      expect(parseDisplaysForPackage(dumpsys, 'com.absent'), isEmpty);
    });
  });

  group('AppLocationTracker', () {
    test('prefers companion focus map over dumpsys', () async {
      final tracker = AppLocationTracker(focusMap: () => {0: 'com.x'});
      expect(await tracker.displays('com.x'), {0});
    });

    test('falls back to dumpsys through injected shell runner', () async {
      final adb = AdbClient(runner: fakeShell({'dumpsys activity activities': 'Display #2\n mResumedActivity: com.y/.A\n'}));
      final tracker = AppLocationTracker();
      expect(await tracker.displays('com.y', adbSider: adb, deviceId: 'dev'), {2});
    });
  });

  group('QualityController', () {
    test('steps down on slow decode and floors at 24', () {
      final qc = QualityController(initialFps: 60);
      for (var i = 0; i < 50; i++) {
        qc.sample(20000); // 20 ms decode: slow
      }
      expect(qc.currentFps, 24);
    });

    test('recovers slowly when decode becomes cheap', () {
      final qc = QualityController(initialFps: 24);
      int? next;
      for (var i = 0; i < 30; i++) {
        next = qc.sample(1000) ?? next;
      }
      expect(qc.currentFps, greaterThan(24));
    });
  });

  group('window_model', () {
    test('lifecycle states are exhaustive for the app backends', () {
      expect(WindowLifecycle.values, hasLength(5));
      // isOpen derivation is covered by construction: sealed subclasses set
      // lifecycle on transitions in ScrcpyManager; the enum itself is the
      // contract.
    });
  });
}

