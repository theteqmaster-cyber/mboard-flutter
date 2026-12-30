import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'home_screen.dart';
import 'ws_client.dart';

/// Consistent Warm-Diary Loading Screen for mBoard Android APK.
/// Concurrently initializes saved hosts & runs UDP :45459 Wi-Fi discovery while
/// displaying a crisp ruled-paper launch intro before entering the Landing Dash.
class SplashScreen extends StatefulWidget {
  final MBoardWsClient ws;

  const SplashScreen({super.key, required this.ws});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animCtrl;
  late final Animation<double> _scaleAnim;
  late final Animation<double> _fadeAnim;
  bool _navigated = false;

  @override
  void initState() {
    super.initState();
    // Natural portrait orientation on Loading Page & Landing Dash
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

    _animCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 780),
    );
    _scaleAnim = Tween<double>(begin: 0.84, end: 1.0).animate(
      CurvedAnimation(parent: _animCtrl, curve: Curves.easeOutBack),
    );
    _fadeAnim = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _animCtrl, curve: Curves.easeOutCubic),
    );
    _animCtrl.forward();
    widget.ws.addListener(_onWsChange);
    _bootstrap();
  }

  void _onWsChange() {
    if (mounted) setState(() {});
  }

  Future<void> _bootstrap() async {
    final minDelay = Future<void>.delayed(const Duration(milliseconds: 950));
    final initFuture = widget.ws.initialize().timeout(
          const Duration(milliseconds: 1900),
          onTimeout: () {},
        );
    await Future.wait([minDelay, initFuture]);
    _enterDash();
  }

  void _enterDash() {
    if (_navigated || !mounted) return;
    _navigated = true;
    Navigator.of(context).pushReplacement(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 340),
        pageBuilder: (_, _, _) => HomeScreen(ws: widget.ws),
        transitionsBuilder: (_, anim, _, child) => FadeTransition(
          opacity: CurvedAnimation(parent: anim, curve: Curves.easeOutCubic),
          child: child,
        ),
      ),
    );
  }

  @override
  void dispose() {
    widget.ws.removeListener(_onWsChange);
    _animCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFFAF6EE),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Subtle warm diary lined paper background matching the board canvas
          const CustomPaint(painter: _DiaryBackdropPainter()),
          SafeArea(
            child: Center(
              child: FadeTransition(
                opacity: _fadeAnim,
                child: ScaleTransition(
                  scale: _scaleAnim,
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 28),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 32,
                      vertical: 34,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xF5FFFDF8),
                      borderRadius: BorderRadius.circular(28),
                      border: Border.all(color: const Color(0x1F1B2432)),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x182D2416),
                          blurRadius: 34,
                          offset: Offset(0, 14),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 96,
                          height: 96,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFAF6EE),
                            borderRadius: BorderRadius.circular(24),
                            border: Border.all(color: const Color(0x241B2432)),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x1D1D4ED8),
                                blurRadius: 24,
                                offset: Offset(0, 8),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(16),
                            child: Image.asset(
                              'assets/mboard_logo.png',
                              fit: BoxFit.contain,
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                        const Text(
                          'mBoard',
                          style: TextStyle(
                            color: Color(0xFF1B2432),
                            fontSize: 28,
                            fontWeight: FontWeight.w900,
                            letterSpacing: -0.6,
                          ),
                        ),
                        const SizedBox(height: 5),
                        const Text(
                          'Ruled Diary Studio • Wireless Slate',
                          style: TextStyle(
                            color: Color(0xFF5A6475),
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 26),
                        SizedBox(
                          width: 164,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(999),
                            child: const LinearProgressIndicator(
                              minHeight: 3.5,
                              backgroundColor: Color(0x1A1B2432),
                              valueColor: AlwaysStoppedAnimation<Color>(
                                Color(0xFF1D4ED8),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          widget.ws.connected
                              ? 'Linked to PC (${widget.ws.host})'
                              : widget.ws.statusMessage,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF5A6475),
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DiaryBackdropPainter extends CustomPainter {
  const _DiaryBackdropPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()
      ..color = const Color(0x366C95C4)
      ..strokeWidth = 1.0;
    for (double y = 36; y < size.height; y += 36) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), linePaint);
    }

    final marginPaint = Paint()
      ..color = const Color(0x52DA626A)
      ..strokeWidth = 1.25;
    canvas.drawLine(Offset(44, 0), Offset(44, size.height), marginPaint);
    canvas.drawLine(Offset(48, 0), Offset(48, size.height), marginPaint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

