import 'package:flutter/material.dart';

enum ConnectionPhase {
  idle,
  discovering,
  connecting,
  connected,
  offline,
}

class PairTarget {
  final String host;
  final int wsPort;
  final int httpPort;

  const PairTarget({
    required this.host,
    this.wsPort = 8790,
    this.httpPort = 80,
  });

  String get wsUrl => 'ws://$host:$wsPort';
  String get display => '$host:$wsPort';

  /// Parses QR payloads (`mboard://pair?h=...&p=8790&hp=80`), WebSocket URLs,
  /// HTTP URLs, `ip:port`, or bare IP/hostnames cleanly.
  static PairTarget? parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    // 1. mboard://pair?h=<ip>&p=8790&hp=80
    if (trimmed.toLowerCase().startsWith('mboard://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri != null) {
        final h = (uri.queryParameters['h'] ?? uri.queryParameters['host'] ?? uri.host).trim();
        if (h.isNotEmpty) {
          final p = int.tryParse(uri.queryParameters['p'] ?? uri.queryParameters['port'] ?? '') ?? 8790;
          final hp = int.tryParse(uri.queryParameters['hp'] ?? uri.queryParameters['http'] ?? '') ?? 80;
          return PairTarget(host: h, wsPort: p, httpPort: hp);
        }
      }
    }

    // 2. JSON payload fallback
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      final ipMatch = RegExp(r'"(?:h|host|lan_ip)"\s*:\s*"([^"]+)"').firstMatch(trimmed);
      if (ipMatch != null) {
        final portMatch = RegExp(r'"(?:p|port|ws_port)"\s*:\s*(\d+)').firstMatch(trimmed);
        return PairTarget(
          host: ipMatch.group(1)!.trim(),
          wsPort: int.tryParse(portMatch?.group(1) ?? '') ?? 8790,
        );
      }
    }

    // 3. ws:// or wss:// or http:// or https://
    if (trimmed.contains('://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri != null && uri.host.isNotEmpty) {
        final isWs = uri.scheme == 'ws' || uri.scheme == 'wss';
        final wsPort = isWs && uri.hasPort ? uri.port : 8790;
        final httpPort = !isWs && uri.hasPort ? uri.port : 80;
        return PairTarget(host: uri.host, wsPort: wsPort, httpPort: httpPort);
      }
    }

    // 4. Bare host or host:port
    final clean = trimmed.split('/').first.trim();
    if (clean.isEmpty) return null;
    if (clean.contains(':')) {
      final parts = clean.split(':');
      final h = parts.first.trim();
      final p = int.tryParse(parts.last.trim()) ?? 8790;
      if (h.isEmpty) return null;
      return PairTarget(host: h, wsPort: p);
    }
    return PairTarget(host: clean, wsPort: 8790);
  }
}

class BoardPreviewStroke {
  final String colorHex;
  final bool isHighlighter;
  final List<Offset> points;

  const BoardPreviewStroke({
    required this.colorHex,
    required this.isHighlighter,
    required this.points,
  });

  Color get color => BoardItem.parseHexColor(colorHex);

  factory BoardPreviewStroke.fromJson(Map<String, dynamic> j) {
    final pts = <Offset>[];
    final raw = j['p'];
    if (raw is List) {
      for (final p in raw) {
        if (p is List && p.length >= 2) {
          pts.add(Offset((p[0] as num).toDouble(), (p[1] as num).toDouble()));
        }
      }
    }
    return BoardPreviewStroke(
      colorHex: (j['c'] ?? '#1B2432').toString(),
      isHighlighter: j['t'] == 'h',
      points: pts,
    );
  }

  Map<String, dynamic> toJson() => {
        'c': colorHex,
        't': isHighlighter ? 'h' : 'p',
        'p': points.map((pt) => [pt.dx, pt.dy]).toList(),
      };
}

class BoardPreviewShape {
  final String shape;
  final String colorHex;
  final double x1;
  final double y1;
  final double x2;
  final double y2;

