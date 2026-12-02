import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../src/adb_client.dart';
import '../src/app_data_paths.dart';
import '../src/app_icon_service.dart';
import '../src/app_prefs_service.dart';
import '../src/companion_link.dart';
import '../src/companion_server.dart';
import '../src/companion_state.dart';
import '../src/desktop_settings_service.dart';
import '../src/engine_locator.dart';
import '../src/protocol.dart';
import '../src/scrcpy_manager.dart';
import '../src/virtual_display_policy.dart';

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
        final device = selected?.device;
        if (device != null) {
          await _displayPolicy?.applyVirtualDisplay(
            device.id,
            displayId,
            density: effectiveDisplayDensity,
          );
        }
      },
    );
    _displayPolicy = VirtualDisplayPolicy(
      _adb!,
      (line) => _scrcpy?.appendExternalLog(line),
    );
    // Engine children left behind by a crashed/killed previous session would
    // keep virtual displays alive on the phone.
    unawaited(_sweepOrphanEngines());
    await DesktopSettingsService.instance.init();
    await AppIconService.instance.init();
    await AppPrefsService.instance.init();
    _scrcpy?.appendExternalLog('adb=$adbPath');
    await _startCompanionServer();
    notifyListeners();
    await refreshDevices();
    // Push-based hotplug; a slow poll remains as backstop in case the
    // track-devices stream cannot be opened.
    unawaited(_adb?.startTrackDevices(() {
      unawaited(refreshDevices());
    }));
    _devicePollTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!busy) unawaited(refreshDevices());
    });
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

  Future<void> refreshDevices() async {
    final client = _adb;
    if (client == null) return;
    await _guard(() async {
      await client.startServer();
      final found = await client.devices();
      final previousIds = devices.map((d) => d.device.id).join(',');
      devices.clear();
      final readyDevices = found.where((d) => d.isReady).toList();
      final models = await Future.wait(readyDevices.map((d) async {
        try { return await client.getModel(d.id); } catch (_) { return d.id; }
      }));
      final densities = await Future.wait(readyDevices.map((d) => client.getDisplayDensity(d.id)));
      final userPkgs = await Future.wait(readyDevices.map((d) async {
        try { return await client.listPackages(d.id, thirdParty: true); } catch (_) { return <String>[]; }
      }));
      final systemPkgs = await Future.wait(readyDevices.map((d) async {
        try { return await client.listSystemPackages(d.id); } catch (_) { return <String>[]; }
      }));
      for (var i = 0; i < readyDevices.length; i++) {
        devices.add(DeviceModel(
          device: readyDevices[i],
          model: models[i],
          userPackages: userPkgs[i],
          systemPackages: systemPkgs[i],
          displayDensity: densities[i],
        ));
      }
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
          await scrcpy.launchApp(selected!.device.id, auto, densityOverride: effectiveDisplayDensity);
          unawaited(refreshAppLocation(auto));
        }));
      }
    });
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
    final device = selected?.device;
    final package = window.package;
    if (device == null || package == null) return;
    await _guard(() async {
      await adb.shell(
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
    final device = selected?.device;
    for (final window in openWindows.where((w) => w.package == package).toList()) {
      closeWindow(window.id);
    }
    if (device == null) return;
    await _guard(() async {
      await adb.shell(device.id, 'am force-stop $package');
      statusMessage = '$package quit.';
    });
  }

  int get effectiveDisplayDensity =>
      DesktopSettingsService.instance.resolvedDensity(deviceDensity: selected?.displayDensity);

  Future<void> launchPackage(String package, {bool forceStop = false, bool multiInstance = false}) async {
    final device = selected;
    if (device == null) return;
    await _guard(() async {
      if (DesktopSettingsService.instance.applyWindowingPolicy) {
        await _displayPolicy?.applyDeviceDefaults(device.device.id);
      }
      await scrcpy.launchApp(
        device.device.id,
        package,
        forceStop: forceStop,
        multiInstance: multiInstance,
        densityOverride: effectiveDisplayDensity,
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
  Future<void> sendNavKey(int keycode) async {
    final device = selected?.device;
    final window = focusedWindow;
    final displayId = window?.virtualDisplayId;
    if (device == null || displayId == null) return;
    await _guard(() async {
      await adb.shell(device.id, 'input -d $displayId keyevent $keycode');
    });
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
    }
  }

  /// Applies the current [effectiveDisplayDensity] immediately to all open
  /// virtual displays that have reported a display id.
  Future<void> applyDensityToOpenWindows() async {
    final device = selected?.device;
    if (device == null) return;
    final density = effectiveDisplayDensity;
    for (final window in openWindows) {
      final displayId = window.virtualDisplayId;
      if (displayId == null) continue;
      try {
        await adb.shell(device.id, 'wm density $density -d $displayId');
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
    buf.writeln('device=${selected?.model ?? 'none'} (${selected?.device.id ?? 'none'})');
    buf.writeln('focusedWindow=${focusedWindowId ?? 'none'}');
    buf.writeln('memory: rss=${(ProcessInfo.currentRss >> 20)} MB peak=${(ProcessInfo.maxRss >> 20)} MB');
    buf.writeln('adb=${_adb?.adbPath ?? 'missing'}');
    buf.writeln('windows=${openWindows.length}');
    for (final w in openWindows) {
      buf.writeln('window id=${w.id} pkg=${w.package ?? 'mirror'} display=${w.virtualDisplayId ?? 'pending'} pid=${w.process.pid} exit=${w.exitCode}');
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

  void clearNotifications() => companion.clearNotifications();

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
      'cmd deviceidle whitelist +com.androidex.companion',
      'am set-standby-bucket com.androidex.companion active',
    ];
    for (final command in commands) {
      try {
        await adb.shell(deviceId, command);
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
    try {
      await adb.shell(deviceId, 'am start-foreground-service -n com.androidex.companion/.DexConnectionService');
    } catch (_) {
      try {
        await adb.shell(deviceId, 'am startservice -n com.androidex.companion/.DexConnectionService');
      } catch (_) {
        // The user can still start it from the companion activity.
      }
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
      if (scrcpy.windows.any((w) => w.package == pkg)) continue;
      try {
        await launchPackage(pkg);
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    _devicePollTimer?.cancel();
    unawaited(_adb?.stopTrackDevices());
    _companionLink.dispose();
    super.dispose();
  }

  Future<void> _guard(Future<void> Function() action) async {
    _busyDepth++;
    busy = true;
    lastError = null;
    notifyListeners();
    try {
      await action();
    } catch (e) {
      lastError = e.toString();
    } finally {
      _busyDepth--;
      busy = _busyDepth > 0;
      notifyListeners();
    }
  }
}
