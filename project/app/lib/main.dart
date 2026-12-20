import 'dart:async';

import 'package:flutter/material.dart';

import 'device_service.dart';
import 'models.dart';
import 'notifier.dart';
import 'pages/activity_page.dart';
import 'pages/control_page.dart';
import 'pages/dashboard_page.dart';
import 'pages/history_page.dart';
import 'pages/settings_page.dart';
import 'widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final svc = DeviceService();
  await svc.load();
  runApp(HomeEnvApp(svc: svc));
  unawaited(Notifier.init()); // asks for notification permission once
  unawaited(svc.connect());
}

class HomeEnvApp extends StatelessWidget {
  final DeviceService svc;
  const HomeEnvApp({super.key, required this.svc});

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: kAccent,
      brightness: Brightness.dark,
    ).copyWith(surface: kBg, primary: kAccent);
    return MaterialApp(
      title: 'Home Environment',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        scaffoldBackgroundColor: kBg,
        appBarTheme: const AppBarTheme(backgroundColor: kBg, surfaceTintColor: Colors.transparent, centerTitle: false),
        navigationBarTheme: NavigationBarThemeData(
          backgroundColor: kCard,
          indicatorColor: kAccent.withValues(alpha: .18),
          labelTextStyle: WidgetStateProperty.all(const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        ),
        chipTheme: const ChipThemeData(backgroundColor: kCard, side: BorderSide(color: kBorder)),
        inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder()),
        snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
      ),
      home: HomeShell(svc: svc),
    );
  }
}

class HomeShell extends StatefulWidget {
  final DeviceService svc;
  const HomeShell({super.key, required this.svc});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int tab = 0;
  StreamSubscription<(Level, String)>? _alertSub;

  @override
  void initState() {
    super.initState();
    _alertSub = widget.svc.alerts.listen((a) {
      if (!mounted) return;
      final (level, msg) = a;
      final c = levelColor(level);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          backgroundColor: Color.lerp(const Color(0xFF161B22), c, .22),
          content: Row(children: [
            Icon(Icons.warning_amber_rounded, color: c),
            const SizedBox(width: 10),
            Expanded(child: Text(msg, style: const TextStyle(color: Colors.white))),
          ]),
        ));
    });
  }

  @override
  void dispose() {
    _alertSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final svc = widget.svc;
    final pages = [
      DashboardPage(svc: svc),
      HistoryPage(svc: svc),
      ControlPage(svc: svc),
      ActivityPage(svc: svc),
    ];
    const titles = ['Home Environment', 'History', 'Control', 'Activity'];
    return Scaffold(
      appBar: AppBar(
        title: Text(titles[tab], style: const TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          ListenableBuilder(listenable: svc, builder: (context, _) => _pill(svc)),
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_rounded),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => SettingsPage(svc: svc))),
          ),
        ],
      ),
      body: SafeArea(child: IndexedStack(index: tab, children: pages)),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.space_dashboard_outlined), selectedIcon: Icon(Icons.space_dashboard_rounded), label: 'Overview'),
          NavigationDestination(icon: Icon(Icons.show_chart_rounded), label: 'History'),
          NavigationDestination(icon: Icon(Icons.tune_outlined), selectedIcon: Icon(Icons.tune_rounded), label: 'Control'),
          NavigationDestination(icon: Icon(Icons.forum_outlined), selectedIcon: Icon(Icons.forum_rounded), label: 'Activity'),
        ],
      ),
    );
  }

  Widget _pill(DeviceService svc) {
    final (label, color) = switch (svc.status) {
      ConnStatus.connected when svc.demo => ('Demo', kAccent),
      ConnStatus.connected when svc.state.valid && !svc.state.stale => ('Live · ${svc.state.clients}', kGood),
      ConnStatus.connected => ('No data', kWarn),
      ConnStatus.connecting => ('Connecting', kWarn),
      ConnStatus.disconnected => ('Offline', kBad),
    };
    return ConnectionPill(label: label, color: color, pulsing: svc.status == ConnStatus.connected);
  }
}
