#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter_texture_registrar.h>

#include <cstdint>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <vector>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // Phase-3 texture streaming: one provider per Dart-created texture.
  // Dart pushes RGBA frames over the "androidex/texture" channel; the
  // engine pulls them via the pixel-buffer callback on the raster thread.
  struct TextureProvider {
    mutable std::mutex mutex;
    // RGBA path (direct decoder fallback).
    std::vector<uint8_t> rgba;
    // YUV path (worker decode): planes + strides, converted on the
    // raster thread in TextureCopyCallback (fused with scaling).
    std::vector<uint8_t> y, u, v, uv;
    int format = 0;
    int yStride = 0, uStride = 0, vStride = 0, uvStride = 0;
    bool hasYuv = false;
    std::vector<uint8_t> scratch;  // converted/scaled RGBA output
    int width = 0;
    int height = 0;
    FlutterDesktopPixelBuffer buffer{};
  };
  static const FlutterDesktopPixelBuffer* TextureCopyCallback(
      size_t width, size_t height, void* user_data);
  static void TextureReleased(void* user_data);
  void HandleTextureMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  FlutterDesktopTextureRegistrarRef texture_registrar_ = nullptr;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      texture_channel_;
  std::unordered_map<int64_t, TextureProvider*> texture_providers_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
