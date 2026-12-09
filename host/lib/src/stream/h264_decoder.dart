/// Minimal H.264 decode path for texture-mode windows: libavcodec from the
/// bundled engine directory decodes Annex-B packets from the scrcpy server
/// into YUV frames; Dart converts YUV420P/NV12 to RGBA for the Flutter
/// texture. (Prototype: main-isolate conversion, BT.601 limited-range —
/// good enough for chat/app windows; an isolate + swscale is the follow-up.)
library;

import 'dart:ffi';
import 'dart:typed_data';

// --- FFI typedefs (libavcodec / libavutil, FFmpeg 7.x ABI) ---

typedef _AvcodecFindDecoderNative = Pointer<Void> Function(Int32 id);
typedef _AvcodecFindDecoder = Pointer<Void> Function(int id);

typedef _AvcodecAllocContext3Native = Pointer<Void> Function(Pointer<Void> codec);
typedef _AvcodecAllocContext3 = Pointer<Void> Function(Pointer<Void> codec);

typedef _AvcodecOpen2Native = Int32 Function(
    Pointer<Void> ctx, Pointer<Void> codec, Pointer<Void> options);
typedef _AvcodecOpen2 = int Function(Pointer<Void> ctx, Pointer<Void> codec, Pointer<Void> options);

typedef _AvcodecSendPacketNative = Int32 Function(Pointer<Void> ctx, Pointer<Void> pkt);
typedef _AvcodecSendPacket = int Function(Pointer<Void> ctx, Pointer<Void> pkt);

typedef _AvcodecReceiveFrameNative = Int32 Function(Pointer<Void> ctx, Pointer<Void> frame);
typedef _AvcodecReceiveFrame = int Function(Pointer<Void> ctx, Pointer<Void> frame);

typedef _AvcodecAllocPacketNative = Pointer<Void> Function();
typedef _AvcodecAllocPacket = Pointer<Void> Function();

typedef _AvPacketUnrefNative = Void Function(Pointer<Void> pkt);
typedef _AvPacketUnref = void Function(Pointer<Void> pkt);

typedef _AvNewPacketNative = Int32 Function(Pointer<Void> pkt, Int32 size);
typedef _AvNewPacket = int Function(Pointer<Void> pkt, int size);

typedef _AvFrameAllocNative = Pointer<Void> Function();
typedef _AvFrameAlloc = Pointer<Void> Function();

typedef _AvFrameUnrefNative = Void Function(Pointer<Void> frame);
typedef _AvFrameUnref = void Function(Pointer<Void> frame);

const int _kCodecIdH264 = 27;
const int _kPixFmtNv12 = 23;
// AV_PIX_FMT_YUV420P == 0

/// Convert YUV420P planes to RGBA (BT.601 limited range, integer math).
/// Pure function — unit-tested without FFmpeg.
Uint8List yuv420ToRgba({
  required Uint8List y,
  required int yStride,
  required Uint8List u,
  required int uStride,
  required Uint8List v,
  required int vStride,
  required int width,
  required int height,
}) {
  final out = Uint8List(width * height * 4);
  for (var row = 0; row < height; row++) {
    final yOff = row * yStride;
    final uOff = (row >> 1) * uStride;
    final vOff = (row >> 1) * vStride;
    var o = row * width * 4;
    for (var x = 0; x < width; x++) {
      final c = y[yOff + x] - 16;
      final d = u[uOff + (x >> 1)] - 128;
      final e = v[vOff + (x >> 1)] - 128;
      final r = (298 * c + 409 * e + 128) >> 8;
      final g = (298 * c - 100 * d - 208 * e + 128) >> 8;
      final b = (298 * c + 516 * d + 128) >> 8;
      out[o++] = r.clamp(0, 255);
      out[o++] = g.clamp(0, 255);
      out[o++] = b.clamp(0, 255);
      out[o++] = 255;
    }
  }
  return out;
}

