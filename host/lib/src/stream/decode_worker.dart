/// Decode worker isolate for texture-mode windows.
///
/// H.264 decode + YUV->RGBA conversion used to run on the UI isolate:
/// every packet blocked mouse/keyboard event dispatch for tens of ms,
/// which read as severe cursor stutter at 1080p+ encode rates. This
/// isolate owns the [H264Decoder]; the UI isolate only reads packets
/// from the socket, forwards them here (bounded pipeline), and pushes
/// finished RGBA frames to the texture channel.
///
/// Frames return as [TransferableTypedData] (zero-copy move of the
/// RGBA buffer). Replies are strictly ordered (single worker, FIFO
/// inbox) and tagged with a generation: the client bumps the
/// generation on shed/pause/resume to invalidate in-flight replies.
///
/// Shared mode: one isolate hosts one decoder per window (tag). All
/// windows share the same isolate + port so spawn overhead is paid once,
/// and replies are demultiplexed by tag. [DecodeWorker.spawn] returns a
/// per-window façade over the shared hub.
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'h264_decoder.dart';

/// Worker entry point. Runs in the spawned isolate: owns a map of decoders
/// (one per window tag) and answers frame/none messages with per-packet
/// decode timings.
void decodeWorkerEntry(SendPort mainPort) {
  final inbox = ReceivePort();
  mainPort.send(inbox.sendPort);
  final decoders = <String, H264Decoder>{};
  inbox.listen((msg) {
    if (msg is! Map) return;
    final cmd = msg['cmd'];
    final tag = (msg['tag'] as String?) ?? '';
    if (cmd == 'init') {
      try {
        final codec = (msg['codec'] as String?) ?? 'h264';
        decoders[tag] = H264Decoder.load(msg['engineDir'] as String, codec: codec);
        mainPort.send({'type': 'ready', 'tag': tag});
      } catch (e) {
        mainPort.send({'type': 'error', 'error': '$e', 'tag': tag});
      }
      return;
    }
    if (cmd == 'close') {
      decoders.remove(tag)?.close();
      mainPort.send({'type': 'closed', 'tag': tag});
      if (decoders.isEmpty) {
        inbox.close();
        Isolate.exit();
      }
      return;
    }
    final d = decoders[tag];
    if (d == null) return;
    if (cmd == 'flush') {
      d.flush();
      return;
    }
    if (cmd == 'config' || cmd == 'packet') {
      final data = msg['data'] as Uint8List;
      final sw = Stopwatch()..start();
      // YUV planes only: color conversion + scaling happen natively in
      // the runner's texture copy callback (see flutter_window.cpp).
      final frame = cmd == 'config' ? d.sendConfigYuv(data) : d.decodeYuv(data);
      sw.stop();
      final base = {'seq': msg['seq'], 'gen': msg['gen'], 'micros': sw.elapsedMicroseconds, 'tag': tag};
      if (frame == null) {
        mainPort.send({...base, 'type': 'none'});
      } else {
        final msgOut = <String, Object?>{
          ...base,
          'type': 'frame',
          'w': frame.width,
          'h': frame.height,
          'format': frame.format,
          'yStride': frame.yStride,
          'uStride': frame.uStride,
          'vStride': frame.vStride,
          'uvStride': frame.uvStride,
          'y': TransferableTypedData.fromList([frame.y]),
        };
        if (frame.u != null) msgOut['u'] = TransferableTypedData.fromList([frame.u!]);
        if (frame.v != null) msgOut['v'] = TransferableTypedData.fromList([frame.v!]);
        if (frame.uv != null) msgOut['uv'] = TransferableTypedData.fromList([frame.uv!]);
        mainPort.send(msgOut);
      }
    }
  });
}

/// Materializes a transferred RGBA buffer from a worker reply.
Uint8List rgbaFromTransferable(Object? v) =>
    (v as TransferableTypedData).materialize().asUint8List();

/// Process-wide single isolate shared by every texture window.
class _DecodeHub {
  _DecodeHub._();

  static final _DecodeHub instance = _DecodeHub._();

