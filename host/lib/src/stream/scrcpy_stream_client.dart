/// In-process scrcpy protocol client (Phase-3 texture windows): talks to
/// scrcpy-server directly over adb-forwarded sockets instead of spawning
/// scrcpy.exe and reparenting its SDL window. Video frames are decoded
/// here and pushed to a Flutter texture; input goes back over the control
/// socket (display-targeted, phone-parallel invariants preserved).
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart' show MethodChannel;

import 'decode_worker.dart';
import 'quality_controller.dart';
import 'h264_decoder.dart';
import 'texture_channel.dart';

// --- Stream packet headers (video socket) ---

({bool isSession, bool isConfig, bool isKeyFrame, int size, int width, int height, bool clientResized})
    parseStreamPacketHeader(Uint8List h) {
  if (h.length < 12) {
    throw ArgumentError('stream header needs 12 bytes, got ${h.length}');
  }
  final b0 = h[0];
  if (b0 & 0x80 != 0) {
    return (
      isSession: true,
      isConfig: false,
      isKeyFrame: false,
      size: 0,
      width: _u32be(h, 4),
      height: _u32be(h, 8),
      clientResized: h[3] & 1 != 0,
    );
  }
  return (
    isSession: false,
    isConfig: b0 & 0x40 != 0,
    isKeyFrame: b0 & 0x20 != 0,
    size: _u32be(h, 8),
    width: 0,
    height: 0,
    clientResized: false,
  );
}

int _u32be(Uint8List b, int off) => (b[off] << 24) | (b[off + 1] << 16) | (b[off + 2] << 8) | b[off + 3];

void _w32be(Uint8List b, int off, int v) {
  b[off] = (v >> 24) & 0xFF;
  b[off + 1] = (v >> 16) & 0xFF;
  b[off + 2] = (v >> 8) & 0xFF;
  b[off + 3] = v & 0xFF;
}

void _w16be(Uint8List b, int off, int v) {
  b[off] = (v >> 8) & 0xFF;
  b[off + 1] = v & 0xFF;
}

// --- Control message serialization (app/src/control_msg.c) ---

const int ctrlInjectKeycode = 0;
const int ctrlInjectText = 1;
const int ctrlInjectTouch = 2;
const int ctrlInjectScroll = 3;
const int ctrlGetClipboard = 8;
const int ctrlSetClipboard = 9;
const int ctrlResizeDisplay = 21;
const int ctrlScanFile = 22;
const int ctrlResizeDisplayDpi = 23;

Uint8List serializeInjectKeycode({required int action, required int keycode, int repeat = 0, int metastate = 0}) {
  final b = Uint8List(14);
  b[0] = ctrlInjectKeycode;
  b[1] = action;
  _w32be(b, 2, keycode);
  _w32be(b, 6, repeat);
  _w32be(b, 10, metastate);
  return b;
}

Uint8List serializeInjectText(String text) {
  var bytes = utf8.encode(text);
  if (bytes.length > 300) {
    // Truncate on a UTF-8 boundary: keep whole code points only.
    var end = 300;
    while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
      end--;
    }
    bytes = bytes.sublist(0, end);
  }
  final b = Uint8List(1 + 4 + bytes.length);
  b[0] = ctrlInjectText;
  _w32be(b, 1, bytes.length);
  b.setRange(5, b.length, bytes);
  return b;
}

void _writePosition(Uint8List b, int off, int x, int y, int screenW, int screenH) {
  _w32be(b, off, x);
  _w32be(b, off + 4, y);
  _w16be(b, off + 8, screenW);
  _w16be(b, off + 10, screenH);
}

Uint8List serializeInjectTouch({
  required int action,
  required int pointerId,
  required int x,
  required int y,
  required int screenW,
  required int screenH,
  required double pressure,
  int actionButton = 0,
  int buttons = 0,
}) {
  final b = Uint8List(32);
  b[0] = ctrlInjectTouch;
  b[1] = action;
  // pointerId as signed i64 (well-known ids are -1/-2/-3 in the C client).
  final idBytes = ByteData(8)..setInt64(0, pointerId, Endian.big);
  b.setRange(2, 10, idBytes.buffer.asUint8List());
  _writePosition(b, 10, x, y, screenW, screenH);
  final p = (pressure.clamp(0.0, 1.0) * 65536).floor();
  _w16be(b, 22, p > 0xFFFF ? 0xFFFF : p);
  _w32be(b, 24, actionButton);
  _w32be(b, 28, buttons);
  return b;
}

Uint8List serializeInjectScroll({
  required int x,
  required int y,
  required int screenW,
  required int screenH,
  required double hscroll,
  required double vscroll,
  int buttons = 0,
}) {
  final b = Uint8List(21);
  b[0] = ctrlInjectScroll;
  _writePosition(b, 1, x, y, screenW, screenH);
  int toFp(double v) {
    final norm = (v / 16).clamp(-1.0, 1.0);
    final i = (norm * 32768).toInt();
    return i.clamp(-32768, 32767) & 0xFFFF;
  }

  _w16be(b, 13, toFp(hscroll));
  _w16be(b, 15, toFp(vscroll));
  _w32be(b, 17, buttons);
  return b;
}

/// START_APP control message: type byte + 1-byte length + name (tiny
/// string). Sent after connecting, exactly like the C client — it is NOT
/// a server startup parameter (passing it as one crashes Options.parse).
Uint8List serializeStartApp(String name) {
  var bytes = utf8.encode(name);
  if (bytes.length > 255) bytes = bytes.sublist(0, 255);
  final b = Uint8List(1 + 1 + bytes.length);
  b[0] = 16; // TYPE_START_APP (ControlMessage.java / client enum both 16)
  b[1] = bytes.length;
  b.setRange(2, b.length, bytes);
  return b;
}

