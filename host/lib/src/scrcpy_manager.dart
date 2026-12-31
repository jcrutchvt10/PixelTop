import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'stream/scrcpy_stream_client.dart';
import 'stream/texture_channel.dart';
import 'window_model.dart';

export 'window_model.dart';
import 'win32_job.dart';
import 'win32_window_service.dart';
import 'desktop_settings_service.dart';
import 'engine_locator.dart';
import 'virtual_display_policy.dart';
import 'app_data_paths.dart';

class EngineLaunchSpec {
  const EngineLaunchSpec({required this.title, required this.args});
  final String title;
  final List<String> args;
}

class ScrcpyManager {
  ScrcpyManager({required this.engine, this.onWindowExited, this.onDisplayCreated});

  final EngineInfo engine;

  /// adb executable path for texture-mode launches (set by DexController,
  /// which owns AdbClient). Null disables texture mode.
  String? adbExePath;
  final void Function(String id)? onWindowExited;
  final void Function(RunningWindow window, int displayId)? onDisplayCreated;

  final _windows = <String, RunningWindow>{};
  final _log = Queue<String>();
  final _closing = <String>{};
  int _nextId = 1;
  static const _maxLogLines = 400;

  /// Serializes engine launches: several scrcpy processes starting at once
  /// race on pushing the same scrcpy-server jar to the device.
  Future<void> _launchQueue = Future.value();

  List<RunningWindow> get windows => _windows.values.where((w) => w.exitCode == null).toList();

  List<String> get logLines => List.unmodifiable(_log);

  /// Mirror of the in-memory ring buffer to disk so a failed launch can be
  /// diagnosed without the UI (the dialog that shows lastError is transient).
  /// Best-effort, capped: rotated to engine-log.old.txt past ~512 KB.
  static Future<void> _appendLogFile(String line) async {
    try {
      final file = AppDataPaths.file('engine-log.txt');
      if (await file.exists() && await file.length() > 512 * 1024) {
        final old = File('${file.path}.old');
        try {
          await old.delete();
        } catch (_) {}
        try {
          await file.rename(old.path);
        } catch (_) {}
      }
      await file.writeAsString('${DateTime.now().toIso8601String()} $line\n',
          mode: FileMode.append, flush: false);
    } catch (_) {}
  }

  void _appendLog(String line) {
    _log.addLast(line);
    while (_log.length > _maxLogLines) {
      _log.removeFirst();
    }
    unawaited(_appendLogFile(line));
  }

  /// Log hook for other services (e.g. the windowing policy) so adb failures
  /// are visible in the engine log panel instead of being swallowed.
  void appendExternalLog(String line) => _appendLog(line);

  /// Bitrate preset by display pixel count. Small windows waste bandwidth at
  /// 16 Mbps; HiDPI/4K windows need 16-24 Mbps to keep text sharp.
  static String bitrateFor(int width, int height) {
    final pixels = width * height;
    if (pixels <= 1280 * 720) return '8M';
    if (pixels <= 1920 * 1080) return '12M';
    if (pixels <= 2560 * 1440) return '16M';
    return '24M';
  }

  static String _resolveBitrate(DesktopSettingsService s, int width, int height, {double hostDpr = 1.0}) {
    final configured = s.scrcpyBitrate;
    if (configured.isEmpty || configured.toLowerCase() == 'auto') {
      final dpr = (hostDpr.isFinite && hostDpr > 1.0) ? hostDpr : 1.0;
      final effectiveW = (width * dpr).round().clamp(width, 3840);
      final effectiveH = (height * dpr).round().clamp(height, 2160);
      return bitrateFor(effectiveW, effectiveH);
    }
    return configured;
  }

  EngineLaunchSpec _specForMirror(String deviceId, String label, {required bool control}) {
    return EngineLaunchSpec(
      title: 'AndroidDesktop|mirror|$deviceId',
      args: [
        '--serial', deviceId,
        '--window-title', 'Android Desktop — $label (view)',
        if (!control) ...[
          // View-only by default: injecting input on display 0 fights whoever
          // is physically using the phone (phone-parallel invariant).
          '--no-control',
        ],
      ],
    );
  }

