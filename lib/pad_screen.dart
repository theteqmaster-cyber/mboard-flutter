import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'diary_painter.dart';
import 'mboard_pdf_generator.dart';
import 'models.dart';
import 'qr_scan_screen.dart';
import 'ws_client.dart';

enum PadTool { fineNib, pen, highlighter, eraser }

class PadScreen extends StatefulWidget {
  final MBoardWsClient ws;
  final String? initialBoardId;
  final String? initialTitle;
  final String? initialPaperStyle;

  const PadScreen({
    super.key,
    required this.ws,
    this.initialBoardId,
    this.initialTitle,
    this.initialPaperStyle,
  });

  @override
  State<PadScreen> createState() => _PadScreenState();
}

class _PadScreenState extends State<PadScreen> {
  String? _boardId;
  String _boardTitle = 'Diary Page 1';
  String _paperStyle = 'diary';
  String _origin = 'gateway';
  int _version = 1;
  double _marginLeft = 24.0;
  double _marginRight = 516.0;
  String _createdAt = '';
  String _updatedAt = '';
  BoardFrame _frame = BoardFrame();
  List<BoardItem> _items = [];
  final Map<String, BoardItem> _remoteLiveStrokes = {};
  final List<BoardItem> _offlineQueue = [];
  final List<List<BoardItem>> _localUndoStack = [];
  final List<List<BoardItem>> _localRedoStack = [];

  // Active drawing state
  PadTool _tool = PadTool.fineNib;
  DiaryInkPreset _ink = DiaryInkPreset.palette.first;
  bool _toolbarCollapsed = false;
  bool _panLocked = true; // Locked by default so palm touches never shift page
  bool _zoomLocked = false; // Lock Current Zoom: pan-only smooth writing!

  // Pointer tracking (raw Listener for zero GestureArena latency!)
  final Map<int, Offset> _activePointers = {};
  int? _drawingPointerId;
  Offset? _readOnlyPanLast;
  BoardItem? _activeLocalStroke;
  final List<List<double>> _pendingDeltaPts = [];
  int _lastFlushMs = 0;
  final Set<String> _erasedIdsThisSweep = {};

  // Two-finger pan/zoom tracking when unlocked
  Offset? _lastTwoFingerMid;
  double? _lastTwoFingerDist;

  final math.Random _rng = math.Random();
  Size _canvasSize = Size.zero;

  bool get _isReadOnly => !BoardAccessPolicy.canEditOnMobile(
        origin: _origin,
        gatewayConnected: widget.ws.connected,
      );

  @override
  void initState() {
    super.initState();
    _enterLandscapeMode();

    _boardId = widget.initialBoardId ?? widget.ws.activeBoardId;
    if (widget.initialTitle != null && widget.initialTitle!.isNotEmpty) {
      _boardTitle = widget.initialTitle!;
    }
    if (widget.initialPaperStyle != null && widget.initialPaperStyle!.isNotEmpty) {
      _paperStyle = widget.initialPaperStyle!;
    }

    // Hydrate immediately from cached active board payload if matching
    final cached = widget.ws.activeBoardPayload;
    if (cached != null) {
      final cachedId = cached['id']?.toString();
      if (_boardId == null || cachedId == _boardId) {
        _applyBoardPayload(cached);
      }
    }

    // Also hydrate full persisted board record from local SQLite (100% offline-capable!)
    unawaited(_hydrateFromLocalStore());

    widget.ws.onMessage = _handleWsMessage;
    widget.ws.onConnected = _flushOfflineQueueIfAny;
    widget.ws.addListener(_onWsStatusChange);
  }

  Future<void> _hydrateFromLocalStore() async {
    final bid = _boardId;
    if (bid == null || bid.isEmpty) return;
    final rec = await widget.ws.loadLocalBoard(bid);
    if (rec == null || !mounted) return;
    setState(() {
      _boardId = rec.id;
      _boardTitle = rec.title;
      _paperStyle = rec.paperStyle;
      _origin = rec.origin;
      _version = rec.version;
      _marginLeft = rec.marginLeft;
      _marginRight = rec.marginRight;
      _createdAt = rec.createdAt;
      _updatedAt = rec.updatedAt;
      _frame = rec.frame.copy();
      _items = List<BoardItem>.from(rec.items);
    });
  }

