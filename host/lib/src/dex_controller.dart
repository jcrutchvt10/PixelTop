import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../src/adb_client.dart';
import '../src/app_data_paths.dart';
import '../src/app_icon_service.dart';
import '../src/apk_manifest_probe.dart';
import '../src/app_prefs_service.dart';
import '../src/companion_link.dart';
import '../src/companion_server.dart';
import '../src/companion_state.dart';
import '../src/desktop_settings_service.dart';
import '../src/engine_locator.dart';
import '../src/protocol.dart';
import '../src/scrcpy_manager.dart';
import '../src/virtual_display_policy.dart';
import '../src/win32_window_service.dart';

/// What a wireless pairing attempt actually achieved.
enum PairOutcome {
  /// Paired and connected: the device is usable immediately.
  pairedAndConnected,

  /// Paired, but no `_adb-tls-connect` service was advertised, so the user
  /// still has to run Connect.
  pairedNotConnected,
}

class AppEntry {
  const AppEntry({required this.package, this.customLabel});
  final String package;
  final String? customLabel;

  String get label {
    final cached = AppIconService.instance.getLabel(package);
    if (cached != null && cached.trim().isNotEmpty) return cached;
    if (customLabel != null && customLabel!.trim().isNotEmpty) return customLabel!;
    final leaf = package.split('.').last;
    return leaf.isEmpty ? package : leaf;
  }

  String get initial => label.isEmpty ? '?' : label[0].toUpperCase();
}

class DeviceModel {
  DeviceModel({
    required this.device,
    required this.model,
    required this.userPackages,
    required this.systemPackages,
    this.displayDensity,
  });
  final AdbDevice device;
  String model;
  final List<String> userPackages;
  final List<String> systemPackages;
  final int? displayDensity;
  List<String> get packages => [...userPackages, ...systemPackages];
}

/// Android keycodes used by the dock navigation buttons.
abstract final class AndroidKeycodes {
  static const back = 4;
  static const home = 3;
  static const appSwitch = 187;
}

class DexController extends ChangeNotifier {
  DexController({this.onWindowExited, this.autoLaunchPackage});

  final VoidCallback? onWindowExited;

  /// Package to launch automatically once a device connects (test hook via
  /// the --autolaunch command-line argument).
  final String? autoLaunchPackage;

  bool _autoLaunched = false;

  EngineInfo? engine;
  String? engineError;

  final CompanionState companion = CompanionState();
  late final CompanionLink _companionLink = CompanionLink(
    state: companion,
    onMessage: _handleCompanionMessage,
    onConnectionChanged: _handleCompanionConnectionChanged,
  );

  String? get companionError => _companionLink.error;
  set companionError(String? value) => _companionLink.error = value;
  String get reconnectPhase => _companionLink.reconnectPhase;
  set reconnectPhase(String value) => _companionLink.reconnectPhase = value;
  String get reconnectMessage => _companionLink.reconnectMessage;
  set reconnectMessage(String value) => _companionLink.reconnectMessage = value;

  AdbClient? _adb;
  VirtualDisplayPolicy? _displayPolicy;
  final _portraitLockedCache = <String, bool>{};
  AdbClient get adb {
    final client = _adb;
    if (client == null) {
      throw StateError('adb is not ready yet');
    }
    return client;
  }

  ScrcpyManager? _scrcpy;
  ScrcpyManager get scrcpy => _scrcpy ?? (throw StateError('engine is not ready yet'));

  bool busy = false;
  int _busyDepth = 0;
  String? lastError;
  String? statusMessage;

  /// Id of the app window the user last interacted with (drives the dock's
  /// Back/Home/Recents buttons). Maintained by the window layer.
  String? focusedWindowId;

  void setFocusedWindow(String? id) {
    if (focusedWindowId == id) return;
    focusedWindowId = id;
    final window = focusedWindow;
    if (window?.package != null) {
      unawaited(refreshAppLocation(window!.package));
    }
    notifyListeners();
  }

  RunningWindow? get focusedWindow {
    final id = focusedWindowId;
    if (id == null) return null;
    for (final window in openWindows) {
      if (window.id == id) return window;
    }
    return null;
  }

  final List<DeviceModel> devices = [];
  DeviceModel? selected;

  String query = '';

  void setQuery(String value) {
    query = value;
    notifyListeners();
  }

  bool tunnelReady = false;
  bool _sessionRestored = false;
  bool _companionSetupAttempted = false;
  Timer? _devicePollTimer;

  List<AppEntry> get userApps => _sortAlphabetically(_filterPackages(selected?.userPackages ?? const []));
  List<AppEntry> get systemApps => _sortAlphabetically(_filterPackages(selected?.systemPackages ?? const []));

  List<AppEntry> get visibleApps {
    return _sortAlphabetically(_filterPackages(selected?.packages ?? const []));
  }

  List<AppEntry> _filterPackages(List<String> packages) {
    final q = query.trim().toLowerCase();
    return packages
        .map((p) => AppEntry(package: p))
        .where((app) => q.isEmpty || app.label.toLowerCase().contains(q) || app.package.toLowerCase().contains(q))
        .toList();
  }

  List<AppEntry> _sortAlphabetically(List<AppEntry> apps) {
    return apps..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
  }

