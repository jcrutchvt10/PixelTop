import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

class CompanionServer {
  static const defaultPort = 18765;

  CompanionServer({
    this.port = defaultPort,
    required this.onMessage,
    required this.onConnectionChanged,
    this.expectedToken = '',
  });

  final int port;
  final ValueChanged<Map<String, dynamic>> onMessage;
  final ValueChanged<bool> onConnectionChanged;

  /// When non-empty, the companion must present this token in its first frame
  /// (`companion.hello`); otherwise the socket is closed before any command is
  /// accepted. Checking here (not in the controller) means an unauthenticated
  /// peer can never reach the message handler at all.
  final String expectedToken;

  HttpServer? _server;
  WebSocket? _socket;
  bool get isConnected => _socket != null;

  Future<void> start() async {
    if (_server != null) return;
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port, shared: false);
      _server = server;
      server.listen(_handleRequest, onError: (_) {});
    } catch (error) {
      throw CompanionServerException('Companion port $port is unavailable: $error');
    }
  }

  Future<void> stop() async {
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      await socket.close(WebSocketStatus.goingAway);
    }
    final server = _server;
    _server = null;
    await server?.close(force: true);
    onConnectionChanged(false);
  }

  Future<bool> send(Map<String, dynamic> message) async {
    final socket = _socket;
    if (socket == null) return false;
    try {
      socket.add(jsonEncode(message));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..write('WebSocket upgrade required')
        ..close();
      return;
    }

    final socket = await WebSocketTransformer.upgrade(request, compression: CompressionOptions.compressionOff);
    final previous = _socket;
    if (previous != null) {
      await previous.close(WebSocketStatus.goingAway, 'superseded by a newer companion connection');
    }
    _socket = socket;

    // The very first frame must authenticate before the connection is
    // announced, so no command can arrive on an unverified socket.
    var authenticated = expectedToken.isEmpty;
    socket.listen(
      (data) {
        final message = _decode(data);
        if (!authenticated) {
          final isHello = message?['type']?.toString() == 'companion.hello';
          final provided = message?['token']?.toString().trim() ?? '';
          if (!isHello || !_tokensMatch(expectedToken, provided)) {
            socket.close(WebSocketStatus.policyViolation, 'auth required');
            return;
          }
          authenticated = true;
          onConnectionChanged(true);
        }
        if (message != null) onMessage(message);
      },
      onDone: () => _handleClosed(socket),
      onError: (_) => _handleClosed(socket),
      cancelOnError: true,
    );
    if (authenticated) {
      onConnectionChanged(true);
    }
  }

  Map<String, dynamic>? _decode(dynamic data) {
    try {
      final decoded = jsonDecode(data as String);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return decoded.map((key, value) => MapEntry(key.toString(), value));
    } catch (_) {
      // Malformed frames are ignored; the socket stays usable until closed.
    }
    return null;
  }

  /// Constant-time comparison so a local attacker cannot time-probe the token.
  static bool _tokensMatch(String expected, String provided) {
    if (expected.length != provided.length) return false;
    var diff = 0;
    for (var i = 0; i < expected.length; i++) {
      diff |= expected.codeUnitAt(i) ^ provided.codeUnitAt(i);
    }
    return diff == 0;
  }

  void _handleClosed(WebSocket socket) {
    if (!identical(socket, _socket)) return;
    _socket = null;
    onConnectionChanged(false);
  }
}

class CompanionServerException implements Exception {
  CompanionServerException(this.message);

  final String message;

  @override
  String toString() => message;
}
