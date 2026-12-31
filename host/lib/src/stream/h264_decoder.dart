/// Minimal H.264 decode path for texture-mode windows: libavcodec from the
/// bundled engine directory decodes Annex-B packets from the scrcpy server
/// into YUV frames; Dart converts YUV420P/NV12 to RGBA for the Flutter
/// texture. (Prototype: main-isolate conversion, BT.601 limited-range —
/// good enough for chat/app windows; an isolate + swscale is the follow-up.)
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as ffi;

// --- FFI typedefs (libavcodec / libavutil, FFmpeg 7.x/8.x ABI) ---

typedef _AvcodecVersionNative = Uint32 Function();
typedef _AvcodecVersion = int Function();

typedef _AvcodecFindDecoderNative = Pointer<Void> Function(Int32 id);
typedef _AvcodecFindDecoder = Pointer<Void> Function(int id);

typedef _AvcodecFindDecoderByNameNative = Pointer<Void> Function(Pointer<ffi.Utf8> name);
typedef _AvcodecFindDecoderByName = Pointer<Void> Function(Pointer<ffi.Utf8> name);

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

typedef _AvPacketFreeNative = Void Function(Pointer<Pointer<Void>> pkt);
typedef _AvPacketFree = void Function(Pointer<Pointer<Void>> pkt);

typedef _AvNewPacketNative = Int32 Function(Pointer<Void> pkt, Int32 size);
typedef _AvNewPacket = int Function(Pointer<Void> pkt, int size);

typedef _AvFrameAllocNative = Pointer<Void> Function();
typedef _AvFrameAlloc = Pointer<Void> Function();

typedef _AvFrameUnrefNative = Void Function(Pointer<Void> frame);
typedef _AvFrameUnref = void Function(Pointer<Void> frame);

typedef _AvFrameFreeNative = Void Function(Pointer<Pointer<Void>> frame);
typedef _AvFrameFree = void Function(Pointer<Pointer<Void>> frame);

typedef _AvcodecFlushBuffersNative = Void Function(Pointer<Void> ctx);
typedef _AvcodecFlushBuffers = void Function(Pointer<Void> ctx);

typedef _AvcodecFreeContextNative = Void Function(Pointer<Pointer<Void>> ctx);
typedef _AvcodecFreeContext = void Function(Pointer<Pointer<Void>> ctx);

typedef _AvHwdeviceCtxCreateNative = Int32 Function(
    Pointer<Pointer<Void>> deviceCtx, Int32 type, Pointer<Char> device, Pointer<Void> options, Int32 flags);
typedef _AvHwdeviceCtxCreate = int Function(
    Pointer<Pointer<Void>> deviceCtx, int type, Pointer<Char> device, Pointer<Void> options, int flags);

typedef _AvBufferRefNative = Pointer<Void> Function(Pointer<Void> buf);
typedef _AvBufferRef = Pointer<Void> Function(Pointer<Void> buf);

typedef _AvBufferUnrefNative = Void Function(Pointer<Pointer<Void>> buf);
typedef _AvBufferUnref = void Function(Pointer<Pointer<Void>> buf);

typedef _AvHwframeTransferDataNative = Int32 Function(Pointer<Void> dst, Pointer<Void> src, Int32 flags);
typedef _AvHwframeTransferData = int Function(Pointer<Void> dst, Pointer<Void> src, int flags);

typedef _CreateDxgiFactory1Native = Int32 Function(Pointer<Void> riid, Pointer<Pointer<Void>> factory);
typedef _CreateDxgiFactory1 = int Function(Pointer<Void> riid, Pointer<Pointer<Void>> factory);
typedef _DxgiEnumAdapters1Native = Int32 Function(Pointer<Void> self, Uint32 adapter, Pointer<Pointer<Void>> outAdapter);
typedef _DxgiEnumAdapters1 = int Function(Pointer<Void> self, int adapter, Pointer<Pointer<Void>> outAdapter);
typedef _DxgiGetDesc1Native = Int32 Function(Pointer<Void> self, Pointer<Void> desc);
typedef _DxgiGetDesc1 = int Function(Pointer<Void> self, Pointer<Void> desc);
typedef _DxgiReleaseNative = Uint32 Function(Pointer<Void> self);
typedef _DxgiRelease = int Function(Pointer<Void> self);

