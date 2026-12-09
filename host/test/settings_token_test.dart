import 'dart:math';

import 'package:androidex_host/src/desktop_settings_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('generateAuthToken: 32 hex chars, deterministic per seed', () {
    final a = generateAuthToken(Random(42));
    final b = generateAuthToken(Random(42));
    expect(a, b);
    expect(a.length, 32);
    expect(a, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(generateAuthToken(Random(43)), isNot(a));
  });

  group('autoFitDensity', () {
    test('targets ~1280 logical px wide', () {
      expect(autoFitDensity(1920), 240);
      expect(autoFitDensity(1280), 160);
      expect(autoFitDensity(1024), 128);
    });

    test('clamps to 120..480', () {
      expect(autoFitDensity(640), 120);
      expect(autoFitDensity(3840), 480);
      expect(autoFitDensity(0), 160);
    });
  });
}