/// RESET_VIDEO is an empty control message (type byte only) — the server
/// resets its encoder and emits a fresh config + IDR (ControlMessageReader
/// `createEmpty` case). Used when resuming a paused stream.
Uint8List serializeResetVideo() => Uint8List.fromList([17]);

Uint8List serializeResizeDisplay(int width, int height) {
  final b = Uint8List(5);
  b[0] = ctrlResizeDisplay;
  _w16be(b, 1, width);
  _w16be(b, 3, height);
  return b;
}

/// GET_CLIPBOARD control message (type 8): copyKey=0 (none), 1 (copy), 2 (cut).
Uint8List serializeGetClipboard({int copyKey = 1}) {
  return Uint8List.fromList([ctrlGetClipboard, copyKey & 0xFF]);
}

/// SET_CLIPBOARD control message (type 9): sets device clipboard to [text]
/// and optionally triggers an immediate paste (`paste: true`) atomically over
/// the control socket (Unicode/emoji/CJK safe, zero Companion dependency).
Uint8List serializeSetClipboard({required String text, bool paste = true, int sequence = 1}) {
  const maxBytes = (1 << 18) - 14;
  var bytes = utf8.encode(text);
  if (bytes.length > maxBytes) {
    var end = maxBytes;
    while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
      end--;
    }
    bytes = bytes.sublist(0, end);
  }
  final b = Uint8List(14 + bytes.length);
  b[0] = ctrlSetClipboard;
  final seqData = ByteData(8)..setUint64(0, sequence, Endian.big);
  b.setRange(1, 9, seqData.buffer.asUint8List());
  b[9] = paste ? 1 : 0;
  _w32be(b, 10, bytes.length);
  b.setRange(14, b.length, bytes);
  return b;
}

/// SCAN_FILE control message (type 22, scrcpy 5.2): triggers Android MediaScanner
/// for a pushed file path so apps see it immediately in media pickers.
Uint8List serializeScanFile(String remotePath) {
  final bytes = utf8.encode(remotePath);
  final b = Uint8List(1 + 4 + bytes.length);
  b[0] = ctrlScanFile;
  _w32be(b, 1, bytes.length);
  b.setRange(5, b.length, bytes);
  return b;
}

/// Atomic resize + density control message (type 23, AndroidDex fork server).
/// Only sent when the server advertises `caps=resize_dpi` in its ANRDDX line.
Uint8List serializeResizeDisplayWithDpi(int width, int height, int density) {
  final b = Uint8List(7);
  b[0] = ctrlResizeDisplayDpi;
  _w16be(b, 1, width);
  _w16be(b, 3, height);
  _w16be(b, 5, density.clamp(120, 640));
  return b;
}

// Android motion/key event actions.
const int kActionDown = 0;
const int kActionUp = 1;
const int kActionMove = 2;
const int kActionHoverMove = 7;

/// Bounded decode pipeline depth (packets sent to the worker ahead of
/// replies). Beyond this the client sheds load via RESET_VIDEO instead
/// of queueing stale frames behind the worker.
// Pipeline depth for the decode worker. Live stats showed shed=106 at
// depth 3 (avg decode only 3.9ms — keyframe bursts + plane-transfer
// latency, not steady-state): every shed costs a RESET_VIDEO freeze.
// Depth 8 absorbs bursts; planes are transferable (zero-copy-ish) so
// the memory cost stays small.
const int kMaxDecodeInFlight = 8;

/// Buffered exact-read wrapper over a socket stream.
class _Conn {
  _Conn(this.socket) {
    _sub = socket.listen(
      (chunk) {
        _chunks.add(chunk);
        _buffered += chunk.length;
        _wake();
      },
      onDone: () {
        _closed = true;
        _wake();
      },
      onError: (_) {
        _closed = true;
        _wake();
      },
    );
  }

  final Socket socket;
  late final StreamSubscription<Uint8List> _sub;
  final ListQueue<Uint8List> _chunks = ListQueue<Uint8List>();
  int _buffered = 0;
  bool _closed = false;
  Completer<void>? _waiter;

  void _wake() {
    final w = _waiter;
    if (w != null && !w.isCompleted) w.complete();
  }

  Future<Uint8List> readExact(int n) async {
    while (_buffered < n) {
      if (_closed) {
        throw StateError('socket closed with $_buffered/$n bytes buffered');
      }
      final c = Completer<void>();
      _waiter = c;
      await c.future;
      _waiter = null;
    }
    final out = BytesBuilder(copy: false);
    var need = n;
    while (need > 0) {
      final chunk = _chunks.first;
      if (chunk.length <= need) {
        out.add(chunk);
        _chunks.removeFirst();
        _buffered -= chunk.length;
        need -= chunk.length;
      } else {
        out.add(Uint8List.sublistView(chunk, 0, need));
        _chunks.removeFirst();
        _chunks.addFirst(Uint8List.sublistView(chunk, need));
        _buffered -= need;
        need = 0;
      }
    }
    return out.takeBytes();
  }

  Future<void> close() async {
    try {
      await _sub.cancel();
    } catch (_) {}
    try {
      socket.destroy();
    } catch (_) {}
  }
}

typedef AdbRunner = Future<String> Function(List<String> args);
typedef FrameCallback = void Function(Uint8List rgba, int width, int height);

/// Rate-limits texture pushes to ~60 Hz. Decoding still happens for every
/// packet (the H264 reference chain must stay intact); only the expensive
/// channel push + GPU upload is throttled, and dropped pushes are counted
/// rather than silently queueing stale frames behind the channel.
class FramePacer {
  FramePacer({this.minInterval = const Duration(microseconds: 16667)});

  Duration minInterval;
  DateTime? _lastPush;

  void setMinInterval(Duration interval) => minInterval = interval;

  bool shouldPush(DateTime now, {bool force = false}) {
    if (force || _lastPush == null) return true;
    return now.difference(_lastPush!) >= minInterval;
  }

