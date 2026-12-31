import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Command runner seam: the only place AdbClient touches the OS.
/// Tests inject a fake that answers from a canned capture.
typedef ShellRunner = Future<AdbCommandResult> Function(
  List<String> args, {
  Duration timeout,
});

class AdbCommandResult {
  const AdbCommandResult(this.exitCode, this.stdout, this.stderr);
  final int exitCode;
  final String stdout;
  final String stderr;
}

class AdbClient {
  AdbClient({this.adbPath, this.runner});

  /// Process runner seam (tests, fake devices). Null uses the real
  /// `Process.start` path.
  ShellRunner? runner;

  /// Path to adb.exe. If null, resolution happens in [AdbClient.create].
  String? adbPath;

  /// Optional root accelerator. Core features never REQUIRE root; the
  /// unprivileged `adb shell` path always runs first. When this is true and
  /// that path fails, we probe `su -c id` once (cached) and retry the SAME
  /// command as root. Default OFF: staying unprivileged is the safe default.
  bool rootFallback = false;

  final _rootProbes = <String, bool>{};

  /// Decoding for adb output: adb emits UTF-8 regardless of the host codepage.
  static const _utf8 = Utf8Decoder(allowMalformed: true);

  /// Resolution order. The SDK platform-tools adb is preferred over the
  /// bundled copy: two adb binaries with different versions each restart the
  /// shared server on port 5037, which shows up as the device dropping
  /// mid-command. One machine, one adb.
  static Future<String?> findAdb(String? engineDir) async {
    final fromEnv = Platform.environment['ANDROID_DESKTOP_ADB'] ?? Platform.environment['ANDROIDDEX_ADB'];
    if (fromEnv != null && fromEnv.isNotEmpty && await File(fromEnv).exists()) {
      return fromEnv;
    }
    final exeSuffix = _exe;
    for (final root in _sdkRoots()) {
      final candidate = '$root${Platform.pathSeparator}platform-tools${Platform.pathSeparator}adb$exeSuffix';
      if (await File(candidate).exists()) return candidate;
    }
    if (engineDir != null) {
      final bundled = '$engineDir${Platform.pathSeparator}adb$exeSuffix';
      if (await File(bundled).exists()) return bundled;
    }
    final adbSuffix = _exe;
    final fromPath = await _findOnPath('adb$adbSuffix');
    return fromPath;
  }

  static List<String> _sdkRoots() {
    final roots = <String>[];
    for (final key in ['ANDROID_HOME', 'ANDROID_SDK_ROOT']) {
      final value = Platform.environment[key];
      if (value != null && value.isNotEmpty) roots.add(value);
    }
    final local = Platform.environment['LOCALAPPDATA'];
    if (local != null && local.isNotEmpty) {
      roots.add('$local${Platform.pathSeparator}Android${Platform.pathSeparator}Sdk');
    }
    return roots;
  }

  static String get _exe => Platform.isWindows ? '.exe' : '';

  static Future<String?> _findOnPath(String exe) async {
    final pathVar = Platform.environment['PATH'] ?? '';
    final sep = Platform.isWindows ? ';' : ':';
    for (final dir in pathVar.split(sep)) {
      if (dir.isEmpty) continue;
      final candidate = '$dir${Platform.pathSeparator}$exe';
      if (await File(candidate).exists()) return candidate;
    }
    return null;
  }

  Future<String> _run(List<String> args, {Duration timeout = const Duration(seconds: 20)}) async {
    final injected = runner;
    if (injected != null) {
      final r = await injected(args, timeout: timeout);
      if (r.exitCode != 0) {
        throw AdbException('adb ${args.join(' ')} failed (${r.exitCode}): ${r.stderr.trim().isEmpty ? r.stdout.trim() : r.stderr.trim()}');
      }
      return r.stdout;
    }
    final exe = adbPath;
    if (exe == null) {
      throw StateError('adb not found. Set ANDROIDDEX_ADB or use the engine folder from dist/.');
    }
    final process = await Process.start(exe, args);
    final stdoutFuture = process.stdout.transform(_utf8).join();
    final stderrFuture = process.stderr.transform(_utf8).join();
    int exitCode;
    try {
      exitCode = await process.exitCode.timeout(timeout);
    } on TimeoutException {
      process.kill();
      await process.exitCode.catchError((_) => -1);
      throw AdbException('adb ${args.join(' ')} timed out after ${timeout.inSeconds}s');
    }
    final out = await stdoutFuture;
    final err = await stderrFuture;
    if (exitCode != 0) {
      throw AdbException('adb ${args.join(' ')} failed ($exitCode): ${err.trim().isEmpty ? out.trim() : err.trim()}');
    }
    return out;
  }

  Future<void> startServer() => _run(['start-server'], timeout: const Duration(seconds: 30));

  Future<List<AdbDevice>> devices() async {
    final out = await _run(['devices']);
    return parseDevices(out);
  }

