import 'dart:convert';
import 'dart:math';

import 'package:androidex_host/src/app_data_paths.dart';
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

  group('autoDpiForHostDpr', () {
    test('maps Windows DPR 1:1 to Android 160dpi baseline', () {
      expect(autoDpiForHostDpr(1.0), 160);
      expect(autoDpiForHostDpr(1.25), 200);
      expect(autoDpiForHostDpr(1.5), 240);
      expect(autoDpiForHostDpr(2.0), 320);
      expect(autoDpiForHostDpr(2.5), 400);
    });

    test('applies scaleFactor and clamps 120..480', () {
      expect(autoDpiForHostDpr(1.5, scaleFactor: 1.25), 300);
      expect(autoDpiForHostDpr(0.5), 120);
      expect(autoDpiForHostDpr(4.0), 480);
      expect(autoDpiForHostDpr(0), 160);
    });
  });

  group('resolvedCodec', () {
    test('auto selects h265 on Pixel 9 and h264 on unknown/older devices', () {
      final s = DesktopSettingsService.instance;
      final prev = s.videoCodec;
      try {
        s.videoCodec = 'auto';
        expect(s.resolvedCodec(deviceModel: 'Pixel 9 Pro XL'), 'h265');
        expect(s.resolvedCodec(deviceModel: 'Generic Phone'), 'h264');
        s.videoCodec = 'av1';
        expect(s.resolvedCodec(deviceModel: 'Pixel 9 Pro XL'), 'av1');
      } finally {
        s.videoCodec = prev;
      }
    });
  });

  group('DesktopSettingsService & AppDataPaths', () {
    test('unrelated update preserves scrollSpeed in persisted settings', () async {
      final file = AppDataPaths.settings();
      final existed = await file.exists();
      final backup = existed ? await file.readAsString() : null;
      final settings = DesktopSettingsService.instance;
      final prevSpeed = settings.scrollSpeed;
      final prevScale = settings.iconScale;
      try {
        await settings.update(scrollSpeed: 1.5);
        await settings.update(scale: 1.1);
        final decoded = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        expect(decoded['scrollSpeed'], 1.5);
        expect(decoded['iconScale'], 1.1);
      } finally {
        settings.scrollSpeed = prevSpeed;
        settings.iconScale = prevScale;
        if (existed && backup != null) {
          await file.writeAsString(backup);
        } else if (!existed && await file.exists()) {
          await file.delete();
        }
      }
    });

    test('AppDataPaths sanitizes device IDs and package names', () {
      final snap = AppDataPaths.windowingSnapshot('SER:1');
      final dirty = AppDataPaths.windowingDirty('SER:1');
      expect(snap.path, endsWith('windowing-snapshot-SER_1.json'));
      expect(dirty.path, endsWith('windowing-dirty-SER_1.flag'));
      expect(snap.path, isNot(contains('Closure')));

      final icon = AppDataPaths.iconFile('../evil');
      expect(icon.parent.path, equals(AppDataPaths.icons().path));
      expect(icon.uri.pathSegments.last, '.._evil.png');
    });
  });
}