  const BoardPreviewShape({
    required this.shape,
    required this.colorHex,
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
  });

  Color get color => BoardItem.parseHexColor(colorHex);

  factory BoardPreviewShape.fromJson(Map<String, dynamic> j) => BoardPreviewShape(
        shape: (j['s'] ?? 'rect').toString(),
        colorHex: (j['c'] ?? '#1B2432').toString(),
        x1: (j['x1'] as num?)?.toDouble() ?? 0,
        y1: (j['y1'] as num?)?.toDouble() ?? 0,
        x2: (j['x2'] as num?)?.toDouble() ?? 0,
        y2: (j['y2'] as num?)?.toDouble() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        's': shape,
        'c': colorHex,
        'x1': x1,
        'y1': y1,
        'x2': x2,
        'y2': y2,
      };
}

class BoardPreviewText {
  final double x;
  final double y;
  final String colorHex;
  final bool sticky;
  final String text;

  const BoardPreviewText({
    required this.x,
    required this.y,
    required this.colorHex,
    required this.sticky,
    required this.text,
  });

  factory BoardPreviewText.fromJson(Map<String, dynamic> j) => BoardPreviewText(
        x: (j['x'] as num?)?.toDouble() ?? 0,
        y: (j['y'] as num?)?.toDouble() ?? 0,
        colorHex: (j['c'] ?? '#1B2432').toString(),
        sticky: j['st'] == true,
        text: (j['tx'] ?? '').toString(),
      );

  Map<String, dynamic> toJson() => {
        'x': x,
        'y': y,
        'c': colorHex,
        'st': sticky,
        'tx': text,
      };
}

class BoardPreview {
  final bool empty;
  final List<BoardPreviewStroke> strokes;
  final List<BoardPreviewShape> shapes;
  final List<BoardPreviewText> texts;

  const BoardPreview({
    this.empty = true,
    this.strokes = const [],
    this.shapes = const [],
    this.texts = const [],
  });

