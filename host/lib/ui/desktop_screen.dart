import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/app_icon_service.dart';
import '../src/desktop_settings_service.dart';
import '../src/dex_controller.dart';
import '../src/scrcpy_manager.dart';
import '../src/app_prefs_service.dart';
import 'companion_overlays.dart';
import 'desktop_widgets.dart';
import 'dialogs.dart';
import 'embedded_window_layer.dart';
import 'settings_dialog.dart';

class AndroidDesktopScreen extends StatefulWidget {
  const AndroidDesktopScreen({super.key, required this.controller});

  final DexController controller;

  @override
  State<AndroidDesktopScreen> createState() => _AndroidDesktopScreenState();
}

class _AndroidDesktopScreenState extends State<AndroidDesktopScreen> {
  bool _drawerOpen = false;
  bool _showLog = false;
  bool _settingsOpen = false;
  CompanionOverlayKind? _companionOverlay;

  /// True while any full-screen Flutter overlay is open. Native child HWNDs
  /// paint above Flutter, so the embedded app windows must be hidden for the
  /// overlay to be usable.
  final _overlayOpen = ValueNotifier<bool>(false);

  void _updateOverlayState() {
    _overlayOpen.value = _drawerOpen || _companionOverlay != null || _settingsOpen;
  }

  DexController get controller => widget.controller;

  @override
  void dispose() {
    _overlayOpen.dispose();
    super.dispose();
  }

  Future<void> _launchWithConsent(String package) async {
    // Phone-parallel rule: never silently move or duplicate the phone's task.
    // If the app is running on the phone's own display (0), ask first — unless
    // the user remembered a choice for this app.
    final displays = await controller.appDisplays(package);
    if (!mounted) return;
    var multiInstance = false;
    if (displays.contains(0)) {
      final prefs = AppPrefsService.instance;
      final mode = prefs.launchMode(package);
      if (mode == AppPrefsService.launchInstance) {
        multiInstance = true;
      } else if (mode != AppPrefsService.launchMove) {
        final result = await _showTaskConflictDialog(package);
        if (result == null || result.choice == _TaskConflictChoice.cancel) return;
        if (result.choice == _TaskConflictChoice.newInstance) multiInstance = true;
        if (result.remember) {
          await prefs.setLaunchMode(
            package,
            multiInstance ? AppPrefsService.launchInstance : AppPrefsService.launchMove,
          );
        }
      }
    }
    await controller.launchPackage(package, multiInstance: multiInstance);
    _showErrorIfAny();
  }

  Future<void> _launch(AppEntry app) async {
    await _launchWithConsent(app.package);
    if (!mounted) return;
    setState(() => _drawerOpen = false);
    _updateOverlayState();
  }

  Future<void> _launchPackage(String packageName) async {
    await _launchWithConsent(packageName);
  }

