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
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'h264_decoder.dart';

/// Worker entry point. Runs in the spawned isolate: owns the decoder
/// and answers frame/none messages with per-packet decode timings.
void decodeWorkerEntry(SendPort mainPort) {
  final inbox = ReceivePort();
  mainPort.send(inbox.sendPort);
  H264Decoder? decoder;
  inbox.listen((msg) {
    if (msg is! Map) return;
    final cmd = msg['cmd'];
    if (cmd == 'init') {
      try {
        decoder = H264Decoder.load(msg['engineDir'] as String);
        mainPort.send({'type': 'ready'});
      } catch (e) {
        mainPort.send({'type': 'error', 'error': '$e'});
      }
      return;
    }
    if (cmd == 'close') {
      decoder?.close();
      inbox.close();
      Isolate.exit();
    }
    final d = decoder;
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
      final base = {'seq': msg['seq'], 'gen': msg['gen'], 'micros': sw.elapsedMicroseconds};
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

/// Main-isolate handle for the decode worker.
class DecodeWorker {
  DecodeWorker._();

  Isolate? _isolate;
  ReceivePort? _inbox;
  SendPort? _sendPort;
  StreamSubscription<dynamic>? _sub;
  final _replies = StreamController<Map<dynamic, dynamic>>.broadcast();

  /// Worker replies ('frame' / 'none'), in send order.
  Stream<Map<dynamic, dynamic>> get replies => _replies.stream;

  static Future<DecodeWorker> spawn(String engineDir) async {
    final worker = DecodeWorker._();
    final port = ReceivePort();
    worker._inbox = port;
    final sendPortReady = Completer<SendPort>();
    final initReady = Completer<void>();
    worker._sub = port.listen((msg) {
      if (msg is SendPort) {
        if (!sendPortReady.isCompleted) sendPortReady.complete(msg);
      } else if (msg is Map) {
        if (msg['type'] == 'ready' && !initReady.isCompleted) {
          initReady.complete();
        } else if (msg['type'] == 'error' && !initReady.isCompleted) {
          initReady.completeError(StateError('decode worker init failed: ${msg['error']}'));
        }
        worker._replies.add(msg);
      }
    });
    worker._isolate = await Isolate.spawn(decodeWorkerEntry, port.sendPort, debugName: 'h264-decode-worker');
    final sendPort = await sendPortReady.future.timeout(const Duration(seconds: 10));
    worker._sendPort = sendPort;
    sendPort.send({'cmd': 'init', 'engineDir': engineDir});
    await initReady.future.timeout(const Duration(seconds: 10));
    return worker;
  }

  void sendConfig(Uint8List data, {required int seq, required int gen}) {
    _sendPort?.send({'cmd': 'config', 'seq': seq, 'gen': gen, 'data': data});
  }

  void sendPacket(Uint8List data, {required int seq, required int gen}) {
    _sendPort?.send({'cmd': 'packet', 'seq': seq, 'gen': gen, 'data': data});
  }

  void flush() {
    _sendPort?.send({'cmd': 'flush'});
  }

  Future<void> close() async {
    try {
      _sendPort?.send({'cmd': 'close'});
    } catch (_) {}
    try {
      await _sub?.cancel();
    } catch (_) {}
    try {
      _inbox?.close();
      await _replies.close();
    } catch (_) {}
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
  }
}
