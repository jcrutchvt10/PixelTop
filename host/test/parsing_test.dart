import 'package:androidex_host/src/adb_client.dart';
import 'package:androidex_host/src/virtual_display_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('adb devices parsing', () {
    test('parses attached devices', () {
      const output = '''
List of devices attached
R58M30ABCDE	device
emulator-5554	device
192.168.1.23:5555	offline

''';
      final devices = AdbClient.parseDevices(output);
      expect(devices.map((d) => d.id), ['R58M30ABCDE', 'emulator-5554', '192.168.1.23:5555']);
      expect(devices.map((d) => d.isReady), [true, true, false]);
    });

    test('empty output yields no devices', () {
      expect(AdbClient.parseDevices('List of devices attached\n\n'), isEmpty);
    });
  });

  group('pm list packages parsing', () {
    test('extracts packages and sorts them', () {
      const output = '''
package:com.example.b
package:org.foo.a
package:com.example.a
''';
      expect(AdbClient.parsePackages(output), ['com.example.a', 'com.example.b', 'org.foo.a']);
    });

    test('ignores non-package lines', () {
      const output = 'Error: not found\npackage:com.example.only\n';
      expect(AdbClient.parsePackages(output), ['com.example.only']);
    });
  });

  group('virtual display id parsing', () {
    test('parses scrcpy display id from log lines', () {
      expect(
        VirtualDisplayPolicy.parseDisplayId('New display: 1024x640/160 (id=25)'),
        25,
      );
      expect(
        VirtualDisplayPolicy.parseDisplayId('[server] INFO: New display: 760x462/240 (id=7)'),
        7,
      );
      expect(
        VirtualDisplayPolicy.parseDisplayId('Some other log message'),
        isNull,
      );
    });

    test('portrait-locked orientation detection from pm dump', () {
      expect(
        VirtualDisplayPolicy.isPortraitLockedOrientation(
          'requestedOrientation=SCREEN_ORIENTATION_PORTRAIT',
        ),
        isTrue,
      );
      expect(
        VirtualDisplayPolicy.isPortraitLockedOrientation(
          'requestedOrientation=SCREEN_ORIENTATION_LANDSCAPE',
        ),
        isFalse,
      );
      expect(
        VirtualDisplayPolicy.isPortraitLockedOrientation('no orientation here'),
        isFalse,
      );
      // Scoped: another app's PORTRAIT later in the dump must not leak in.
      const scoped =
          'packageName=com.example.a\nrequestedOrientation=SCREEN_ORIENTATION_FULL_USER\nrequestedOrientation=SCREEN_ORIENTATION_PORTRAIT';
      expect(
        VirtualDisplayPolicy.isPortraitLockedOrientation(scoped, package: 'com.example.a'),
        isFalse,
      );
      const locked =
          'packageName=com.example.b\nrequestedOrientation=SCREEN_ORIENTATION_PORTRAIT';
      expect(
        VirtualDisplayPolicy.isPortraitLockedOrientation(locked, package: 'com.example.b'),
        isTrue,
      );
    });
  });

  group('wm density parsing', () {
    test('parses physical density', () {
      expect(AdbClient.parseDensity('Physical density: 480\n'), 480);
    });

    test('prefers override density when present', () {
      expect(
        AdbClient.parseDensity('Physical density: 480\nOverride density: 320\n'),
        320,
      );
    });

    test('returns null when output lacks density', () {
      expect(AdbClient.parseDensity(''), isNull);
      expect(AdbClient.parseDensity('Error: invalid display'), isNull);
    });
  });
}
