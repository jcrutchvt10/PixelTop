import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../src/app_data_paths.dart';
import '../src/app_prefs_service.dart';
import '../src/desktop_settings_service.dart';
import '../src/dex_controller.dart';
import '../src/scrcpy_manager.dart';
import '../src/win32_window_service.dart';
import 'desktop_widgets.dart';
import 'texture_window_content.dart';

/// Height of the Flutter-owned title bar above the native (embedded) child.
const _kTitleHeight = 38.0;

/// Width of the Flutter-owned frame around the embedded SDL child.
///
/// The native child HWND is inset by this on the left/right/bottom, so that
/// strip stays part of the Flutter tree: native child windows hit-test above
/// the entire Flutter render tree, so any Flutter resize handle placed over
/// the child area (the old bottom-right grip) can never receive a pointer
/// event. Handles in the frame strip are reachable.
const _kFrameInset = 14.0;

// Resize edge bitmask.
const _edgeLeft = 1;
const _edgeRight = 2;
const _edgeTop = 4;
const _edgeBottom = 8;

/// Public aliases for the resize-edge bitmask (tests, snap/resize math).
const kWindowEdgeLeft = _edgeLeft;
const kWindowEdgeRight = _edgeRight;
const kWindowEdgeTop = _edgeTop;
const kWindowEdgeBottom = _edgeBottom;

/// Pure logical->physical size for a texture-mode card: TextureWindowContent
/// renders edge-to-edge inside Expanded below `_TitleBar` (no `_kFrameInset`
/// strip), so its physical pixel dimensions are `bounds.width * dpr` by
/// `(bounds.height - _kTitleHeight) * dpr`, even-clamped for encoder alignment.
/// Matching these exact pixels keeps `flutter_window.cpp` on its 1:1 fast path
/// with zero bilinear resampling blur. Pure — unit-tested.
({int width, int height}) texturePhysicalSizeForBounds(WindowBounds bounds, double dpr) {
  int even(int value) => value < 2 ? 2 : value & ~1;
  final effectiveDpr = (dpr.isFinite && dpr > 0) ? dpr : 1.0;
  final contentWidth = bounds.width.clamp(2.0, double.infinity);
  final contentHeight = (bounds.height - _kTitleHeight).clamp(2.0, double.infinity);
  return (
    width: even((contentWidth * effectiveDpr).round()),
    height: even((contentHeight * effectiveDpr).round()),
  );
}

/// Pure logical->physical rect for an embedded card: child is inset by
/// [_kFrameInset] left/right/bottom and [_kTitleHeight] at top, sizes are
/// even-clamped (encoder alignment). Extracted for unit testing.
({int x, int y, int width, int height}) physicalRectForBounds(WindowBounds bounds, double dpr) {
  int even(int value) => value < 2 ? 2 : value & ~1;
  final contentWidth = (bounds.width - 2 * _kFrameInset).clamp(2.0, double.infinity);
  final contentHeight = (bounds.height - _kTitleHeight - _kFrameInset).clamp(2.0, double.infinity);
  return (
    x: ((bounds.x + _kFrameInset) * dpr).round(),
    y: ((bounds.y + _kTitleHeight) * dpr).round(),
    width: even((contentWidth * dpr).round()),
    height: even((contentHeight * dpr).round()),
  );
}

/// Pure resize math: apply [delta] to [start] for the dragged [edges],
/// clamped to min size and canvas, opposite edge fixed for left/top drags.
WindowBounds computeResizedBounds({
  required WindowBounds start,
  required Offset delta,
  required int edges,
  required Size canvas,
}) {
  const minW = 480.0;
  const minH = 300.0;
  var w = start.width;
  var h = start.height;
  if (edges & _edgeLeft != 0) w = start.width - delta.dx;
  if (edges & _edgeRight != 0) w = start.width + delta.dx;
  if (edges & _edgeTop != 0) h = start.height - delta.dy;
  if (edges & _edgeBottom != 0) h = start.height + delta.dy;
  w = w.clamp(minW, math.max(minW, canvas.width)).toDouble();
  h = h.clamp(minH, math.max(minH, canvas.height)).toDouble();
  var x = start.x;
  var y = start.y;
  if (edges & _edgeLeft != 0) x = start.x + start.width - w;
  if (edges & _edgeTop != 0) y = start.y + start.height - h;
  final maxX = math.max(0.0, canvas.width - w);
  final maxY = math.max(0.0, canvas.height - h);
  x = x.clamp(0.0, maxX).toDouble();
  y = y.clamp(0.0, maxY).toDouble();
  return start.copyWith(x: x, y: y, width: w, height: h);
}

/// True 1:1 physical pixel size for portrait-locked texture windows:
/// uses the card's actual physical height and a comfortable phone-native width
/// (~412 dp at the host monitor's DPR), clamped to portrait (`width < height`)
/// and card width. Paired with host-matched Auto DPI (`160 * dpr`), this gives
/// exact 1 Android dp == 1 Windows logical px and 1:1 native pixels with zero
/// downscaling blur. Pure — unit-tested.
({int width, int height}) portrait1to1PhysicalSize({
  required int cardWidthPx,
  required int cardHeightPx,
  required double dpr,
  double targetWidthDp = 412.0,
}) {
  int even(int v) => v < 2 ? 2 : v & ~1;
  final effectiveDpr = (dpr.isFinite && dpr > 0) ? dpr : 1.0;
  final h = even(cardHeightPx);
  final desiredW = even((targetWidthDp * effectiveDpr).round());
  // Keep width strictly <= cardWidthPx and < h (portrait) when h allows.
  var maxW = even(cardWidthPx);
  if (h > 4 && maxW >= h) {
    maxW = even(h - 2);
  }
  final w = desiredW.clamp(2, maxW < 2 ? 2 : maxW);
  return (width: even(w), height: h);
}

/// Texture-mode portrait supersampling: portrait-locked apps are fitted
/// into a 9:20 rect by the layer's portrait fit, which caps the virtual
/// display at the CARD's portrait-fit pixel size (e.g. 526px wide on a
/// maximized card). WebView-class apps rasterize text for the VD's low
/// launch density (240dpi => 351dp viewport) and look soft. Rendering the
/// VD at the PHONE density with the SAME dp size (526@240 -> ~1052@480,
/// capped at the physical phone panel) and downscaling into the texture
/// box supersamples text sharply without changing layout. Pure: tested.
({int width, int height, int density}) portraitTextureVdSize({
  required int displayWidth,
  required int displayHeight,
  required int phoneDensity,
  required int currentDensity,
  double minLogicalWidthDp = 0,
}) {
  int even(int v) => v < 2 ? 2 : v & ~1;
  final targetDensity = phoneDensity.clamp(120, 640);
  var scale = currentDensity > 0 ? targetDensity / currentDensity : 1.0;
  if (minLogicalWidthDp > 0 && displayWidth > 0) {
    final minWidthPx = minLogicalWidthDp * targetDensity / 160.0;
    final minScale = minWidthPx / displayWidth;
    if (minScale > scale) scale = minScale;
  }
  var w = even((displayWidth * scale).round());
  var h = even((displayHeight * scale).round());
  const maxW = 1344;
  const maxH = 2992;
  if (w > maxW || h > maxH) {
    final byW = maxW / w;
    final byH = maxH / h;
    final f = byW < byH ? byW : byH;
    w = even((w * f).round());
    h = even((h * f).round());
  }
  if (w < displayWidth || h < displayHeight) {
    return (width: displayWidth, height: displayHeight, density: currentDensity);
  }
  return (width: w, height: h, density: targetDensity);
}

