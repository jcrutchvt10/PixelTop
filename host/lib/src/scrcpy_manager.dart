import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'stream/scrcpy_stream_client.dart';
import 'stream/texture_channel.dart';
import 'win32_job.dart';
import 'win32_window_service.dart';
import 'desktop_settings_service.dart';
import 'engine_locator.dart';
import 'virtual_display_policy.dart';

class EngineLaunchSpec {
  const EngineLaunchSpec({required this.title, required this.args});
  final String title;
  final List<String> args;
}

class RunningWindow {
  RunningWindow({
    required this.id,
    required this.title,
    required this.package,
    required this.process,
    required this.startedAt,
    required this.deviceId,
    this.textureId,
    this.streamClient,
  });
  final String id;
  final String title;
  final String? package;
  /// ADB serial this window's engine/device belongs to. Multi-device
  /// groundwork: input/display operations must target THIS device, not
  /// whichever device happens to be selected in the host UI.
  final String deviceId;
  final Process process;
  final DateTime startedAt;
  int? exitCode;
  int? virtualDisplayId;

  /// Native HWND once the window layer has embedded this scrcpy process.
  /// Used for graceful WM_CLOSE teardown; null until embedded.
  int? hwnd;

  /// Phase-3 texture mode: Flutter texture + in-process stream client.
  /// Null in embedded mode; when set, the window layer renders a Texture
  /// instead of reparenting an SDL window.
  int? textureId;
  ScrcpyStreamClient? streamClient;

  /// Density last applied to this window's VD (launch or `wm density`);
  /// Auto-density hysteresis compares against it.
  int? appliedDensity;

  /// True when the app requests a portrait orientation lock; the layer
  /// then fits a portrait rect/VD instead of forcing landscape.
  bool portraitLocked = false;

  /// Embedded-mode deferred start: app launch waits until after embed +
  /// first size commit (DexController.syncVirtualDisplayForWindow), so
  /// size-caching apps (e.g. React Native) start at the final VD size.
  bool startAppDeferred = false;
  bool startAppForceStop = false;
  bool startAppLaunched = false;
  String? startAppPackage;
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

  void _appendLog(String line) {
    _log.addLast(line);
    while (_log.length > _maxLogLines) {
      _log.removeFirst();
    }
  }

  /// Log hook for other services (e.g. the windowing policy) so adb failures
  /// are visible in the engine log panel instead of being swallowed.
  void appendExternalLog(String line) => _appendLog(line);

  /// Bitrate preset by display pixel count. Small windows waste bandwidth at
  /// 16 Mbps; big ones fall apart below it.
  static String bitrateFor(int width, int height) {
    final pixels = width * height;
    if (pixels <= 1280 * 720) return '8M';
    if (pixels <= 1920 * 1080) return '12M';
    return '16M';
  }