  factory BoardPreview.fromJson(Map<String, dynamic>? j) {
    if (j == null || j['empty'] == true) return const BoardPreview(empty: true);
    final strokes = ((j['strokes'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => BoardPreviewStroke.fromJson(Map<String, dynamic>.from(m)))
        .toList();
    final shapes = ((j['shapes'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => BoardPreviewShape.fromJson(Map<String, dynamic>.from(m)))
        .toList();
    final texts = ((j['texts'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => BoardPreviewText.fromJson(Map<String, dynamic>.from(m)))
        .toList();
    return BoardPreview(
      empty: strokes.isEmpty && shapes.isEmpty && texts.isEmpty,
      strokes: strokes,
      shapes: shapes,
      texts: texts,
    );
  }

  Map<String, dynamic> toJson() => {
        'empty': empty,
        'strokes': strokes.map((s) => s.toJson()).toList(),
        'shapes': shapes.map((s) => s.toJson()).toList(),
        'texts': texts.map((t) => t.toJson()).toList(),
      };
}

/// Origin-ownership & non-blocking conflict-risk policy shared across UI, sync & unit tests.
/// - NEVER locks out editing on PC or Mobile when disconnected!
/// - Instead surfaces a clear visual danger warning (`isConflictRisk*`).
/// - Risky offline edits save cleanly and append below last ink on the next sync.
class BoardAccessPolicy {
  static String normalizeOrigin(String? raw) {
    return (raw ?? '').toLowerCase().trim() == 'mobile' ? 'mobile' : 'gateway';
  }

  /// True when Mobile is editing a Gateway-origin board while disconnected.
  static bool isConflictRiskOnMobile({
    required String origin,
    required bool gatewayConnected,
  }) {
    return normalizeOrigin(origin) == 'gateway' && !gatewayConnected;
  }

  /// True when Gateway PC is editing a Mobile-origin board while Phone is disconnected.
  static bool isConflictRiskOnGateway({
    required String origin,
    required bool mobileConnected,
  }) {
    return normalizeOrigin(origin) == 'mobile' && !mobileConnected;
  }

  static bool canEditOnMobile({
    required String origin,
    required bool gatewayConnected,
  }) =>
      true;

  static bool canEditOnGateway({
    required String origin,
    required bool mobileConnected,
  }) =>
      true;
}

class BoardSummary {
  final String id;
  final String title;
  final String paperStyle;
  final String origin; // 'gateway' | 'mobile'
  final String ownerDeviceId;
  final int version;
  final double marginLeft;
  final double marginRight;
  final bool deleted;
  final int itemCount;
  final String createdAt;
  final String updatedAt;
  final BoardPreview preview;

  const BoardSummary({
    required this.id,
    required this.title,
    this.paperStyle = 'diary',
    this.origin = 'gateway',
    this.ownerDeviceId = '',
    this.version = 1,
    this.marginLeft = 36.0,
    this.marginRight = 924.0,
    this.deleted = false,
    this.itemCount = 0,
    this.createdAt = '',
    this.updatedAt = '',
    this.preview = const BoardPreview(),
  });

  bool get isMobileOrigin => BoardAccessPolicy.normalizeOrigin(origin) == 'mobile';
  bool get isGatewayOrigin => !isMobileOrigin;

  factory BoardSummary.fromJson(Map<String, dynamic> j) {
    final normOrigin = BoardAccessPolicy.normalizeOrigin(j['origin']?.toString());
    final defL = normOrigin == 'mobile' ? 24.0 : 36.0;
    final defR = normOrigin == 'mobile' ? 516.0 : 924.0;
    return BoardSummary(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? 'Diary Page').toString(),
      paperStyle: (j['paper_style'] ?? 'diary').toString(),
      origin: normOrigin,
      ownerDeviceId: (j['owner_device_id'] ?? '').toString(),
      version: (j['version'] as num?)?.toInt() ?? 1,
      marginLeft: (j['margin_left'] as num?)?.toDouble() ?? defL,
      marginRight: (j['margin_right'] as num?)?.toDouble() ?? defR,
      deleted: j['deleted'] == true || j['deleted'] == 1,
      itemCount: (j['item_count'] as num?)?.toInt() ?? 0,
      createdAt: (j['created_at'] ?? '').toString(),
      updatedAt: (j['updated_at'] ?? '').toString(),
      preview: j['preview'] is Map
          ? BoardPreview.fromJson(Map<String, dynamic>.from(j['preview'] as Map))
          : const BoardPreview(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'paper_style': paperStyle,
        'origin': origin,
        'owner_device_id': ownerDeviceId,
        'version': version,
        'margin_left': marginLeft,
        'margin_right': marginRight,
        'deleted': deleted,
        'item_count': itemCount,
        'created_at': createdAt,
        'updated_at': updatedAt,
        'preview': preview.toJson(),
      };
}

/// Complete persisted board record stored locally in Android SQLite (`mboard_local.db`).
class LocalBoardRecord {
  final String id;
  String title;
  String paperStyle;
  final String origin; // 'mobile' | 'gateway'
  final String ownerDeviceId;
  int version;
  double marginLeft;
  double marginRight;
  bool deleted;
  List<BoardItem> items;
  List<BoardItem> offlinePendingItems;
  int offlineBaseVersion;
  BoardFrame frame;
  final String createdAt;
  String updatedAt;

  LocalBoardRecord({
    required this.id,
    required this.title,
    this.paperStyle = 'diary',
    this.origin = 'mobile',
    this.ownerDeviceId = '',
    this.version = 1,
    this.marginLeft = 24.0,
    this.marginRight = 516.0,
    this.deleted = false,
    List<BoardItem>? items,
    List<BoardItem>? offlinePendingItems,
    this.offlineBaseVersion = 0,
    BoardFrame? frame,
    required this.createdAt,
    required this.updatedAt,
  })  : items = items ?? [],
        offlinePendingItems = offlinePendingItems ?? [],
        frame = frame ??
            (origin == 'mobile'
                ? BoardFrame(x: 0, y: 48, w: 540, h: 304)
                : BoardFrame());

  bool get isMobileOrigin => BoardAccessPolicy.normalizeOrigin(origin) == 'mobile';

  Map<String, dynamic> toSyncPayload() => {
        'id': id,
        'title': title,
        'paper_style': paperStyle,
        'origin': origin,
        'owner_device_id': ownerDeviceId,
        'version': version,
        'margin_left': marginLeft,
        'margin_right': marginRight,
        'deleted': deleted,
        'items': items.map((e) => e.toJson()).toList(),
        'frame': frame.toJson(),
        'created_at': createdAt,
        'updated_at': updatedAt,
      };

  factory LocalBoardRecord.fromSyncPayload(Map<String, dynamic> j) {
    final normOrigin = BoardAccessPolicy.normalizeOrigin(j['origin']?.toString());
    final defL = normOrigin == 'mobile' ? 24.0 : 36.0;
    final defR = normOrigin == 'mobile' ? 516.0 : 924.0;
    final nowIso = DateTime.now().toIso8601String();
    return LocalBoardRecord(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? 'Diary Page').toString(),
      paperStyle: (j['paper_style'] ?? 'diary').toString(),
      origin: normOrigin,
      ownerDeviceId: (j['owner_device_id'] ?? '').toString(),
      version: (j['version'] as num?)?.toInt() ?? 1,
      marginLeft: (j['margin_left'] as num?)?.toDouble() ?? defL,
      marginRight: (j['margin_right'] as num?)?.toDouble() ?? defR,
      deleted: j['deleted'] == true || j['deleted'] == 1,
      items: ((j['items'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => BoardItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      frame: j['frame'] is Map
          ? BoardFrame.fromJson(Map<String, dynamic>.from(j['frame'] as Map))
          : null,
      createdAt: (j['created_at'] ?? nowIso).toString(),
      updatedAt: (j['updated_at'] ?? nowIso).toString(),
    );
  }

  BoardPreview buildLocalPreview() {
    if (items.isEmpty) return const BoardPreview(empty: true);
    double minX = double.infinity;
    double minY = double.infinity;
    double maxX = double.negativeInfinity;
    double maxY = double.negativeInfinity;

    for (final it in items) {
      if (it.type == 'stroke') {
        for (final pt in it.points) {
          if (pt.dx < minX) minX = pt.dx;
          if (pt.dy < minY) minY = pt.dy;
          if (pt.dx > maxX) maxX = pt.dx;
          if (pt.dy > maxY) maxY = pt.dy;
        }
      } else if (it.type == 'shape') {
        if (it.x1 < minX) minX = it.x1;
        if (it.x2 < minX) minX = it.x2;
        if (it.y1 < minY) minY = it.y1;
        if (it.y2 < minY) minY = it.y2;
        if (it.x1 > maxX) maxX = it.x1;
        if (it.x2 > maxX) maxX = it.x2;
        if (it.y1 > maxY) maxY = it.y1;
        if (it.y2 > maxY) maxY = it.y2;
      } else if (it.type == 'text') {
        if (it.x < minX) minX = it.x;
        if (it.y < minY) minY = it.y;
        if (it.x + 160 > maxX) maxX = it.x + 160;
        if (it.y + 48 > maxY) maxY = it.y + 48;
      }
    }

    if (!minX.isFinite || !maxX.isFinite) {
      return const BoardPreview(empty: true);
    }

    minX -= 24;
    minY -= 24;
    maxX += 24;
    maxY += 24;
    double spanW = (maxX - minX).clamp(240.0, 100000.0);
    double spanH = (maxY - minY).clamp(135.0, 100000.0);
    const targetRatio = 16.0 / 9.0;
    if (spanW / spanH > targetRatio) {
      final nh = spanW / targetRatio;
      minY -= (nh - spanH) * 0.5;
      spanH = nh;
    } else {
      final nw = spanH * targetRatio;
      minX -= (nw - spanW) * 0.5;
      spanW = nw;
    }

    double nx(double v) => ((v - minX) / spanW).clamp(0.0, 1.0);
    double ny(double v) => ((v - minY) / spanH).clamp(0.0, 1.0);

    final strokesOut = <BoardPreviewStroke>[];
    final shapesOut = <BoardPreviewShape>[];
    final textsOut = <BoardPreviewText>[];

    final strokeItems = items.where((i) => i.type == 'stroke').toList();
    final step = strokeItems.length > 60 ? (strokeItems.length ~/ 60) : 1;
    for (int idx = 0; idx < strokeItems.length && strokesOut.length < 60; idx += step) {
      final st = strokeItems[idx];
      if (st.points.isEmpty) continue;
      final pts = <Offset>[];
      if (st.points.length <= 14) {
        for (final p in st.points) {
          pts.add(Offset(nx(p.dx), ny(p.dy)));
        }
      } else {
        for (int k = 0; k < 14; k++) {
          final p = st.points[(k * (st.points.length - 1)) ~/ 13];
          pts.add(Offset(nx(p.dx), ny(p.dy)));
        }
      }
      strokesOut.add(BoardPreviewStroke(
        colorHex: st.colorHex,
        isHighlighter: st.tool == 'highlighter',
        points: pts,
      ));
    }

    for (final it in items) {
      if (it.type == 'shape' && shapesOut.length < 20) {
        shapesOut.add(BoardPreviewShape(
          shape: it.shape,
          colorHex: it.colorHex,
          x1: nx(it.x1),
          y1: ny(it.y1),
          x2: nx(it.x2),
          y2: ny(it.y2),
        ));
      } else if (it.type == 'text' && textsOut.length < 12) {
        textsOut.add(BoardPreviewText(
          x: nx(it.x),
          y: ny(it.y),
          colorHex: it.colorHex,
          sticky: it.sticky,
          text: it.text.length > 28 ? it.text.substring(0, 28) : it.text,
        ));
      }
    }

    return BoardPreview(
      empty: false,
      strokes: strokesOut,
      shapes: shapesOut,
      texts: textsOut,
    );
  }

  BoardSummary toSummary() => BoardSummary(
        id: id,
        title: title,
        paperStyle: paperStyle,
        origin: origin,
        ownerDeviceId: ownerDeviceId,
        version: version,
        marginLeft: marginLeft,
        marginRight: marginRight,
        deleted: deleted,
        itemCount: items.length,
        createdAt: createdAt,
        updatedAt: updatedAt,
        preview: buildLocalPreview(),
      );
}

class BoardFrame {
  double x;
  double y;
  double w;
  double h;

  BoardFrame({
    this.x = 96,
    this.y = 72,
    this.w = 960,
    this.h = 540,
  });

  factory BoardFrame.fromJson(Map<String, dynamic> j) => BoardFrame(
        x: (j['x'] as num?)?.toDouble() ?? 96,
        y: (j['y'] as num?)?.toDouble() ?? 72,
        w: (j['w'] as num?)?.toDouble() ?? 960,
        h: (j['h'] as num?)?.toDouble() ?? 540,
      );

  Map<String, dynamic> toJson() => {
        'x': double.parse(x.toStringAsFixed(2)),
        'y': double.parse(y.toStringAsFixed(2)),
        'w': double.parse(w.toStringAsFixed(2)),
        'h': double.parse(h.toStringAsFixed(2)),
      };

  BoardFrame copy() => BoardFrame(x: x, y: y, w: w, h: h);
}

class BoardItem {
  final String id;
  final String type; // 'stroke' | 'shape' | 'text'
  final String tool; // 'pen' | 'highlighter'
  final String shape; // 'rect' | 'ellipse' | 'diamond' | 'line' | 'arrow'
  final String colorHex;
  final double width;
  final List<Offset> points;
  final double x1;
  final double y1;
  final double x2;
  final double y2;
  final String text;
  final double x;
  final double y;
  final double fontSize;
  final bool sticky;

  BoardItem({
    required this.id,
    required this.type,
    this.tool = 'pen',
    this.shape = 'rect',
    this.colorHex = '#1B2432',
    this.width = 2.8,
    List<Offset>? points,
    this.x1 = 0,
    this.y1 = 0,
    this.x2 = 0,
    this.y2 = 0,
    this.text = '',
    this.x = 0,
    this.y = 0,
    this.fontSize = 20,
    this.sticky = false,
  }) : points = points ?? [];

  Color get color => parseHexColor(colorHex);

  static Color parseHexColor(String hex) {
    final clean = hex.replaceAll('#', '').trim();
    if (clean.length == 6) {
      final v = int.tryParse('FF$clean', radix: 16);
      if (v != null) return Color(v);
    }
    return const Color(0xFF1B2432);
  }

  factory BoardItem.fromJson(Map<String, dynamic> j) {
    final pts = <Offset>[];
    final rawPts = j['points'];
    if (rawPts is List) {
      for (final p in rawPts) {
        if (p is List && p.length >= 2) {
          pts.add(Offset(
            (p[0] as num).toDouble(),
            (p[1] as num).toDouble(),
          ));
        }
      }
    }
    return BoardItem(
      id: (j['id'] ?? '').toString(),
      type: (j['type'] ?? 'stroke').toString(),
      tool: (j['tool'] ?? 'pen').toString(),
      shape: (j['shape'] ?? 'rect').toString(),
      colorHex: (j['color'] ?? '#1B2432').toString(),
      width: (j['width'] as num?)?.toDouble() ?? 2.8,
      points: pts,
      x1: (j['x1'] as num?)?.toDouble() ?? 0,
      y1: (j['y1'] as num?)?.toDouble() ?? 0,
      x2: (j['x2'] as num?)?.toDouble() ?? 0,
      y2: (j['y2'] as num?)?.toDouble() ?? 0,
      text: (j['text'] ?? '').toString(),
      x: (j['x'] as num?)?.toDouble() ?? 0,
      y: (j['y'] as num?)?.toDouble() ?? 0,
      fontSize: (j['fontSize'] as num?)?.toDouble() ?? 20,
      sticky: j['sticky'] == true,
    );
  }

  Map<String, dynamic> toJson() {
    if (type == 'stroke') {
      return {
        'id': id,
        'type': 'stroke',
        'tool': tool,
        'color': colorHex,
        'width': double.parse(width.toStringAsFixed(2)),
        'points': points
            .map((p) => [
                  double.parse(p.dx.toStringAsFixed(2)),
                  double.parse(p.dy.toStringAsFixed(2)),
                ])
            .toList(),
      };
    }
    return {
      'id': id,
      'type': type,
      'shape': shape,
      'color': colorHex,
      'width': width,
      'x1': x1,
      'y1': y1,
      'x2': x2,
      'y2': y2,
      'text': text,
      'x': x,
      'y': y,
      'fontSize': fontSize,
      'sticky': sticky,
    };
  }
}

class DiaryInkPreset {
  final String name;
  final String hex;
  final Color color;

  const DiaryInkPreset(this.name, this.hex, this.color);

  static const List<DiaryInkPreset> palette = [
    DiaryInkPreset('Midnight Ink', '#1B2432', Color(0xFF1B2432)),
    DiaryInkPreset('Royal Blue', '#1D4ED8', Color(0xFF1D4ED8)),
    DiaryInkPreset('Margin Red', '#DC2626', Color(0xFFDC2626)),
    DiaryInkPreset('Forest Ink', '#059669', Color(0xFF059669)),
    DiaryInkPreset('Plum Violet', '#7C3AED', Color(0xFF7C3AED)),
    DiaryInkPreset('Ochre Gold', '#D97706', Color(0xFFD97706)),
  ];
}