  void markPushed(DateTime now) => _lastPush = now;

  void reset() => _lastPush = null;
}

/// Per-stream counters surfaced by diagnostics + the title-bar stats dialog.
/// Kept allocation-free on the hot path (plain ints + two timestamps).
/// Accumulates wheel deltas and drains them as a stream of small scroll
/// events (at most [maxStep] axis units per tick) instead of one
/// full-scale event per notch. Android apps quantize per MotionEvent, so
/// spreading one notch over several events turns a jump into a glide and
/// lets a reverse flick cancel the remainder. Pending amount is clamped
/// so a fast wheel spin cannot queue a long catch-up scroll.
class ScrollSmoother {
  ScrollSmoother({this.maxStep = 0.25, this.maxPending = 3.0});

  final double maxStep;
  final double maxPending;
  double _h = 0;
  double _v = 0;

  double get pendingH => _h;
  double get pendingV => _v;
  bool get hasPending => _h != 0 || _v != 0;

  void add(double h, double v) {
    // Opposing direction drops the pending glide on that axis first.
    if ((_h > 0 && h < 0) || (_h < 0 && h > 0)) _h = 0;
    if ((_v > 0 && v < 0) || (_v < 0 && v > 0)) _v = 0;
    _h = (_h + h).clamp(-maxPending, maxPending);
    _v = (_v + v).clamp(-maxPending, maxPending);
  }

  ({double h, double v})? drainStep() {
    if (!hasPending) return null;
    final h = _h.clamp(-maxStep, maxStep);
    final v = _v.clamp(-maxStep, maxStep);
    _h -= h;
    _v -= v;
    if (_h.abs() < 0.001) _h = 0;
    if (_v.abs() < 0.001) _v = 0;
    return (h: h, v: v);
  }

  void reset() {
    _h = 0;
    _v = 0;
  }
}

class StreamStats {
  int sessions = 0;
  int configPackets = 0;
  int packetsReceived = 0;
  int framesDecoded = 0;
  int framesPushed = 0;
  int framesPacerDropped = 0;
  int framesSkippedPaused = 0;
  int framesShed = 0;
  int decodeMicros = 0;
  int pauseCount = 0;
  int targetFps = 60;
  int maxFps = 60;
  int touchCount = 0;
  int scrollCount = 0;
  int keyCount = 0;
  int textCount = 0;
  DateTime? lastFrameAt;
  DateTime? lastInputAt;

  double get avgDecodeMs => framesDecoded == 0 ? 0 : decodeMicros / framesDecoded / 1000;

  String snapshot() {
    String fmt(DateTime? t) => t == null ? 'never' : t.toIso8601String();
    return 'stream stats:\n'
        '  sessions=$sessions config=$configPackets packets=$packetsReceived\n'
        '  decoded=$framesDecoded pushed=$framesPushed pacerDropped=$framesPacerDropped skippedPaused=$framesSkippedPaused shed=$framesShed\n'
        '  avgDecode=${avgDecodeMs.toStringAsFixed(2)}ms pauses=$pauseCount fps target=$targetFps encodeCap=$maxFps\n'
        '  input touch=$touchCount scroll=$scrollCount keys=$keyCount text=$textCount\n'
        '  lastFrame=${fmt(lastFrameAt)} lastInput=${fmt(lastInputAt)}';
  }
}

class ScrcpyStreamClient {
  ScrcpyStreamClient._({
    required this.serverProcess,
    required this.scid,
    required this.forwardPort,
    required this.deviceId,
    required this._video,
    this._audio,
    this._audioStreamId,
    required this._control,
    this._decoder,
    this._worker,
    this.gpuZeroCopy = false,
    required this._runAdb,
    required this.textureId,
    required this.maxFps,
    this.onFrame,
    this.onSizeChanged,
    this.onLog,
    this.onDisconnected,
  });

  /// The `adb shell … app_process` process running the server on device.
  final Process serverProcess;
  final int scid;
  final int forwardPort;
  final String deviceId;

  /// Flutter texture this client's frames are pushed to (created eagerly
  /// by the manager before start, so the layer can build immediately).
  final int textureId;

  /// Encoder cap chosen at launch from the host monitor's refresh rate.
  final int maxFps;

  String? _pendingStartAppValue;
  Timer? _startAppFallback;

  static const MethodChannel _audioChannel = MethodChannel('androidex/audio');

  final _Conn _video;
  final _Conn? _audio;
  final int? _audioStreamId;
  final Socket _control;
  bool _audioMuted = false;
  bool get audioEnabled => _audio != null;
  bool get audioMuted => _audioMuted;

  void setAudioMuted(bool muted) {
    _audioMuted = muted;
    final id = _audioStreamId;
    if (id != null) {
      unawaited(_audioChannel.invokeMethod<void>('setMuted', {'id': id, 'muted': muted}).catchError((_) {}));
    }
  }
  final H264Decoder? _decoder;
  final DecodeWorker? _worker;
  /// True when packets feed the native C++ D3D11VA -> DXGI shared-handle GPU
  /// texture directly with zero CPU YUV/RGBA frame copies.
  final bool gpuZeroCopy;
  final AdbRunner _runAdb;

  FrameCallback? onFrame;
  void Function(int width, int height)? onSizeChanged;
  void Function(String line)? onLog;
  void Function()? onDisconnected;

  int frameWidth = 0;
  int frameHeight = 0;

  /// Notifies listeners (texture widget aspect) when the frame size changes
  /// (session packet / resize echo).
  final ValueNotifier<Size> frameSize = ValueNotifier(Size.zero);
  final StreamStats stats = StreamStats();
  final QualityController _quality = QualityController();
  final FramePacer _pacer = FramePacer();
  bool _paused = false;
  bool get paused => _paused;
  int _lastPushedWidth = 0;
  int _lastPushedHeight = 0;
  String deviceName = '';
  bool _disposed = false;
  bool _disconnectNotified = false;