  /// Native Android desktop mode (Android 16 QPR3+/17 + scrcpy 5.2+):
  /// one virtual display runs the platform desktop (taskbar, freeform
  /// windows) instead of a single fullscreen app. Mutually exclusive with
  /// --no-vd-system-decorations (enforced by the engine), so this spec
  /// deliberately omits it and lets the system draw the desktop chrome.
  EngineLaunchSpec specForDesktop(String deviceId, {double? hostDpr, int? densityOverride, String? deviceModel}) {
    final s = DesktopSettingsService.instance;
    final width = s.displayWidth.clamp(1280, 3840);
    final height = s.displayHeight.clamp(720, 2160);
    final density = (densityOverride ?? s.resolvedDensity(vdWidthPx: width, hostDpr: hostDpr)).clamp(120, 480);
    final codec = s.resolvedCodec(deviceModel: deviceModel);
    return EngineLaunchSpec(
      title: 'AndroidDesktop|desktop',
      args: [
        '--serial', deviceId,
        '--new-display=${width}x$height/$density',
        '--vd-desktop-mode',
        '--flex-display',
        '--render-fit=${s.scrcpyRenderFit}',
        '--display-ime-policy=${s.imePolicy}',
        '--video-codec=$codec',
        '--max-fps=${hostRefreshFps()}',
        '-b', _resolveBitrate(s, width, height, hostDpr: hostDpr ?? 1.0),
        if (s.audioEnabled) ...[
          '--audio-buffer=50',
        ] else
          '--no-audio',
        '--no-clipboard-autosync',
        if (s.uhidInput) ...[
          '--keyboard=uhid',
          '--mouse=uhid',
        ] else ...[
          '--keyboard=sdk',
          '--raw-key-events',
        ],
        '--shortcut-mod=lctrl,lsuper',
        '--no-vd-destroy-content',
        '--window-title', 'Android Desktop - Desktop',
      ],
    );
  }

  Future<RunningWindow> launchDesktop(
    String deviceId, {
    double? hostDpr,
    int? densityOverride,
    String? deviceModel,
    bool useTexture = false,
  }) async {
    if (useTexture && adbExePath != null) {
      try {
        return await _launchTextureDesktop(
          deviceId,
          hostDpr: hostDpr,
          densityOverride: densityOverride,
          deviceModel: deviceModel,
        );
      } catch (e) {
        _appendLog('texture desktop launch failed: $e; falling back to embedded engine');
      }
    }
    final window = await _launch(
      specForDesktop(deviceId, hostDpr: hostDpr, densityOverride: densityOverride, deviceModel: deviceModel),
      deviceId: deviceId,
    );
    window.isDesktop = true;
    return window;
  }

  /// Android package names are `[A-Za-z0-9_]` segments separated by `.`.
  /// Anything else never reaches an `adb shell` string or scrcpy argv.
  /// Names come from `pm list packages`, but `launchPackage` is also reachable
  /// from UI, session restore, and a tampered session file.
  static final RegExp _packagePattern = RegExp(r'^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)*$');

  static bool isValidPackage(String package) => _packagePattern.hasMatch(package);

  /// Prefix grammar for --start-app (parsed by the fork's server):
  ///   '+' force-stop before start  (explicit "relaunch" only — never default)
  ///   '&' allow an additional task instance (MULTIPLE_TASK|NEW_DOCUMENT)
  static String _startAppValue(String package, {bool forceStop = false, bool multiInstance = false}) {
    var value = '';
    if (forceStop) value += '+';
    if (multiInstance) value += '&';
    return value + package;
  }

  /// Encoder fps cap for new launches: refresh rate of the monitor the host
  /// window sits on (saved placement monitor first, then live host window),
  /// clamped 30..240, default 60. Laptop panels typically report 60,
  /// high-refresh secondaries 144+.
  static int hostRefreshFps() {
    try {
      final s = DesktopSettingsService.instance;
      var r = 0;
      if (s.hostWinMonitor.isNotEmpty) {
        r = Win32WindowService.refreshRateForDevice(s.hostWinMonitor);
      }
      if (r <= 0) {
        final host = Win32WindowService.findHostWindow();
        if (host != null) r = Win32WindowService.refreshRateForWindow(host);
      }
      if (r > 0) return r.clamp(30, 240);
    } catch (_) {}
    return 60;
  }

