#include "gpu_video_decoder.h"

#include <cstring>
#include <utility>

namespace {

using Microsoft::WRL::ComPtr;

// FFmpeg C API function pointer signatures (FFmpeg 8.0: avcodec-63, avutil-61).
using FnAvcodecVersion = uint32_t (*)();
using FnAvcodecFindDecoderByName = void* (*)(const char* name);
using FnAvcodecAllocContext3 = void* (*)(const void* codec);
using FnAvcodecOpen2 = int (*)(void* ctx, const void* codec, void** options);
using FnAvcodecSendPacket = int (*)(void* ctx, const void* pkt);
using FnAvcodecReceiveFrame = int (*)(void* ctx, void* frame);
using FnAvcodecFlushBuffers = void (*)(void* ctx);
using FnAvcodecFreeContext = void (*)(void** ctx);
using FnAvPacketAlloc = void* (*)();
using FnAvPacketUnref = void (*)(void* pkt);
using FnAvPacketFree = void (*)(void** pkt);
using FnAvNewPacket = int (*)(void* pkt, int size);
using FnAvFrameAlloc = void* (*)();
using FnAvFrameUnref = void (*)(void* frame);
using FnAvFrameFree = void (*)(void** frame);
using FnAvHwdeviceCtxCreate = int (*)(void** device_ctx, int type,
                                      const char* device, void* opts,
                                      int flags);
using FnAvBufferRef = void* (*)(void* buf);
using FnAvBufferUnref = void (*)(void** buf);
using FnAvGetPixFmt = int (*)(const char* name);

constexpr uint32_t kExpectedAvcodecMajor = 63;
constexpr size_t kCodecCtxHwDeviceCtxOffset = 560;
constexpr int kHwDeviceTypeD3d11va = 7;
constexpr int kAverrorEagain = -11;

struct FfmpegApi {
  bool loaded = false;
  FnAvcodecVersion avcodec_version = nullptr;
  FnAvcodecFindDecoderByName avcodec_find_decoder_by_name = nullptr;
  FnAvcodecAllocContext3 avcodec_alloc_context3 = nullptr;
  FnAvcodecOpen2 avcodec_open2 = nullptr;
  FnAvcodecSendPacket avcodec_send_packet = nullptr;
  FnAvcodecReceiveFrame avcodec_receive_frame = nullptr;
  FnAvcodecFlushBuffers avcodec_flush_buffers = nullptr;
  FnAvcodecFreeContext avcodec_free_context = nullptr;
  FnAvPacketAlloc av_packet_alloc = nullptr;
  FnAvPacketUnref av_packet_unref = nullptr;
  FnAvPacketFree av_packet_free = nullptr;
  FnAvNewPacket av_new_packet = nullptr;
  FnAvFrameAlloc av_frame_alloc = nullptr;
  FnAvFrameUnref av_frame_unref = nullptr;
  FnAvFrameFree av_frame_free = nullptr;
  FnAvHwdeviceCtxCreate av_hwdevice_ctx_create = nullptr;
  FnAvBufferRef av_buffer_ref = nullptr;
  FnAvBufferUnref av_buffer_unref = nullptr;
  FnAvGetPixFmt av_get_pix_fmt = nullptr;
};

std::mutex g_ffmpeg_mutex;
FfmpegApi g_ffmpeg;

const FfmpegApi* LoadFfmpeg(const std::wstring& engine_dir) {
  std::lock_guard<std::mutex> lock(g_ffmpeg_mutex);
  if (g_ffmpeg.loaded) {
    return &g_ffmpeg;
  }
  const std::wstring base =
      engine_dir.empty() ? L"" : (engine_dir + L"\\");
  HMODULE avutil = ::LoadLibraryW((base + L"avutil-61.dll").c_str());
  ::LoadLibraryW((base + L"swresample-7.dll").c_str());
  HMODULE avcodec = ::LoadLibraryW((base + L"avcodec-63.dll").c_str());
  if (!avutil || !avcodec) {
    return nullptr;
  }

  auto sym = [](HMODULE m, const char* name) -> FARPROC {
    return ::GetProcAddress(m, name);
  };

  g_ffmpeg.avcodec_version =
      reinterpret_cast<FnAvcodecVersion>(sym(avcodec, "avcodec_version"));
  g_ffmpeg.avcodec_find_decoder_by_name =
      reinterpret_cast<FnAvcodecFindDecoderByName>(
          sym(avcodec, "avcodec_find_decoder_by_name"));
  g_ffmpeg.avcodec_alloc_context3 = reinterpret_cast<FnAvcodecAllocContext3>(
      sym(avcodec, "avcodec_alloc_context3"));
  g_ffmpeg.avcodec_open2 =
      reinterpret_cast<FnAvcodecOpen2>(sym(avcodec, "avcodec_open2"));
  g_ffmpeg.avcodec_send_packet = reinterpret_cast<FnAvcodecSendPacket>(
      sym(avcodec, "avcodec_send_packet"));
  g_ffmpeg.avcodec_receive_frame = reinterpret_cast<FnAvcodecReceiveFrame>(
      sym(avcodec, "avcodec_receive_frame"));
  g_ffmpeg.avcodec_flush_buffers = reinterpret_cast<FnAvcodecFlushBuffers>(
      sym(avcodec, "avcodec_flush_buffers"));
  g_ffmpeg.avcodec_free_context = reinterpret_cast<FnAvcodecFreeContext>(
      sym(avcodec, "avcodec_free_context"));
  g_ffmpeg.av_packet_alloc =
      reinterpret_cast<FnAvPacketAlloc>(sym(avcodec, "av_packet_alloc"));
  g_ffmpeg.av_packet_unref =
      reinterpret_cast<FnAvPacketUnref>(sym(avcodec, "av_packet_unref"));
  g_ffmpeg.av_packet_free =
      reinterpret_cast<FnAvPacketFree>(sym(avcodec, "av_packet_free"));
  g_ffmpeg.av_new_packet =
      reinterpret_cast<FnAvNewPacket>(sym(avcodec, "av_new_packet"));
  g_ffmpeg.av_frame_alloc =
      reinterpret_cast<FnAvFrameAlloc>(sym(avutil, "av_frame_alloc"));
  g_ffmpeg.av_frame_unref =
      reinterpret_cast<FnAvFrameUnref>(sym(avutil, "av_frame_unref"));
  g_ffmpeg.av_frame_free =
      reinterpret_cast<FnAvFrameFree>(sym(avutil, "av_frame_free"));
  g_ffmpeg.av_hwdevice_ctx_create = reinterpret_cast<FnAvHwdeviceCtxCreate>(
      sym(avutil, "av_hwdevice_ctx_create"));
  g_ffmpeg.av_buffer_ref =
      reinterpret_cast<FnAvBufferRef>(sym(avutil, "av_buffer_ref"));
  g_ffmpeg.av_buffer_unref =
      reinterpret_cast<FnAvBufferUnref>(sym(avutil, "av_buffer_unref"));
  g_ffmpeg.av_get_pix_fmt =
      reinterpret_cast<FnAvGetPixFmt>(sym(avutil, "av_get_pix_fmt"));

  if (!g_ffmpeg.avcodec_version || !g_ffmpeg.avcodec_find_decoder_by_name ||
      !g_ffmpeg.avcodec_alloc_context3 || !g_ffmpeg.avcodec_open2 ||
      !g_ffmpeg.avcodec_send_packet || !g_ffmpeg.avcodec_receive_frame ||
      !g_ffmpeg.avcodec_flush_buffers || !g_ffmpeg.avcodec_free_context ||
      !g_ffmpeg.av_packet_alloc || !g_ffmpeg.av_packet_unref ||
      !g_ffmpeg.av_packet_free || !g_ffmpeg.av_new_packet ||
      !g_ffmpeg.av_frame_alloc || !g_ffmpeg.av_frame_unref ||
      !g_ffmpeg.av_frame_free || !g_ffmpeg.av_hwdevice_ctx_create ||
      !g_ffmpeg.av_buffer_ref || !g_ffmpeg.av_buffer_unref ||
      !g_ffmpeg.av_get_pix_fmt) {
    return nullptr;
  }
  if ((g_ffmpeg.avcodec_version() >> 16) != kExpectedAvcodecMajor) {
    return nullptr;
  }
  g_ffmpeg.loaded = true;
  return &g_ffmpeg;
}

}  // namespace

