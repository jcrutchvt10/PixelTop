/// Unified window model for every window backend.
///
/// Historically a window was one nullable-bag class (`RunningWindow`) with
/// `textureId?`, `streamClient?`, `hwnd?` and `process` all optional, and
/// callers everywhere had to re-derive "is this a texture window?" from
/// `textureId != null || streamClient != null`. This file makes the three
/// backends explicit sealed subtypes plus a single lifecycle enum so transition
/// logic lives in one place and can be unit-tested without a device.
library;

import 'dart:io';

import 'stream/scrcpy_stream_client.dart';

/// Lifecycle of a window, independent of backend.
enum WindowLifecycle {
  /// Process/client spawned; the virtual display id is not known yet.
  starting,

  /// Virtual display allocated (display id parsed from the engine log).
  displayAllocated,

  /// Streaming frames / embedded and interactive.
  ready,

  /// Teardown requested; waiting for the engine to exit.
  closing,

  /// Process exited or client disposed.
  closed,
}

/// Every window is one of these three concrete kinds.
sealed class RunningWindow {
  RunningWindow({
    required this.id,
    required this.title,
    required this.package,
    required this.startedAt,
    required this.deviceId,
    required this.pid,
  });

  final String id;
  final String title;
  final String? package;

  /// ADB serial this window's engine/device belongs to.
  final String deviceId;
  final DateTime startedAt;

  /// OS pid of the engine/server process hosting this window.
  int pid;

  /// The underlying OS process (engine or scrcpy-server).
  Process get process;

  int? exitCode;
  int? virtualDisplayId;

  /// Lifecycle state; see [WindowLifecycle].
  WindowLifecycle lifecycle = WindowLifecycle.starting;

  /// True for the full-desktop session window.
  bool isDesktop = false;

  /// Density last applied to this window's VD.
  int? appliedDensity;

  /// When the last density write happened; used to rate-limit relayout storms.
  DateTime? densityAppliedAt;

  /// True when the app requests a portrait orientation lock.
  bool portraitLocked = false;

  // Deferred embedded-mode start fields (embedded only, but carried on the
  // base so the controller/dock code does not need an extra cast).
  bool startAppDeferred = false;
  bool startAppForceStop = false;
  bool startAppLaunched = false;
  String? startAppPackage;

  /// True once the window is ready to be shown/interacted with.
  bool get isOpen => exitCode == null && lifecycle != WindowLifecycle.closed;

  /// Backend marker kept for UI branching (`texture`, `embedded`, `mirror`).
  String get backend;

  /// Convenience: a texture window's stream client (null otherwise).
  ScrcpyStreamClient? get streamClient => null;

  /// Convenience: a texture window's Flutter texture id (null otherwise).
  int? get textureId => null;

  /// Convenience: native HWND for embedded windows (null otherwise/not embedded).
  int? get hwnd => null;
  set hwnd(int? value) {}

  /// Requests the window closed gracefully (engine-specific), then hard kill
  /// on timeout. Implemented per backend.
  Future<void> closeGracefully();

  /// Hard kill fallback used by owners that must not wait.
  void terminate();
}

/// In-process stream client → Flutter texture. This is the primary backend.
final class TextureWindow extends RunningWindow {
  TextureWindow({
    required super.id,
    required super.title,
    required super.package,
    required super.startedAt,
    required super.deviceId,
    required this.client,
    required this.textureIdValue,
  }) : super(pid: client.serverProcess.pid);

  final ScrcpyStreamClient client;
  final int textureIdValue;

  @override
  Process get process => client.serverProcess;

  @override
  String get backend => 'texture';

  @override
  ScrcpyStreamClient get streamClient => client;

  @override
  int get textureId => textureIdValue;

  @override
  Future<void> closeGracefully() async {
    try {
      await client.dispose();
    } catch (_) {}
    try {
      client.serverProcess.kill();
    } catch (_) {}
  }

  @override
  void terminate() {
    try {
      client.serverProcess.kill();
    } catch (_) {}
  }
}

/// Native SDL scrcpy window reparented into the Flutter shell (legacy path).
final class EmbeddedWindow extends RunningWindow {
  EmbeddedWindow({
    required super.id,
    required super.title,
    required super.package,
    required super.startedAt,
    required super.deviceId,
    required this.process,
    this.isMirror = false,
  }) : super(pid: process.pid);

  @override
  final Process process;

  /// Mirror windows target display 0 and are view-only by default.
  final bool isMirror;

  int? _hwnd;

  @override
  int? get hwnd => _hwnd;
  @override
  set hwnd(int? value) => _hwnd = value;

  @override
  String get backend => isMirror ? 'mirror' : 'embedded';

  @override
  Future<void> closeGracefully() async {
    // The actual WM_CLOSE + wait + kill dance is owned by ScrcpyManager (it
    // needs the Win32 bridge and the closing-set bookkeeping).
    terminate();
  }

  @override
  void terminate() {
    try {
      if (Platform.isWindows) {
        process.kill();
      } else {
        process.kill(ProcessSignal.sigterm);
      }
    } catch (_) {}
  }
}

/// Backwards-compatible type alias for code that does not switch on kind yet.
typedef LegacyWindow = RunningWindow;
