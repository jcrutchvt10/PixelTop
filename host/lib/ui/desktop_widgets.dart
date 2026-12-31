import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../src/app_icon_service.dart';
import '../src/desktop_settings_service.dart';
import '../src/dex_controller.dart';

class FrostedPanel extends StatelessWidget {
  const FrostedPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.radius = 26,
    this.glassOpacity,
  });

  final Widget child;
  final EdgeInsets padding;
  final double radius;

  /// When null, follows `DesktopSettingsService.instance.glassOpacity`
  /// (the "Frosted Glass Opacity" setting) live.
  final double? glassOpacity;

  @override
  Widget build(BuildContext context) {
    final settings = DesktopSettingsService.instance;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        // No BackdropFilter: backdrop sampling returns garbage for rows that
        // intersect the embedded (native child HWND) app windows, which
        // smeared panels and wallpaper with horizontal streaks. A translucent
        // fill reads the same at any time and cannot glitch. The glass
        // setting still controls fill opacity, with a floor so panels stay
        // legible without the blur behind them.
        final double opacity = ((glassOpacity ?? settings.glassOpacity).clamp(0.0, 1.0).toDouble())
            .clamp(0.82, 1.0);
        return ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              color: Color.fromRGBO(17, 27, 40, opacity),
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.10),
                width: 1,
              ),
              boxShadow: const [
                BoxShadow(
                  color: Colors.black45,
                  blurRadius: 32,
                  offset: Offset(0, 16),
                ),
              ],
            ),
            child: child,
          ),
        );
      },
    );
  }
}

class AnalogClock extends StatelessWidget {
  const AnalogClock({super.key, required this.now, this.size = 148});

  final DateTime now;
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Colors.black54,
              blurRadius: 28,
              offset: Offset(0, 12),
            ),
          ],
        ),
        child: CustomPaint(painter: _AnalogClockPainter(now)),
      ),
    );
  }
}

class _AnalogClockPainter extends CustomPainter {
  _AnalogClockPainter(this.now);

  final DateTime now;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final face = Paint()
      ..shader = const RadialGradient(
        colors: [Color(0xE6232B38), Color(0xF0090D14)],
        stops: [0.0, 0.82],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawCircle(center, radius, face);

    final rim = Paint()
      ..color = Colors.white.withValues(alpha: 0.16)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawCircle(center, radius - 1, rim);

    final tick = Paint()..color = Colors.white70;
    for (var i = 0; i < 60; i++) {
      final major = i % 5 == 0;
      final angle = (i / 60) * math.pi * 2;
      final outer = radius - 10;
      final inner = outer - (major ? 15 : 7);
      final p1 = center + Offset(math.sin(angle), -math.cos(angle)) * inner;
      final p2 = center + Offset(math.sin(angle), -math.cos(angle)) * outer;
      tick.strokeWidth = major ? 3 : 1;
      canvas.drawLine(p1, p2, tick);
    }

    final hour = (now.hour % 12) + now.minute / 60;
    final minute = now.minute + now.second / 60;
    final second = now.second + now.millisecond / 1000;
    _hand(
      canvas,
      center,
      radius * 0.46,
      hour / 12 * math.pi * 2,
      6,
      Colors.white,
    );
    _hand(
      canvas,
      center,
      radius * 0.68,
      minute / 60 * math.pi * 2,
      3.5,
      Colors.white,
    );
    _hand(
      canvas,
      center,
      radius * 0.75,
      second / 60 * math.pi * 2,
      1.6,
      const Color(0xFF7CC4FF),
    );

    canvas.drawCircle(center, 5.5, Paint()..color = const Color(0xFF7CC4FF));
    canvas.drawCircle(center, 2.5, Paint()..color = const Color(0xFF071018));
  }

  void _hand(
    Canvas canvas,
    Offset center,
    double length,
    double angle,
    double width,
    Color color,
  ) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round;
    final end = center + Offset(math.sin(angle), -math.cos(angle)) * length;
    canvas.drawLine(center, end, paint);
  }

  @override
  bool shouldRepaint(covariant _AnalogClockPainter oldDelegate) =>
      oldDelegate.now != now;
}

class AppIconTile extends StatefulWidget {
  const AppIconTile({
    super.key,
    required this.app,
    required this.onLaunch,
    this.size = 86,
  });

