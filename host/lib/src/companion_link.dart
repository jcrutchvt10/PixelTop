import 'dart:async';

import 'companion_server.dart';
import 'companion_state.dart';
import 'desktop_settings_service.dart';

class CompanionLink {
  CompanionLink({
    required this.state,
    required this.onMessage,
    required this.onConnectionChanged,
  });

  final CompanionState state;
  final void Function(Map<String, dynamic> message) onMessage;
  final void Function(bool connected) onConnectionChanged;

  CompanionServer? _server;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  int reconnectAttempts = 0;
  DateTime? companionLostAt;
  String reconnectPhase = 'idle';
  String reconnectMessage = '';
  String? error;

  bool get connected => state.connected;
  bool get hasServer => _server != null;

  Future<void> start() async {
    try {
      final server = CompanionServer(
        port: CompanionServer.defaultPort,
        onMessage: onMessage,
        onConnectionChanged: _handleConnectionChanged,
        expectedTokenProvider: () => DesktopSettingsService.instance.companionAuthToken.trim(),
      );
      await server.start();
      _server = server;
      error = null;
    } on CompanionServerException catch (e) {
      error = e.toString();
    } catch (e) {
      error = 'Companion server failed to start: $e';
    }
  }

  Future<void> restart() async {
    _pingTimer?.cancel();
    _reconnectTimer?.cancel();
    final server = _server;
    _server = null;
    await server?.stop();
    await start();
  }

  Future<bool> send(Map<String, dynamic> message) async {
    return _server?.send(message) ?? false;
  }

  void markHello() {
    reconnectPhase = 'idle';
    reconnectMessage = '';
    reconnectAttempts = 0;
    companionLostAt = null;
  }

  void markRejected(String message) {
    reconnectPhase = 'failed';
    reconnectMessage = message;
  }

  void _handleConnectionChanged(bool value) {
    state.setConnected(value);
    if (value) {
      companionLostAt = null;
      reconnectPhase = 'idle';
      reconnectMessage = '';
      reconnectAttempts = 0;
      _reconnectTimer?.cancel();
      _startPing();
    } else {
      companionLostAt ??= DateTime.now();
      _pingTimer?.cancel();
      reconnectPhase = reconnectPhase == 'failed' ? 'failed' : 'reconnect';
    }
    onConnectionChanged(value);
  }

  void scheduleReconnect(Future<void> Function() reconnect) {
    _reconnectTimer?.cancel();
    // Exponential backoff (3s -> 6s -> 12s -> 24s -> 60s cap) so an offline
    // companion does not spam `am start-foreground-service` every minute.
    final delaySecs = (3 * (1 << reconnectAttempts.clamp(0, 4))).clamp(3, 60);
    _reconnectTimer = Timer(Duration(seconds: delaySecs), () {
      if (!state.connected) {
        unawaited(reconnect());
      }
    });
  }

  void _startPing() {
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      send({'type': 'device.ping', 'nonce': DateTime.now().millisecondsSinceEpoch.toString()});
    });
  }

  void dispose() {
    _pingTimer?.cancel();
    _reconnectTimer?.cancel();
    _server?.stop();
  }
}