/// De-interleave NV12 chroma into separate U/V planes (for [yuv420ToRgba]).
({Uint8List u, Uint8List v}) deinterleaveNv12(Uint8List uv, int uvStride, int width, int height) {
  final cw = (width + 1) >> 1;
  final ch = (height + 1) >> 1;
  final u = Uint8List(cw * ch);
  final v = Uint8List(cw * ch);
  for (var row = 0; row < ch; row++) {
    final src = row * uvStride;
    final dst = row * cw;
    for (var col = 0; col < cw; col++) {
      u[dst + col] = uv[src + col * 2];
      v[dst + col] = uv[src + col * 2 + 1];
    }
  }
  return (u: u, v: v);
}

class DecodedFrame {
  const DecodedFrame(this.width, this.height, this.rgba);
  final int width;
  final int height;
  final Uint8List rgba;
}

class H264Decoder {
  H264Decoder._(this._ctx, this._pkt, this._frame, this._sendPacket, this._receiveFrame,
      this._packetUnref, this._newPacket, this._frameUnref);

  final Pointer<Void> _ctx;
  final Pointer<Void> _pkt;
  final Pointer<Void> _frame;
  final _AvcodecSendPacket _sendPacket;
  final _AvcodecReceiveFrame _receiveFrame;
  final _AvPacketUnref _packetUnref;
  final _AvNewPacket _newPacket;
  final _AvFrameUnref _frameUnref;

  static H264Decoder load(String engineDir) {
    String path(String dll) => engineDir.isEmpty ? dll : '$engineDir\\$dll';
    // Preload dependencies by full path: avcodec-63 imports avutil-61 and
    // swresample-7, and the Windows loader does not reliably search the
    // loading DLL's directory for its dependents.
    DynamicLibrary.open(path('avutil-61.dll'));
    DynamicLibrary.open(path('swresample-7.dll'));
    final avcodec = DynamicLibrary.open(path('avcodec-63.dll'));

    final findDecoder = avcodec.lookupFunction<_AvcodecFindDecoderNative, _AvcodecFindDecoder>(
        'avcodec_find_decoder');
    final allocContext = avcodec.lookupFunction<_AvcodecAllocContext3Native, _AvcodecAllocContext3>(
        'avcodec_alloc_context3');
    final open2 = avcodec.lookupFunction<_AvcodecOpen2Native, _AvcodecOpen2>('avcodec_open2');
    final sendPacket = avcodec.lookupFunction<_AvcodecSendPacketNative, _AvcodecSendPacket>(
        'avcodec_send_packet');
    final receiveFrame = avcodec.lookupFunction<_AvcodecReceiveFrameNative, _AvcodecReceiveFrame>(
        'avcodec_receive_frame');
    final allocPacket = avcodec.lookupFunction<_AvcodecAllocPacketNative, _AvcodecAllocPacket>(
        'av_packet_alloc');
    final packetUnref = avcodec.lookupFunction<_AvPacketUnrefNative, _AvPacketUnref>('av_packet_unref');
    final newPacket = avcodec.lookupFunction<_AvNewPacketNative, _AvNewPacket>('av_new_packet');
    final frameAlloc = DynamicLibrary.open(path('avutil-61.dll'))
        .lookupFunction<_AvFrameAllocNative, _AvFrameAlloc>('av_frame_alloc');
    final frameUnref = DynamicLibrary.open(path('avutil-61.dll'))
        .lookupFunction<_AvFrameUnrefNative, _AvFrameUnref>('av_frame_unref');

    final codec = findDecoder(_kCodecIdH264);
    if (codec.address == 0) {
      throw StateError('avcodec_find_decoder(H264) returned null');
    }
    final ctx = allocContext(codec);
    final rc = open2(ctx, codec, nullptr);
    if (rc < 0) {
      throw StateError('avcodec_open2(H264) failed: $rc');
    }
    return H264Decoder._(
      ctx,
      allocPacket(),
      frameAlloc(),
      sendPacket,
      receiveFrame,
      packetUnref,
      newPacket,
      frameUnref,
    );
  }

