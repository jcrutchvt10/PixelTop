import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../src/app_data_paths.dart';
import '../src/desktop_settings_service.dart';
import '../src/dex_controller.dart';
import '../src/win32_file_dialog.dart';
import '../src/win32_window_service.dart';
import 'desktop_widgets.dart';
import 'dialogs.dart';

class SettingsDialog extends StatefulWidget {
  const SettingsDialog({super.key, required this.controller});

  final DexController controller;

  static Future<void> show(BuildContext context, DexController controller) {
    return showDialog<void>(
      context: context,
      builder: (_) => SettingsDialog(controller: controller),
    );
  }

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  int _selectedTab = 0;
  bool _showAuthToken = false;
  final _customWallpaperController = TextEditingController();

  DexController get controller => widget.controller;
  DesktopSettingsService get settings => DesktopSettingsService.instance;

  @override
  void initState() {
    super.initState();
    _customWallpaperController.text = settings.customImagePath ?? '';
  }

  @override
  void dispose() {
    _customWallpaperController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final compact = screen.width < 820;
    final maxW = math.min(880.0, math.max(520.0, screen.width - 48));
    final maxH = math.min(620.0, math.max(380.0, screen.height - 48));
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: EdgeInsets.symmetric(horizontal: compact ? 16 : 40, vertical: compact ? 16 : 32),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxW, maxHeight: maxH),
        child: ListenableBuilder(
          listenable: Listenable.merge([controller, controller.companion, settings]),
          builder: (context, _) => FrostedPanel(
            padding: EdgeInsets.zero,
            radius: 24,
            glassOpacity: settings.glassOpacity,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildSidebar(compact: compact),
                const VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: Colors.white12,
                ),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.all(compact ? 18 : 28),
                    child: _buildContent(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidebar({bool compact = false}) {
    const tabs = [
      (Icons.phone_android_rounded, 'Device'),
      (Icons.palette_rounded, 'Personalization'),
      (Icons.volume_up_rounded, 'Audio & Volume'),
      (Icons.tune_rounded, 'Engine & Display'),
      (Icons.security_rounded, 'Permissions'),
      (Icons.info_outline_rounded, 'About'),
    ];

    return Container(
      width: compact ? 176 : 220,
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 12),
      // Transparent Material so the ListTiles paint ink/selection above the
      // frosted panel instead of being hidden by its DecoratedBox.
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 12, bottom: 20),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: const Color(0xFF0A7280),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(
                      Icons.settings_rounded,
                      size: 20,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 10),
                  const Text(
                    'Settings',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
            for (var i = 0; i < tabs.length; i++)
              ListTile(
                dense: true,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                selected: _selectedTab == i,
                selectedTileColor: Colors.white.withValues(alpha: 0.12),
                leading: Icon(
                  tabs[i].$1,
                  size: 20,
                  color: _selectedTab == i
                      ? const Color(0xFF7CC4FF)
                      : Colors.white70,
                ),
                title: Text(
                  tabs[i].$2,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: _selectedTab == i
                        ? FontWeight.w600
                        : FontWeight.normal,
                    color: _selectedTab == i ? Colors.white : Colors.white70,
                  ),
                ),
                onTap: () => setState(() => _selectedTab = i),
              ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: FilledButton.tonalIcon(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, size: 16),
                label: const Text('Close'),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white10,
                  foregroundColor: Colors.white70,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent() {
    switch (_selectedTab) {
      case 0:
        return _buildDeviceTab();
      case 1:
        return _buildPersonalizationTab();
      case 2:
        return _buildAudioTab();
      case 3:
        return _buildEngineTab();
      case 4:
        return _buildPermissionsTab();
      case 5:
        return _buildAboutTab();
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _checkRow(bool ok, String label, String detail) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Icon(
            ok ? Icons.check_circle_rounded : Icons.cancel_rounded,
            size: 18,
            color: ok ? const Color(0xFF65C18C) : const Color(0xFFFF8B8B),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 13))),
          Flexible(
            child: Text(detail,
                textAlign: TextAlign.end, style: const TextStyle(color: Colors.white54, fontSize: 11)),
          ),
        ],
      ),
    );
  }

  /// First-run-style health checklist: every subsystem the shell needs,
  /// with the failing one named instead of a silent dead keyboard etc.
  Widget _setupChecklist() {
    final c = controller;
    final bridge = Win32WindowService.keyboardBridgeStatus;
    return Card(
      color: Colors.white.withValues(alpha: 0.06),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Colors.white12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Setup checklist',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Colors.white)),
            const SizedBox(height: 8),
            _checkRow(c.engine != null, 'Engine (scrcpy fork)', c.engine?.directory ?? (c.engineError ?? 'not found')),
            _checkRow(c.selected != null, 'Device attached (adb)', c.selected?.model ?? 'none'),
            _checkRow(c.tunnelReady, 'Companion tunnel (adb reverse :18765)', c.tunnelReady ? 'ready' : 'pending'),
            _checkRow(
              c.companion.connected,
              'Companion connected',
              c.companion.connected ? (c.companion.deviceModel.isEmpty ? 'connected' : c.companion.deviceModel) : 'open the companion app on the phone',
            ),
            _checkRow(
              bridge.contains('installed') && !bridge.contains('NOT INSTALLED'),
              'Keyboard bridge',
              bridge,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDeviceTab() {
    final dev = controller.selected;
    final model = dev?.model ?? 'No device connected';
    final id = dev?.device.id ?? '--';
    final isOnline = dev?.device.isReady ?? false;
    final bat = controller.companion.batteryPercentage;
    final charging = controller.companion.batteryCharging;

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _setupChecklist(),
          const SizedBox(height: 24),
          const Text(
            'Connected Device',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 16),
          Card(
            color: Colors.white.withValues(alpha: 0.06),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: const BorderSide(color: Colors.white12),
            ),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                children: [
                  Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: const Color(0xFF2D9D56).withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: const Icon(
                          Icons.smartphone_rounded,
                          size: 28,
                          color: Color(0xFF65C18C),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              model,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Serial: $id  •  State: ${isOnline ? "Online" : "Offline"}',
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.white60,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: isOnline
                              ? const Color(0x332D9D56)
                              : const Color(0x33E62117),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          isOnline ? 'CONNECTED' : 'OFFLINE',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: isOnline
                                ? const Color(0xFF74DF9A)
                                : const Color(0xFFFF8B8B),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const Divider(height: 24, color: Colors.white10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _metricChip(
                        Icons.battery_charging_full_rounded,
                        'Battery',
                        bat >= 0
                            ? '$bat%${charging ? " (Charging)" : ""}'
                            : '--',
                      ),
                      _metricChip(
                        Icons.wifi_rounded,
                        'Wi‑Fi',
                        !controller.companion.wifi
                            ? 'Off'
                            : (controller.companion.wifiName.isNotEmpty
                                ? controller.companion.wifiName
                                : 'On'),
                      ),
                      _metricChip(
                        Icons.hub_rounded,
                        'Tunnel',
                        controller.tunnelReady ? 'Port 18765' : 'Inactive',
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),
          const Text(
            'Wireless Debugging & Tools',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 12),
          if (controller.deviceRooted) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: controller.busy ? null : () => unawaited(controller.installKernelSuModule()),
                    icon: const Icon(Icons.admin_panel_settings_rounded, size: 18),
                    label: const Text('Install KernelSU AndroidDesktopWM Module'),
                  ),
                  OutlinedButton.icon(
                    onPressed: controller.busy ? null : () => unawaited(controller.enableTailscaleAdb()),
                    icon: const Icon(Icons.hub_rounded, size: 18),
                    label: const Text('Enable Tailscale Direct ADB (:5555)'),
                  ),
                ],
              ),
            ),
          ],
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              OutlinedButton.icon(
                onPressed: () async {
                  final services = await controller.discoverWirelessTargets();
                  if (!mounted) return;
                  final pair = await showPairDialog(context, services: services);
                  if (pair != null && pair.hostPort.isNotEmpty && pair.code.isNotEmpty) {
                    await controller.pairWireless(pair.hostPort, pair.code);
                  }
                },
                icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                label: const Text('Pair Wireless Device'),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  final services = await controller.discoverWirelessTargets();
                  if (!mounted) return;
                  final addr = await showConnectDialog(context, services: services);
                  if (addr != null && addr.isNotEmpty) {
                    await controller.connectWireless(addr);
                  }
                },
                icon: const Icon(Icons.wifi_rounded, size: 18),
                label: const Text('Connect Wi‑Fi IP'),
              ),
              OutlinedButton.icon(
                onPressed: () => controller.refreshDevices(manual: true),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Refresh ADB Devices'),
              ),
              FilledButton.icon(
                onPressed: () =>
                    controller.launchPackage('com.android.settings'),
                icon: const Icon(Icons.settings_suggest_rounded, size: 18),
                label: const Text('Open Android Settings App'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPersonalizationTab() {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Personalization',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'Wallpaper Style',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final preset in WallpaperPreset.values)
                if (preset != WallpaperPreset.custom)
                  ChoiceChip(
                    label: Text(preset.label),
                    selected: settings.wallpaperPreset == preset,
                    onSelected: (selected) {
                      if (selected) {
                        settings.update(preset: preset);
                        setState(() {});
                      }
                    },
                    avatar: Container(
                      width: 16,
                      height: 16,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: preset.colors.map((c) => Color(c)).toList(),
                        ),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
            ],
          ),
          const SizedBox(height: 24),
          const Text(
            'Custom Wallpaper Image File',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _customWallpaperController,
                  decoration: InputDecoration(
                    hintText: 'C:\\path\\to\\wallpaper.png or .jpg',
                    hintStyle: const TextStyle(color: Colors.white38),
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.08),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                  ),
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: () async {
                  final picked = await Win32FileDialog.pickImageAsync(
                    title: 'Choose a wallpaper',
                    ownerHwnd: Win32WindowService.findHostWindow(),
                  );
                  if (!mounted || picked == null) return;
                  _customWallpaperController.text = picked;
                  await settings.update(preset: WallpaperPreset.custom, customPath: picked);
                  if (mounted) setState(() {});
                },
                icon: const Icon(Icons.folder_open_rounded, size: 18),
                label: const Text('Browse…'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: () {
                  final path = _customWallpaperController.text.trim();
                  if (path.isNotEmpty && File(path).existsSync()) {
                    settings.update(
                      preset: WallpaperPreset.custom,
                      customPath: path,
                    );
                    setState(() {});
                  }
                },
                child: const Text('Apply File'),
              ),
            ],
          ),
          const SizedBox(height: 28),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Frosted Glass Opacity: ${(settings.glassOpacity * 100).round()}%',
                      style: const TextStyle(fontSize: 14, color: Colors.white),
                    ),
                    Slider(
                      value: settings.glassOpacity,
                      min: 0.50,
                      max: 0.98,
                      divisions: 12,
                      onChanged: (val) {
                        settings.update(opacity: val);
                        setState(() {});
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 24),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Desktop Icon Size: ${(settings.iconScale * 100).round()}%',
                      style: const TextStyle(fontSize: 14, color: Colors.white),
                    ),
                    Slider(
                      value: settings.iconScale,
                      min: 0.80,
                      max: 1.30,
                      divisions: 10,
                      onChanged: (val) {
                        settings.update(scale: val);
                        setState(() {});
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAudioTab() {
    final companion = controller.companion;
    final musicStream = companion.volumes['music'];
    final vol = musicStream?.current ?? 0;
    final maxVol = (musicStream?.max ?? 25) > 0 ? (musicStream?.max ?? 25) : 25;

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Audio & Volume',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 16),
          Card(
            color: Colors.white.withValues(alpha: 0.06),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.music_note_rounded,
                        color: Color(0xFF7CC4FF),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'Media Volume: $vol / $maxVol',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Slider(
                    value: vol.clamp(0, maxVol).toDouble(),
                    min: 0,
                    max: maxVol.toDouble(),
                    divisions: maxVol > 0 ? maxVol : 1,
                    onChanged: (val) => controller.setMusicVolume(val.round()),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          const Text(
            'Audio Streaming Engine',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'scrcpy forwards device audio in real-time over the USB/Wi-Fi tunnel using direct low-latency Opus/AAC streaming to your PC sound output (Embedded window mode; Texture mode forwards video only).',
            style: TextStyle(fontSize: 13, color: Colors.white70),
          ),
        ],
      ),
    );
  }

  Widget _buildEngineTab() {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Display & Engine Settings',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'Android UI Scale (Virtual Display Density)',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 6),
          Builder(
            builder: (context) {
              final dpr = MediaQuery.devicePixelRatioOf(context);
              final pct = (dpr * 100).round();
              final autoDpi = autoDpiForHostDpr(dpr, scaleFactor: settings.androidScaleFactor);
              return Text(
                'Auto (recommended) matches your Windows monitor DPI live ($pct% -> $autoDpi dpi) and updates automatically when moved between monitors. Resizing a window reflows Android apps instead of zooming them.',
                style: const TextStyle(fontSize: 12, color: Colors.white60),
              );
            },
          ),
          const SizedBox(height: 10),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: DesktopSettingsService.densityAuto, label: Text('Auto (DPI)')),
              ButtonSegment(value: DesktopSettingsService.densityMatchPhone, label: Text('Match phone')),
              ButtonSegment(value: 160, label: Text('100%')),
              ButtonSegment(value: 240, label: Text('150%')),
              ButtonSegment(value: 320, label: Text('200%')),
              ButtonSegment(value: 480, label: Text('300%')),
            ],
            selected: {
              const {
                DesktopSettingsService.densityAuto,
                DesktopSettingsService.densityMatchPhone,
                160,
                240,
                320,
                480,
              }.contains(settings.displayDensity)
                  ? settings.displayDensity
                  : DesktopSettingsService.densityAuto,
            },
            onSelectionChanged: (set) {
              settings.update(density: set.first);
              unawaited(controller.applyDensityToOpenWindows());
              setState(() {});
            },
          ),
          if (settings.displayDensity == DesktopSettingsService.densityAuto) ...[
            const SizedBox(height: 14),
            Text(
              'Android Auto-DPI Fine-Tune (${(settings.androidScaleFactor * 100).round()}%)',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white),
            ),
            Slider(
              value: settings.androidScaleFactor,
              min: 0.75,
              max: 1.5,
              divisions: 15,
              label: '${(settings.androidScaleFactor * 100).round()}%',
              onChanged: (v) {
                settings.update(androidScaleFactor: v);
                unawaited(controller.applyDensityToOpenWindows());
                setState(() {});
              },
            ),
          ],
          const SizedBox(height: 14),
          Text(
            'Desktop Shell UI Scale (${(settings.uiScale * 100).round()}%)',
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Colors.white),
          ),
          const SizedBox(height: 4),
          const Text(
            'Fine-tunes Flutter desktop chrome and text size on top of Windows DPI scaling.',
            style: TextStyle(fontSize: 12, color: Colors.white60),
          ),
          Slider(
            value: settings.uiScale,
            min: 0.85,
            max: 1.25,
            divisions: 8,
            label: '${(settings.uiScale * 100).round()}%',
            onChanged: (v) {
              settings.update(uiScale: v);
              setState(() {});
            },
          ),
          const SizedBox(height: 16),
          const Text(
            'Mouse Wheel Speed',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Colors.white),
          ),
          const SizedBox(height: 6),
          const Text(
            'How far one wheel notch scrolls. Texture windows glide smoothly between notches; embedded windows apply it at launch once the bundled engine is rebuilt with the scroll-step patch.',
            style: TextStyle(fontSize: 12, color: Colors.white60),
          ),
          Slider(
            value: settings.scrollSpeed,
            min: 0.1,
            max: 2.0,
            divisions: 38,
            label: '${(settings.scrollSpeed * 100).round()}%',
            onChanged: (v) {
              settings.update(scrollSpeed: v);
              setState(() {});
            },
          ),
          const SizedBox(height: 24),
          const Text(
            'Virtual Display Resolution',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Higher resolutions look sharper on large monitors; 1080p is a good Pixel 9 Pro XL desktop default.',
            style: TextStyle(fontSize: 12, color: Colors.white60),
          ),
          const SizedBox(height: 10),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: '1024x640', label: Text('1024×640')),
              ButtonSegment(value: '1600x900', label: Text('1600×900')),
              ButtonSegment(value: '1920x1080', label: Text('1920×1080')),
              ButtonSegment(value: '2560x1440', label: Text('2560×1440')),
            ],
            selected: {
              const {'1024x640', '1600x900', '1920x1080', '2560x1440'}.contains('${settings.displayWidth}x${settings.displayHeight}')
                  ? '${settings.displayWidth}x${settings.displayHeight}'
                  : '1024x640'
            },
            onSelectionChanged: (set) {
              final parts = set.first.split('x');
              settings.update(width: int.tryParse(parts[0]), height: int.tryParse(parts[1]));
              setState(() {});
            },
          ),
          const SizedBox(height: 24),
          const Text(
            'App Window Rendering',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Texture (default) decodes the stream in-process into Flutter textures — same phone-parallel behavior, no native child windows, no SetParent/focus hooks. Embedded reuses native scrcpy windows docked into the shell and remains as a diagnostic fallback. Applies to newly launched windows.',
            style: TextStyle(fontSize: 12, color: Colors.white60),
          ),
          const SizedBox(height: 10),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'texture', label: Text('Texture (default)')),
              ButtonSegment(value: 'embedded', label: Text('Embedded (native)')),
            ],
            selected: {settings.renderMode},
            onSelectionChanged: (set) {
              settings.update(renderMode: set.first);
              setState(() {});
            },
          ),
          const SizedBox(height: 24),
          const Text(
            'Video Bitrate',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 10),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'auto', label: Text('Auto')),
              ButtonSegment(value: '8M', label: Text('8 Mbps')),
              ButtonSegment(value: '16M', label: Text('16 Mbps')),
              ButtonSegment(value: '24M', label: Text('24 Mbps')),
            ],
            selected: {settings.scrcpyBitrate},
            onSelectionChanged: (set) {
              settings.update(bitrate: set.first);
              setState(() {});
            },
          ),
          const SizedBox(height: 6),
          const Text(
            'Auto picks 8–16 Mbps from the virtual display size.',
            style: TextStyle(fontSize: 12, color: Colors.white60),
          ),
          const SizedBox(height: 24),
          const Text(
            'Video Codec',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 10),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'auto', label: Text('Auto (Pixel 9 HEVC)')),
              ButtonSegment(value: 'h264', label: Text('H.264')),
              ButtonSegment(value: 'h265', label: Text('H.265')),
              ButtonSegment(value: 'av1', label: Text('AV1')),
            ],
            selected: {settings.videoCodec},
            onSelectionChanged: (set) {
              settings.update(codec: set.first);
              setState(() {});
            },
          ),
          const SizedBox(height: 24),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: settings.audioEnabled,
            title: const Text('Forward device audio', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
            subtitle: const Text('Streams Android audio over scrcpy. Disable if audio capture causes launch failures.', style: TextStyle(color: Colors.white60, fontSize: 12)),
            onChanged: (value) {
              settings.update(audio: value);
              setState(() {});
            },
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: settings.applyWindowingPolicy,
            title: const Text('Apply windowing policy on device', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
            subtitle: const Text('Sets global wm/display settings for better virtual-display behavior. Turn off to avoid changing normal phone behavior.', style: TextStyle(color: Colors.white60, fontSize: 12)),
            onChanged: (value) {
              settings.update(windowingPolicy: value);
              setState(() {});
            },
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: controller.busy ? null : () async {
                await controller.restoreDeviceWindowingDefaults();
                if (mounted) setState(() {});
              },
              icon: const Icon(Icons.settings_backup_restore_rounded, size: 18),
              label: const Text('Restore device windowing defaults'),
            ),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: settings.restorePreviousSession,
            title: const Text('Restore previous app windows on connect', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
            subtitle: const Text('Reopens the last launched Android app packages when a device reconnects.', style: TextStyle(color: Colors.white60, fontSize: 12)),
            onChanged: (value) {
              settings.update(restoreSession: value);
              setState(() {});
            },
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: settings.mirrorViewOnly,
            title: const Text('Mirror phone view-only', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
            subtitle: const Text('Recommended while the phone is in use: view-only mirror never injects input on the phone display. Turn off to control the phone from the mirror window.', style: TextStyle(color: Colors.white60, fontSize: 12)),
            onChanged: (value) {
              settings.update(mirror: value);
              setState(() {});
            },
          ),
          const SizedBox(height: 16),
          const Text(
            'Phone coexistence',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Colors.white),
          ),
          const SizedBox(height: 6),
          const Text(
            'App windows never force-stop apps and closing a window returns the app to the phone. Clipboard is not auto-synced while the phone is in use; paste your PC clipboard into a focused app window with Ctrl+Shift+V.',
            style: TextStyle(fontSize: 12, color: Colors.white60, height: 1.4),
          ),
          const SizedBox(height: 16),
          const Text(
            'Render Fit Mode',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 10),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(
                value: 'stretched',
                label: Text('Stretched (Edge-to-Edge)'),
              ),
              ButtonSegment(
                value: 'letterbox',
                label: Text('Letterbox (Aspect Fit)'),
              ),
            ],
            selected: {settings.scrcpyRenderFit},
            onSelectionChanged: (set) {
              settings.update(renderFit: set.first);
              setState(() {});
            },
          ),
          const SizedBox(height: 24),
          const Text(
            'On-Screen Keyboard (IME)',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 10),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'hide', label: Text('Hidden (Desktop)')),
              ButtonSegment(value: 'local', label: Text('In App Window')),
              ButtonSegment(value: 'fallback', label: Text('On Phone')),
            ],
            selected: {settings.imePolicy},
            onSelectionChanged: (set) {
              settings.update(ime: set.first);
              setState(() {});
            },
          ),
          const SizedBox(height: 6),
          const Text(
            'Hidden keeps the Android soft keyboard from popping up inside app windows - type with your PC keyboard. Applies to newly launched app windows.',
            style: TextStyle(fontSize: 12, color: Colors.white60),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: settings.launchInDesktop,
            title: const Text('Launch apps in the full desktop', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
            subtitle: const Text('Tapping an app opens it inside one shared DeX-style Android desktop instead of a separate window per app. Default off: apps open as individual windows; turn on for the single-desktop (DeX) experience.', style: TextStyle(color: Colors.white60, fontSize: 12)),
            onChanged: (value) {
              settings.update(launchDesktop: value);
              setState(() {});
            },
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: settings.uhidInput,
            title: const Text('UHID keyboard & mouse (experimental)', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
            subtitle: const Text('Delivers PC keystrokes and pointer as a real HID device - better for CJK composition, right-click menus and modifiers. Not scoped to one display: while an Android window has focus, keys reach it. Android window focus still required. Applies to newly launched windows.', style: TextStyle(color: Colors.white60, fontSize: 12)),
            onChanged: (value) {
              settings.update(uhid: value);
              setState(() {});
            },
          ),
        ],
      ),
    );
  }

  Widget _buildPermissionsTab() {
    final comp = controller.companion;
    final connected = comp.connected;
    final permLevel = comp.permissionLevel;
    final permMsg = comp.permissionMessage;

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Permissions & Companion Health',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 16),
          Card(
            color: Colors.white.withValues(alpha: 0.06),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        connected
                            ? Icons.check_circle_rounded
                            : Icons.error_rounded,
                        color: connected
                            ? const Color(0xFF65C18C)
                            : const Color(0xFFFF9B9B),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        connected
                            ? 'Companion WebSocket Connected'
                            : 'Companion Disconnected',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Port: 18765  •  Model: ${comp.deviceModel.isEmpty ? (controller.selected?.model ?? "Unknown") : comp.deviceModel}',
                    style: const TextStyle(fontSize: 13, color: Colors.white70),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: permLevel == 'success'
                          ? const Color(0x222D9D56)
                          : const Color(0x22E85D3D),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          permLevel == 'success'
                              ? Icons.verified_user_rounded
                              : Icons.warning_rounded,
                          size: 20,
                          color: permLevel == 'success'
                              ? const Color(0xFF74DF9A)
                              : const Color(0xFFFFC766),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            permMsg.isNotEmpty
                                ? permMsg
                                : (connected
                                      ? 'Permissions operational'
                                      : 'Waiting for connection'),
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: settings.autoSetupCompanion,
            title: const Text('Auto-prepare companion', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
            subtitle: const Text('Grants notification access, allows notifications and exempts the bridge from battery saving via adb — no taps needed on the phone. Turn off if you prefer to grant permissions yourself.', style: TextStyle(color: Colors.white60, fontSize: 12)),
            onChanged: (value) {
              settings.update(autoSetup: value);
              setState(() {});
            },
          ),
          const SizedBox(height: 12),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: settings.useRootFallback,
            title: const Text('Root fallback (rooted devices)', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
            subtitle: const Text('Optional accelerator only. The unprivileged adb-shell path always runs first; if it FAILS and `su` is available, retry the same command as root. Nothing requires root. Default off.', style: TextStyle(color: Colors.white60, fontSize: 12)),
            onChanged: (value) {
              settings.update(rootFallback: value);
              setState(() {});
            },
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            children: [
              FilledButton.icon(
                onPressed: () => controller.openCompanionApp(),
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
                label: const Text('Open Companion App on Device'),
              ),
              OutlinedButton.icon(
                onPressed: () => controller.reconnectCompanion(),
                icon: const Icon(Icons.sync_rounded, size: 18),
                label: const Text('Reconnect Companion Service'),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Card(
            color: Colors.white.withValues(alpha: 0.06),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Companion Auth Token',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Colors.white),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Auto-delivered to the companion over ADB. Copy only when pairing manually; rotate if compromised.',
                    style: TextStyle(fontSize: 12, color: Colors.white60),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: SelectableText(
                          settings.companionAuthToken.isEmpty
                              ? '(disabled)'
                              : (_showAuthToken
                                  ? settings.companionAuthToken
                                  : '•' * settings.companionAuthToken.length),
                          style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: Colors.white),
                        ),
                      ),
                      IconButton(
                        tooltip: _showAuthToken ? 'Hide token' : 'Show token',
                        icon: Icon(_showAuthToken ? Icons.visibility_off_rounded : Icons.visibility_rounded, size: 18),
                        onPressed: () => setState(() => _showAuthToken = !_showAuthToken),
                      ),
                      IconButton(
                        tooltip: 'Copy token',
                        icon: const Icon(Icons.copy_rounded, size: 18),
                        onPressed: settings.companionAuthToken.isEmpty
                            ? null
                            : () async {
                                final messenger = ScaffoldMessenger.of(context);
                                await Clipboard.setData(ClipboardData(text: settings.companionAuthToken));
                                if (mounted) {
                                  messenger.showSnackBar(const SnackBar(content: Text('Auth token copied')));
                                }
                              },
                      ),
                      const SizedBox(width: 6),
                      OutlinedButton.icon(
                        onPressed: () => controller.rotateCompanionAuthToken(),
                        icon: const Icon(Icons.vpn_key_rounded, size: 16),
                        label: const Text('Rotate'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAboutTab() {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: const Color(0xFF0A7280),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.desktop_windows_rounded,
                  color: Colors.white,
                  size: 24,
                ),
              ),
              const SizedBox(width: 14),
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Android Desktop',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  Text(
                    'Version 1.0.0 (Clean-room Implementation)',
                    style: TextStyle(fontSize: 12, color: Colors.white60),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 24),
          const Text(
            'Android Desktop is an independent, clean-room desktop shell for Android devices running on Windows. It connects via ADB and utilizes scrcpy/FFmpeg display pipelines with native Win32 window management.',
            style: TextStyle(fontSize: 13, color: Colors.white70, height: 1.5),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              OutlinedButton.icon(
                onPressed: () => showShortcutsDialog(context),
                icon: const Icon(Icons.keyboard_rounded, size: 18),
                label: const Text('Keyboard shortcuts'),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final text = controller.buildDiagnostics();
                  await Clipboard.setData(ClipboardData(text: text));
                  if (!mounted) return;
                  messenger.showSnackBar(const SnackBar(content: Text('Diagnostics copied to clipboard')));
                },
                icon: const Icon(Icons.copy_all_rounded, size: 18),
                label: const Text('Copy diagnostics'),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final text = controller.buildDiagnostics();
                  final file = AppDataPaths.diagnostics(DateTime.now().millisecondsSinceEpoch);
                  await file.writeAsString(text);
                  if (!mounted) return;
                  messenger.showSnackBar(SnackBar(content: Text('Diagnostics saved: ${file.path}')));
                },
                icon: const Icon(Icons.save_alt_rounded, size: 18),
                label: const Text('Save diagnostics'),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const Text(
            'Technologies & Licenses',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            '• Flutter Desktop (BSD-3-Clause)',
            style: TextStyle(fontSize: 12, color: Colors.white60),
          ),
          const Text(
            '• scrcpy v5.0.1 (Apache 2.0)',
            style: TextStyle(fontSize: 12, color: Colors.white60),
          ),
          const Text(
            '• FFmpeg Shared Libraries (LGPL v2.1+)',
            style: TextStyle(fontSize: 12, color: Colors.white60),
          ),
          const Text(
            '• Kotlin Companion Bridge (Apache 2.0)',
            style: TextStyle(fontSize: 12, color: Colors.white60),
          ),
        ],
      ),
    );
  }

  Widget _metricChip(IconData icon, String label, String value) {
    return Column(
      children: [
        Icon(icon, size: 20, color: const Color(0xFF7CC4FF)),
        const SizedBox(height: 6),
        Text(
          value,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
        Text(
          label,
          style: const TextStyle(fontSize: 11, color: Colors.white54),
        ),
      ],
    );
  }
}
