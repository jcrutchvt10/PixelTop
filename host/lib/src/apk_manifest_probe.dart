/// Launcher-activity orientation probe from the APK's binary manifest.
///
/// Why not dumpsys/pm dump: both report the *effective* orientation of a
/// running activity record, which follows the current display (a
/// FULL_USER app on the portrait phone display reports PORTRAIT, on a
/// landscape VD it reports FULL_USER/LANDSCAPE). That made the
/// portrait-VD decision self-confirming. The manifest's
/// `android:screenOrientation` is the static, authoritative value.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Result of probing an APK manifest for the launcher activity.
class ManifestOrientation {
  const ManifestOrientation({
    required this.found,
    required this.portraitLocked,
    this.launcherActivity,
  });

  /// A launcher activity (or sole activity) was identified.
  final bool found;

  /// Its screenOrientation locks to portrait.
  final bool portraitLocked;

  /// Launcher activity name as written in the manifest, if identified.
  final String? launcherActivity;
}

/// ActivityInfo screenOrientation values that lock to portrait:
/// PORTRAIT(1), SENSOR_PORTRAIT(7), REVERSE_PORTRAIT(9), USER_PORTRAIT(12).
bool isPortraitOrientationValue(int v) => v == 1 || v == 7 || v == 9 || v == 12;

