import 'package:flutter/services.dart';

/// Dart side of the runner's `androidex/texture` method channel
/// (windows/runner/flutter_window.cpp): creates pixel-buffer textures and
/// pushes RGBA frames into them.
class TextureChannel {
  TextureChannel._();

  static const MethodChannel _channel = MethodChannel('androidex/texture');

  static Future<int> create() async {
    final id = await _channel.invokeMethod<int>('create');
    if (id == null) {
      throw StateError('texture create returned null');
    }
    return id;
  }

  static Future<void> pushFrame(int textureId, Uint8List rgba, int width, int height) {
    return _channel.invokeMethod<void>('pushFrame', <String, Object?>{
      'id': textureId,
      'width': width,
      'height': height,
      'rgba': rgba,
    });
  }

  /// Push a YUV420 frame (format 0/13 planar, 23 NV12); the runner
  /// converts to RGBA (fused with any scaling) in its copy callback.
  static Future<void> pushFrameYuv(
    int textureId, {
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
    final args = <String, Object?>{
      'id': textureId,
      'width': width,
      'height': height,
      'format': format,
      'y': y,
      'yStride': yStride,
      'uStride': uStride,
      'vStride': vStride,
      'uvStride': uvStride,
    };
    if (u != null) args['u'] = u;
    if (v != null) args['v'] = v;
    if (uv != null) args['uv'] = uv;
    return _channel.invokeMethod<void>('pushFrameYuv', args);
  }

  static Future<void> dispose(int textureId) {
    return _channel.invokeMethod<void>('dispose', <String, Object?>{'id': textureId});
  }
}