  LocalBoardRecord _snapshotLocalRecord() {
    final nowIso = DateTime.now().toIso8601String();
    return LocalBoardRecord(
      id: _boardId ?? 'mbrd_local',
      title: _boardTitle,
      paperStyle: _paperStyle,
      origin: _origin,
      ownerDeviceId: widget.ws.deviceId,
      version: _version,
      marginLeft: _marginLeft,
      marginRight: _marginRight,
      items: List<BoardItem>.from(_items),
      frame: _frame.copy(),
      createdAt: _createdAt.isNotEmpty ? _createdAt : nowIso,
      updatedAt: nowIso,
    );
  }

  Future<void> _persistLocalState({bool backupIfMobile = true}) async {
    if (_boardId == null || _boardId!.isEmpty) return;
    final rec = _snapshotLocalRecord();
    if (backupIfMobile) {
      await widget.ws.persistLocalBoardAndBackup(rec);
      _version = rec.version;
      _updatedAt = rec.updatedAt;
    } else {
      await widget.ws.localStore.saveRecord(rec, bumpVersion: false);
    }
  }

  void _pushLocalUndo() {
    _localUndoStack.add(List<BoardItem>.from(_items));
    if (_localUndoStack.length > 40) _localUndoStack.removeAt(0);
    _localRedoStack.clear();
  }