std::unique_ptr<GpuVideoDecoder> GpuVideoDecoder::Create(
    FlutterDesktopTextureRegistrarRef registrar,
    const std::wstring& engine_dir,
    const std::string& codec_name) {
  if (!registrar) return nullptr;
  const FfmpegApi* ff = LoadFfmpeg(engine_dir);
  if (!ff) return nullptr;

  const int d3d11_fmt = ff->av_get_pix_fmt("d3d11");
  if (d3d11_fmt < 0) return nullptr;

  const char* normalized = "h264";
  if (codec_name == "h265" || codec_name == "hevc") {
    normalized = "hevc";
  } else if (codec_name == "av1") {
    normalized = "av1";
  }

  void* codec = ff->avcodec_find_decoder_by_name(normalized);
  if (!codec) return nullptr;

  // Use nullptr adapter so D3D11CreateDevice picks the exact default adapter
  // Windows assigned to this process (matching Flutter/ANGLE's D3D11 device,
  // which is required for DXGI shared-handle interop on dual-GPU laptops).
  void* hw_dev_ctx = nullptr;
  if (ff->av_hwdevice_ctx_create(&hw_dev_ctx, kHwDeviceTypeD3d11va, nullptr,
                                 nullptr, 0) != 0 ||
      !hw_dev_ctx) {
    return nullptr;
  }

  void* ctx = ff->avcodec_alloc_context3(codec);
  if (!ctx) {
    ff->av_buffer_unref(&hw_dev_ctx);
    return nullptr;
  }

  *reinterpret_cast<void**>(static_cast<uint8_t*>(ctx) +
                            kCodecCtxHwDeviceCtxOffset) =
      ff->av_buffer_ref(hw_dev_ctx);
  ff->av_buffer_unref(&hw_dev_ctx);

  if (ff->avcodec_open2(ctx, codec, nullptr) < 0) {
    ff->avcodec_free_context(&ctx);
    return nullptr;
  }

  auto dec = std::unique_ptr<GpuVideoDecoder>(new GpuVideoDecoder());
  dec->registrar_ = registrar;
  dec->codec_ctx_ = ctx;
  dec->packet_ = ff->av_packet_alloc();
  dec->frame_ = ff->av_frame_alloc();
  dec->next_frame_ = ff->av_frame_alloc();
  dec->d3d11_pix_fmt_ = d3d11_fmt;
  if (!dec->packet_ || !dec->frame_ || !dec->next_frame_) {
    return nullptr;
  }

  FlutterDesktopTextureInfo info{};
  info.type = kFlutterDesktopGpuSurfaceTexture;
  info.gpu_surface_config.struct_size =
      sizeof(FlutterDesktopGpuSurfaceTextureConfig);
  info.gpu_surface_config.type =
      kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle;
  info.gpu_surface_config.callback = &GpuVideoDecoder::GpuSurfaceCallback;
  info.gpu_surface_config.user_data = dec.get();

  const int64_t id =
      FlutterDesktopTextureRegistrarRegisterExternalTexture(registrar, &info);
  if (id < 0) {
    return nullptr;
  }
  dec->texture_id_ = id;
  dec->worker_ = std::thread(&GpuVideoDecoder::DecodeLoop, dec.get());
  return dec;
}