  // Worker pipeline state. _gen invalidates in-flight replies on
  // shed/pause-resume/session restart; _shedding drops packets until
  // the post-RESET_VIDEO config packet resyncs the decoder.
  int _gen = 0;
  int _seq = 0;
  int _inFlight = 0;
  bool _shedding = false;
  StreamSubscription<Map<dynamic, dynamic>>? _workerSub;

  static final Map<String, String> _pushedServerSignature = {};
  static String? _cachedServerVersion;

  static Future<String> _detectServerVersion(String engineDir) async {
    final cached = _cachedServerVersion;
    if (cached != null) return cached;
    try {
      final scrcpyExe = '$engineDir${Platform.pathSeparator}scrcpy${Platform.isWindows ? '.exe' : ''}';
      if (await File(scrcpyExe).exists()) {
        final res = await Process.run(scrcpyExe, ['--version']).timeout(const Duration(seconds: 3));
        // scrcpy 5.x prints "scrcpy 5.2" (two components); older builds
        // printed "scrcpy 5.0.1". Match either.
        final m = RegExp(r'scrcpy\s+([0-9]+(?:\.[0-9]+){1,2})').firstMatch(res.stdout.toString());
        if (m != null) {
          _cachedServerVersion = m.group(1)!;
          return _cachedServerVersion!;
        }
      }
    } catch (_) {}
    return '5.2';
  }