/// Re-fits persisted or previously maximized [bounds] into the current
/// logical [canvas] so a window saved on a larger 100% monitor never opens
/// clipped off-screen on a smaller HiDPI laptop canvas. Pure — unit-tested.
WindowBounds fitBoundsToCanvas(WindowBounds bounds, Size canvas) {
  if (canvas == Size.zero || canvas.width <= 0 || canvas.height <= 0) return bounds;
  if (bounds.maximized) {
    return bounds.copyWith(
      x: 0,
      y: 0,
      width: canvas.width,
      height: math.max(300.0, canvas.height - 80),
    );
  }
  const minW = 480.0;
  const minH = 300.0;
  final w = bounds.width.clamp(minW, math.max(minW, canvas.width)).toDouble();
  final h = bounds.height.clamp(minH, math.max(minH, canvas.height - 80)).toDouble();
  final maxX = math.max(0.0, canvas.width - w);
  final maxY = math.max(0.0, canvas.height - h);
  return bounds.copyWith(
    x: bounds.x.clamp(0.0, maxX).toDouble(),
    y: bounds.y.clamp(0.0, maxY).toDouble(),
    width: w,
    height: h,
  );
}

enum WindowSnapKind { none, maximize, leftHalf, rightHalf }

/// Snap target for a title-bar drag ending at [bounds] on [canvas]:
/// top edge -> maximize, left/right edges -> half-screen.
WindowSnapKind snapKindFor(WindowBounds bounds, Size canvas) {
  if (bounds.maximized) return WindowSnapKind.none;
  if (bounds.y <= 2) return WindowSnapKind.maximize;
  if (bounds.x <= 2) return WindowSnapKind.leftHalf;
  if (bounds.x + bounds.width >= canvas.width - 2) return WindowSnapKind.rightHalf;
  return WindowSnapKind.none;
}

WindowBounds snappedBounds(WindowBounds bounds, Size canvas, WindowSnapKind kind) {
  final halfW = canvas.width / 2;
  return switch (kind) {
    WindowSnapKind.leftHalf => bounds.copyWith(x: 0, width: halfW),
    WindowSnapKind.rightHalf => bounds.copyWith(x: canvas.width - halfW, width: halfW),
    _ => bounds,
  };
}

class EmbeddedWindowLayer extends StatefulWidget {
  const EmbeddedWindowLayer({super.key, required this.controller, this.underlay, this.overlayVisible});

  final DexController controller;
  final Widget? underlay;

  /// True while a full-screen Flutter overlay (drawer, settings, companion
  /// panel) is open. Native child HWNDs always paint above Flutter content,
  /// so the children must be hidden for the overlay to be usable.
  final ValueListenable<bool>? overlayVisible;

  @override
  State<EmbeddedWindowLayer> createState() => _EmbeddedWindowLayerState();
}

class _EmbeddedWindowLayerState extends State<EmbeddedWindowLayer> with WidgetsBindingObserver {
  final _bounds = <String, WindowBounds>{};
  final _packageBounds = <String, WindowBounds>{};
  final _hwnds = <String, int>{};
  final _embedded = <String, bool>{};
  final _hidden = <String, bool>{};
  final _zOrder = <String>[];
  String? _lastFocusedId;
  final _searchAttempts = <String, int>{};
  final _lastPhysical = <String, _PhysicalRect>{};
  final _embedFailed = <String>{};
  final _textureCommitted = <String>{};
  final _portraitCommitted = <String>{};
  Size _canvasSize = Size.zero;
  double? _lastDpr;
  Timer? _dpiChangeTimer;
  Timer? _retryTimer;
  bool _loaded = false;
  bool _postFrameSyncScheduled = false;
  bool _overlaysOpen = false;
  bool _placementRestored = false;
  ({int x, int y, int width, int height})? _lastHostRect;
  DateTime? _lastPlacementSave;
  int _lastHostFps = 0;
  DateTime? _lastFpsCheckAt;
  bool _placementDirty = false;

  DexController get controller => widget.controller;

