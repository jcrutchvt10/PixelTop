import 'package:material_ui/material_ui.dart';

import 'src/desktop_settings_service.dart';
import 'src/dex_controller.dart';
import 'src/win32_job.dart';
import 'src/win32_window_service.dart';
import 'ui/desktop_screen.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  // 654 cached launcher icons decoded on demand: bound Flutter's image cache
  // so the desktop shell cannot hold hundreds of decoded bitmaps.
  PaintingBinding.instance.imageCache
    ..maximumSizeBytes = 64 << 20
    ..maximumSize = 120;
  // --autolaunch=<package> launches an app right after the device connects.
  // Used for unattended reproduction of launch-path issues.
  String? autoLaunch;
  for (final a in args) {
    if (a.startsWith('--autolaunch=')) autoLaunch = a.substring('--autolaunch='.length);
  }
  if (!Win32WindowService.acquireSingleInstanceMutex()) {
    runApp(const _AlreadyRunningApp());
    return;
  }
  // Kill-on-close job so scrcpy.exe children never outlive the host, however
  // the host dies.
  Win32Job.instance.create();
  late final DexController controller;
  controller = DexController(onWindowExited: () => controller.notifyWindowState(), autoLaunchPackage: autoLaunch);
  controller.init();
  runApp(AndroidDexApp(controller: controller));
}

class _AlreadyRunningApp extends StatelessWidget {
  const _AlreadyRunningApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Android Desktop',
      theme: ThemeData(brightness: Brightness.dark, colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1F8FFF))),
      home: Scaffold(
        backgroundColor: const Color(0xFF071018),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: const [
              Icon(Icons.desktop_windows_rounded, size: 56, color: Color(0xFF7CC4FF)),
              SizedBox(height: 18),
              Text('Android Desktop is already running',
                  style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700)),
              SizedBox(height: 8),
              Text('Only one instance can manage the companion tunnel and app windows.',
                  style: TextStyle(color: Colors.white70, fontSize: 14)),
            ],
          ),
        ),
      ),
    );
  }
}

class AndroidDexApp extends StatelessWidget {
  const AndroidDexApp({super.key, required this.controller});

  final DexController controller;

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF1F8FFF);
    return MaterialApp(
      title: 'Android Desktop',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark),
        scaffoldBackgroundColor: const Color(0xFF071018),
        appBarTheme: const AppBarTheme(centerTitle: false, backgroundColor: Colors.transparent),
      ),
      home: AndroidDesktopScreen(controller: controller),
      builder: (context, child) {
        return ListenableBuilder(
          listenable: DesktopSettingsService.instance,
          builder: (context, _) {
            final mq = MediaQuery.of(context);
            final userScale = DesktopSettingsService.instance.uiScale;
            final combined = (mq.textScaler.scale(1.0) * userScale).clamp(0.85, 1.5);
            return MediaQuery(
              data: mq.copyWith(textScaler: TextScaler.linear(combined)),
              child: child ?? const SizedBox.shrink(),
            );
          },
        );
      },
    );
  }
}