  /// Start scrcpy-server on the device and connect video+control sockets.
  /// [runAdb] executes adb argument lists (controller-owned AdbClient
  /// plumbing is intentionally not reused: this needs `push`/`forward`
  /// and a long-lived shell process).
  static Future<ScrcpyStreamClient> start({
    required String adbExe,
    required AdbRunner runAdb,
    required String deviceId,
    required String engineDir,
    required int textureId,
    bool gpuZeroCopy = false,
    String? startAppValue,
    bool deferStartApp = false,
    bool vdDesktopMode = false,
    bool audioEnabled = false,
    required int displayWidth,
    required int displayHeight,
    required int density,
    required String bitrate,
    required int maxFps,
    required String imePolicy,
    String videoCodec = 'h264',
    FrameCallback? onFrame,
    void Function(int width, int height)? onSizeChanged,
    void Function(String line)? onLog,
    void Function()? onDisconnected,
  }) async {
    void note(String message) => onLog?.call('texture: $message');
    final random = math.Random.secure();
    final scid = random.nextInt(0x7FFFFFFF);
    final scidHex = scid.toRadixString(16).padLeft(8, '0');
    // Reverse tunnel (upstream default): WE listen, the device connects
    // when its server is ready — no connect-before-listen race, and no
    // dummy byte on the video socket.
    final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = listener.port;
    note('listening 127.0.0.1:$port scid=$scidHex');

    // Push the server jar when missing or modified since last push on this device.
    note('engineDir=$engineDir');
    final jar = '$engineDir${Platform.pathSeparator}scrcpy-server';
    String? jarSig;
    try {
      final st = await File(jar).stat();
      jarSig = '${st.size}:${st.modified.millisecondsSinceEpoch}';
    } catch (_) {}
    var needPush = true;
    if (jarSig != null && _pushedServerSignature[deviceId] == jarSig) {
      try {
        // Use `ls -l` (no shell `[` brackets that break Windows argument quoting).
        final out = await runAdb(['-s', deviceId, 'shell', 'ls', '-l', '/data/local/tmp/scrcpy-server.jar']);
        if (out.contains('/data/local/tmp/scrcpy-server.jar')) {
          needPush = false;
        }
      } catch (_) {
        _pushedServerSignature.remove(deviceId);
      }
    }
    if (needPush) {
      await runAdb(['-s', deviceId, 'push', jar, '/data/local/tmp/scrcpy-server.jar']);
      if (jarSig != null) _pushedServerSignature[deviceId] = jarSig;
      note('server jar pushed');
    } else {
      note('server jar cached on device');
    }
    // adb reverse argument order: <remote> <local> — device-side abstract
    // socket first, host TCP port second (getting this backwards silently
    // registers a useless forwarding and the server gets Connection refused).
    await runAdb(['-s', deviceId, 'reverse', 'localabstract:scrcpy_$scidHex', 'tcp:$port']);
    note('adb reverse registered');

    final serverVersion = await _detectServerVersion(engineDir);
    note('server version: $serverVersion');
    final params = <String>[
      'scid=$scidHex',
      'log_level=info',
      'video_bit_rate=${_bitrateToBps(bitrate)}',
      if (audioEnabled) ...[
        'audio=true',
        'audio_codec=raw',
      ] else
        'audio=false',
      'video_codec=$videoCodec',
      'max_fps=$maxFps',
      'clipboard_autosync=false',
      'new_display=${displayWidth}x$displayHeight/$density',
      'flex_display=true',
      'display_ime_policy=$imePolicy',
      'vd_destroy_content=false',
      if (vdDesktopMode) ...[
        'vd_desktop_mode=true',
        'vd_system_decorations=true',
      ] else
        'vd_system_decorations=false',
      // NOTE: no start_app param — the server Options parser rejects
      // unknown keys and dies. The app is launched via the START_APP
      // control message after connecting (see serializeStartApp).
    ];
    final shellCmd =
        'CLASSPATH=/data/local/tmp/scrcpy-server.jar app_process / com.genymobile.scrcpy.Server $serverVersion ${params.join(' ')}';

    note('spawning server: $shellCmd');
    // When elevated priority is available (root / su), give scrcpy-server
    // nice -n -10 priority to prevent frame drops under CPU load or screen off.
    final execCmd = 'exec nice -n -10 $shellCmd 2>/dev/null || exec $shellCmd';
    final proc = await Process.start(adbExe, ['-s', deviceId, 'shell', execCmd]);
    note('server spawned pid=${proc.pid}');
    const utf8Decoder = Utf8Decoder(allowMalformed: true);
    void forwardLog(String text) {
      for (final line in const LineSplitter().convert(text)) {
        onLog?.call(line);
      }
    }

    proc.stdout.transform(utf8Decoder).listen(forwardLog, onError: (_) {});
    proc.stderr.transform(utf8Decoder).listen(forwardLog, onError: (_) {});

    // Load the decoder first: fail fast before touching the device.
    // Prefer the decode worker isolate (decode+convert off the UI
    // isolate — main-isolate conversion stuttered the mouse at 1080p);
    // fall back to in-process decode if the isolate cannot spawn.
    H264Decoder? decoder;
    DecodeWorker? worker;
    if (!gpuZeroCopy) {
      try {
        worker = await DecodeWorker.spawn(engineDir, codec: videoCodec);
      } catch (_) {
        decoder = H264Decoder.load(engineDir, codec: videoCodec);
      }
    }
    _Conn videoConn;
    _Conn? audioConn;
    int? audioStreamId;
    Socket controlSocket;
    try {
      final acceptIter = StreamIterator<Socket>(listener);
      Future<Socket> acceptNext(String what) async {
        try {
          final has = await acceptIter.moveNext().timeout(const Duration(seconds: 20));
          if (!has) throw StateError('listener closed waiting for $what');
          return acceptIter.current;
        } catch (e) {
          throw StateError('timed out waiting for server $what connection: $e');
        }
      }

      final videoSocket = await acceptNext('video');
      note('video socket accepted from ${videoSocket.remoteAddress.address}:${videoSocket.remotePort}');
      videoConn = _Conn(videoSocket);
      // Reverse tunnel: no dummy byte — stream starts with the 64-byte
      // device-name field on the video socket.
      final nameBytes = await videoConn.readExact(64);
      final deviceName = utf8.decode(nameBytes.where((b) => b != 0).toList(), allowMalformed: true);
      if (audioEnabled) {
        final audioSocket = await acceptNext('audio');
        note('audio socket accepted');
        audioConn = _Conn(audioSocket);
        try {
          final created = await _audioChannel.invokeMethod<int>('create');
          audioStreamId = created;
        } catch (e) {
          note('audio output unavailable ($e); draining audio silently');
        }
      }
      controlSocket = await acceptNext('control');
      note('control socket accepted');
      await listener.close();
      final client = ScrcpyStreamClient._(
        serverProcess: proc,
        scid: scid,
        forwardPort: port,
        deviceId: deviceId,
        video: videoConn,
        audio: audioConn,
        audioStreamId: audioStreamId,
        control: controlSocket,
        decoder: decoder,
        worker: worker,
        gpuZeroCopy: gpuZeroCopy,
        runAdb: runAdb,
        textureId: textureId,
        maxFps: maxFps,
        onFrame: onFrame,
        onSizeChanged: onSizeChanged,
        onLog: onLog,
        onDisconnected: onDisconnected,
      );
      client.deviceName = deviceName;
      client.stats.maxFps = maxFps;
      client._attachWorker();
      if (startAppValue != null && startAppValue.isNotEmpty) {
        if (deferStartApp) {
          // The VD was just created at a provisional size; the window layer
          // flushes START_APP after the first bounds commit resizes the VD
          // to the actual card size. Starting earlier makes apps that cache
          // their initial surface/metrics (e.g. React Native) render forever
          // stretched into the resized display. Backstop flush in case the
          // layer never commits.
          client._pendingStartAppValue = startAppValue;
          client._startAppFallback = Timer(const Duration(milliseconds: 1500), client.flushStartApp);
        } else {
          client._send(serializeStartApp(startAppValue));
        }
      }
      unawaited(client._videoLoop());
      if (audioConn != null) {
        unawaited(client._audioLoop());
      }
      unawaited(client._controlDrain());
      return client;
    } catch (e) {
      _pushedServerSignature.remove(deviceId);
      try {
        decoder?.close();
      } catch (_) {}
      try {
        await worker?.close();
      } catch (_) {}
      try {
        await listener.close();
      } catch (_) {}
      try {
        proc.kill();
      } catch (_) {}
      try {
        await runAdb(['-s', deviceId, 'reverse', '--remove', 'localabstract:scrcpy_$scidHex']);
      } catch (_) {}
      rethrow;
    }
  }

  static int _bitrateToBps(String bitrate) {
    final b = bitrate.trim();
    if (b.endsWith('M')) {
      return ((double.tryParse(b.substring(0, b.length - 1)) ?? 8) * 1000000).round();
    }
    return int.tryParse(b) ?? 8000000;
  }

  void _attachWorker() {
    final worker = _worker;
    if (worker == null) return;
    _workerSub = worker.replies.listen(_onWorkerReply);
  }

  void _onWorkerReply(Map<dynamic, dynamic> msg) {
    if (_disposed) return;
    if ((msg['gen'] as int? ?? -1) != _gen) return; // stale generation
    _inFlight = math.max(0, _inFlight - 1);
    final micros = msg['micros'] as int? ?? 0;
    stats.decodeMicros += micros;
    if (micros > 0) {
      final nextFps = _quality.sample(micros);
      if (nextFps != null && nextFps < stats.targetFps) {
        setTargetFps(nextFps);
      }
    }
    if (msg['type'] != 'frame') return;
    if (_paused) {
      stats.framesSkippedPaused++;
      return;
    }
    // Worker frames are YUV planes; conversion happens natively in the
    // runner (fused with texture scaling), not in Dart.
    final uT = msg['u'];
    final vT = msg['v'];
    final uvT = msg['uv'];
    _handleDecodedYuv(
      width: msg['w'] as int,
      height: msg['h'] as int,
      format: msg['format'] as int,
      y: rgbaFromTransferable(msg['y']),
      yStride: msg['yStride'] as int,
      u: uT == null ? null : rgbaFromTransferable(uT),
      uStride: (msg['uStride'] as int?) ?? 0,
      v: vT == null ? null : rgbaFromTransferable(vT),
      vStride: (msg['vStride'] as int?) ?? 0,
      uv: uvT == null ? null : rgbaFromTransferable(uvT),
      uvStride: (msg['uvStride'] as int?) ?? 0,
    );
  }