GpuVideoDecoder::~GpuVideoDecoder() {
  {
    std::lock_guard<std::mutex> lock(queue_mutex_);
    stop_ = true;
  }
  queue_cv_.notify_all();
  if (worker_.joinable()) {
    worker_.join();
  }
  if (g_ffmpeg.loaded) {
    if (packet_) {
      g_ffmpeg.av_packet_unref(packet_);
      g_ffmpeg.av_packet_free(&packet_);
    }
    if (frame_) {
      g_ffmpeg.av_frame_unref(frame_);
      g_ffmpeg.av_frame_free(&frame_);
    }
    if (next_frame_) {
      g_ffmpeg.av_frame_unref(next_frame_);
      g_ffmpeg.av_frame_free(&next_frame_);
    }
    if (codec_ctx_) {
      g_ffmpeg.avcodec_free_context(&codec_ctx_);
    }
  }
}

void GpuVideoDecoder::TextureUnregistered(void* user_data) {
  delete static_cast<GpuVideoDecoder*>(user_data);
}

void GpuVideoDecoder::UnregisterAndDelete(
    FlutterDesktopTextureRegistrarRef registrar,
    std::unique_ptr<GpuVideoDecoder> decoder) {
  if (!decoder) return;
  {
    std::lock_guard<std::mutex> lock(decoder->queue_mutex_);
    decoder->stop_ = true;
  }
  decoder->queue_cv_.notify_all();
  if (decoder->worker_.joinable()) {
    decoder->worker_.join();
  }
  const int64_t id = decoder->texture_id_;
  if (registrar && id >= 0) {
    GpuVideoDecoder* raw = decoder.release();
    FlutterDesktopTextureRegistrarUnregisterExternalTexture(
        registrar, id, &GpuVideoDecoder::TextureUnregistered, raw);
  }
}