  Future<_TaskConflictResult?> _showTaskConflictDialog(String package) async {
    var remember = false;
    return showDialog<_TaskConflictResult>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          backgroundColor: const Color(0xFF101A26),
          title: Text('Open ${friendlyLabel(package)} here?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'This app is currently open on your phone.\n\n'
                'Android runs one instance per app unless it supports multiple tasks.\n\n'
                'Move it here: the phone closes it and the window takes over.\n'
                'New instance: try to open a second copy (some apps do not support this).',
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                value: remember,
                onChanged: (value) => setState(() => remember = value ?? false),
                title: const Text('Remember for this app', style: TextStyle(color: Colors.white70, fontSize: 13)),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(const _TaskConflictResult(_TaskConflictChoice.cancel)),
              child: const Text('Cancel'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.of(context).pop(_TaskConflictResult(_TaskConflictChoice.newInstance, remember)),
              child: const Text('New instance'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(_TaskConflictResult(_TaskConflictChoice.moveHere, remember)),
              child: const Text('Move here'),
            ),
          ],
        ),
      ),
    );
  }

  void _showErrorIfAny() {
    final error = controller.lastError;
    if (error == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(error), behavior: SnackBarBehavior.floating, backgroundColor: const Color(0xFF8B2C2C)),
    );
  }

  Future<void> _connectWireless() async {
    final services = await controller.discoverWirelessTargets();
    if (!mounted) return;
    final hostPort = await showConnectDialog(context, services: services);
    if (hostPort == null || hostPort.isEmpty) return;
    await controller.connectWireless(hostPort);
    if (!mounted) return;
    if (controller.lastError != null) {
      _showErrorIfAny();
      return;
    }
    _showStatus(controller.statusMessage ?? 'Connected.');
  }

  Future<void> _pairWireless() async {
    final services = await controller.discoverWirelessTargets();
    if (!mounted) return;
    final result = await showPairDialog(context, services: services);
    if (result == null || result.hostPort.isEmpty || result.code.isEmpty) return;
    final outcome = await controller.pairWireless(result.hostPort, result.code);
    if (!mounted) return;
    if (controller.lastError != null) {
      _showErrorIfAny();
      return;
    }
    _showStatus(controller.statusMessage ?? 'Paired.');
    // Pairing and connecting use different ports; if mDNS did not hand us the
    // connect port, finish the job here rather than leaving a dead device.
    if (outcome == PairOutcome.pairedNotConnected) {
      await _connectWireless();
    }
  }

  void _showStatus(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  void _closeWindowFromShell(RunningWindow window) {
    final package = window.package;
    if (package != null &&
        (HardwareKeyboard.instance.isShiftPressed || controller.shouldQuitOnClose(package))) {
      controller.quitApp(package);
    } else {
      controller.closeWindow(window.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.keyV, control: true, shift: true): () =>
                unawaited(controller.pasteToFocusedWindow()),
            const SingleActivator(LogicalKeyboardKey.keyC, control: true, shift: true): () =>
                unawaited(controller.copyFromFocusedWindow()),
            const SingleActivator(LogicalKeyboardKey.tab, control: true): () =>
                controller.cycleFocusedWindow(),
            const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true): () =>
                controller.cycleFocusedWindow(reverse: true),
            const SingleActivator(LogicalKeyboardKey.arrowLeft, control: true, alt: true): () =>
                controller.snapFocusedWindow(WindowSnapKind.leftHalf),
            const SingleActivator(LogicalKeyboardKey.arrowRight, control: true, alt: true): () =>
                controller.snapFocusedWindow(WindowSnapKind.rightHalf),
            const SingleActivator(LogicalKeyboardKey.arrowUp, control: true, alt: true): () =>
                controller.snapFocusedWindow(WindowSnapKind.maximize),
            const SingleActivator(LogicalKeyboardKey.keyQ, control: true): () {
              final w = controller.focusedWindow;
              if (w != null) _closeWindowFromShell(w);
            },
          },
          child: Scaffold(
            body: Stack(
            fit: StackFit.expand,
            children: [
              const _Wallpaper(),
              EmbeddedWindowLayer(
                controller: controller,
                overlayVisible: _overlayOpen,
                underlay: SafeArea(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
                        child: LayoutBuilder(
                          builder: (context, topConstraints) {
                            final searchWidth = (topConstraints.maxWidth * 0.34).clamp(240.0, 390.0);
                            final clockSize = (MediaQuery.sizeOf(context).shortestSide * 0.16).clamp(96.0, 148.0);
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                  width: searchWidth,
                                  child: _SearchPanel(onSearch: (query) {
                                    controller.setQuery(query);
                                    setState(() => _drawerOpen = true);
                                    _updateOverlayState();
                                  }),
                                ),
                                const Spacer(),
                                _TickingAnalogClock(size: clockSize),
                              ],
                            );
                          },
                        ),
                      ),
                      Expanded(
                        child: controller.engineError != null
                            ? _EngineErrorPanel(message: controller.engineError!)
                            : controller.devices.isEmpty && controller.hasScanned && !controller.isRefreshing && !controller.busy
                                ? _NoDevicePanel(onRefresh: () => controller.refreshDevices(manual: true), onConnect: _connectWireless)
                                : _DesktopIcons(controller: controller, onLaunch: _launch),
                      ),
                      const SizedBox(height: 80),
                    ],
                  ),
                ),
              ),
              if (_showLog)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 80),
                    child: _EngineLogPanel(controller: controller),
                  ),
                ),
              Align(
                alignment: Alignment.bottomCenter,
                child: _DesktopDock(
                  controller: controller,
                  showLog: _showLog,
                  onToggleDrawer: () {
                    setState(() => _drawerOpen = !_drawerOpen);
                    _updateOverlayState();
                  },
                  onMirror: controller.mirrorPhone,
                  onDesktopMode: controller.toggleDesktopSession,
                  onSettings: () async {
                    setState(() => _settingsOpen = true);
                    _updateOverlayState();
                    await SettingsDialog.show(context, controller);
                    if (mounted) {
                      setState(() => _settingsOpen = false);
                      _updateOverlayState();
                    }
                  },
                  onRefresh: () => controller.refreshDevices(manual: true),
                  onPair: _pairWireless,
                  onToggleLog: () => setState(() => _showLog = !_showLog),
                  onOpenMedia: () {
                    setState(() => _companionOverlay = CompanionOverlayKind.media);
                    _updateOverlayState();
                  },
                  onOpenNotifications: () {
                    setState(() => _companionOverlay = CompanionOverlayKind.notifications);
                    _updateOverlayState();
                  },
                  onCloseWindow: _closeWindowFromShell,
                ),
              ),
              if (controller.showCompanionReconnect)
                Positioned(
                  top: 18,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: _ReconnectOverlay(
                      controller: controller,
                      onRetry: controller.reconnectCompanion,
                      onOpenCompanion: controller.openCompanionApp,
                    ),
                  ),
                ),
              if (_companionOverlay != null)
                Positioned.fill(
                  child: CompanionOverlay(
                    kind: _companionOverlay!,
                    controller: controller,
                    onClose: () {
                      setState(() => _companionOverlay = null);
                      _updateOverlayState();
                    },
                    onLaunchPackage: _launchPackage,
                    onOpenCompanion: controller.openCompanionApp,
                  ),
                ),
              if (_drawerOpen)
                Positioned.fill(
                  child: AppDrawer(
                    controller: controller,
                    onClose: () {
                      setState(() => _drawerOpen = false);
                      _updateOverlayState();
                    },
                    onLaunch: _launch,
                  ),
                ),
            ],
          ),
          ),
        );
      },
    );
  }
}

