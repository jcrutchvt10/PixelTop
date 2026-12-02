// Contract test for the host <-> companion wire protocol.
//
// The fixtures under `protocol/fixtures/` are the single source of truth for
// frame shapes. This suite and the companion's `ProtocolContractTest.kt`
// replay the *same* files, so a field renamed on one side fails on that side
// instead of showing up as an empty string in the running app months later.
//
// Run from `host/`: `flutter test`.

import 'dart:convert';
import 'dart:io';

import 'package:androidex_host/src/protocol.dart';
import 'package:flutter_test/flutter_test.dart';

/// The repo root is one level up from the Flutter package.
Directory get _fixturesDir => Directory('../protocol/fixtures');

Map<String, dynamic> _readJson(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

/// Returns a human-readable problem, or null when [value] matches [kind].
///
/// Deliberately duplicated in the Kotlin suite: the two implementations are
/// the point. If one drifts, one of them stops agreeing with the fixtures.
String? checkKind(Object? value, String kind) {
  switch (kind) {
    case 'string':
      return value is String ? null : 'expected string, got ${value.runtimeType}';
    case 'int':
      return value is int ? null : 'expected int, got ${value.runtimeType}';
    case 'number':
      return value is num ? null : 'expected number, got ${value.runtimeType}';
    case 'bool':
      return value is bool ? null : 'expected bool, got ${value.runtimeType}';
    case 'string[]':
      if (value is! List) return 'expected string[], got ${value.runtimeType}';
      for (final element in value) {
        if (element is! String) {
          return 'expected string[], element is ${element.runtimeType}';
        }
      }
      return null;
    case 'object':
      return value is Map ? null : 'expected object, got ${value.runtimeType}';
    case 'object[]':
      if (value is! List) return 'expected object[], got ${value.runtimeType}';
      for (final element in value) {
        if (element is! Map) {
          return 'expected object[], element is ${element.runtimeType}';
        }
      }
      return null;
    default:
      return 'unknown kind "$kind" in the manifest';
  }
}

void main() {
  late Map<String, dynamic> manifest;
  late List<Map<String, dynamic>> messages;
  late int manifestVersion;

  setUpAll(() {
    final manifestFile = File('${_fixturesDir.path}/manifest.json');
    expect(
      manifestFile.existsSync(),
      isTrue,
      reason: 'run this suite from host/; looked in ${manifestFile.absolute.path}',
    );
    manifest = _readJson(manifestFile.path);
    messages = (manifest['messages'] as List).cast<Map<String, dynamic>>();
    manifestVersion = manifest['version'] as int;
  });

  test('manifest version matches the compiled-in protocol version', () {
    expect(manifestVersion, protocolVersion);
    expect(manifest['version'], isA<int>());
  });

  test('manifest declares every fixture file and nothing extra', () {
    final onDisk = _fixturesDir
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .where((name) => name.endsWith('.json') && name != 'manifest.json')
        .toSet();
    final declared = messages.map((m) => m['fixture'] as String).toSet();

    expect(
      declared.difference(onDisk),
      isEmpty,
      reason: 'manifest lists fixtures that do not exist',
    );
    expect(
      onDisk.difference(declared),
      isEmpty,
      reason: 'fixture files that no manifest entry covers',
    );
  });

  test('manifest entries are well formed', () {
    final kinds = (manifest['kinds'] as List).cast<String>().toSet();
    final seenTypes = <String>{};

    for (final entry in messages) {
      final fixture = entry['fixture'] as String;
      expect(
        entry['direction'],
        anyOf('host-to-companion', 'companion-to-host'),
        reason: '$fixture has an unknown direction',
      );
      expect(
        seenTypes.add(entry['type'] as String),
        isTrue,
        reason: 'duplicate manifest entry for ${entry['type']}',
      );

      final required = (entry['required'] as Map).cast<String, dynamic>();
      final optional = (entry['optional'] as Map).cast<String, dynamic>();
      expect(required['type'], 'string', reason: '$fixture must require "type"');
      expect(
        required.keys.toSet().intersection(optional.keys.toSet()),
        isEmpty,
        reason: '$fixture lists a key as both required and optional',
      );

      for (final kind in <String>[...required.values, ...optional.values]) {
        expect(kinds, contains(kind), reason: '$fixture uses unknown kind $kind');
      }
    }
  });

  group('fixtures conform to the manifest', () {
    test('every declared message', () {
      for (final entry in messages) {
        final fixtureName = entry['fixture'] as String;
        final path = '${_fixturesDir.path}/$fixtureName';
        expect(File(path).existsSync(), isTrue, reason: 'missing $fixtureName');

        final frame = _readJson(path);
        final required = (entry['required'] as Map).cast<String, dynamic>();
        final optional = (entry['optional'] as Map).cast<String, dynamic>();

        expect(
          frame['type'],
          entry['type'],
          reason: '$fixtureName has type ${frame['type']}, manifest says ${entry['type']}',
        );

        for (final field in required.entries) {
          expect(
            frame.containsKey(field.key),
            isTrue,
            reason: '$fixtureName is missing required field "${field.key}"',
          );
          expect(
            checkKind(frame[field.key], field.value as String),
            isNull,
            reason: '$fixtureName field "${field.key}": '
                '${checkKind(frame[field.key], field.value as String)}',
          );
        }

        for (final field in optional.entries) {
          if (!frame.containsKey(field.key)) continue;
          expect(
            checkKind(frame[field.key], field.value as String),
            isNull,
            reason: '$fixtureName optional field "${field.key}": '
                '${checkKind(frame[field.key], field.value as String)}',
          );
        }

        final undocumented = frame.keys
            .toSet()
            .difference(required.keys.toSet())
            .difference(optional.keys.toSet());
        expect(
          undocumented,
          isEmpty,
          reason: '$fixtureName carries undocumented fields: $undocumented',
        );

        if (frame.containsKey('version')) {
          expect(
            frame['version'],
            manifestVersion,
            reason: '$fixtureName declares a different protocol version',
          );
        }
      }
    });
  });

  test('host builds exactly the documented host.hello frame', () {
    final fixture = _readJson('${_fixturesDir.path}/host.hello.json');
    expect(hostHelloFrame(), equals(fixture));
    expect(hostHelloFrame()['version'], manifestVersion);
  });

  test('companion capability list is the documented one', () {
    final fixture = _readJson('${_fixturesDir.path}/companion.hello.json');
    expect(
      (fixture['capabilities'] as List).cast<String>(),
      companionCapabilities,
      reason: 'host and companion disagree on advertised capabilities',
    );
  });

  test('ping and pong are a matched pair', () {
    final ping = _readJson('${_fixturesDir.path}/device.ping.json');
    final pong = _readJson('${_fixturesDir.path}/device.pong.json');
    expect(ping['nonce'], pong['nonce']);
  });
}