  EngineLaunchSpec specForApp(
    String deviceId,
    String package, {
    bool forceStop = false,
    bool multiInstance = false,
    int? densityOverride,
    double? hostDpr,
    int? maxFpsOverride,
    bool scrollStepSupported = false,
    bool deferStartApp = false,
    DesktopSettingsService? settingsOverride,
    String? imePolicyOverride,
    bool? audioEnabledOverride,
    String? deviceModel,
  }) {
    if (!isValidPackage(package)) {
      throw ArgumentError.value(package, 'package', 'invalid Android package name');
    }
    final s = settingsOverride ?? DesktopSettingsService.instance;
    final width = s.displayWidth.clamp(640, 3840);
    final height = s.displayHeight.clamp(480, 2160);
    final density = (densityOverride ?? s.resolvedDensity(vdWidthPx: width, hostDpr: hostDpr)).clamp(120, 640);
    final codec = s.resolvedCodec(deviceModel: deviceModel);
    return EngineLaunchSpec(
      title: 'AndroidDesktop|$package',
      args: [
        '--serial', deviceId,
        '--new-display=${width}x$height/$density',
        '--no-vd-system-decorations',
        '--window-borderless',
        if (!deferStartApp) '--start-app=${_startAppValue(package, forceStop: forceStop, multiInstance: multiInstance)}',
        // The engine owns display geometry: window size follows the embedder,
        // and the display follows the window. The host never writes
        // `wm size` for flex windows.
        '--flex-display',
        '--render-fit=${s.scrcpyRenderFit}',
        '--display-ime-policy=${imePolicyOverride ?? s.imePolicy}',
        '--video-codec=$codec',
        '--max-fps=${maxFpsOverride ?? (settingsOverride == null ? hostRefreshFps() : 60)}',
        if (scrollStepSupported) '--scroll-step=${s.scrollSpeed.toStringAsFixed(2)}',
        '-b', _resolveBitrate(s, width, height, hostDpr: hostDpr ?? 1.0),
        if ((audioEnabledOverride ?? s.audioEnabled)) ...[
          '--audio-buffer=50',
        ] else
          '--no-audio',
        // No automatic clipboard sync: with the phone in concurrent use, N
        // windows plus the phone would clobber each other. Explicit transfer
        // stays available via scrcpy's MOD+Shift+V (Ctrl+Shift+V here).
        '--no-clipboard-autosync',
        if (s.uhidInput) ...[
          // HID keyboard/mouse: real device-scale events for Android,
          // incl. CJK composition and right-click context menus. Trade-off:
          // UHID is a global device (not display-scoped), so it can type
          // into the phone if ITS window has focus - same as DeX hardware.
          '--keyboard=uhid',
          '--mouse=uhid',
        ] else ...[
          // Raw SDK key events, NOT the default mixed mode:
          //  - mixed forwards digits/punctuation/shifted chars only via SDL
          //    TEXT_INPUT -> INJECT_TEXT, which never arrives for the embedded
          //    (reparented) SDL child, so '*', '!', '@' etc. were dropped while
          //    plain letters (raw keycode path) worked.
          //  - raw forwards every key as a display-targeted INJECT_KEYCODE
          //    with metastate (Shift+8 -> AKEYCODE_STAR), bypassing text/IME.
          '--keyboard=sdk',
          '--raw-key-events',
        ],
        '--shortcut-mod=lctrl,lsuper',
        // Phone-parallel invariants:
        //  - no `--stay-awake`: it writes the phone-global
        //    stay_on_while_plugged_in; virtual displays stay unlocked anyway
        //    (VIRTUAL_DISPLAY_FLAG_ALWAYS_UNLOCKED, API 33+).
        //  - `--no-vd-destroy-content`: closing a window moves the app back
        //    to the phone instead of killing it.
        '--no-vd-destroy-content',
        '--window-title', 'Android Desktop — $package',
      ],
    );
  }

  Future<RunningWindow> launchMirror(String deviceId, String label, {bool control = false}) =>
      _launch(_specForMirror(deviceId, label, control: control), deviceId: deviceId);

  bool? _scrollStepSupported;

  /// One-time capability probe for the fork's wheel-scaling option: builds
  /// with the patch accept --scroll-step and print help (exit 0); older
  /// bundled exes reject the unknown option. Warmed async on first embedded
  /// launch and cached for the session, so the flag is only ever passed to
  /// an exe that understands it.
  Future<void> _probeScrollStepSupport() async {
    if (_scrollStepSupported != null) return;
    var ok = false;
    try {
      final res = await Process.run(engine.scrcpyPath, ['--scroll-step=1', '--help']).timeout(const Duration(seconds: 5));
      ok = res.exitCode == 0;
    } catch (_) {}
    _scrollStepSupported = ok;
  }