  static List<AdbDevice> parseDevices(String output) {
    final lines = const LineSplitter().convert(output);
    final devices = <AdbDevice>[];
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('List of devices')) continue;
      final parts = line.split(RegExp(r'\s+'));
      if (parts.length < 2) continue;
      devices.add(AdbDevice(id: parts[0], state: parts[1]));
    }
    return devices;
  }

  Future<List<String>> listPackages(String deviceId, {bool thirdParty = true}) async {
    final args = ['-s', deviceId, 'shell', 'pm', 'list', 'packages', if (thirdParty) '-3'];
    final out = await _run(args, timeout: const Duration(seconds: 30));
    return parsePackages(out);
  }

  Future<List<String>> listSystemPackages(String deviceId) async {
    final out = await _run(['-s', deviceId, 'shell', 'pm', 'list', 'packages', '-s'], timeout: const Duration(seconds: 30));
    return parsePackages(out);
  }

  static List<String> parsePackages(String output) {
    return const LineSplitter()
        .convert(output)
        .map((l) => l.trim())
        .where((l) => l.startsWith('package:'))
        .map((l) => l.substring('package:'.length))
        .toList()
      ..sort();
  }

  /// Package names that own at least one LAUNCHER activity, from
  /// `cmd package query-activities`. The drawer filters to this set so
  /// non-launchable packages (libraries, Xposed/LSPosed modules, sticky
  /// stubs) never appear as dead tiles that can only spin and fail.
  /// Throws on failure - callers fall back to the unfiltered list.
  Future<Set<String>> listLaunchablePackages(String deviceId) async {
    final out = await _run(
      ['-s', deviceId, 'shell', 'cmd', 'package', 'query-activities', '--brief', '-a', 'android.intent.action.MAIN', '-c', 'android.intent.category.LAUNCHER'],
      timeout: const Duration(seconds: 30),
    );
    final launchable = <String>{};
    final component = RegExp(r'^([A-Za-z0-9_.]+)/[A-Za-z0-9_.$]+$');
    for (final raw in const LineSplitter().convert(out)) {
      final m = component.firstMatch(raw.trim());
      if (m != null) launchable.add(m.group(1)!);
    }
    return launchable;
  }

  Future<String> shell(String deviceId, String command, {Duration timeout = const Duration(seconds: 30)}) {
    return _run(['-s', deviceId, 'shell', command], timeout: timeout);
  }

  /// True when `adb shell su -c id` yields uid=0. Probed once per device, cached.
  /// Times out / fails closed (no root) rather than throwing.
  Future<bool> probeRoot(String deviceId) async {
    final cached = _rootProbes[deviceId];
    if (cached != null) return cached;
    var hasRoot = false;
    try {
      final out = await _run(['-s', deviceId, 'shell', 'su', '-c', 'id'], timeout: const Duration(seconds: 5));
      hasRoot = out.contains('uid=0');
    } catch (_) {
      hasRoot = false;
    }
    _rootProbes[deviceId] = hasRoot;
    return hasRoot;
  }

  /// Run [command] as root via `su -c`. Never the default; see [rootFallback].
  Future<String> shellAsRoot(String deviceId, String command, {Duration timeout = const Duration(seconds: 30)}) {
    return _run(['-s', deviceId, 'shell', 'su', '-c', command], timeout: timeout);
  }

  /// Unprivileged `adb shell` first; if that FAILS and [rootFallback] is on
  /// and root is present, retry the identical command as root. Root is an
  /// accelerator for a shell-already-capable action, never a requirement.
  Future<String> shellOrRoot(String deviceId, String command, {Duration timeout = const Duration(seconds: 30)}) async {
    try {
      return await shell(deviceId, command, timeout: timeout);
    } on AdbException {
      if (!rootFallback) rethrow;
      if (await probeRoot(deviceId)) {
        return await shellAsRoot(deviceId, command, timeout: timeout);
      }
      rethrow;
    }
  }

  Future<String> getModel(String deviceId) async {
    try {
      final out = await shell(deviceId, 'getprop ro.product.model');
      return out.trim().isEmpty ? deviceId : out.trim();
    } catch (_) {
      return deviceId;
    }
  }

  /// Parses `wm density` output, preferring an active `Override density:` over
  /// `Physical density:`. Returns null if no density integer is present.
  static int? parseDensity(String output) {
    final overrideMatch = RegExp(r'Override density:\s*(\d+)').firstMatch(output);
    if (overrideMatch != null) return int.tryParse(overrideMatch.group(1)!);
    final physicalMatch = RegExp(r'Physical density:\s*(\d+)').firstMatch(output);
    if (physicalMatch != null) return int.tryParse(physicalMatch.group(1)!);
    return null;
  }

  /// Queries a display's effective density via `wm density -d <displayId>`,
  /// returning null if the command fails or reports no density.
  Future<int?> getDisplayDensity(String deviceId, {int displayId = 0}) async {
    try {
      final out = await shell(deviceId, 'wm density -d $displayId');
      return parseDensity(out);
    } catch (_) {
      return null;
    }
  }

  Future<String> connectWireless(String hostPort) async {
    final out = await _run(['connect', hostPort], timeout: const Duration(seconds: 15));
    _throwIfAdbRefused(out, 'connect $hostPort');
    return out;
  }

  Future<void> reverse(String deviceId, int port) async {
    await _run(['-s', deviceId, 'reverse', 'tcp:$port', 'tcp:$port']);
  }

  Future<String> pair(String hostPort, String code) async {
    final out = await _run(['pair', hostPort, code], timeout: const Duration(seconds: 30));
    _throwIfAdbRefused(out, 'pair $hostPort');
    return out;
  }

  /// adb reports several failures on **stdout** while still exiting 0
  /// (`Failed to pair: ...`, `cannot connect to ...`). Treat those as errors so
  /// the UI never shows a green status for a failed pairing.
  static void _throwIfAdbRefused(String output, String what) {
    final refused = refusalMessage(output);
    if (refused != null) {
      throw AdbException('adb $what: $refused');
    }
  }

  /// The failure text in an adb reply, or null when the reply is a success.
  ///
  /// Kept public and pure so the exact strings can be pinned by a test instead
  /// of rediscovered by hand.
  static String? refusalMessage(String output) {
    final lower = output.toLowerCase();
    for (final marker in const ['failed', 'cannot', 'unable', 'error:', 'not found']) {
      if (lower.contains(marker)) return output.trim();
    }
    return null;
  }

  /// Wireless-debugging services advertised over mDNS.
  ///
  /// Android publishes two different ports: `_adb-tls-pairing._tcp` is the one
  /// you type the six-digit code for, and `_adb-tls-connect._tcp` is the one
  /// you then `adb connect` to. Users routinely try to connect to the pairing
  /// port, so the UI resolves them separately instead of asking for a port.
  Future<List<MdnsService>> mdnsServices() async {
    try {
      final out = await _run(['mdns', 'services'], timeout: const Duration(seconds: 10));
      return parseMdnsServices(out);
    } on AdbException {
      // `adb mdns` needs platform-tools 31+; an older adb just means no
      // auto-discovery, and the dialogs fall back to manual entry.
      return const [];
    }
  }

  /// Parses the three-column, tab-separated `adb mdns services` listing.
  static List<MdnsService> parseMdnsServices(String output) {
    final services = <MdnsService>[];
    for (final raw in const LineSplitter().convert(output)) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('List of discovered')) continue;
      final parts = line.split(RegExp(r'\t+|\s{2,}'));
      if (parts.length < 3) continue;
      final hostPort = parts.last.trim();
      if (!hostPort.contains(':')) continue;
      services.add(MdnsService(name: parts.first.trim(), type: parts[1].trim(), hostPort: hostPort));
    }
    return services;
  }

  Process? _tracker;
  Timer? _trackerRestart;
  void Function()? _onDeviceListChanged;

  /// Push-based device hotplug notifications via `adb track-devices`.
  ///
  /// adb prints "device list changed" whenever a device appears, disappears
  /// or changes state; polling `adb devices` is no longer needed. The stream
  /// is restarted automatically if adb itself dies.
  Future<void> startTrackDevices(void Function() onDeviceListChanged) async {
    await stopTrackDevices();
    _onDeviceListChanged = onDeviceListChanged;
    try {
      final process = await Process.start(adbPath!, ['track-devices']);
      _tracker = process;
      process.stdout.transform(_utf8).transform(const LineSplitter()).listen(
        (line) {
          if (line.contains('device list changed')) {
            onDeviceListChanged();
          }
        },
        onDone: _scheduleTrackerRestart,
        onError: (_) => _scheduleTrackerRestart(),
      );
      unawaited(process.exitCode.then((_) => _scheduleTrackerRestart()));
    } catch (_) {
      // Fall back to the caller's polling, if any.
    }
  }

  void _scheduleTrackerRestart() {
    _tracker = null;
    final callback = _onDeviceListChanged;
    if (callback == null) return;
    _trackerRestart?.cancel();
    _trackerRestart = Timer(const Duration(seconds: 2), () {
      unawaited(startTrackDevices(callback));
    });
  }

  Future<void> stopTrackDevices() async {
    _onDeviceListChanged = null;
    _trackerRestart?.cancel();
    _trackerRestart = null;
    final tracker = _tracker;
    _tracker = null;
    if (tracker != null) {
      tracker.kill();
      await tracker.exitCode.catchError((_) => -1);
    }
  }
}

class AdbException implements Exception {
  AdbException(this.message);
  final String message;
  @override
  String toString() => message;
}

class AdbDevice {
  const AdbDevice({required this.id, required this.state});
  final String id;
  final String state;
  bool get isReady => state == 'device';
  @override
  String toString() => '$id ($state)';
}

/// One entry from `adb mdns services`.
class MdnsService {
  const MdnsService({required this.name, required this.type, required this.hostPort});
  final String name;

  /// e.g. `_adb-tls-pairing._tcp` or `_adb-tls-connect._tcp`.
  final String type;

  /// `host:port` as adb printed it.
  final String hostPort;

  String get host => hostPort.split(':').first;

  int? get port {
    final parts = hostPort.split(':');
    return parts.length == 2 ? int.tryParse(parts[1]) : null;
  }

  bool get isPairing => type.contains('pairing');
  bool get isConnect => type.contains('connect');

  @override
  String toString() => '$type $hostPort';
}
