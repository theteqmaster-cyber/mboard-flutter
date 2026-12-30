import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'splash_screen.dart';
import 'ws_client.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Start naturally in portrait for Loading Page, Landing Dash & QR Scanner;
  // PadScreen automatically locks landscape when entering a diary board.
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  runApp(const MBoardPadApp());
}

class MBoardPadApp extends StatefulWidget {
  const MBoardPadApp({super.key});

  @override
  State<MBoardPadApp> createState() => _MBoardPadAppState();
}

class _MBoardPadAppState extends State<MBoardPadApp>
    with WidgetsBindingObserver {
  final MBoardWsClient _ws = MBoardWsClient();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _ws.onAppResumed();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ws.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'mBoard',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFFFAF6EE),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1D4ED8),
          surface: const Color(0xFFFAF6EE),
        ),
      ),
      home: SplashScreen(ws: _ws),
    );
  }
}