/// Extract [name] from an APK (zip) byte stream. Handles stored and
/// raw-deflated entries via the central directory.
Uint8List? extractZipEntry(Uint8List apk, String name) {
  final bd = ByteData.sublistView(apk);
  var eocd = -1;
  final minPos = apk.length > 66000 ? apk.length - 66000 : 0;
  for (var i = apk.length - 22; i >= minPos; i--) {
    if (bd.getUint32(i, Endian.little) == 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) return null;
  final cdSize = bd.getUint32(eocd + 12, Endian.little);
  final cdOffset = bd.getUint32(eocd + 16, Endian.little);
  if (cdOffset + cdSize > apk.length) return null;
  var p = cdOffset;
  final cdEnd = cdOffset + cdSize;
  while (p + 46 <= cdEnd) {
    if (bd.getUint32(p, Endian.little) != 0x02014b50) break;
    final method = bd.getUint16(p + 10, Endian.little);
    final compSize = bd.getUint32(p + 20, Endian.little);
    final nameLen = bd.getUint16(p + 28, Endian.little);
    final extraLen = bd.getUint16(p + 30, Endian.little);
    final commentLen = bd.getUint16(p + 32, Endian.little);
    final localOffset = bd.getUint32(p + 42, Endian.little);
    final entryName =
        utf8.decode(apk.sublist(p + 46, p + 46 + nameLen), allowMalformed: true);
    if (entryName == name) {
      if (localOffset + 30 > apk.length ||
          bd.getUint32(localOffset, Endian.little) != 0x04034b50) {
        return null;
      }
      final lNameLen = bd.getUint16(localOffset + 26, Endian.little);
      final lExtraLen = bd.getUint16(localOffset + 28, Endian.little);
      final dataStart = localOffset + 30 + lNameLen + lExtraLen;
      if (dataStart + compSize > apk.length) return null;
      final comp = apk.sublist(dataStart, dataStart + compSize);
      if (method == 0) return comp;
      if (method == 8) {
        try {
          return Uint8List.fromList(ZLibDecoder(raw: true).convert(comp));
        } catch (_) {
          return null;
        }
      }
      return null;
    }
    p += 46 + nameLen + extraLen + commentLen;
  }
  return null;
}

List<String> _readStringPool(ByteData bd, int chunkStart, int headerSize) {
  final count = bd.getUint32(chunkStart + 8, Endian.little);
  final flags = bd.getUint32(chunkStart + 16, Endian.little);
  final stringsStart = bd.getUint32(chunkStart + 20, Endian.little);
  final isUtf8 = flags & 0x100 != 0;
  final base = chunkStart + stringsStart;
  final offsetsBase = chunkStart + headerSize;
  final out = <String>[];
  for (var i = 0; i < count; i++) {
    final off = bd.getUint32(offsetsBase + 4 * i, Endian.little);
    final pos = base + off;
    if (pos < 0 || pos >= bd.lengthInBytes) {
      out.add('');
      continue;
    }
    if (isUtf8) {
      var p = pos;
      int readLen() {
        final b = bd.getUint8(p++);
        return (b & 0x80) != 0 ? (((b & 0x7F) << 8) | bd.getUint8(p++)) : b;
      }

      readLen(); // char count (unused)
      final byteLen = readLen();
      final end = p + byteLen > bd.lengthInBytes ? bd.lengthInBytes : p + byteLen;
      final bytes = bd.buffer.asUint8List(bd.offsetInBytes + p, end - p);
      out.add(utf8.decode(bytes, allowMalformed: true));
    } else {
      var p = pos;
      var len = bd.getUint16(p, Endian.little);
      p += 2;
      if (len & 0x8000 != 0) {
        len = ((len & 0x7FFF) << 16) | bd.getUint16(p, Endian.little);
        p += 2;
      }
      final units = <int>[];
      for (var k = 0; k < len && p + 1 < bd.lengthInBytes; k++) {
        units.add(bd.getUint16(p, Endian.little));
        p += 2;
      }
      out.add(String.fromCharCodes(units));
    }
  }
  return out;
}

int _orientationFromAttrs(
    Map<String, ({int dataType, int data, int raw})> attrs, String Function(int) str) {
  final at = attrs['screenOrientation'];
  if (at == null) return -999;
  if (at.dataType == 0x10 || at.dataType == 0x11) {
    final v = at.data;
    return v > 0x7FFFFFFF ? v - 0x100000000 : v;
  }
  if (at.dataType == 0x03) {
    const m = <String, int>{
      'unspecified': -1,
      'landscape': 0,
      'portrait': 1,
      'user': 2,
      'behind': 3,
      'sensor': 4,
      'nosensor': 5,
      'sensorlandscape': 6,
      'sensor_landscape': 6,
      'sensorportrait': 7,
      'sensor_portrait': 7,
      'reverselandscape': 8,
      'reverse_landscape': 8,
      'reverseportrait': 9,
      'reverse_portrait': 9,
      'fullsensor': 10,
      'full_sensor': 10,
      'userlandscape': 11,
      'user_landscape': 11,
      'userportrait': 12,
      'user_portrait': 12,
      'fuluser': 13,
      'fulluser': 13,
      'full_user': 13,
      'locked': 14,
    };
    return m[str(at.data).toLowerCase()] ?? -999;
  }
  return -999;
}

bool _sameActivity(String a, String target, String? pkg) {
  String norm(String s) => s.startsWith('.') && pkg != null ? '$pkg$s' : s;
  final na = norm(a);
  final nt = norm(target);
  return na == nt || na.endsWith(nt) || nt.endsWith(na);
}

/// Parse a binary AndroidManifest.xml and report whether the launcher
/// activity locks to portrait.
ManifestOrientation parseBinaryManifestOrientation(Uint8List axml) {
  const notFound = ManifestOrientation(found: false, portraitLocked: false);
  if (axml.length < 8) return notFound;
  final bd = ByteData.sublistView(axml);
  if (bd.getUint32(0, Endian.little) != 0x00080003) return notFound;

  var strings = const <String>[];
  String str(int idx) => (idx >= 0 && idx < strings.length) ? strings[idx] : '';
  String? packageName;
  final activities =
      <({String name, int orientation, bool launcher, String? target})>[];
  String? curName;
  String? curTarget;
  var curOrientation = -999;
  var curLauncher = false;
  var inIntentFilter = false;

  var offset = 8;
  while (offset + 8 <= axml.length) {
    final type = bd.getUint16(offset, Endian.little);
    final headerSize = bd.getUint16(offset + 2, Endian.little);
    final chunkSize = bd.getUint32(offset + 4, Endian.little);
    if (chunkSize < 8 || offset + chunkSize > axml.length) break;
    if (type == 0x0001) {
      strings = _readStringPool(bd, offset, headerSize);
    } else if (type == 0x0102) {
      final elName = str(bd.getUint32(offset + 20, Endian.little));
      final attrStart = bd.getUint16(offset + 24, Endian.little);
      final attrSize = bd.getUint16(offset + 26, Endian.little);
      final attrCount = bd.getUint16(offset + 28, Endian.little);
      final attrs = <String, ({int dataType, int data, int raw})>{};
      final attrBase = offset + 16 + attrStart;
      final stride = attrSize == 0 ? 20 : attrSize;
      for (var i = 0; i < attrCount; i++) {
        final a = attrBase + i * stride;
        if (a + 20 > offset + chunkSize) break;
        final aName = str(bd.getUint32(a + 4, Endian.little));
        attrs[aName] = (
          dataType: bd.getUint8(a + 15),
          data: bd.getUint32(a + 16, Endian.little),
          raw: bd.getUint32(a + 8, Endian.little),
        );
      }
      String attrString(String key) {
        final at = attrs[key];
        if (at == null) return '';
        if (at.raw != 0xFFFFFFFF) return str(at.raw);
        if (at.dataType == 0x03) return str(at.data);
        return '';
      }

      if (elName == 'manifest') packageName = attrString('package');
      if (elName == 'activity' || elName == 'activity-alias') {
        curName = attrString('name');
        curTarget = elName == 'activity-alias' ? attrString('targetActivity') : null;
        curOrientation = _orientationFromAttrs(attrs, str);
        curLauncher = false;
        inIntentFilter = false;
      } else if (elName == 'intent-filter' && curName != null) {
        inIntentFilter = true;
      } else if ((elName == 'action' || elName == 'category') &&
          inIntentFilter &&
          curName != null) {
        final v = attrString('name');
        if (v.contains('action.MAIN') || v.contains('category.LAUNCHER')) {
          curLauncher = true;
        }
      }
    } else if (type == 0x0103) {
      final elName = str(bd.getUint32(offset + 20, Endian.little));
      if (elName == 'intent-filter') inIntentFilter = false;
      if ((elName == 'activity' || elName == 'activity-alias') && curName != null) {
        activities.add((
          name: curName,
          orientation: curOrientation,
          launcher: curLauncher,
          target: curTarget,
        ));
        curName = null;
        curTarget = null;
        curOrientation = -999;
        curLauncher = false;
        inIntentFilter = false;
      }
    }
    offset += chunkSize;
  }

  ({String name, int orientation, bool launcher, String? target})? pick;
  for (final a in activities) {
    if (a.launcher) {
      pick = a;
      break;
    }
  }
  pick ??= activities.length == 1 ? activities.first : null;
  if (pick == null) return notFound;
  var orientation = pick.orientation;
  final target = pick.target;
  if (target != null && orientation == -999) {
    for (final a in activities) {
      if (_sameActivity(a.name, target, packageName)) {
        orientation = a.orientation;
        break;
      }
    }
  }
  return ManifestOrientation(
    found: true,
    portraitLocked: isPortraitOrientationValue(orientation),
    launcherActivity: pick.name,
  );
}

/// Probe an APK's bytes for a portrait-locked launcher activity.
ManifestOrientation parseApkManifestOrientation(Uint8List apkBytes) {
  final axml = extractZipEntry(apkBytes, 'AndroidManifest.xml');
  if (axml == null) {
    return const ManifestOrientation(found: false, portraitLocked: false);
  }
  return parseBinaryManifestOrientation(axml);
}