const int _kCodecIdH264 = 27;
const int _kCodecIdHevc = 173;
const int _kCodecIdAv1 = 225;
const int _kPixFmtNv12 = 23;
const int _kHwDeviceTypeD3d11va = 7;
const int _kVendorIdNvidia = 0x10DE;
const int _kVendorIdAmd = 0x1002;
const int _kVendorIdIntel = 0x8086;
const int _kVendorIdMicrosoftBasic = 0x1414;
const int _kAverrorEagain = -11;
// AVCodecContext.hw_device_ctx byte offset in avcodec-63 (FFmpeg 8.0),
// determined empirically against the bundled DLL by brute-force probe:
// writing the D3D11VA device ref at offset 560 is the only offset that
// makes the H.264 decoder emit AV_PIX_FMT_D3D11VA_VLD frames.
const int _kExpectedAvcodecMajor = 63;
const int _kCodecCtxHwDeviceCtxOffset = 560;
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
    var x = 0;
    // Two pixels per chroma sample; chroma terms computed once per pair.
    for (; x + 1 < width; x += 2) {
      final d = u[uOff + (x >> 1)] - 128;
      final e = v[vOff + (x >> 1)] - 128;
      final cb = 516 * d;
      final cr = 409 * e;
      final cg = -100 * d - 208 * e;
      final c0 = y[yOff + x] - 16;
      final c1 = y[yOff + x + 1] - 16;
      out[o++] = _clamp8((298 * c0 + cr + 128) >> 8);
      out[o++] = _clamp8((298 * c0 + cg + 128) >> 8);
      out[o++] = _clamp8((298 * c0 + cb + 128) >> 8);
      out[o++] = 255;
      out[o++] = _clamp8((298 * c1 + cr + 128) >> 8);
      out[o++] = _clamp8((298 * c1 + cg + 128) >> 8);
      out[o++] = _clamp8((298 * c1 + cb + 128) >> 8);
      out[o++] = 255;
    }
    if (x < width) {
      final d = u[uOff + (x >> 1)] - 128;
      final e = v[vOff + (x >> 1)] - 128;
      final c = y[yOff + x] - 16;
      out[o++] = _clamp8((298 * c + 409 * e + 128) >> 8);
      out[o++] = _clamp8((298 * c - 100 * d - 208 * e + 128) >> 8);
      out[o++] = _clamp8((298 * c + 516 * d + 128) >> 8);
      out[o++] = 255;
    }
  }
  return out;
}

int _clamp8(int v) => v < 0 ? 0 : (v > 255 ? 255 : v);

