import 'dart:math';

import 'package:sqflite/sqflite.dart';

class MBoardReviewEntry {
  final String id;
  final int rating; // 1..5
  final String topic;
  final String message;
  final String appVersion;
  final String deviceName;
  final DateTime createdAt;
  final bool synced;

  const MBoardReviewEntry({
    required this.id,
    required this.rating,
    required this.topic,
    required this.message,
    required this.appVersion,
    required this.deviceName,
    required this.createdAt,
    this.synced = false,
  });

  Map<String, dynamic> toSqliteMap() => {
        'id': id,
        'rating': rating,
        'topic': topic,
        'message': message,
        'app_version': appVersion,
        'device_name': deviceName,
        'created_at': createdAt.toUtc().toIso8601String(),
        'synced': synced ? 1 : 0,
      };

  Map<String, dynamic> toSyncJson() => {
        'id': id,
        'rating': rating,
        'topic': topic,
        'message': message,
        'app_version': appVersion,
        'device_name': deviceName,
        'created_at': createdAt.toUtc().toIso8601String(),
      };

  factory MBoardReviewEntry.fromSqlite(Map<String, dynamic> row) =>
      MBoardReviewEntry(
        id: (row['id'] ?? '').toString(),
        rating: ((row['rating'] as num?)?.toInt() ?? 5).clamp(1, 5),
        topic: (row['topic'] ?? 'Writing & Ink').toString(),
        message: (row['message'] ?? '').toString(),
        appVersion: (row['app_version'] ?? '').toString(),
        deviceName: (row['device_name'] ?? 'mBoard Pad').toString(),
        createdAt: DateTime.tryParse((row['created_at'] ?? '').toString())
                ?.toLocal() ??
            DateTime.now(),
        synced: ((row['synced'] as num?)?.toInt() ?? 0) == 1,
      );
}

class MBoardReviewValidation {
  final bool allowed;
  final String? errorMessage;
  final Duration remainingCooldown;

  const MBoardReviewValidation({
    required this.allowed,
    this.errorMessage,
    this.remainingCooldown = Duration.zero,
  });
}

/// Single clean cooldown guard (120s) for mBoard Reviews — matching MSpot v1.5!
class MBoardReviewCooldownGuard {
  final Duration cooldownDuration;

  const MBoardReviewCooldownGuard({
    this.cooldownDuration = const Duration(seconds: 120),
  });

  Duration remainingCooldown({
    required DateTime? lastSubmittedAt,
    DateTime? now,
  }) {
    if (lastSubmittedAt == null) return Duration.zero;
    final current = now ?? DateTime.now();
    final elapsed = current.difference(lastSubmittedAt);
    if (elapsed.isNegative) return cooldownDuration;
    final rem = cooldownDuration - elapsed;
    return rem.isNegative ? Duration.zero : rem;
  }

  MBoardReviewValidation validate({
    required int rating,
    required String message,
    required DateTime? lastSubmittedAt,
    DateTime? now,
  }) {
    if (rating < 1 || rating > 5) {
      return const MBoardReviewValidation(
        allowed: false,
        errorMessage: 'Please pick a star rating from 1 to 5.',
      );
    }
    if (message.trim().isEmpty) {
      return const MBoardReviewValidation(
        allowed: false,
        errorMessage: 'Please enter a short feedback message.',
      );
    }
    final rem = remainingCooldown(lastSubmittedAt: lastSubmittedAt, now: now);
    if (rem > Duration.zero) {
      return MBoardReviewValidation(
        allowed: false,
        remainingCooldown: rem,
        errorMessage:
            'Please wait ${formatCooldown(rem)} before submitting another review.',
      );
    }
    return const MBoardReviewValidation(allowed: true);
  }

  static String formatCooldown(Duration d) {
    final total = d.inSeconds.clamp(0, 86400);
    final mins = total ~/ 60;
    final secs = total % 60;
    if (mins > 0) return '${mins}m ${secs.toString().padLeft(2, '0')}s';
    return '${secs}s';
  }
}

Future<void> ensureMBoardReviewSqliteTable(Database db) async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS app_reviews (
      id TEXT PRIMARY KEY,
      rating INTEGER NOT NULL,
      topic TEXT DEFAULT 'Writing & Ink',
      message TEXT NOT NULL,
      app_version TEXT DEFAULT '',
      device_name TEXT DEFAULT 'mBoard Pad',
      created_at TEXT NOT NULL,
      synced INTEGER DEFAULT 0
    )
  ''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_mboard_local_rev_created ON app_reviews(created_at DESC)',
  );
}

class MBoardReviewLocalStore {
  static final Random _rng = Random();

  static String newReviewId() {
    final ts = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final rand = _rng.nextInt(1 << 24).toRadixString(36).padLeft(5, '0');
    return 'mrev_${ts}_$rand';
  }

  static Future<List<MBoardReviewEntry>> listReviews(Database? db) async {
    if (db == null) return const [];
    try {
      final rows = await db.query(
        'app_reviews',
        orderBy: 'created_at DESC',
        limit: 100,
      );
      return rows.map(MBoardReviewEntry.fromSqlite).toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<DateTime?> lastSubmittedAt(Database? db) async {
    if (db == null) return null;
    try {
      final rows = await db.query(
        'app_reviews',
        columns: ['created_at'],
        orderBy: 'created_at DESC',
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return DateTime.tryParse((rows.first['created_at'] ?? '').toString())
          ?.toLocal();
    } catch (_) {
      return null;
    }
  }

  static Future<MBoardReviewEntry> saveReview({
    required Database db,
    required int rating,
    required String topic,
    required String message,
    required String appVersion,
    String deviceName = 'mBoard Pad',
  }) async {
    final entry = MBoardReviewEntry(
      id: newReviewId(),
      rating: rating.clamp(1, 5),
      topic: topic.trim().isEmpty ? 'Writing & Ink' : topic.trim(),
      message: message.trim(),
      appVersion: appVersion,
      deviceName: deviceName,
      createdAt: DateTime.now(),
      synced: false,
    );
    await db.insert(
      'app_reviews',
      entry.toSqliteMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return entry;
  }

  static Future<List<MBoardReviewEntry>> getUnsyncedReviews(Database? db) async {
    if (db == null) return const [];
    try {
      final rows = await db.query(
        'app_reviews',
        where: 'synced = 0',
        orderBy: 'created_at ASC',
        limit: 50,
      );
      return rows.map(MBoardReviewEntry.fromSqlite).toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<void> markSynced(Database? db, List<String> ids) async {
    if (db == null || ids.isEmpty) return;
    final batch = db.batch();
    for (final id in ids) {
      batch.update(
        'app_reviews',
        {'synced': 1},
        where: 'id = ?',
        whereArgs: [id],
      );
    }
    await batch.commit(noResult: true);
  }
}
