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

  static Future<void> dispose(int textureId) {
    return _channel.invokeMethod<void>('dispose', <String, Object?>{'id': textureId});
  }
}