  static String _resolveBitrate(DesktopSettingsService s, int width, int height) {
    final configured = s.scrcpyBitrate;
    if (configured.isEmpty || configured.toLowerCase() == 'auto') {
      return bitrateFor(width, height);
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
    int? maxFpsOverride,
    bool scrollStepSupported = false,
    bool deferStartApp = false,
    DesktopSettingsService? settingsOverride,
    String? imePolicyOverride,
    bool? audioEnabledOverride,
  }) {
    if (!isValidPackage(package)) {
      throw ArgumentError.value(package, 'package', 'invalid Android package name');
    }
    final s = settingsOverride ?? DesktopSettingsService.instance;
    final width = s.displayWidth.clamp(640, 3840);
    final height = s.displayHeight.clamp(480, 2160);
    final density = (densityOverride ?? s.resolvedDensity(vdWidthPx: width)).clamp(120, 640);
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
        '--video-codec=${s.videoCodec}',
        '--max-fps=${maxFpsOverride ?? (settingsOverride == null ? hostRefreshFps() : 60)}',
        if (scrollStepSupported) '--scroll-step=${s.scrollSpeed.toStringAsFixed(2)}',
        '-b', _resolveBitrate(s, width, height),
        if ((audioEnabledOverride ?? s.audioEnabled)) ...[
          '--audio-buffer=50',
        ] else
          '--no-audio',
        // No automatic clipboard sync: with the phone in concurrent use, N
        // windows plus the phone would clobber each other. Explicit transfer
        // stays available via scrcpy's MOD+Shift+V (Ctrl+Shift+V here).
        '--no-clipboard-autosync',
        // Raw SDK key events, NOT the default mixed mode and NOT uhid:
        //  - mixed forwards digits/punctuation/shifted chars only via SDL
        //    TEXT_INPUT -> INJECT_TEXT, which never arrives for the embedded
        //    (reparented) SDL child, so '*', '!', '@' etc. were dropped while
        //    plain letters (raw keycode path) worked.
        //  - raw forwards every key as a display-targeted INJECT_KEYCODE
        //    with metastate (Shift+8 -> AKEYCODE_STAR), bypassing text/IME.
        //  - uhid would also work but is a global virtual HID device with
        //    no displayId: keystrokes route to the focused display and can
        //    leak into the phone's own foreground app (phone-parallel
        //    invariant), so it is deliberately not used.
        '--keyboard=sdk',
        '--raw-key-events',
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
    String? imePolicyOverride,
    bool? audioEnabledOverride,
    bool portraitLocked = false,
    bool useTexture = false,
  }) {
    if (useTexture && adbExePath != null) {
      return _launchTexture(
        deviceId,
        package,
        forceStop: forceStop,
        multiInstance: multiInstance,
        densityOverride: densityOverride,
        imePolicyOverride: imePolicyOverride,
        audioEnabledOverride: audioEnabledOverride,
        portraitLocked: portraitLocked,
      );
    }
    unawaited(_probeScrollStepSupport());
    return _launch(
      specForApp(
        deviceId,
        package,
        forceStop: forceStop,
        multiInstance: multiInstance,
        densityOverride: densityOverride,
        imePolicyOverride: imePolicyOverride,
        audioEnabledOverride: audioEnabledOverride,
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

  /// Phase-3 launch: no scrcpy.exe — the Dart stream client talks to
  /// scrcpy-server directly and frames land in a Flutter texture.
  Future<RunningWindow> _launchTexture(
    String deviceId,
    String package, {
    bool forceStop = false,
    bool multiInstance = false,
    int? densityOverride,
    String? imePolicyOverride,
    bool? audioEnabledOverride,
    bool portraitLocked = false,
  }) {
    final completer = Completer<RunningWindow>();
    _launchQueue = _launchQueue.then((_) async {
      RunningWindow? created;
      try {
        final adbExe = adbExePath!;
        final s = DesktopSettingsService.instance;
        final width = s.displayWidth.clamp(640, 3840);
        final height = s.displayHeight.clamp(480, 2160);
        final density = (densityOverride ?? s.resolvedDensity(vdWidthPx: width)).clamp(120, 640);
        final textureId = await TextureChannel.create();

        Future<String> runAdb(List<String> args) async {
          final res = await Process.run(adbExe, args);
          if (res.exitCode != 0) {
            throw StateError('adb ${args.join(' ')} failed (${res.exitCode}): ${res.stderr}');
          }
          return res.stdout.toString();
        }

        int? pendingDisplayId;
        void handleLog(String line) {
          _appendLog(line);
          final did = VirtualDisplayPolicy.parseDisplayId(line);
          if (did == null) return;
          final r = created;
          if (r != null) {
            r.virtualDisplayId = did;
            onDisplayCreated?.call(r, did);
          } else {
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
          startAppValue: _startAppValue(package, forceStop: forceStop, multiInstance: multiInstance),
          deferStartApp: true,
          displayWidth: width,
          displayHeight: height,
          density: density,
          bitrate: _resolveBitrate(s, width, height),
          maxFps: hostRefreshFps(),
          imePolicy: imePolicyOverride ?? s.imePolicy,
          onLog: handleLog,
        );
        final id = 'win-${_nextId++}';
        final running = RunningWindow(
          id: id,
          title: 'AndroidDesktop|$package',
          package: package,
          process: client.serverProcess,
          startedAt: DateTime.now(),
          deviceId: deviceId,
          textureId: textureId,
          streamClient: client,
        );
        running.appliedDensity = density;
        running.portraitLocked = portraitLocked;
        created = running;
        final pendingDid = pendingDisplayId;
        if (pendingDid != null) {
          running.virtualDisplayId = pendingDid;
          onDisplayCreated?.call(running, pendingDid);
        }
        _windows[id] = running;
        Win32Job.instance.assignChild(client.serverProcess.pid);
        _appendLog('> texture-stream $package scid=${client.scid.toRadixString(16).padLeft(8, '0')} texture=$textureId fps=${client.maxFps} density=$density');
        unawaited(client.serverProcess.exitCode.then((code) {
          running.exitCode = code;
          _appendLog('[$package] exited with code $code');
          _pruneExitedWindows();
          onWindowExited?.call(id);
        }));
        if (!completer.isCompleted) completer.complete(running);
      } catch (e) {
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
      final running = RunningWindow(
        id: id,
        title: spec.title,
        package: package,
        process: process,
        startedAt: DateTime.now(),
        deviceId: deviceId,
      );
      running.startAppDeferred = deferStartApp;
      running.portraitLocked = portraitLocked;
      running.startAppForceStop = startAppForceStop;
      running.startAppPackage = package;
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
          if (displayId != null) {
            running.virtualDisplayId = displayId;
            onDisplayCreated?.call(running, displayId);
          }
        }
      }

      process.stdout.transform(decoder).listen(processOutput);
      process.stderr.transform(decoder).listen(processOutput);
      unawaited(process.exitCode.then((code) {
        running.exitCode = code;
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

  /// Graceful teardown: ask the (possibly embedded) scrcpy window to close so
  /// SDL runs its shutdown path and the server cleans up, then hard-kill on
  /// timeout. Plain TerminateProcess leaves no chance for either.
  void close(String id) {
    final window = _windows[id];
    if (window == null || window.exitCode != null || _closing.contains(id)) return;
    _closing.add(id);
    unawaited(window.streamClient != null ? _closeTextureWindow(window) : _closeWindow(window));
  }

  Future<void> _closeTextureWindow(RunningWindow window) async {
    try {
      await window.streamClient?.dispose();
    } catch (_) {}
    try {
      window.process.kill();
    } catch (_) {}
    _closing.remove(window.id);
  }

  Future<void> _closeWindow(RunningWindow window) async {
    var hwnd = window.hwnd;
    if (hwnd == null && Platform.isWindows) {
      hwnd = Win32WindowService.findWindowForProcess(window.process.pid);
      window.hwnd = hwnd;
    }
    if (hwnd != null && hwnd != 0) {
      Win32WindowService.postClose(hwnd);
    } else {
      // Not embedded (or already gone): fall back to a signal-based stop.
      if (Platform.isWindows) {
        window.process.kill();
      } else {
        window.process.kill(ProcessSignal.sigterm);
      }
      _closing.remove(window.id);
      return;
    }
    try {
      await window.process.exitCode.timeout(const Duration(seconds: 3));
      _appendLog('[${window.package ?? 'mirror'}] closed gracefully');
    } catch (_) {
      _appendLog('[${window.package ?? 'mirror'}] did not close in 3s, terminating');
      window.process.kill();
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
