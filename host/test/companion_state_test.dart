import 'package:androidex_host/src/companion_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CompanionState', () {
    test('applies hello, battery, volume, wifi and notifications', () {
      final state = CompanionState();

      state.updateFromMessage({
        'type': 'companion.hello',
        'version': 1,
        'device': 'Pixel 9 Pro XL',
        'android': 35,
        'capabilities': ['notifications', 'media', 'volume', 'state'],
      });
      expect(state.connected, isTrue);
      expect(state.deviceModel, 'Pixel 9 Pro XL');
      expect(state.androidSdk, 35);
      expect(state.capabilities, contains('media'));

      state.updateFromMessage({
        'type': 'battery_small',
        'percentage': 81,
        'charging': true,
        'plugged': 2,
        'battery_saver': false,
        'states': {
          'wifi': true,
          'wifi_name': 'HomeNet',
          'bluetooth': true,
          'mute': false,
        },
      });
      expect(state.batteryPercentage, 81);
      expect(state.batteryCharging, isTrue);
      expect(state.wifi, isTrue);
      expect(state.wifiName, 'HomeNet');

      state.updateFromMessage({
        'type': 'volume_update',
        'streams': [
          {'stream_name': 'music', 'current': 7, 'max': 15, 'available': true},
        ],
      });
      expect(state.volumes['music']?.current, 7);
      expect(state.volumes['music']?.max, 15);

      state.updateFromMessage({
        'type': 'notification',
        'package': 'com.example.mail',
        'id': 12,
        'title': 'Hello',
        'text': 'World',
        'posted_at': 1,
      });
      expect(state.notificationCount, 1);
      expect(state.notifications.first.title, 'Hello');

      state.updateFromMessage({
        'type': 'notification',
        'package': 'com.example.mail',
        'id': 12,
        'removed': true,
      });
      expect(state.notificationCount, 0);
    });

    test('tracks media sessions and removal', () {
      final state = CompanionState();
      state.updateFromMessage({
        'type': 'media.state',
        'package': 'com.spotify.music',
        'title': 'Song',
        'artist': 'Artist',
        'playing': true,
        'position_ms': 1000,
        'duration_ms': 2000,
      });
      expect(state.primaryMediaSession?.label, 'Song');
      expect(state.primaryMediaSession?.playing, isTrue);

      state.updateFromMessage({'type': 'media.remove', 'package': 'com.spotify.music'});
      expect(state.hasMediaSessions, isFalse);
    });
  });
}