  Future<RunningWindow> launchApp(
    String deviceId,
    String package, {
    bool forceStop = false,
    bool multiInstance = false,
    int? densityOverride,
    double? hostDpr,
    String? imePolicyOverride,
    bool? audioEnabledOverride,
    String? deviceModel,
    bool portraitLocked = false,
    bool useTexture = false,
  }) async {
    if (useTexture && adbExePath != null) {
      try {
        return await _launchTexture(
          deviceId,
          package,
          forceStop: forceStop,
          multiInstance: multiInstance,
          densityOverride: densityOverride,
          hostDpr: hostDpr,
          imePolicyOverride: imePolicyOverride,
          audioEnabledOverride: audioEnabledOverride,
          deviceModel: deviceModel,
          portraitLocked: portraitLocked,
        );
      } catch (e) {
        // Never strand the user on a broken experimental path: fall back
        // to the embedded engine for this launch and keep texture mode
        // available for the next attempt.
        _appendLog('texture launch failed for $package: $e; falling back to embedded engine window');
      }
    }
    await _probeScrollStepSupport();
    return _launch(
      specForApp(
        deviceId,
        package,
        forceStop: forceStop,
        multiInstance: multiInstance,
        densityOverride: densityOverride,
        hostDpr: hostDpr,
        imePolicyOverride: imePolicyOverride,
        audioEnabledOverride: audioEnabledOverride,
        deviceModel: deviceModel,
        scrollStepSupported: _scrollStepSupported ?? false,
        // Deferred embedded start (multi-instance keeps scrcpy's own
        // stacking semantics via --start-app).
        deferStartApp: !multiInstance,
      ),
      deviceId: deviceId,
      package: package,
      deferStartApp: !multiInstance,
      startAppForceStop: forceStop,
      portraitLocked: portraitLocked,
    );
  }

  Future<RunningWindow> _launchTextureDesktop(
    String deviceId, {
    double? hostDpr,
    int? densityOverride,
    String? deviceModel,
  }) {
    final completer = Completer<RunningWindow>();
    _launchQueue = _launchQueue.then((_) async {
      RunningWindow? created;
      int? createdTextureId;
      try {
        final adbExe = adbExePath!;
        final s = DesktopSettingsService.instance;
        final width = s.displayWidth.clamp(1280, 3840);
        final height = s.displayHeight.clamp(720, 2160);
        final density = (densityOverride ?? s.resolvedDensity(vdWidthPx: width, hostDpr: hostDpr)).clamp(120, 480);
        final codec = s.resolvedCodec(deviceModel: deviceModel);
        final gpuTex = await TextureChannel.createGpu(engineDir: engine.directory, codec: codec);
        final useGpu = gpuTex != null;
        final textureId = gpuTex ?? await TextureChannel.create();
        createdTextureId = textureId;

        Future<String> runAdb(List<String> args) async {
          final res = await Process.run(adbExe, args);
          if (res.exitCode != 0) {
            throw StateError('adb ${args.join(' ')} failed (${res.exitCode}): ${res.stderr}');
          }
          return res.stdout.toString();
        }

        int? pendingDisplayId;
        var pendingAtomicResizeDpi = false;
        void handleLog(String line) {
          _appendLog(line);
          if (line.contains('caps=resize_dpi')) {
            final r = created;
            if (r != null) {
              r.streamClient?.supportsAtomicResizeDpi = true;
            } else {
              pendingAtomicResizeDpi = true;
            }
          }
          final did = VirtualDisplayPolicy.parseDisplayId(line);
          if (did == null) return;
          final r = created;
          if (r != null) {
            if (r.virtualDisplayId == did) return;
            r.virtualDisplayId = did;
            r.lifecycle = WindowLifecycle.displayAllocated;
            r.streamClient?.resendResizeAfterDisplayReady();
            onDisplayCreated?.call(r, did);
          } else {
            if (pendingDisplayId == did) return;
            pendingDisplayId = did;
          }
        }

        final client = await ScrcpyStreamClient.start(
          adbExe: adbExe,
          runAdb: runAdb,
          deviceId: deviceId,
          engineDir: engine.directory,
          textureId: textureId,
          gpuZeroCopy: useGpu,
          vdDesktopMode: true,
          audioEnabled: s.audioEnabled,
          displayWidth: width,
          displayHeight: height,
          density: density,
          bitrate: _resolveBitrate(s, width, height, hostDpr: hostDpr ?? 1.0),
          maxFps: hostRefreshFps(),
          imePolicy: s.imePolicy,
          videoCodec: codec,
          onLog: handleLog,
          onSizeChanged: (w, h) => _appendLog('texture-desktop: video frame ${w}x$h'),
        );
        final id = 'win-${_nextId++}';
        final running = TextureWindow(
          id: id,
          title: 'AndroidDesktop|desktop',
          package: null,
          client: client,
          textureIdValue: textureId,
          startedAt: DateTime.now(),
          deviceId: deviceId,
        );
        createdTextureId = null;
        running.isDesktop = true;
        running.appliedDensity = density;
        running.lifecycle = WindowLifecycle.ready;
        if (pendingAtomicResizeDpi) client.supportsAtomicResizeDpi = true;
        created = running;
        final pendingDid = pendingDisplayId;
        if (pendingDid != null) {
          running.virtualDisplayId = pendingDid;
          running.lifecycle = WindowLifecycle.displayAllocated;
          client.resendResizeAfterDisplayReady();
          onDisplayCreated?.call(running, pendingDid);
        }
        _windows[id] = running;
        Win32Job.instance.assignChild(client.serverProcess.pid);
        _appendLog('> texture-desktop scid=${client.scid.toRadixString(16).padLeft(8, '0')} texture=$textureId fps=${client.maxFps} density=$density');
        unawaited(client.serverProcess.exitCode.then((code) {
          running.exitCode = code;
          running.lifecycle = WindowLifecycle.closed;
          _appendLog('[desktop] exited with code $code');
          _pruneExitedWindows();
          onWindowExited?.call(id);
        }));
        if (!completer.isCompleted) completer.complete(running);
      } catch (e) {
        if (createdTextureId != null) {
          unawaited(TextureChannel.dispose(createdTextureId).catchError((_) {}));
        }
        _appendLog('texture desktop launch failed: $e');
        if (!completer.isCompleted) completer.completeError(e);
      }
    }).catchError((Object error) {
      if (!completer.isCompleted) completer.completeError(error);
    });
    return completer.future;
  }