bool GpuVideoDecoder::PushPacket(std::vector<uint8_t> data, bool is_config) {
  if (data.empty()) return true;
  std::lock_guard<std::mutex> lock(queue_mutex_);
  if (stop_) return false;
  if (!is_config && queue_.size() >= kMaxQueueDepth) {
    return false;
  }
  queue_.push_back(QueuedPacket{std::move(data), is_config, generation_});
  queue_cv_.notify_one();
  return true;
}

void GpuVideoDecoder::Flush() {
  std::lock_guard<std::mutex> lock(queue_mutex_);
  generation_++;
  queue_.clear();
  flush_requested_ = true;
  queue_cv_.notify_one();
}

void GpuVideoDecoder::SetPaused(bool paused) {
  std::lock_guard<std::mutex> lock(queue_mutex_);
  paused_ = paused;
  if (paused) {
    queue_.clear();
  }
}

void GpuVideoDecoder::SurfaceReleased(void* release_context) {
  auto* lease = static_cast<SlotLease*>(release_context);
  if (lease) {
    if (lease->slot) {
      lease->slot->leases.fetch_sub(1, std::memory_order_release);
    }
    delete lease;
  }
}

const FlutterDesktopGpuSurfaceDescriptor* GpuVideoDecoder::GpuSurfaceCallback(
    size_t /*width*/, size_t /*height*/, void* user_data) {
  auto* self = static_cast<GpuVideoDecoder*>(user_data);
  std::lock_guard<std::mutex> lock(self->surface_mutex_);
  if (self->published_slot_ < 0 || self->published_slot_ >= kRingSize) {
    return nullptr;
  }
  auto& slot = self->slots_[self->published_slot_];
  if (!slot || !slot->shared_handle || slot->width <= 0 || slot->height <= 0) {
    return nullptr;
  }
  slot->leases.fetch_add(1, std::memory_order_acquire);
  auto* lease = new SlotLease{slot};
  self->descriptor_.struct_size = sizeof(FlutterDesktopGpuSurfaceDescriptor);
  self->descriptor_.handle = slot->shared_handle;
  self->descriptor_.width = static_cast<size_t>(slot->width);
  self->descriptor_.height = static_cast<size_t>(slot->height);
  self->descriptor_.visible_width = static_cast<size_t>(slot->width);
  self->descriptor_.visible_height = static_cast<size_t>(slot->height);
  self->descriptor_.format = kFlutterDesktopPixelFormatBGRA8888;
  self->descriptor_.release_callback = &GpuVideoDecoder::SurfaceReleased;
  self->descriptor_.release_context = lease;
  return &self->descriptor_;
}