  void _handleSnapCommand(dynamic kind) {
    if (kind is WindowSnapKind) _snapFocusedWindow(kind);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    controller.onSnapFocusedWindow = _handleSnapCommand;
    _loadBounds();
    final host = Win32WindowService.findHostWindow();
    if (host != null) {
      Win32WindowService.installKeyboardFocusBridge(host);
    }
    widget.overlayVisible?.addListener(_handleOverlayVisible);
    _overlaysOpen = widget.overlayVisible?.value ?? false;
    _retryTimer = Timer.periodic(const Duration(milliseconds: 750), (_) => _tryEmbedPending());
    // Focus requests from the mouse hook are drained by a one-shot timer the
    // hook itself schedules (Win32WindowService.drainPendingFocus).
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _checkDprChanged();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _checkDprChanged();
    });
  }

  void _checkDprChanged() {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (!dpr.isFinite || dpr <= 0) return;
    controller.updateHostDpr(dpr);
    final prev = _lastDpr;
    _lastDpr = dpr;
    if (prev != null && (dpr - prev).abs() > 0.01) {
      _dpiChangeTimer?.cancel();
      _dpiChangeTimer = Timer(const Duration(milliseconds: 250), () {
        if (!mounted) return;
        _recommitAllWindowsForDpiChange();
      });
    }
  }

  /// Re-commits physical VD dimensions and auto-aware Android DPI for every
  /// open window when the Flutter host moves to a monitor with a different
  /// Windows display scale or the user changes Windows DPI scaling live.
  void _recommitAllWindowsForDpiChange() {
    final windows = controller.openWindows;
    if (windows.isEmpty) return;
    var anyBoundsAdjusted = false;
    for (final window in windows) {
      var b = _bounds[window.id];
      if (b == null) continue;
      if (_canvasSize != Size.zero) {
        if (b.maximized) {
          b = b.copyWith(
            x: 0,
            y: 0,
            width: _canvasSize.width,
            height: math.max(300.0, _canvasSize.height - 80),
          );
          _bounds[window.id] = b;
          anyBoundsAdjusted = true;
        } else {
          final maxX = math.max(0.0, _canvasSize.width - 120);
          final maxY = math.max(0.0, _canvasSize.height - 70);
          final clampedW = b.width.clamp(480.0, math.max(480.0, _canvasSize.width)).toDouble();
          final clampedH = b.height.clamp(300.0, math.max(300.0, _canvasSize.height)).toDouble();
          final clampedX = b.x.clamp(0.0, maxX).toDouble();
          final clampedY = b.y.clamp(0.0, maxY).toDouble();
          if (clampedW != b.width || clampedH != b.height || clampedX != b.x || clampedY != b.y) {
            b = b.copyWith(x: clampedX, y: clampedY, width: clampedW, height: clampedH);
            _bounds[window.id] = b;
            anyBoundsAdjusted = true;
          }
        }
      }
      _lastPhysical.remove(window.id);
      _moveNative(window, b, interactive: false, forceDensity: true);
    }
    if (anyBoundsAdjusted && mounted) {
      setState(() {});
    }
  }

  void _handleOverlayVisible() {
    final open = widget.overlayVisible?.value ?? false;
    if (open == _overlaysOpen) return;
    _overlaysOpen = open;
    // Hide/show embedded children. Windows the user minimized stay hidden.
    for (final id in _hwnds.keys) {
      if (_hidden[id] == true) continue;
      final hwnd = _hwnds[id];
      if (hwnd != null) {
        Win32WindowService.setChildVisible(hwnd, !open);
      }
    }
  }

  @override
  void dispose() {
    if (identical(controller.onSnapFocusedWindow, _handleSnapCommand)) {
      controller.onSnapFocusedWindow = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    _dpiChangeTimer?.cancel();
    _retryTimer?.cancel();
    widget.overlayVisible?.removeListener(_handleOverlayVisible);
    Win32WindowService.disposeKeyboardFocusBridge();
    super.dispose();
  }

  Future<void> _loadBounds() async {
    try {
      final file = _stateFile();
      if (await file.exists()) {
        final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        for (final entry in data.entries) {
          final value = entry.value;
          if (value is Map<String, dynamic>) {
            _packageBounds[entry.key] = WindowBounds.fromJson(value);
          }
        }
      }
    } catch (_) {
      // A corrupt bounds file should never prevent the desktop from starting.
    }
    if (mounted) setState(() => _loaded = true);
  }

  File _stateFile() => AppDataPaths.windowBounds();

  Future<void> _saveBounds() async {
    try {
      final serializable = <String, dynamic>{};
      for (final entry in _packageBounds.entries) {
        serializable[entry.key] = entry.value.toJson();
      }
      await _stateFile().writeAsString(const JsonEncoder.withIndent('  ').convert(serializable));
    } catch (_) {
      // Non-fatal; bounds are a convenience feature.
    }
  }

  void _updateFocusTarget(String windowId, int hwnd, _PhysicalRect physical, int hostHwnd) {
    if (!Win32WindowService.isSupported) return;
    final origin = Win32WindowService.clientOrigin(hostHwnd);
    Win32WindowService.setFocusTarget(
      hwnd,
      left: origin.x + physical.x,
      top: origin.y + physical.y,
      right: origin.x + physical.x + physical.width,
      bottom: origin.y + physical.y + physical.height,
    );
  }

  /// Focus rects are in SCREEN coordinates and must match the child HWND's
  /// ACTUAL screen rect. Computing them from card bounds goes stale whenever
  /// the host window moves to another monitor (especially across a DPI
  /// change, where the child HWND itself is not repositioned until the next
  /// card move): clicks then never match a rect, the mouse-hook focus bridge
  /// never fires, and the embedded SDL window silently gets no keyboard.
  /// Refresh from GetWindowRect on every retry-timer tick (cheap: one FFI
  /// call per window, no SetWindowPos), so rects always track reality.
  void _refreshFocusTargetsIfHostMoved(List<RunningWindow> windows) {
    if (!Win32WindowService.isSupported || !mounted || _hwnds.isEmpty) return;
    for (final window in windows) {
      final hwnd = _hwnds[window.id];
      if (hwnd == null || _hidden[window.id] == true) continue;
      if (!Win32WindowService.isLiveChildOf(hwnd, window.process.pid)) continue;
      final wr = Win32WindowService.windowRect(hwnd);
      if (wr.width <= 0 || wr.height <= 0) continue;
      Win32WindowService.setFocusTarget(
        hwnd,
        left: wr.x,
        top: wr.y,
        right: wr.x + wr.width,
        bottom: wr.y + wr.height,
      );
    }
  }

  /// Restore the host window to its saved placement (monitor + rect) once
  /// settings are loaded. Skipped when the saved rect no longer overlaps
  /// any attached monitor (e.g. a dock was unplugged).
  void _restoreHostWindowPlacement() {
    if (!Win32WindowService.isSupported) return;
    final s = DesktopSettingsService.instance;
    if (s.hostWinW < 320 || s.hostWinH < 200) return;
    final host = Win32WindowService.findHostWindow();
    if (host == null) return;
    // Prefer the monitor recorded at save time (clamped to its current work
    // area — handles resolution/DPI changes and docked/undocked layouts);
    // fall back to legacy virtual-screen overlap when monitors are unknown.
    final monitors = Win32WindowService.monitors();
    if (monitors.isNotEmpty) {
      final placed = validatePlacementRect(
        x: s.hostWinX,
        y: s.hostWinY,
        width: s.hostWinW,
        height: s.hostWinH,
        savedDevice: s.hostWinMonitor,
        monitors: monitors,
      );
      if (placed == null) return;
      Win32WindowService.moveTopLevelWindow(host, placed.x, placed.y, placed.width, placed.height);
      return;
    }
    final vs = Win32WindowService.virtualScreenRect();
    final overlapW = math.min(s.hostWinX + s.hostWinW, vs.x + vs.width) - math.max(s.hostWinX, vs.x);
    final overlapH = math.min(s.hostWinY + s.hostWinH, vs.y + vs.height) - math.max(s.hostWinY, vs.y);
    if (overlapW < 160 || overlapH < 120) return;
    Win32WindowService.moveTopLevelWindow(host, s.hostWinX, s.hostWinY, s.hostWinW, s.hostWinH);
  }

  /// Persist host placement when it changes (throttled to one write / 5s;
  /// continuous rect changes while dragging re-mark dirty and save later).
  void _saveHostWindowPlacementIfChanged() {
    if (!Win32WindowService.isSupported || !mounted) return;
    final host = Win32WindowService.findHostWindow();
    if (host == null) return;
    final wr = Win32WindowService.windowRect(host);
    if (wr.width < 320 || wr.height < 200) return; // minimized sentinel etc.
    final last = _lastHostRect;
    if (last != null && last.x == wr.x && last.y == wr.y && last.width == wr.width && last.height == wr.height && !_placementDirty) {
      return;
    }
    _lastHostRect = wr;
    final now = DateTime.now();
    final sinceSave = _lastPlacementSave == null ? null : now.difference(_lastPlacementSave!);
    if (sinceSave != null && sinceSave < const Duration(seconds: 5)) {
      _placementDirty = true;
      return;
    }
    _placementDirty = false;
    _lastPlacementSave = now;
    unawaited(DesktopSettingsService.instance.update(
      hostWinX: wr.x,
      hostWinY: wr.y,
      hostWinW: wr.width,
      hostWinH: wr.height,
      hostWinMonitor: Win32WindowService.monitorDeviceForWindow(host),
    ));
  }

  /// Pause texture streams whose card is minimized (or any shell overlay is
  /// open) or while the host window itself is iconic: packets drain on the
  /// socket but nothing decodes. Runs on the 750 ms retry tick.
  void _syncTexturePauses(List<RunningWindow> windows) {
    final hostIconic = Win32WindowService.hostIsIconic();
    final fps = _hostRefreshFpsCached();
    for (final window in windows) {
      final client = window.streamClient;
      if (client == null) continue;
      client.setPaused(hostIconic || _hidden[window.id] == true || _overlaysOpen);
      if (fps > 0) client.setTargetFps(fps);
    }
  }

  /// Host monitor refresh (60 Hz laptop, 144 Hz secondary, ...), cached for
  /// 5 s so the 750 ms tick does not re-query EnumDisplaySettingsW twice a
  /// second. Push cadence follows it; the encoder cap stays launch-time.
  int _hostRefreshFpsCached() {
    final now = DateTime.now();
    final at = _lastFpsCheckAt;
    if (at != null && _lastHostFps > 0 && now.difference(at) < const Duration(seconds: 5)) {
      return _lastHostFps;
    }
    _lastFpsCheckAt = now;
    final host = Win32WindowService.findHostWindow();
    final r = host != null ? Win32WindowService.refreshRateForWindow(host) : 0;
    if (r > 0) _lastHostFps = r.clamp(30, 240);
    return _lastHostFps;
  }

  bool _syncLayerState(List<RunningWindow> windows) {
    final currentIds = windows.map((w) => w.id).toSet();
    final hadEmbedded = _hwnds.keys.toSet();
    final removed = _hwnds.keys.where((id) => !currentIds.contains(id)).toList();
    for (final id in removed) {
      final hwnd = _hwnds[id];
      if (hwnd != null) Win32WindowService.removeFocusTarget(hwnd);
    }
    _hwnds.removeWhere((id, _) => !currentIds.contains(id));
    _embedded.removeWhere((id, _) => !currentIds.contains(id));
    _hidden.removeWhere((id, _) => !currentIds.contains(id));
    _searchAttempts.removeWhere((id, _) => !currentIds.contains(id));
    _lastPhysical.removeWhere((id, _) => !currentIds.contains(id));
    _embedFailed.removeWhere((id) => !currentIds.contains(id));
    _textureCommitted.removeWhere((id) => !currentIds.contains(id));
    _zOrder.removeWhere((id) => !currentIds.contains(id));
    var changed = false;
    for (final window in windows) {
      if (!_zOrder.contains(window.id)) {
        _zOrder.add(window.id);
        changed = true;
      }
      if (!_bounds.containsKey(window.id)) {
        _bounds[window.id] = _defaultBounds(window);
        changed = true;
      }
    }
    if (hadEmbedded.difference(_hwnds.keys.toSet()).isNotEmpty) {
      changed = true;
    }
    // Focus raised from outside the layer (dock chip click) must also raise
    // the native child in z-order (and un-hide if minimized), not just move
    // keyboard focus.
    final focusedId = controller.focusedWindowId;
    if (focusedId != null && focusedId != _lastFocusedId && _zOrder.contains(focusedId)) {
      _zOrder.remove(focusedId);
      _zOrder.add(focusedId);
      if (_hidden[focusedId] == true) {
        _hidden[focusedId] = false;
        final hwnd = _hwnds[focusedId];
        if (hwnd != null) {
          Win32WindowService.setChildVisible(hwnd, !_overlaysOpen);
          Win32WindowService.bringChildToFront(hwnd);
          final bounds = _bounds[focusedId];
          final host = Win32WindowService.findHostWindow();
          if (bounds != null && host != null && mounted) {
            final physical = _toPhysical(
              windows.firstWhere((w) => w.id == focusedId),
              bounds,
              context,
            );
            _updateFocusTarget(focusedId, hwnd, physical, host);
          }
        }
      }
      changed = true;
    }
    _lastFocusedId = focusedId;
    return changed;
  }

  WindowBounds _defaultBounds(RunningWindow window, {Size? canvas}) {
    final effectiveCanvas = (canvas != null && canvas != Size.zero) ? canvas : _canvasSize;
    final package = window.package;
    final existing = package == null ? null : _packageBounds[package];
    if (existing != null) {
      return fitBoundsToCanvas(existing, effectiveCanvas);
    }
    final width = math.min(760.0, (effectiveCanvas != Size.zero ? effectiveCanvas.width : 1280.0) * 0.55);
    final height = math.min(500.0, (effectiveCanvas != Size.zero ? effectiveCanvas.height : 800.0) * 0.58);
    final index = _bounds.length;
    return fitBoundsToCanvas(
      WindowBounds(x: 90 + index * 36, y: 88 + index * 32, width: width, height: height, maximized: false),
      effectiveCanvas,
    );
  }

  void _setBounds(RunningWindow window, WindowBounds bounds) {
    // Clamp in exactly one place so the Flutter card, the native child
    // window, the focus rect and the persisted state all agree.
    var clamped = bounds;
    if (_canvasSize != Size.zero && !clamped.maximized) {
      final maxX = math.max(0.0, _canvasSize.width - 120);
      final maxY = math.max(0.0, _canvasSize.height - 70);
      clamped = bounds.copyWith(
        x: bounds.x.clamp(0.0, maxX).toDouble(),
        y: bounds.y.clamp(0.0, maxY).toDouble(),
      );
    }
    setState(() {
      _bounds[window.id] = clamped;
      final package = window.package;
      if (package != null) _packageBounds[package] = clamped;
    });
    // Drag/resize commit: the single point where a size event is posted, so
    // SDL (and --flex-display) see one resize per interaction, not one per
    // frame.
    _moveNative(window, clamped, interactive: false);
    _saveBounds();
  }

  Future<void> _tryEmbedPending() async {
    if (!_loaded || !mounted) return;
    final windows = controller.openWindows;
    _refreshFocusTargetsIfHostMoved(windows);
    // Install (initState races window creation) + watchdog-reinstall if
    // Windows silently dropped the LL hook. See Win32WindowService.
    final bridgeHost = Win32WindowService.findHostWindow();
    if (bridgeHost != null) {
      Win32WindowService.ensureKeyboardFocusBridge(bridgeHost);
    }
    // Backstop for the hook's one-shot focus timer (see Win32WindowService).
    Win32WindowService.drainPendingFocus();
    if (!_placementRestored && DesktopSettingsService.instance.isInitialized) {
      _placementRestored = true;
      _restoreHostWindowPlacement();
    }
    _saveHostWindowPlacementIfChanged();
    _syncTexturePauses(windows);
    // Cheap idle path: nothing to embed and nothing changed → no EnumWindows,
    // no SetWindowPos, no setState. This timer runs every 750 ms forever.
    final pendingEmbed =
        windows.any((w) => w.textureId == null && _embedded[w.id] != true && !_embedFailed.contains(w.id));
    if (!pendingEmbed && windows.length == _hwnds.length) return;
    _syncLayerState(windows);
    _syncNativeBounds(windows);
    var changed = false;
    for (final window in windows) {
      if (_embedded[window.id] == true || _embedFailed.contains(window.id)) continue;
      if (window.textureId != null) continue; // texture mode: no native child to embed
      final attempts = (_searchAttempts[window.id] ?? 0) + 1;
      _searchAttempts[window.id] = attempts;
      if (attempts > 40) {
        _embedFailed.add(window.id);
        changed = true;
        continue;
      }
      if (attempts < 2) continue;
      final hwnd = Win32WindowService.findWindowForProcess(window.process.pid);
      if (hwnd != null) {
        final host = Win32WindowService.findHostWindow();
        if (host != null) {
          Win32WindowService.prepareHostWindow(host);
          final bounds = _bounds[window.id] ?? _defaultBounds(window);
          final physical = _toPhysical(window, bounds, context);
          changed = Win32WindowService.embedChild(hwnd, host, x: physical.x, y: physical.y, width: physical.width, height: physical.height) || changed;
          if (changed) {
            _hwnds[window.id] = hwnd;
            window.hwnd = hwnd;
            _embedded[window.id] = true;
            _searchAttempts.remove(window.id);
            Win32WindowService.bringChildToFront(hwnd);
            _updateFocusTarget(window.id, hwnd, physical, host);
            controller.setFocusedWindow(window.id);
            // Engine owns geometry (--flex-display). This only applies the
            // per-display windowing policy/density, once.
            controller.syncVirtualDisplayForWindow(window);
          }
        }
      }
    }
    if (changed && mounted) setState(() {});
  }

  _PhysicalRect _toPhysical(RunningWindow window, WindowBounds bounds, BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final fillWindow = window.package != null && AppPrefsService.instance.fillWindow(window.package!);
    final enforcePortrait = window.portraitLocked && !fillWindow;
    if (window.streamClient != null) {
      // Texture mode: TextureWindowContent fills the entire Expanded slot
      // below `_TitleBar` (no `_kFrameInset`), so match its exact physical
      // pixel dimensions for 1:1 native rendering with zero resampling blur.
      final sz = texturePhysicalSizeForBounds(bounds, dpr);
      if (enforcePortrait) {
        final p = portrait1to1PhysicalSize(
          cardWidthPx: sz.width,
          cardHeightPx: sz.height,
          dpr: dpr,
        );
        return _PhysicalRect(x: (sz.width - p.width) >> 1, y: 0, width: p.width, height: p.height);
      }
      return _PhysicalRect(x: 0, y: 0, width: sz.width, height: sz.height);
    }
    // Embedded mode: after SetParent the scrcpy HWND is a child of the Flutter
    // host, so SetWindowPos uses client-relative coordinates inset by
    // `_kFrameInset` so the Flutter resize strip stays reachable.
    final r = physicalRectForBounds(bounds, dpr);
    if (enforcePortrait) {
      final p = portrait1to1PhysicalSize(
        cardWidthPx: r.width,
        cardHeightPx: r.height,
        dpr: dpr,
      );
      return _PhysicalRect(x: r.x + ((r.width - p.width) >> 1), y: r.y, width: p.width, height: p.height);
    }
    return _PhysicalRect(x: r.x, y: r.y, width: r.width, height: r.height);
  }

  void _moveNative(RunningWindow window, WindowBounds bounds, {bool interactive = true, bool forceDensity = false}) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    controller.updateHostDpr(dpr);
    if (window.streamClient != null) {
      // Texture mode: virtual display follows the card on commit only
      // (one RESIZE_DISPLAY per drag, mirroring the embedded WM_SIZE rule).
      if (!interactive) {
        final physical = _toPhysical(window, bounds, context);
        final vdWidth = physical.width;
        final vdHeight = physical.height;
        final targetDensity = controller.targetDensityForWindow(window, widthPx: vdWidth, hostDpr: dpr);
        window.streamClient!.resizeDisplay(vdWidth, vdHeight, density: targetDensity);
        // Density must land BEFORE the deferred app start: apps cache
        // display metrics at their first frame, and flipping density
        // afterwards leaves text/layout mismatched (clipped rows). The
        // backstop timer in the client covers a wedged adb call.
        unawaited(() async {
          try {
            await controller.applyAutoDensity(
              window,
              vdWidth,
              hostDpr: dpr,
              force: forceDensity,
            );
          } catch (_) {}
          window.streamClient?.flushStartApp();
          unawaited(controller.probePortraitLockedAfterStart(window));
        }());
      }
      return;
    }
    if (!interactive) {
      // Resize commit point (embedded): Auto density re-fits to host monitor
      // DPI via live `wm density`.
      controller.applyAutoDensity(
        window,
        _toPhysical(window, bounds, context).width,
        hostDpr: dpr,
        force: forceDensity,
      );
    }
    final hwnd = _hwnds[window.id];
    if (hwnd == null) return;
    // The scrcpy process can die at any moment (adb drop); never mutate a
    // stale/recycled HWND.
    if (!Win32WindowService.isLiveChildOf(hwnd, window.process.pid)) {
      _hwnds.remove(window.id);
      _embedded[window.id] = false;
      Win32WindowService.removeFocusTarget(hwnd);
      return;
    }
    final physical = _toPhysical(window, bounds, context);
    final previous = _lastPhysical[window.id];
    if (previous == physical) {
      // Client-relative rect unchanged, but the host may have moved to
      // another monitor: the SCREEN-space focus rect must still refresh.
      final hostNow = Win32WindowService.findHostWindow();
      if (hostNow != null) _updateFocusTarget(window.id, hwnd, physical, hostNow);
      return;
    }
    _lastPhysical[window.id] = physical;
    // Interactive drags never post a size event (resize storm); the commit in
    // _setBounds posts it exactly once.
    Win32WindowService.moveChild(
      hwnd,
      x: physical.x,
      y: physical.y,
      width: physical.width,
      height: physical.height,
      postSizeEvent: !interactive,
    );
    final host = Win32WindowService.findHostWindow();
    if (host != null) {
      _updateFocusTarget(window.id, hwnd, physical, host);
    }
  }

  void _bringToFront(RunningWindow window) {
    // Sibling z-order only changes through our own actions, so raising is
    // done here and after embedding — never on a timer.
    final hwnd = _hwnds[window.id];
    if (hwnd != null) {
      Win32WindowService.bringChildToFront(hwnd);
      if (Win32WindowService.isSupported) {
        Win32WindowService.applyForeignFocus(hwnd);
      }
    }
    setState(() {
      _zOrder.remove(window.id);
      _zOrder.add(window.id);
    });
    controller.setFocusedWindow(window.id);
  }

  void _setHidden(RunningWindow window, bool hidden) {
    final hwnd = _hwnds[window.id];
    if (hwnd != null) {
      // While a shell overlay is open everything stays hidden regardless.
      Win32WindowService.setChildVisible(hwnd, !hidden && !_overlaysOpen);
      if (hidden) {
        Win32WindowService.removeFocusTarget(hwnd);
      } else {
        final bounds = _bounds[window.id];
        final host = Win32WindowService.findHostWindow();
        if (bounds != null && host != null) {
          final physical = _toPhysical(window, bounds, context);
          _updateFocusTarget(window.id, hwnd, physical, host);
          Win32WindowService.bringChildToFront(hwnd);
        }
      }
    }
    setState(() => _hidden[window.id] = hidden);
  }

  void _snapFocusedWindow(WindowSnapKind kind) {
    final w = controller.focusedWindow;
    if (w == null || _canvasSize == Size.zero) return;
    if (kind == WindowSnapKind.maximize) {
      _toggleMaximize(w, _canvasSize);
      return;
    }
    final current = (_bounds[w.id] ?? _defaultBounds(w, canvas: _canvasSize)).copyWith(
      maximized: false,
      y: 0,
      height: math.max(300.0, _canvasSize.height - 80),
    );
    final snapped = snappedBounds(current, _canvasSize, kind);
    _setBounds(w, snapped);
  }

  void _toggleMaximize(RunningWindow window, Size canvas) {
    final current = _bounds[window.id] ?? _defaultBounds(window, canvas: canvas);
    final next = current.maximized
        ? (current.restore ?? const WindowBounds(x: 80, y: 80, width: 760, height: 500, maximized: false)).copyWith(maximized: false)
        : WindowBounds(x: 0, y: 0, width: canvas.width, height: math.max(300.0, canvas.height - 80), maximized: true, restore: current);
    _setBounds(window, next);
    _moveNative(window, next);
  }

  @override
  Widget build(BuildContext context) {
    final windows = controller.openWindows;
    final layerChanged = _syncLayerState(windows);
    if (!_postFrameSyncScheduled && (layerChanged || windows.isNotEmpty)) {
      _postFrameSyncScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _postFrameSyncScheduled = false;
        if (!mounted) return;
        if (layerChanged) {
          setState(() {});
        }
        _syncNativeBounds(controller.openWindows);
      });
    }

    final ordered = [...windows]..sort((a, b) => _zOrder.indexOf(a.id).compareTo(_zOrder.indexOf(b.id)));
    return LayoutBuilder(
      builder: (context, constraints) {
        final canvas = constraints.biggest;
        _canvasSize = canvas;
        final holes = <Rect>[];
        for (final window in ordered) {
          if (_hidden[window.id] == true) continue;
          final bounds = _bounds[window.id] ?? _defaultBounds(window, canvas: canvas);
          holes.add(Rect.fromLTWH(bounds.x, bounds.y, bounds.width, bounds.height));
        }
        final minimized = ordered.where((w) => _hidden[w.id] == true).toList();
        return Stack(
          fit: StackFit.expand,
          children: [
            if (widget.underlay != null)
              ClipPath(
                clipper: _WindowHoleClipper(holes),
                child: widget.underlay,
              ),
            if (ordered.isNotEmpty && !DesktopSettingsService.instance.focusHintDismissed)
              Positioned(
                top: 10,
                left: 0,
                right: 0,
                child: Center(
                  child: Material(
                    color: const Color(0xE6141F2B),
                    borderRadius: BorderRadius.circular(999),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 14, right: 4, top: 4, bottom: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.keyboard_rounded, size: 16, color: Color(0xFF7CC4FF)),
                          const SizedBox(width: 8),
                          const Text('Click inside an app window to type with your keyboard',
                              style: TextStyle(color: Colors.white, fontSize: 12)),
                          IconButton(
                            tooltip: 'Dismiss',
                            iconSize: 16,
                            onPressed: () {
                              unawaited(DesktopSettingsService.instance.update(focusHintDismissed: true));
                              setState(() {});
                            },
                            icon: const Icon(Icons.close_rounded, color: Colors.white70),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            for (final window in ordered)
              _EmbeddedWindowCard(
                key: ValueKey(window.id),
                window: window,
                bounds: _bounds[window.id] ?? _defaultBounds(window, canvas: canvas),
                canvas: canvas,
                hidden: _hidden[window.id] ?? false,
                embedded: _embedded[window.id] ?? false,
                embedFailed: _embedFailed.contains(window.id),
                onBoundsChanged: (bounds) => _setBounds(window, bounds),
                onNativeMove: (bounds) => _moveNative(window, bounds, interactive: true),
                onFocus: () => _bringToFront(window),
                onMinimize: () => _setHidden(window, true),
                onRestore: () => _setHidden(window, false),
                onToggleMaximize: () => _toggleMaximize(window, canvas),
                onLaunchAnotherInstance: () {
                  final pkg = window.package;
                  if (pkg != null) controller.launchApp(AppEntry(package: pkg), multiInstance: true);
                },
                onPaste: () => controller.pasteToFocusedWindow(),
                onCopy: () => controller.copyFromFocusedWindow(),
                onBack: () {
                  final sc = window.streamClient;
                  if (sc != null) {
                    sc.injectKeycode(action: 0, keycode: 4);
                    sc.injectKeycode(action: 1, keycode: 4);
                  } else {
                    controller.setFocusedWindow(window.id);
                    unawaited(controller.sendNavKey(AndroidKeycodes.back));
                  }
                },
                onSnap: (kind) {
                  controller.setFocusedWindow(window.id);
                  _snapFocusedWindow(kind);
                },
                onClose: () {
                  // Default: close returns the app to the phone. Shift+click
                  // (or a per-app preference) quits it outright.
                  final package = window.package;
                  if (package != null &&
                      (HardwareKeyboard.instance.isShiftPressed || controller.shouldQuitOnClose(package))) {
                    controller.quitApp(package);
                  } else {
                    controller.closeWindow(window.id);
                  }
                },
                onSendToPhone: () => controller.sendToPhone(window),
                onPhoneBadge: controller.isAppOnPhone(window.package),
              ),
            if (minimized.isNotEmpty)
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final window in minimized)
                      _HiddenWindowButton(
                        label: friendlyLabel(window.package ?? 'Android app'),
                        onRestore: () => _setHidden(window, false),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  void _syncNativeBounds(List<RunningWindow> windows) {
    for (final window in windows) {
      final bounds = _bounds[window.id];
      if (bounds == null) continue;
      _moveNative(window, bounds);
      // Texture windows get exactly one initial commit (resize + density
      // + deferred-app flush) at their restored/default bounds. Without
      // it the VD stays at the provisional launch size, the app starts
      // there via the backstop timer, and size/density never re-fit —
      // the stretched/mis-scaled card symptom. _setBounds is the single
      // commit point; safe here because this runs post-frame/on timer.
      if (window.streamClient != null && !_textureCommitted.contains(window.id)) {
        _textureCommitted.add(window.id);
        _setBounds(window, bounds);
      }
      // Post-start portrait probe flipped this window: re-commit once at
      // portrait size (embedded posts WM_SIZE; texture resizes VD +
      // re-fits density). The app sees one orientation-change resize.
      if (window.portraitLocked && !_portraitCommitted.contains(window.id)) {
        _portraitCommitted.add(window.id);
        _setBounds(window, bounds);
      }
    }
  }
}

class _EmbeddedWindowCard extends StatefulWidget {
  const _EmbeddedWindowCard({
    super.key,
    required this.window,
    required this.bounds,
    required this.canvas,
    required this.hidden,
    required this.embedded,
    required this.embedFailed,
    required this.onBoundsChanged,
    required this.onNativeMove,
    required this.onFocus,
    required this.onMinimize,
    required this.onRestore,
    required this.onToggleMaximize,
    required this.onLaunchAnotherInstance,
    this.onPaste,
    this.onCopy,
    this.onBack,
    this.onSnap,
    required this.onClose,
    required this.onSendToPhone,
    required this.onPhoneBadge,
  });

  final RunningWindow window;
  final WindowBounds bounds;
  final Size canvas;
  final bool hidden;
  final bool embedded;
  final bool embedFailed;
  final ValueChanged<WindowBounds> onBoundsChanged;
  final ValueChanged<WindowBounds> onNativeMove;
  final VoidCallback onFocus;
  final VoidCallback onMinimize;
  final VoidCallback onRestore;
  final VoidCallback onToggleMaximize;
  final VoidCallback onLaunchAnotherInstance;
  final VoidCallback? onPaste;
  final VoidCallback? onCopy;
  final VoidCallback? onBack;
  final ValueChanged<WindowSnapKind>? onSnap;
  final VoidCallback onClose;
  final VoidCallback onSendToPhone;
  final bool onPhoneBadge;

  @override
  State<_EmbeddedWindowCard> createState() => _EmbeddedWindowCardState();
}

class _EmbeddedWindowCardState extends State<_EmbeddedWindowCard> {
  static const _titleHeight = _kTitleHeight;
  late WindowBounds _bounds;
  Offset? _dragOrigin;
  WindowBounds? _dragBounds;
  Offset? _resizeOrigin;
  WindowBounds? _resizeBounds;
  int _resizeEdges = 0;

  @override
  void initState() {
    super.initState();
    _bounds = widget.bounds;
  }

  @override
  void didUpdateWidget(covariant _EmbeddedWindowCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bounds != widget.bounds) _bounds = widget.bounds;
  }

  void _replaceBounds(WindowBounds bounds) {
    setState(() => _bounds = bounds);
    widget.onNativeMove(bounds);
  }

  void _commitBounds(WindowBounds bounds) {
    widget.onBoundsChanged(bounds);
  }

  /// Title-bar drag release: snap to top (maximize) / sides (half) when the
  /// window was dragged against a canvas edge, otherwise commit as-is.
  void _onTitleDragEnd() {
    if (!_bounds.maximized) {
      final kind = snapKindFor(_bounds, widget.canvas);
      if (kind == WindowSnapKind.maximize) {
        widget.onToggleMaximize();
      } else if (kind != WindowSnapKind.none) {
        _commitBounds(snappedBounds(_bounds, widget.canvas, kind));
      } else {
        _commitBounds(_bounds);
      }
    } else {
      _commitBounds(_bounds);
    }
    _dragOrigin = null;
    _dragBounds = null;
  }

  /// Right-click title bar: per-app preferences (persisted in
  /// AppPrefsService; launch-time ones apply to the NEXT launch).
  Future<void> _showTitleContextMenu(Offset globalPosition) async {
    final package = widget.window.package;
    if (package == null) return;
    final prefs = AppPrefsService.instance;
    final settings = DesktopSettingsService.instance;
    final quit = prefs.quitOnClose(package);
    final fill = prefs.fillWindow(package);
    final audio = prefs.audioEnabled(package) ?? settings.audioEnabled;
    final imeLocal = (prefs.imePolicy(package) ?? settings.imePolicy) == 'local';
    final overlayBox = Overlay.of(context).context.findRenderObject() as RenderBox;
    final result = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(globalPosition & const Size(48, 48), Offset.zero & overlayBox.size),
      items: [
        CheckedPopupMenuItem<String>(
            value: 'fill_window', checked: fill, child: const Text('Fill window (ignore portrait lock)')),
        CheckedPopupMenuItem<String>(value: 'quit', checked: quit, child: const Text('Quit app when window closes')),
        CheckedPopupMenuItem<String>(
            value: 'audio', checked: audio, child: const Text('Audio for this app (next launch)')),
        CheckedPopupMenuItem<String>(
            value: 'ime', checked: imeLocal, child: const Text('Show Android keyboard in window (next launch)')),
        PopupMenuItem<String>(
          value: 'stats',
          child: Text(widget.window.streamClient == null ? 'Stream stats (embedded: n/a)' : 'Stream stats…'),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem<String>(value: 'snap_left', child: Text('Tile left half (Ctrl+Alt+←)')),
        const PopupMenuItem<String>(value: 'snap_right', child: Text('Tile right half (Ctrl+Alt+→)')),
        const PopupMenuDivider(),
        const PopupMenuItem<String>(value: 'instance', child: Text('Launch another instance')),
      ],
    );
    if (!mounted || result == null) return;
    switch (result) {
      case 'snap_left':
        widget.onSnap?.call(WindowSnapKind.leftHalf);
        return;
      case 'snap_right':
        widget.onSnap?.call(WindowSnapKind.rightHalf);
        return;
      case 'fill_window':
        await prefs.setFillWindow(package, !fill);
        // Apply immediately to this open window without restarting the app.
        widget.window.portraitLocked = fill ? widget.window.portraitLocked : false;
        _commitBounds(_bounds);
        break;
      case 'quit':
        await prefs.setQuitOnClose(package, !quit);
        break;
      case 'audio':
        await prefs.setAudioEnabled(package, !audio);
        break;
      case 'ime':
        await prefs.setImePolicy(package, imeLocal ? 'hide' : 'local');
        break;
      case 'stats':
        _showStreamStats(widget.window);
        return;
      case 'instance':
        widget.onLaunchAnotherInstance();
        return;
    }
    if (mounted) setState(() {});
  }

  void _showStreamStats(RunningWindow window) {
    final client = window.streamClient;
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Stream stats'),
        content: SelectableText(
          client == null
              ? 'Embedded mode (scrcpy.exe): no in-process stream stats.\n'
                  'window=${window.id} package=${window.package ?? 'mirror'} '
                  'vd=${window.virtualDisplayId ?? 'pending'}'
              : '${window.package ?? 'mirror'} (vd=${window.virtualDisplayId ?? 'pending'})\n${client.stats.snapshot()}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        ],
      ),
    );
  }

  void _onResizeStart(int edges, Offset position) {
    _resizeOrigin = position;
    _resizeBounds = _bounds;
    _resizeEdges = edges;
  }

  void _onResizeUpdate(Offset position) {
    final origin = _resizeOrigin;
    final start = _resizeBounds;
    final edges = _resizeEdges;
    if (origin == null || start == null || edges == 0) return;
    _replaceBounds(computeResizedBounds(start: start, delta: position - origin, edges: edges, canvas: widget.canvas));
  }

  void _onResizeEnd() {
    _commitBounds(_bounds);
    _resizeOrigin = null;
    _resizeBounds = null;
    _resizeEdges = 0;
  }

  /// Resize handles in the Flutter frame strip around the embedded child.
  /// They must stay outside the native child's rect: anything under the
  /// child HWND is unreachable (that was the old bottom-right grip bug).
  List<Widget> _resizeHandles() {
    const c = _kFrameInset;
    const corner = c + 6;
    Widget handle(int edges, MouseCursor cursor,
        {double? left, double? right, double? top, double? bottom, double? width, double? height, bool grip = false}) {
      return Positioned(
        left: left,
        right: right,
        top: top,
        bottom: bottom,
        width: width,
        height: height,
        child: MouseRegion(
          cursor: cursor,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (d) => _onResizeStart(edges, d.globalPosition),
            onPanUpdate: (d) => _onResizeUpdate(d.globalPosition),
            onPanEnd: (_) => _onResizeEnd(),
            onPanCancel: _onResizeEnd,
            child: grip
                ? const Align(
                    alignment: Alignment.bottomRight,
                    child: Padding(
                      padding: EdgeInsets.all(4),
                      child: Icon(Icons.south_east_rounded, size: 15, color: Colors.white54),
                    ),
                  )
                : const SizedBox.expand(),
          ),
        ),
      );
    }

    return [
      handle(_edgeLeft, SystemMouseCursors.resizeLeft, left: 0, top: _titleHeight, bottom: c, width: c),
      handle(_edgeRight, SystemMouseCursors.resizeRight, right: 0, top: _titleHeight, bottom: c, width: c),
      handle(_edgeBottom, SystemMouseCursors.resizeDown, bottom: 0, left: c, right: c, height: c),
      handle(_edgeTop | _edgeLeft, SystemMouseCursors.resizeUpLeft, left: 0, top: _titleHeight, width: corner, height: corner),
      handle(_edgeTop | _edgeRight, SystemMouseCursors.resizeUpRight, right: 0, top: _titleHeight, width: corner, height: corner),
      handle(_edgeBottom | _edgeLeft, SystemMouseCursors.resizeDownLeft, left: 0, bottom: 0, width: corner, height: corner),
      handle(_edgeBottom | _edgeRight, SystemMouseCursors.resizeDownRight, right: 0, bottom: 0, width: corner, height: corner, grip: true),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (widget.hidden) {
      return const SizedBox.shrink();
    }

    final maxX = math.max(0.0, widget.canvas.width - 120);
    final maxY = math.max(0.0, widget.canvas.height - _titleHeight - 32);
    final left = _bounds.x.clamp(0.0, maxX).toDouble();
    final top = _bounds.y.clamp(0.0, maxY).toDouble();

    return Positioned(
      left: left,
      top: top,
      width: _bounds.width,
      height: _bounds.height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
        onTapDown: (_) => widget.onFocus(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _TitleBar(
              window: widget.window,
              maximized: _bounds.maximized,
              onBack: widget.onBack,
              onDragStart: (position) {
                _dragOrigin = position;
                _dragBounds = _bounds;
              },
              onDragUpdate: (position) {
                final origin = _dragOrigin;
                final start = _dragBounds;
                if (origin == null || start == null || _bounds.maximized) return;
                final delta = position - origin;
                _replaceBounds(start.copyWith(x: start.x + delta.dx, y: start.y + delta.dy));
              },
              onDragEnd: _onTitleDragEnd,
              onMinimize: widget.onMinimize,
              onToggleMaximize: widget.onToggleMaximize,
              onClose: widget.onClose,
              onContextMenu: _showTitleContextMenu,
              onSendToPhone: widget.window.package == null ? null : widget.onSendToPhone,
              onPhoneBadge: widget.onPhoneBadge,
            ),
            Expanded(
              child: widget.window.textureId != null && widget.window.streamClient != null
                  ? TextureWindowContent(
                      client: widget.window.streamClient!,
                      textureId: widget.window.textureId!,
                      onPaste: widget.onPaste,
                      onCopy: widget.onCopy,
                      onCloseWindow: widget.onClose,
                    )
                  : IgnorePointer(
                ignoring: widget.embedded,
                child: Container(
                decoration: BoxDecoration(
                  // Opaque even when embedded: paints the Flutter frame strip
                  // around the inset native child (see _kFrameInset).
                  color: widget.embedded ? const Color(0xFF0A141F) : const Color(0xFF02070D),
                  border: Border.all(color: const Color(0xFF263A4D)),
                  borderRadius: const BorderRadius.only(bottomLeft: Radius.circular(10), bottomRight: Radius.circular(10)),
                ),
                child: widget.embedded
                    ? const SizedBox.expand()
                    : Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              widget.embedFailed ? Icons.open_in_new_rounded : Icons.hourglass_top_rounded,
                              color: widget.embedFailed ? const Color(0xFFFFC766) : const Color(0xFF7CC4FF),
                              size: 28,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              widget.embedFailed
                                  ? 'Running externally (embed unavailable)'
                                  : 'Starting Android app…',
                              style: const TextStyle(color: Colors.white54),
                              textAlign: TextAlign.center,
                            ),
                            if (!widget.embedFailed) ...[
                              const SizedBox(height: 12),
                              const SizedBox(width: 30, height: 30, child: CircularProgressIndicator(strokeWidth: 2.5, color: Color(0xFF7CC4FF))),
                            ],
                          ],
                        ),
                      ),
                ),
              ),
            ),
          ],
          ),
          ),
          if (!_bounds.maximized) ..._resizeHandles(),
        ],
      ),
    );
  }
}

