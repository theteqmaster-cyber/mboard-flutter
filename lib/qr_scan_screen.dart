import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'models.dart';
import 'ws_client.dart';

/// Instant QR Code Pairing Scanner for mBoard Pad.
/// Scans the offline QR rendered on mBoard PC (`mboard://pair?h=...&p=8790&hp=80`),
/// wakes the PC relay via LAN handshake, connects WebSocket, and saves the host.
class QrScanScreen extends StatefulWidget {
  final MBoardWsClient ws;

  const QrScanScreen({super.key, required this.ws});

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  final MobileScannerController _scanner = MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
    facing: CameraFacing.back,
    torchEnabled: false,
  );

  bool _handling = false;
  bool _torchOn = false;
  String? _statusBanner;
  bool _statusIsError = false;

  @override
  void dispose() {
    _scanner.dispose();
    super.dispose();
  }

  Future<void> _handleRawCode(String raw) async {
    if (_handling) return;
    final parsed = PairTarget.parse(raw);
    if (parsed == null) return;

    setState(() {
      _handling = true;
      _statusIsError = false;
      _statusBanner = 'Found mBoard PC (${parsed.host}) — Connecting...';
    });
    HapticFeedback.mediumImpact();

    final result = await widget.ws.pairFromRawInput(raw);
    if (!mounted) return;

    if (result.ok) {
      HapticFeedback.lightImpact();
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _statusIsError = true;
        _statusBanner = result.message;
      });
      await Future<void>.delayed(const Duration(milliseconds: 1700));
      if (mounted) {
        setState(() => _handling = false);
      }
    }
  }

  void _openManualHostDialog() {
    final ctrl = TextEditingController(
      text: widget.ws.hostDisplay.isNotEmpty ? widget.ws.hostDisplay : '',
    );
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFFFFFDF8),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Enter PC Host Manually',
          style: TextStyle(
            color: Color(0xFF1B2432),
            fontWeight: FontWeight.w800,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Type the LAN IP shown on mBoard PC (e.g. 10.130.18.179 or 192.168.0.10:8790).',
              style: TextStyle(color: Color(0xFF5A6475), fontSize: 12.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              keyboardType: TextInputType.url,
              autofocus: true,
              style: const TextStyle(
                color: Color(0xFF1B2432),
                fontWeight: FontWeight.w600,
              ),
              decoration: InputDecoration(
                hintText: '192.168.0.10:8790',
                filled: true,
                fillColor: const Color(0xFFF3EDE1),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0x281B2432)),
                ),
              ),
              onSubmitted: (val) async {
                Navigator.pop(ctx);
                await _handleRawCode(val);
              },
            ),
            if (widget.ws.recentHosts.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                'Recent PCs',
                style: TextStyle(
                  color: Color(0xFF5A6475),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final h in widget.ws.recentHosts.take(4))
                    ActionChip(
                      label: Text(
                        h,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF1B2432),
                        ),
                      ),
                      backgroundColor: const Color(0xFFFAF6EE),
                      side: const BorderSide(color: Color(0x281B2432)),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _handleRawCode(h);
                      },
                    ),
                ],
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF1B2432),
              foregroundColor: const Color(0xFFFAF6EE),
            ),
            onPressed: () async {
              final text = ctrl.text.trim();
              Navigator.pop(ctx);
              if (text.isNotEmpty) await _handleRawCode(text);
            },
            child: const Text('Connect'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF111622),
      appBar: AppBar(
        backgroundColor: const Color(0xFFFAF6EE),
        foregroundColor: const Color(0xFF1B2432),
        elevation: 0,
        title: const Text(
          'Scan mBoard PC QR',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
        ),
        actions: [
          IconButton(
            tooltip: _torchOn ? 'Turn off flash' : 'Turn on flash',
            icon: Icon(
              _torchOn ? Icons.flash_on_rounded : Icons.flash_off_rounded,
              color: _torchOn ? const Color(0xFFD97706) : const Color(0xFF1B2432),
            ),
            onPressed: () async {
              await _scanner.toggleTorch();
              if (mounted) setState(() => _torchOn = !_torchOn);
            },
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _scanner,
            onDetect: (capture) {
              if (_handling) return;
              for (final b in capture.barcodes) {
                final raw = b.rawValue;
                if (raw != null && raw.trim().isNotEmpty) {
                  _handleRawCode(raw);
                  break;
                }
              }
            },
          ),

          // Translucent viewfinder overlay
          IgnorePointer(
            child: CustomPaint(
              painter: _ScannerOverlayPainter(),
            ),
          ),

          // Top helper pill
          Positioned(
            top: 22,
            left: 24,
            right: 24,
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xEAFFFDF8),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: const Color(0x2A1B2432)),
                ),
                child: const Text(
                  'Point camera at the QR code on mBoard PC',
                  style: TextStyle(
                    color: Color(0xFF1B2432),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),

          // Live pairing status card & manual fallback
          Positioned(
            left: 20,
            right: 20,
            bottom: 24,
            child: SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_statusBanner != null)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: _statusIsError
                            ? const Color(0xFFFEE2E2)
                            : const Color(0xF5FFFDF8),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: _statusIsError
                              ? const Color(0xFFDC2626)
                              : const Color(0xFF059669),
                        ),
                      ),
                      child: Row(
                        children: [
                          if (!_statusIsError)
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: Color(0xFF059669),
                              ),
                            )
                          else
                            const Icon(
                              Icons.error_outline_rounded,
                              color: Color(0xFFDC2626),
                              size: 18,
                            ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _statusBanner!,
                              style: TextStyle(
                                color: _statusIsError
                                    ? const Color(0xFF991B1B)
                                    : const Color(0xFF1B2432),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFFFAF6EE),
                            foregroundColor: const Color(0xFF1B2432),
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: _openManualHostDialog,
                          icon: const Icon(Icons.keyboard_rounded, size: 18),
                          label: const Text(
                            'Type IP Manually',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF1D4ED8),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: _handling
                              ? null
                              : () async {
                                  setState(() {
                                    _handling = true;
                                    _statusIsError = false;
                                    _statusBanner = 'Scanning Wi-Fi via UDP radar...';
                                  });
                                  final nav = Navigator.of(context);
                                  final ok = await widget.ws.discoverAndConnect(forceScan: true);
                                  if (!mounted) return;
                                  if (ok) {
                                    nav.pop(true);
                                  } else {
                                    setState(() {
                                      _handling = false;
                                      _statusIsError = true;
                                      _statusBanner = 'No UDP reply — scan PC QR or type IP';
                                    });
                                  }
                                },
                          icon: const Icon(Icons.radar_rounded, size: 18),
                          label: const Text(
                            'Auto-Find Wi-Fi',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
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
}

class _ScannerOverlayPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final side = (size.shortestSide * 0.66).clamp(210.0, 300.0);
    final rect = Rect.fromCenter(
      center: Offset(size.width * 0.5, size.height * 0.45),
      width: side,
      height: side,
    );
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(22));

    final bgPath = Path()
      ..addRect(Offset.zero & size)
      ..addRRect(rrect)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(bgPath, Paint()..color = const Color(0x990D121D));

    // Crisp corner brackets
    final bracket = Paint()
      ..color = const Color(0xFF10B981)
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    const len = 28.0;
    const r = 18.0;
    // Top-left
    canvas.drawPath(
      Path()
        ..moveTo(rect.left, rect.top + len)
        ..lineTo(rect.left, rect.top + r)
        ..quadraticBezierTo(rect.left, rect.top, rect.left + r, rect.top)
        ..lineTo(rect.left + len, rect.top),
      bracket,
    );
    // Top-right
    canvas.drawPath(
      Path()
        ..moveTo(rect.right - len, rect.top)
        ..lineTo(rect.right - r, rect.top)
        ..quadraticBezierTo(rect.right, rect.top, rect.right, rect.top + r)
        ..lineTo(rect.right, rect.top + len),
      bracket,
    );
    // Bottom-left
    canvas.drawPath(
      Path()
        ..moveTo(rect.left, rect.bottom - len)
        ..lineTo(rect.left, rect.bottom - r)
        ..quadraticBezierTo(rect.left, rect.bottom, rect.left + r, rect.bottom)
        ..lineTo(rect.left + len, rect.bottom),
      bracket,
    );
    // Bottom-right
    canvas.drawPath(
      Path()
        ..moveTo(rect.right - len, rect.bottom)
        ..lineTo(rect.right - r, rect.bottom)
        ..quadraticBezierTo(rect.right, rect.bottom, rect.right, rect.bottom - r)
        ..lineTo(rect.right, rect.bottom - len),
      bracket,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