  void _handleDecodedFrame(Uint8List rgba, int width, int height) {
    stats.framesDecoded++;
    final now = DateTime.now();
    stats.lastFrameAt = now;
    frameWidth = width;
    frameHeight = height;
    if (frameSize.value.width != width.toDouble() || frameSize.value.height != height.toDouble()) {
      frameSize.value = Size(width.toDouble(), height.toDouble());
    }
    final sizeChanged = width != _lastPushedWidth || height != _lastPushedHeight;
    if (_pacer.shouldPush(now, force: sizeChanged)) {
      _pacer.markPushed(now);
      _lastPushedWidth = width;
      _lastPushedHeight = height;
      stats.framesPushed++;
      unawaited(TextureChannel.pushFrame(textureId, rgba, width, height).catchError((_) {}));
      onFrame?.call(rgba, width, height);
    } else {
      stats.framesPacerDropped++;
    }
  }

  void _handleDecodedYuv({
    required int width,
    required int height,
    required int format,
    required Uint8List y,
    required int yStride,
    Uint8List? u,
    int uStride = 0,
    Uint8List? v,
    int vStride = 0,
    Uint8List? uv,
    int uvStride = 0,
  }) {
    stats.framesDecoded++;
    final now = DateTime.now();
    stats.lastFrameAt = now;
    frameWidth = width;
    frameHeight = height;
    if (frameSize.value.width != width.toDouble() || frameSize.value.height != height.toDouble()) {
      frameSize.value = Size(width.toDouble(), height.toDouble());
    }
    final sizeChanged = width != _lastPushedWidth || height != _lastPushedHeight;
    if (_pacer.shouldPush(now, force: sizeChanged)) {
      _pacer.markPushed(now);
      _lastPushedWidth = width;
      _lastPushedHeight = height;
      stats.framesPushed++;
      unawaited(
        TextureChannel.pushFrameYuv(
          textureId,
          width: width,
          height: height,
          format: format,
          y: y,
          yStride: yStride,
          u: u,
          uStride: uStride,
          v: v,
          vStride: vStride,
          uv: uv,
          uvStride: uvStride,
        ).catchError((_) {}),
      );
    } else {
      stats.framesPacerDropped++;
    }
  }

  Future<void> _videoLoop() async {
    try {
      await _video.readExact(4); // codec id ('h264')
      while (!_disposed) {
        final header = await _video.readExact(12);
        final info = parseStreamPacketHeader(header);
        if (info.isSession) {
          stats.sessions++;
          _gen++;
          _inFlight = 0;
          _shedding = false;
          _worker?.flush();
          _pacer.reset();
          frameWidth = info.width;
          frameHeight = info.height;
          if (info.width == _lastResizeW && info.height == _lastResizeH) {
            _cancelResendTimers();
          }
          frameSize.value = Size(info.width.toDouble(), info.height.toDouble());
          onSizeChanged?.call(info.width, info.height);
          // clientResized: the encoder just applied a client resize; the
          // next packets belong to a stale geometry until the new config
          // packet arrives. Drop until the config resyncs (same shed path).
          if (info.clientResized) {
            if (gpuZeroCopy) {
              unawaited(TextureChannel.flushGpu(textureId).catchError((_) {}));
            }
            _shedding = true;
            stats.framesShed++;
          }
          continue;
        }
        final payload = await _video.readExact(info.size);
        stats.packetsReceived++;
        if (info.isConfig) stats.configPackets++;
        if (_paused) {
          // Drain without decoding: the socket must keep flowing or the
          // device encoder back-pressures. Resume sends RESET_VIDEO so the
          // decoder resyncs from a fresh IDR (see setPaused).
          stats.framesSkippedPaused++;
          continue;
        }
        if (gpuZeroCopy) {
          if (info.isConfig) _shedding = false;
          if (_shedding) {
            stats.framesShed++;
            continue;
          }
          final ok = await TextureChannel.pushPacket(textureId, payload, isConfig: info.isConfig);
          if (!ok) {
            _shedding = true;
            _send(serializeResetVideo());
            unawaited(TextureChannel.flushGpu(textureId).catchError((_) {}));
            stats.framesShed++;
            continue;
          }
          stats.framesDecoded++;
          stats.framesPushed++;
          stats.lastFrameAt = DateTime.now();
          continue;
        }
        if (_worker != null) {
          // A config packet ends a shed: fresh SPS/PPS + IDR resyncs.
          if (info.isConfig) _shedding = false;
          if (_shedding) {
            stats.framesShed++;
            _quality.sample(0, framesShedThisTick: 1);
            continue;
          }
          if (_inFlight >= kMaxDecodeInFlight) {
            // Worker is behind: shed load. RESET_VIDEO restarts the
            // encoder at a fresh IDR; packets drop until its config
            // packet arrives. Stale in-flight replies die by generation.
            _gen++;
            _inFlight = 0;
            _shedding = true;
            _send(serializeResetVideo());
            _worker.flush();
            stats.framesShed++;
            continue;
          }
          _inFlight++;
          if (info.isConfig) {
            _worker.sendConfig(payload, seq: _seq++, gen: _gen);
          } else {
            _worker.sendPacket(payload, seq: _seq++, gen: _gen);
          }
          continue;
        }
        final dec = _decoder!;
        final sw = Stopwatch()..start();
        final frame = info.isConfig ? dec.sendConfig(payload) : dec.decode(payload);
        sw.stop();
        stats.decodeMicros += sw.elapsedMicroseconds;
        if (frame != null) {
          _handleDecodedFrame(frame.rgba, frame.width, frame.height);
        }
      }
    } catch (_) {
      // Closed/disposed or socket error.
    } finally {
      if (!_disposed && !_disconnectNotified) {
        _disconnectNotified = true;
        onDisconnected?.call();
      }
    }
  }