enum _TaskConflictChoice { moveHere, newInstance, cancel }

class _TaskConflictResult {
  const _TaskConflictResult(this.choice, [this.remember = false]);
  final _TaskConflictChoice choice;
  final bool remember;
}

/// Self-ticking analog clock. Isolated so the 1 Hz tick rebuilds only this
/// widget, not the whole shell (including the embedded-window layer).
class _TickingAnalogClock extends StatefulWidget {
  const _TickingAnalogClock({this.size = 148});

  final double size;

  @override
  State<_TickingAnalogClock> createState() => _TickingAnalogClockState();
}

class _TickingAnalogClockState extends State<_TickingAnalogClock> {
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() => _now = DateTime.now());
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnalogClock(now: _now, size: widget.size);
  }
}

class _Wallpaper extends StatelessWidget {
  const _Wallpaper();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: DesktopSettingsService.instance,
      builder: (context, _) {
        final settings = DesktopSettingsService.instance;
        if (settings.wallpaperPreset == WallpaperPreset.custom &&
            settings.customImagePath != null &&
            File(settings.customImagePath!).existsSync()) {
          return Image.file(
            File(settings.customImagePath!),
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
          );
        }
        return CustomPaint(
          painter: _WallpaperPainter(settings.wallpaperPreset),
          child: const SizedBox.expand(),
        );
      },
    );
  }
}

class _WallpaperPainter extends CustomPainter {
  const _WallpaperPainter(this.preset);
  final WallpaperPreset preset;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final colors = preset.colors.isNotEmpty
        ? preset.colors.map((c) => Color(c)).toList()
        : const [Color(0xFFEAF6FA), Color(0xFFB9DDE7), Color(0xFF0A7280), Color(0xFF082F3E)];

    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ).createShader(rect),
    );

    void blob(Offset center, double radius, List<Color> blobColors) {
      canvas.drawCircle(
        center,
        radius,
        Paint()..shader = RadialGradient(colors: blobColors).createShader(Rect.fromCircle(center: center, radius: radius)),
      );
    }

    final accent = colors.length >= 3 ? colors[2] : colors.last;
    final light = colors.length >= 2 ? colors[1] : colors.first;

    blob(Offset(size.width * 0.62, size.height * 0.72), size.shortestSide * 0.50, [
      accent.withValues(alpha: 0.85),
      accent.withValues(alpha: 0.45),
      accent.withValues(alpha: 0),
    ]);
    blob(Offset(size.width * 0.48, size.height * 0.45), size.shortestSide * 0.36, [
      light.withValues(alpha: 0.7),
      light.withValues(alpha: 0.2),
      light.withValues(alpha: 0),
    ]);
    blob(Offset(size.width * 0.84, size.height * 0.24), size.shortestSide * 0.42, [
      light.withValues(alpha: 0.6),
      accent.withValues(alpha: 0.15),
      accent.withValues(alpha: 0),
    ]);

    final stripe = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..strokeWidth = 2;
    for (var i = -4; i < 14; i++) {
      final x = i * 180.0;
      canvas.drawLine(Offset(x, size.height), Offset(x + size.width * 0.35, 0), stripe);
    }

    final dots = Paint()..color = Colors.black.withValues(alpha: 0.06);
    for (var y = 0.0; y < size.height; y += 42) {
      for (var x = 0.0; x < size.width; x += 42) {
        if ((x + y) % 126 == 0) canvas.drawCircle(Offset(x, y), 1.4, dots);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _WallpaperPainter oldDelegate) => oldDelegate.preset != preset;
}