  /// Phase-3 launch: no scrcpy.exe — the Dart stream client talks to
  /// scrcpy-server directly and frames land in a Flutter texture.
  Future<RunningWindow> _launchTexture(
    String deviceId,
    String package, {
    bool forceStop = false,
    bool multiInstance = false,
    int? densityOverride,
    double? hostDpr,
    String? imePolicyOverride,
    bool? audioEnabledOverride,
    String? deviceModel,
    bool portraitLocked = false,
  }) {
    final completer = Completer<RunningWindow>();
    _launchQueue = _launchQueue.then((_) async {
      RunningWindow? created;
      int? createdTextureId;
      try {
        final adbExe = adbExePath!;
        final s = DesktopSettingsService.instance;
        // Portrait-locked apps start directly at a 1:1 host-DPI portrait VD
        // (~412dp wide, true portrait aspect) so React Native / WebView apps
        // never cache landscape metrics or suffer 0.5x downscaling.
        final density = (densityOverride ?? s.resolvedDensity(vdWidthPx: s.displayWidth, hostDpr: hostDpr)).clamp(120, 640);
        int width;
        int height;
        if (portraitLocked) {
          final dpr = (hostDpr != null && hostDpr.isFinite && hostDpr > 0) ? hostDpr : (density / 160.0);
          width = ((412.0 * dpr).round() & ~1).clamp(360, 1280);
          height = ((width * 1.35).round() & ~1).clamp(width + 2, 2160);
        } else {
          width = s.displayWidth.clamp(640, 3840);
          height = s.displayHeight.clamp(480, 2160);
        }
        final codec = s.resolvedCodec(deviceModel: deviceModel);
        final gpuTex = await TextureChannel.createGpu(engineDir: engine.directory, codec: codec);
        final useGpu = gpuTex != null;
        final textureId = gpuTex ?? await TextureChannel.create();
        createdTextureId = textureId;

        Future<String> runAdb(List<String> args) async {
          final res = await Process.run(adbExe, args);
          if (res.exitCode != 0) {
            throw StateError('adb ${args.join(' ')} failed (${res.exitCode}): ${res.stderr}');
          }
          return res.stdout.toString();
        }

        int? pendingDisplayId;
        var pendingAtomicResizeDpi = false;
        void handleLog(String line) {
          _appendLog(line);
          if (line.contains('caps=resize_dpi')) {
            final r = created;
            if (r != null) {
              r.streamClient?.supportsAtomicResizeDpi = true;
            } else {
              pendingAtomicResizeDpi = true;
            }
          }
          final did = VirtualDisplayPolicy.parseDisplayId(line);
          if (did == null) return;
          final r = created;
          if (r != null) {
            if (r.virtualDisplayId == did) return; // deduplicate New display + ANRDDX lines
            r.virtualDisplayId = did;
            r.lifecycle = WindowLifecycle.displayAllocated;
            // The window layer already committed its size - possibly before
            // the server's capture initialized, in which case the server
            // dropped the resize. Re-send so the display matches the window
            // (mismatched displays render upscaled and blurry).
            r.streamClient?.resendResizeAfterDisplayReady();
            onDisplayCreated?.call(r, did);
          } else {
            if (pendingDisplayId == did) return;
            // The display-created log line can arrive before start()
            // returns (and before `created` exists); buffer it instead
            // of dropping the display id forever.
            pendingDisplayId = did;
          }
        }

        final client = await ScrcpyStreamClient.start(
          adbExe: adbExe,
          runAdb: runAdb,
          deviceId: deviceId,
          engineDir: engine.directory,
          textureId: textureId,
          gpuZeroCopy: useGpu,
          startAppValue: _startAppValue(package, forceStop: forceStop, multiInstance: multiInstance),
          deferStartApp: true,
          audioEnabled: audioEnabledOverride ?? s.audioEnabled,
          displayWidth: width,
          displayHeight: height,
          density: density,
          bitrate: _resolveBitrate(s, width, height, hostDpr: hostDpr ?? 1.0),
          maxFps: hostRefreshFps(),
          imePolicy: imePolicyOverride ?? s.imePolicy,
          videoCodec: codec,
          onLog: handleLog,
          // Stream frame size changes are the ground truth for "did the VD
          // actually follow the window"; log them for sharpness debugging.
          onSizeChanged: (w, h) => _appendLog('texture: video frame ${w}x$h'),
        );
        final id = 'win-${_nextId++}';
        final running = TextureWindow(
          id: id,
          title: 'AndroidDesktop|$package',
          package: package,
          client: client,
          textureIdValue: textureId,
          startedAt: DateTime.now(),
          deviceId: deviceId,
        );
        createdTextureId = null;
        running.appliedDensity = density;
        running.portraitLocked = portraitLocked;
        running.lifecycle = WindowLifecycle.ready;
        if (pendingAtomicResizeDpi) client.supportsAtomicResizeDpi = true;
        created = running;
        final pendingDid = pendingDisplayId;
        if (pendingDid != null) {
          running.virtualDisplayId = pendingDid;
          running.lifecycle = WindowLifecycle.displayAllocated;
          client.resendResizeAfterDisplayReady();
          onDisplayCreated?.call(running, pendingDid);
        }
        _windows[id] = running;
        Win32Job.instance.assignChild(client.serverProcess.pid);
        _appendLog('> texture-stream $package scid=${client.scid.toRadixString(16).padLeft(8, '0')} texture=$textureId gpu=$useGpu codec=$codec fps=${client.maxFps} density=$density');
        unawaited(client.serverProcess.exitCode.then((code) {
          running.exitCode = code;
          running.lifecycle = WindowLifecycle.closed;
          _appendLog('[$package] exited with code $code');
          _pruneExitedWindows();
          onWindowExited?.call(id);
        }));
        if (!completer.isCompleted) completer.complete(running);
      } catch (e) {
        if (createdTextureId != null) {
          unawaited(TextureChannel.dispose(createdTextureId).catchError((_) {}));
        }
        _appendLog('texture launch failed: $e');
        if (!completer.isCompleted) completer.completeError(e);
      }
    }).catchError((Object error) {
      if (!completer.isCompleted) completer.completeError(error);
    });
    return completer.future;
  }

