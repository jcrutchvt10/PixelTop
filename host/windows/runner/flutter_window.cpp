#include "flutter_window.h"

#include <flutter_plugin_registrar.h>
#include <flutter/standard_method_codec.h>

#include <optional>
#include <utility>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // Phase-3 texture streaming channel (see TextureProvider below).
  {
    auto* plugin_registrar = flutter_controller_->engine()->GetRegistrarForPlugin(
        "androidex_texture");
    texture_registrar_ =
        FlutterDesktopRegistrarGetTextureRegistrar(plugin_registrar);
    texture_channel_ = std::make_unique<
        flutter::MethodChannel<flutter::EncodableValue>>(
        flutter_controller_->engine()->messenger(), "androidex/texture",
        &flutter::StandardMethodCodec::GetInstance());
    texture_channel_->SetMethodCallHandler(
        [this](const flutter::MethodCall<flutter::EncodableValue>& call,
               std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                   result) {
          HandleTextureMethodCall(call, std::move(result));
        });
  }

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

const FlutterDesktopPixelBuffer* FlutterWindow::TextureCopyCallback(
    size_t width, size_t height, void* user_data) {
  auto* provider = static_cast<TextureProvider*>(user_data);
  std::lock_guard<std::mutex> lock(provider->mutex);
  provider->buffer.release_callback = nullptr;
  provider->buffer.release_context = nullptr;
  if ((!provider->hasYuv && provider->rgba.empty()) || provider->width <= 0 ||
      provider->height <= 0 || width == 0 || height == 0) {
    provider->buffer.buffer = nullptr;
    provider->buffer.width = 0;
    provider->buffer.height = 0;
    return &provider->buffer;
  }
  if (provider->hasYuv) {
    // Convert YUV -> RGBA into scratch at the requested surface size
    // (fused nearest-neighbor scale when sizes differ). BT.601 limited
    // range, integer math matching the Dart converter.
    const int sw = provider->width;
    const int sh = provider->height;
    const int dw = static_cast<int>(width);
    const int dh = static_cast<int>(height);
    provider->scratch.resize(static_cast<size_t>(dw) * dh * 4);
    auto clamp8 = [](int v) -> uint8_t {
      return v < 0 ? 0 : (v > 255 ? 255 : static_cast<uint8_t>(v));
    };
    const bool nv12 = provider->format == 23;
    const uint8_t* yPlane = provider->y.data();
    const uint8_t* uPlane = provider->u.empty() ? nullptr : provider->u.data();
    const uint8_t* vPlane = provider->v.empty() ? nullptr : provider->v.data();
    const uint8_t* uvPlane = provider->uv.empty() ? nullptr : provider->uv.data();
    std::vector<int> xs;
    if (dw != sw) {
      xs.resize(dw);
      for (int x = 0; x < dw; x++) xs[x] = static_cast<int>(static_cast<int64_t>(x) * sw / dw);
    }
    for (int dy = 0; dy < dh; dy++) {
      const int sy = (dh == sh) ? dy : static_cast<int>(static_cast<int64_t>(dy) * sh / dh);
      const uint8_t* yRow = yPlane + static_cast<size_t>(sy) * provider->yStride;
      const int cy = sy >> 1;
      const uint8_t* uRow = nv12 ? nullptr : uPlane + static_cast<size_t>(cy) * provider->uStride;
      const uint8_t* vRow = nv12 ? nullptr : vPlane + static_cast<size_t>(cy) * provider->vStride;
      const uint8_t* uvRow = nv12 ? uvPlane + static_cast<size_t>(cy) * provider->uvStride : nullptr;
      uint8_t* dst = provider->scratch.data() + static_cast<size_t>(dy) * dw * 4;
      for (int dx = 0; dx < dw; dx++) {
        const int sx = xs.empty() ? dx : xs[dx];
        const int c = yRow[sx] - 16;
        int d, e;
        if (nv12) {
          const size_t off = static_cast<size_t>(sx >> 1) * 2;
          d = uvRow[off] - 128;
          e = uvRow[off + 1] - 128;
        } else {
          d = uRow[sx >> 1] - 128;
          e = vRow[sx >> 1] - 128;
        }
        dst[0] = clamp8((298 * c + 409 * e + 128) >> 8);
        dst[1] = clamp8((298 * c - 100 * d - 208 * e + 128) >> 8);
        dst[2] = clamp8((298 * c + 516 * d + 128) >> 8);
        dst[3] = 255;
        dst += 4;
      }
    }
    provider->buffer.buffer = provider->scratch.data();
    provider->buffer.width = width;
    provider->buffer.height = height;
    return &provider->buffer;
  }
  if (static_cast<int>(width) == provider->width &&
      static_cast<int>(height) == provider->height) {
    provider->buffer.buffer = provider->rgba.data();
    provider->buffer.width = static_cast<size_t>(provider->width);
    provider->buffer.height = static_cast<size_t>(provider->height);
    return &provider->buffer;
  }
  // The engine expects a buffer matching the requested surface size;
  // returning the (smaller) decoded frame makes it read out of bounds.
  // Nearest-neighbor scale into scratch — prototype quality, fine for
  // app windows; GPU scaling is the follow-up.
  provider->scratch.assign(width * height * 4, 0);
  const int sw = provider->width;
  const int sh = provider->height;
  for (size_t y = 0; y < height; y++) {
    const size_t srcRow = (y * static_cast<size_t>(sh) / height) * sw * 4;
    size_t dst = y * width * 4;
    for (size_t x = 0; x < width; x++) {
      const size_t src = srcRow + (x * static_cast<size_t>(sw) / width) * 4;
      provider->scratch[dst++] = provider->rgba[src];
      provider->scratch[dst++] = provider->rgba[src + 1];
      provider->scratch[dst++] = provider->rgba[src + 2];
      provider->scratch[dst++] = provider->rgba[src + 3];
    }
  }
  provider->buffer.buffer = provider->scratch.data();
  provider->buffer.width = width;
  provider->buffer.height = height;
  return &provider->buffer;
}