  Completer<String?>? _clipboardCompleter;

  /// Drains raw PCM S16LE 48kHz stereo packets from scrcpy's audio socket and
  /// forwards them to the native Win32 waveOut player on `androidex/audio`.
  Future<void> _audioLoop() async {
    final audio = _audio;
    if (audio == null) return;
    try {
      final codecBytes = await audio.readExact(4); // 'raw\0' or 0 on disabled
      final codecId = _u32be(codecBytes, 0);
      if (codecId == 0 || codecId == 1) return;
      while (!_disposed) {
        final header = await audio.readExact(12);
        final info = parseStreamPacketHeader(header);
        if (info.size == 0) continue;
        final pcm = await audio.readExact(info.size);
        final streamId = _audioStreamId;
        if (streamId != null && !_paused && !_audioMuted && !info.isConfig) {
          unawaited(
            _audioChannel.invokeMethod<void>('pushPcm', {'id': streamId, 'pcm': pcm}).catchError((_) {}),
          );
        }
      }
    } catch (_) {
      // Closed/disposed or audio disabled on device.
    }
  }

  /// Drain device->client messages (clipboard/acks) so the control socket
  /// never back-pressures the server. When an explicit pull-clipboard request
  /// is pending (`Ctrl+Shift+C`), delivers the text to its completer.
  Future<void> _controlDrain() async {
    final conn = _Conn(_control);
    try {
      while (!_disposed) {
        final type = (await conn.readExact(1))[0];
        switch (type) {
          case 0: // clipboard: length u32 + utf8 text (device_msg.c)
            final lenBytes = await conn.readExact(4);
            final len = _u32be(lenBytes, 0);
            if (len > 1 << 20) return;
            final textBytes = len == 0 ? Uint8List(0) : await conn.readExact(len);
            final text = utf8.decode(textBytes, allowMalformed: true);
            final pending = _clipboardCompleter;
            if (pending != null && !pending.isCompleted) {
              _clipboardCompleter = null;
              pending.complete(text);
            }
            break;
          case 1: // clipboard ack: sequence u64
            await conn.readExact(8);
            break;
          case 2: // UHID output: id u16 + size u16 + data
            final head = await conn.readExact(4);
            final size = (head[2] << 8) | head[3];
            if (size > 4096) return;
            await conn.readExact(size);
            break;
          default:
            return;
        }
      }
    } catch (_) {
      // Socket closed during dispose.
    }
  }

  int _clipboardSeq = 1;

  /// Sets the Android clipboard directly over the control socket and
  /// optionally pastes immediately (`Ctrl+V`).
  void setClipboard(String text, {bool paste = true}) {
    if (_disposed || text.isEmpty) return;
    stats.textCount++;
    stats.lastInputAt = DateTime.now();
    _send(serializeSetClipboard(text: text, paste: paste, sequence: _clipboardSeq++));
  }

  /// On-demand clipboard pull from the Android device (`Ctrl+C` / `Ctrl+X`).
  /// `copyKey`: 0 = read only, 1 = copy selection first, 2 = cut selection first.
  Future<String?> requestClipboard({bool copy = true, int? copyKey}) async {
    if (_disposed) return null;
    final prev = _clipboardCompleter;
    if (prev != null && !prev.isCompleted) prev.complete(null);
    final c = Completer<String?>();
    _clipboardCompleter = c;
    final effectiveKey = copyKey ?? (copy ? 1 : 0);
    _send(serializeGetClipboard(copyKey: effectiveKey));
    try {
      return await c.future.timeout(const Duration(milliseconds: 1200), onTimeout: () {
        if (identical(_clipboardCompleter, c)) _clipboardCompleter = null;
        return null;
      });
    } catch (_) {
      return null;
    }
  }

  /// Forwards unpressed mouse hover movement (`ACTION_HOVER_MOVE`, pointerId=-1)
  /// so Android WebView/Compose/React Native apps render hover states & tooltips.
  void injectHover({required int x, required int y}) {
    if (_disposed || frameWidth <= 0 || frameHeight <= 0) return;
    _send(serializeInjectTouch(
      action: kActionHoverMove,
      pointerId: -1,
      x: x,
      y: y,
      screenW: frameWidth,
      screenH: frameHeight,
      pressure: 0.0,
      actionButton: 0,
      buttons: 0,
    ));
  }

  /// Ask the Android device to MediaScan a newly pushed file path.
  void scanFile(String remotePath) {
    if (_disposed || remotePath.isEmpty) return;
    _send(serializeScanFile(remotePath));
  }

  void _send(Uint8List bytes) {
    if (_disposed) return;
    try {
      _control.add(bytes);
    } catch (_) {}
  }

  void injectTouch({
    required int action,
    required int pointerId,
    required int x,
    required int y,
    double pressure = 1.0,
    int actionButton = 0,
    int buttons = 0,
  }) {
    stats.touchCount++;
    stats.lastInputAt = DateTime.now();
    _send(serializeInjectTouch(
      action: action,
      pointerId: pointerId,
      x: x,
      y: y,
      screenW: frameWidth,
      screenH: frameHeight,
      pressure: pressure,
      actionButton: actionButton,
      buttons: buttons,
    ));
  }