  final AppEntry app;
  final VoidCallback onLaunch;
  final double size;

  @override
  State<AppIconTile> createState() => _AppIconTileState();
}

class _AppIconTileState extends State<AppIconTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final spec = iconFor(app.package);
    return ListenableBuilder(
      listenable: AppIconService.instance,
      builder: (context, _) {
        final iconBytes = AppIconService.instance.getIconBytes(app.package);
        final label = app.label;
        final iconExtent = widget.size - 12;
        return MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: widget.onLaunch,
            child: SizedBox(
              width: widget.size,
              height: widget.size + 22,
              child: Column(
                children: [
                  // Real launcher artwork renders frameless; a soft rounded
                  // highlight appears behind it only on hover. Fallback
                  // glyphs keep a gradient squircle with no border.
                  AnimatedScale(
                    scale: _hovered ? 1.06 : 1.0,
                    duration: const Duration(milliseconds: 150),
                    curve: Curves.easeOutCubic,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 150),
                      width: iconExtent,
                      height: iconExtent,
                      alignment: Alignment.center,
                      decoration: iconBytes != null
                          ? BoxDecoration(
                              color: Colors.white.withValues(
                                alpha: _hovered ? 0.16 : 0.0,
                              ),
                              borderRadius: BorderRadius.circular(
                                iconExtent * 0.28,
                              ),
                            )
                          : BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  Color.lerp(spec.color, Colors.white, 0.22)!,
                                  spec.color,
                                  Color.lerp(spec.color, Colors.black, 0.28)!,
                                ],
                              ),
                              borderRadius: BorderRadius.circular(
                                iconExtent * 0.30,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(
                                    alpha: _hovered ? 0.40 : 0.24,
                                  ),
                                  blurRadius: _hovered ? 18 : 10,
                                  offset: const Offset(0, 7),
                                ),
                              ],
                            ),
                      child: iconBytes != null
                          ? Image.memory(
                              iconBytes,
                              width: iconExtent * 0.98,
                              height: iconExtent * 0.98,
                              fit: BoxFit.contain,
                              filterQuality: FilterQuality.medium,
                            )
                          : Icon(
                              spec.icon,
                              size: iconExtent * 0.5,
                              color: spec.foreground,
                              shadows: const [
                                Shadow(color: Colors.black26, blurRadius: 4),
                              ],
                            ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  // Scrim keeps labels legible on light wallpapers (WCAG AA
                  // contrast was the blueprint's requirement).
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0x99000000),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

({IconData icon, Color color, Color foreground}) iconFor(String package) {
  final p = package.toLowerCase();
  bool has(String value) => p.contains(value);
  if (has('settings')) {
    return (
      icon: Icons.settings_rounded,
      color: const Color(0xFF536B8C),
      foreground: Colors.white,
    );
  }
  if (has('camera')) {
    return (
      icon: Icons.photo_camera_rounded,
      color: const Color(0xFF354052),
      foreground: Colors.white,
    );
  }
  if (has('message') || has('messaging')) {
    return (
      icon: Icons.chat_bubble_rounded,
      color: const Color(0xFF247BD7),
      foreground: Colors.white,
    );
  }
  if (has('dialer') || has('phone')) {
    return (
      icon: Icons.call_rounded,
      color: const Color(0xFF2D9D56),
      foreground: Colors.white,
    );
  }
  if (has('contacts')) {
    return (
      icon: Icons.people_rounded,
      color: const Color(0xFF3C8CD9),
      foreground: Colors.white,
    );
  }
  if (has('documentsui') || has('file')) {
    return (
      icon: Icons.folder_rounded,
      color: const Color(0xFFE8A33D),
      foreground: const Color(0xFF3A2500),
    );
  }
  if (has('gallery') || has('photopicker')) {
    return (
      icon: Icons.image_rounded,
      color: const Color(0xFF8B5CF6),
      foreground: Colors.white,
    );
  }
  if (has('youtube')) {
    return (
      icon: Icons.play_arrow_rounded,
      color: const Color(0xFFE62117),
      foreground: Colors.white,
    );
  }
  if (has('music') || has('audio') || has('spotify')) {
    return (
      icon: Icons.music_note_rounded,
      color: const Color(0xFF151A22),
      foreground: const Color(0xFF9FD0FF),
    );
  }
  if (has('video') || has('movie')) {
    return (
      icon: Icons.movie_rounded,
      color: const Color(0xFF0F8A83),
      foreground: Colors.white,
    );
  }
  if (has('map')) {
    return (
      icon: Icons.map_rounded,
      color: const Color(0xFF3F8E4E),
      foreground: Colors.white,
    );
  }
  if (has('game')) {
    return (
      icon: Icons.sports_esports_rounded,
      color: const Color(0xFFB845FF),
      foreground: Colors.white,
    );
  }
  if (has('chrome') || has('browser') || has('webview')) {
    return (
      icon: Icons.public_rounded,
      color: const Color(0xFF2E73D8),
      foreground: Colors.white,
    );
  }
  if (has('calendar')) {
    return (
      icon: Icons.calendar_month_rounded,
      color: const Color(0xFFE85D3D),
      foreground: Colors.white,
    );
  }
  if (has('clock')) {
    return (
      icon: Icons.schedule_rounded,
      color: const Color(0xFF2C3643),
      foreground: Colors.white,
    );
  }
  if (has('calculator')) {
    return (
      icon: Icons.calculate_rounded,
      color: const Color(0xFF151A22),
      foreground: const Color(0xFFFFC766),
    );
  }
  if (has('mail') || has('gmail')) {
    return (
      icon: Icons.mail_rounded,
      color: const Color(0xFF3C78D8),
      foreground: Colors.white,
    );
  }
  if (has('android')) {
    return (
      icon: Icons.android_rounded,
      color: const Color(0xFF3DDC84),
      foreground: const Color(0xFF082B17),
    );
  }
  final palette = [
    const Color(0xFF247BD7),
    const Color(0xFF0E9F8A),
    const Color(0xFF8B5CF6),
    const Color(0xFFD65F3A),
    const Color(0xFF3D9A5F),
  ];
  return (
    icon: Icons.android_rounded,
    color: palette[p.hashCode.abs() % palette.length],
    foreground: Colors.white,
  );
}
String friendlyLabel(String package) {
  final cached = AppIconService.instance.getLabel(package);
  if (cached != null && cached.trim().isNotEmpty) return cached;
  final p = package.toLowerCase();
  const labels = <String, String>{
    'com.android.settings': 'Settings',
    'com.android.camera2': 'Camera',
    'com.android.documentsui': 'Files',
    'com.android.deskclock': 'Clock',
    'com.android.calculator2': 'Calculator',
    'com.android.calendar': 'Calendar',
    'com.android.dialer': 'Phone',
    'com.android.contacts': 'Contacts',
    'com.android.mms': 'Messages',
    'com.android.gallery3d': 'Gallery',
    'com.google.android.apps.messaging': 'Messages',
    'com.google.android.contacts': 'Contacts',
    'com.google.android.dialer': 'Phone',
    'com.google.android.apps.photos': 'Photos',
    'com.android.chrome': 'Chrome',
    'com.google.android.apps.youtube': 'YouTube',
  };
  if (labels.containsKey(p)) return labels[p]!;
  var leaf = package.split('.').last;
  leaf = leaf.replaceAll('_', ' ').replaceAll('-', ' ');
  if (leaf.isEmpty) return package;
  return leaf
      .split(' ')
      .map((word) {
        if (word.isEmpty) return word;
        return word[0].toUpperCase() + word.substring(1);
      })
      .join(' ');
}

class AppDrawer extends StatefulWidget {
  const AppDrawer({
    super.key,
    required this.controller,
    required this.onClose,
    required this.onLaunch,
  });

  final DexController controller;
  final VoidCallback onClose;
  final Future<void> Function(AppEntry app) onLaunch;

  @override
  State<AppDrawer> createState() => _AppDrawerState();
}

class _AppDrawerState extends State<AppDrawer> {
  final _search = TextEditingController();
  // Explicit controller: with none, the scroll offset persists across opens
  // via PageStorage and the grid reopens half a row scrolled with its first
  // row clipped under the search field.
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _search.text = widget.controller.query;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final panelWidth = (screen.width * 0.78).clamp(720.0, 1180.0);
    final panelHeight = (screen.height * 0.84).clamp(560.0, 900.0);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      builder: (context, t, _) => Opacity(
        opacity: t,
        child: Transform.scale(
          scale: 0.96 + 0.04 * t,
          child: Material(
            color: Colors.black54,
            child: SafeArea(
              child: Center(
                child: SizedBox(
                  width: panelWidth,
                  height: panelHeight,
                  child: FrostedPanel(
                    padding: const EdgeInsets.fromLTRB(26, 20, 26, 22),
                    radius: 28,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            const Text(
                              'Apps',
                              style: TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                            const Spacer(),
                            IconButton(
                              tooltip: 'Close app drawer',
                              onPressed: widget.onClose,
                              icon: const Icon(
                                Icons.close_rounded,
                                color: Colors.white70,
                              ),
                            ),
                          ],
                        ),
                        TextField(
                          controller: _search,
                          autofocus: true,
                          onChanged: widget.controller.setQuery,
                          onSubmitted: (_) {
                            final matches = [
                              ...widget.controller.userApps,
                              ...widget.controller.systemApps,
                            ];
                            if (matches.isNotEmpty) {
                              widget.onLaunch(matches.first);
                            }
                          },
                          decoration: InputDecoration(
                            prefixIcon: const Icon(
                              Icons.search_rounded,
                              color: Colors.white60,
                            ),
                            suffixIcon:
                                ValueListenableBuilder<TextEditingValue>(
                              valueListenable: _search,
                              builder: (context, value, _) =>
                                  value.text.isEmpty
                                      ? const SizedBox.shrink()
                                      : IconButton(
                                          icon: const Icon(
                                            Icons.close_rounded,
                                            color: Colors.white60,
                                          ),
                                          onPressed: () {
                                            _search.clear();
                                            widget.controller.setQuery('');
                                          },
                                        ),
                            ),
                            hintText: 'Search installed apps',
                            hintStyle: const TextStyle(color: Colors.white38),
                            filled: true,
                            fillColor: Colors.white.withValues(alpha: 0.09),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(18),
                              borderSide: BorderSide.none,
                            ),
                          ),
                          style: const TextStyle(color: Colors.white),
                        ),
                        const SizedBox(height: 14),
                        Expanded(
                          child: ClipRect(
                            child: ListenableBuilder(
                              listenable: DesktopSettingsService.instance,
                              builder: (context, _) {
                                return LayoutBuilder(
                                  builder: (context, constraints) {
                                    final iconScale = DesktopSettingsService
                                        .instance.iconScale
                                        .clamp(0.7, 1.5);
                                    final cell = 96.0 * iconScale;
                                    final columns = math.max(
                                      4,
                                      math.min(
                                        10,
                                        (constraints.maxWidth / cell).floor(),
                                      ),
                                    );
                                    final colWidth = constraints.maxWidth / columns;
                                    final tileSize = (colWidth - 18)
                                        .clamp(56.0 * iconScale, 92.0 * iconScale);
                                    return CustomScrollView(
                                      controller: _scroll,
                                      clipBehavior: Clip.hardEdge,
                                      slivers: [
                                        _appSection(
                                          'USER APPS',
                                          widget.controller.userApps,
                                          columns,
                                          tileSize,
                                        ),
                                        _appSection(
                                          'SYSTEM APPS',
                                          widget.controller.systemApps,
                                          columns,
                                          tileSize,
                                        ),
                                        const SliverToBoxAdapter(
                                          child: SizedBox(height: 24),
                                        ),
                                      ],
                                    );
                                  },
                                );
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _appSection(String title, List<AppEntry> apps, int columns, double tileSize) {
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 8),
            child: Text(
              title,
              style: const TextStyle(
                fontSize: 12,
                letterSpacing: 1.6,
                fontWeight: FontWeight.w700,
                color: Color(0xFFB9CDE4),
              ),
            ),
          ),
        ),
        SliverGrid(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent: tileSize + 30,
            crossAxisSpacing: 6,
            mainAxisSpacing: 6,
          ),
          delegate: SliverChildBuilderDelegate(
            (context, index) {
              final app = apps[index];
              return GestureDetector(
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
                    await DesktopSettingsService.instance.togglePinned(app.package);
                  }
                },
                child: AppIconTile(
                  app: app,
                  size: tileSize,
                  onLaunch: () => widget.onLaunch(app),
                ),
              );
            },
            childCount: apps.length,
          ),
        ),
        if (apps.isEmpty)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'No matching apps.',
                style: TextStyle(color: Colors.white38),
              ),
            ),
          ),
      ],
    );
  }
}