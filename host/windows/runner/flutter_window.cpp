#include "flutter_window.h"

#include <flutter_plugin_registrar.h>
#include <flutter/standard_method_codec.h>

#include <optional>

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
  if (provider->rgba.empty() || provider->width <= 0 || provider->height <= 0 ||
      width == 0 || height == 0) {
    provider->buffer.buffer = nullptr;
    provider->buffer.width = 0;
    provider->buffer.height = 0;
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
      provider->rgba = std::get<std::vector<uint8_t>>(rgba_it->second);
      provider->width = static_cast<int>(getInt64(w_it->second));
      provider->height = static_cast<int>(getInt64(h_it->second));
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
