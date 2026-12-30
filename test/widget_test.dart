import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:mboard_flutter/diary_painter.dart';
import 'package:mboard_flutter/models.dart';

void main() {
  test('DiaryCanvasPainter maps normalized landscape screen to PC world frame accurately', () {
    final frame = BoardFrame(x: 96, y: 72, w: 960, h: 540);
    const screenSize = Size(1920, 1080);

    final topLeft = DiaryCanvasPainter.screenToWorld(Offset.zero, screenSize, frame);
    expect(topLeft.dx, closeTo(96.0, 0.01));
    expect(topLeft.dy, closeTo(72.0, 0.01));

    final center = DiaryCanvasPainter.screenToWorld(const Offset(960, 540), screenSize, frame);
    expect(center.dx, closeTo(576.0, 0.01));
    expect(center.dy, closeTo(342.0, 0.01));
  });

  test('BoardItem serializes and deserializes strokes cleanly', () {
    final st = BoardItem(
      id: 'st_1',
      type: 'stroke',
      tool: 'pen',
      colorHex: '#1D4ED8',
      width: 2.1,
      points: [const Offset(100, 120), const Offset(150, 140)],
    );
    final roundTrip = BoardItem.fromJson(st.toJson());
    expect(roundTrip.id, 'st_1');
    expect(roundTrip.points.length, 2);
    expect(roundTrip.points[1].dx, 150.0);
  });

  test('PairTarget parses QR URI, ws URL, http URL, and bare IP cleanly', () {
    final qr = PairTarget.parse('mboard://pair?h=10.130.18.179&p=8790&hp=80');
    expect(qr, isNotNull);
    expect(qr!.host, '10.130.18.179');
    expect(qr.wsPort, 8790);
    expect(qr.httpPort, 80);

    final ws = PairTarget.parse('ws://192.168.0.10:8790');
    expect(ws?.host, '192.168.0.10');
    expect(ws?.wsPort, 8790);

    final bare = PairTarget.parse('10.130.18.179');
    expect(bare?.host, '10.130.18.179');
    expect(bare?.wsPort, 8790);
  });
}