  Future<RunningWindow> _launch(
    EngineLaunchSpec spec, {
    required String deviceId,
    String? package,
    bool deferStartApp = false,
    bool startAppForceStop = false,
    bool portraitLocked = false,
  }) async {
    final completer = Completer<RunningWindow>();
    _launchQueue = _launchQueue.then((_) async {
      // Ensure the bundled scrcpy-server is discoverable: scrcpy finds it next
      // to the executable. Nothing to do when it exists; warn otherwise.
      final server = File('${engine.directory}${Platform.pathSeparator}scrcpy-server');
      if (!await server.exists()) {
        _appendLog('warning: scrcpy-server not found next to scrcpy.exe; scrcpy will download or fail');
      }

      _appendLog('> scrcpy ${spec.args.join(' ')}');
      final process = await Process.start(engine.scrcpyPath, spec.args, workingDirectory: engine.directory);
      // Kill-on-close job: when the host dies for any reason, this child dies
      // with it instead of leaving an orphan engine + virtual display.
      Win32Job.instance.assignChild(process.pid);

      final id = 'win-${_nextId++}';
      final running = EmbeddedWindow(
        id: id,
        title: spec.title,
        package: package,
        process: process,
        startedAt: DateTime.now(),
        deviceId: deviceId,
        isMirror: package == null && spec.title.contains('mirror'),
      );
      running.startAppDeferred = deferStartApp;
      running.portraitLocked = portraitLocked;
      running.startAppForceStop = startAppForceStop;
      running.startAppPackage = package;
      running.lifecycle = WindowLifecycle.starting;
      _windows[id] = running;
      if (!completer.isCompleted) completer.complete(running);

      // scrcpy and adb emit UTF-8; decoding with the Windows ANSI codepage
      // mangles labels and can split the display-id log line.
      const decoder = Utf8Decoder(allowMalformed: true);
      void processOutput(String text) {
        final lines = const LineSplitter().convert(text);
        for (final line in lines) {
          _appendLog(line);
          final displayId = VirtualDisplayPolicy.parseDisplayId(line);
          if (displayId != null && running.virtualDisplayId != displayId) {
            running.virtualDisplayId = displayId;
            running.lifecycle = WindowLifecycle.displayAllocated;
            onDisplayCreated?.call(running, displayId);
          }
        }
      }

      process.stdout.transform(decoder).listen(processOutput);
      process.stderr.transform(decoder).listen(processOutput);
      unawaited(process.exitCode.then((code) {
        running.exitCode = code;
        running.lifecycle = WindowLifecycle.closed;
        _appendLog('[${package ?? 'mirror'}] exited with code $code');
        _pruneExitedWindows();
        onWindowExited?.call(id);
      }));
    }).catchError((Object error) {
      _appendLog('launch failed: $error');
      if (!completer.isCompleted) completer.completeError(error);
    });
    return completer.future;
  }