class _TitleBar extends StatelessWidget {
  const _TitleBar({
    required this.window,
    required this.maximized,
    this.onBack,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.onMinimize,
    required this.onToggleMaximize,
    required this.onClose,
    this.onContextMenu,
    this.onSendToPhone,
    this.onPhoneBadge = false,
  });

  final RunningWindow window;
  final bool maximized;
  final VoidCallback? onBack;
  final ValueChanged<Offset> onDragStart;
  final ValueChanged<Offset> onDragUpdate;
  final VoidCallback onDragEnd;
  final VoidCallback onMinimize;
  final VoidCallback onToggleMaximize;
  final VoidCallback onClose;

  /// Right-click menu (per-app preferences), with global position.
  final ValueChanged<Offset>? onContextMenu;

  /// Moves the app's task back to the phone and closes this window.
  final VoidCallback? onSendToPhone;

  /// True when the same app is also showing on the phone's own screen.
  final bool onPhoneBadge;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onPanStart: (details) => onDragStart(details.globalPosition),
      onPanUpdate: (details) => onDragUpdate(details.globalPosition),
      onPanEnd: (_) => onDragEnd(),
      onDoubleTap: onToggleMaximize,
      onSecondaryTapDown: (details) => onContextMenu?.call(details.globalPosition),
      child: Container(
        height: 38,
        padding: const EdgeInsets.only(left: 12, right: 6),
        decoration: BoxDecoration(
          color: const Color(0xF0141F2B),
          borderRadius: const BorderRadius.only(topLeft: Radius.circular(10), topRight: Radius.circular(10)),
          border: const Border(bottom: BorderSide(color: Color(0xFF263A4D))),
        ),
        child: Row(
          children: [
            if (onBack != null)
              _TitleButton(
                icon: Icons.arrow_back_rounded,
                tooltip: 'Back (Ctrl+Backspace)',
                onPressed: onBack!,
              ),
            const Icon(Icons.android_rounded, size: 18, color: Color(0xFF7CC4FF)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                friendlyLabel(window.package ?? 'Android app'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            if (onPhoneBadge)
              const Tooltip(
                message: 'Also running on your phone',
                child: Padding(
                  padding: EdgeInsets.only(right: 6),
                  child: Icon(Icons.smartphone_rounded, size: 15, color: Colors.white54),
                ),
              ),
            if (window.streamClient?.audioEnabled == true)
              StatefulBuilder(
                builder: (context, setBtnState) {
                  final sc = window.streamClient!;
                  final muted = sc.audioMuted;
                  return _TitleButton(
                    icon: muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                    tooltip: muted ? 'Unmute window audio' : 'Mute window audio',
                    onPressed: () {
                      sc.setAudioMuted(!muted);
                      setBtnState(() {});
                    },
                  );
                },
              ),
            if (onSendToPhone != null)
              _TitleButton(icon: Icons.phone_iphone_rounded, tooltip: 'Move to phone (closes this window)', onPressed: onSendToPhone!),
            _TitleButton(icon: Icons.remove_rounded, tooltip: 'Minimize', onPressed: onMinimize),
            _TitleButton(icon: maximized ? Icons.filter_none_rounded : Icons.crop_square_rounded, tooltip: maximized ? 'Restore' : 'Maximize', onPressed: onToggleMaximize),
            _TitleButton(
              icon: Icons.close_rounded,
              tooltip: 'Close (returns the app to the phone) — Shift+click to quit the app',
              danger: true,
              onPressed: onClose,
            ),
          ],
        ),
      ),
    );
  }
}