void GpuVideoDecoder::DecodeLoop() {
  const FfmpegApi& ff = g_ffmpeg;
  while (true) {
    QueuedPacket pkt;
    bool do_flush = false;
    bool is_paused = false;
    {
      std::unique_lock<std::mutex> lock(queue_mutex_);
      queue_cv_.wait(lock, [this] {
        return stop_ || flush_requested_ || !queue_.empty();
      });
      if (stop_) return;
      if (flush_requested_) {
        flush_requested_ = false;
        do_flush = true;
      }
      is_paused = paused_;
      if (!do_flush && !queue_.empty()) {
        pkt = std::move(queue_.front());
        queue_.pop_front();
      }
    }

    if (do_flush) {
      ff.avcodec_flush_buffers(codec_ctx_);
      continue;
    }
    if (pkt.data.empty()) continue;

    ff.av_packet_unref(packet_);
    if (ff.av_new_packet(packet_, static_cast<int>(pkt.data.size())) < 0) {
      continue;
    }
    // AVPacket.data is at byte offset 24 (after buf, pts, dts).
    uint8_t* dst = reinterpret_cast<uint8_t*>(
        reinterpret_cast<uint64_t*>(packet_)[3]);
    std::memcpy(dst, pkt.data.data(), pkt.data.size());

    int send_rc = ff.avcodec_send_packet(codec_ctx_, packet_);
    if (send_rc == kAverrorEagain) {
      while (ff.avcodec_receive_frame(codec_ctx_, next_frame_) >= 0) {
        ff.av_frame_unref(next_frame_);
      }
      send_rc = ff.avcodec_send_packet(codec_ctx_, packet_);
    }
    if (send_rc < 0) continue;

    if (ff.avcodec_receive_frame(codec_ctx_, frame_) < 0) {
      ff.av_frame_unref(frame_);
      continue;
    }
    // Drain to newest decoded frame so multi-frame bursts add zero latency.
    while (ff.avcodec_receive_frame(codec_ctx_, next_frame_) >= 0) {
      ff.av_frame_unref(frame_);
      std::swap(frame_, next_frame_);
    }
    ff.av_frame_unref(next_frame_);

    if (!is_paused) {
      ProcessDecodedFrame(frame_);
    }
    ff.av_frame_unref(frame_);
  }
}

bool GpuVideoDecoder::EnsureVideoProcessor(ID3D11Texture2D* src_tex,
                                           int visible_w, int visible_h) {
  if (!src_tex || visible_w <= 0 || visible_h <= 0) return false;
  D3D11_TEXTURE2D_DESC src_desc{};
  src_tex->GetDesc(&src_desc);
  if (src_desc.Width == 0 || src_desc.Height == 0) return false;

  if (!d3d_device_) {
    src_tex->GetDevice(&d3d_device_);
    if (!d3d_device_) return false;
    d3d_device_->GetImmediateContext(&d3d_context_);
    if (!d3d_context_) return false;
    ComPtr<ID3D10Multithread> mt;
    if (SUCCEEDED(d3d_device_.As(&mt)) && mt) {
      mt->SetMultithreadProtected(TRUE);
    }
    if (FAILED(d3d_device_.As(&video_device_)) || !video_device_) {
      return false;
    }
    if (FAILED(d3d_context_.As(&video_context_)) || !video_context_) {
      return false;
    }
  }

  if (vp_ && vp_enum_ && vp_in_w_ == src_desc.Width &&
      vp_in_h_ == src_desc.Height && vp_out_w_ == visible_w &&
      vp_out_h_ == visible_h) {
    return true;
  }

  vp_.Reset();
  vp_enum_.Reset();

  D3D11_VIDEO_PROCESSOR_CONTENT_DESC content_desc{};
  content_desc.InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE;
  content_desc.InputWidth = src_desc.Width;
  content_desc.InputHeight = src_desc.Height;
  content_desc.OutputWidth = static_cast<UINT>(visible_w);
  content_desc.OutputHeight = static_cast<UINT>(visible_h);
  content_desc.Usage = D3D11_VIDEO_USAGE_OPTIMAL_SPEED;

  if (FAILED(video_device_->CreateVideoProcessorEnumerator(&content_desc,
                                                           &vp_enum_)) ||
      !vp_enum_) {
    return false;
  }
  if (FAILED(video_device_->CreateVideoProcessor(vp_enum_.Get(), 0, &vp_)) ||
      !vp_) {
    return false;
  }

  std::shared_ptr<SharedSlot> new_slots[kRingSize];
  for (int i = 0; i < kRingSize; ++i) {
    auto slot = std::make_shared<SharedSlot>();
    D3D11_TEXTURE2D_DESC out_desc{};
    out_desc.Width = static_cast<UINT>(visible_w);
    out_desc.Height = static_cast<UINT>(visible_h);
    out_desc.MipLevels = 1;
    out_desc.ArraySize = 1;
    out_desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    out_desc.SampleDesc.Count = 1;
    out_desc.Usage = D3D11_USAGE_DEFAULT;
    out_desc.BindFlags =
        D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
    out_desc.MiscFlags = D3D11_RESOURCE_MISC_SHARED;

    if (FAILED(d3d_device_->CreateTexture2D(&out_desc, nullptr,
                                            &slot->texture)) ||
        !slot->texture) {
      return false;
    }

    ComPtr<IDXGIResource> dxgi_res;
    if (FAILED(slot->texture.As(&dxgi_res)) || !dxgi_res ||
        FAILED(dxgi_res->GetSharedHandle(&slot->shared_handle)) ||
        !slot->shared_handle) {
      return false;
    }

    D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC ov_desc{};
    ov_desc.ViewDimension = D3D11_VPOV_DIMENSION_TEXTURE2D;
    ov_desc.Texture2D.MipSlice = 0;
    if (FAILED(video_device_->CreateVideoProcessorOutputView(
            slot->texture.Get(), vp_enum_.Get(), &ov_desc, &slot->out_view)) ||
        !slot->out_view) {
      return false;
    }
    slot->width = visible_w;
    slot->height = visible_h;
    new_slots[i] = std::move(slot);
  }

  {
    std::lock_guard<std::mutex> lock(surface_mutex_);
    for (int i = 0; i < kRingSize; ++i) {
      slots_[i] = std::move(new_slots[i]);
    }
    published_slot_ = -1;
  }

  vp_in_w_ = src_desc.Width;
  vp_in_h_ = src_desc.Height;
  vp_out_w_ = visible_w;
  vp_out_h_ = visible_h;
  return true;
}

