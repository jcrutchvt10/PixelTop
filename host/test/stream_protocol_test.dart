import 'dart:convert';

import 'package:androidex_host/src/stream/h264_decoder.dart';
import 'package:androidex_host/src/stream/scrcpy_stream_client.dart';
import 'package:androidex_host/ui/texture_window_content.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseStreamPacketHeader', () {
    test('session packet: size + client-resized flag', () {
      final h = Uint8List.fromList([0x80, 0, 0, 1, 0, 0, 0x03, 0x20, 0, 0, 0x02, 0x58]);
      final info = parseStreamPacketHeader(h);
      expect(info.isSession, isTrue);
      expect(info.width, 800);
      expect(info.height, 600);
      expect(info.clientResized, isTrue);
    });

    test('media packet: config/key flags + size', () {
      final h = Uint8List.fromList([0x60, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0x12, 0x34]);
      final info = parseStreamPacketHeader(h);
      expect(info.isSession, isFalse);
      expect(info.isConfig, isTrue);
      expect(info.isKeyFrame, isTrue);
      expect(info.size, 0x1234);
    });

    test('plain media packet: no flags', () {
      final h = Uint8List.fromList([0x00, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 10]);
      final info = parseStreamPacketHeader(h);
      expect(info.isConfig, isFalse);
      expect(info.isKeyFrame, isFalse);
      expect(info.size, 10);
    });
  });

  group('control serialization', () {
    test('inject keycode layout', () {
      final b = serializeInjectKeycode(action: 0, keycode: 66, metastate: 0x1000);
      expect(b, [0, 0, 0, 0, 0, 66, 0, 0, 0, 0, 0, 0, 0x10, 0x00]);
    });

    test('inject text: u32 length + utf8 payload', () {
      final b = serializeInjectText('hé');
      expect(b[0], ctrlInjectText);
      expect(b.length, 1 + 4 + 3);
      expect(b[4], 3);
      expect(b.sublist(5), [104, 195, 169]);
    });

    test('inject touch layout', () {
      final b = serializeInjectTouch(
        action: 0,
        pointerId: -1,
        x: 10,
        y: 20,
        screenW: 100,
        screenH: 200,
        pressure: 1.0,
      );
      expect(b.length, 32);
      expect(b[0], ctrlInjectTouch);
      expect(b.sublist(2, 10), List.filled(8, 0xFF)); // pointer id -1
      expect(b.sublist(10, 14), [0, 0, 0, 10]); // x
      expect(b.sublist(14, 18), [0, 0, 0, 20]); // y
      expect(b.sublist(18, 20), [0, 100]); // screen w
      expect(b.sublist(20, 22), [0, 200]); // screen h
      expect(b.sublist(22, 24), [0xFF, 0xFF]); // pressure 1.0 -> 0xFFFF
    });

    test('start_app layout: type + 1-byte length + name', () {
      final b = serializeStartApp('&com.example.app');
      expect(b[0], 16);
      expect(b[1], 16);
      expect(utf8.decode(b.sublist(2)), '&com.example.app');
    });

    test('resize display layout', () {
      final b = serializeResizeDisplay(1016, 654);
      expect(b, [ctrlResizeDisplay, 0x03, 0xF8, 0x02, 0x8E]);
    });

    test('scroll layout has fixed 21-byte size', () {
      final b = serializeInjectScroll(x: 1, y: 2, screenW: 3, screenH: 4, hscroll: 0, vscroll: -8);
      expect(b.length, 21);
      expect(b[0], ctrlInjectScroll);
    });
  });

  group('yuv conversion', () {
    test('neutral chroma mid-gray', () {
      final rgba = yuv420ToRgba(
        y: Uint8List.fromList([128, 128, 128, 128]),
        yStride: 2,
        u: Uint8List.fromList([128]),
        uStride: 1,
        v: Uint8List.fromList([128]),
        vStride: 1,
        width: 2,
        height: 2,
      );
      // C=112: (298*112+128)>>8 = 130 for all channels.
      expect(rgba, [130, 130, 130, 255, 130, 130, 130, 255, 130, 130, 130, 255, 130, 130, 130, 255]);
    });

    test('nv12 deinterleave', () {
      final split = deinterleaveNv12(Uint8List.fromList([10, 20, 30, 40]), 4, 4, 2);
      expect(split.u, [10, 30]);
      expect(split.v, [20, 40]);
    });
  });

  group('FramePacer', () {
    test('first push allowed, immediate second blocked, allowed after interval', () {
      final p = FramePacer(minInterval: const Duration(milliseconds: 16));
      final t0 = DateTime(2026, 1, 1, 12);
      expect(p.shouldPush(t0), isTrue);
      p.markPushed(t0);
      expect(p.shouldPush(t0.add(const Duration(milliseconds: 8))), isFalse);
      expect(p.shouldPush(t0.add(const Duration(milliseconds: 16))), isTrue);
    });

    test('force bypasses the interval (size changes)', () {
      final p = FramePacer();
      final t0 = DateTime(2026, 1, 1, 12);
      p.markPushed(t0);
      expect(p.shouldPush(t0, force: true), isTrue);
    });

    test('reset re-allows immediately (session packet / resume)', () {
      final p = FramePacer();
      final t0 = DateTime(2026, 1, 1, 12);
      p.markPushed(t0);
      p.reset();
      expect(p.shouldPush(t0), isTrue);
    });

    test('setMinInterval adapts cadence (60 Hz -> 144 Hz monitor)', () {
      final p = FramePacer(); // default ~16.7ms (60 Hz)
      final t0 = DateTime(2026, 1, 1, 12);
      p.markPushed(t0);
      expect(p.shouldPush(t0.add(const Duration(microseconds: 8000))), isFalse);
      p.setMinInterval(const Duration(microseconds: 6944)); // ~144 Hz
      expect(p.shouldPush(t0.add(const Duration(microseconds: 8000))), isTrue);
    });
  });

  group('printableTextForKey', () {
    test('shifted digit uses composed character, not the unshifted label', () {
      // Regression: Shift+8 typed '8' because keyLabel ('8') was sent as
      // text instead of event.character ('*').
      expect(printableTextForKey(character: '*', keyLabel: '8'), '*');
      expect(printableTextForKey(character: '!', keyLabel: '1'), '!');
      expect(printableTextForKey(character: 'A', keyLabel: 'a'), 'A');
    });

    test('falls back to label when no character composed', () {
      expect(printableTextForKey(character: null, keyLabel: '8'), '8');
      expect(printableTextForKey(character: '', keyLabel: 'x'), 'x');
    });

    test('non-printable / composition returns null, emoji passes as single rune', () {
      expect(printableTextForKey(character: null, keyLabel: 'Shift'), isNull);
      expect(printableTextForKey(character: 'ab', keyLabel: 'a'), isNull);
      expect(printableTextForKey(character: '😀', keyLabel: ''), '😀');
    });
  });

  group('androidKeycodeForLogicalKey', () {
    test('maps alphanumeric, function and shortcut keys', () {
      expect(androidKeycodeForLogicalKey(LogicalKeyboardKey.keyA), 29);
      expect(androidKeycodeForLogicalKey(LogicalKeyboardKey.keyC), 31);
      expect(androidKeycodeForLogicalKey(LogicalKeyboardKey.keyV), 50);
      expect(androidKeycodeForLogicalKey(LogicalKeyboardKey.digit0), 7);
      expect(androidKeycodeForLogicalKey(LogicalKeyboardKey.f1), 131);
    });
  });

  group('ScrollSmoother', () {
    test('drains in <=0.25 steps and empties', () {
      final s = ScrollSmoother();
      s.add(0, -1.0); // one notch
      var steps = 0;
      while (true) {
        final step = s.drainStep();
        if (step == null) break;
        expect(step.v.abs(), lessThanOrEqualTo(0.25));
        expect(step.v, lessThan(0));
        steps++;
      }
      expect(steps, 4);
      expect(s.hasPending, isFalse);
    });

    test('reversal cancels pending glide', () {
      final s = ScrollSmoother();
      s.add(0, -2.0);
      s.drainStep();
      s.add(0, 1.0); // reverse direction
      expect(s.pendingV, 1.0); // pending dropped, new amount only
    });

    test('pending clamped to maxPending', () {
      final s = ScrollSmoother();
      s.add(0, 100);
      expect(s.pendingV, 3.0);
    });

    test('empty drain returns null', () {
      expect(ScrollSmoother().drainStep(), isNull);
    });
  });

  group('StreamStats', () {
    test('snapshot reports counters and average decode time', () {
      final s = StreamStats()
        ..framesDecoded = 4
        ..decodeMicros = 20000
        ..framesPushed = 3
        ..touchCount = 2;
      final snap = s.snapshot();
      expect(snap, contains('decoded=4'));
      expect(snap, contains('pushed=3'));
      expect(snap, contains('avgDecode=5.00ms'));
      expect(snap, contains('touch=2'));
      expect(snap, contains('lastFrame=never'));
      expect(snap, contains('shed=0'));
    });
  });

  group('serializeResetVideo', () {
    test('empty message: type byte only', () {
      expect(serializeResetVideo(), [17]);
    });
  });

  group('clipboard, scan-file & atomic resize+dpi control messages', () {
    test('serializeGetClipboard encodes copyKey (none/copy/cut)', () {
      expect(serializeGetClipboard(copyKey: 0), [8, 0]);
      expect(serializeGetClipboard(copyKey: 1), [8, 1]);
      expect(serializeGetClipboard(copyKey: 2), [8, 2]);
    });

    test('serializeSetClipboard encodes 14-byte header + UTF-8 payload', () {
      final msg = serializeSetClipboard(text: 'Hi', paste: true, sequence: 7);
      expect(msg.length, 16);
      expect(msg[0], 9); // TYPE_SET_CLIPBOARD
      expect(msg[8], 7); // sequence low byte
      expect(msg[9], 1); // paste = true
      expect(msg.sublist(10, 14), [0, 0, 0, 2]); // length = 2
      expect(msg.sublist(14), [0x48, 0x69]); // 'Hi'
    });

    test('serializeScanFile encodes 4-byte length + UTF-8 path', () {
      final msg = serializeScanFile('/sdcard/a.png');
      expect(msg[0], 22);
      expect(msg.length, 1 + 4 + 13);
    });

    test('serializeResizeDisplayWithDpi encodes 7-byte type 23 packet', () {
      final msg = serializeResizeDisplayWithDpi(1920, 1080, 400);
      expect(msg.length, 7);
      expect(msg[0], 23);
      expect((msg[1] << 8) | msg[2], 1920);
      expect((msg[3] << 8) | msg[4], 1080);
      expect((msg[5] << 8) | msg[6], 400);
    });
  });
}
