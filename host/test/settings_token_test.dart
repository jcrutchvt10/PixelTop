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
}