bool GpuVideoDecoder::ProcessDecodedFrame(void* av_frame) {
  // AVFrame prefix (stable across FFmpeg 6/7/8):
  // data[0] @0, data[1] @8, width @104 (int32[26]), height @108 (int32[27]),
  // format @116 (int32[29]).
  const auto* ptrs = static_cast<void* const*>(av_frame);
  const auto* ints = static_cast<const int32_t*>(av_frame);
  const int width = ints[26];
  const int height = ints[27];
  const int format = ints[29];
  if (width <= 0 || height <= 0 || format != d3d11_pix_fmt_ || !ptrs[0]) {
    return false;
  }

  auto* src_tex = static_cast<ID3D11Texture2D*>(ptrs[0]);
  const UINT slice =
      static_cast<UINT>(reinterpret_cast<intptr_t>(ptrs[1]));

  if (!EnsureVideoProcessor(src_tex, width, height)) {
    return false;
  }

  D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC iv_desc{};
  iv_desc.FourCC = 0;
  iv_desc.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
  iv_desc.Texture2D.MipSlice = 0;
  iv_desc.Texture2D.ArraySlice = slice;

  ComPtr<ID3D11VideoProcessorInputView> in_view;
  if (FAILED(video_device_->CreateVideoProcessorInputView(
          src_tex, vp_enum_.Get(), &iv_desc, &in_view)) ||
      !in_view) {
    return false;
  }

  // Pick a ring slot that is neither currently published nor actively leased
  // by Flutter's raster thread.
  int target_slot = 0;
  std::shared_ptr<SharedSlot> slot;
  {
    std::lock_guard<std::mutex> lock(surface_mutex_);
    target_slot = (published_slot_ + 1) % kRingSize;
    for (int tries = 0; tries < kRingSize; ++tries) {
      int candidate = (published_slot_ + 1 + tries) % kRingSize;
      if (slots_[candidate] &&
          slots_[candidate]->leases.load(std::memory_order_acquire) == 0) {
        target_slot = candidate;
        break;
      }
    }
    slot = slots_[target_slot];
  }
  if (!slot) return false;

  RECT rect{0, 0, width, height};
  video_context_->VideoProcessorSetStreamSourceRect(vp_.Get(), 0, TRUE, &rect);
  video_context_->VideoProcessorSetStreamDestRect(vp_.Get(), 0, TRUE, &rect);
  video_context_->VideoProcessorSetOutputTargetRect(vp_.Get(), TRUE, &rect);

  D3D11_VIDEO_PROCESSOR_STREAM stream{};
  stream.Enable = TRUE;
  stream.pInputSurface = in_view.Get();

  if (FAILED(video_context_->VideoProcessorBlt(
          vp_.Get(), slot->out_view.Get(), 0, 1, &stream))) {
    return false;
  }
  // Ensure GPU commands are flushed so ANGLE observes the rendered BGRA frame
  // when opening/sampling the DXGI shared handle.
  d3d_context_->Flush();

  {
    std::lock_guard<std::mutex> lock(surface_mutex_);
    published_slot_ = target_slot;
  }
  frames_decoded_.fetch_add(1, std::memory_order_relaxed);
  FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
      registrar_, texture_id_);
  return true;
}
