import 'dart:convert';
import 'dart:io';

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

class DesktopSettingsService extends ChangeNotifier {
  DesktopSettingsService._();
  static final instance = DesktopSettingsService._();

  /// Sentinel for "match the connected phone's primary display density".
  static const int densityMatchPhone = 0;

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
  /// Mirror the phone view-only by default: injecting input on display 0
  /// competes with whoever is physically using the phone.
  bool mirrorViewOnly = true;
  /// Zero-touch companion preparation (notification listener grant, battery
  /// exemption, service start) through the unprivileged shell.
  bool autoSetupCompanion = true;
  static const _imePolicies = {'hide', 'local', 'fallback'};
  static const _videoCodecs = {'h264', 'h265', 'av1'};
  static const _bitrates = {'auto', '8M', '16M', '24M', '32M'};
  double iconScale = 1.0;
  double glassOpacity = 0.85;

  bool _initialized = false;

  /// Resolves the virtual-display density to pass to scrcpy/wm. When
  /// [displayDensity] is [densityMatchPhone] (`0`), uses the connected phone's
  /// primary display density (falling back to 320 dpi if unknown) so apps
  /// sized against Display 0 metrics (e.g. React Native) do not clip text.
  int resolvedDensity({int? deviceDensity}) {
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
        final storedIme = json['imePolicy']?.toString();
        if (storedIme == null || !_imePolicies.contains(storedIme)) {
          imePolicy = 'hide';
        } else {
          imePolicy = storedIme;
        }
        // v1 default was 'local', which renders the Android soft keyboard on
        // the virtual display (inside the desktop app window). Migrate it to
        // the desktop-friendly 'hide'; typing still works because scrcpy
        // injects PC keystrokes as a virtual HID keyboard.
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
      }
    } catch (_) {}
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
      };
      await f.writeAsString(const JsonEncoder.withIndent('  ').convert(map));
    } catch (_) {}
  }
}
