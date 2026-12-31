import 'package:androidex_host/src/companion_state.dart';
import 'package:androidex_host/src/desktop_settings_service.dart';
import 'package:androidex_host/src/engine_locator.dart';
import 'package:androidex_host/src/scrcpy_manager.dart';
import 'package:androidex_host/src/virtual_display_policy.dart';
import 'package:androidex_host/ui/embedded_window_layer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final engine = EngineInfo(directory: 'test-engine', scrcpyPath: 'test-engine/scrcpy.exe', source: 'test');
  final manager = ScrcpyManager(engine: engine);
  // The settings singleton is not loaded from disk in tests: its fields hold
  // the code defaults, which is the default launch configuration.
  final settings = DesktopSettingsService.instance;

  group('engine launch spec (phone-parallel invariants)', () {
    test('never force-stops the app by default', () {
      final spec = manager.specForApp('SERIAL', 'com.example.app');
      expect(spec.args, isNot(contains('--start-app=+com.example.app')));
      expect(spec.args, contains('--start-app=com.example.app'));
    });

    test('force-stop and multi-instance are opt-in prefixes', () {
      final spec = manager.specForApp('SERIAL', 'com.example.app', forceStop: true, multiInstance: true);
      expect(spec.args, contains('--start-app=+&com.example.app'));
    });

    test('closing a window returns the app to the phone instead of killing it', () {
      final spec = manager.specForApp('SERIAL', 'com.example.app');
      expect(spec.args, contains('--no-vd-destroy-content'));
    });

    test('no phone-wide stay-awake write', () {
      final spec = manager.specForApp('SERIAL', 'com.example.app');
      expect(spec.args, isNot(contains('--stay-awake')));
    });

    test('clipboard autosync off and shortcut mod avoids plain alt', () {
      final spec = manager.specForApp('SERIAL', 'com.example.app');
      expect(spec.args, contains('--no-clipboard-autosync'));
      expect(spec.args, contains('--shortcut-mod=lctrl,lsuper'));
    });

    test('raw SDK key events: shifted punctuation must not depend on SDL text input', () {
      final spec = manager.specForApp('SERIAL', 'com.example.app');
      // Mixed mode forwards digits/punct only via TEXT_INPUT, which never
      // arrives for the embedded SDL child ('*', '!', '@' were dropped).
      expect(spec.args, contains('--keyboard=sdk'));
      expect(spec.args, contains('--raw-key-events'));
      // UHID is a global HID device with no displayId: keystrokes could
      // leak to the phone's foreground app. Never use it here.
      expect(spec.args.join(' '), isNot(contains('uhid')));
    });

    test('scroll-step arg only when engine supports it', () {
      // Default (probe unknown/unsupported): the flag must be absent so
      // older bundled exes never see an unknown option.
      final plain = manager.specForApp('SERIAL', 'p');
      expect(plain.args.join(' '), isNot(contains('--scroll-step')));
      final stepped = manager.specForApp('SERIAL', 'p', scrollStepSupported: true);
      expect(stepped.args, contains('--scroll-step=0.75'));
    });

    test('deferStartApp omits --start-app (host starts app after embed)', () {
      final spec = manager.specForApp('SERIAL', 'com.example.app', deferStartApp: true);
      expect(spec.args.join(' '), isNot(contains('--start-app')));
      final normal = manager.specForApp('SERIAL', 'com.example.app');
      expect(normal.args, contains('--start-app=com.example.app'));
    });

    test('audio arg follows the setting', () {
      settings.audioEnabled = false;
      expect(manager.specForApp('SERIAL', 'p').args, contains('--no-audio'));
      settings.audioEnabled = true;
      final on = manager.specForApp('SERIAL', 'p').args;
      expect(on, contains('--audio-buffer=50'));
      expect(on, isNot(contains('--no-audio')));
      settings.audioEnabled = false;
    });

    test('auto bitrate presets follow display size and hostDpr', () {
      expect(ScrcpyManager.bitrateFor(1024, 640), '8M');
      expect(ScrcpyManager.bitrateFor(1920, 1080), '12M');
      expect(ScrcpyManager.bitrateFor(2560, 1440), '16M');
      expect(ScrcpyManager.bitrateFor(3840, 2160), '24M');

      settings.scrcpyBitrate = 'auto';
      settings.displayWidth = 1024;
      settings.displayHeight = 640;
      expect(manager.specForApp('SERIAL', 'p').args, contains('8M'));
      // On a 200% HiDPI display, 1024x640 logical -> 2048x1280 physical -> 16M
      expect(manager.specForApp('SERIAL', 'p', hostDpr: 2.0).args, contains('16M'));

      settings.scrcpyBitrate = '16M';
      expect(manager.specForApp('SERIAL', 'p').args, contains('16M'));
      settings.scrcpyBitrate = 'auto';
    });

    test('per-app IME/audio overrides beat global settings', () {
      final spec = manager.specForApp(
        'SERIAL',
        'com.example.app',
        imePolicyOverride: 'local',
        audioEnabledOverride: true,
      );
      expect(spec.args, contains('--display-ime-policy=local'));
      expect(spec.args, contains('--audio-buffer=50'));
      expect(spec.args, isNot(contains('--no-audio')));
    });

    test('flex display owns geometry', () {
      final spec = manager.specForApp('SERIAL', 'com.example.app');
      expect(spec.args, contains('--flex-display'));
      expect(spec.args, contains('--render-fit=${settings.scrcpyRenderFit}'));
      expect(spec.args, contains('--max-fps=60'));
    });

    test('density matches phone when configured and allows >320 dpi', () {
      final prev = settings.displayDensity;
      try {
        settings.displayDensity = DesktopSettingsService.densityMatchPhone;
        expect(settings.resolvedDensity(deviceDensity: 480), 480);
        expect(settings.resolvedDensity(), 320);

        settings.displayDensity = 240;
        expect(settings.resolvedDensity(deviceDensity: 480), 240);

        settings.displayDensity = 900;
        expect(settings.resolvedDensity(), 640);

        final spec = manager.specForApp('SERIAL', 'com.example.app', densityOverride: 480);
        expect(spec.args, contains('--new-display=1024x640/480'));
      } finally {
        settings.displayDensity = prev;
      }
    });
  });

  group('desktop mode spec (scrcpy 5.2 --vd-desktop-mode)', () {
    test('uses vd-desktop-mode and never --no-vd-system-decorations', () {
      final spec = manager.specForDesktop('SERIAL');
      expect(spec.args, contains('--vd-desktop-mode'));
      // The engine refuses to start when both are present.
      expect(spec.args, isNot(contains('--no-vd-system-decorations')));
      expect(spec.args.join(' '), contains('--new-display='));
      expect(spec.title, 'AndroidDesktop|desktop');
    });

    test('keeps phone-parallel invariants', () {
      final spec = manager.specForDesktop('SERIAL');
      expect(spec.args, contains('--no-clipboard-autosync'));
      expect(spec.args, isNot(contains('--stay-awake')));
      expect(spec.args, contains('--no-vd-destroy-content'));
      expect(spec.args, contains('--keyboard=sdk'));
      expect(spec.args, contains('--raw-key-events'));
    });

    test('starts at a desktop-scale virtual display', () {
      final spec = manager.specForDesktop('SERIAL');
      final size = RegExp(r'--new-display=(\d+)x(\d+)').firstMatch(spec.args.join(' '))!;
      expect(int.parse(size.group(1)!), greaterThanOrEqualTo(1280));
      expect(int.parse(size.group(2)!), greaterThanOrEqualTo(720));
    });
  });

  group('display id parsing', () {
    test('parses the machine-readable fork line', () {
      expect(VirtualDisplayPolicy.parseDisplayId('ANRDDX display=31'), 31);
    });

    test('parses the upstream log line', () {
      expect(VirtualDisplayPolicy.parseDisplayId('[server] INFO: New display: 760x462/240 (id=7)'), 7);
    });
  });

  group('WindowBounds', () {
    test('copyWith keeps the restore bounds', () {
      const bounds = WindowBounds(x: 10, y: 20, width: 500, height: 400, maximized: false);
      const restore = WindowBounds(x: 1, y: 2, width: 300, height: 200, maximized: false);
      final moved = bounds.copyWith(x: 40, restore: restore);
      expect(moved.restore, same(restore));
      final stillKept = moved.copyWith(y: 99);
      expect(stillKept.restore, same(restore));
    });
  });

  group('CompanionState notification identity', () {
    test('uses the stable key when present and survives id collisions', () {
      final state = CompanionState();
      state.updateFromMessage({
        'type': 'notification',
        'package': 'com.example.app',
        'id': 5,
        'key': 'com.example.app|5|user0|tag',
        'title': 'First',
        'text': '',
        'posted_at': 1,
        'app_label': 'Example',
        'is_ongoing': true,
        'category': 'progress',
      });
      expect(state.notifications.single.dedupeKey, 'com.example.app|5|user0|tag');
      expect(state.notifications.single.isOngoing, isTrue);
      expect(state.notifications.single.appLabel, 'Example');
      expect(state.notifications.single.category, 'progress');

      // Same package+id but a different key is a different notification.
      state.updateFromMessage({
        'type': 'notification',
        'package': 'com.example.app',
        'id': 5,
        'key': 'com.example.app|5|user0|other',
        'title': 'Second',
        'text': '',
        'posted_at': 2,
      });
      expect(state.notificationCount, 2);

      // Removal by key removes only that notification.
      state.updateFromMessage({
        'type': 'notification',
        'package': 'com.example.app',
        'id': 5,
        'key': 'com.example.app|5|user0|other',
        'removed': true,
      });
      expect(state.notificationCount, 1);
      expect(state.notifications.single.title, 'First');
    });

    test('falls back to package:id without a key', () {
      final state = CompanionState();
      state.updateFromMessage({'type': 'notification', 'package': 'p', 'id': 3, 'title': 't', 'text': ''});
      expect(state.notifications.single.dedupeKey, 'p:3');
    });

    test('media position interpolates between reports', () {
      final state = CompanionState();
      state.updateFromMessage({
        'type': 'media.state',
        'package': 'com.spotify.music',
        'title': 'Song',
        'playing': true,
        'position_ms': 10_000,
        'duration_ms': 60_000,
        'speed': 2.0,
      });
      final session = state.primaryMediaSession!;
      expect(session.speed, 2.0);
      expect(session.estimatedPositionMs, greaterThanOrEqualTo(10_000));
    });
  });
}
