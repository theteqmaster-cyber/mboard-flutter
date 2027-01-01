import 'dart:convert';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'models.dart';
import 'review_service.dart';

/// Persistent On-Device SQLite Database for mBoard Pad (`mboard_local.db`).
///
/// Stores:
///   1. `mobile`-origin boards (authoritative home on Phone — works 100% offline,
///      automatically backed up to Gateway whenever connected!)
///   2. `gateway`-origin board mirrors (cached full copies viewable offline in
///      Read-Only mode until reconnected to Gateway!)
///   3. Soft-delete tombstones (`deleted = 1`) so offline deletes cleanly sync
///      without resurrecting from Gateway backups.
///   4. `app_reviews` (offline-first feedback synced to mBoard Gateway Bridge).
class LocalBoardStore {
  Database? _db;
  final Random _rng = Random();

  Database? get db => _db;
  bool get isReady => _db != null;

  Future<void> open() async {
    if (_db != null) return;
    final dir = await getApplicationDocumentsDirectory();
    final dbPath = p.join(dir.path, 'mboard_local.db');
    _db = await openDatabase(
      dbPath,
      version: 2,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS boards (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            paper_style TEXT NOT NULL DEFAULT 'diary',
            origin TEXT NOT NULL DEFAULT 'mobile',
            owner_device_id TEXT NOT NULL DEFAULT '',
            version INTEGER NOT NULL DEFAULT 1,
            margin_left REAL NOT NULL DEFAULT 24.0,
            margin_right REAL NOT NULL DEFAULT 516.0,
            deleted INTEGER NOT NULL DEFAULT 0,
            items_json TEXT NOT NULL DEFAULT '[]',
            offline_pending_json TEXT NOT NULL DEFAULT '[]',
            offline_base_version INTEGER NOT NULL DEFAULT 0,
            frame_json TEXT NOT NULL DEFAULT '{}',
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
          )
        ''');
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_mboard_local_updated ON boards(deleted, updated_at DESC)',
        );
        await ensureMBoardReviewSqliteTable(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          try {
            await db.execute(
              "ALTER TABLE boards ADD COLUMN offline_pending_json TEXT NOT NULL DEFAULT '[]'",
            );
          } catch (_) {}
          try {
            await db.execute(
              'ALTER TABLE boards ADD COLUMN offline_base_version INTEGER NOT NULL DEFAULT 0',
            );
          } catch (_) {}
        }
        await ensureMBoardReviewSqliteTable(db);
      },
    );
    if (_db != null) {
      await ensureMBoardReviewSqliteTable(_db!);
    }
  }

  String _newBoardId() {
    final ts = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    final rand = _rng.nextInt(1 << 24).toRadixString(36).padLeft(5, '0');
    return 'mbrd_${ts}_$rand';
  }

  String _nowIso() => DateTime.now().toIso8601String();

  LocalBoardRecord _rowToRecord(Map<String, dynamic> row) {
    List<BoardItem> items = [];
    try {
      final raw = jsonDecode((row['items_json'] ?? '[]').toString());
      if (raw is List) {
        items = raw
            .whereType<Map>()
            .map((e) => BoardItem.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    } catch (_) {}

    List<BoardItem> offlinePending = [];
    try {
      final rawP = jsonDecode((row['offline_pending_json'] ?? '[]').toString());
      if (rawP is List) {
        offlinePending = rawP
            .whereType<Map>()
            .map((e) => BoardItem.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    } catch (_) {}

    BoardFrame? frame;
    try {
      final rawF = jsonDecode((row['frame_json'] ?? '{}').toString());
      if (rawF is Map && rawF.containsKey('w')) {
        frame = BoardFrame.fromJson(Map<String, dynamic>.from(rawF));
      }
    } catch (_) {}

    final origin = BoardAccessPolicy.normalizeOrigin(row['origin']?.toString());
    return LocalBoardRecord(
      id: (row['id'] ?? '').toString(),
      title: (row['title'] ?? 'Diary Page').toString(),
      paperStyle: (row['paper_style'] ?? 'diary').toString(),
      origin: origin,
      ownerDeviceId: (row['owner_device_id'] ?? '').toString(),
      version: (row['version'] as num?)?.toInt() ?? 1,
      marginLeft: (row['margin_left'] as num?)?.toDouble() ??
          (origin == 'mobile' ? 24.0 : 36.0),
      marginRight: (row['margin_right'] as num?)?.toDouble() ??
          (origin == 'mobile' ? 516.0 : 924.0),
      deleted: ((row['deleted'] as num?)?.toInt() ?? 0) == 1,
      items: items,
      offlinePendingItems: offlinePending,
      offlineBaseVersion: (row['offline_base_version'] as num?)?.toInt() ?? 0,
      frame: frame,
      createdAt: (row['created_at'] ?? _nowIso()).toString(),
      updatedAt: (row['updated_at'] ?? _nowIso()).toString(),
    );
  }

  Map<String, dynamic> _recordToRow(LocalBoardRecord rec) => {
        'id': rec.id,
        'title': rec.title,
        'paper_style': rec.paperStyle,
        'origin': rec.origin,
        'owner_device_id': rec.ownerDeviceId,
        'version': rec.version,
        'margin_left': rec.marginLeft,
        'margin_right': rec.marginRight,
        'deleted': rec.deleted ? 1 : 0,
        'items_json': jsonEncode(rec.items.map((e) => e.toJson()).toList()),
        'offline_pending_json':
            jsonEncode(rec.offlinePendingItems.map((e) => e.toJson()).toList()),
        'offline_base_version': rec.offlineBaseVersion,
        'frame_json': jsonEncode(rec.frame.toJson()),
        'created_at': rec.createdAt,
        'updated_at': rec.updatedAt,
      };

  Future<List<LocalBoardRecord>> listActiveRecords() async {
    final d = _db;
    if (d == null) return const [];
    final rows = await d.query(
      'boards',
      where: 'deleted = 0',
      orderBy: 'updated_at DESC',
    );
    return rows.map(_rowToRecord).toList();
  }

  Future<List<BoardSummary>> listActiveSummaries() async {
    final recs = await listActiveRecords();
    return recs.map((r) => r.toSummary()).toList();
  }

  Future<List<Map<String, dynamic>>> listSyncManifest() async {
    final d = _db;
    if (d == null) return const [];
    final rows = await d.query(
      'boards',
      columns: ['id', 'origin', 'owner_device_id', 'version', 'deleted', 'updated_at'],
    );
    return rows
        .map((r) => {
              'id': r['id'],
              'origin': r['origin'],
              'owner_device_id': r['owner_device_id'],
              'version': (r['version'] as num?)?.toInt() ?? 1,
              'deleted': ((r['deleted'] as num?)?.toInt() ?? 0) == 1,
              'updated_at': r['updated_at'],
            })
        .toList();
  }

  Future<LocalBoardRecord?> getBoard(String id, {bool includeDeleted = false}) async {
    final d = _db;
    if (d == null || id.isEmpty) return null;
    final rows = await d.query(
      'boards',
      where: includeDeleted ? 'id = ?' : 'id = ? AND deleted = 0',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _rowToRecord(rows.first);
  }

  /// Creates a brand-new `mobile`-origin board right on Phone (works 100% offline!).
  /// Captures Mobile viewport writing margins (`marginLeft`, `marginRight`).
  Future<LocalBoardRecord> createMobileBoard({
    required String title,
    String paperStyle = 'diary',
    required String deviceId,
    double marginLeft = 24.0,
    double marginRight = 516.0,
  }) async {
    final now = _nowIso();
    final cleanTitle = title.trim().isEmpty ? 'Mobile Diary' : title.trim();
    final mL = marginLeft;
    final mR = marginRight > marginLeft + 80 ? marginRight : marginLeft + 492.0;
    final span = (mR - mL) + 48.0;

    final rec = LocalBoardRecord(
      id: _newBoardId(),
      title: cleanTitle,
      paperStyle: paperStyle,
      origin: 'mobile',
      ownerDeviceId: deviceId,
      version: 1,
      marginLeft: mL,
      marginRight: mR,
      deleted: false,
      items: [],
      frame: BoardFrame(x: mL - 24.0, y: 48.0, w: span, h: span * 9.0 / 16.0),
      createdAt: now,
      updatedAt: now,
    );
    await saveRecord(rec, bumpVersion: false);
    return rec;
  }

  Future<void> saveRecord(
    LocalBoardRecord rec, {
    bool bumpVersion = true,
  }) async {
    final d = _db;
    if (d == null) return;
    if (bumpVersion) {
      rec.version = rec.version + 1;
      rec.updatedAt = _nowIso();
    }
    await d.insert(
      'boards',
      _recordToRow(rec),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Stores a full board snapshot received from Gateway (either Gateway-origin
  /// mirror OR merged recovery copy of a Mobile-origin board).
  Future<void> upsertFromGatewayPayload(
    Map<String, dynamic> payload, {
    bool forceOverwritePending = false,
  }) async {
    final d = _db;
    if (d == null) return;
    final incoming = LocalBoardRecord.fromSyncPayload(payload);
    if (incoming.id.isEmpty) return;

    final existing = await getBoard(incoming.id, includeDeleted: true);
    if (existing != null &&
        existing.isMobileOrigin &&
        existing.version > incoming.version &&
        !forceOverwritePending) {
      // Never overwrite a newer authoritative local mobile board with an older backup!
      return;
    }
    if (existing != null &&
        !existing.isMobileOrigin &&
        existing.offlinePendingItems.isNotEmpty &&
        !forceOverwritePending) {
      // Preserve pending risky offline edits until offline_append_merge completes on Gateway!
      incoming.offlinePendingItems = existing.offlinePendingItems;
      incoming.offlineBaseVersion = existing.offlineBaseVersion;
      final existingIds = incoming.items.map((e) => e.id).toSet();
      for (final p in existing.offlinePendingItems) {
        if (!existingIds.contains(p.id)) incoming.items.add(p);
      }
    }

    await d.insert(
      'boards',
      _recordToRow(incoming),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<LocalBoardRecord>> listBoardsWithOfflinePending() async {
    final recs = await listActiveRecords();
    return recs
        .where((r) => !r.isMobileOrigin && r.offlinePendingItems.isNotEmpty)
        .toList();
  }

  Future<void> clearOfflinePending(String boardId) async {
    final d = _db;
    if (d == null || boardId.isEmpty) return;
    await d.update(
      'boards',
      {'offline_pending_json': '[]', 'offline_base_version': 0},
      where: 'id = ?',
      whereArgs: [boardId],
    );
  }

  Future<LocalBoardRecord?> markDeleted(String boardId) async {
    final rec = await getBoard(boardId, includeDeleted: true);
    if (rec == null) return null;
    rec.deleted = true;
    rec.items = [];
    await saveRecord(rec, bumpVersion: true);
    return rec;
  }

  Future<void> applyGatewayTombstone(String boardId) async {
    final d = _db;
    if (d == null || boardId.isEmpty) return;
    await d.delete('boards', where: 'id = ?', whereArgs: [boardId]);
  }
}