class _SearchPanel extends StatelessWidget {
  const _SearchPanel({required this.onSearch});

  final ValueChanged<String> onSearch;

  @override
  Widget build(BuildContext context) {
    return FrostedPanel(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      radius: 30,
      child: Row(
        children: [
          const Icon(Icons.search_rounded, color: Color(0xFF7CC4FF)),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              onSubmitted: onSearch,
              decoration: const InputDecoration(
                hintText: 'Search apps',
                hintStyle: TextStyle(color: Colors.white60),
                border: InputBorder.none,
                isDense: true,
              ),
              style: const TextStyle(color: Colors.white, fontSize: 18),
            ),
          ),
          IconButton(
            tooltip: 'Open app drawer',
            onPressed: () => onSearch(''),
            icon: const Icon(Icons.apps_rounded, color: Colors.white54, size: 20),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
          ),
        ],
      ),
    );
  }
}

class _DesktopIcons extends StatelessWidget {
  const _DesktopIcons({required this.controller, required this.onLaunch});

  final DexController controller;
  final Future<void> Function(AppEntry app) onLaunch;

  @override
  Widget build(BuildContext context) {
    final apps = _desktopApps(controller);
    return ListenableBuilder(
      listenable: DesktopSettingsService.instance,
      builder: (context, _) {
        final tileSize = 86 * DesktopSettingsService.instance.iconScale;
        return Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 28, bottom: 20),
            child: Wrap(
              direction: Axis.vertical,
              spacing: 4,
              runSpacing: 12,
              children: apps
                  .map(
                    (app) => GestureDetector(
                      onSecondaryTapDown: (d) async {
                        final pinned = DesktopSettingsService.instance.isPinned(app.package);
                        final overlayBox = Overlay.of(context).context.findRenderObject() as RenderBox;
                        final choice = await showMenu<String>(
                          context: context,
                          position: RelativeRect.fromRect(d.globalPosition & const Size(48, 48), Offset.zero & overlayBox.size),
                          items: [
                            PopupMenuItem(
                              value: 'pin',
                              child: Text(pinned ? 'Unpin from desktop' : 'Pin to desktop'),
                            ),
                          ],
                        );
                        if (choice == 'pin') {
                          unawaited(DesktopSettingsService.instance.togglePinned(app.package));
                        }
                      },
                      child: AppIconTile(app: app, size: tileSize, onLaunch: () => onLaunch(app)),
                    ),
                  )
                  .toList(),
            ),
          ),
        );
      },
    );
  }

  List<AppEntry> _desktopApps(DexController controller) {
    final all = controller.visibleApps;
    if (all.isEmpty) return const [];
    // No hardcoded Android-version-specific package list. Prefer apps that
    // are actually relevant NOW: currently open, or previously touched this
    // session (appLocations / open windows); then alphabetical. Only apps in
    // `all` (actually installed, `pm list packages`) can be picked at all.
    final picked = <AppEntry>[];
    final pickedPackages = <String>{};
    final knownPackages = all.map((a) => a.package).toSet();
    final openPackages = controller.openWindows.map((w) => w.package).whereType<String>().toSet();
    final relevant = <String>{
      ...openPackages,
      ...controller.appLocations.keys,
    }.intersection(knownPackages).toList()
      ..sort();
    final byPackage = {for (final a in all) a.package: a};
    // User-pinned apps always appear first in pinned order.
    for (final package in DesktopSettingsService.instance.pinnedPackages) {
      final app = byPackage[package];
      if (app != null && pickedPackages.add(package)) {
        picked.add(app);
      }
    }
    for (final package in relevant) {
      final app = byPackage[package];
      if (app != null && pickedPackages.add(package)) {
        picked.add(app);
      }
    }
    final remaining = all.where((a) => !pickedPackages.contains(a.package)).toList()
      ..sort((a, b) {
        final aOpen = openPackages.contains(a.package) ? 0 : 1;
        final bOpen = openPackages.contains(b.package) ? 0 : 1;
        if (aOpen != bOpen) return aOpen - bOpen;
        return a.label.toLowerCase().compareTo(b.label.toLowerCase());
      });
    final slots = picked.length >= 12 ? 0 : 12 - picked.length;
    return [...picked, ...remaining.take(slots)];
  }
}

