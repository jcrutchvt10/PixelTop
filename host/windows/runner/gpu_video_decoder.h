#ifndef RUNNER_GPU_VIDEO_DECODER_H_
#define RUNNER_GPU_VIDEO_DECODER_H_

#include <d3d11.h>
#include <d3d11_4.h>
#include <dxgi.h>
#include <flutter_texture_registrar.h>
#include <wrl/client.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

// Zero-copy D3D11VA hardware video decoder -> ID3D11VideoProcessor NV12->BGRA
// -> DXGI shared texture handle (kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle).
//
// Decodes H.264/HEVC/AV1 packets on a dedicated background thread using the
// bundled FFmpeg DLLs (avcodec-63 / avutil-61) on the process's default DXGI
// adapter (matching Flutter/ANGLE's D3D11 device) and publishes shared BGRA
// surfaces directly to Flutter's GPU texture registrar without copying YUV or
// RGBA pixels through CPU memory.
class GpuVideoDecoder {
 public:
  // Creates and starts a GPU decoder + registers a Flutter GPU surface texture.
  // Returns nullptr if FFmpeg DLLs or D3D11VA hardware decode cannot initialize
  // (caller then falls back cleanly to the CPU/pixel-buffer path).
  static std::unique_ptr<GpuVideoDecoder> Create(
      FlutterDesktopTextureRegistrarRef registrar,
      const std::wstring& engine_dir,
      const std::string& codec_name);

  ~GpuVideoDecoder();

  GpuVideoDecoder(const GpuVideoDecoder&) = delete;
  GpuVideoDecoder& operator=(const GpuVideoDecoder&) = delete;

  int64_t texture_id() const { return texture_id_; }

  // Enqueues an encoded Annex-B NAL packet. Returns false if the bounded
  // decode queue is full (caller should shed via RESET_VIDEO).
  bool PushPacket(std::vector<uint8_t> data, bool is_config);

  // Drops queued packets and flushes the hardware decoder state.
  void Flush();

  void SetPaused(bool paused);

  uint64_t frames_decoded() const {
    return frames_decoded_.load(std::memory_order_relaxed);
  }

  // Shuts down the worker thread and unregisters the Flutter texture.
  // Must be called before deleting or via UnregisterAndDelete().
  static void UnregisterAndDelete(FlutterDesktopTextureRegistrarRef registrar,
                                  std::unique_ptr<GpuVideoDecoder> decoder);

 private:
  GpuVideoDecoder() = default;

  struct SharedSlot {
    Microsoft::WRL::ComPtr<ID3D11Texture2D> texture;
    Microsoft::WRL::ComPtr<ID3D11VideoProcessorOutputView> out_view;
    HANDLE shared_handle = nullptr;
    int width = 0;
    int height = 0;
    std::atomic<int> leases{0};
  };

  struct QueuedPacket {
    std::vector<uint8_t> data;
    bool is_config = false;
    uint64_t generation = 0;
  };

  struct SlotLease {
    std::shared_ptr<SharedSlot> slot;
  };

  static const FlutterDesktopGpuSurfaceDescriptor* GpuSurfaceCallback(
      size_t width, size_t height, void* user_data);
  static void SurfaceReleased(void* release_context);
  static void TextureUnregistered(void* user_data);

  void DecodeLoop();
  bool ProcessDecodedFrame(void* av_frame);
  bool EnsureVideoProcessor(ID3D11Texture2D* src_tex, int visible_w,
                            int visible_h);

  FlutterDesktopTextureRegistrarRef registrar_ = nullptr;
  int64_t texture_id_ = -1;

  // FFmpeg opaque handles (owned by this instance, freed on worker exit).
  void* codec_ctx_ = nullptr;
  void* packet_ = nullptr;
  void* frame_ = nullptr;
  void* next_frame_ = nullptr;
  int d3d11_pix_fmt_ = -1;

  // D3D11 video processor state (owned by worker thread, slots shared via mutex).
  Microsoft::WRL::ComPtr<ID3D11Device> d3d_device_;
  Microsoft::WRL::ComPtr<ID3D11DeviceContext> d3d_context_;
  Microsoft::WRL::ComPtr<ID3D11VideoDevice> video_device_;
  Microsoft::WRL::ComPtr<ID3D11VideoContext> video_context_;
  Microsoft::WRL::ComPtr<ID3D11VideoProcessorEnumerator> vp_enum_;
  Microsoft::WRL::ComPtr<ID3D11VideoProcessor> vp_;
  UINT vp_in_w_ = 0;
  UINT vp_in_h_ = 0;
  int vp_out_w_ = 0;
  int vp_out_h_ = 0;

  static constexpr int kRingSize = 3;
  static constexpr size_t kMaxQueueDepth = 16;

  mutable std::mutex surface_mutex_;
  std::shared_ptr<SharedSlot> slots_[kRingSize];
  int published_slot_ = -1;
  FlutterDesktopGpuSurfaceDescriptor descriptor_{};

  std::mutex queue_mutex_;
  std::condition_variable queue_cv_;
  std::deque<QueuedPacket> queue_;
  uint64_t generation_ = 1;
  bool flush_requested_ = false;
  bool paused_ = false;
  bool stop_ = false;
  std::thread worker_;

  std::atomic<uint64_t> frames_decoded_{0};
};

#endif  // RUNNER_GPU_VIDEO_DECODER_H_
