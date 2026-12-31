import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:androidex_host/src/companion_state.dart';
import 'package:androidex_host/src/stream/scrcpy_stream_client.dart';

/// Randomised adversarial input for the two parsers that consume untrusted
/// bytes from the wire. These are seeded and deterministic - a failure here
/// is a real bug, not a flaky test.
void main() {
  const knownTypes = [
    'companion.hello', 'companion.permissions', 'companion.disconnected',
    'companion.connected', 'listener.connected', 'listener.disconnected',
    'battery_small', 'battery_update', 'volume_update', 'notification',
    'media.state', 'media.remove', 'display.focus', 'apps.catalog',
    'clipboard.ack', 'device.pong', 'log', 'definitely-not-a-type',
  ];

  Object? randomValue(Random rng, int depth) {
    switch (rng.nextInt(depth > 3 ? 6 : 8)) {
      case 0:
        return rng.nextInt(1 << 31) - (1 << 30);
      case 1:
        return rng.nextDouble() * 1e6;
      case 2:
        return rng.nextBool();
      case 3:
        return 's${rng.nextInt(1000)}';
      case 4:
        return null;
      case 5:
        return 'null'; // the string "null" trips sloppy decoders
      default:
        final len = rng.nextInt(4);
        if (rng.nextBool()) {
          return List.generate(len, (_) => randomValue(rng, depth + 1));
        }
        return {
          for (var i = 0; i < len + 1; i++) 'k$i': randomValue(rng, depth + 1),
        };
    }
  }

  Map<String, dynamic> randomMessage(Random rng, {String? type}) {
    final message = <String, dynamic>{};
    final keys = [
      'type', 'version', 'device', 'android', 'capabilities', 'token',
      'package', 'id', 'key', 'title', 'text', 'posted_at', 'removed',
      'battery', 'states', 'streams', 'message', 'level', 'nonce',
      'display_id', 'position_ms', 'duration_ms', 'speed', 'playing',
      'is_ongoing', 'big_text', 'sub_text', 'app_label', 'category',
      'replyable', 'group', 'current', 'max', 'available', 'stream_name',
      'percentage', 'charging', 'plugged', 'current_ma', 'voltage',
      'temperature', 'health', 'technology', 'plug_type', 'battery_saver',
      'wifi', 'bluetooth', 'mobile_data', 'airplane_mode', 'mute',
      'rotation_lock', 'location', 'apps', 'ok',
    ];
    for (final key in keys) {
      if (rng.nextDouble() < 0.35) message[key] = randomValue(rng, 0);
    }
    if (type != null || rng.nextBool()) {
      message['type'] = type ?? knownTypes[rng.nextInt(knownTypes.length)];
    }
    return message;
  }

  test('CompanionState survives adversarial messages', () {
    final rng = Random(20261229);
    final state = CompanionState();
    for (var i = 0; i < 4000; i++) {
      final message = randomMessage(rng);
      expect(() => state.updateFromMessage(message), returnsNormally,
          reason: 'updateFromMessage threw on: $message');
    }
  });

  test('CompanionState survives adversarial notification payloads', () {
    final rng = Random(1337);
    final state = CompanionState();
    for (var i = 0; i < 2000; i++) {
      final message = randomMessage(rng, type: 'notification');
      expect(() => state.updateFromMessage(message), returnsNormally,
          reason: 'notification handler threw on: $message');
    }
  });

  test('parseStreamPacketHeader never throws except ArgumentError', () {
    final rng = Random(42);
    for (var i = 0; i < 4000; i++) {
      final len = rng.nextInt(64);
      final bytes = Uint8List(len);
      for (var j = 0; j < len; j++) {
        bytes[j] = rng.nextInt(256);
      }
      try {
        parseStreamPacketHeader(bytes);
      } on ArgumentError {
        // Expected for short buffers; everything else is a bug.
      } catch (e) {
        fail('parseStreamPacketHeader threw ${e.runtimeType}: $e for $bytes');
      }
    }
  });
}
