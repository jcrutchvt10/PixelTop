#include "flutter_window.h"

#include <flutter_plugin_registrar.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <cstring>
#include <optional>
#include <string>
#include <utility>
#if defined(_M_X64) || defined(__x86_64__) || defined(_M_IX86) || defined(__i386__)
#include <emmintrin.h>
#define ANDROIDEX_HAS_SSE2 1
#endif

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

    // Shell lifecycle + Explorer drag-and-drop bridge ("androidex/shell").
    shell_channel_ = std::make_unique<
        flutter::MethodChannel<flutter::EncodableValue>>(
        flutter_controller_->engine()->messenger(), "androidex/shell",
        &flutter::StandardMethodCodec::GetInstance());
    shell_channel_->SetMethodCallHandler(
        [this](const flutter::MethodCall<flutter::EncodableValue>& call,
               std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                   result) {
          if (call.method_name() == "confirmClose") {
            result->Success();
            if (GetHandle() != nullptr) {
              ::KillTimer(GetHandle(), 0xAD01);
              ::DestroyWindow(GetHandle());
            }
            return;
          }
          result->NotImplemented();
        });
    ::DragAcceptFiles(GetHandle(), TRUE);

    // Texture-mode raw PCM audio playback ("androidex/audio", 48kHz stereo S16LE).
    audio_channel_ = std::make_unique<
        flutter::MethodChannel<flutter::EncodableValue>>(
        flutter_controller_->engine()->messenger(), "androidex/audio",
        &flutter::StandardMethodCodec::GetInstance());
    audio_channel_->SetMethodCallHandler(
        [this](const flutter::MethodCall<flutter::EncodableValue>& call,
               std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                   result) {
          HandleAudioMethodCall(call, std::move(result));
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

void FlutterWindow::PixelBufferReleased(void* release_context) {
  delete static_cast<PixelBufferLease*>(release_context);
}

const FlutterDesktopPixelBuffer* FlutterWindow::TextureCopyCallback(
    size_t width, size_t height, void* user_data) {
  if (width == 0 || height == 0) {
    return nullptr;
  }
  auto* provider = static_cast<TextureProvider*>(user_data);
  std::unique_lock<std::mutex> lock(provider->mutex);
  const int sw = provider->width;
  const int sh = provider->height;
  if (sw <= 0 || sh <= 0) {
    return nullptr;
  }
  const int dw = static_cast<int>(width);
  const int dh = static_cast<int>(height);

  if (provider->hasYuv) {
    if (provider->yStride < sw ||
        provider->y.size() <
            static_cast<size_t>(sh) * static_cast<size_t>(provider->yStride)) {
      return nullptr;
    }
    const int cw = (sw + 1) >> 1;
    const int ch = (sh + 1) >> 1;
    if (provider->format == 23) {
      if (provider->uvStride < cw * 2 ||
          provider->uv.size() < static_cast<size_t>(ch) *
                                    static_cast<size_t>(provider->uvStride)) {
        return nullptr;
      }
    } else if (provider->format == 0 || provider->format == 13) {
      if (provider->uStride < cw || provider->vStride < cw ||
          provider->u.size() <
              static_cast<size_t>(ch) * static_cast<size_t>(provider->uStride) ||
          provider->v.size() <
              static_cast<size_t>(ch) * static_cast<size_t>(provider->vStride)) {
        return nullptr;
      }
    } else {
      return nullptr;
    }
  } else {
    if (provider->rgba.size() <
        static_cast<size_t>(sw) * static_cast<size_t>(sh) * 4) {
      return nullptr;
    }
  }

  const size_t needed = width * height * 4;
  if (provider->frameSeq != 0 &&
      provider->frameSeq == provider->lastConvertedSeq &&
      dw == provider->lastDw && dh == provider->lastDh &&
      provider->lastOutput && provider->lastOutput->size() == needed) {
    auto cached = provider->lastOutput;
    lock.unlock();
    auto* lease = new PixelBufferLease{std::move(cached)};
    provider->buffer.buffer = lease->buffer->data();
    provider->buffer.width = width;
    provider->buffer.height = height;
    provider->buffer.release_callback = &FlutterWindow::PixelBufferReleased;
    provider->buffer.release_context = lease;
    return &provider->buffer;
  }

  std::shared_ptr<std::vector<uint8_t>> out;
  for (auto& slot : provider->pool) {
    if (!slot) {
      slot = std::make_shared<std::vector<uint8_t>>();
      out = slot;
      break;
    }
    if (slot.use_count() == 1) {
      out = slot;
      break;
    }
  }
  if (!out) {
    out = std::make_shared<std::vector<uint8_t>>();
  }
  out->resize(needed);

  if (provider->hasYuv) {
    auto clamp8 = [](int v) -> uint8_t {
      return v < 0 ? 0 : (v > 255 ? 255 : static_cast<uint8_t>(v));
    };
    const bool nv12 = provider->format == 23;
    const uint8_t* yPlane = provider->y.data();
    const uint8_t* uPlane = provider->u.empty() ? nullptr : provider->u.data();
    const uint8_t* vPlane = provider->v.empty() ? nullptr : provider->v.data();
    const uint8_t* uvPlane = provider->uv.empty() ? nullptr : provider->uv.data();

    if (dw == sw && dh == sh) {
#ifdef ANDROIDEX_HAS_SSE2
      // 6-bit fixed-point BT.601 coefficients (exact quarter of 8-bit table)
      // with saturating 16-bit adds so intermediate sums never wrap int16.
      const __m128i v_zero = _mm_setzero_si128();
      const __m128i v_16 = _mm_set1_epi16(16);
      const __m128i v_128 = _mm_set1_epi16(128);
      const __m128i v_32 = _mm_set1_epi16(32);
      const __m128i v_75 = _mm_set1_epi16(75);
      const __m128i v_102 = _mm_set1_epi16(102);
      const __m128i v_m25 = _mm_set1_epi16(-25);
      const __m128i v_m52 = _mm_set1_epi16(-52);
      const __m128i v_129 = _mm_set1_epi16(129);
      const __m128i v_alpha = _mm_set1_epi8(static_cast<char>(0xFF));
#endif
      for (int dy = 0; dy < dh; dy++) {
        const uint8_t* yRow = yPlane + static_cast<size_t>(dy) * provider->yStride;
        const int cy = dy >> 1;
        const uint8_t* uRow = nv12 ? nullptr : uPlane + static_cast<size_t>(cy) * provider->uStride;
        const uint8_t* vRow = nv12 ? nullptr : vPlane + static_cast<size_t>(cy) * provider->vStride;
        const uint8_t* uvRow = nv12 ? uvPlane + static_cast<size_t>(cy) * provider->uvStride : nullptr;
        uint8_t* dst = out->data() + static_cast<size_t>(dy) * dw * 4;
        int dx = 0;
#ifdef ANDROIDEX_HAS_SSE2
        for (; dx + 7 < dw; dx += 8) {
          // Load 8 Y bytes -> 8x int16
          __m128i y8 = _mm_loadl_epi64(reinterpret_cast<const __m128i*>(yRow + dx));
          __m128i y16 = _mm_mullo_epi16(_mm_sub_epi16(_mm_unpacklo_epi8(y8, v_zero), v_16), v_75);
          __m128i d16, e16;
          if (nv12) {
            // 4 interleaved (U,V) pairs = 8 bytes
            const uint8_t* p = uvRow + static_cast<size_t>(dx);
            __m128i u4 = _mm_setr_epi16(p[0], p[0], p[2], p[2], p[4], p[4], p[6], p[6]);
            __m128i v4 = _mm_setr_epi16(p[1], p[1], p[3], p[3], p[5], p[5], p[7], p[7]);
            d16 = _mm_sub_epi16(u4, v_128);
            e16 = _mm_sub_epi16(v4, v_128);
          } else {
            const size_t cx = static_cast<size_t>(dx >> 1);
            __m128i u4 = _mm_setr_epi16(uRow[cx], uRow[cx], uRow[cx + 1], uRow[cx + 1],
                                        uRow[cx + 2], uRow[cx + 2], uRow[cx + 3], uRow[cx + 3]);
            __m128i v4 = _mm_setr_epi16(vRow[cx], vRow[cx], vRow[cx + 1], vRow[cx + 1],
                                        vRow[cx + 2], vRow[cx + 2], vRow[cx + 3], vRow[cx + 3]);
            d16 = _mm_sub_epi16(u4, v_128);
            e16 = _mm_sub_epi16(v4, v_128);
          }
          __m128i r16 = _mm_srai_epi16(_mm_adds_epi16(_mm_adds_epi16(y16, _mm_mullo_epi16(v_102, e16)), v_32), 6);
          __m128i g_chroma = _mm_adds_epi16(_mm_mullo_epi16(v_m25, d16), _mm_mullo_epi16(v_m52, e16));
          __m128i g16 = _mm_srai_epi16(_mm_adds_epi16(_mm_adds_epi16(y16, g_chroma), v_32), 6);
          __m128i b16 = _mm_srai_epi16(_mm_adds_epi16(_mm_adds_epi16(y16, _mm_mullo_epi16(v_129, d16)), v_32), 6);
          __m128i r8 = _mm_packus_epi16(r16, v_zero);
          __m128i g8 = _mm_packus_epi16(g16, v_zero);
          __m128i b8 = _mm_packus_epi16(b16, v_zero);
          __m128i rg = _mm_unpacklo_epi8(r8, g8);
          __m128i ba = _mm_unpacklo_epi8(b8, v_alpha);
          __m128i rgba0 = _mm_unpacklo_epi16(rg, ba);
          __m128i rgba1 = _mm_unpackhi_epi16(rg, ba);
          _mm_storeu_si128(reinterpret_cast<__m128i*>(dst), rgba0);
          _mm_storeu_si128(reinterpret_cast<__m128i*>(dst + 16), rgba1);
          dst += 32;
        }
#endif
        for (; dx + 1 < dw; dx += 2) {
          int d, e;
          if (nv12) {
            const size_t off = static_cast<size_t>(dx);
            d = uvRow[off] - 128;
            e = uvRow[off + 1] - 128;
          } else {
            const size_t cx = static_cast<size_t>(dx >> 1);
            d = uRow[cx] - 128;
            e = vRow[cx] - 128;
          }
          const int cr = 409 * e + 128;
          const int cg = -100 * d - 208 * e + 128;
          const int cb = 516 * d + 128;
          const int y0 = 298 * (yRow[dx] - 16);
          const int y1 = 298 * (yRow[dx + 1] - 16);
          dst[0] = clamp8((y0 + cr) >> 8);
          dst[1] = clamp8((y0 + cg) >> 8);
          dst[2] = clamp8((y0 + cb) >> 8);
          dst[3] = 255;
          dst[4] = clamp8((y1 + cr) >> 8);
          dst[5] = clamp8((y1 + cg) >> 8);
          dst[6] = clamp8((y1 + cb) >> 8);
          dst[7] = 255;
          dst += 8;
        }
        if (dx < dw) {
          const int c = yRow[dx] - 16;
          int d, e;
          if (nv12) {
            const size_t off = static_cast<size_t>(dx >> 1) * 2;
            d = uvRow[off] - 128;
            e = uvRow[off + 1] - 128;
          } else {
            d = uRow[dx >> 1] - 128;
            e = vRow[dx >> 1] - 128;
          }
          dst[0] = clamp8((298 * c + 409 * e + 128) >> 8);
          dst[1] = clamp8((298 * c - 100 * d - 208 * e + 128) >> 8);
          dst[2] = clamp8((298 * c + 516 * d + 128) >> 8);
          dst[3] = 255;
        }
      }
    } else {
      // Bilinear luma + nearest chroma. Nearest-neighbor scaling dropped
      // source pixels whenever display and window sizes differed (any DPI
      // scaling, mid-resize states) and read as blur; bilinear keeps text
      // legible at every zoom factor.
      if (provider->xBilCacheSw != sw || provider->xBilCacheDw != dw) {
        provider->x0Cache.resize(dw);
        provider->x1Cache.resize(dw);
        provider->wxCache.resize(dw);
        for (int x = 0; x < dw; x++) {
          int64_t fx = (((2 * static_cast<int64_t>(x) + 1) * sw) << 16) / (2 * dw) - (1 << 15);
          if (fx < 0) fx = 0;
          const int64_t maxFx = (static_cast<int64_t>(sw) - 1) << 16;
          if (fx > maxFx) fx = maxFx;
          const int bx = static_cast<int>(fx >> 16);
          provider->x0Cache[x] = bx;
          provider->x1Cache[x] = (bx + 1 < sw) ? bx + 1 : bx;
          provider->wxCache[x] = static_cast<int>((fx - (static_cast<int64_t>(bx) << 16)) >> 8);
        }
        provider->xBilCacheSw = sw;
        provider->xBilCacheDw = dw;
      }
      const int* x0s = provider->x0Cache.data();
      const int* x1s = provider->x1Cache.data();
      const int* wxs = provider->wxCache.data();
      for (int dy = 0; dy < dh; dy++) {
        int64_t fy = (((2 * static_cast<int64_t>(dy) + 1) * sh) << 16) / (2 * dh) - (1 << 15);
        if (fy < 0) fy = 0;
        const int64_t maxFy = (static_cast<int64_t>(sh) - 1) << 16;
        if (fy > maxFy) fy = maxFy;
        const int by = static_cast<int>(fy >> 16);
        const int y1 = (by + 1 < sh) ? by + 1 : by;
        const int wy = static_cast<int>((fy - (static_cast<int64_t>(by) << 16)) >> 8);
        const uint8_t* yRow0 = yPlane + static_cast<size_t>(by) * provider->yStride;
        const uint8_t* yRow1 = yPlane + static_cast<size_t>(y1) * provider->yStride;
        const int cy = by >> 1;
        const uint8_t* uRow = nv12 ? nullptr : uPlane + static_cast<size_t>(cy) * provider->uStride;
        const uint8_t* vRow = nv12 ? nullptr : vPlane + static_cast<size_t>(cy) * provider->vStride;
        const uint8_t* uvRow = nv12 ? uvPlane + static_cast<size_t>(cy) * provider->uvStride : nullptr;
        uint8_t* dst = out->data() + static_cast<size_t>(dy) * dw * 4;
        for (int dx = 0; dx < dw; dx++) {
          const int x0 = x0s[dx];
          const int x1 = x1s[dx];
          const int wx = wxs[dx];
          const int top = (yRow0[x0] * (256 - wx) + yRow0[x1] * wx) >> 8;
          const int bot = (yRow1[x0] * (256 - wx) + yRow1[x1] * wx) >> 8;
          const int c = ((top * (256 - wy) + bot * wy) >> 8) - 16;
          int d, e;
          if (nv12) {
            const size_t off = static_cast<size_t>(x0 >> 1) * 2;
            d = uvRow[off] - 128;
            e = uvRow[off + 1] - 128;
          } else {
            d = uRow[x0 >> 1] - 128;
            e = vRow[x0 >> 1] - 128;
          }
          dst[0] = clamp8((298 * c + 409 * e + 128) >> 8);
          dst[1] = clamp8((298 * c - 100 * d - 208 * e + 128) >> 8);
          dst[2] = clamp8((298 * c + 516 * d + 128) >> 8);
          dst[3] = 255;
          dst += 4;
        }
      }
    }
  } else if (dw == sw && dh == sh) {
    std::memcpy(out->data(), provider->rgba.data(), needed);
  } else {
    // Bilinear RGBA resample (same rationale as the YUV path).
    if (provider->xBilCacheSw != sw || provider->xBilCacheDw != dw) {
      provider->x0Cache.resize(dw);
      provider->x1Cache.resize(dw);
      provider->wxCache.resize(dw);
      for (int x = 0; x < dw; x++) {
        int64_t fx = (((2 * static_cast<int64_t>(x) + 1) * sw) << 16) / (2 * dw) - (1 << 15);
        if (fx < 0) fx = 0;
        const int64_t maxFx = (static_cast<int64_t>(sw) - 1) << 16;
        if (fx > maxFx) fx = maxFx;
        const int bx = static_cast<int>(fx >> 16);
        provider->x0Cache[x] = bx;
        provider->x1Cache[x] = (bx + 1 < sw) ? bx + 1 : bx;
        provider->wxCache[x] = static_cast<int>((fx - (static_cast<int64_t>(bx) << 16)) >> 8);
      }
      provider->xBilCacheSw = sw;
      provider->xBilCacheDw = dw;
    }
    const int* x0s = provider->x0Cache.data();
    const int* x1s = provider->x1Cache.data();
    const int* wxs = provider->wxCache.data();
    const uint8_t* rgbaPlane = provider->rgba.data();
    for (int y = 0; y < dh; y++) {
      int64_t fy = (((2 * static_cast<int64_t>(y) + 1) * sh) << 16) / (2 * dh) - (1 << 15);
      if (fy < 0) fy = 0;
      const int64_t maxFy = (static_cast<int64_t>(sh) - 1) << 16;
      if (fy > maxFy) fy = maxFy;
      const int by = static_cast<int>(fy >> 16);
      const int y1r = (by + 1 < sh) ? by + 1 : by;
      const int wy = static_cast<int>((fy - (static_cast<int64_t>(by) << 16)) >> 8);
      const size_t row0 = static_cast<size_t>(by) * static_cast<size_t>(sw) * 4;
      const size_t row1 = static_cast<size_t>(y1r) * static_cast<size_t>(sw) * 4;
      uint8_t* dst = out->data() + static_cast<size_t>(y) * static_cast<size_t>(dw) * 4;
      for (int x = 0; x < dw; x++) {
        const int x0 = x0s[x];
        const int x1 = x1s[x];
        const int wx = wxs[x];
        const uint8_t* p00 = rgbaPlane + row0 + static_cast<size_t>(x0) * 4;
        const uint8_t* p01 = rgbaPlane + row0 + static_cast<size_t>(x1) * 4;
        const uint8_t* p10 = rgbaPlane + row1 + static_cast<size_t>(x0) * 4;
        const uint8_t* p11 = rgbaPlane + row1 + static_cast<size_t>(x1) * 4;
        for (int k = 0; k < 4; k++) {
          const int top = (p00[k] * (256 - wx) + p01[k] * wx) >> 8;
          const int bot = (p10[k] * (256 - wx) + p11[k] * wx) >> 8;
          dst[k] = static_cast<uint8_t>((top * (256 - wy) + bot * wy) >> 8);
        }
        dst += 4;
      }
    }
  }

  provider->lastConvertedSeq = provider->frameSeq;
  provider->lastDw = dw;
  provider->lastDh = dh;
  provider->lastOutput = out;
  lock.unlock();

  auto* lease = new PixelBufferLease{std::move(out)};
  provider->buffer.buffer = lease->buffer->data();
  provider->buffer.width = width;
  provider->buffer.height = height;
  provider->buffer.release_callback = &FlutterWindow::PixelBufferReleased;
  provider->buffer.release_context = lease;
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
  if (call.method_name() == "createGpu") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (!args) {
      result->Success();
      return;
    }
    std::wstring engine_dir_w;
    std::string codec = "h264";
    auto dir_it = args->find(EncodableValue("engineDir"));
    if (dir_it != args->end()) {
      if (auto* s = std::get_if<std::string>(&dir_it->second)) {
        if (!s->empty()) {
          int wlen = ::MultiByteToWideChar(
              CP_UTF8, 0, s->c_str(), static_cast<int>(s->size()), nullptr, 0);
          if (wlen > 0) {
            engine_dir_w.resize(static_cast<size_t>(wlen));
            ::MultiByteToWideChar(CP_UTF8, 0, s->c_str(),
                                  static_cast<int>(s->size()),
                                  engine_dir_w.data(), wlen);
          }
        }
      }
    }
    auto codec_it = args->find(EncodableValue("codec"));
    if (codec_it != args->end()) {
      if (auto* s = std::get_if<std::string>(&codec_it->second)) {
        codec = *s;
      }
    }
    auto dec =
        GpuVideoDecoder::Create(texture_registrar_, engine_dir_w, codec);
    if (!dec) {
      result->Success();  // null -> Dart falls back cleanly to pixel-buffer
      return;
    }
    const int64_t id = dec->texture_id();
    gpu_decoders_[id] = std::move(dec);
    result->Success(EncodableValue(id));
    return;
  }
  if (call.method_name() == "pushPacket") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (!args) {
      result->Success(EncodableValue(false));
      return;
    }
    auto id_it = args->find(EncodableValue("id"));
    auto pkt_it = args->find(EncodableValue("packet"));
    if (id_it == args->end() || pkt_it == args->end()) {
      result->Success(EncodableValue(false));
      return;
    }
    const int64_t id = getInt64(id_it->second);
    auto git = gpu_decoders_.find(id);
    if (git == gpu_decoders_.end()) {
      result->Success(EncodableValue(false));
      return;
    }
    bool is_cfg = false;
    auto cfg_it = args->find(EncodableValue("config"));
    if (cfg_it != args->end()) {
      if (auto* b = std::get_if<bool>(&cfg_it->second)) is_cfg = *b;
    }
    bool ok = false;
    if (auto* bytes = std::get_if<std::vector<uint8_t>>(&pkt_it->second)) {
      ok = git->second->PushPacket(
          std::move(const_cast<std::vector<uint8_t>&>(*bytes)), is_cfg);
    }
    result->Success(EncodableValue(ok));
    return;
  }
  if (call.method_name() == "flushGpu") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (args) {
      auto id_it = args->find(EncodableValue("id"));
      if (id_it != args->end()) {
        auto git = gpu_decoders_.find(getInt64(id_it->second));
        if (git != gpu_decoders_.end()) git->second->Flush();
      }
    }
    result->Success();
    return;
  }
  if (call.method_name() == "setGpuPaused") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (args) {
      auto id_it = args->find(EncodableValue("id"));
      auto p_it = args->find(EncodableValue("paused"));
      if (id_it != args->end() && p_it != args->end()) {
        auto git = gpu_decoders_.find(getInt64(id_it->second));
        if (git != gpu_decoders_.end()) {
          if (auto* b = std::get_if<bool>(&p_it->second)) {
            git->second->SetPaused(*b);
          }
        }
      }
    }
    result->Success();
    return;
  }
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
        // EncodableValue is local to this method call and discarded on return;
        // const_cast enables an O(1) move instead of a 1.5+ MB copy.
        provider->rgba = std::move(const_cast<std::vector<uint8_t>&>(*p));
      }
      provider->width = static_cast<int>(getInt64(w_it->second));
      provider->height = static_cast<int>(getInt64(h_it->second));
      provider->hasYuv = false;
      provider->frameSeq++;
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
      // EncodableValue is local to this method call and discarded on return;
      // const_cast enables an actual O(1) move instead of a 1.5 MB copy.
      if (auto* p = std::get_if<std::vector<uint8_t>>(&it->second)) {
        out = std::move(const_cast<std::vector<uint8_t>&>(*p));
      }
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
      provider->frameSeq++;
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
        auto git = gpu_decoders_.find(id);
        if (git != gpu_decoders_.end()) {
          auto dec = std::move(git->second);
          gpu_decoders_.erase(git);
          GpuVideoDecoder::UnregisterAndDelete(texture_registrar_,
                                               std::move(dec));
          result->Success();
          return;
        }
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