  void injectScroll({required int x, required int y, double hscroll = 0, required double vscroll}) {
    stats.scrollCount++;
    stats.lastInputAt = DateTime.now();
    _send(serializeInjectScroll(
      x: x,
      y: y,
      screenW: frameWidth,
      screenH: frameHeight,
      hscroll: hscroll,
      vscroll: vscroll,
    ));
  }

  void injectKeycode({required int action, required int keycode, int metastate = 0, int repeat = 0}) {
    stats.keyCount++;
    stats.lastInputAt = DateTime.now();
    _send(serializeInjectKeycode(action: action, keycode: keycode, metastate: metastate, repeat: repeat));
  }

  void injectText(String text) {
    if (text.isEmpty) return;
    stats.textCount++;
    stats.lastInputAt = DateTime.now();
    _send(serializeInjectText(text));
  }

  /// Pause/resume decoding (window minimized / host iconic). While paused,
  /// packets are drained but not decoded or pushed — no wasted decode of
  /// frames nobody can see. Resuming sends RESET_VIDEO for a fresh IDR.
  void setPaused(bool value) {
    if (_disposed || _paused == value) return;
    _paused = value;
    stats.pauseCount++;
    if (gpuZeroCopy) {
      unawaited(TextureChannel.setGpuPaused(textureId, value).catchError((_) {}));
    }
    if (!value) {
      _gen++;
      _inFlight = 0;
      _shedding = false;
      _worker?.flush();
      if (gpuZeroCopy) {
        unawaited(TextureChannel.flushGpu(textureId).catchError((_) {}));
      }
      _send(serializeResetVideo());
      _pacer.reset();
      _lastPushedWidth = 0;
      _lastPushedHeight = 0;
    }
  }

  /// Adapt push cadence to the host monitor's refresh (60 Hz laptop,
  /// 144 Hz secondary). The encoder cap ([maxFps]) is fixed at launch;
  /// this only throttles pushes, so moving to a slower monitor drops
  /// cadence cleanly and moving to a faster one never exceeds the encode.
  void setTargetFps(int fps) {
    final clamped = fps.clamp(24, 240).toInt();
    if (stats.targetFps == clamped) return;
    stats.targetFps = clamped;
    _pacer.setMinInterval(Duration(microseconds: (1000000 / clamped).round()));
  }

  /// Sends a deferred START_APP (see [ScrcpyStreamClient.start] deferral).
  /// Idempotent: later calls are no-ops.
  void flushStartApp() {
    final pending = _pendingStartAppValue;
    if (pending == null) return;
    _pendingStartAppValue = null;
    _startAppFallback?.cancel();
    _startAppFallback = null;
    _send(serializeStartApp(pending));
  }

  int? _lastResizeW;
  int? _lastResizeH;
  int? _lastResizeDpi;
  final List<Timer> _resendTimers = [];

  void _cancelResendTimers() {
    for (final t in _resendTimers) {
      t.cancel();
    }
    _resendTimers.clear();
  }

  /// True once the server's `ANRDDX` line advertises `caps=resize_dpi`,
  /// enabling atomic `TYPE_RESIZE_DISPLAY_DPI` (23) without `adb wm density`.
  bool supportsAtomicResizeDpi = false;

  void resizeDisplay(int width, int height, {int? density}) {
    if (width < 2 || height < 2) return;
    _lastResizeW = width;
    _lastResizeH = height;
    if (density != null && density > 0) {
      _lastResizeDpi = density.clamp(120, 640);
    }
    if (supportsAtomicResizeDpi && _lastResizeDpi != null) {
      _send(serializeResizeDisplayWithDpi(width, height, _lastResizeDpi!));
    } else {
      _send(serializeResizeDisplay(width, height));
    }
  }

  /// Re-send the last RESIZE_DISPLAY if the server's current frame size still
  /// differs from the target. Automatically cancelled as soon as a matching
  /// session packet arrives so zero redundant resends fire after early-resize.
  void resendResizeAfterDisplayReady() {
    _cancelResendTimers();
    final w = _lastResizeW;
    final h = _lastResizeH;
    final dpi = _lastResizeDpi;
    if (w == null || h == null) return;
    if (frameWidth == w && frameHeight == h) return;
    onLog?.call('texture: resend resize ${w}x$h${dpi != null ? '/$dpi' : ''} after display ready');
    const delays = [400, 1200, 3000];
    for (final ms in delays) {
      _resendTimers.add(Timer(Duration(milliseconds: ms), () {
        if (_disposed) return;
        if (frameWidth == w && frameHeight == h) {
          _cancelResendTimers();
          return;
        }
        onLog?.call('texture: resize display -> ${w}x$h${dpi != null ? '/$dpi' : ''}');
        if (supportsAtomicResizeDpi && dpi != null) {
          _send(serializeResizeDisplayWithDpi(w, h, dpi));
        } else {
          _send(serializeResizeDisplay(w, h));
        }
      }));
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _cancelResendTimers();
    try {
      await _video.close();
    } catch (_) {}
    try {
      await _audio?.close();
    } catch (_) {}
    if (_audioStreamId != null) {
      unawaited(_audioChannel.invokeMethod<void>('dispose', {'id': _audioStreamId}).catchError((_) {}));
    }
    try {
      _control.destroy();
    } catch (_) {}
    try {
      await _workerSub?.cancel();
      await _worker?.close();
    } catch (_) {}
    try {
      TextureChannel.dispose(textureId);
    } catch (_) {}
    // Best-effort device-side cleanup of this server instance.
    try {
      await _runAdb(['-s', deviceId, 'shell', 'pkill -f scid=${scid.toRadixString(16).padLeft(8, '0')}'])
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
    try {
      await _runAdb(['-s', deviceId, 'reverse', '--remove',
              'localabstract:scrcpy_${scid.toRadixString(16).padLeft(8, '0')}'])
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
    try {
      serverProcess.kill();
    } catch (_) {}
  }
}
