import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'mboard_pdf_generator.dart';
import 'models.dart';
import 'pad_screen.dart';
import 'qr_scan_screen.dart';
import 'review_screen.dart';
import 'ws_client.dart';

/// Consistent Warm-Diary, Master Pi Hub-inspired Landing Dashboard for mBoard APK.
/// Lets you pair via 1-scan QR, monitor live PC relay status, manage diary boards
/// with live miniature stroke previews, and tap any board to enter landscape writing.
class HomeScreen extends StatefulWidget {
  final MBoardWsClient ws;

  const HomeScreen({super.key, required this.ws});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String _styleFilter = 'all';

  @override
  void initState() {
    super.initState();
    _ensurePortraitMode();
    widget.ws.addListener(_onWsChange);
    if (widget.ws.connected) {
      widget.ws.requestBoardsList();
    }
  }

  @override
  void dispose() {
    widget.ws.removeListener(_onWsChange);
    super.dispose();
  }

  void _ensurePortraitMode() {
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  void _onWsChange() {
    if (mounted) setState(() {});
  }

  String _greeting() {
    final h = DateTime.now().hour;
    if (h < 12) return 'Good Morning';
    if (h < 18) return 'Good Afternoon';
    return 'Good Evening';
  }

  Future<void> _openQrScanner() async {
    final paired = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => QrScanScreen(ws: widget.ws)),
    );
    _ensurePortraitMode();
    if (paired == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: const Color(0xFF059669),
          content: Text(
            'Linked to mBoard PC (${widget.ws.host})',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      );
    }
  }

  Future<void> _openReviewScreen() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => MBoardReviewScreen(
          db: widget.ws.localStore.db,
          appVersion: '2.1.0',
          deviceName: 'Android Slate',
          isGatewayOnline: () => widget.ws.connected,
          onSyncReviews: widget.ws.syncPendingReviews,
        ),
      ),
    );
    _ensurePortraitMode();
  }

  Future<void> _exportBoardPdfFromHome(BoardSummary board) async {
    final rec = await widget.ws.loadLocalBoard(board.id);
    if (!mounted) return;
    if (rec == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text('Open this board once while connected to sync its local PDF data.'),
        ),
      );
      return;
    }
    final res = MBoardPdfGenerator.generateBoardPdf(
      title: rec.title,
      paperStyle: rec.paperStyle,
      origin: rec.origin,
      items: rec.items,
      marginLeft: rec.marginLeft,
      marginRight: rec.marginRight,
      frame: rec.frame,
      createdAt: rec.createdAt,
      updatedAt: rec.updatedAt,
    );
    if (!mounted) return;
    await MBoardPdfGenerator.exportAndPresentSheet(
      context: context,
      result: res,
      title: rec.title,
    );
  }

  Future<void> _enterBoard({String? boardId, String? title, String? paperStyle}) async {
    if (boardId != null && boardId.isNotEmpty) {
      widget.ws.switchBoard(boardId);
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => PadScreen(
          ws: widget.ws,
          initialBoardId: boardId,
          initialTitle: title,
          initialPaperStyle: paperStyle,
        ),
      ),
    );
    // Restore natural portrait & refresh board thumbnails upon returning
    _ensurePortraitMode();
    widget.ws.requestBoardsList();
    await widget.ws.reloadBoardsFromLocalStore();
  }

  void _openCreateBoardDialog() {
    final titleCtrl = TextEditingController();
    String selectedStyle = 'diary';

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: const Color(0xFFFFFDF8),
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          title: const Text(
            'New Diary Board',
            style: TextStyle(
              color: Color(0xFF1B2432),
              fontWeight: FontWeight.w800,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: titleCtrl,
                autofocus: true,
                style: const TextStyle(
                  color: Color(0xFF1B2432),
                  fontWeight: FontWeight.w600,
                ),
                decoration: InputDecoration(
                  hintText: 'Diary Page ${widget.ws.boards.length + 1}',
                  filled: true,
                  fillColor: const Color(0xFFF3EDE1),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: Color(0x281B2432)),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'Paper Style',
                style: TextStyle(
                  color: Color(0xFF5A6475),
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final opt in const [
                    ('diary', '📖 Diary'),
                    ('grid', '▦ Grid'),
                    ('blank', '⬜ Blank'),
                  ])
                    ChoiceChip(
                      label: Text(opt.$2),
                      selected: selectedStyle == opt.$1,
                      selectedColor: const Color(0xFF1B2432),
                      backgroundColor: const Color(0xFFFAF6EE),
                      labelStyle: TextStyle(
                        color: selectedStyle == opt.$1
                            ? const Color(0xFFFAF6EE)
                            : const Color(0xFF1B2432),
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                      onSelected: (_) => setLocal(() => selectedStyle = opt.$1),
                    ),
                ],
              ),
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
                final name = titleCtrl.text.trim().isNotEmpty
                    ? titleCtrl.text.trim()
                    : 'Diary Page ${widget.ws.boards.length + 1}';
                Navigator.pop(ctx);
                // Capture phone landscape writing width with clean edge inset for Mobile Red Margins
                final screenSize = MediaQuery.of(context).size;
                final landscapeW = screenSize.width > screenSize.height
                    ? screenSize.width
                    : screenSize.height;
                final mSpan = (landscapeW * 0.65).clamp(440.0, 620.0);
                final rec = await widget.ws.createMobileBoard(
                  name,
                  paperStyle: selectedStyle,
                  marginLeft: 24.0,
                  marginRight: 24.0 + mSpan,
                );
                if (mounted) {
                  await _enterBoard(
                    boardId: rec.id,
                    title: rec.title,
                    paperStyle: rec.paperStyle,
                  );
                }
              },
              child: const Text('Create & Open'),
            ),
          ],
        ),
      ),
    );
  }

  void _openRenameBoardDialog(BoardSummary board) {
    if (!BoardAccessPolicy.canEditOnMobile(
      origin: board.origin,
      gatewayConnected: widget.ws.connected,
    )) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text('🔒 Connect to Gateway PC to rename a Gateway-origin board.'),
        ),
      );
      return;
    }
    final ctrl = TextEditingController(text: board.title);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFFFFFDF8),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Rename Board',
          style: TextStyle(color: Color(0xFF1B2432), fontWeight: FontWeight.w800),
        ),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: const TextStyle(color: Color(0xFF1B2432), fontWeight: FontWeight.w600),
          decoration: InputDecoration(
            filled: true,
            fillColor: const Color(0xFFF3EDE1),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF1B2432),
              foregroundColor: const Color(0xFFFAF6EE),
            ),
            onPressed: () async {
              final next = ctrl.text.trim();
              Navigator.pop(ctx);
              if (next.isNotEmpty) {
                await widget.ws.renameBoardChecked(board, next);
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  void _confirmDeleteBoard(BoardSummary board) {
    if (!BoardAccessPolicy.canEditOnMobile(
      origin: board.origin,
      gatewayConnected: widget.ws.connected,
    )) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text('🔒 Connect to Gateway PC to delete a Gateway-origin board.'),
        ),
      );
      return;
    }
    if (widget.ws.boards.length <= 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Keep at least one diary board.')),
      );
      return;
    }
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFFFFFDF8),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Delete Board?',
          style: TextStyle(color: Color(0xFF1B2432), fontWeight: FontWeight.w800),
        ),
        content: Text(
          'Delete "${board.title}" permanently from mBoard?',
          style: const TextStyle(color: Color(0xFF5A6475)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              Navigator.pop(ctx);
              await widget.ws.deleteBoardChecked(board);
            },
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  void _openConnectionSheet() {
    final hostCtrl = TextEditingController(text: widget.ws.hostDisplay);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFFFFFDF8),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          16,
          20,
          MediaQuery.of(ctx).viewInsets.bottom + 24,
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: const Color(0x281B2432),
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
              const Text(
                'Connect to mBoard PC',
                style: TextStyle(
                  color: Color(0xFF1B2432),
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                widget.ws.connected
                    ? 'Linked to ${widget.ws.hostDisplay}${widget.ws.latencyMs != null ? ' • ${widget.ws.latencyMs}ms' : ''}'
                    : widget.ws.statusMessage,
                style: const TextStyle(color: Color(0xFF5A6475), fontSize: 12.5),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF059669),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _openQrScanner();
                      },
                      icon: const Icon(Icons.qr_code_scanner_rounded, size: 19),
                      label: const Text(
                        'Scan PC QR',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF1D4ED8),
                        side: const BorderSide(color: Color(0x551D4ED8)),
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: () {
                        Navigator.pop(ctx);
                        widget.ws.discoverAndConnect(forceScan: true, deepSubnetScan: true);
                      },
                      icon: const Icon(Icons.radar_rounded, size: 19),
                      label: const Text(
                        'Wi-Fi Radar',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: hostCtrl,
                      keyboardType: TextInputType.url,
                      style: const TextStyle(
                        color: Color(0xFF1B2432),
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                      ),
                      decoration: InputDecoration(
                        hintText: 'Manual IP e.g. 10.130.18.179:8790',
                        filled: true,
                        fillColor: const Color(0xFFF3EDE1),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 12,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: Color(0x221B2432)),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF1B2432),
                      foregroundColor: const Color(0xFFFAF6EE),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: () async {
                      final raw = hostCtrl.text.trim();
                      Navigator.pop(ctx);
                      if (raw.isEmpty) return;
                      final res = await widget.ws.pairFromRawInput(raw);
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(res.message)),
                        );
                      }
                    },
                    child: const Text('Link'),
                  ),
                ],
              ),
              if (widget.ws.recentHosts.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 7,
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
                        side: const BorderSide(color: Color(0x261B2432)),
                        onPressed: () async {
                          Navigator.pop(ctx);
                          await widget.ws.pairFromRawInput(h);
                        },
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _formatUpdated(String iso) {
    if (iso.isEmpty) return 'Saved';
    final dt = DateTime.tryParse(iso);
    if (dt == null) return iso.split('T').first;
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${months[dt.month - 1]} ${dt.day}';
  }

  @override
  Widget build(BuildContext context) {
    final ws = widget.ws;
    final connected = ws.connected;
    final pcLive = connected && ws.desktopPeers > 0;
    final activeBoard = ws.activeBoardSummary;
    final filteredBoards = ws.boards.where((b) {
      if (_styleFilter == 'all') return true;
      return b.paperStyle == _styleFilter;
    }).toList();

    return Scaffold(
      backgroundColor: const Color(0xFFFAF6EE),
      body: Stack(
        fit: StackFit.expand,
        children: [
          const CustomPaint(painter: _SubtleDiaryGridBackdrop()),
          SafeArea(
            child: RefreshIndicator(
              color: const Color(0xFF1D4ED8),
              backgroundColor: const Color(0xFFFFFDF8),
              onRefresh: () async {
                if (ws.connected) {
                  ws.requestBoardsList();
                  await Future<void>.delayed(const Duration(milliseconds: 350));
                } else {
                  await ws.discoverAndConnect(forceScan: true);
                }
              },
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 36),
                children: [
                  // ── 1. LIVE CONNECTION STRIP (MASTER PI STYLE IN DIARY THEME) ──
                  GestureDetector(
                    onTap: _openConnectionSheet,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(13, 9, 9, 9),
                      decoration: BoxDecoration(
                        color: const Color(0xF5FFFDF8),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: pcLive
                              ? const Color(0x66059669)
                              : (connected
                                  ? const Color(0x441D4ED8)
                                  : const Color(0x55D97706)),
                        ),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x122D2416),
                            blurRadius: 14,
                            offset: Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 9,
                            height: 9,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: pcLive
                                  ? const Color(0xFF10B981)
                                  : (connected
                                      ? const Color(0xFF1D4ED8)
                                      : const Color(0xFFF59E0B)),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  pcLive
                                      ? 'PC Live • ${ws.host}${ws.latencyMs != null ? ' • ${ws.latencyMs}ms' : ''}'
                                      : (connected
                                          ? 'Relay Linked • ${ws.host}${ws.latencyMs != null ? ' • ${ws.latencyMs}ms' : ''}'
                                          : ws.statusMessage),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Color(0xFF1B2432),
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                if (ws.wifiSsid.isNotEmpty)
                                  Text(
                                    'Wi-Fi: ${ws.wifiSsid}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0xFF5A6475),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (ws.discovering)
                            const Padding(
                              padding: EdgeInsets.only(right: 8),
                              child: SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Color(0xFF1D4ED8),
                                ),
                              ),
                            ),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: connected
                                  ? const Color(0xFF1B2432)
                                  : const Color(0xFF059669),
                              foregroundColor: const Color(0xFFFAF6EE),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 8,
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(11),
                              ),
                            ),
                            onPressed: _openQrScanner,
                            icon: const Icon(Icons.qr_code_scanner_rounded, size: 15),
                            label: const Text(
                              'Scan QR',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 22),

                  // ── 2. MASTER PI-STYLE GREETING & BRAND HEADER ──
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFFDF8),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0x201B2432)),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x142D2416),
                              blurRadius: 12,
                              offset: Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Image.asset('assets/mboard_logo.png', fit: BoxFit.contain),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${_greeting()}, Master Mphathisi.',
                              style: const TextStyle(
                                color: Color(0xFF1B2432),
                                fontSize: 21,
                                fontWeight: FontWeight.w900,
                                height: 1.15,
                                letterSpacing: -0.5,
                              ),
                            ),
                            const SizedBox(height: 3),
                            const Text(
                              'Choose a diary board to start writing in landscape.',
                              style: TextStyle(
                                color: Color(0xFF5A6475),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 18),

                  // ── 3. HERO ACTION CARD (PAIR QR WHEN OFFLINE / RESUME ACTIVE WHEN ONLINE) ──
                  if (!connected)
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: const Color(0xF8FFFDF8),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: const Color(0x40059669)),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x142D2416),
                            blurRadius: 18,
                            offset: Offset(0, 6),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Row(
                            children: [
                              Icon(Icons.qr_code_2_rounded, color: Color(0xFF059669), size: 22),
                              SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Pair with mBoard PC via QR',
                                  style: TextStyle(
                                    color: Color(0xFF1B2432),
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Open mBoard on your laptop and scan its QR code — zero IP typing, instant LAN ink sync.',
                            style: TextStyle(
                              color: Color(0xFF5A6475),
                              fontSize: 12.5,
                              height: 1.4,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton.icon(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: const Color(0xFF059669),
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(vertical: 12),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(13),
                                    ),
                                  ),
                                  onPressed: _openQrScanner,
                                  icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                                  label: const Text(
                                    'Scan PC QR Code',
                                    style: TextStyle(fontWeight: FontWeight.w800),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFF1B2432),
                                  side: const BorderSide(color: Color(0x2E1B2432)),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 13,
                                    vertical: 12,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(13),
                                  ),
                                ),
                                onPressed: () => _enterBoard(title: 'Offline Scratch'),
                                icon: const Icon(Icons.edit_rounded, size: 16),
                                label: const Text(
                                  'Scratch Pad',
                                  style: TextStyle(fontWeight: FontWeight.w700),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    )
                  else if (activeBoard != null)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
                      decoration: BoxDecoration(
                        color: const Color(0xF8FFFDF8),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: const Color(0x361D4ED8)),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x122D2416),
                            blurRadius: 16,
                            offset: Offset(0, 5),
                          ),
                        ],
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: const Color(0x1A1D4ED8),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Icon(
                              Icons.draw_rounded,
                              color: Color(0xFF1D4ED8),
                              size: 21,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  pcLive ? 'ACTIVE ON PC RIGHT NOW' : 'LAST ACTIVE BOARD',
                                  style: TextStyle(
                                    color: pcLive
                                        ? const Color(0xFF059669)
                                        : const Color(0xFF1D4ED8),
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.7,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  activeBoard.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Color(0xFF1B2432),
                                    fontSize: 15,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF1B2432),
                              foregroundColor: const Color(0xFFFAF6EE),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: () => _enterBoard(
                              boardId: activeBoard.id,
                              title: activeBoard.title,
                              paperStyle: activeBoard.paperStyle,
                            ),
                            child: const Text(
                              'Write →',
                              style: TextStyle(fontWeight: FontWeight.w800),
                            ),
                          ),
                        ],
                      ),
                    ),

                  const SizedBox(height: 22),

                  // ── 4. BOARDS SECTION HEADER + PAPER FILTER CHIPS ──
                  Row(
                    children: [
                      const Text(
                        'Your Diary Boards',
                        style: TextStyle(
                          color: Color(0xFF1B2432),
                          fontSize: 17,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0x141B2432),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${ws.boards.length}',
                          style: const TextStyle(
                            color: Color(0xFF5A6475),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Review & Feedback',
                        onPressed: _openReviewScreen,
                        icon: const Icon(
                          Icons.rate_review_outlined,
                          color: Color(0xFFB47A2A),
                          size: 20,
                        ),
                      ),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          foregroundColor: const Color(0xFF1D4ED8),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        ),
                        onPressed: _openCreateBoardDialog,
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text(
                          'New',
                          style: TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final opt in const [
                          ('all', 'All Boards'),
                          ('diary', '📖 Diary'),
                          ('grid', '▦ Grid'),
                          ('blank', '⬜ Blank'),
                        ])
                          Padding(
                            padding: const EdgeInsets.only(right: 7),
                            child: ChoiceChip(
                              label: Text(opt.$2),
                              selected: _styleFilter == opt.$1,
                              selectedColor: const Color(0xFF1B2432),
                              backgroundColor: const Color(0xFFFFFDF8),
                              side: const BorderSide(color: Color(0x201B2432)),
                              labelStyle: TextStyle(
                                color: _styleFilter == opt.$1
                                    ? const Color(0xFFFAF6EE)
                                    : const Color(0xFF5A6475),
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                              onSelected: (_) => setState(() => _styleFilter = opt.$1),
                            ),
                          ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 14),

                  // ── 5. BOARDS GALLERY GRID WITH LIVE MINIATURE PREVIEWS ──
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: filteredBoards.length + 1,
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      crossAxisSpacing: 12,
                      mainAxisSpacing: 12,
                      childAspectRatio: 0.96,
                    ),
                    itemBuilder: (_, idx) {
                      if (idx == filteredBoards.length) {
                        return _NewBoardCard(onTap: _openCreateBoardDialog);
                      }
                      final b = filteredBoards[idx];
                      final isActive = b.id == ws.activeBoardId;
                      final isReadOnly = !BoardAccessPolicy.canEditOnMobile(
                        origin: b.origin,
                        gatewayConnected: connected,
                      );
                      return _BoardGalleryCard(
                        board: b,
                        isActive: isActive,
                        isReadOnly: isReadOnly,
                        updatedLabel: _formatUpdated(b.updatedAt),
                        onTap: () => _enterBoard(
                          boardId: b.id,
                          title: b.title,
                          paperStyle: b.paperStyle,
                        ),
                        onExportPdf: () => _exportBoardPdfFromHome(b),
                        onRename: () => _openRenameBoardDialog(b),
                        onDelete: () => _confirmDeleteBoard(b),
                      );
                    },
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

class _BoardGalleryCard extends StatelessWidget {
  final BoardSummary board;
  final bool isActive;
  final bool isReadOnly;
  final String updatedLabel;
  final VoidCallback onTap;
  final VoidCallback onExportPdf;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  const _BoardGalleryCard({
    required this.board,
    required this.isActive,
    required this.isReadOnly,
    required this.updatedLabel,
    required this.onTap,
    required this.onExportPdf,
    required this.onRename,
    required this.onDelete,
  });

  String get _styleLabel {
    switch (board.paperStyle) {
      case 'grid':
        return 'Grid';
      case 'blank':
        return 'Blank';
      default:
        return 'Diary';
    }
  }

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFAFFFDF8),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: isActive
                ? const Color(0x88059669)
                : const Color(0x221B2432),
            width: isActive ? 1.5 : 1.0,
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x102D2416),
              blurRadius: 14,
              offset: Offset(0, 5),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Miniature live paper preview
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CustomPaint(
                    painter: _BoardPreviewPainter(
                      paperStyle: board.paperStyle,
                      preview: board.preview,
                    ),
                  ),
                  Positioned(
                    top: 7,
                    left: 7,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: const Color(0xEBFFFDF8),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: const Color(0x221B2432)),
                      ),
                      child: Text(
                        _styleLabel,
                        style: const TextStyle(
                          color: Color(0xFF5A6475),
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 6,
                    left: 7,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: board.isMobileOrigin
                            ? const Color(0xEEFEF3C7)
                            : const Color(0xEEDBEAFE),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: board.isMobileOrigin
                              ? const Color(0x88B47A2A)
                              : const Color(0x661D4ED8),
                        ),
                      ),
                      child: Text(
                        board.isMobileOrigin
                            ? '📱 Mobile'
                            : (isReadOnly ? '🔒 PC • View' : '💻 PC'),
                        style: TextStyle(
                          color: board.isMobileOrigin
                              ? const Color(0xFF92400E)
                              : const Color(0xFF1E40AF),
                          fontSize: 9.2,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                  if (isActive)
                    Positioned(
                      top: 7,
                      right: 7,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFF059669),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          'ACTIVE',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.4,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Container(
              height: 1,
              color: const Color(0x181B2432),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(11, 9, 4, 9),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          board.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF1B2432),
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${board.itemCount} items • $updatedLabel',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF5A6475),
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    padding: EdgeInsets.zero,
                    iconSize: 18,
                    iconColor: const Color(0xFF5A6475),
                    color: const Color(0xFFFFFDF8),
                    onSelected: (val) {
                      if (val == 'pdf') onExportPdf();
                      if (val == 'rename') onRename();
                      if (val == 'delete') onDelete();
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'pdf', child: Text('📄 Export PDF')),
                      PopupMenuItem(value: 'rename', child: Text('Rename')),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text('Delete', style: TextStyle(color: Color(0xFFDC2626))),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NewBoardCard extends StatelessWidget {
  final VoidCallback onTap;

  const _NewBoardCard({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0x99FFFDF8),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: const Color(0x361D4ED8),
            width: 1.4,
          ),
        ),
        padding: const EdgeInsets.all(14),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: const Color(0x1C1D4ED8),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(Icons.add_rounded, color: Color(0xFF1D4ED8), size: 26),
            ),
            const SizedBox(height: 10),
            const Text(
              'New Board',
              style: TextStyle(
                color: Color(0xFF1B2432),
                fontSize: 14,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 3),
            const Text(
              'Start a fresh diary page',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Color(0xFF5A6475),
                fontSize: 11,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BoardPreviewPainter extends CustomPainter {
  final String paperStyle;
  final BoardPreview preview;

  const _BoardPreviewPainter({
    required this.paperStyle,
    required this.preview,
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFAF6EE));

    if (paperStyle == 'diary') {
      final linePaint = Paint()
        ..color = const Color(0x456C95C4)
        ..strokeWidth = 0.7;
      for (double y = 14; y < size.height; y += 14) {
        canvas.drawLine(Offset(0, y), Offset(size.width, y), linePaint);
      }
      final marginPaint = Paint()
        ..color = const Color(0x58DA626A)
        ..strokeWidth = 0.9;
      canvas.drawLine(Offset(18, 0), Offset(18, size.height), marginPaint);
      canvas.drawLine(Offset(20.5, 0), Offset(20.5, size.height), marginPaint);
    } else if (paperStyle == 'grid') {
      final gp = Paint()
        ..color = const Color(0x367492B4)
        ..strokeWidth = 0.7;
      for (double x = 14; x < size.width; x += 14) {
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), gp);
      }
      for (double y = 14; y < size.height; y += 14) {
        canvas.drawLine(Offset(0, y), Offset(size.width, y), gp);
      }
    }

    if (preview.empty) return;

    const pad = 9.0;
    final uw = size.width - pad * 2;
    final uh = size.height - pad * 2;
    Offset mapPt(double nx, double ny) => Offset(pad + nx * uw, pad + ny * uh);

    for (final st in preview.strokes) {
      if (st.points.isEmpty) continue;
      final paint = Paint()
        ..color = st.isHighlighter ? st.color.withValues(alpha: 0.28) : st.color
        ..strokeWidth = st.isHighlighter ? 4.5 : 1.45
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      final path = Path();
      final p0 = mapPt(st.points.first.dx, st.points.first.dy);
      path.moveTo(p0.dx, p0.dy);
      for (int i = 1; i < st.points.length; i++) {
        final pt = mapPt(st.points[i].dx, st.points[i].dy);
        path.lineTo(pt.dx, pt.dy);
      }
      canvas.drawPath(path, paint);
    }

    for (final sh in preview.shapes) {
      final paint = Paint()
        ..color = sh.color
        ..strokeWidth = 1.3
        ..style = PaintingStyle.stroke;
      final a = mapPt(sh.x1, sh.y1);
      final b = mapPt(sh.x2, sh.y2);
      final rect = Rect.fromPoints(a, b);
      if (sh.shape == 'ellipse') {
        canvas.drawOval(rect, paint);
      } else if (sh.shape == 'line' || sh.shape == 'arrow') {
        canvas.drawLine(a, b, paint);
      } else {
        canvas.drawRect(rect, paint);
      }
    }

    for (final tx in preview.texts) {
      final p = mapPt(tx.x, tx.y);
      if (tx.sticky) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(p.dx, p.dy, 26, 14),
            const Radius.circular(3),
          ),
          Paint()..color = const Color(0xFFFEF3C7),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BoardPreviewPainter oldDelegate) =>
      oldDelegate.paperStyle != paperStyle || oldDelegate.preview != preview;
}

class _SubtleDiaryGridBackdrop extends CustomPainter {
  const _SubtleDiaryGridBackdrop();

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0x1E6C95C4)
      ..strokeWidth = 1.0;
    for (double y = 36; y < size.height; y += 36) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