  void _send(Uint8List bytes) {
    _packetUnref(_pkt);
    final rc = _newPacket(_pkt, bytes.length);
    if (rc < 0) return;
    // AVPacket.data is at byte offset 24 (buf, pts, dts precede it):
    // read it as a raw address (Uint64 index 3) to avoid Pointer-element
    // typing quirks across SDK versions.
    final dataPtr = Pointer<Uint8>.fromAddress(_pkt.cast<Uint64>()[3]);
    for (var i = 0; i < bytes.length; i++) {
      dataPtr[i] = bytes[i];
    }
    _sendPacket(_ctx, _pkt);
  }

  /// Feed an SPS/PPS config packet (Annex-B), then drain any ready frame.
  DecodedFrame? sendConfig(Uint8List config) {
    _send(config);
    return _receive();
  }

  /// Feed one media packet; returns a converted frame when available
  /// (decoder reorder may delay by a packet — caller just skips nulls).
  DecodedFrame? decode(Uint8List packet) {
    _send(packet);
    return _receive();
  }

  DecodedFrame? _receive() {
    final rc = _receiveFrame(_ctx, _frame);
    if (rc < 0) {
      _frameUnref(_frame);
      return null; // EAGAIN/EOF: no frame ready yet
    }
    try {
      // AVFrame prefix (libavutil frame.h, stable across FFmpeg 6/7):
      // data[8] @0, linesize[8] @64, extended_data @96, width @104,
      // height @108, nb_samples @112, format @116.
      Pointer<Uint8> planePtr(int i) => Pointer<Uint8>.fromAddress(_frame.cast<Uint64>()[i]);
      final ints = _frame.cast<Int32>();
      final width = ints[26];
      final height = ints[27];
      final format = ints[29];
      final yStride = ints[16];
      final uvStride = ints[17];
      final vStride = ints[18];
      if (width <= 0 || height <= 0) return null;
      // Only planar YUV420P/J420P (0/13) and NV12 (23) are handled; anything
      // else (hwaccel formats) is skipped rather than misread.
      if (format != 0 && format != 13 && format != _kPixFmtNv12) return null;
      Uint8List copyPlane(Pointer<Uint8> p, int len) {
        final out = Uint8List(len);
        for (var i = 0; i < len; i++) {
          out[i] = p[i];
        }
        return out;
      }

      final y = copyPlane(planePtr(0), yStride * height);
      final Uint8List u;
      final Uint8List v;
      final int uStride;
      final int convertedVStride;
      if (format == _kPixFmtNv12) {
        final uv = copyPlane(planePtr(1), uvStride * ((height + 1) >> 1));
        final split = deinterleaveNv12(uv, uvStride, width, height);
        u = split.u;
        v = split.v;
        uStride = (width + 1) >> 1;
        convertedVStride = uStride;
      } else {
        // YUV420P (planar) — the usual MediaCodec encoder output.
        u = copyPlane(planePtr(1), uvStride * ((height + 1) >> 1));
        v = copyPlane(planePtr(2), vStride * ((height + 1) >> 1));
        uStride = uvStride;
        convertedVStride = vStride;
      }
      final rgba = yuv420ToRgba(
        y: y,
        yStride: yStride,
        u: u,
        uStride: uStride,
        v: v,
        vStride: convertedVStride,
        width: width,
        height: height,
      );
      return DecodedFrame(width, height, rgba);
    } finally {
      _frameUnref(_frame);
    }
  }

  void close() {
    _packetUnref(_pkt);
    _frameUnref(_frame);
    // Context/packet/frame allocations leak on close — process-lifetime
    // objects in practice (one per window, freed at host exit). Deliberate
    // prototype tradeoff; av*_free calls can be added with the leak audit.
  }
}