  void _enterLandscapeMode() {
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  void _restorePortraitMode() {
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  void _applyBoardPayload(Map<String, dynamic> board) {
    _boardId = (board['id'] ?? _boardId)?.toString();
    _boardTitle = (board['title'] ?? 'Diary Page').toString();
    _paperStyle = (board['paper_style'] ?? 'diary').toString();
    _origin = BoardAccessPolicy.normalizeOrigin(board['origin']?.toString());
    _version = (board['version'] as num?)?.toInt() ?? _version;
    _marginLeft = (board['margin_left'] as num?)?.toDouble() ??
        (_origin == 'mobile' ? 24.0 : 36.0);
    _marginRight = (board['margin_right'] as num?)?.toDouble() ??
        (_origin == 'mobile' ? 516.0 : 924.0);
    _createdAt = (board['created_at'] ?? _createdAt).toString();
    _updatedAt = (board['updated_at'] ?? _updatedAt).toString();
    if (board['frame'] is Map) {
      _frame = BoardFrame.fromJson(
        Map<String, dynamic>.from(board['frame'] as Map),
      );
    }
    _items = ((board['items'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => BoardItem.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  @override
  void dispose() {
    if (widget.ws.onMessage == _handleWsMessage) {
      widget.ws.onMessage = null;
    }
    if (widget.ws.onConnected == _flushOfflineQueueIfAny) {
      widget.ws.onConnected = null;
    }
    widget.ws.removeListener(_onWsStatusChange);
    _restorePortraitMode();
    super.dispose();
  }

  void _onWsStatusChange() {
    if (mounted) setState(() {});
  }

  String _newId() =>
      'm_${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}_${_rng.nextInt(99999).toRadixString(36)}';

  double get _currentStrokeWidth {
    switch (_tool) {
      case PadTool.fineNib:
        return 2.1;
      case PadTool.pen:
        return 3.4;
      case PadTool.highlighter:
        return 3.8;
      case PadTool.eraser:
        return 14.0;
    }
  }

  void _flushOfflineQueueIfAny() {
    if (_offlineQueue.isEmpty || !widget.ws.connected) return;
    final batch = _offlineQueue.map((e) => e.toJson()).toList();
    widget.ws.send({
      't': 'add_batch',
      if (_boardId != null) 'board_id': _boardId,
      'items': batch,
    });
    if (mounted) {
      setState(() => _offlineQueue.clear());
    }
  }

  void _handleWsMessage(Map<String, dynamic> msg) {
    if (!mounted) return;
    final t = msg['t'];

    if (t == 'sync_state') {
      final board = msg['board'];
      if (board is Map<String, dynamic>) {
        final incomingId = board['id']?.toString();
        if (_boardId != null && incomingId != null && incomingId != _boardId) {
          return;
        }
        setState(() {
          _applyBoardPayload(board);
          _remoteLiveStrokes.clear();
        });
      }
      _flushOfflineQueueIfAny();
      return;
    }

    // Filter live messages to ONLY the currently open board!
    final msgBid = msg['board_id']?.toString();
    if (msgBid != null && msgBid.isNotEmpty && _boardId != null && msgBid != _boardId) {
      return;
    }

    if (t == 'board_synced' && msg['board'] is Map) {
      final b = Map<String, dynamic>.from(msg['board'] as Map);
      if (b['id']?.toString() == _boardId) {
        setState(() {
          _applyBoardPayload(b);
          _remoteLiveStrokes.clear();
        });
      }
      return;
    }

    if (t == 's0') {
      final id = (msg['id'] ?? '').toString();
      if (id.isEmpty) return;
      setState(() {
        _remoteLiveStrokes[id] = BoardItem(
          id: id,
          type: 'stroke',
          tool: (msg['tool'] ?? 'pen').toString(),
          colorHex: (msg['color'] ?? '#1B2432').toString(),
          width: (msg['width'] as num?)?.toDouble() ?? 2.8,
          points: [
            Offset(
              (msg['x'] as num?)?.toDouble() ?? 0,
              (msg['y'] as num?)?.toDouble() ?? 0,
            ),
          ],
        );
      });
      return;
    }

    if (t == 'sp') {
      final id = (msg['id'] ?? '').toString();
      final st = _remoteLiveStrokes[id];
      final rawPts = msg['pts'];
      if (st != null && rawPts is List) {
        for (final p in rawPts) {
          if (p is List && p.length >= 2) {
            st.points.add(Offset(
              (p[0] as num).toDouble(),
              (p[1] as num).toDouble(),
            ));
          }
        }
        setState(() {});
      }
      return;
    }

    if (t == 's1' && msg['item'] is Map) {
      final item = BoardItem.fromJson(Map<String, dynamic>.from(msg['item'] as Map));
      setState(() {
        _remoteLiveStrokes.remove(item.id);
        final idx = _items.indexWhere((x) => x.id == item.id);
        if (idx >= 0) {
          _items[idx] = item;
        } else {
          _items.add(item);
        }
      });
      return;
    }

    if (t == 'add' && msg['item'] is Map) {
      final item = BoardItem.fromJson(Map<String, dynamic>.from(msg['item'] as Map));
      setState(() {
        final idx = _items.indexWhere((x) => x.id == item.id);
        if (idx >= 0) {
          _items[idx] = item;
        } else {
          _items.add(item);
        }
      });
      return;
    }

    if (t == 'upd' && msg['item'] is Map) {
      final item = BoardItem.fromJson(Map<String, dynamic>.from(msg['item'] as Map));
      setState(() {
        final idx = _items.indexWhere((x) => x.id == item.id);
        if (idx >= 0) _items[idx] = item;
      });
      return;
    }

    if (t == 'del' && msg['ids'] is List) {
      final rm = (msg['ids'] as List).map((e) => e.toString()).toSet();
      setState(() => _items.removeWhere((x) => rm.contains(x.id)));
      return;
    }

    if (t == 'replace_items' && msg['items'] is List) {
      setState(() {
        _items = (msg['items'] as List)
            .whereType<Map>()
            .map((e) => BoardItem.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        _remoteLiveStrokes.clear();
      });
      return;
    }

    if (t == 'frame' && msg['frame'] is Map) {
      setState(() {
        _frame = BoardFrame.fromJson(
          Map<String, dynamic>.from(msg['frame'] as Map),
        );
      });
      return;
    }

    if (t == 'paper_style' && msg['style'] != null) {
      setState(() => _paperStyle = msg['style'].toString());
    }
  }

  // ── ERASER HIT TEST ──
  double _distToSeg(Offset p, Offset a, Offset b) {
    final dx = b.dx - a.dx;
    final dy = b.dy - a.dy;
    final lenSq = dx * dx + dy * dy;
    if (lenSq == 0) return (p - a).distance;
    final t = (((p.dx - a.dx) * dx + (p.dy - a.dy) * dy) / lenSq).clamp(0.0, 1.0);
    return (p - Offset(a.dx + t * dx, a.dy + t * dy)).distance;
  }

  void _eraseAtWorld(Offset wpt) {
    const tol = 18.0;
    final toRemove = <String>[];
    for (final it in _items) {
      if (_erasedIdsThisSweep.contains(it.id)) continue;
      if (it.type == 'stroke' && it.points.isNotEmpty) {
        if (it.points.length == 1) {
          if ((wpt - it.points.first).distance <= tol + it.width) {
            toRemove.add(it.id);
          }
        } else {
          for (var i = 0; i < it.points.length - 1; i++) {
            if (_distToSeg(wpt, it.points[i], it.points[i + 1]) <= tol + it.width) {
              toRemove.add(it.id);
              break;
            }
          }
        }
      } else if (it.type == 'shape') {
        final rect =
            Rect.fromPoints(Offset(it.x1, it.y1), Offset(it.x2, it.y2)).inflate(tol);
        if (rect.contains(wpt)) toRemove.add(it.id);
      } else if (it.type == 'text') {
        final rect = Rect.fromLTWH(it.x, it.y, 180, 60).inflate(tol);
        if (rect.contains(wpt)) toRemove.add(it.id);
      }
    }
    if (toRemove.isNotEmpty) {
      _erasedIdsThisSweep.addAll(toRemove);
      setState(() {
        _items.removeWhere((it) => toRemove.contains(it.id));
        _offlineQueue.removeWhere((it) => toRemove.contains(it.id));
      });
    }
  }

  // ── RAW ZERO-LATENCY POINTER HANDLERS ──
  void _onPointerDown(PointerDownEvent e) {
    _activePointers[e.pointer] = e.localPosition;

    if (_activePointers.length == 2 && (!_panLocked || _isReadOnly)) {
      _cancelLocalStrokeIfTiny();
      _readOnlyPanLast = null;
      final pts = _activePointers.values.toList();
      _lastTwoFingerMid = (pts[0] + pts[1]) * 0.5;
      _lastTwoFingerDist = (pts[0] - pts[1]).distance;
      return;
    }

    if (_activePointers.length > 1 || _drawingPointerId != null) return;

    // In Read-Only mode (Gateway board while offline), 1-finger drag pans smoothly for reading!
    if (_isReadOnly) {
      _drawingPointerId = e.pointer;
      _readOnlyPanLast = e.localPosition;
      return;
    }

    _drawingPointerId = e.pointer;
    final wpt = DiaryCanvasPainter.screenToWorld(
      e.localPosition,
      _canvasSize,
      _frame,
    );

    if (_tool == PadTool.eraser) {
      _pushLocalUndo();
      _erasedIdsThisSweep.clear();
      _eraseAtWorld(wpt);
      return;
    }

    final id = _newId();
    final toolName = _tool == PadTool.highlighter ? 'highlighter' : 'pen';
    final w = _currentStrokeWidth;
    final st = BoardItem(
      id: id,
      type: 'stroke',
      tool: toolName,
      colorHex: _ink.hex,
      width: w,
      points: [wpt],
    );
    _activeLocalStroke = st;
    _pendingDeltaPts.clear();
    _lastFlushMs = DateTime.now().millisecondsSinceEpoch;

    if (widget.ws.connected) {
      widget.ws.send({
        't': 's0',
        if (_boardId != null) 'board_id': _boardId,
        'id': id,
        'tool': toolName,
        'color': _ink.hex,
        'width': double.parse(w.toStringAsFixed(2)),
        'x': double.parse(wpt.dx.toStringAsFixed(2)),
        'y': double.parse(wpt.dy.toStringAsFixed(2)),
      });
    }
    setState(() {});
  }

  void _onPointerMove(PointerMoveEvent e) {
    _activePointers[e.pointer] = e.localPosition;

    if (_activePointers.length == 2 && (!_panLocked || _isReadOnly) && _lastTwoFingerMid != null) {
      final pts = _activePointers.values.toList();
      final mid = (pts[0] + pts[1]) * 0.5;
      final dist = (pts[0] - pts[1]).distance;
      final t = DiaryCanvasPainter.computeTransform(_canvasSize, _frame);

      final deltaScreen = mid - _lastTwoFingerMid!;
      _frame.x -= deltaScreen.dx / t.scale;
      _frame.y -= deltaScreen.dy / t.scale;

      // Lock Current Zoom: when _zoomLocked is ON, 2-finger drag ONLY pans camera cleanly!
      if (!_zoomLocked && _lastTwoFingerDist != null && _lastTwoFingerDist! > 20 && dist > 20) {
        final ratio = (_lastTwoFingerDist! / dist).clamp(0.88, 1.12);
        final cx = _frame.x + _frame.w * 0.5;
        final cy = _frame.y + _frame.h * 0.5;
        final newW = (_frame.w * ratio).clamp(320.0, 2400.0);
        final newH = newW * 9.0 / 16.0;
        _frame.w = newW;
        _frame.h = newH;
        _frame.x = cx - newW * 0.5;
        _frame.y = cy - newH * 0.5;
      }

      _lastTwoFingerMid = mid;
      _lastTwoFingerDist = dist;
      setState(() {});
      return;
    }

    if (e.pointer != _drawingPointerId) return;

    if (_isReadOnly && _readOnlyPanLast != null) {
      final t = DiaryCanvasPainter.computeTransform(_canvasSize, _frame);
      final delta = e.localPosition - _readOnlyPanLast!;
      _frame.x -= delta.dx / t.scale;
      _frame.y -= delta.dy / t.scale;
      _readOnlyPanLast = e.localPosition;
      setState(() {});
      return;
    }
    final wpt = DiaryCanvasPainter.screenToWorld(
      e.localPosition,
      _canvasSize,
      _frame,
    );

    if (_tool == PadTool.eraser) {
      _eraseAtWorld(wpt);
      return;
    }

    final st = _activeLocalStroke;
    if (st == null) return;
    final prev = st.points.last;
    if ((wpt - prev).distance < 1.1) return;

    st.points.add(wpt);
    _pendingDeltaPts.add([
      double.parse(wpt.dx.toStringAsFixed(2)),
      double.parse(wpt.dy.toStringAsFixed(2)),
    ]);

    final now = DateTime.now().millisecondsSinceEpoch;
    if (widget.ws.connected && now - _lastFlushMs >= 10 && _pendingDeltaPts.isNotEmpty) {
      widget.ws.send({
        't': 'sp',
        'id': st.id,
        'pts': List<List<double>>.from(_pendingDeltaPts),
      });
      _pendingDeltaPts.clear();
      _lastFlushMs = now;
    }
    setState(() {});
  }

  void _onPointerUpOrCancel(PointerEvent e) {
    _activePointers.remove(e.pointer);

    if (_lastTwoFingerMid != null && _activePointers.length < 2) {
      _lastTwoFingerMid = null;
      _lastTwoFingerDist = null;
      if (!_isReadOnly) {
        if (widget.ws.connected) {
          widget.ws.send({
            't': 'frame',
            if (_boardId != null) 'board_id': _boardId,
            'frame': _frame.toJson(),
          });
        }
        unawaited(_persistLocalState(backupIfMobile: _origin == 'mobile'));
      }
    }

    if (e.pointer != _drawingPointerId) return;
    _drawingPointerId = null;
    if (_readOnlyPanLast != null) {
      _readOnlyPanLast = null;
      return;
    }

    if (_tool == PadTool.eraser) {
      if (_erasedIdsThisSweep.isNotEmpty) {
        if (widget.ws.connected) {
          widget.ws.send({
            't': 'del',
            if (_boardId != null) 'board_id': _boardId,
            'ids': _erasedIdsThisSweep.toList(),
          });
        }
        unawaited(_persistLocalState(backupIfMobile: _origin == 'mobile'));
      }
      _erasedIdsThisSweep.clear();
      return;
    }

    final st = _activeLocalStroke;
    _activeLocalStroke = null;
    if (st == null) return;

    _pushLocalUndo();
    if (widget.ws.connected) {
      if (_pendingDeltaPts.isNotEmpty) {
        widget.ws.send({
          't': 'sp',
          'id': st.id,
          'pts': List<List<double>>.from(_pendingDeltaPts),
        });
        _pendingDeltaPts.clear();
      }
      widget.ws.send({'t': 's1', 'id': st.id});
      setState(() => _items.add(st));
      unawaited(_persistLocalState(backupIfMobile: _origin == 'mobile'));
    } else {
      _pendingDeltaPts.clear();
      // Mobile-origin boards save directly into local SQLite cleanly offline!
      setState(() => _items.add(st));
      unawaited(_persistLocalState(backupIfMobile: false));
    }
  }

  void _fitToRedMargins() {
    final span = math.max(320.0, (_marginRight - _marginLeft) + 48.0);
    setState(() {
      _frame.x = _marginLeft - 24.0;
      _frame.w = span;
      _frame.h = span * 9.0 / 16.0;
    });
    if (!_isReadOnly && widget.ws.connected) {
      widget.ws.send({
        't': 'frame',
        if (_boardId != null) 'board_id': _boardId,
        'frame': _frame.toJson(),
      });
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 1),
        content: Text('Snapped camera to Red Margins'),
      ),
    );
  }

  Future<void> _exportBoardPdf() async {
    final res = MBoardPdfGenerator.generateBoardPdf(
      title: _boardTitle,
      paperStyle: _paperStyle,
      origin: _origin,
      items: _items,
      marginLeft: _marginLeft,
      marginRight: _marginRight,
      frame: _frame,
      createdAt: _createdAt,
      updatedAt: _updatedAt,
    );
    if (!mounted) return;
    await MBoardPdfGenerator.exportAndPresentSheet(
      context: context,
      result: res,
      title: _boardTitle,
    );
  }

  void _cancelLocalStrokeIfTiny() {
    if (_activeLocalStroke != null && _activeLocalStroke!.points.length <= 3) {
      _activeLocalStroke = null;
      _pendingDeltaPts.clear();
      _drawingPointerId = null;
    }
  }

  void _shiftFrameDownLines() {
    setState(() => _frame.y += 144.0);
    widget.ws.send({
      't': 'frame',
      if (_boardId != null) 'board_id': _boardId,
      'frame': _frame.toJson(),
    });
  }

  Future<void> _scanQrFromPad() async {
    _restorePortraitMode();
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => QrScanScreen(ws: widget.ws)),
    );
    if (mounted) {
      _enterLandscapeMode();
    }
  }

  void _openHostSettingsDialog() {
    final ctrl = TextEditingController(text: widget.ws.hostDisplay);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFFFFFDF8),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'mBoard PC Connection',
          style: TextStyle(color: Color(0xFF1B2432), fontWeight: FontWeight.w800),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.ws.connected
                    ? 'Linked to ${widget.ws.hostDisplay}${widget.ws.latencyMs != null ? ' • ${widget.ws.latencyMs}ms' : ''}'
                    : widget.ws.statusMessage,
                style: const TextStyle(color: Color(0xFF5A6475), fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF059669),
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _scanQrFromPad();
                      },
                      icon: const Icon(Icons.qr_code_scanner_rounded, size: 17),
                      label: const Text('Scan PC QR'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        widget.ws.discoverAndConnect(forceScan: true);
                      },
                      icon: const Icon(Icons.radar_rounded, size: 17),
                      label: const Text('Auto-Find'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                style: const TextStyle(color: Color(0xFF1B2432)),
                decoration: InputDecoration(
                  hintText: '192.168.0.10:8790',
                  filled: true,
                  fillColor: const Color(0xFFF3EDE1),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ],
          ),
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
            onPressed: () {
              final v = ctrl.text.trim();
              Navigator.pop(ctx);
              if (v.isNotEmpty) widget.ws.pairFromRawInput(v);
            },
            child: const Text('Connect'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final connected = widget.ws.connected;
    final linkedPc = connected && widget.ws.desktopPeers > 0;
    final ms = widget.ws.latencyMs;

    return Scaffold(
      backgroundColor: const Color(0xFFFAF6EE),
      body: LayoutBuilder(
        builder: (ctx, constraints) {
          _canvasSize = Size(constraints.maxWidth, constraints.maxHeight);
          return Stack(
            children: [
              // ── FULL-BLEED ZERO-LATENCY RULED DIARY DRAWING SLATE ──
              Positioned.fill(
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: _onPointerDown,
                  onPointerMove: _onPointerMove,
                  onPointerUp: _onPointerUpOrCancel,
                  onPointerCancel: _onPointerUpOrCancel,
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: DiaryCanvasPainter(
                        frame: _frame,
                        paperStyle: _paperStyle,
                        marginLeft: _marginLeft,
                        marginRight: _marginRight,
                        items: _items,
                        remoteLiveStrokes: _remoteLiveStrokes,
                        activeLocalStroke: _activeLocalStroke,
                        offlineQueue: _offlineQueue,
                      ),
                    ),
                  ),
                ),
              ),

              // ── READ-ONLY BANNER (GATEWAY BOARD VIEWED OFFLINE) ──
              if (_isReadOnly)
                Positioned(
                  bottom: 12,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                      decoration: BoxDecoration(
                        color: const Color(0xF5FEF3C7),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: const Color(0x88D97706), width: 1.2),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x181B2432),
                            blurRadius: 10,
                            offset: Offset(0, 3),
                          ),
                        ],
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.lock_rounded, size: 14, color: Color(0xFF92400E)),
                          SizedBox(width: 6),
                          Text(
                            'Gateway Board • Read-Only Offline (Drag to Pan • Connect to Edit)',
                            style: TextStyle(
                              color: Color(0xFF92400E),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // ── COLLAPSED CORNER BUTTON (MAX BREATHING ROOM MODE) ──
              if (_toolbarCollapsed)
                Positioned(
                  top: 10,
                  right: 12,
                  child: SafeArea(
                    child: GestureDetector(
                      onTap: () => setState(() => _toolbarCollapsed = false),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 7),
                        decoration: BoxDecoration(
                          color: const Color(0xEBFFFDF8),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: const Color(0x2A1B2432)),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x181B2432),
                              blurRadius: 12,
                              offset: Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: linkedPc
                                    ? const Color(0xFF10B981)
                                    : (connected
                                        ? const Color(0xFF3B82F6)
                                        : const Color(0xFFF59E0B)),
                              ),
                            ),
                            const SizedBox(width: 7),
                            const Text(
                              'Tools',
                              style: TextStyle(
                                color: Color(0xFF1B2432),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                )
              else
                // ── CLEAN FLOATING TOP DIARY TOOL BAR (COMPACT, ZERO CLUTTER) ──
                Positioned(
                  top: 8,
                  left: 12,
                  right: 12,
                  child: SafeArea(
                    child: Row(
                      children: [
                        // Back to Landing Dash button
                        GestureDetector(
                          onTap: () => Navigator.of(context).pop(),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 7),
                            decoration: BoxDecoration(
                              color: const Color(0xEBFFFDF8),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: const Color(0x261B2432)),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x161B2432),
                                  blurRadius: 10,
                                  offset: Offset(0, 3),
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.arrow_back_rounded,
                              size: 16,
                              color: Color(0xFF1B2432),
                            ),
                          ),
                        ),
                        const SizedBox(width: 7),
                        // Status pill (QR + connection telemetry)
                        GestureDetector(
                          onTap: _openHostSettingsDialog,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 11, vertical: 7),
                            decoration: BoxDecoration(
                              color: const Color(0xEBFFFDF8),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: linkedPc
                                    ? const Color(0x66059669)
                                    : const Color(0x261B2432),
                              ),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x161B2432),
                                  blurRadius: 10,
                                  offset: Offset(0, 3),
                                ),
                              ],
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: linkedPc
                                        ? const Color(0xFF10B981)
                                        : (connected
                                            ? const Color(0xFF3B82F6)
                                            : const Color(0xFFF59E0B)),
                                  ),
                                ),
                                const SizedBox(width: 7),
                                Text(
                                  linkedPc
                                      ? 'PC Live${ms != null ? " • ${ms}ms" : ""}'
                                      : (connected
                                          ? _boardTitle
                                          : 'Offline • Pair QR'),
                                  style: TextStyle(
                                    color: linkedPc
                                        ? const Color(0xFF047857)
                                        : const Color(0xFF1B2432),
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const Spacer(),
                        // Main floating pen & ink pill
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xEBFFFDF8),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: const Color(0x241B2432)),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x181B2432),
                                blurRadius: 12,
                                offset: Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _ToolChip(
                                icon: Icons.edit_rounded,
                                label: 'Fine',
                                active: _tool == PadTool.fineNib,
                                onTap: () => setState(() => _tool = PadTool.fineNib),
                              ),
                              _ToolChip(
                                icon: Icons.brush_rounded,
                                label: 'Pen',
                                active: _tool == PadTool.pen,
                                onTap: () => setState(() => _tool = PadTool.pen),
                              ),
                              _ToolChip(
                                icon: Icons.border_color_rounded,
                                active: _tool == PadTool.highlighter,
                                onTap: () =>
                                    setState(() => _tool = PadTool.highlighter),
                              ),
                              _ToolChip(
                                icon: Icons.cleaning_services_rounded,
                                active: _tool == PadTool.eraser,
                                onTap: () => setState(() => _tool = PadTool.eraser),
                              ),
                              _divider(),
                              for (final p in DiaryInkPreset.palette)
                                GestureDetector(
                                  onTap: () => setState(() {
                                    _ink = p;
                                    if (_tool == PadTool.eraser) {
                                      _tool = PadTool.fineNib;
                                    }
                                  }),
                                  child: Container(
                                    width: 21,
                                    height: 21,
                                    margin: const EdgeInsets.symmetric(horizontal: 3),
                                    decoration: BoxDecoration(
                                      color: p.color,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: _ink.hex == p.hex
                                            ? const Color(0xFF1B2432)
                                            : Colors.white,
                                        width: _ink.hex == p.hex ? 2.4 : 1.5,
                                      ),
                                    ),
                                  ),
                                ),
                              _divider(),
                              _IconBtn(
                                icon: Icons.undo_rounded,
                                tooltip: 'Undo',
                                onTap: () {
                                  if (_isReadOnly) return;
                                  if (widget.ws.connected) {
                                    widget.ws.send({
                                      't': 'undo',
                                      if (_boardId != null) 'board_id': _boardId,
                                    });
                                  } else if (_localUndoStack.isNotEmpty) {
                                    _localRedoStack.add(List<BoardItem>.from(_items));
                                    setState(() => _items = _localUndoStack.removeLast());
                                    unawaited(_persistLocalState(backupIfMobile: false));
                                  }
                                },
                              ),
                              _IconBtn(
                                icon: Icons.redo_rounded,
                                tooltip: 'Redo',
                                onTap: () {
                                  if (_isReadOnly) return;
                                  if (widget.ws.connected) {
                                    widget.ws.send({
                                      't': 'redo',
                                      if (_boardId != null) 'board_id': _boardId,
                                    });
                                  } else if (_localRedoStack.isNotEmpty) {
                                    _localUndoStack.add(List<BoardItem>.from(_items));
                                    setState(() => _items = _localRedoStack.removeLast());
                                    unawaited(_persistLocalState(backupIfMobile: false));
                                  }
                                },
                              ),
                              _IconBtn(
                                icon: Icons.keyboard_double_arrow_down_rounded,
                                tooltip: 'Next diary lines',
                                onTap: _shiftFrameDownLines,
                              ),
                              _IconBtn(
                                icon: _panLocked
                                    ? Icons.pan_tool_alt_outlined
                                    : Icons.open_with_rounded,
                                active: !_panLocked,
                                tooltip: _panLocked
                                    ? 'Enable 2-finger pan'
                                    : 'Lock palm / pan',
                                onTap: () =>
                                    setState(() => _panLocked = !_panLocked),
                              ),
                              _IconBtn(
                                icon: _zoomLocked
                                    ? Icons.zoom_in_map_rounded
                                    : Icons.zoom_out_map_rounded,
                                active: _zoomLocked,
                                tooltip: _zoomLocked
                                    ? 'Zoom Locked (Pan-Only) — Tap to Unlock'
                                    : 'Lock Current Zoom (Pan-Only Writing)',
                                onTap: () {
                                  setState(() {
                                    _zoomLocked = !_zoomLocked;
                                    if (_zoomLocked) _panLocked = false;
                                  });
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      behavior: SnackBarBehavior.floating,
                                      duration: const Duration(seconds: 2),
                                      content: Text(
                                        _zoomLocked
                                            ? '🔒 Current zoom locked — 2-finger drag pans smoothly without changing zoom'
                                            : '🔓 Zoom unlocked — pinch freely to adjust scale',
                                      ),
                                    ),
                                  );
                                },
                              ),
                              _IconBtn(
                                icon: Icons.fit_screen_rounded,
                                tooltip: 'Fit Red Margins',
                                onTap: _fitToRedMargins,
                              ),
                              _IconBtn(
                                icon: Icons.picture_as_pdf_rounded,
                                tooltip: 'Export Multi-Page PDF',
                                onTap: _exportBoardPdf,
                              ),
                              _IconBtn(
                                icon: Icons.visibility_off_outlined,
                                tooltip: 'Hide toolbar for full page',
                                onTap: () =>
                                    setState(() => _toolbarCollapsed = true),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _divider() => Container(
        width: 1,
        height: 20,
        margin: const EdgeInsets.symmetric(horizontal: 5),
        color: const Color(0x221B2432),
      );
}

class _ToolChip extends StatelessWidget {
  final IconData icon;
  final String? label;
  final bool active;
  final VoidCallback onTap;

  const _ToolChip({
    required this.icon,
    this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: label != null ? 9 : 7,
          vertical: 6,
        ),
        margin: const EdgeInsets.symmetric(horizontal: 2),
        decoration: BoxDecoration(
          color: active ? const Color(0xFF1B2432) : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 16,
              color: active ? const Color(0xFFFAF6EE) : const Color(0xFF475569),
            ),
            if (label != null) ...[
              const SizedBox(width: 4),
              Text(
                label!,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: active
                      ? const Color(0xFFFAF6EE)
                      : const Color(0xFF475569),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _IconBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;

  const _IconBtn({
    required this.icon,
    required this.tooltip,
    this.active = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(6),
          margin: const EdgeInsets.symmetric(horizontal: 1),
          decoration: BoxDecoration(
            color: active ? const Color(0x221D4ED8) : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(
            icon,
            size: 18,
            color: active ? const Color(0xFF1D4ED8) : const Color(0xFF334155),
          ),
        ),
      ),
    );
  }
}
