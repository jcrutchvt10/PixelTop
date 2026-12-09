import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'app_data_paths.dart';

enum WallpaperPreset {
  teal('Deep Aqua', [0xFFEAF6FA, 0xFFB9DDE7, 0xFF0A7280, 0xFF082F3E]),
  cyberpunk('Neon Violet', [0xFF1F1235, 0xFF36185F, 0xFF7A2099, 0xFFF25F5C]),
  sunset('Amber Horizon', [0xFF2B1055, 0xFF7597DE, 0xFFE07A5F, 0xFFF4F1DE]),
  midnight('Obsidian Slate', [0xFF0B0F19, 0xFF161F30, 0xFF23354E, 0xFF1E293B]),
  emerald('Nordic Forest', [0xFF052A20, 0xFF0C4D3B, 0xFF197055, 0xFF65C18C]),
  custom('Custom Image', []);

  const WallpaperPreset(this.label, this.colors);
  final String label;
  final List<int> colors;
}

/// 32-char hex companion auth token (128 bits from a secure RNG).
/// Injectable RNG keeps the format unit-testable.
String generateAuthToken([math.Random? random]) {
  final r = random ?? math.Random.secure();
  return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

/// Density for Auto mode: keeps the VD at ~1280 logical px wide regardless
/// of its pixel width, so small windows shrink the UI (more fits) and large
/// windows grow it (same content, bigger). Pure — unit-tested.
int autoFitDensity(int vdWidthPx) {
  if (vdWidthPx <= 0) return 160;
  return (vdWidthPx * 160 / 1280).round().clamp(120, 480);
}

class DesktopSettingsService extends ChangeNotifier {
  DesktopSettingsService._();
  static final instance = DesktopSettingsService._();

  /// Sentinel for "match the connected phone's primary display density".
  static const int densityMatchPhone = 0;

  /// Sentinel: density auto-fits the VD width (~1280 logical px), applied
  /// live on resize via `wm density` (see DexController.applyAutoDensity).
  static const int densityAuto = -1;

  WallpaperPreset wallpaperPreset = WallpaperPreset.teal;
  String? customImagePath;
  int displayDensity = densityMatchPhone;
  int displayWidth = 1024;
  int displayHeight = 640;
  String scrcpyBitrate = 'auto';
  String scrcpyRenderFit = 'stretched';
  String videoCodec = 'h264';
  bool audioEnabled = false;
  bool applyWindowingPolicy = true;
  bool restorePreviousSession = false;
  String companionAuthToken = '';
  String imePolicy = 'hide';
  /// App-window rendering: 'embedded' (native scrcpy SDL windows reparented
  /// into the shell, default) or 'texture' (Phase-3 in-process stream
  /// decode into Flutter textures, experimental).
  String renderMode = 'embedded';
  /// Mirror the phone view-only by default: injecting input on display 0
  /// competes with whoever is physically using the phone.
  bool mirrorViewOnly = true;
  /// Zero-touch companion preparation (notification listener grant, battery
  /// exemption, service start) through the unprivileged shell.
  bool autoSetupCompanion = true;
  /// Optional root accelerator (rooted devices). OFF by default: the
  /// unprivileged `adb shell` path always runs first; root only retries a
  /// FAILED privileged `wm`/`settings`/`input`/`am` command when `su` exists.
  bool useRootFallback = false;
  static const _imePolicies = {'hide', 'local', 'fallback'};
  static const _videoCodecs = {'h264', 'h265', 'av1'};
  static const _bitrates = {'auto', '8M', '16M', '24M', '32M'};
  double iconScale = 1.0;
  double glassOpacity = 0.85;

  /// Mouse-wheel speed multiplier (0.1..2.0): texture windows scale the
  /// smoothed scroll glide by it; embedded windows pass it as the engine's
  /// --scroll-step when the bundled exe supports it.
  double scrollSpeed = 0.75;
  // Host window placement (physical px; 0 = unset). Restored at startup so
  // the shell reopens on the monitor/size the user left it on.
  int hostWinX = 0;
  int hostWinY = 0;
  int hostWinW = 0;
  int hostWinH = 0;
  /// Windows monitor device name (e.g. `\\.\DISPLAY2`) the saved host rect
  /// belongs to; empty on legacy settings. Restore prefers this monitor's
  /// work area when the device is still attached.
  String hostWinMonitor = '';
  /// One-time "click inside the window to type" hint has been dismissed.
  bool focusHintDismissed = false;

  bool _initialized = false;
  bool get isInitialized => _initialized;

  /// Resolves the virtual-display density to pass to scrcpy/wm. When
  /// [displayDensity] is [densityMatchPhone] (`0`), uses the connected phone's
  /// primary display density (falling back to 320 dpi if unknown) so apps
  /// sized against Display 0 metrics (e.g. React Native) do not clip text.
  int resolvedDensity({int? deviceDensity, int? vdWidthPx}) {
    if (displayDensity == densityAuto) {
      return vdWidthPx != null ? autoFitDensity(vdWidthPx) : 320;
    }
    if (displayDensity == densityMatchPhone) {
      return (deviceDensity ?? 320).clamp(120, 640);
    }
    return displayDensity.clamp(120, 640);
  }

  File _file() => AppDataPaths.settings();

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final f = _file();
      if (await f.exists()) {
        final json = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        final presetName = json['wallpaperPreset']?.toString();
        if (presetName != null) {
          wallpaperPreset = WallpaperPreset.values.firstWhere(
            (p) => p.name == presetName,
            orElse: () => WallpaperPreset.teal,
          );
        }
        customImagePath = json['customImagePath']?.toString();
        displayDensity = (json['displayDensity'] as num?)?.toInt() ?? densityMatchPhone;
        displayWidth = (json['displayWidth'] as num?)?.toInt() ?? 1024;
        displayHeight = (json['displayHeight'] as num?)?.toInt() ?? 640;
        final storedBitrate = json['scrcpyBitrate']?.toString();
        scrcpyBitrate = storedBitrate != null && _bitrates.contains(storedBitrate) ? storedBitrate : 'auto';
        scrcpyRenderFit = json['scrcpyRenderFit']?.toString() ?? 'stretched';
        final storedCodec = json['videoCodec']?.toString();
        videoCodec = storedCodec != null && _videoCodecs.contains(storedCodec) ? storedCodec : 'h264';
        audioEnabled = json['audioEnabled'] is bool ? json['audioEnabled'] as bool : false;
        applyWindowingPolicy = json['applyWindowingPolicy'] is bool ? json['applyWindowingPolicy'] as bool : true;
        restorePreviousSession = json['restorePreviousSession'] == true;
        companionAuthToken = json['companionAuthToken']?.toString() ?? '';
        mirrorViewOnly = json['mirrorViewOnly'] is bool ? json['mirrorViewOnly'] as bool : true;
        autoSetupCompanion = json['autoSetupCompanion'] is bool ? json['autoSetupCompanion'] as bool : true;
        useRootFallback = json['useRootFallback'] is bool ? json['useRootFallback'] as bool : false;
        final storedIme = json['imePolicy']?.toString();
        if (storedIme == null || !_imePolicies.contains(storedIme)) {
          imePolicy = 'hide';
        } else {
          imePolicy = storedIme;
        }
        // v1 default was 'local', which renders the Android soft keyboard on
        // the virtual display (inside the desktop app window). Migrate it to
        // the desktop-friendly 'hide'; typing still works because the host
        // launches scrcpy with --keyboard=sdk --raw-key-events, which injects
        // PC keystrokes as display-targeted key events (not a HID keyboard -
        // uhid would be a global device and could type into the phone).
        final settingsVersion = (json['settingsVersion'] as num?)?.toInt() ?? 1;
        if (settingsVersion < 2 && imePolicy == 'local') {
          imePolicy = 'hide';
        }
        // Pre-v5 defaulted displayDensity to 160 dpi, which breaks React Native
        // apps (e.g. JanitorAI) whose text/layout scale expects the phone's
        // primary display density and looks tiny on HiDPI monitors.
        if (settingsVersion < 5 && displayDensity == 160) {
          displayDensity = densityMatchPhone;
        }
        iconScale = (json['iconScale'] as num?)?.toDouble() ?? 1.0;
        glassOpacity = (json['glassOpacity'] as num?)?.toDouble() ?? 0.85;
        hostWinX = (json['hostWinX'] as num?)?.toInt() ?? 0;
        hostWinY = (json['hostWinY'] as num?)?.toInt() ?? 0;
        hostWinW = (json['hostWinW'] as num?)?.toInt() ?? 0;
        hostWinH = (json['hostWinH'] as num?)?.toInt() ?? 0;
        hostWinMonitor = json['hostWinMonitor']?.toString() ?? '';
        focusHintDismissed = json['focusHintDismissed'] == true;
        renderMode = json['renderMode']?.toString() == 'texture' ? 'texture' : 'embedded';
        scrollSpeed = ((json['scrollSpeed'] as num?)?.toDouble() ?? 0.75).clamp(0.1, 2.0);
      }
    } catch (_) {}
    // Auto-provision the companion auth token on first run. The host passes
    // it to the companion service as an intent extra at launch (see
    // DexController), so setup no longer requires typing it into the
    // companion app by hand; the manual Settings/companion fields still
    // override. Persist immediately so companion restarts keep matching.
    if (companionAuthToken.trim().isEmpty) {
      companionAuthToken = generateAuthToken();
      await update();
    }
    notifyListeners();
  }

  Future<void> update({
    WallpaperPreset? preset,
    String? customPath,
    int? density,
    int? width,
    int? height,
    String? bitrate,
    String? renderFit,
    String? codec,
    bool? audio,
    bool? windowingPolicy,
    bool? restoreSession,
    String? authToken,
    String? ime,
    double? scale,
    double? opacity,
    bool? mirror,
    bool? autoSetup,
    bool? rootFallback,
    int? hostWinX,
    int? hostWinY,
    int? hostWinW,
    int? hostWinH,
    String? hostWinMonitor,
    bool? focusHintDismissed,
    String? renderMode,
    double? scrollSpeed,
  }) async {
    if (preset != null) wallpaperPreset = preset;
    if (customPath != null) customImagePath = customPath;
    if (density != null) displayDensity = density;
    if (width != null) displayWidth = width.clamp(640, 3840);
    if (height != null) displayHeight = height.clamp(480, 2160);
    if (bitrate != null && (_bitrates.contains(bitrate) || bitrate.trim().isNotEmpty)) scrcpyBitrate = bitrate;
    if (renderFit != null) scrcpyRenderFit = renderFit;
    if (codec != null && _videoCodecs.contains(codec)) videoCodec = codec;
    if (audio != null) audioEnabled = audio;
    if (windowingPolicy != null) applyWindowingPolicy = windowingPolicy;
    if (restoreSession != null) restorePreviousSession = restoreSession;
    if (authToken != null) companionAuthToken = authToken.trim();
    if (ime != null) imePolicy = ime;
    if (scale != null) iconScale = scale;
    if (opacity != null) glassOpacity = opacity;
    if (mirror != null) mirrorViewOnly = mirror;
    if (autoSetup != null) autoSetupCompanion = autoSetup;
    if (rootFallback != null) useRootFallback = rootFallback;
    if (hostWinX != null) this.hostWinX = hostWinX;
    if (hostWinY != null) this.hostWinY = hostWinY;
    if (hostWinW != null) this.hostWinW = hostWinW;
    if (hostWinH != null) this.hostWinH = hostWinH;
    if (hostWinMonitor != null) this.hostWinMonitor = hostWinMonitor;
    if (focusHintDismissed != null) this.focusHintDismissed = focusHintDismissed;
    if (renderMode != null && (renderMode == 'embedded' || renderMode == 'texture')) this.renderMode = renderMode;
    if (scrollSpeed != null) this.scrollSpeed = scrollSpeed.clamp(0.1, 2.0);

    notifyListeners();
    try {
      final f = _file();
      final map = {
        'settingsVersion': 5,
        'wallpaperPreset': wallpaperPreset.name,
        'customImagePath': customImagePath,
        'displayDensity': displayDensity,
        'displayWidth': displayWidth,
        'displayHeight': displayHeight,
        'scrcpyBitrate': scrcpyBitrate,
        'scrcpyRenderFit': scrcpyRenderFit,
        'videoCodec': videoCodec,
        'audioEnabled': audioEnabled,
        'applyWindowingPolicy': applyWindowingPolicy,
        'restorePreviousSession': restorePreviousSession,
        'companionAuthToken': companionAuthToken,
        'imePolicy': imePolicy,
        'iconScale': iconScale,
        'glassOpacity': glassOpacity,
        'mirrorViewOnly': mirrorViewOnly,
        'autoSetupCompanion': autoSetupCompanion,
        'useRootFallback': useRootFallback,
        // NOTE: this.* — the update() parameters shadow these field names,
        // so bare names here would write the (usually null) arguments and
        // wipe previously saved values on unrelated updates.
        'hostWinX': this.hostWinX,
        'hostWinY': this.hostWinY,
        'hostWinW': this.hostWinW,
        'hostWinH': this.hostWinH,
        'hostWinMonitor': this.hostWinMonitor,
        'focusHintDismissed': this.focusHintDismissed,
        'renderMode': this.renderMode,
        'scrollSpeed': scrollSpeed,
      };
      await f.writeAsString(const JsonEncoder.withIndent('  ').convert(map));
    } catch (_) {}
  }
}
