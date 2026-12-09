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
}