class _NoDevicePanel extends StatelessWidget {
  const _NoDevicePanel({required this.onRefresh, required this.onConnect});

  final Future<void> Function() onRefresh;
  final Future<void> Function() onConnect;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SizedBox(
        width: 560,
        child: FrostedPanel(
          padding: const EdgeInsets.all(28),
          radius: 30,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.phonelink_setup_rounded, color: Color(0xFF9FD0FF), size: 54),
              const SizedBox(height: 16),
              const Text('Connect an Android device', style: TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w700)),
              const SizedBox(height: 10),
              const Text(
                'Enable USB debugging, plug the device in, and accept the debugging prompt. You can also connect over wireless debugging.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70, fontSize: 15, height: 1.35),
              ),
              const SizedBox(height: 22),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OutlinedButton.icon(onPressed: onConnect, icon: const Icon(Icons.wifi_rounded), label: const Text('Connect Wi‑Fi')),
                  const SizedBox(width: 12),
                  FilledButton.icon(onPressed: onRefresh, icon: const Icon(Icons.refresh_rounded), label: const Text('Refresh')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EngineErrorPanel extends StatelessWidget {
  const _EngineErrorPanel({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SizedBox(
        width: 620,
        child: FrostedPanel(
          padding: const EdgeInsets.all(28),
          radius: 30,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.report_problem_rounded, color: Color(0xFFFF9B9B), size: 48),
              const SizedBox(height: 14),
              const Text('Desktop engine unavailable', style: TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w700)),
              const SizedBox(height: 10),
              Text(message, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopDock extends StatelessWidget {
  const _DesktopDock({
    required this.controller,
    required this.showLog,
    required this.onToggleDrawer,
    required this.onMirror,
  required this.onDesktopMode,
    required this.onSettings,
    required this.onRefresh,
    required this.onPair,
    required this.onToggleLog,
    required this.onOpenMedia,
    required this.onOpenNotifications,
    required this.onCloseWindow,
  });

  final DexController controller;
  final bool showLog;
  final VoidCallback onToggleDrawer;
  final Future<void> Function() onMirror;
  final Future<void> Function() onDesktopMode;
  final Future<void> Function() onSettings;
  final Future<void> Function() onRefresh;
  final Future<void> Function() onPair;
  final VoidCallback onToggleLog;
  final VoidCallback onOpenMedia;
  final VoidCallback onOpenNotifications;
  final ValueChanged<RunningWindow> onCloseWindow;

  @override
  Widget build(BuildContext context) {
    final windows = controller.openWindows;
    final focusedDisplayReady = controller.focusedWindow?.virtualDisplayId != null;
    final screenW = MediaQuery.sizeOf(context).width;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.25);
    final compact = screenW < 1080;
    final dockHeight = (64.0 * textScale).roundToDouble();
    final gap = compact ? 4.0 : 10.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(compact ? 10 : 18, 0, compact ? 10 : 18, 12),
      child: Container(
        height: dockHeight,
        padding: EdgeInsets.symmetric(horizontal: compact ? 6 : 10),
        decoration: BoxDecoration(
          color: const Color(0xD1121823),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 24, offset: Offset(0, 8))],
        ),
        child: Row(
          children: [
            _DockButton(tooltip: 'Apps', icon: Icons.apps_rounded, onPressed: onToggleDrawer),
            if (!compact) ...[
              _DockButton(tooltip: 'Refresh devices', icon: controller.busy ? null : Icons.refresh_rounded, spinning: controller.busy, onPressed: onRefresh),
              _DockButton(tooltip: 'Mirror phone (view-only by default)', icon: Icons.screen_share_rounded, onPressed: onMirror),
            ],
            _DockButton(tooltip: 'Full Android desktop (DeX) - opens/focuses one desktop; apps launch inside it', icon: Icons.desktop_windows_rounded, onPressed: onDesktopMode),
            _DockButton(tooltip: 'Desktop settings', icon: Icons.settings_rounded, onPressed: onSettings),
            if (!compact) ...[
              _DockButton(tooltip: 'Pair wireless debugging', icon: Icons.qr_code_2_rounded, onPressed: onPair),
              _DockButton(tooltip: showLog ? 'Hide engine log' : 'Show engine log', icon: Icons.terminal_rounded, onPressed: onToggleLog),
            ] else
              PopupMenuButton<String>(
                tooltip: 'More tools',
                icon: const Icon(Icons.more_vert_rounded, color: Colors.white70, size: 20),
                onSelected: (value) {
                  switch (value) {
                    case 'refresh':
                      onRefresh();
                      break;
                    case 'mirror':
                      onMirror();
                      break;
                    case 'pair':
                      onPair();
                      break;
                    case 'log':
                      onToggleLog();
                      break;
                  }
                },
                itemBuilder: (context) => [
                  const PopupMenuItem(value: 'refresh', child: Text('Refresh devices')),
                  const PopupMenuItem(value: 'mirror', child: Text('Mirror phone')),
                  const PopupMenuItem(value: 'pair', child: Text('Pair wireless debugging')),
                  PopupMenuItem(value: 'log', child: Text(showLog ? 'Hide engine log' : 'Show engine log')),
                ],
              ),
            _DockButton(tooltip: 'Media', icon: Icons.graphic_eq_rounded, onPressed: onOpenMedia),
            _NotificationButton(count: controller.companion.notificationCount, onPressed: onOpenNotifications),
            SizedBox(width: gap),
            Container(width: 1, height: 34, color: Colors.white12),
            SizedBox(width: gap),
            // Android navigation for the focused app window. Injected per
            // display (input -d N), so it never touches the phone's own app.
            _DockButton(
              tooltip: focusedDisplayReady ? 'Back (focused app window)' : 'Back — focus an app window first',
              icon: Icons.arrow_back_rounded,
              onPressed: focusedDisplayReady ? () => controller.sendNavKey(AndroidKeycodes.back) : null,
            ),
            _DockButton(
              tooltip: focusedDisplayReady ? 'Home (focused app window)' : 'Home — focus an app window first',
              icon: Icons.home_rounded,
              onPressed: focusedDisplayReady ? () => controller.sendNavKey(AndroidKeycodes.home) : null,
            ),
            _DockButton(
              tooltip: focusedDisplayReady ? 'Recents (focused app window)' : 'Recents — focus an app window first',
              icon: Icons.layers_rounded,
              onPressed: focusedDisplayReady ? () => controller.sendNavKey(AndroidKeycodes.appSwitch) : null,
            ),
            _DockButton(
              tooltip: focusedDisplayReady
                  ? 'Paste PC clipboard into focused app (emoji/CJK safe)'
                  : 'Paste — focus an app window first',
              icon: Icons.content_paste_rounded,
              onPressed: focusedDisplayReady ? () => controller.pasteToFocusedWindow() : null,
            ),
            SizedBox(width: gap),
            Container(width: 1, height: 34, color: Colors.white12),
            SizedBox(width: gap),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final window in windows)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: _WindowChip(
                          label: friendlyLabel(window.package ?? 'app'),
                          detail: window.virtualDisplayId == null ? 'Starting…' : 'Display ${window.virtualDisplayId}',
                          iconBytes: window.package == null ? null : AppIconService.instance.getIconBytes(window.package!),
                          focused: controller.focusedWindowId == window.id,
                          onTap: () => controller.setFocusedWindow(window.id),
                          onClose: () => onCloseWindow(window),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            _NetworkStatus(controller: controller),
            const SizedBox(width: 8),
            _TrayStatus(controller: controller),
            const SizedBox(width: 10),
            _BatteryStatus(controller: controller),
            if (controller.companionError != null) ...[
              const SizedBox(width: 8),
              Tooltip(message: controller.companionError!, child: const Icon(Icons.sync_problem_rounded, color: Color(0xFFFFC766), size: 20)),
            ] else if (!controller.companion.connected && controller.selected != null) ...[
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Companion offline — tap to open it on the device',
                onPressed: controller.openCompanionApp,
                icon: const Icon(Icons.link_off_rounded, color: Color(0xFFFFC766), size: 20),
              ),
            ],
            const SizedBox(width: 10),
            const _DockClock(),
          ],
        ),
      ),
    );
  }
}

/// Self-ticking dock clock: isolates the 1 Hz rebuild from the rest of the
/// shell.
class _DockClock extends StatefulWidget {
  const _DockClock();

