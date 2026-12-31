import 'dart:convert';
import 'dart:typed_data';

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

    test('tracks display.focus per display and clears on disconnect', () {
      final state = CompanionState();
      state.updateFromMessage({
        'type': 'display.focus',
        'package': 'com.example.chat',
        'display_id': 17,
        'timestamp': 1735689600000,
      });
      state.updateFromMessage({
        'type': 'display.focus',
        'package': 'com.google.android.apps.nexuslauncher',
        'display_id': 0,
        'timestamp': 1735689600001,
      });
      expect(state.displayFocus[17], 'com.example.chat');
      expect(state.displayFocus[0], contains('nexuslauncher'));

      state.updateFromMessage({'type': 'display.focus', 'package': 'com.example.other', 'display_id': 17});
      expect(state.displayFocus[17], 'com.example.other');

      state.setConnected(true);
      state.setConnected(false);
      expect(state.displayFocus, isEmpty);
    });

    test('caches decoded media artwork and parses notification big_text/sub_text', () {
      final state = CompanionState();
      final encoded = base64Encode(Uint8List.fromList([1, 2, 3, 4]));
      state.updateFromMessage({
        'type': 'media.state',
        'package': 'com.spotify.music',
        'title': 'Song',
        'playing': true,
        'artwork_base64': encoded,
      });
      final firstBytes = state.primaryMediaSession!.artworkBytes;
      final secondBytes = state.primaryMediaSession!.artworkBytes;
      expect(firstBytes, isNotNull);
      expect(identical(firstBytes, secondBytes), isTrue);

      state.updateFromMessage({
        'type': 'notification',
        'key': 'k-big',
        'package': 'com.example.chat',
        'id': 9,
        'title': 'Bob',
        'text': 'Short',
        'big_text': 'Full expanded message body',
        'sub_text': 'Work',
      });
      final notif = state.notifications.firstWhere((n) => n.key == 'k-big');
      expect(notif.bigText, 'Full expanded message body');
      expect(notif.subText, 'Work');
    });
  });
}
