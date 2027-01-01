import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

class _PadScreenState extends State<PadScreen>
    with SingleTickerProviderStateMixin {
  static const String _kAssWriteCfgKey = 'mboard_asswrite_cfg_v1';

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
  List<BoardItem> _offlinePendingItems = [];
  int _offlineBaseVersion = 0;
  final Map<String, BoardItem> _remoteLiveStrokes = {};
  final List<BoardItem> _offlineQueue = [];
  final List<List<BoardItem>> _localUndoStack = [];
  final List<List<BoardItem>> _localRedoStack = [];

  // Performance-First Deferred Sync (default OFF -> fast local writing + calm batches)
  bool _liveSync = false;
  final Map<String, BoardItem> _deferredAdded = {};
  final Set<String> _deferredDeleted = {};
  bool _deferredFrameDirty = false;
  Timer? _deferredTimer;
  Timer? _localSaveTimer;

  // Agent #1 assWrite (100% Offline Smooth Auto-Scroll Companion)
  bool _assWriteEnabled = true;
  int _assWriteTriggerPct = 76;
  int _assWriteDwellMs = 750;
  int _assWriteScrollLines = 4;
  int _assWriteCooldownMs = 1800;
  Timer? _assWriteDwellTimer;
  Timer? _assWriteChipTimer;
  Timer? _assWriteTelTimer;
  late final AnimationController _assWriteAnimCtrl;
  double _assWriteAnimStartY = 0.0;
  double _assWriteAnimTargetY = 0.0;
  int _assWriteLastScrollMs = 0;
  double _assWriteLastDeltaY = 0.0;
  bool _showAssWriteChip = false;
  int _assWriteChipLines = 4;
  int _telScrolls = 0;
  int _telLines = 0;
  int _telUndos = 0;
  int _telOverrides = 0;

  // Active drawing state
  PadTool _tool = PadTool.fineNib;
  DiaryInkPreset _ink = DiaryInkPreset.palette.first;
  bool _toolbarCollapsed = false;
  bool _inkPaletteOpen = false;
  bool _panLocked = true; // Locked by default so palm touches never shift page
  bool _zoomLocked = false; // Lock Current Zoom: pan-only smooth writing!

  // Pointer tracking (raw Listener for zero GestureArena latency!)
  final Map<int, Offset> _activePointers = {};
  int? _drawingPointerId;
  BoardItem? _activeLocalStroke;
  final List<List<double>> _pendingDeltaPts = [];
  int _lastFlushMs = 0;
  final Set<String> _erasedIdsThisSweep = {};

  // Two-finger pan/zoom tracking when unlocked
  Offset? _lastTwoFingerMid;
  double? _lastTwoFingerDist;

  final math.Random _rng = math.Random();
  Size _canvasSize = Size.zero;

  /// Non-blocking visual danger warning: true when editing a Gateway board offline!
  bool get _isConflictRisk => BoardAccessPolicy.isConflictRiskOnMobile(
        origin: _origin,
        gatewayConnected: widget.ws.connected,
      );

  int get _deferredPendingCount =>
      _deferredAdded.length +
      _deferredDeleted.length +
      (_deferredFrameDirty ? 1 : 0);

  @override
  void initState() {
    super.initState();
    _enterLandscapeMode();

    _assWriteAnimCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
    )..addListener(() {
        if (!mounted) return;
        final t = Curves.easeOutCubic.transform(_assWriteAnimCtrl.value);
        setState(() {
          _frame.y =
              _assWriteAnimStartY + (_assWriteAnimTargetY - _assWriteAnimStartY) * t;
        });
      });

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

    // Hydrate full persisted board record from local SQLite (100% offline-capable!)
    unawaited(_hydrateFromLocalStore());
    unawaited(_loadAssWriteConfig());

    _assWriteTelTimer = Timer.periodic(
      const Duration(seconds: 35),
      (_) => unawaited(_flushAssWriteTelemetry()),
    );

    widget.ws.onMessage = _handleWsMessage;
    widget.ws.onConnected = _onWsReconnected;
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
      _offlinePendingItems = List<BoardItem>.from(rec.offlinePendingItems);
      _offlineBaseVersion = rec.offlineBaseVersion;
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
      offlinePendingItems: List<BoardItem>.from(_offlinePendingItems),
      offlineBaseVersion: _offlineBaseVersion,
      frame: _frame.copy(),
      createdAt: _createdAt.isNotEmpty ? _createdAt : nowIso,
      updatedAt: nowIso,
    );
  }

  Future<void> _persistLocalState({
    bool bumpVersion = true,
    bool pushFullBoard = false,
  }) async {
    if (_boardId == null || _boardId!.isEmpty) return;
    final rec = _snapshotLocalRecord();
    await widget.ws.persistLocalBoardAndBackup(
      rec,
      bumpVersion: bumpVersion,
      pushFullBoard: pushFullBoard,
    );
    _version = rec.version;
    _updatedAt = rec.updatedAt;
  }

  void _scheduleLocalDbSave({bool bumpVersion = false}) {
    _localSaveTimer?.cancel();
    _localSaveTimer = Timer(const Duration(milliseconds: 450), () {
      unawaited(_persistLocalState(bumpVersion: bumpVersion, pushFullBoard: false));
    });
  }

  void _scheduleDeferredSync() {
    _deferredTimer?.cancel();
    _deferredTimer = Timer(const Duration(seconds: 5), () {
      _flushDeferredSync(showToast: false);
    });
  }

  void _queueDeferredAdd(BoardItem item) {
    _deferredDeleted.remove(item.id);
    _deferredAdded[item.id] = item;
    if (widget.ws.connected) _scheduleDeferredSync();
  }

  void _queueDeferredDelete(Iterable<String> ids) {
    for (final id in ids) {
      _deferredAdded.remove(id);
      _deferredDeleted.add(id);
    }
    if (widget.ws.connected) _scheduleDeferredSync();
  }

  void _flushDeferredSync({bool showToast = false}) {
    _deferredTimer?.cancel();
    _deferredTimer = null;
    if (!widget.ws.connected || _boardId == null || _boardId!.isEmpty) return;
    if (_deferredPendingCount == 0) {
      if (showToast && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            behavior: SnackBarBehavior.floating,
            duration: Duration(seconds: 1),
            content: Text('✓ Everything already synced'),
          ),
        );
      }
      return;
    }
    widget.ws.send({
      't': 'deferred_batch',
      'board_id': _boardId,
      'added': _deferredAdded.values.map((e) => e.toJson()).toList(),
      'deleted': _deferredDeleted.toList(),
      if (_deferredFrameDirty) 'frame': _frame.toJson(),
    });
    _deferredAdded.clear();
    _deferredDeleted.clear();
    _deferredFrameDirty = false;
    if (mounted) setState(() {});
    if (showToast && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 1),
          content: Text('✓ Synced edits to Gateway PC'),
        ),
      );
    }
  }

  // ── AGENT #1: assWrite (100% OFFLINE AUTO-SCROLL COMPANION) ──
  Future<void> _loadAssWriteConfig() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kAssWriteCfgKey);
      if (raw != null && raw.isNotEmpty) {
        final dec = jsonDecode(raw);
        if (dec is Map) _applyAssWriteCfgMap(dec);
      }
    } catch (_) {}
    final live = await widget.ws.fetchAssWriteConfig();
    if (live != null) {
      _applyAssWriteCfgMap(live);
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_kAssWriteCfgKey, jsonEncode(live));
      } catch (_) {}
    }
  }

  void _applyAssWriteCfgMap(Map cfg) {
    if (!mounted) return;
    setState(() {
      if (cfg['enabled'] != null) _assWriteEnabled = cfg['enabled'] == true;
      if (cfg['trigger_zone_pct'] is num) {
        _assWriteTriggerPct = (cfg['trigger_zone_pct'] as num).toInt().clamp(60, 90);
      }
      if (cfg['dwell_ms'] is num) {
        _assWriteDwellMs = (cfg['dwell_ms'] as num).toInt().clamp(300, 2000);
      }
      if (cfg['scroll_lines'] is num) {
        _assWriteScrollLines = (cfg['scroll_lines'] as num).toInt().clamp(2, 8);
      }
      if (cfg['cooldown_ms'] is num) {
        _assWriteCooldownMs = (cfg['cooldown_ms'] as num).toInt().clamp(600, 5000);
      }
    });
  }

  void _cancelAssWriteMotion() {
    _assWriteDwellTimer?.cancel();
    _assWriteDwellTimer = null;
    if (_assWriteAnimCtrl.isAnimating) {
      _assWriteAnimCtrl.stop();
    }
  }

  void _smoothGlideFrameY(double deltaWorldY) {
    _cancelAssWriteMotion();
    _assWriteAnimStartY = _frame.y;
    _assWriteAnimTargetY = _frame.y + deltaWorldY;
    _assWriteAnimCtrl.forward(from: 0.0).whenCompleteOrCancel(() {
      _deferredFrameDirty = true;
      _scheduleLocalDbSave(bumpVersion: false);
      if (widget.ws.connected && _liveSync) {
        widget.ws.send({
          't': 'frame',
          if (_boardId != null) 'board_id': _boardId,
          'frame': _frame.toJson(),
        });
        _deferredFrameDirty = false;
      } else if (widget.ws.connected) {
        _scheduleDeferredSync();
      }
    });
  }

  void _evaluateAssWriteAfterStroke(BoardItem stroke) {
    if (!_assWriteEnabled || _canvasSize.height <= 0) return;
    if (_tool != PadTool.fineNib &&
        _tool != PadTool.pen &&
        _tool != PadTool.highlighter) {
      return;
    }
    if (stroke.points.length < 2) return;

    final t = DiaryCanvasPainter.computeTransform(_canvasSize, _frame);
    double minSx = double.infinity, maxSx = double.negativeInfinity;
    double minSy = double.infinity, maxSy = double.negativeInfinity;
    for (final pt in stroke.points) {
      final sx = (pt.dx - _frame.x) * t.scale + t.ox;
      final sy = (pt.dy - _frame.y) * t.scale + t.oy;
      if (sx < minSx) minSx = sx;
      if (sx > maxSx) maxSx = sx;
      if (sy < minSy) minSy = sy;
      if (sy > maxSy) maxSy = sy;
    }
    final dx = maxSx - minSx;
    final dy = maxSy - minSy;
    final spanPx = math.sqrt(dx * dx + dy * dy);
    if (spanPx < 8.0) return; // Ignore tiny accidental taps/dots!

    final thresholdY = _canvasSize.height * (_assWriteTriggerPct / 100.0);
    if (maxSy < thresholdY) return;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - _assWriteLastScrollMs < _assWriteCooldownMs) return;

    _cancelAssWriteMotion();
    _assWriteDwellTimer = Timer(Duration(milliseconds: _assWriteDwellMs), () {
      if (!mounted || !_assWriteEnabled || _activePointers.isNotEmpty) return;
      final lines = _assWriteScrollLines.clamp(2, 8);
      final deltaY = lines * 36.0;
      _assWriteLastScrollMs = DateTime.now().millisecondsSinceEpoch;
      _assWriteLastDeltaY = deltaY;
      _telScrolls += 1;
      _telLines += lines;
      _smoothGlideFrameY(deltaY);
      setState(() {
        _assWriteChipLines = lines;
        _showAssWriteChip = true;
      });
      _assWriteChipTimer?.cancel();
      _assWriteChipTimer = Timer(const Duration(milliseconds: 2600), () {
        if (mounted) setState(() => _showAssWriteChip = false);
      });
    });
  }

  Future<void> _flushAssWriteTelemetry() async {
    if (_telScrolls == 0 && _telUndos == 0 && _telOverrides == 0) return;
    final payload = {
      'agent_id': 'asswrite',
      'event': 'batch',
      'board_id': _boardId ?? '',
      'device': 'mobile_pad',
      'scrolls': _telScrolls,
      'lines_advanced': _telLines,
      'undos': _telUndos,
      'manual_overrides': _telOverrides,
    };
    _telScrolls = 0;
    _telLines = 0;
    _telUndos = 0;
    _telOverrides = 0;
    await widget.ws.sendAssWriteTelemetry(payload);
  }

  void _onWsReconnected() {
    _flushDeferredSync(showToast: false);
    _flushOfflineQueueIfAny();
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
    _flushDeferredSync(showToast: false);
    unawaited(_flushAssWriteTelemetry());
    _cancelAssWriteMotion();
    _deferredTimer?.cancel();
    _localSaveTimer?.cancel();
    _assWriteChipTimer?.cancel();
    _assWriteTelTimer?.cancel();
    _assWriteAnimCtrl.dispose();
    if (widget.ws.onMessage == _handleWsMessage) {
      widget.ws.onMessage = null;
    }
    if (widget.ws.onConnected == _onWsReconnected) {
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
          _offlinePendingItems.clear();
          _offlineBaseVersion = 0;
          _remoteLiveStrokes.clear();
        });
        if (msg['conflict_appended'] == true && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              behavior: SnackBarBehavior.floating,
              content: Text('⚠ Offline edits merged safely below last ink!'),
            ),
          );
        }
      }
      return;
    }

    if (t == 's_abort' && msg['id'] != null) {
      setState(() => _remoteLiveStrokes.remove(msg['id'].toString()));
      return;
    }

    if (t == 'undo_empty') {
      if (_localUndoStack.isNotEmpty) {
        _localRedoStack.add(List<BoardItem>.from(_items));
        setState(() => _items = _localUndoStack.removeLast());
        widget.ws.send({
          't': 'replace_items_local',
          if (_boardId != null) 'board_id': _boardId,
          'items': _items.map((e) => e.toJson()).toList(),
        });
        _scheduleLocalDbSave(bumpVersion: true);
      }
      return;
    }

    if (t == 'redo_empty') {
      if (_localRedoStack.isNotEmpty) {
        _localUndoStack.add(List<BoardItem>.from(_items));
        setState(() => _items = _localRedoStack.removeLast());
        widget.ws.send({
          't': 'replace_items_local',
          if (_boardId != null) 'board_id': _boardId,
          'items': _items.map((e) => e.toJson()).toList(),
        });
        _scheduleLocalDbSave(bumpVersion: true);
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
      _scheduleLocalDbSave(bumpVersion: false);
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
      _scheduleLocalDbSave(bumpVersion: false);
      return;
    }

    if (t == 'upd' && msg['item'] is Map) {
      final item = BoardItem.fromJson(Map<String, dynamic>.from(msg['item'] as Map));
      setState(() {
        final idx = _items.indexWhere((x) => x.id == item.id);
        if (idx >= 0) _items[idx] = item;
      });
      _scheduleLocalDbSave(bumpVersion: false);
      return;
    }

    if (t == 'del' && msg['ids'] is List) {
      final rm = (msg['ids'] as List).map((e) => e.toString()).toSet();
      setState(() => _items.removeWhere((x) => rm.contains(x.id)));
      _scheduleLocalDbSave(bumpVersion: false);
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
      _scheduleLocalDbSave(bumpVersion: false);
      return;
    }

    if (t == 'frame' && msg['frame'] is Map) {
      setState(() {
        _frame = BoardFrame.fromJson(
          Map<String, dynamic>.from(msg['frame'] as Map),
        );
      });
      _scheduleLocalDbSave(bumpVersion: false);
      return;
    }

    if (t == 'paper_style' && msg['style'] != null) {
      setState(() => _paperStyle = msg['style'].toString());
      _scheduleLocalDbSave(bumpVersion: false);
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

  // ── RAW ZERO-LATENCY POINTER HANDLERS (NON-BLOCKING + DEFERRED SYNC + ASSWRITE) ──
  void _onPointerDown(PointerDownEvent e) {
    _cancelAssWriteMotion();
    if (_inkPaletteOpen) setState(() => _inkPaletteOpen = false);
    _activePointers[e.pointer] = e.localPosition;

    if (_activePointers.length == 2 && !_panLocked) {
      _cancelLocalStrokeIfTiny();
      final pts = _activePointers.values.toList();
      _lastTwoFingerMid = (pts[0] + pts[1]) * 0.5;
      _lastTwoFingerDist = (pts[0] - pts[1]).distance;
      return;
    }

    if (_activePointers.length > 1 || _drawingPointerId != null) return;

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

    if (_liveSync && widget.ws.connected) {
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

    if (_activePointers.length == 2 && !_panLocked && _lastTwoFingerMid != null) {
      final pts = _activePointers.values.toList();
      final mid = (pts[0] + pts[1]) * 0.5;
      final dist = (pts[0] - pts[1]).distance;
      final t = DiaryCanvasPainter.computeTransform(_canvasSize, _frame);

      final deltaScreen = mid - _lastTwoFingerMid!;
      // Detect manual pan-up right after assWrite scrolled down (telemetry override!)
      if (deltaScreen.dy > 14 &&
          _assWriteLastScrollMs > 0 &&
          (DateTime.now().millisecondsSinceEpoch - _assWriteLastScrollMs) < 3000) {
        _telOverrides += 1;
        _assWriteLastScrollMs = 0;
      }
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
    if (_liveSync && widget.ws.connected) {
      _pendingDeltaPts.add([
        double.parse(wpt.dx.toStringAsFixed(2)),
        double.parse(wpt.dy.toStringAsFixed(2)),
      ]);

      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastFlushMs >= 10 && _pendingDeltaPts.isNotEmpty) {
        widget.ws.send({
          't': 'sp',
          'id': st.id,
          'pts': List<List<double>>.from(_pendingDeltaPts),
        });
        _pendingDeltaPts.clear();
        _lastFlushMs = now;
      }
    }
    setState(() {});
  }

  void _onPointerUpOrCancel(PointerEvent e) {
    _activePointers.remove(e.pointer);

    if (_lastTwoFingerMid != null && _activePointers.length < 2) {
      _lastTwoFingerMid = null;
      _lastTwoFingerDist = null;
      if (_liveSync && widget.ws.connected) {
        widget.ws.send({
          't': 'frame',
          if (_boardId != null) 'board_id': _boardId,
          'frame': _frame.toJson(),
        });
      } else if (widget.ws.connected) {
        _deferredFrameDirty = true;
        _scheduleDeferredSync();
      }
      _scheduleLocalDbSave(bumpVersion: false);
    }

    if (e.pointer != _drawingPointerId) return;
    _drawingPointerId = null;

    if (_tool == PadTool.eraser) {
      if (_erasedIdsThisSweep.isNotEmpty) {
        final rmList = _erasedIdsThisSweep.toList();
        _offlinePendingItems.removeWhere((it) => _erasedIdsThisSweep.contains(it.id));
        if (_liveSync && widget.ws.connected) {
          widget.ws.send({
            't': 'del',
            if (_boardId != null) 'board_id': _boardId,
            'ids': rmList,
          });
        } else if (widget.ws.connected) {
          _queueDeferredDelete(rmList);
        }
        _scheduleLocalDbSave(bumpVersion: _origin == 'mobile');
      }
      _erasedIdsThisSweep.clear();
      return;
    }

    final st = _activeLocalStroke;
    _activeLocalStroke = null;
    if (st == null) return;

    _pushLocalUndo();
    setState(() => _items.add(st));

    if (widget.ws.connected) {
      if (_liveSync) {
        if (_pendingDeltaPts.isNotEmpty) {
          widget.ws.send({
            't': 'sp',
            'id': st.id,
            'pts': List<List<double>>.from(_pendingDeltaPts),
          });
          _pendingDeltaPts.clear();
        }
        widget.ws.send({'t': 's1', 'id': st.id});
      } else {
        _pendingDeltaPts.clear();
        _queueDeferredAdd(st);
      }
      _scheduleLocalDbSave(bumpVersion: _origin == 'mobile');
    } else {
      _pendingDeltaPts.clear();
      if (_origin == 'gateway') {
        // Non-blocking risky offline edit on a Gateway board: save locally & stage for append-below-last-ink on sync!
        if (_offlineBaseVersion == 0) _offlineBaseVersion = _version;
        _offlinePendingItems.add(st);
      }
      _scheduleLocalDbSave(bumpVersion: _origin == 'mobile');
    }

    _evaluateAssWriteAfterStroke(st);
  }

  void _fitToRedMargins() {
    if (_zoomLocked) {
      final midX = (_marginLeft + _marginRight) * 0.5;
      setState(() => _frame.x = midX - _frame.w * 0.5);
      _scheduleLocalDbSave(bumpVersion: false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 1),
          content: Text('Centered on Red Margins (Zoom Locked)'),
        ),
      );
      return;
    }
    final span = math.max(320.0, (_marginRight - _marginLeft) + 48.0);
    setState(() {
      _frame.x = _marginLeft - 24.0;
      _frame.w = span;
      _frame.h = span * 9.0 / 16.0;
    });
    if (_liveSync && widget.ws.connected) {
      widget.ws.send({
        't': 'frame',
        if (_boardId != null) 'board_id': _boardId,
        'frame': _frame.toJson(),
      });
    } else if (widget.ws.connected) {
      _deferredFrameDirty = true;
      _scheduleDeferredSync();
    }
    _scheduleLocalDbSave(bumpVersion: false);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 1),
        content: Text('Snapped camera to Red Margins'),
      ),
    );
  }

  Future<void> _exportBoardPdf() async {
    _flushDeferredSync(showToast: false);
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
      if (_liveSync && widget.ws.connected) {
        widget.ws.send({'t': 's_abort', 'id': _activeLocalStroke!.id});
      }
      _activeLocalStroke = null;
      _pendingDeltaPts.clear();
      _drawingPointerId = null;
    }
  }

  void _shiftFrameDownLines() {
    _smoothGlideFrameY(144.0);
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

  Future<void> _setAssWriteEnabled(bool next) async {
    setState(() => _assWriteEnabled = next);
    if (!next) _cancelAssWriteMotion();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _kAssWriteCfgKey,
        jsonEncode({
          'enabled': _assWriteEnabled,
          'trigger_zone_pct': _assWriteTriggerPct,
          'dwell_ms': _assWriteDwellMs,
          'scroll_lines': _assWriteScrollLines,
          'cooldown_ms': _assWriteCooldownMs,
        }),
      );
    } catch (_) {}
  }

  void _openControlsSheet() {
    if (_inkPaletteOpen) setState(() => _inkPaletteOpen = false);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFFFFFDF8),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: const Color(0x281B2432),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                const Text(
                  'Studio, Camera & Sync Controls',
                  style: TextStyle(
                    color: Color(0xFF1B2432),
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                // Quick Action Row: Sync Now, Fit Margins, Export PDF
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: _deferredPendingCount > 0
                              ? const Color(0xFFD97706)
                              : const Color(0xFF1B2432),
                          foregroundColor: const Color(0xFFFAF6EE),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                        ),
                        onPressed: () {
                          Navigator.pop(ctx);
                          _flushDeferredSync(showToast: true);
                        },
                        icon: const Icon(Icons.sync_rounded, size: 17),
                        label: Text(
                          _deferredPendingCount > 0
                              ? 'Sync ($_deferredPendingCount)'
                              : 'Synced',
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFF1B2432),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                        ),
                        onPressed: () {
                          Navigator.pop(ctx);
                          _fitToRedMargins();
                        },
                        icon: const Icon(Icons.fit_screen_rounded, size: 17),
                        label: const Text(
                          'Margins',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFF1D4ED8),
                          side: const BorderSide(color: Color(0x551D4ED8)),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                        ),
                        onPressed: () {
                          Navigator.pop(ctx);
                          _exportBoardPdf();
                        },
                        icon: const Icon(Icons.picture_as_pdf_rounded, size: 17),
                        label: const Text(
                          'PDF',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  activeThumbColor: const Color(0xFF059669),
                  title: const Text(
                    '✦ assWrite Auto-Scroll (Offline)',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                  ),
                  subtitle: const Text(
                    'Glides smoothly down when writing reaches bottom of screen',
                    style: TextStyle(fontSize: 11.5),
                  ),
                  value: _assWriteEnabled,
                  onChanged: (v) async {
                    setSheet(() {});
                    await _setAssWriteEnabled(v);
                    setSheet(() {});
                  },
                ),
                SwitchListTile.adaptive(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  activeThumbColor: const Color(0xFF059669),
                  title: const Text(
                    '⚡ Live Real-Time Sync',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                  ),
                  subtitle: Text(
                    _liveSync
                        ? 'Streaming every stroke live to PC'
                        : 'OFF (Recommended): Fast local writing + calm batch sync',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  value: _liveSync,
                  onChanged: (v) {
                    setState(() => _liveSync = v);
                    if (v) _flushDeferredSync(showToast: false);
                    setSheet(() {});
                  },
                ),
                SwitchListTile.adaptive(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  activeThumbColor: const Color(0xFF1D4ED8),
                  title: const Text(
                    '🔒 Lock Current Zoom (Pan-Only)',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                  ),
                  subtitle: const Text(
                    '2-finger drag pans smoothly without changing zoom level',
                    style: TextStyle(fontSize: 11.5),
                  ),
                  value: _zoomLocked,
                  onChanged: (v) {
                    setState(() {
                      _zoomLocked = v;
                      if (v) _panLocked = false;
                    });
                    setSheet(() {});
                  },
                ),
                SwitchListTile.adaptive(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  activeThumbColor: const Color(0xFF1D4ED8),
                  title: const Text(
                    '✋ 2-Finger Pan Enabled',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                  ),
                  subtitle: const Text(
                    'Turn OFF to lock palm against accidental canvas shifts',
                    style: TextStyle(fontSize: 11.5),
                  ),
                  value: !_panLocked,
                  onChanged: (v) {
                    setState(() => _panLocked = !v);
                    setSheet(() {});
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openHostSettingsDialog() {
    if (_inkPaletteOpen) setState(() => _inkPaletteOpen = false);
    final ctrl = TextEditingController(text: widget.ws.hostDisplay);
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          backgroundColor: const Color(0xFFFFFDF8),
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Text(
            'mBoard PC Connection & Sync',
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
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: _deferredPendingCount > 0
                              ? const Color(0xFFD97706)
                              : const Color(0xFF1B2432),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () {
                          Navigator.pop(ctx);
                          _flushDeferredSync(showToast: true);
                        },
                        icon: const Icon(Icons.sync_rounded, size: 17),
                        label: Text(
                          _deferredPendingCount > 0
                              ? 'Sync ($_deferredPendingCount)'
                              : 'Synced',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _liveSync
                              ? const Color(0xFF047857)
                              : const Color(0xFF334155),
                          side: BorderSide(
                            color: _liveSync
                                ? const Color(0xFF059669)
                                : const Color(0x441B2432),
                          ),
                        ),
                        onPressed: () {
                          setState(() => _liveSync = !_liveSync);
                          if (_liveSync) _flushDeferredSync(showToast: false);
                          setDlg(() {});
                        },
                        icon: const Icon(Icons.bolt_rounded, size: 17),
                        label: Text(_liveSync ? 'Live: ON' : 'Live: OFF'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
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

              // ── NON-BLOCKING CONFLICT RISK INDICATOR (GATEWAY BOARD OFFLINE) ──
              if (_isConflictRisk)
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
                        border: Border.all(color: const Color(0xAAD97706), width: 1.3),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x181B2432),
                            blurRadius: 10,
                            offset: Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.warning_amber_rounded, size: 15, color: Color(0xFF92400E)),
                          const SizedBox(width: 6),
                          Text(
                            _offlinePendingItems.isNotEmpty
                                ? 'Gateway Offline • ${_offlinePendingItems.length} risky edit(s) will append below last ink on sync'
                                : 'Gateway Offline • Edits are risky & will append below last ink on sync',
                            style: const TextStyle(
                              color: Color(0xFF92400E),
                              fontSize: 11.2,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // ── ASSWRITE SMOOTH AUTO-SCROLL [UNDO] FLOATING PILL ──
              if (_showAssWriteChip)
                Positioned(
                  bottom: _isConflictRisk ? 48 : 14,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(13, 6, 8, 6),
                      decoration: BoxDecoration(
                        color: const Color(0xEB1B2432),
                        borderRadius: BorderRadius.circular(999),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x281B2432),
                            blurRadius: 12,
                            offset: Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '✦ assWrite +$_assWriteChipLines lines',
                            style: const TextStyle(
                              color: Color(0xFFFAF6EE),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(width: 8),
                          GestureDetector(
                            onTap: () {
                              setState(() => _showAssWriteChip = false);
                              if (_assWriteLastDeltaY > 0) {
                                final back = -_assWriteLastDeltaY;
                                _assWriteLastDeltaY = 0;
                                _assWriteLastScrollMs = 0;
                                _telUndos += 1;
                                _smoothGlideFrameY(back);
                              }
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0x33FFFFFF),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: const Text(
                                'Undo',
                                style: TextStyle(
                                  color: Color(0xFFFEF3C7),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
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
                                      ? (_liveSync
                                          ? '⚡ Live${ms != null ? " ${ms}ms" : ""}'
                                          : 'PC${ms != null ? " ${ms}ms" : ""}')
                                      : (connected ? 'Synced' : 'Offline'),
                                  style: TextStyle(
                                    color: linkedPc
                                        ? const Color(0xFF047857)
                                        : const Color(0xFF1B2432),
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (_deferredPendingCount > 0) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFD97706),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      '↻$_deferredPendingCount',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        // Main floating pen & ink pill (strictly writing actions — zero overcrowding!)
                        Flexible(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 7, vertical: 4),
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
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _ToolChip(
                                      icon: Icons.edit_rounded,
                                      label: 'Fine',
                                      active: _tool == PadTool.fineNib,
                                      onTap: () => setState(() {
                                        _tool = PadTool.fineNib;
                                        _inkPaletteOpen = false;
                                      }),
                                    ),
                                    _ToolChip(
                                      icon: Icons.brush_rounded,
                                      label: 'Pen',
                                      active: _tool == PadTool.pen,
                                      onTap: () => setState(() {
                                        _tool = PadTool.pen;
                                        _inkPaletteOpen = false;
                                      }),
                                    ),
                                    _ToolChip(
                                      icon: Icons.border_color_rounded,
                                      active: _tool == PadTool.highlighter,
                                      onTap: () => setState(() {
                                        _tool = PadTool.highlighter;
                                        _inkPaletteOpen = false;
                                      }),
                                    ),
                                    _ToolChip(
                                      icon: Icons.cleaning_services_rounded,
                                      active: _tool == PadTool.eraser,
                                      onTap: () => setState(() {
                                        _tool = PadTool.eraser;
                                        _inkPaletteOpen = false;
                                      }),
                                    ),
                                    _divider(),
                                    // 1 Compact Ink Swatch Trigger -> Floating 6-Ink Palette Popover
                                    Tooltip(
                                      message: 'Choose Ink Color',
                                      child: GestureDetector(
                                        onTap: () => setState(
                                          () => _inkPaletteOpen = !_inkPaletteOpen,
                                        ),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 4,
                                          ),
                                          decoration: BoxDecoration(
                                            color: _inkPaletteOpen
                                                ? const Color(0x1E1D4ED8)
                                                : const Color(0x101B2432),
                                            borderRadius: BorderRadius.circular(10),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Container(
                                                width: 18,
                                                height: 18,
                                                decoration: BoxDecoration(
                                                  color: _ink.color,
                                                  shape: BoxShape.circle,
                                                  border: Border.all(
                                                    color: Colors.white,
                                                    width: 1.8,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 2),
                                              const Icon(
                                                Icons.arrow_drop_down_rounded,
                                                size: 16,
                                                color: Color(0xFF334155),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    _divider(),
                                    _IconBtn(
                                      icon: Icons.undo_rounded,
                                      tooltip: 'Undo',
                                      onTap: () {
                                        _flushDeferredSync(showToast: false);
                                        if (widget.ws.connected) {
                                          widget.ws.send({
                                            't': 'undo',
                                            if (_boardId != null) 'board_id': _boardId,
                                          });
                                        } else if (_localUndoStack.isNotEmpty) {
                                          _localRedoStack.add(List<BoardItem>.from(_items));
                                          setState(() => _items = _localUndoStack.removeLast());
                                          _scheduleLocalDbSave(bumpVersion: _origin == 'mobile');
                                        }
                                      },
                                    ),
                                    _IconBtn(
                                      icon: Icons.redo_rounded,
                                      tooltip: 'Redo',
                                      onTap: () {
                                        _flushDeferredSync(showToast: false);
                                        if (widget.ws.connected) {
                                          widget.ws.send({
                                            't': 'redo',
                                            if (_boardId != null) 'board_id': _boardId,
                                          });
                                        } else if (_localRedoStack.isNotEmpty) {
                                          _localUndoStack.add(List<BoardItem>.from(_items));
                                          setState(() => _items = _localRedoStack.removeLast());
                                          _scheduleLocalDbSave(bumpVersion: _origin == 'mobile');
                                        }
                                      },
                                    ),
                                    _IconBtn(
                                      icon: Icons.keyboard_double_arrow_down_rounded,
                                      tooltip: 'Next diary lines',
                                      onTap: _shiftFrameDownLines,
                                    ),
                                    _divider(),
                                    _IconBtn(
                                      icon: Icons.tune_rounded,
                                      active: _zoomLocked || _liveSync || !_panLocked,
                                      tooltip: 'Studio, Sync, assWrite, Zoom & PDF',
                                      onTap: _openControlsSheet,
                                    ),
                                    _IconBtn(
                                      icon: Icons.visibility_off_outlined,
                                      tooltip: 'Hide toolbar for full page',
                                      onTap: () => setState(() {
                                        _toolbarCollapsed = true;
                                        _inkPaletteOpen = false;
                                      }),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // ── FLOATING 6-INK PALETTE POPOVER (RIGHT BELOW BAR) ──
              if (!_toolbarCollapsed && _inkPaletteOpen)
                Positioned(
                  top: 56,
                  right: 16,
                  child: SafeArea(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFAFFFDF8),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0x2E1B2432)),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x221B2432),
                            blurRadius: 16,
                            offset: Offset(0, 6),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final p in DiaryInkPreset.palette)
                            GestureDetector(
                              onTap: () => setState(() {
                                _ink = p;
                                if (_tool == PadTool.eraser) {
                                  _tool = PadTool.fineNib;
                                }
                                _inkPaletteOpen = false;
                              }),
                              child: Container(
                                width: 26,
                                height: 26,
                                margin: const EdgeInsets.symmetric(horizontal: 4),
                                decoration: BoxDecoration(
                                  color: p.color,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: _ink.hex == p.hex
                                        ? const Color(0xFF1B2432)
                                        : Colors.white,
                                    width: _ink.hex == p.hex ? 2.6 : 1.6,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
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