  @override
  State<_DockClock> createState() => _DockClockState();
}

class _DockClockState extends State<_DockClock> {
  DateTime _now = DateTime.now();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _scheduleNextTick();
  }

  void _scheduleNextTick() {
    final now = DateTime.now();
    // Dock clock displays HH:MM, so align ticks to minute boundaries rather
    // than forcing a full frame every second.
    final delayMs = math.max(1000, (60 - now.second) * 1000 - now.millisecond + 20);
    _timer = Timer(Duration(milliseconds: delayMs), () {
      if (!mounted) return;
      setState(() => _now = DateTime.now());
      _scheduleNextTick();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static String _two(int value) => value.toString().padLeft(2, '0');
  static const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  @override
  Widget build(BuildContext context) {
    final now = _now;
    return Text(
      '${_two(now.hour)}:${_two(now.minute)}  ${_weekdays[(now.weekday - 1).clamp(0, 6)]}, ${now.month}/${now.day}',
      style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
    );
  }
}

class _DockButton extends StatelessWidget {
  const _DockButton({required this.tooltip, this.icon, required this.onPressed, this.spinning = false});

  final String tooltip;
  final IconData? icon;
  final FutureOr<void> Function()? onPressed;
  final bool spinning;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed == null ? null : () => onPressed!(),
      icon: spinning
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
          : Icon(icon, color: Colors.white, size: 22),
    );
  }
}

class _WindowChip extends StatelessWidget {
  const _WindowChip({
    required this.label,
    required this.detail,
    required this.onClose,
    this.iconBytes,
    this.onTap,
    this.focused = false,
  });