class _TitleButton extends StatelessWidget {
  const _TitleButton({required this.icon, required this.tooltip, required this.onPressed, this.danger = false});

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      iconSize: 17,
      visualDensity: VisualDensity.compact,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        foregroundColor: danger ? const Color(0xFFFFB4B4) : Colors.white70,
        hoverColor: danger ? const Color(0x66FF6B6B) : Colors.white10,
      ),
      icon: Icon(icon),
    );
  }
}

class _HiddenWindowButton extends StatelessWidget {
  const _HiddenWindowButton({required this.label, required this.onRestore});

  final String label;
  final VoidCallback onRestore;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: onRestore,
      icon: const Icon(Icons.android_rounded, size: 18),
      label: Text('Restore $label'),
      style: FilledButton.styleFrom(backgroundColor: const Color(0xCC14202B)),
    );
  }
}

class WindowBounds {
  const WindowBounds({required this.x, required this.y, required this.width, required this.height, required this.maximized, this.restore});

  final double x;
  final double y;
  final double width;
  final double height;
  final bool maximized;
  final WindowBounds? restore;

  factory WindowBounds.fromJson(Map<String, dynamic> json) {
    return WindowBounds(
      x: (json['x'] as num?)?.toDouble() ?? 80,
      y: (json['y'] as num?)?.toDouble() ?? 80,
      width: (json['width'] as num?)?.toDouble() ?? 760,
      height: (json['height'] as num?)?.toDouble() ?? 500,
      maximized: json['maximized'] as bool? ?? false,
      restore: json['restore'] is Map<String, dynamic> ? WindowBounds.fromJson(json['restore'] as Map<String, dynamic>) : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'x': x,
        'y': y,
        'width': width,
        'height': height,
        'maximized': maximized,
        if (restore != null) 'restore': restore!.toJson(),
      };

  WindowBounds copyWith({double? x, double? y, double? width, double? height, bool? maximized, WindowBounds? restore}) {
    return WindowBounds(
      x: x ?? this.x,
      y: y ?? this.y,
      width: width ?? this.width,
      height: height ?? this.height,
      maximized: maximized ?? this.maximized,
      restore: restore ?? this.restore,
    );
  }
}

class _PhysicalRect {
  const _PhysicalRect({required this.x, required this.y, required this.width, required this.height});

  final int x;
  final int y;
  final int width;
  final int height;

  @override
  bool operator ==(Object other) {
    return other is _PhysicalRect && other.x == x && other.y == y && other.width == width && other.height == height;
  }

  @override
  int get hashCode => Object.hash(x, y, width, height);
}

class _WindowHoleClipper extends CustomClipper<Path> {
  const _WindowHoleClipper(this.holes);

  final List<Rect> holes;

  @override
  Path getClip(Size size) {
    final path = Path()..addRect(Offset.zero & size);
    for (final hole in holes) {
      path.addRect(hole);
    }
    return path..fillType = PathFillType.evenOdd;
  }

  @override
  bool shouldReclip(covariant _WindowHoleClipper oldClipper) {
    if (oldClipper.holes.length != holes.length) return true;
    for (var i = 0; i < holes.length; i++) {
      if (oldClipper.holes[i] != holes[i]) return true;
    }
    return false;
  }
}