void _unrefBuffer(_AvBufferUnref unref, Pointer<Void> ref) {
  final holder = ffi.calloc<Pointer<Void>>();
  holder.value = ref;
  unref(holder);
  ffi.calloc.free(holder);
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

/// Raw YUV420 planes (format 0/13 planar, 23 NV12 packed UV), sent to
/// the native texture provider which converts (+scales) on the raster
/// thread — far cheaper than Dart conversion per frame.
class YuvFrame {
  const YuvFrame({
    required this.width,
    required this.height,
    required this.format,
    required this.y,
    required this.yStride,
    this.u,
    this.uStride = 0,
    this.v,
    this.vStride = 0,
    this.uv,
    this.uvStride = 0,
  });
  final int width;
  final int height;
  final int format;
  final int yStride;
  final int uStride;
  final int vStride;
  final int uvStride;
  final Uint8List y;
  final Uint8List? u;
  final Uint8List? v;
  final Uint8List? uv;
}

class H264Decoder {
  H264Decoder._(
    this._ctx,
    this._pkt,
    this._frame,
    this._nextFrame,
    this._sendPacket,
    this._receiveFrame,
    this._packetUnref,
    this._packetFree,
    this._newPacket,
    this._frameUnref,
    this._frameFree,
    this._flushBuffers,
    this._freeContext,
    this._hwFrame,
    this._hwTransfer,
  );

  final Pointer<Void> _ctx;
  final Pointer<Void> _pkt;
  Pointer<Void> _frame;
  Pointer<Void> _nextFrame;
  final _AvcodecSendPacket _sendPacket;
  final _AvcodecReceiveFrame _receiveFrame;
  final _AvPacketUnref _packetUnref;
  final _AvPacketFree _packetFree;
  final _AvNewPacket _newPacket;
  final _AvFrameUnref _frameUnref;
  final _AvFrameFree _frameFree;
  final _AvcodecFlushBuffers _flushBuffers;
  final _AvcodecFreeContext _freeContext;
  bool _closed = false;

  /// Transfer frame + av_hwframe_transfer_data when D3D11VA hw decode
  /// is active; both null on the software path.
  final Pointer<Void>? _hwFrame;
  final _AvHwframeTransferData? _hwTransfer;

  static String _findEngineDll(String engineDir, String prefix, String fallbackName) {
    if (engineDir.isEmpty) return fallbackName;
    final exact = '$engineDir\\$fallbackName';
    if (File(exact).existsSync()) return exact;
    try {
      final lowerPrefix = '${prefix.toLowerCase()}-';
      final matches = Directory(engineDir)
          .listSync()
          .whereType<File>()
          .where((f) {
            final name = f.uri.pathSegments.last.toLowerCase();
            return name.startsWith(lowerPrefix) && name.endsWith('.dll');
          })
          .toList()
        ..sort((a, b) => b.path.compareTo(a.path));
      if (matches.isNotEmpty) return matches.first.path;
    } catch (_) {}
    return exact;
  }

  /// Find the best DXGI hardware adapter index (discrete NVIDIA/AMD with most
  /// dedicated VRAM preferred, then Intel, ignoring Microsoft Basic Render
  /// Driver), or null.
  static int? _findPreferredAdapterIndex() {
    Pointer<Uint8>? iid;
    Pointer<Pointer<Void>>? factorySlot;
    Pointer<Void>? factory;
    Pointer<Void>? adapterSlotMem;
    Pointer<Uint8>? desc;
    try {
      final dxgi = DynamicLibrary.open('dxgi.dll');
      final createFactory =
          dxgi.lookupFunction<_CreateDxgiFactory1Native, _CreateDxgiFactory1>('CreateDXGIFactory');
      iid = ffi.calloc<Uint8>(16);
      final iidv = iid;
      void put32(int off, int v) {
        iidv[off] = v & 0xFF;
        iidv[off + 1] = (v >> 8) & 0xFF;
        iidv[off + 2] = (v >> 16) & 0xFF;
        iidv[off + 3] = (v >> 24) & 0xFF;
      }

      void put16(int off, int v) {
        iidv[off] = v & 0xFF;
        iidv[off + 1] = (v >> 8) & 0xFF;
      }

      // IID_IDXGIFactory = {7B7166EC-21C7-44AE-B21A-C9AE321AE369}
      // (IDXGIFactory1's EnumAdapters1 enumerates in the same order.)
      put32(0, 0x7B7166EC);
      put16(4, 0x21C7);
      put16(6, 0x44AE);
      const d4 = [0xB2, 0x1A, 0xC9, 0xAE, 0x32, 0x1A, 0xE3, 0x69];
      for (var i = 0; i < 8; i++) {
        iidv[8 + i] = d4[i];
      }
      factorySlot = ffi.calloc<Pointer<Void>>();
      final crc = createFactory(iidv.cast<Void>(), factorySlot);
      if (crc < 0) return null;
      factory = factorySlot.value;
      if (factory.address == 0) return null;

      Pointer<Void> vfunc(Pointer<Void> obj, int slot) => Pointer<Pointer<Void>>.fromAddress(
              obj.cast<Pointer<Pointer<Void>>>().value.address + slot * sizeOf<Pointer<Void>>())
          .value;
      void releaseObj(Pointer<Void> obj) {
        try {
          vfunc(obj, 2).cast<NativeFunction<_DxgiReleaseNative>>().asFunction<_DxgiRelease>()(obj);
        } catch (_) {}
      }

      final enumAdapters = vfunc(factory, 7)
          .cast<NativeFunction<_DxgiEnumAdapters1Native>>()
          .asFunction<_DxgiEnumAdapters1>();
      final adapterSlot = ffi.calloc<Pointer<Void>>();
      adapterSlotMem = adapterSlot.cast<Void>();
      desc = ffi.calloc<Uint8>(512);
      int? bestIdx;
      int bestTier = -1;
      int bestVram = -1;
      for (var i = 0; i < 16; i++) {
        final erc = enumAdapters(factory, i, adapterSlot);
        if (erc < 0) break;
        final adapter = adapterSlot.value;
        if (adapter.address == 0) break;
        final getDesc1 = vfunc(adapter, 8)
            .cast<NativeFunction<_DxgiGetDesc1Native>>()
            .asFunction<_DxgiGetDesc1>();
        if (getDesc1(adapter, desc.cast<Void>()) >= 0) {
          // DXGI_ADAPTER_DESC: WCHAR Description[128] (256B), VendorId @256,
          // DeviceId @260, SubSysId @264, Revision @268, DedicatedVideoMemory @272.
          final vendorId = Pointer<Uint32>.fromAddress(desc.address + 256).value;
          final vram = sizeOf<IntPtr>() == 8
              ? Pointer<Uint64>.fromAddress(desc.address + 272).value
              : Pointer<Uint32>.fromAddress(desc.address + 272).value;
          if (vendorId != _kVendorIdMicrosoftBasic) {
            final tier = (vendorId == _kVendorIdNvidia || vendorId == _kVendorIdAmd)
                ? (vram > 0 ? 3 : 1)
                : (vendorId == _kVendorIdIntel ? 2 : 0);
            if (tier > bestTier || (tier == bestTier && vram > bestVram)) {
              bestTier = tier;
              bestVram = vram;
              bestIdx = i;
            }
          }
        }
        releaseObj(adapter);
      }
      return bestIdx;
    } catch (_) {
      return null;
    } finally {
      if (factory != null && factory.address != 0) {
        try {
          Pointer<Pointer<Void>>.fromAddress(
                  factory.cast<Pointer<Pointer<Void>>>().value.address + 2 * sizeOf<Pointer<Void>>())
              .value
              .cast<NativeFunction<_DxgiReleaseNative>>()
              .asFunction<_DxgiRelease>()(factory);
        } catch (_) {}
      }
      if (adapterSlotMem != null) ffi.calloc.free(adapterSlotMem);
      if (desc != null) ffi.calloc.free(desc);
      if (factorySlot != null) ffi.calloc.free(factorySlot);
      if (iid != null) ffi.calloc.free(iid);
    }
  }

  /// Create a D3D11VA device context, preferring the NVIDIA adapter.
  /// Returns an owned AVBufferRef (caller must unref), or null.
  static Pointer<Void>? _createD3d11vaDevice(DynamicLibrary avutilLib) {
    final _AvHwdeviceCtxCreate createFn;
    try {
      createFn = avutilLib
          .lookupFunction<_AvHwdeviceCtxCreateNative, _AvHwdeviceCtxCreate>('av_hwdevice_ctx_create');
    } catch (_) {
      return null;
    }
    final preferredIdx = _findPreferredAdapterIndex();
    final seen = <String?>{};
    final order = <String?>[];
    for (final dev in <String?>[
      if (preferredIdx != null) '$preferredIdx',
      null,
      '0',
      '1',
      '2',
      '3',
    ]) {
      if (seen.add(dev)) order.add(dev);
    }
    for (final dev in order) {
      final holder = ffi.calloc<Pointer<Void>>();
      final devPtr = dev == null ? nullptr : dev.toNativeUtf8().cast<Char>();
      final rc = createFn(holder, _kHwDeviceTypeD3d11va, devPtr, nullptr, 0);
      final ref = holder.value;
      ffi.calloc.free(holder);
      if (dev != null) ffi.calloc.free(devPtr);
      if (rc == 0 && ref.address != 0) return ref;
    }
    return null;
  }

  static H264Decoder load(String engineDir, {String codec = 'h264'}) {
    final avutilPath = _findEngineDll(engineDir, 'avutil', 'avutil-61.dll');
    final swresamplePath = _findEngineDll(engineDir, 'swresample', 'swresample-7.dll');
    final avcodecPath = _findEngineDll(engineDir, 'avcodec', 'avcodec-63.dll');
    // Preload dependencies by full path: avcodec imports avutil and
    // swresample, and the Windows loader does not reliably search the
    // loading DLL's directory for its dependents.
    final avutil = DynamicLibrary.open(avutilPath);
    DynamicLibrary.open(swresamplePath);
    final avcodec = DynamicLibrary.open(avcodecPath);

    final avcodecVersion =
        avcodec.lookupFunction<_AvcodecVersionNative, _AvcodecVersion>('avcodec_version');
    final findDecoder = avcodec.lookupFunction<_AvcodecFindDecoderNative, _AvcodecFindDecoder>(
        'avcodec_find_decoder');
    _AvcodecFindDecoderByName? findDecoderByName;
    try {
      findDecoderByName = avcodec.lookupFunction<_AvcodecFindDecoderByNameNative,
          _AvcodecFindDecoderByName>('avcodec_find_decoder_by_name');
    } catch (_) {}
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
    final packetFree = avcodec.lookupFunction<_AvPacketFreeNative, _AvPacketFree>('av_packet_free');
    final newPacket = avcodec.lookupFunction<_AvNewPacketNative, _AvNewPacket>('av_new_packet');
    final frameAlloc = avutil.lookupFunction<_AvFrameAllocNative, _AvFrameAlloc>('av_frame_alloc');
    final frameUnref = avutil.lookupFunction<_AvFrameUnrefNative, _AvFrameUnref>('av_frame_unref');
    final frameFree = avutil.lookupFunction<_AvFrameFreeNative, _AvFrameFree>('av_frame_free');
    final flushBuffers = avcodec.lookupFunction<_AvcodecFlushBuffersNative, _AvcodecFlushBuffers>(
        'avcodec_flush_buffers');

    final normalizedCodec = switch (codec.toLowerCase()) {
      'h265' || 'hevc' => 'hevc',
      'av1' => 'av1',
      _ => 'h264',
    };
    Pointer<Void> codecPtr = nullptr;
    if (findDecoderByName != null) {
      final namePtr = normalizedCodec.toNativeUtf8();
      try {
        codecPtr = findDecoderByName(namePtr);
      } finally {
        ffi.calloc.free(namePtr);
      }
    }
    if (codecPtr.address == 0) {
      final codecId = switch (normalizedCodec) {
        'hevc' => _kCodecIdHevc,
        'av1' => _kCodecIdAv1,
        _ => _kCodecIdH264,
      };
      codecPtr = findDecoder(codecId);
    }
    if (codecPtr.address == 0) {
      throw StateError('avcodec decoder not found for $normalizedCodec');
    }
    final freeContext =
        avcodec.lookupFunction<_AvcodecFreeContextNative, _AvcodecFreeContext>('avcodec_free_context');

    // Prefer D3D11VA hardware decode (GPU; discrete adapter preferred),
    // gated on matching avcodec ABI major version so offset 560 cannot
    // corrupt a future FFmpeg major version. Any failure falls back to CPU.
    Pointer<Void>? hwFrame;
    _AvHwframeTransferData? hwTransfer;
    var ctx = allocContext(codecPtr);
    var rc = -1;
    final avcodecMajor = avcodecVersion() >> 16;
    if (avcodecMajor == _kExpectedAvcodecMajor) {
      try {
        final hwRef = _createD3d11vaDevice(avutil);
        if (hwRef != null) {
          final bufferRef =
              avutil.lookupFunction<_AvBufferRefNative, _AvBufferRef>('av_buffer_ref');
          final bufferUnref =
              avutil.lookupFunction<_AvBufferUnrefNative, _AvBufferUnref>('av_buffer_unref');
          Pointer<Pointer<Void>>.fromAddress(ctx.address + _kCodecCtxHwDeviceCtxOffset).value =
              bufferRef(hwRef);
          rc = open2(ctx, codecPtr, nullptr);
          _unrefBuffer(bufferUnref, hwRef);
          if (rc >= 0) {
            hwTransfer = avutil.lookupFunction<_AvHwframeTransferDataNative, _AvHwframeTransferData>(
                'av_hwframe_transfer_data');
            hwFrame = frameAlloc();
          }
        }
      } catch (_) {
        hwFrame = null;
        hwTransfer = null;
        rc = -1;
      }
    }
    if (rc < 0) {
      final dead = ctx;
      ctx = allocContext(codecPtr);
      rc = open2(ctx, codecPtr, nullptr);
      if (rc < 0) {
        throw StateError('avcodec_open2($normalizedCodec) failed: $rc');
      }
      final holder = ffi.calloc<Pointer<Void>>();
      holder.value = dead;
      freeContext(holder);
      ffi.calloc.free(holder);
      hwFrame = null;
      hwTransfer = null;
    }
    return H264Decoder._(
      ctx,
      allocPacket(),
      frameAlloc(),
      frameAlloc(),
      sendPacket,
      receiveFrame,
      packetUnref,
      packetFree,
      newPacket,
      frameUnref,
      frameFree,
      flushBuffers,
      freeContext,
      hwFrame,
      hwTransfer,
    );
  }

  void _send(Uint8List bytes) {
    if (_closed) return;
    _packetUnref(_pkt);
    final rc = _newPacket(_pkt, bytes.length);
    if (rc < 0) return;
    // AVPacket.data is at byte offset 24 (buf, pts, dts precede it):
    // read it as a raw address (Uint64 index 3) to avoid Pointer-element
    // typing quirks across SDK versions.
    final dataPtr = Pointer<Uint8>.fromAddress(_pkt.cast<Uint64>()[3]);
    dataPtr.asTypedList(bytes.length).setAll(0, bytes);
    final sendRc = _sendPacket(_ctx, _pkt);
    if (sendRc == _kAverrorEagain) {
      // Drain buffered output and retry once so packets are not lost.
      while (_receiveFrame(_ctx, _nextFrame) >= 0) {
        _frameUnref(_nextFrame);
      }
      _sendPacket(_ctx, _pkt);
    }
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

  /// YUV-plane variants (worker path): no Dart-side color conversion.
  YuvFrame? sendConfigYuv(Uint8List config) {
    _send(config);
    return _receiveYuv();
  }

  YuvFrame? decodeYuv(Uint8List packet) {
    _send(packet);
    return _receiveYuv();
  }

  DecodedFrame? _receive() {
    final f = _receiveYuv();
    if (f == null) return null;
    final Uint8List u;
    final Uint8List v;
    final int uStride;
    final int vStride;
    if (f.format == _kPixFmtNv12) {
      final split = deinterleaveNv12(f.uv!, f.uvStride, f.width, f.height);
      u = split.u;
      v = split.v;
      uStride = (f.width + 1) >> 1;
      vStride = uStride;
    } else {
      u = f.u!;
      v = f.v!;
      uStride = f.uStride;
      vStride = f.vStride;
    }
    final rgba = yuv420ToRgba(
      y: f.y,
      yStride: f.yStride,
      u: u,
      uStride: uStride,
      v: v,
      vStride: vStride,
      width: f.width,
      height: f.height,
    );
    return DecodedFrame(f.width, f.height, rgba);
  }

  YuvFrame? _receiveYuv() {
    if (_closed) return null;
    final rc = _receiveFrame(_ctx, _frame);
    if (rc < 0) {
      _frameUnref(_frame);
      return null; // EAGAIN/EOF: no frame ready yet
    }
    // Drain any queued frames so multi-frame packets don't add latency;
    // swap pointers to keep only the newest decoded frame.
    while (_receiveFrame(_ctx, _nextFrame) >= 0) {
      _frameUnref(_frame);
      final tmp = _frame;
      _frame = _nextFrame;
      _nextFrame = tmp;
    }
    _frameUnref(_nextFrame);
    var src = _frame;
    var srcIsHwTransfer = false;
    try {
      // AVFrame prefix (libavutil frame.h, stable across FFmpeg 6/7/8):
      // data[8] @0, linesize[8] @64, extended_data @96, width @104,
      // height @108, nb_samples @112, format @116.
      final srcFormat = _frame.cast<Int32>()[29];
      if (_hwTransfer != null &&
          _hwFrame != null &&
          srcFormat != 0 &&
          srcFormat != 13 &&
          srcFormat != _kPixFmtNv12) {
        // GPU-resident frame (D3D11VA): copy to system memory, then
        // read planes from the transfer frame like a software frame.
        if (_hwTransfer(_hwFrame, _frame, 0) < 0) {
          _frameUnref(_hwFrame);
          return null;
        }
        src = _hwFrame;
        srcIsHwTransfer = true;
      }
      Pointer<Uint8> planePtr(int i) => Pointer<Uint8>.fromAddress(src.cast<Uint64>()[i]);
      final ints = src.cast<Int32>();
      final width = ints[26];
      final height = ints[27];
      final format = ints[29];
      final yStride = ints[16];
      final uvStride = ints[17];
      final vStride = ints[18];
      if (width <= 0 || height <= 0) return null;
      // Only planar YUV420P/J420P (0/13) and NV12 (23) are handled; anything
      // else (unsupported hwaccel formats) is skipped rather than misread.
      if (format != 0 && format != 13 && format != _kPixFmtNv12) return null;
      // Native memcpy via a typed view (a per-byte FFI loop cost
      // milliseconds per plane at 1080p).
      Uint8List copyPlane(Pointer<Uint8> p, int len) => Uint8List.fromList(p.asTypedList(len));

      final y = copyPlane(planePtr(0), yStride * height);
      if (format == _kPixFmtNv12) {
        final uv = copyPlane(planePtr(1), uvStride * ((height + 1) >> 1));
        return YuvFrame(
          width: width,
          height: height,
          format: format,
          y: y,
          yStride: yStride,
          uv: uv,
          uvStride: uvStride,
        );
      }
      // YUV420P (planar) — the usual MediaCodec encoder output.
      final u = copyPlane(planePtr(1), uvStride * ((height + 1) >> 1));
      final v = copyPlane(planePtr(2), vStride * ((height + 1) >> 1));
      return YuvFrame(
        width: width,
        height: height,
        format: format,
        y: y,
        yStride: yStride,
        u: u,
        uStride: uvStride,
        v: v,
        vStride: vStride,
      );
    } finally {
      _frameUnref(_frame);
      if (srcIsHwTransfer && _hwFrame != null) _frameUnref(_hwFrame);
    }
  }

  /// Drop all buffered frames (used after RESET_VIDEO resync so the next
  /// IDR decodes into a clean decoder state).
  void flush() {
    if (!_closed) _flushBuffers(_ctx);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _packetUnref(_pkt);
    _frameUnref(_frame);
    _frameUnref(_nextFrame);
    if (_hwFrame != null) _frameUnref(_hwFrame);

    void freePtr(void Function(Pointer<Pointer<Void>>) fn, Pointer<Void> ptr) {
      final holder = ffi.calloc<Pointer<Void>>();
      holder.value = ptr;
      fn(holder);
      ffi.calloc.free(holder);
    }

    freePtr(_packetFree, _pkt);
    freePtr(_frameFree, _frame);
    freePtr(_frameFree, _nextFrame);
    if (_hwFrame != null) freePtr(_frameFree, _hwFrame);
    freePtr(_freeContext, _ctx);
  }
}