  void _pruneExitedWindows({int keep = 20}) {
    final exited = _windows.entries.where((e) => e.value.exitCode != null).toList()
      ..sort((a, b) => a.value.startedAt.compareTo(b.value.startedAt));
    final excess = exited.length - keep;
    if (excess <= 0) return;
    for (final entry in exited.take(excess)) {
      _windows.remove(entry.key);
    }
  }

  /// Graceful teardown: ask the window to close so SDL/server run their
  /// shutdown path, then hard-kill on timeout.
  void close(String id) {
    final window = _windows[id];
    if (window == null || window.exitCode != null || _closing.contains(id)) return;
    _closing.add(id);
    window.lifecycle = WindowLifecycle.closing;
    unawaited(switch (window) {
      TextureWindow w => _closeTextureWindow(w),
      EmbeddedWindow w => _closeWindow(w),
    });
  }

  Future<void> _closeTextureWindow(TextureWindow window) async {
    try {
      await window.closeGracefully();
    } catch (_) {}
    _closing.remove(window.id);
  }

  Future<void> _closeWindow(EmbeddedWindow window) async {
    var hwnd = window.hwnd;
    if (hwnd == null && Platform.isWindows) {
      hwnd = Win32WindowService.findWindowForProcess(window.process.pid);
      window.hwnd = hwnd;
    }
    if (hwnd != null && hwnd != 0) {
      Win32WindowService.postClose(hwnd);
    } else {
      // Not embedded (or already gone): fall back to a signal-based stop.
      window.terminate();
      _closing.remove(window.id);
      return;
    }
    try {
      await window.process.exitCode.timeout(const Duration(seconds: 3));
      _appendLog('[${window.package ?? 'mirror'}] closed gracefully');
    } catch (_) {
      _appendLog('[${window.package ?? 'mirror'}] did not close in 3s, terminating');
      window.terminate();
    } finally {
      _closing.remove(window.id);
    }
  }

  void closeAll() {
    for (final id in _windows.keys.toList()) {
      close(id);
    }
  }
}
