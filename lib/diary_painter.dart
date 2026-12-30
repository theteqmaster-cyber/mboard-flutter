import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'models.dart';

/// High-FPS ruled diary paper & smooth Bezier ink CustomPainter.
/// Maps the landscape phone screen directly onto the PC mBoard's active Phone Frame.
class DiaryCanvasPainter extends CustomPainter {
  final BoardFrame frame;
  final String paperStyle; // 'diary' | 'grid' | 'blank'
  final double marginLeft;
  final double marginRight;
  final List<BoardItem> items;
  final Map<String, BoardItem> remoteLiveStrokes;
  final BoardItem? activeLocalStroke;
  final List<BoardItem> offlineQueue;

  DiaryCanvasPainter({
    required this.frame,
    required this.paperStyle,
    this.marginLeft = 24.0,
    this.marginRight = 516.0,
    required this.items,
    required this.remoteLiveStrokes,
    required this.activeLocalStroke,
    required this.offlineQueue,
  });

  /// Exact uniform scale + offset mapping world frame -> phone screen cleanly.
  static ({double scale, double ox, double oy}) computeTransform(
    Size size,
    BoardFrame frame,
  ) {
    final sx = size.width / frame.w;
    final sy = size.height / frame.h;
    final scale = math.min(sx, sy);
    final usedW = frame.w * scale;
    final usedH = frame.h * scale;
    return (
      scale: scale,
      ox: (size.width - usedW) * 0.5,
      oy: (size.height - usedH) * 0.5,
    );
  }

  static Offset screenToWorld(Offset local, Size size, BoardFrame frame) {
    final t = computeTransform(size, frame);
    return Offset(
      (local.dx - t.ox) / t.scale + frame.x,
      (local.dy - t.oy) / t.scale + frame.y,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    // 1. Warm ivory diary paper base
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFFAF6EE),
    );

    final t = computeTransform(size, frame);

    canvas.save();
    canvas.translate(t.ox, t.oy);
    canvas.scale(t.scale, t.scale);
    canvas.translate(-frame.x, -frame.y);

    // Compute visible world rectangle (covers entire phone screen even past frame edge)
    final visLeft = frame.x - t.ox / t.scale;
    final visTop = frame.y - t.oy / t.scale;
    final visRight = visLeft + size.width / t.scale;
    final visBottom = visTop + size.height / t.scale;

    // 2. Classic Diary Book Lines (36px world rule spacing — 1:1 with PC mBoard!)
    if (paperStyle == 'diary') {
      const spacing = 36.0;
      final firstY = (visTop / spacing).floor() * spacing;
      final linePaint = Paint()
        ..color = const Color(0x576C95C4)
        ..strokeWidth = 1.05 / t.scale.clamp(0.6, 2.0)
        ..style = PaintingStyle.stroke;

      for (var wy = firstY; wy <= visBottom; wy += spacing) {
        canvas.drawLine(Offset(visLeft, wy), Offset(visRight, wy), linePaint);
      }
    } else if (paperStyle == 'grid') {
      const step = 32.0;
      final fx = (visLeft / step).floor() * step;
      final fy = (visTop / step).floor() * step;
      final gp = Paint()
        ..color = const Color(0x3D7492B4)
        ..strokeWidth = 0.9 / t.scale.clamp(0.6, 2.0);
      for (var wx = fx; wx <= visRight; wx += step) {
        canvas.drawLine(Offset(wx, visTop), Offset(wx, visBottom), gp);
      }
      for (var wy = fy; wy <= visBottom; wy += step) {
        canvas.drawLine(Offset(visLeft, wy), Offset(visRight, wy), gp);
      }
    }

    // Infinite Vertical Red Margin Rails (-∞ to +∞) sized to board origin (Mobile vs PC)
    final marginPaint = Paint()
      ..color = const Color(0x7ADA4852)
      ..strokeWidth = 1.35 / t.scale.clamp(0.6, 2.0);
    if (marginLeft >= visLeft - 4 && marginLeft <= visRight + 4) {
      canvas.drawLine(Offset(marginLeft, visTop), Offset(marginLeft, visBottom), marginPaint);
    }
    if (marginRight >= visLeft - 4 && marginRight <= visRight + 4) {
      canvas.drawLine(Offset(marginRight, visTop), Offset(marginRight, visBottom), marginPaint);
    }