void FlutterWindow::CloseAudioStream(AudioStream* stream) {
  if (!stream || !stream->handle) return;
  ::waveOutReset(stream->handle);
  for (auto& c : stream->chunks) {
    if (c->hdr.dwFlags & WHDR_PREPARED) {
      ::waveOutUnprepareHeader(stream->handle, &c->hdr, sizeof(WAVEHDR));
    }
  }
  stream->chunks.clear();
  ::waveOutClose(stream->handle);
  stream->handle = nullptr;
}

void FlutterWindow::HandleAudioMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  using flutter::EncodableValue;
  auto getInt64 = [](const EncodableValue& v) -> int64_t {
    if (auto* p = std::get_if<int64_t>(&v)) return *p;
    if (auto* p = std::get_if<int32_t>(&v)) return *p;
    return 0;
  };
  if (call.method_name() == "create") {
    WAVEFORMATEX fmt{};
    fmt.wFormatTag = WAVE_FORMAT_PCM;
    fmt.nChannels = 2;
    fmt.nSamplesPerSec = 48000;
    fmt.wBitsPerSample = 16;
    fmt.nBlockAlign = fmt.nChannels * fmt.wBitsPerSample / 8;
    fmt.nAvgBytesPerSec = fmt.nSamplesPerSec * fmt.nBlockAlign;
    HWAVEOUT hwo = nullptr;
    MMRESULT mm = ::waveOutOpen(&hwo, WAVE_MAPPER, &fmt, 0, 0, CALLBACK_NULL);
    if (mm != MMSYSERR_NOERROR || hwo == nullptr) {
      result->Error("AudioOpenFailed", "waveOutOpen failed");
      return;
    }
    auto stream = std::make_unique<AudioStream>();
    stream->handle = hwo;
    const int64_t id = next_audio_id_++;
    audio_streams_[id] = std::move(stream);
    result->Success(EncodableValue(id));
    return;
  }
  const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
  if (!args) {
    result->Error("BadArgs", "audio call expects a map");
    return;
  }
  auto id_it = args->find(EncodableValue("id"));
  if (id_it == args->end()) {
    result->Error("BadArgs", "missing id");
    return;
  }
  const int64_t id = getInt64(id_it->second);
  auto it = audio_streams_.find(id);
  if (it == audio_streams_.end()) {
    result->Success();
    return;
  }
  AudioStream* stream = it->second.get();
  if (call.method_name() == "pushPcm") {
    if (!stream->muted && stream->handle) {
      // Reclaim completed WAVEHDR chunks first.
      while (!stream->chunks.empty() &&
             (stream->chunks.front()->hdr.dwFlags & WHDR_DONE)) {
        auto& front = stream->chunks.front();
        ::waveOutUnprepareHeader(stream->handle, &front->hdr, sizeof(WAVEHDR));
        stream->chunks.pop_front();
      }
      // Cap queued chunks (~250ms) to bound latency.
      if (stream->chunks.size() < 16) {
        auto pcm_it = args->find(EncodableValue("pcm"));
        if (pcm_it != args->end()) {
          if (auto* bytes = std::get_if<std::vector<uint8_t>>(&pcm_it->second)) {
            if (!bytes->empty()) {
              auto chunk = std::make_unique<AudioStream::PendingChunk>();
              chunk->data = std::move(const_cast<std::vector<uint8_t>&>(*bytes));
              chunk->hdr.lpData = reinterpret_cast<LPSTR>(chunk->data.data());
              chunk->hdr.dwBufferLength = static_cast<DWORD>(chunk->data.size());
              if (::waveOutPrepareHeader(stream->handle, &chunk->hdr,
                                         sizeof(WAVEHDR)) == MMSYSERR_NOERROR) {
                if (::waveOutWrite(stream->handle, &chunk->hdr,
                                   sizeof(WAVEHDR)) == MMSYSERR_NOERROR) {
                  stream->chunks.push_back(std::move(chunk));
                } else {
                  ::waveOutUnprepareHeader(stream->handle, &chunk->hdr,
                                           sizeof(WAVEHDR));
                }
              }
            }
          }
        }
      }
    }
    result->Success();
    return;
  }
  if (call.method_name() == "setMuted") {
    auto m_it = args->find(EncodableValue("muted"));
    if (m_it != args->end()) {
      if (auto* b = std::get_if<bool>(&m_it->second)) {
        stream->muted = *b;
      }
    }
    result->Success();
    return;
  }
  if (call.method_name() == "dispose") {
    CloseAudioStream(stream);
    audio_streams_.erase(it);
    result->Success();
    return;
  }
  result->NotImplemented();
}