  final String label;
  final String detail;
  final VoidCallback onClose;
  final Uint8List? iconBytes;
  final VoidCallback? onTap;
  final bool focused;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '$label\n$detail\nClick chip to focus, X to close',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(11),
          child: Container(
            height: 38,
            constraints: const BoxConstraints(maxWidth: 150),
            padding: const EdgeInsets.only(left: 10, right: 4),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: focused ? 0.18 : 0.09),
              borderRadius: BorderRadius.circular(11),
              border: focused ? Border.all(color: const Color(0xFF7CC4FF)) : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (iconBytes != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: Image.memory(
                      iconBytes!,
                      width: 18,
                      height: 18,
                      errorBuilder: (_, _, _) => const Icon(Icons.android_rounded, color: Color(0xFF7CC4FF), size: 18),
                    ),
                  )
                else
                  const Icon(Icons.android_rounded, color: Color(0xFF7CC4FF), size: 18),
                const SizedBox(width: 6),
                Flexible(child: Text(label, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 12))),
                const SizedBox(width: 3),
                InkWell(
                  onTap: onClose,
                  borderRadius: BorderRadius.circular(9),
                  child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.close_rounded, size: 15, color: Colors.white70)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NetworkStatus extends StatelessWidget {
  const _NetworkStatus({required this.controller});

  final DexController controller;

  @override
  Widget build(BuildContext context) {
    final companion = controller.companion;
    final wifiIcon = companion.airplane
        ? Icons.airplanemode_active_rounded
        : companion.wifi
            ? Icons.wifi_rounded
            : Icons.wifi_off_rounded;
    final parts = <String>[
      if (companion.airplane) 'Airplane mode',
      if (companion.wifi) companion.wifiName.isEmpty ? 'Wi‑Fi on' : companion.wifiName else 'Wi‑Fi off',
      if (companion.bluetooth) companion.bluetoothName.isEmpty ? 'Bluetooth on' : 'BT ${companion.bluetoothName}',
      if (companion.mute) 'Muted',
    ];
    return Tooltip(
      message: parts.isEmpty ? 'Device radios unknown until companion connects' : parts.join('\n'),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(wifiIcon, color: companion.wifi || companion.airplane ? const Color(0xFFB9E8FF) : Colors.white38, size: 18),
          if (companion.bluetooth) ...[
            const SizedBox(width: 4),
            const Icon(Icons.bluetooth_rounded, color: Color(0xFF7CC4FF), size: 16),
          ],
          if (companion.mute) ...[
            const SizedBox(width: 4),
            const Icon(Icons.volume_off_rounded, color: Color(0xFFFFC766), size: 16),
          ],
        ],
      ),
    );
  }
}

class _ReconnectOverlay extends StatelessWidget {
  const _ReconnectOverlay({required this.controller, required this.onRetry, required this.onOpenCompanion});

