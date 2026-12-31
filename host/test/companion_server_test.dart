import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:androidex_host/src/companion_server.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CompanionServer pre-auth isolation', () {
    test('unauthenticated client does not hijack active companion and times out', () async {
      final messages = <Map<String, dynamic>>[];
      final connEvents = <bool>[];
      final server = CompanionServer(
        port: 0,
        expectedToken: 'secret-token',
        authTimeout: const Duration(milliseconds: 150),
        onMessage: messages.add,
        onConnectionChanged: connEvents.add,
      );
      await server.start();
      final port = server.boundPort!;
      try {
        // 1. Legitimate companion connects and authenticates.
        final goodWs = await WebSocket.connect('ws://127.0.0.1:$port');
        final goodReceived = <String>[];
        goodWs.listen((data) => goodReceived.add(data.toString()));
        goodWs.add(jsonEncode({'type': 'companion.hello', 'token': 'secret-token'}));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(server.isConnected, isTrue);
        expect(connEvents, [true]);

        // 2. Rogue client connects with wrong token: must not drop goodWs.
        final badWs = await WebSocket.connect('ws://127.0.0.1:$port');
        final badDone = Completer<int?>();
        badWs.listen((_) {}, onDone: () => badDone.complete(badWs.closeCode));
        badWs.add(jsonEncode({'type': 'companion.hello', 'token': 'wrong'}));
        final badCode = await badDone.future.timeout(const Duration(seconds: 2));
        expect(badCode, WebSocketStatus.policyViolation);
        expect(server.isConnected, isTrue);

        // Legitimate client still receives host frames.
        expect(await server.send({'type': 'device.ping', 'nonce': '1'}), isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(goodReceived.single, contains('device.ping'));

        // 3. Silent unauthenticated client times out and receives nothing.
        final silentWs = await WebSocket.connect('ws://127.0.0.1:$port');
        final silentReceived = <String>[];
        final silentDone = Completer<int?>();
        silentWs.listen(
          (data) => silentReceived.add(data.toString()),
          onDone: () => silentDone.complete(silentWs.closeCode),
        );
        expect(await server.send({'type': 'device.ping', 'nonce': '2'}), isTrue);
        final silentCode = await silentDone.future.timeout(const Duration(seconds: 2));
        expect(silentCode, WebSocketStatus.policyViolation);
        expect(silentReceived, isEmpty);
        expect(messages, hasLength(1));

        await goodWs.close();
      } finally {
        await server.stop();
      }
    });
  });
}