  Future<void> init() async {
    engineError = null;
    final located = await EngineLocator.locate();
    if (located == null) {
      engineError =
          'scrcpy engine not found. Expected dist/scrcpy-win64/scrcpy.exe (or engine/ next to the app) in the repository root, or set ANDROID_DESKTOP_ENGINE.';
      notifyListeners();
      return;
    }
    engine = located;
    final missing = await EngineLocator.verifyEngineFiles(located);
    if (missing.isNotEmpty) {
      engineError = 'Engine incomplete in ${located.directory}: missing ${missing.join(', ')}.';
      notifyListeners();
      return;
    }
    final adbPath = await AdbClient.findAdb(located.directory);
    if (adbPath == null) {
      engineError = 'adb not found. Set ANDROID_DESKTOP_ADB or keep adb.exe next to scrcpy.exe.';
      notifyListeners();
      return;
    }
    _adb = AdbClient(adbPath: adbPath);
    _scrcpy = ScrcpyManager(
      engine: located,
      onWindowExited: (_) => onWindowExited?.call(),
      onDisplayCreated: (window, displayId) async {
        final device = _deviceById(window.deviceId)?.device ?? selected?.device;
        if (device != null) {
          await _displayPolicy?.applyVirtualDisplay(
            device.id,
            displayId,
            density: window.appliedDensity ?? effectiveDisplayDensity,
            // Read at wm-density time: a layer commit may have re-fit
            // Auto density while earlier setup shells were in flight.
            densityNow: () => window.appliedDensity ?? effectiveDisplayDensity,
          );
        }
        unawaited(probePortraitLockedAfterStart(window));
      },
    );
    _scrcpy!.adbExePath = adbPath;
    _displayPolicy = VirtualDisplayPolicy(
      _adb!,
      (line) => _scrcpy?.appendExternalLog(line),
    );
    // Engine children left behind by a crashed/killed previous session would
    // keep virtual displays alive on the phone.
    unawaited(_sweepOrphanEngines());
    // And a scrcpy-server left on the device by a hard kill; kill it by pid
    // (shell owns app_process; root fallback if enabled). Best-effort.
    unawaited(_sweepOrphanServersOnDevice());
    await DesktopSettingsService.instance.init();
    // Rooted-device accelerator, default off; only retries FAILED shell cmds.
    _adb!.rootFallback = DesktopSettingsService.instance.useRootFallback;
    DesktopSettingsService.instance.addListener(_syncRootFallback);
    await AppIconService.instance.init();
    await AppPrefsService.instance.init();
    _scrcpy?.appendExternalLog('adb=$adbPath');
    await _startCompanionServer();
    notifyListeners();
    await refreshDevices();
    // Push-based hotplug; a slow poll remains as backstop in case the
    // track-devices stream cannot be opened. 60 s heartbeat (was 15 s): with
    // track-devices pushing changes, the poll only needs to reconcile
    // tunnel/companion state occasionally.
    unawaited(_adb?.startTrackDevices(() {
      unawaited(refreshDevices());
    }));
    _devicePollTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      if (!busy) unawaited(refreshDevices());
    });
  }

  /// Best-effort: kill any `scrcpy-server` (app_process) left on the device
  /// after a crashed host. No scrcpy client is running yet at startup, so any
  /// match is orphaned. Killing by explicit pid, never `killall app_process`.
  Future<void> _sweepOrphanServersOnDevice() async {
    final client = _adb;
    String? deviceId = selected?.device.id;
    if (deviceId == null && client != null) {
      try {
        final found = await client.devices();
        for (final d in found) {
          if (d.isReady) { deviceId = d.id; break; }
        }
      } catch (_) {}
    }
    if (deviceId == null || client == null) return;
    try {
      final out = await client.shell(deviceId, "ps -A -o PID,ARGS | grep scrcpy-server | grep -v grep");
      final pids = <String>[];
      for (final line in const LineSplitter().convert(out)) {
        final t = line.trim();
        if (t.isEmpty) continue;
        final first = t.split(RegExp(r'\s+')).first;
        if (int.tryParse(first) != null) pids.add(first);
      }
      if (pids.isEmpty) return;
      await client.shellOrRoot(deviceId, 'kill ${pids.join(' ')}');
      _scrcpy?.appendExternalLog('orphan sweep (device scrcpy-server): killed pids ${pids.join(',')}');
    } catch (_) {}
  }

  /// Kills scrcpy.exe processes whose image lives in our engine directory —
  /// i.e. orphans of a previous session that was killed without cleanup.
  /// Unrelated scrcpy installs are left alone.
  Future<void> _sweepOrphanEngines() async {
    final dir = engine?.directory;
    if (dir == null || !Platform.isWindows) return;
    final script = 'Get-CimInstance Win32_Process -Filter "Name=\'scrcpy.exe\'" | '
        'Where-Object { \$_.ExecutablePath -like \'$dir*\' } | '
        'ForEach-Object { Stop-Process -Id \$_.ProcessId -Force -ErrorAction SilentlyContinue }';
    try {
      final result = await Process.start(
        'powershell.exe',
        ['-NoProfile', '-NonInteractive', '-Command', script],
        runInShell: false,
      ).timeout(const Duration(seconds: 20));
      final code = await result.exitCode.timeout(const Duration(seconds: 20));
      _scrcpy?.appendExternalLog('orphan sweep (scrcpy.exe under $dir): exit $code');
    } catch (e) {
      _scrcpy?.appendExternalLog('orphan sweep failed: $e');
    }
  }

  bool _refreshing = false;
  bool _refreshPending = false;
  bool _everScanned = false;

  /// True while a `refreshDevices` scan is in flight. The UI uses this to
  /// avoid flashing the "connect a device" panel mid-refresh.
  bool get isRefreshing => _refreshing;

  /// True once at least one scan has completed. Avoids showing the
  /// "connect a device" panel before we've actually checked.
  bool get hasScanned => _everScanned;

  /// Re-scan devices. **Single-flight**: overlapping calls (adb
  /// `track-devices` push + 15 s poll + companion events + manual) coalesce;
  /// if one arrives while scanning, exactly one extra pass runs after.
  /// **Atomic swap**: `devices` is replaced as a whole; it is NEVER emptied
  /// transiently while async adb queries are in flight, so listeners never
  /// see `devices.isEmpty` for a connected phone.
  String _deviceSignature() =>
      '${devices.map((d) => '${d.device.id}:${d.model}:${d.userPackages.length}:${d.systemPackages.length}').join(',')}|${selected?.device.id}|$tunnelReady|${companion.connected}';

  /// [manual] refreshes (dock/settings buttons) show the spinner and always
  /// notify; background polls (15s timer, track-devices) are silent when
  /// nothing changed — previously every poll rebuilt the whole shell and
  /// re-synced every embedded window, causing visible flicker/defects.
  Future<void> refreshDevices({bool manual = false}) async {
    final client = _adb;
    if (client == null) return;
    if (_refreshing) {
      _refreshPending = true;
      return;
    }
    final before = _deviceSignature();
    _refreshing = true;
    try {
      do {
        _refreshPending = false;
        await _refreshDevicesOnce(client, manual: manual);
      } while (_refreshPending);
    } finally {
      _refreshing = false;
      _everScanned = true;
      if (manual || _deviceSignature() != before) {
        notifyListeners();
      }
    }
  }

  Future<void> _refreshDevicesOnce(AdbClient client, {bool manual = false}) async {
    await _guard(() async {
      await client.startServer();
      final found = await client.devices();
      final previousIds = devices.map((d) => d.device.id).join(',');
      final readyDevices = found.where((d) => d.isReady).toList();
      final models = await Future.wait(readyDevices.map((d) async {
        try { return await client.getModel(d.id); } catch (_) { return d.id; }
      }));
      final densities = await Future.wait(readyDevices.map((d) => client.getDisplayDensity(d.id)));
      // Background polls reuse the previous scan's package lists when the
      // device set is unchanged (pm list is the expensive part); manual
      // refresh and newly-appeared devices always rescan.
      final previousById = {for (final d in devices) d.device.id: d};
      final userPkgs = await Future.wait(readyDevices.map((d) async {
        final prev = previousById[d.id];
        if (prev != null && !manual) return prev.userPackages;
        try { return await client.listPackages(d.id, thirdParty: true); } catch (_) { return <String>[]; }
      }));
      final systemPkgs = await Future.wait(readyDevices.map((d) async {
        final prev = previousById[d.id];
        if (prev != null && !manual) return prev.systemPackages;
        try { return await client.listSystemPackages(d.id); } catch (_) { return <String>[]; }
      }));
      final next = <DeviceModel>[
        for (var i = 0; i < readyDevices.length; i++)
          DeviceModel(
            device: readyDevices[i],
            model: models[i],
            userPackages: userPkgs[i],
            systemPackages: systemPkgs[i],
            displayDensity: densities[i],
          ),
      ];
      // Atomic swap; never an intermediate empty list.
      devices
        ..clear()
        ..addAll(next);
      if (devices.isEmpty) {
        selected = null;
        focusedWindowId = null;
      } else {
        final stillThere = devices.where((d) => d.device.id == selected?.device.id);
        selected = stillThere.isNotEmpty ? stillThere.first : devices.first;
      }
      final deviceIdsChanged = devices.map((d) => d.device.id).join(',') != previousIds;
      if (deviceIdsChanged) {
        tunnelReady = false;
        _companionSetupAttempted = false;
      }
      final ready = selected;
      if (ready != null) {
        // If the previous session died without restoring the phone-wide
        // windowing globals, put them back before (possibly) re-applying.
        await _displayPolicy?.restoreAfterUncleanShutdown(ready.device.id);
        if (DesktopSettingsService.instance.applyWindowingPolicy) {
          await _displayPolicy?.applyDeviceDefaults(ready.device.id);
        }
        try {
          await client.reverse(ready.device.id, CompanionServer.defaultPort);
          tunnelReady = true;
          if (!companion.connected) {
            await _autoSetupCompanion(ready.device.id);
          }
        } catch (_) {
          tunnelReady = false;
        }
      }
      if (deviceIdsChanged && selected == null) {
        statusMessage = 'Device disconnected.';
      } else if (devices.isEmpty) {
        statusMessage = 'No devices attached.';
      } else {
        statusMessage = 'Connected to ${devices.length} device(s).';
      }
      if (!_sessionRestored && DesktopSettingsService.instance.restorePreviousSession && selected != null && scrcpy.windows.isEmpty) {
        _sessionRestored = true;
        unawaited(restorePreviousSession());
      }
      // Test hook: --autolaunch=<pkg> (bypasses the consent dialog on purpose
      // so the raw launch path can be reproduced).
      final auto = autoLaunchPackage;
      if (auto != null && !_autoLaunched && selected != null && scrcpy.windows.isEmpty) {
        _autoLaunched = true;
        statusMessage = 'Auto-launching $auto…';
        _scrcpy?.appendExternalLog('autolaunch: $auto');
        unawaited(_guard(() async {
          final autoPortraitLocked = await isPortraitLockedPackage(selected!.device.id, auto);
          await scrcpy.launchApp(selected!.device.id, auto,
              densityOverride: effectiveDisplayDensity,
              portraitLocked: autoPortraitLocked,
              useTexture: DesktopSettingsService.instance.renderMode == 'texture');
          unawaited(refreshAppLocation(auto));
        }));
      }
    }, setBusy: manual, notify: false);
  }

  Future<void> selectDevice(DeviceModel device) async {
    selected = device;
    tunnelReady = false;
    notifyListeners();
  }

  Future<void> setUpReverseTunnel({int port = CompanionServer.defaultPort}) async {
    final device = selected?.device;
    if (device == null) return;
    await _guard(() async {
      await adb.reverse(device.id, port);
      tunnelReady = true;
      statusMessage = 'Reverse tunnel tcp:$port -> tcp:$port ready for companion APK.';
    });
  }

  /// Wireless-debugging targets currently advertised over mDNS. Empty when
  /// adb is too old for `adb mdns`, in which case the dialogs fall back to
  /// typing the address.
  Future<List<MdnsService>> discoverWirelessTargets() async {
    try {
      await adb.startServer();
      return await adb.mdnsServices();
    } catch (_) {
      return const [];
    }
  }

  Future<void> connectWireless(String hostPort) async {
    await _guard(() async {
      await adb.startServer();
      final out = await adb.connectWireless(hostPort);
      statusMessage = out.trim();
      await refreshDevices();
    });
  }

  /// Pairs, then connects to the *connect* port mDNS advertises for the same
  /// device.
  ///
  /// Android uses one port for pairing (`_adb-tls-pairing._tcp`) and a
  /// different one for connecting (`_adb-tls-connect._tcp`). A successful
  /// `adb pair` on its own leaves the device unusable, which is the single
  /// most common way wireless debugging appears "broken", so this closes the
  /// gap and reports which half succeeded.
  Future<PairOutcome?> pairWireless(String hostPort, String code) async {
    PairOutcome? outcome;
    await _guard(() async {
      await adb.startServer();
      final paired = (await adb.pair(hostPort, code)).trim();
      final ip = hostPort.split(':').first;
      final target = await _connectTargetFor(ip);
      if (target == null) {
        statusMessage =
            '$paired — paired, but the connect port was not advertised. Use Connect to finish.';
        outcome = PairOutcome.pairedNotConnected;
        return;
      }
      final connected = (await adb.connectWireless(target)).trim();
      statusMessage = '$paired · $connected';
      await refreshDevices();
      outcome = PairOutcome.pairedAndConnected;
    });
    return outcome;
  }

  Future<String?> _connectTargetFor(String ip) async {
    final services = await adb.mdnsServices();
    for (final service in services) {
      if (service.isConnect && service.host == ip) return service.hostPort;
    }
    return null;
  }

  /// View-only by default: mirroring with control injects input on display 0
  /// and competes with whoever is physically using the phone.
  Future<void> mirrorPhone({bool? control}) async {
    final device = selected;
    if (device == null) return;
    await _guard(() async {
      final interactive = control ?? !DesktopSettingsService.instance.mirrorViewOnly;
      await scrcpy.launchMirror(device.device.id, device.model, control: interactive);
    });
  }

  /// Which displays an app's tasks currently live on (0 = the phone's own
  /// screen). Empty when unknown.
  Future<Set<int>> appDisplays(String package) async {
    // Companion-reported foreground map first (UsageStats, per display):
    // cheap and stable. Falls through to dumpsys scraping when the package
    // is not currently focused anywhere (background tasks have no focus
    // frame, but dumpsys still knows which display their task sits on).
    final focusMap = companion.displayFocus;
    if (focusMap.isNotEmpty) {
      final focused = focusMap.entries.where((e) => e.value == package).map((e) => e.key).toSet();
      if (focused.isNotEmpty) return focused;
    }
    final device = selected?.device;
    if (device == null) return const {};
    try {
      final out = await adb.shell(device.id, 'dumpsys activity activities');
      var currentDisplay = 0;
      final displays = <int>{};
      for (final rawLine in const LineSplitter().convert(out)) {
        final displayMatch = RegExp(r'Display #(\d+)').firstMatch(rawLine);
        if (displayMatch != null) {
          currentDisplay = int.tryParse(displayMatch.group(1)!) ?? currentDisplay;
          continue;
        }
        if ((rawLine.contains('ResumedActivity') ||
                rawLine.contains('mFocusedApp') ||
                rawLine.contains('topResumedActivity')) &&
            rawLine.contains(package)) {
          displays.add(currentDisplay);
        }
      }
      return displays;
    } catch (_) {
      return const {};
    }
  }

  /// Display an app currently lives on, or null when unknown. 0 = the phone.
  Future<int?> appDisplay(String package) async {
    final displays = await appDisplays(package);
    if (displays.isEmpty) return null;
    return displays.contains(0) ? 0 : displays.first;
  }

  /// Where each app currently lives, refreshed on focus and after launches.
  final Map<String, Set<int>> appLocations = {};

  bool isAppOnPhone(String? package) =>
      package != null && (appLocations[package]?.contains(0) ?? false);

  Future<void> refreshAppLocation(String? package) async {
    if (package == null) return;
    final displays = await appDisplays(package);
    appLocations[package] = displays;
    notifyListeners();
  }

  /// Move an app's task to the phone's own display and close its window.
  Future<void> sendToPhone(RunningWindow window) async {
    final device = _deviceById(window.deviceId)?.device;
    final package = window.package;
    if (device == null || package == null) return;
    if (!ScrcpyManager.isValidPackage(package)) return;
    await _guard(() async {
      await adb.shellOrRoot(
        device.id,
        'am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p $package --display 0',
      );
      statusMessage = '$package moved to the phone.';
      closeWindow(window.id);
      unawaited(refreshAppLocation(package));
    });
  }

  Future<void> launchApp(AppEntry app, {bool forceStop = false, bool multiInstance = false}) {
    return launchPackage(app.package, forceStop: forceStop, multiInstance: multiInstance);
  }

  /// Whether the app must be force-stopped when its window closes (per-app
  /// preference from the title bar's Shift+click, or the remember dialog).
  bool shouldQuitOnClose(String package) => AppPrefsService.instance.quitOnClose(package);

  /// Quit an app outright (force-stop) and close its windows. Explicit action
  /// only: the default close returns the app to the phone.
  Future<void> quitApp(String package) async {
    if (!ScrcpyManager.isValidPackage(package)) return;
    final targets = openWindows.where((w) => w.package == package).toList();
    final deviceIds = <String>{for (final w in targets) w.deviceId};
    for (final window in targets) {
      closeWindow(window.id);
    }
    await _guard(() async {
      for (final id in deviceIds) {
        final device = _deviceById(id)?.device;
        if (device == null) continue;
        await adb.shellOrRoot(device.id, 'am force-stop $package');
      }
      statusMessage = '$package quit.';
    });
  }

  int get effectiveDisplayDensity {
    final s = DesktopSettingsService.instance;
    // Auto resolves against the configured VD width here; resize commits
    // refine per-window via applyAutoDensity.
    return s.resolvedDensity(deviceDensity: selected?.displayDensity, vdWidthPx: s.displayWidth);
  }

  /// Portrait-lock probe from the APK manifest (static
  /// android:screenOrientation of the launcher activity). dumpsys and
  /// pm dump only report the *effective* orientation of a running
  /// record, which follows the current display: a FULL_USER app on the
  /// portrait phone display reads PORTRAIT there, which made the
  /// portrait-VD decision self-confirming. The manifest is static.
  Future<bool> _queryPortraitLocked(String deviceId, String package) async {
    try {
      final adbExe = adb.adbPath;
      if (adbExe == null) return false;
      final pathOut = await adb.shell(deviceId, 'pm path $package');
      String? apkPath;
      for (final line in pathOut.split('\n')) {
        final t = line.trim();
        if (t.startsWith('package:')) {
          apkPath = t.substring(8);
          break;
        }
      }
      if (apkPath == null || apkPath.isEmpty) return false;
      final tmp = File(
          '${Directory.systemTemp.path}/androidex_probe_${DateTime.now().microsecondsSinceEpoch}.apk');
      try {
        final r = await Process.run(adbExe, ['-s', deviceId, 'pull', apkPath, tmp.path]);
        if (r.exitCode != 0 || !await tmp.exists()) return false;
        final bytes = await tmp.readAsBytes();
        return parseApkManifestOrientation(bytes).portraitLocked;
      } finally {
        try {
          await tmp.delete();
        } catch (_) {}
      }
    } catch (_) {
      return false;
    }
  }

  Future<bool> isPortraitLockedPackage(String deviceId, String package) async {
    final key = '$deviceId|$package';
    final cached = _portraitLockedCache[key];
    if (cached != null) return cached;
    final locked = await _queryPortraitLocked(deviceId, package);
    _portraitLockedCache[key] = locked;
    return locked;
  }

  /// Flag the window portrait-locked from the manifest probe; the layer
  /// then re-commits at a portrait size (one resize). One-shot: the
  /// manifest answer is static and cached per device+package.
  Future<void> probePortraitLockedAfterStart(RunningWindow window) async {
    final pkg = window.package;
    if (pkg == null || window.portraitLocked) return;
    final locked = await isPortraitLockedPackage(window.deviceId, pkg);
    if (locked) {
      window.portraitLocked = true;
      notifyListeners();
    }
  }

  Future<void> launchPackage(String package, {bool forceStop = false, bool multiInstance = false}) async {
    final device = selected;
    if (device == null) return;
    if (!ScrcpyManager.isValidPackage(package)) {
      lastError = 'Invalid package name: $package';
      notifyListeners();
      return;
    }
    await _guard(() async {
      if (DesktopSettingsService.instance.applyWindowingPolicy) {
        await _displayPolicy?.applyDeviceDefaults(device.device.id);
      }
      final portraitLocked = await isPortraitLockedPackage(device.device.id, package);
      await scrcpy.launchApp(
        device.device.id,
        package,
        forceStop: forceStop,
        multiInstance: multiInstance,
        densityOverride: effectiveDisplayDensity,
        imePolicyOverride: AppPrefsService.instance.imePolicy(package),
        audioEnabledOverride: AppPrefsService.instance.audioEnabled(package),
        portraitLocked: portraitLocked,
        useTexture: DesktopSettingsService.instance.renderMode == 'texture',
      );
      _saveSession();
      unawaited(refreshAppLocation(package));
    });
  }

  void closeWindow(String id) {
    scrcpy.close(id);
    if (focusedWindowId == id) {
      focusedWindowId = null;
    }
    notifyListeners();
  }

  /// Dock navigation for the focused window's virtual display. Key events are
  /// injected per display (`input -d N`), so they never touch the phone's own
  /// foreground app.
  DeviceModel? _deviceById(String? id) {
    if (id == null) return selected;
    for (final d in devices) {
      if (d.device.id == id) return d;
    }
    return selected;
  }

  Future<void> sendNavKey(int keycode) async {
    final window = focusedWindow;
    final displayId = window?.virtualDisplayId;
    if (displayId == null) return;
    // Target the window's OWN device (multi-device groundwork), not
    // whichever device is currently selected in the UI.
    final device = _deviceById(window?.deviceId);
    if (device == null) return;
    await _guard(() async {
      await adb.shellOrRoot(device.device.id, 'input -d $displayId keyevent $keycode');
    });
  }

  /// Paste the PC clipboard into the focused app window, unicode-safe:
  /// the companion sets the device clipboard, then Ctrl+V is injected as a
  /// chord on that window's virtual display. Covers emoji/CJK/dead keys
  /// that raw PC key events cannot express.
  Future<void> pasteToFocusedWindow() async {
    final window = focusedWindow;
    final device = selected;
    if (window == null || device == null) {
      statusMessage = 'Focus an app window first, then paste.';
      notifyListeners();
      return;
    }
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text == null || text.isEmpty) {
      statusMessage = 'PC clipboard is empty.';
      notifyListeners();
      return;
    }
    await sendCompanionMessage({'type': 'clipboard.set', 'text': text});
    final displayId = window.virtualDisplayId;
    if (displayId == null) {
      statusMessage = 'Window display not ready yet — paste again in a moment.';
      notifyListeners();
      return;
    }
    await _guard(() async {
      // KEYCODE_PASTE (279), not a Ctrl+V chord: Compose text fields ignore
      // Ctrl+V arriving from the virtual keyboard, but handle KEYCODE_PASTE
      // (verified on device). The clipboard was set by the companion above.
      // Plain shell(), not shellOrRoot: `input keyevent` needs no privilege,
      // and shellOrRoot's retry-as-root would paste a second copy if the
      // first attempt were reported as failed after executing.
      await adb.shell(device.device.id, 'input -d $displayId keyevent 279');
      statusMessage = 'Pasted into ${window.package ?? 'focused window'}.';
    });
  }

  /// Embedded-mode deferred app start: the window is embedded and the VD
  /// flex-sized to the card BEFORE the app launches, so apps that cache
  /// their first surface/metrics (React Native, some engines) render at
  /// the right aspect instead of stretching into the resized display.
  Future<void> _launchDeferredApp(RunningWindow window, AdbDevice device, int displayId) async {
    if (!window.startAppDeferred || window.startAppLaunched) return;
    final pkg = window.startAppPackage;
    if (pkg == null) return;
    window.startAppLaunched = true;
    try {
      if (window.startAppForceStop) {
        await adb.shell(device.id, 'am force-stop $pkg');
      }
      final component = await _resolveMainActivity(device.id, pkg);
      if (component == null) {
        _scrcpy?.appendExternalLog('deferred start: no main activity resolved for $pkg');
        return;
      }
      await adb.shell(
        device.id,
        'am start --display $displayId -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n $component',
      );
      _scrcpy?.appendExternalLog('deferred start: $component on display $displayId');
      unawaited(probePortraitLockedAfterStart(window));
    } catch (e) {
      _scrcpy?.appendExternalLog('deferred start FAILED for $pkg: $e');
    }
  }

  Future<String?> _resolveMainActivity(String deviceId, String pkg) async {
    final out = await adb.shell(
      deviceId,
      'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER $pkg',
    );
    String? found;
    for (final line in const LineSplitter().convert(out)) {
      final t = line.trim();
      if (RegExp(r'^[\w.]+/[\w.]+$').hasMatch(t)) found = t;
    }
    return found;
  }

  Future<void> syncVirtualDisplayForWindow(RunningWindow window, {int? width, int? height}) async {
    final device = selected?.device;
    if (device == null) return;
    int? displayId = window.virtualDisplayId;
    if (displayId == null) {
      final ids = await _displayPolicy?.findScrcpyDisplayIds(device.id) ?? const [];
      if (ids.isNotEmpty) {
        displayId = ids.last;
        window.virtualDisplayId = displayId;
      }
    }
    if (displayId != null) {
      await _displayPolicy?.applyVirtualDisplay(
        device.id,
        displayId,
        density: effectiveDisplayDensity,
      );
      await _launchDeferredApp(window, device, displayId);
    }
  }

  /// Applies the current [effectiveDisplayDensity] immediately to all open
  /// virtual displays that have reported a display id.
  /// Auto density: keep ~1280 logical px wide as cards resize. Applied live
  /// via `wm density` on resize commit only (never per drag frame), with
  /// 4-dpi hysteresis. No-op unless Settings density is Auto.
  Future<void> applyAutoDensity(RunningWindow window, int widthPx) async {
    final s = DesktopSettingsService.instance;
    if (s.displayDensity != DesktopSettingsService.densityAuto) return;
    final device = _deviceById(window.deviceId)?.device ?? selected?.device;
    if (device == null || widthPx <= 0) return;
    int? displayId = window.virtualDisplayId;
    if (displayId == null) {
      // Display-created log line missed (race): resolve from dumpsys
      // instead of silently never applying density for this window.
      final ids = await _displayPolicy?.findScrcpyDisplayIds(device.id) ?? const [];
      if (ids.isNotEmpty) {
        displayId = ids.last;
        window.virtualDisplayId = displayId;
      }
    }
    if (displayId == null) return;
    final density = autoFitDensity(widthPx);
    final applied = window.appliedDensity;
    if (applied != null && (density - applied).abs() < 4) return;
    window.appliedDensity = density;
    try {
      await adb.shellOrRoot(device.id, 'wm density $density -d $displayId');
      _scrcpy?.appendExternalLog('auto-density ${density}dpi @${widthPx}px -> display $displayId');
    } catch (e) {
      _scrcpy?.appendExternalLog('auto-density FAILED for display $displayId: $e');
    }
  }

  Future<void> applyDensityToOpenWindows() async {
    final device = selected?.device;
    if (device == null) return;
    final density = effectiveDisplayDensity;
    for (final window in openWindows) {
      final displayId = window.virtualDisplayId;
      if (displayId == null) continue;
      try {
        await adb.shellOrRoot(device.id, 'wm density $density -d $displayId');
        window.appliedDensity = density;
      } catch (e) {
        _scrcpy?.appendExternalLog('windowing: FAILED `wm density $density -d $displayId`: $e');
      }
    }
  }

  void notifyWindowState() {
    _saveSession();
    notifyListeners();
  }

  void closeAllWindows() => scrcpy.closeAll();

  Future<void> restoreDeviceWindowingDefaults() async {
    final device = selected?.device;
    if (device == null) return;
    await _guard(() async {
      await _displayPolicy?.restoreDeviceDefaults(device.id);
      statusMessage = 'Device windowing defaults restored.';
    });
  }

  List<String> engineLog() => _scrcpy?.logLines ?? const [];

  List<RunningWindow> get openWindows => _scrcpy?.windows ?? const [];

  String buildDiagnostics() {
    final buf = StringBuffer();
    buf.writeln('Android Desktop diagnostics');
    buf.writeln('generated=${DateTime.now().toIso8601String()}');
    buf.writeln('engine=${engine?.scrcpyPath ?? 'missing'} (${engine?.source ?? 'n/a'})');
    buf.writeln('engineError=${engineError ?? ''}');
    buf.writeln('companionError=${companionError ?? ''}');
    buf.writeln('tunnelReady=$tunnelReady');
    buf.writeln('reconnectPhase=$reconnectPhase');
    buf.writeln('companionConnected=${companion.connected}');
    final deviceId = selected?.device.id ?? 'none';
    final maskedId = deviceId.length > 4 ? '...${deviceId.substring(deviceId.length - 4)}' : deviceId;
    buf.writeln('device=${selected?.model ?? 'none'} ($maskedId)');
    buf.writeln('focusedWindow=${focusedWindowId ?? 'none'}');
    buf.writeln(Win32WindowService.keyboardBridgeStatus);
    buf.writeln('memory: rss=${(ProcessInfo.currentRss >> 20)} MB peak=${(ProcessInfo.maxRss >> 20)} MB');
    buf.writeln('adb=${_adb?.adbPath ?? 'missing'}');
    buf.writeln('windows=${openWindows.length}');
    for (final w in openWindows) {
      buf.writeln('window id=${w.id} pkg=${w.package ?? 'mirror'} display=${w.virtualDisplayId ?? 'pending'} pid=${w.process.pid} exit=${w.exitCode}');
      final sc = w.streamClient;
      if (sc != null) buf.writeln(sc.stats.snapshot());
    }
    buf.writeln('--- engine log (last 120) ---');
    final log = engineLog();
    for (final line in log.skip(log.length > 120 ? log.length - 120 : 0)) {
      buf.writeln(line);
    }
    return buf.toString();
  }

  bool get showCompanionReconnect {
    if (selected == null || companion.connected || companionError != null) return false;
    final lostAt = _companionLink.companionLostAt;
    if (lostAt == null) return false;
    return DateTime.now().difference(lostAt) >= const Duration(seconds: 4);
  }

  Future<bool> sendCompanionMessage(Map<String, dynamic> message) => _companionLink.send(message);

  Future<void> mediaCommand(String command, {String? packageName}) async {
    final message = <String, dynamic>{'type': command};
    if (packageName != null && packageName.isNotEmpty) {
      message['package'] = packageName;
    }
    await sendCompanionMessage(message);
  }

  Future<void> setMusicVolume(int index) async {
    await sendCompanionMessage({'type': 'volume.set', 'stream': 3, 'index': index});
  }

  Future<void> openCompanionApp() async {
    final device = selected?.device;
    if (device == null) return;
    await _guard(() async {
      await adb.shell(device.id, 'am start -n com.androidex.companion/.MainActivity');
      statusMessage = 'Android Desktop Companion opened on the device.';
    });
  }

  void clearNotifications() {
    companion.clearNotifications();
    // Also clear on the device (NotificationListenerService.cancelAllNotifications).
    unawaited(sendCompanionMessage({'type': 'notification.clear_all'}));
  }

  void dismissNotification(String key) => companion.dismissNotification(key);

  /// Reply to a notification through the companion (RemoteInput).
  Future<bool> replyToNotification(String key, String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return Future.value(false);
    return sendCompanionMessage({'type': 'notification.reply', 'key': key, 'text': trimmed});
  }

  Future<void> _startCompanionServer() async {
    await _companionLink.start();
  }

  Future<void> reconnectCompanion() async {
    final device = selected?.device;
    if (device == null) return;
    reconnectPhase = 'reconnect';
    reconnectMessage = 'Re-opening the reverse tunnel and companion service…';
    notifyListeners();
    try {
      await adb.reverse(device.id, CompanionServer.defaultPort);
      tunnelReady = true;
      await _startCompanionOnDevice(device.id);
      _companionLink.reconnectAttempts++;
      if (_companionLink.reconnectAttempts >= 3) {
        reconnectPhase = 'failed';
        reconnectMessage = 'Automatic reconnect did not finish. Open the companion app on the phone, grant notification access, then retry.';
      }
    } catch (e) {
      reconnectPhase = 'failed';
      reconnectMessage = 'Reconnect failed: $e';
    }
    notifyListeners();
  }

  /// Zero-touch companion preparation, all through the unprivileged shell:
  /// grant the notification listener, grant POST_NOTIFICATIONS, exempt the
  /// bridge from battery idling, then start the foreground service. The full
  /// grant sequence runs once per device connection; later refreshes only
  /// (re)start the service.
  Future<void> _autoSetupCompanion(String deviceId) async {
    final full = !_companionSetupAttempted;
    if (!DesktopSettingsService.instance.autoSetupCompanion || !full) {
      await _startCompanionOnDevice(deviceId);
      return;
    }
    try {
      final installed = await adb.shell(deviceId, 'pm path com.androidex.companion');
      if (!installed.contains('package:')) {
        await _startCompanionOnDevice(deviceId);
        return;
      }
    } catch (_) {
      // Unknown install state: try to start it anyway.
      await _startCompanionOnDevice(deviceId);
      return;
    }
    final commands = [
      'cmd notification allow_listener com.androidex.companion/.DexNotificationListenerService',
      'pm grant com.androidex.companion android.permission.POST_NOTIFICATIONS',
      'pm grant com.androidex.companion android.permission.PACKAGE_USAGE_STATS',
      'cmd deviceidle whitelist +com.androidex.companion',
      'am set-standby-bucket com.androidex.companion active',
    ];
    for (final command in commands) {
      try {
        await adb.shellOrRoot(deviceId, command);
      } catch (e) {
        _scrcpy?.appendExternalLog('companion setup: `$command` failed: $e');
      }
    }
    await _startCompanionOnDevice(deviceId);
    _companionSetupAttempted = true;
  }

  void _handleCompanionMessage(Map<String, dynamic> message) {
    companion.updateFromMessage(message);
    final type = message['type']?.toString() ?? '';
    if (type == 'companion.hello') {
      final expectedToken = DesktopSettingsService.instance.companionAuthToken.trim();
      final providedToken = message['token']?.toString().trim() ?? '';
      if (expectedToken.isNotEmpty && providedToken != expectedToken) {
        statusMessage = 'Companion rejected: invalid auth token.';
        reconnectPhase = 'failed';
        reconnectMessage = 'Companion auth token mismatch. Configure the same token on host and companion.';
        notifyListeners();
        return;
      }
      statusMessage = 'Companion connected to ${companion.deviceModel.isEmpty ? 'device' : companion.deviceModel}.';
      _companionLink.markHello();
      sendCompanionMessage({
        'type': 'apps.request_catalog',
        'known_icon_packages': AppIconService.instance.packagesWithIcons,
        'known_icon_hashes': AppIconService.instance.iconHashes,
      });
    } else if (type == 'apps.catalog') {
      final list = message['apps'];
      if (list is List) {
        AppIconService.instance.saveCatalog(list);
      }
    }
    notifyListeners();
  }

  void _handleCompanionConnectionChanged(bool value) {
    if (value) {
      statusMessage = 'Companion connected.';
      sendCompanionMessage(hostHelloFrame());
      sendCompanionMessage({
        'type': 'apps.request_catalog',
        'known_icon_packages': AppIconService.instance.packagesWithIcons,
        'known_icon_hashes': AppIconService.instance.iconHashes,
      });
    } else {
      statusMessage = 'Companion disconnected.';
      if (selected != null) {
        _companionLink.scheduleReconnect(reconnectCompanion);
      }
    }
    notifyListeners();
  }

  Future<void> _startCompanionOnDevice(String deviceId) async {
    // Never swallow silently: a failed start must be diagnosable from the
    // engine log. (The user can still start it from the companion activity.)
    // shellOrRoot: `DexConnectionService` is protected by a self-signature
    // `START_BRIDGE` permission; on Android 17 an unprivileged `adb shell`
    // (uid=2000) is DENIED, so we retry as root when the shell path fails
    // AND root is present AND `useRootFallback` is on. Without root the
    // unprivileged attempt + log still happens; nothing here REQUIRES root.
    // Deliver the auth token as an intent extra so the companion persists
    // it and presents it in companion.hello (see CompanionServer). Hex
    // tokens need no shell quoting.
    final token = DesktopSettingsService.instance.companionAuthToken.trim();
    final tokenExtra = token.isEmpty ? '' : ' --es auth_token $token';
    try {
      final out = await adb.shellOrRoot(deviceId, 'am start-foreground-service -n com.androidex.companion/.DexConnectionService$tokenExtra');
      _scrcpy?.appendExternalLog('companion start-foreground-service: ${out.trim()}');
      return;
    } catch (e) {
      _scrcpy?.appendExternalLog('companion start-foreground-service failed: $e');
    }
    try {
      final out = await adb.shellOrRoot(deviceId, 'am startservice -n com.androidex.companion/.DexConnectionService$tokenExtra');
      _scrcpy?.appendExternalLog('companion startservice fallback: ${out.trim()}');
    } catch (e) {
      _scrcpy?.appendExternalLog('companion startservice fallback failed: $e');
      // The user can still start it from the companion activity.
    }
  }

  File _sessionFile() => AppDataPaths.lastSession();

  void _saveSession() {
    try {
      final packages = <String>[];
      for (final w in scrcpy.windows) {
        final pkg = w.package;
        if (pkg != null && pkg.isNotEmpty && !packages.contains(pkg)) {
          packages.add(pkg);
        }
      }
      _sessionFile().writeAsStringSync(jsonEncode({'packages': packages, 'savedAt': DateTime.now().toIso8601String()}));
    } catch (_) {}
  }

  Future<void> restorePreviousSession() async {
    final device = selected;
    if (device == null) return;
    List<String> packages = const [];
    try {
      final file = _sessionFile();
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map && decoded['packages'] is List) {
        packages = (decoded['packages'] as List).whereType<String>().where((p) => p.isNotEmpty).toList();
      }
    } catch (_) {
      return;
    }
    if (packages.isEmpty) return;
    for (final pkg in packages) {
      // A tampered session file must never inject shell args; skip invalid names.
      if (!ScrcpyManager.isValidPackage(pkg)) continue;
      if (scrcpy.windows.any((w) => w.package == pkg)) continue;
      try {
        await launchPackage(pkg);
      } catch (_) {}
    }
  }

  void _syncRootFallback() {
    _adb?.rootFallback = DesktopSettingsService.instance.useRootFallback;
  }

  bool _shutdownStarted = false;

  @override
  void dispose() {
    unawaited(shutdown());
    super.dispose();
  }

  /// Best-effort async teardown. dispose() can't await, so callers that can
  /// (and tests) should `await shutdown()`. Idempotent.
  ///
  /// Order: stop tracking -> close all engine windows (graceful, kills the
  /// scrcpy children; the Win32 kill-on-close job is the backstop) -> restore
  /// any phone-wide windowing globals we changed (only if dirty) -> tear down
  /// the companion link. The dirty-flag + snapshot next-launch restore in
  /// VirtualDisplayPolicy remains as a backstop for a hard kill/crash.
  Future<void> shutdown() async {
    if (_shutdownStarted) return;
    _shutdownStarted = true;
    _devicePollTimer?.cancel();
    _devicePollTimer = null;
    DesktopSettingsService.instance.removeListener(_syncRootFallback);
    final adbClient = _adb;
    final deviceId = selected?.device.id;
    try {
      scrcpy.closeAll();
    } catch (_) {}
    try {
      await adbClient?.stopTrackDevices();
    } catch (_) {}
    if (adbClient != null && deviceId != null) {
      try {
        await _displayPolicy?.restoreAfterUncleanShutdown(deviceId);
      } catch (_) {}
    }
    _companionLink.dispose();
  }

  Future<void> _guard(Future<void> Function() action, {bool setBusy = true, bool notify = true}) async {
    if (setBusy) {
      _busyDepth++;
      busy = true;
    }
    lastError = null;
    if (notify) notifyListeners();
    try {
      await action();
    } catch (e) {
      lastError = e.toString();
    } finally {
      if (setBusy) {
        _busyDepth--;
        busy = _busyDepth > 0;
      }
      if (notify) notifyListeners();
    }
  }
}