  final DexController controller;
  final Future<void> Function() onRetry;
  final Future<void> Function() onOpenCompanion;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: SizedBox(
        width: 640,
        child: FrostedPanel(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
          radius: 22,
          child: Row(
            children: [
              Icon(
                controller.reconnectPhase == 'failed' ? Icons.link_off_rounded : Icons.sync_rounded,
                color: const Color(0xFFFFC766),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      controller.reconnectPhase == 'failed' ? 'Companion disconnected' : 'Reconnecting companion…',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      controller.reconnectMessage.isEmpty
                          ? 'App windows stay available. Notifications and media return after reconnect.'
                          : controller.reconnectMessage,
                      style: const TextStyle(color: Colors.white70, fontSize: 12, height: 1.3),
                    ),
                  ],
                ),
              ),
              TextButton(onPressed: onOpenCompanion, child: const Text('Open')),
              FilledButton(onPressed: onRetry, child: const Text('Retry')),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrayStatus extends StatelessWidget {
  const _TrayStatus({required this.controller});

  final DexController controller;

  @override
  Widget build(BuildContext context) {
    final model = controller.selected?.model ?? 'Not connected';
    final connected = controller.selected != null;
    return Tooltip(
      message: controller.companion.connected ? '$model\nCompanion connected' : model,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(connected ? Icons.usb_rounded : Icons.usb_off_rounded, color: connected ? const Color(0xFF7CFFB2) : Colors.white38, size: 19),
          const SizedBox(width: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 150),
            child: Text(model, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ),
        ],
      ),
    );
  }
}

class _BatteryStatus extends StatelessWidget {
  const _BatteryStatus({required this.controller});

  final DexController controller;

  @override
  Widget build(BuildContext context) {
    final battery = controller.companion.batteryPercentage;
    final charging = controller.companion.batteryCharging;
    final icon = charging
        ? Icons.battery_charging_full_rounded
        : battery < 0
            ? Icons.battery_unknown_rounded
            : battery <= 10
                ? Icons.battery_alert_rounded
                : battery <= 35
                    ? Icons.battery_2_bar_rounded
                    : battery <= 70
                        ? Icons.battery_4_bar_rounded
                        : Icons.battery_full_rounded;
    return Tooltip(
      message: battery < 0 ? 'Battery unknown' : 'Battery $battery%',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: battery >= 0 && battery <= 10 ? const Color(0xFFFF9B9B) : const Color(0xFFB9E8FF), size: 20),
          const SizedBox(width: 3),
          Text(battery < 0 ? '--' : '$battery%', style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ],
      ),
    );
  }
}

class _NotificationButton extends StatelessWidget {
  const _NotificationButton({required this.count, required this.onPressed});

  final int count;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        IconButton(
          tooltip: 'Notifications',
          onPressed: onPressed,
          icon: const Icon(Icons.notifications_rounded, color: Colors.white, size: 22),
        ),
        if (count > 0)
          Positioned(
            right: 1,
            top: 1,
            child: Container(
              constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
              padding: const EdgeInsets.symmetric(horizontal: 5),
              decoration: const BoxDecoration(color: Color(0xFFFF5252), shape: BoxShape.circle),
              alignment: Alignment.center,
              child: Text(count > 99 ? '99+' : '$count', style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
            ),
          ),
      ],
    );
  }
}

class _EngineLogPanel extends StatelessWidget {
  const _EngineLogPanel({required this.controller});

  final DexController controller;

  @override
  Widget build(BuildContext context) {
    final lines = controller.engineLog();
    return Container(
      height: 145,
      margin: const EdgeInsets.fromLTRB(18, 0, 18, 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: const Color(0xE60B111A), borderRadius: BorderRadius.circular(16), border: Border.all(color: Colors.white12)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Text('Engine log', style: TextStyle(color: Colors.white70, fontWeight: FontWeight.w700, fontSize: 12)),
              const Spacer(),
              Text('${controller.openWindows.length} app window(s)', style: const TextStyle(color: Colors.white38, fontSize: 12)),
            ],
          ),
          const SizedBox(height: 5),
          Expanded(
            child: SingleChildScrollView(
              reverse: true,
              child: SelectableText(
                lines.isEmpty ? '(empty — launch an app to see scrcpy output)' : lines.join('\n'),
                style: const TextStyle(color: Color(0xFFAAB6C6), fontFamily: 'monospace', fontSize: 11),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