  Isolate? _isolate;
  SendPort? _sendPort;
  ReceivePort? _inbox;
  Future<void>? _starting;
  int _nextTag = 1;
  final _clients = <String, _DecodeClient>{};

  Future<_DecodeClient> acquire(String engineDir, String codec) async {
    // Serialize startup: several windows launching at once must not spawn
    // several isolates.
    final start = _starting ??= _start();
    try {
      await start;
    } finally {
      _starting = null;
    }
    final tag = 'w${_nextTag++}';
    final client = _DecodeClient(tag, _sendPort!);
    _clients[tag] = client;
    _sendPort!.send({'cmd': 'init', 'engineDir': engineDir, 'codec': codec, 'tag': tag});
    await client._ready.future.timeout(const Duration(seconds: 10));
    return client;
  }

  Future<void> _start() async {
    if (_isolate != null) return;
    final port = ReceivePort();
    _inbox = port;
    final sendReady = Completer<SendPort>();
    port.listen((msg) {
      if (msg is SendPort) {
        if (!sendReady.isCompleted) sendReady.complete(msg);
        return;
      }
      if (msg is Map) {
        final tag = msg['tag'] as String? ?? '';
        final client = _clients[tag];
        if (client == null) return;
        if (msg['type'] == 'ready' && !client._ready.isCompleted) {
          client._ready.complete();
        } else if (msg['type'] == 'error' && !client._ready.isCompleted) {
          client._ready.completeError(StateError('decode worker init failed: ${msg['error']}'));
        } else if (msg['type'] == 'closed' && !client._closed.isCompleted) {
          client._closed.complete();
        }
        client._replies.add(msg);
      }
    });
    _isolate = await Isolate.spawn(decodeWorkerEntry, port.sendPort, debugName: 'h264-decode-worker');
    _sendPort = await sendReady.future.timeout(const Duration(seconds: 10));
  }

  Future<void> release(String tag) async {
    _clients.remove(tag);
    _sendPort?.send({'cmd': 'close', 'tag': tag});
    if (_clients.isEmpty) {
      // Last consumer left: tear the isolate down so it does not sit idle.
      _isolate?.kill(priority: Isolate.beforeNextEvent);
      _isolate = null;
      _sendPort = null;
      _inbox?.close();
      _inbox = null;
    }
  }
}

class _DecodeClient {
  _DecodeClient(this.tag, this._sendPort);
  final String tag;
  final SendPort _sendPort;
  final _ready = Completer<void>();
  final _closed = Completer<void>();
  final _replies = StreamController<Map<dynamic, dynamic>>.broadcast();

  void send(Map<String, Object?> msg) => _sendPort.send({...msg, 'tag': tag});
}

/// Main-isolate handle for the decode worker. A façade over the shared hub:
/// each instance has its own tag and reply stream, so N windows = N decoders
/// on one isolate.
class DecodeWorker {
  DecodeWorker._(this._client);

  final _DecodeClient _client;
  bool _closedLocal = false;

  /// Worker replies ('frame' / 'none'), in send order.
  Stream<Map<dynamic, dynamic>> get replies => _client._replies.stream;

  static Future<DecodeWorker> spawn(String engineDir, {String codec = 'h264'}) async {
    final client = await _DecodeHub.instance.acquire(engineDir, codec);
    return DecodeWorker._(client);
  }

  void sendConfig(Uint8List data, {required int seq, required int gen}) {
    _client.send({'cmd': 'config', 'seq': seq, 'gen': gen, 'data': data});
  }

  void sendPacket(Uint8List data, {required int seq, required int gen}) {
    _client.send({'cmd': 'packet', 'seq': seq, 'gen': gen, 'data': data});
  }

  void flush() {
    _client.send({'cmd': 'flush'});
  }

  Future<void> close() async {
    if (_closedLocal) return;
    _closedLocal = true;
    try {
      await _DecodeHub.instance.release(_client.tag);
    } catch (_) {}
    try {
      await _client._replies.close();
    } catch (_) {}
  }
}