void FlutterWindow::OnDestroy() {
  audio_channel_.reset();
  for (auto& kv : audio_streams_) {
    CloseAudioStream(kv.second.get());
  }
  audio_streams_.clear();
  shell_channel_.reset();
  texture_channel_.reset();
  if (texture_registrar_ != nullptr) {
    for (auto& kv : gpu_decoders_) {
      GpuVideoDecoder::UnregisterAndDelete(texture_registrar_,
                                           std::move(kv.second));
    }
    for (const auto& kv : texture_providers_) {
      FlutterDesktopTextureRegistrarUnregisterExternalTexture(
          texture_registrar_, kv.first, &FlutterWindow::TextureReleased,
          kv.second);
    }
  }
  gpu_decoders_.clear();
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
    case WM_DROPFILES: {
      HDROP hdrop = reinterpret_cast<HDROP>(wparam);
      const UINT count = ::DragQueryFileW(hdrop, 0xFFFFFFFF, nullptr, 0);
      flutter::EncodableList paths;
      for (UINT i = 0; i < count; ++i) {
        const UINT len = ::DragQueryFileW(hdrop, i, nullptr, 0);
        if (len == 0) continue;
        std::wstring wide(len + 1, L'\0');
        ::DragQueryFileW(hdrop, i, wide.data(), len + 1);
        wide.resize(len);
        const int utf8_len = ::WideCharToMultiByte(
            CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()), nullptr, 0,
            nullptr, nullptr);
        if (utf8_len > 0) {
          std::string utf8(static_cast<size_t>(utf8_len), '\0');
          ::WideCharToMultiByte(CP_UTF8, 0, wide.c_str(),
                                static_cast<int>(wide.size()), utf8.data(),
                                utf8_len, nullptr, nullptr);
          paths.emplace_back(std::move(utf8));
        }
      }
      ::DragFinish(hdrop);
      if (!paths.empty() && shell_channel_) {
        shell_channel_->InvokeMethod(
            "filesDropped",
            std::make_unique<flutter::EncodableValue>(std::move(paths)));
      }
      return 0;
    }
    case WM_CLOSE: {
      if (!close_requested_ && shell_channel_) {
        close_requested_ = true;
        shell_channel_->InvokeMethod("closeRequested", nullptr);
        // Backstop timer so the window always closes even if Dart hangs.
        ::SetTimer(hwnd, 0xAD01, 1500, nullptr);
        return 0;
      }
      break;
    }
    case WM_TIMER: {
      if (wparam == 0xAD01) {
        ::KillTimer(hwnd, 0xAD01);
        ::DestroyWindow(hwnd);
        return 0;
      }
      break;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