    // Subtle soft edge frame showing exact PC target zone bounds
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(frame.x, frame.y, frame.w, frame.h),
        const Radius.circular(6),
      ),
      Paint()
        ..color = const Color(0x181B2432)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2 / t.scale,
    );

    // 3. Draw committed board items + live strokes + offline scratch strokes
    for (final it in items) {
      _drawItem(canvas, it);
    }
    for (final it in offlineQueue) {
      _drawItem(canvas, it);
    }
    for (final st in remoteLiveStrokes.values) {
      _drawStroke(canvas, st);
    }
    if (activeLocalStroke != null) {
      _drawStroke(canvas, activeLocalStroke!);
    }

    canvas.restore();
  }

  void _drawItem(Canvas canvas, BoardItem it) {
    if (it.type == 'stroke') {
      _drawStroke(canvas, it);
    } else if (it.type == 'shape') {
      _drawShape(canvas, it);
    } else if (it.type == 'text') {
      _drawText(canvas, it);
    }
  }

  void _drawStroke(Canvas canvas, BoardItem st) {
    final pts = st.points;
    if (pts.isEmpty) return;

    final isHl = st.tool == 'highlighter';
    final paint = Paint()
      ..color = isHl ? st.color.withValues(alpha: 0.28) : st.color
      ..strokeWidth = isHl ? math.max(14.0, st.width * 5.2) : st.width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true;

    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    if (pts.length == 1) {
      path.lineTo(pts.first.dx + 0.5, pts.first.dy + 0.5);
    } else if (pts.length == 2) {
      path.lineTo(pts[1].dx, pts[1].dy);
    } else {
      for (var i = 1; i < pts.length - 1; i++) {
        final mx = (pts[i].dx + pts[i + 1].dx) * 0.5;
        final my = (pts[i].dy + pts[i + 1].dy) * 0.5;
        path.quadraticBezierTo(pts[i].dx, pts[i].dy, mx, my);
      }
      path.lineTo(pts.last.dx, pts.last.dy);
    }
    canvas.drawPath(path, paint);
  }

  void _drawShape(Canvas canvas, BoardItem sh) {
    final paint = Paint()
      ..color = sh.color
      ..strokeWidth = sh.width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true;

    final rect = Rect.fromPoints(Offset(sh.x1, sh.y1), Offset(sh.x2, sh.y2));
    if (sh.shape == 'rect') {
      canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(6)), paint);
    } else if (sh.shape == 'ellipse') {
      canvas.drawOval(rect, paint);
    } else if (sh.shape == 'diamond') {
      final path = Path()
        ..moveTo(rect.center.dx, rect.top)
        ..lineTo(rect.right, rect.center.dy)
        ..lineTo(rect.center.dx, rect.bottom)
        ..lineTo(rect.left, rect.center.dy)
        ..close();
      canvas.drawPath(path, paint);
    } else if (sh.shape == 'line' || sh.shape == 'arrow') {
      canvas.drawLine(Offset(sh.x1, sh.y1), Offset(sh.x2, sh.y2), paint);
      if (sh.shape == 'arrow') {
        final ang = math.atan2(sh.y2 - sh.y1, sh.x2 - sh.x1);
        final head = math.max(11.0, sh.width * 4.2);
        canvas.drawLine(
          Offset(sh.x2, sh.y2),
          Offset(sh.x2 - head * math.cos(ang - 0.45),
              sh.y2 - head * math.sin(ang - 0.45)),
          paint,
        );
        canvas.drawLine(
          Offset(sh.x2, sh.y2),
          Offset(sh.x2 - head * math.cos(ang + 0.45),
              sh.y2 - head * math.sin(ang + 0.45)),
          paint,
        );
      }
    }
  }

  void _drawText(Canvas canvas, BoardItem it) {
    final tp = TextPainter(
      text: TextSpan(
        text: it.text,
        style: TextStyle(
          color: it.sticky ? const Color(0xFF1B2432) : it.color,
          fontSize: it.fontSize,
          fontFamily: 'serif',
          height: 1.45,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 420);

    if (it.sticky) {
      final r = RRect.fromRectAndRadius(
        Rect.fromLTWH(
          it.x,
          it.y,
          math.max(140, tp.width + 28),
          math.max(70, tp.height + 26),
        ),
        const Radius.circular(10),
      );
      canvas.drawRRect(r, Paint()..color = const Color(0xFFFEF3C7));
      canvas.drawRRect(
        r,
        Paint()
          ..color = const Color(0x6BD97706)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );
      tp.paint(canvas, Offset(it.x + 14, it.y + 13));
    } else {
      tp.paint(canvas, Offset(it.x, it.y));
    }
  }

  @override
  bool shouldRepaint(covariant DiaryCanvasPainter oldDelegate) => true;
}

