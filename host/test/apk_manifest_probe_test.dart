import 'dart:typed_data';

import 'package:androidex_host/src/apk_manifest_probe.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds a minimal binary AndroidManifest.xml (UTF-16 string pool):
/// manifest > application > activity(.MainActivity, screenOrientation)
/// with a MAIN/LAUNCHER intent-filter.
Uint8List buildAxml({required int orientationValue}) {
  const strings = <String>[
    'com.example.app', // 0
    '.MainActivity', // 1
    'name', // 2
    'screenOrientation', // 3
    'android.intent.action.MAIN', // 4
    'android.intent.category.LAUNCHER', // 5
    'manifest', // 6
    'application', // 7
    'activity', // 8
    'intent-filter', // 9
    'action', // 10
    'category', // 11
    'package', // 12
  ];

  void u16(BytesBuilder b, int v) => b.add([v & 0xFF, (v >> 8) & 0xFF]);
  void u32(BytesBuilder b, int v) =>
      b.add([v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF]);

  // String pool chunk.
  final poolData = BytesBuilder();
  final offsets = <int>[];
  for (final s in strings) {
    offsets.add(poolData.length);
    u16(poolData, s.length);
    for (final cu in s.codeUnits) {
      u16(poolData, cu);
    }
    u16(poolData, 0);
  }
  final poolBody = poolData.toBytes();
  final stringsStart = 28 + 4 * strings.length;
  var poolSize = stringsStart + poolBody.length;
  poolSize = (poolSize + 3) & ~3;
  final pool = BytesBuilder();
  u16(pool, 0x0001);
  u16(pool, 28);
  u32(pool, poolSize);
  u32(pool, strings.length);
  u32(pool, 0); // styleCount
  u32(pool, 0); // flags: UTF-16
  u32(pool, stringsStart);
  u32(pool, 0); // stylesStart
  for (final o in offsets) {
    u32(pool, o);
  }
  pool.add(poolBody);
  while (pool.length < poolSize) {
    pool.addByte(0);
  }

  Uint8List startElement(
      int nameIdx, List<({int nameIdx, int raw, int dataType, int data})> attrs) {
    final b = BytesBuilder();
    final size = 36 + 20 * attrs.length;
    u16(b, 0x0102);
    u16(b, 16);
    u32(b, size);
    u32(b, 0); // lineNumber
    u32(b, 0xFFFFFFFF); // comment
    u32(b, 0xFFFFFFFF); // ns
    u32(b, nameIdx);
    u16(b, 20); // attributeStart
    u16(b, 20); // attributeSize
    u16(b, attrs.length);
    u16(b, 0);
    u16(b, 0);
    u16(b, 0);
    for (final a in attrs) {
      u32(b, 0xFFFFFFFF); // ns
      u32(b, a.nameIdx);
      u32(b, a.raw);
      u16(b, 8); // typed value size
      b.add([0, a.dataType]);
      u32(b, a.data);
    }
    return b.toBytes();
  }

  Uint8List endElement(int nameIdx) {
    final b = BytesBuilder();
    u16(b, 0x0103);
    u16(b, 16);
    u32(b, 24);
    u32(b, 0);
    u32(b, 0xFFFFFFFF);
    u32(b, 0xFFFFFFFF);
    u32(b, nameIdx);
    return b.toBytes();
  }

  ({int nameIdx, int raw, int dataType, int data}) stringAttr(int nameIdx, int valueIdx) =>
      (nameIdx: nameIdx, raw: valueIdx, dataType: 0x03, data: valueIdx);

  final chunks = BytesBuilder();
  chunks.add(startElement(6, [stringAttr(12, 0)])); // manifest package=
  chunks.add(startElement(7, const [])); // application
  chunks.add(startElement(8, [
    stringAttr(2, 1), // activity name=.MainActivity
    (nameIdx: 3, raw: 0xFFFFFFFF, dataType: 0x10, data: orientationValue),
  ]));
  chunks.add(startElement(9, const [])); // intent-filter
  chunks.add(startElement(10, [stringAttr(2, 4)])); // action MAIN
  chunks.add(endElement(10));
  chunks.add(startElement(11, [stringAttr(2, 5)])); // category LAUNCHER
  chunks.add(endElement(11));
  chunks.add(endElement(9));
  chunks.add(endElement(8));
  chunks.add(endElement(7));
  chunks.add(endElement(6));

  final out = BytesBuilder();
  final body = chunks.toBytes();
  u32(out, 0x00080003);
  u32(out, 8 + pool.toBytes().length + body.length);
  out.add(pool.toBytes());
  out.add(body);
  return out.toBytes();
}

void main() {
  group('apk manifest orientation probe', () {
    test('portrait-locked launcher activity', () {
      final r = parseBinaryManifestOrientation(buildAxml(orientationValue: 1));
      expect(r.found, isTrue);
      expect(r.portraitLocked, isTrue);
      expect(r.launcherActivity, '.MainActivity');
    });

    test('FULL_USER launcher is not portrait-locked', () {
      final r = parseBinaryManifestOrientation(buildAxml(orientationValue: 13));
      expect(r.found, isTrue);
      expect(r.portraitLocked, isFalse);
    });

    test('landscape launcher is not portrait-locked', () {
      final r = parseBinaryManifestOrientation(buildAxml(orientationValue: 0));
      expect(r.found, isTrue);
      expect(r.portraitLocked, isFalse);
    });

    test('garbage input is not found', () {
      final r = parseBinaryManifestOrientation(Uint8List.fromList([1, 2, 3]));
      expect(r.found, isFalse);
      expect(r.portraitLocked, isFalse);
    });

    test('portrait enum values', () {
      for (final v in [1, 7, 9, 12]) {
        expect(isPortraitOrientationValue(v), isTrue, reason: 'value $v');
      }
      for (final v in [-1, 0, 2, 4, 6, 10, 13, 14]) {
        expect(isPortraitOrientationValue(v), isFalse, reason: 'value $v');
      }
    });
  });
}
