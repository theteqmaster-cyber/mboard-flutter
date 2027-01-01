import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mboard_flutter/mboard_pdf_generator.dart';
import 'package:mboard_flutter/models.dart';
import 'package:mboard_flutter/review_service.dart';

void main() {
  group('BoardAccessPolicy — Non-Blocking Conflict Risk Indicators', () {
    test('never blocks editing while flagging exact offline cross-origin danger states', () {
      // Gateway-origin board
      expect(
        BoardAccessPolicy.canEditOnMobile(origin: 'gateway', gatewayConnected: false),
        isTrue,
      );
      expect(
        BoardAccessPolicy.isConflictRiskOnMobile(origin: 'gateway', gatewayConnected: false),
        isTrue,
      );
      expect(
        BoardAccessPolicy.isConflictRiskOnMobile(origin: 'gateway', gatewayConnected: true),
        isFalse,
      );
      expect(
        BoardAccessPolicy.isConflictRiskOnGateway(origin: 'gateway', mobileConnected: false),
        isFalse,
      );

      // Mobile-origin board
      expect(
        BoardAccessPolicy.canEditOnGateway(origin: 'mobile', mobileConnected: false),
        isTrue,
      );
      expect(
        BoardAccessPolicy.isConflictRiskOnGateway(origin: 'mobile', mobileConnected: false),
        isTrue,
      );
      expect(
        BoardAccessPolicy.isConflictRiskOnGateway(origin: 'mobile', mobileConnected: true),
        isFalse,
      );
      expect(
        BoardAccessPolicy.isConflictRiskOnMobile(origin: 'mobile', gatewayConnected: false),
        isFalse,
      );
    });
  });

  group('MBoardPdfGenerator — Width Fit, Anti-Split Slicing & Vector PDF Output', () {
    test('expands horizontal export span automatically when strokes spill past red margins', () {
      final wideStroke = BoardItem(
        id: 's_wide',
        type: 'stroke',
        points: const [Offset(40, 100), Offset(780, 120)],
      );
      final bounds = MBoardPdfGenerator.computeBounds(
        items: [wideStroke],
        marginLeft: 24.0,
        marginRight: 516.0,
      );
      expect(bounds.hasContent, isTrue);
      expect(bounds.exportRight, greaterThan(780.0));
      expect(bounds.usedWidth, greaterThan(516.0 - 24.0));
    });

    test('snaps vertical page break into zero-ink horizontal whitespace gap', () {
      // Stroke A at y=100..440, clean whitespace gap at y=460..510, Stroke B crossing nominal cut y=520..620
      final items = [
        BoardItem(
          id: 'st_a',
          type: 'stroke',
          points: const [Offset(50, 100), Offset(400, 440)],
        ),
        BoardItem(
          id: 'st_b',
          type: 'stroke',
          points: const [Offset(50, 510), Offset(400, 620)],
        ),
      ];
      final slices = MBoardPdfGenerator.computeSlices(
        minY: 50,
        maxY: 640,
        firstPageWorldH: 500, // nominal cut = 550 (right inside st_b!)
        nextPageWorldH: 500,
        items: items,
      );
      expect(slices.length, 2);
      // Bottom 12% band of 500 is [490..550] -> clean zero-ink gap exists at [490..508]!
      expect(slices.first.$2, inInclusiveRange(489.0, 509.0));
    });

    test('generates valid compressed multi-page A4 %PDF-1.4 document with mBoard metadata & footer', () {
      final items = <BoardItem>[];
      // Build 30 lines of handwriting spanning y = 100 .. 2600 -> guarantees multi-page slicing
      for (int i = 0; i < 30; i++) {
        final y = 100.0 + i * 85.0;
        items.add(BoardItem(
          id: 'line_$i',
          type: 'stroke',
          colorHex: i.isEven ? '#1B2432' : '#1D4ED8',
          points: [Offset(40, y), Offset(260, y + 8), Offset(480, y - 4)],
        ));
      }
      items.add(BoardItem(
        id: 'note_1',
        type: 'text',
        text: 'Eigenvalues & Stability',
        x: 60,
        y: 130,
        sticky: true,
      ));

      final result = MBoardPdfGenerator.generateBoardPdf(
        title: 'Computational Modelling Lecture 2',
        paperStyle: 'diary',
        origin: 'mobile',
        items: items,
        marginLeft: 24.0,
        marginRight: 516.0,
        createdAt: '2026-12-20T17:00:00',
        updatedAt: '2026-12-20T17:30:00',
      );

      expect(result.pageCount, greaterThanOrEqualTo(3));
      final header = latin1.decode(result.bytes.sublist(0, 8));
      final tail = latin1.decode(result.bytes.sublist(result.bytes.length - 6));
      final fullLatin = latin1.decode(result.bytes, allowInvalid: true);
      expect(header, '%PDF-1.4');
      expect(tail, '%%EOF\n');
      expect(fullLatin, contains('/Filter /FlateDecode'));
      expect(fullLatin, contains('/Count ${result.pageCount}'));
    });
  });

  group('MBoardReviewCooldownGuard — Single 120s Cooldown', () {
    const guard = MBoardReviewCooldownGuard(cooldownDuration: Duration(seconds: 120));

    test('allows valid first submission, enforces single cooldown, and unlocks cleanly after 120s', () {
      final t0 = DateTime.utc(2026, 12, 20, 17, 0, 0);
      expect(
        guard.validate(rating: 5, message: 'PDF export is super clean!', lastSubmittedAt: null).allowed,
        isTrue,
      );
      expect(
        guard.validate(rating: 0, message: 'Missing star', lastSubmittedAt: null).allowed,
        isFalse,
      );
      expect(
        guard.validate(rating: 5, message: '   ', lastSubmittedAt: null).allowed,
        isFalse,
      );

      final during = guard.validate(
        rating: 4,
        message: 'Second note',
        lastSubmittedAt: t0,
        now: t0.add(const Duration(seconds: 45)),
      );
      expect(during.allowed, isFalse);
      expect(during.remainingCooldown, const Duration(seconds: 75));

      final after = guard.validate(
        rating: 4,
        message: 'Second note',
        lastSubmittedAt: t0,
        now: t0.add(const Duration(seconds: 120)),
      );
      expect(after.allowed, isTrue);
    });
  });
}