void FlutterWindow::TextureReleased(void* user_data) {
  delete static_cast<TextureProvider*>(user_data);
}

void FlutterWindow::HandleTextureMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  using flutter::EncodableValue;
  if (call.method_name() == "create") {
    auto* provider = new TextureProvider();
    FlutterDesktopTextureInfo info{};
    info.type = kFlutterDesktopPixelBufferTexture;
    info.pixel_buffer_config.callback = &FlutterWindow::TextureCopyCallback;
    info.pixel_buffer_config.user_data = provider;
    int64_t id = FlutterDesktopTextureRegistrarRegisterExternalTexture(
        texture_registrar_, &info);
    texture_providers_[id] = provider;
    result->Success(EncodableValue(id));
    return;
  }
  // StandardCodec encodes small Dart ints as int32_t, large ones (texture
  // ids) as int64_t — accept either (std::get<int64_t> on an int32 value
  // throws bad_variant_access and aborts the process).
  auto getInt64 = [](const EncodableValue& v) -> int64_t {
    if (auto* p = std::get_if<int64_t>(&v)) return *p;
    if (auto* p = std::get_if<int32_t>(&v)) return *p;
    return 0;
  };
  if (call.method_name() == "pushFrame") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (!args) {
      result->Error("BadArgs", "pushFrame expects a map");
      return;
    }
    auto id_it = args->find(EncodableValue("id"));
    auto w_it = args->find(EncodableValue("width"));
    auto h_it = args->find(EncodableValue("height"));
    auto rgba_it = args->find(EncodableValue("rgba"));
    if (id_it == args->end() || w_it == args->end() || h_it == args->end() ||
        rgba_it == args->end()) {
      result->Error("BadArgs", "pushFrame missing fields");
      return;
    }
    int64_t id = getInt64(id_it->second);
    auto pit = texture_providers_.find(id);
    if (pit == texture_providers_.end()) {
      result->Error("UnknownTexture", "no such texture id");
      return;
    }
    auto* provider = pit->second;
    {
      std::lock_guard<std::mutex> lock(provider->mutex);
      if (auto* p = std::get_if<std::vector<uint8_t>>(&rgba_it->second)) {
        provider->rgba = std::move(*p);
      }
      provider->width = static_cast<int>(getInt64(w_it->second));
      provider->height = static_cast<int>(getInt64(h_it->second));
      provider->hasYuv = false;
    }
    FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
        texture_registrar_, id);
    result->Success();
    return;
  }
  if (call.method_name() == "pushFrameYuv") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (!args) {
      result->Error("BadArgs", "pushFrameYuv expects a map");
      return;
    }
    auto findKey = [&](const char* k) { return args->find(EncodableValue(k)); };
    auto id_it = findKey("id");
    auto w_it = findKey("width");
    auto h_it = findKey("height");
    auto f_it = findKey("format");
    auto y_it = findKey("y");
    if (id_it == args->end() || w_it == args->end() || h_it == args->end() ||
        f_it == args->end() || y_it == args->end()) {
      result->Error("BadArgs", "pushFrameYuv missing fields");
      return;
    }
    int64_t id = getInt64(id_it->second);
    auto pit = texture_providers_.find(id);
    if (pit == texture_providers_.end()) {
      result->Error("UnknownTexture", "no such texture id");
      return;
    }
    auto getPlane = [&](const char* k, std::vector<uint8_t>& out) {
      auto it = findKey(k);
      if (it == args->end()) return;
      // Move (not copy): the EncodableValue is dies after this call, and
      // a 1.5MB plane copy per frame was pure overhead on the platform
      // thread, competing with input/mouse dispatch.
      if (auto* p = std::get_if<std::vector<uint8_t>>(&it->second)) out = std::move(*p);
    };
    auto getIntOr = [&](const char* k, int64_t fallback) -> int64_t {
      auto it = findKey(k);
      return it == args->end() ? fallback : getInt64(it->second);
    };
    auto* provider = pit->second;
    {
      std::lock_guard<std::mutex> lock(provider->mutex);
      getPlane("y", provider->y);
      getPlane("u", provider->u);
      getPlane("v", provider->v);
      getPlane("uv", provider->uv);
      provider->width = static_cast<int>(getInt64(w_it->second));
      provider->height = static_cast<int>(getInt64(h_it->second));
      provider->format = static_cast<int>(getInt64(f_it->second));
      provider->yStride = static_cast<int>(getIntOr("yStride", 0));
      provider->uStride = static_cast<int>(getIntOr("uStride", 0));
      provider->vStride = static_cast<int>(getIntOr("vStride", 0));
      provider->uvStride = static_cast<int>(getIntOr("uvStride", 0));
      provider->hasYuv = true;
      provider->rgba.clear();
    }
    FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
        texture_registrar_, id);
    result->Success();
    return;
  }
  if (call.method_name() == "dispose") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (args) {
      auto id_it = args->find(EncodableValue("id"));
      if (id_it != args->end()) {
        int64_t id = getInt64(id_it->second);
        auto pit = texture_providers_.find(id);
        if (pit != texture_providers_.end()) {
          auto* provider = pit->second;
          texture_providers_.erase(pit);
          FlutterDesktopTextureRegistrarUnregisterExternalTexture(
              texture_registrar_, id, &FlutterWindow::TextureReleased,
              provider);
        }
      }
    }
    result->Success();
    return;
  }
  result->NotImplemented();
}

void FlutterWindow::OnDestroy() {
  texture_channel_.reset();
  texture_providers_.clear();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
