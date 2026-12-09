import 'dart:io';

import 'package:androidex_host/src/win32_window_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final win = Platform.isWindows;
  test(
    'keyboard bridge status is always reported (never silently absent)',
    () {
      final status = Win32WindowService.keyboardBridgeStatus;
      expect(status, contains('keyboardBridge='));
      // Either installed, explicitly not installed, or unsupported platform —
      // but never an empty string that hides a dead keyboard.
      expect(status, isNotEmpty);
    },
    skip: win ? false : 'Win32 only',
  );

  test(
    'virtual screen rect is sane',
    () {
      final vs = Win32WindowService.virtualScreenRect();
      expect(vs.width, greaterThan(0));
      expect(vs.height, greaterThan(0));
    },
    skip: win ? false : 'Win32 only',
  );

  group('validatePlacementRect', () {
    const monitors = <MonitorWorkArea>[
      (device: 'DISPLAY1', x: 0, y: 0, width: 1920, height: 1040),
      (device: 'DISPLAY2', x: -1920, y: 153, width: 1920, height: 1032),
    ];

    test('saved monitor preferred; fitting rect unchanged', () {
      final r = validatePlacementRect(
        x: -1800, y: 200, width: 1200, height: 800,
        savedDevice: 'DISPLAY2', monitors: monitors,
      );
      expect(r, (x: -1800, y: 200, width: 1200, height: 800));
    });

    test('rect overflowing saved monitor is clamped into it', () {
      final r = validatePlacementRect(
        x: -400, y: 200, width: 1200, height: 800,
        savedDevice: 'DISPLAY2', monitors: monitors,
      );
      // maxX on DISPLAY2 = -1920 + 1920 - 1200 = -1200
      expect(r, (x: -1200, y: 200, width: 1200, height: 800));
    });

    test('unknown device falls back to monitor containing center', () {
      final r = validatePlacementRect(
        x: 100, y: 100, width: 800, height: 600,
        savedDevice: 'DISPLAY9', monitors: monitors,
      );
      expect(r, (x: 100, y: 100, width: 800, height: 600));
    });

    test('no monitors or tiny rect -> null (legacy fallback)', () {
      expect(
        validatePlacementRect(x: 0, y: 0, width: 800, height: 600, savedDevice: '', monitors: const []),
        isNull,
      );
      expect(
        validatePlacementRect(x: 0, y: 0, width: 100, height: 100, savedDevice: 'DISPLAY1', monitors: monitors),
        isNull,
      );
    });
  });
}
