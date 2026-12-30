import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'models.dart';

class _PdfRgb {
  final double r;
  final double g;
  final double b;
  const _PdfRgb(this.r, this.g, this.b);

  String get fill =>
      '${r.toStringAsFixed(3)} ${g.toStringAsFixed(3)} ${b.toStringAsFixed(3)} rg';
  String get stroke =>
      '${r.toStringAsFixed(3)} ${g.toStringAsFixed(3)} ${b.toStringAsFixed(3)} RG';
}

class MBoardPdfBounds {
  final bool hasContent;
  final double exportLeft;
  final double exportRight;
  final double usedWidth;
  final double minY;
  final double maxY;
  final double marginLeft;
  final double marginRight;

  const MBoardPdfBounds({
    required this.hasContent,
    required this.exportLeft,
    required this.exportRight,
    required this.usedWidth,
    required this.minY,
    required this.maxY,
    required this.marginLeft,
    required this.marginRight,
  });
}

class MBoardPdfResult {
  final Uint8List bytes;
  final int pageCount;

  const MBoardPdfResult({
    required this.bytes,
    required this.pageCount,
  });
}

/// Pure-Dart, zero-dependency A4 Vector PDF 1.4 Generator for mBoard Pad.
/// Mirrors Zwanane's print-ready metadata header, continuation headers,
/// `Page X of Y` footers, and Teqmaster closing colophon—rebranded to mBoard.
class MBoardPdfGenerator {
  static const double pageW = 595.28; // A4 width in pt
  static const double pageH = 841.89; // A4 height in pt
  static const double marginL = 36.0;
  static const double marginR = 36.0;
  static const double contentW = pageW - marginL - marginR; // 523.28 pt
  static const double footerReserve = 58.0;

  static const String appVersion = '2.1.0';
  static const String colophonQuote =
      'It is foolish to fear what we have yet to see and feel.';

  static const _accent = _PdfRgb(0.706, 0.478, 0.165); // #B47A2A Diary Amber
  static const _accentSoft = _PdfRgb(0.988, 0.969, 0.933); // Whisper Cream
  static const _accentSec = _PdfRgb(0.106, 0.141, 0.196); // #1B2432 Ink Slate
  static const _white = _PdfRgb(1.0, 1.0, 1.0);
  static const _inkPrimary = _PdfRgb(0.09, 0.12, 0.18);
  static const _inkSecondary = _PdfRgb(0.28, 0.33, 0.41);
  static const _inkMuted = _PdfRgb(0.45, 0.49, 0.56);
  static const _borderColor = _PdfRgb(0.85, 0.83, 0.79);
  static const _faintRule = _PdfRgb(0.83, 0.88, 0.94);
  static const _faintGrid = _PdfRgb(0.87, 0.90, 0.94);
  static const _faintMargin = _PdfRgb(0.91, 0.71, 0.73);
  static const _paperSliceBg = _PdfRgb(0.996, 0.992, 0.982);

  static String _f(double v) => v.toStringAsFixed(2);

  static _PdfRgb _parseHex(String hex) {
    final clean = hex.replaceAll('#', '').trim();
    if (clean.length == 6) {
      final r = int.tryParse(clean.substring(0, 2), radix: 16);
      final g = int.tryParse(clean.substring(2, 4), radix: 16);
      final b = int.tryParse(clean.substring(4, 6), radix: 16);
      if (r != null && g != null && b != null) {
        return _PdfRgb(r / 255.0, g / 255.0, b / 255.0);
      }
    }
    return _accentSec;
  }

  static _PdfRgb _blendOnPaper(_PdfRgb c, double alpha) {
    final a = alpha.clamp(0.0, 1.0);
    return _PdfRgb(
      c.r * a + _paperSliceBg.r * (1.0 - a),
      c.g * a + _paperSliceBg.g * (1.0 - a),
      c.b * a + _paperSliceBg.b * (1.0 - a),
    );
  }

  static String _sanitize(String raw) {
    var s = raw
        .replaceAll('\u2014', '--')
        .replaceAll('\u2013', '-')
        .replaceAll('\u2018', "'")
        .replaceAll('\u2019', "'")
        .replaceAll('\u201c', '"')
        .replaceAll('\u201d', '"')
        .replaceAll('\u2022', '|')
        .replaceAll('\u2026', '...')
        .replaceAll('\u00a0', ' ');
    final sb = StringBuffer();
    for (final code in s.codeUnits) {
      if (code >= 32 && code <= 126) {
        sb.writeCharCode(code);
      } else if (code == 10 || code == 13 || code == 9) {
        sb.write(' ');
      }
    }
    return sb.toString();
  }

  static String _escape(String raw) {
    return _sanitize(raw)
        .replaceAll(r'\', r'\\')
        .replaceAll('(', r'\(')
        .replaceAll(')', r'\)');
  }

  static double _measureText(String text, double size, {bool bold = false}) {
    final s = _sanitize(text);
    final factor = bold ? 0.56 : 0.52;
    double total = 0.0;
    for (int i = 0; i < s.length; i++) {
      final ch = s[i];
      if ('ilI.,:;\'!|[]() '.contains(ch)) {
        total += size * 0.28;
      } else if ('mwMW@%#'.contains(ch)) {
        total += size * 0.78;
      } else if (ch.toUpperCase() == ch && ch.toLowerCase() != ch) {
        total += size * (bold ? 0.66 : 0.61);
      } else {
        total += size * factor;
      }
    }
    return total;
  }

  static String _truncate(String text, double maxW, double size, {bool bold = false}) {
    var s = _sanitize(text);
    if (_measureText(s, size, bold: bold) <= maxW) return s;
    while (s.length > 3 && _measureText('$s...', size, bold: bold) > maxW) {
      s = s.substring(0, s.length - 1);
    }
    return '$s...';
  }

  static List<String> _wrap(String text, double maxW, double size, {bool bold = false}) {
    final words = _sanitize(text).split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return [''];
    final lines = <String>[];
    var cur = '';
    for (final w in words) {
      final cand = cur.isEmpty ? w : '$cur $w';
      if (cur.isNotEmpty && _measureText(cand, size, bold: bold) > maxW) {
        lines.add(cur);
        cur = w;
      } else {
        cur = cand;
      }
    }
    if (cur.isNotEmpty) lines.add(cur);
    return lines;
  }

  static String _formatDate(String iso) {
    final dt = DateTime.tryParse(iso)?.toLocal() ?? DateTime.now();
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '${days[dt.weekday - 1]}, ${months[dt.month - 1]} ${dt.day}, ${dt.year} | $hh:$mm';
  }

  /// Step 1: Measure real used content bounds & fit width (auto-zooming out if writing spills over red margins!).
  static MBoardPdfBounds computeBounds({
    required List<BoardItem> items,
    required double marginLeft,
    required double marginRight,
    BoardFrame? frame,
  }) {
    double minX = double.infinity;
    double maxX = double.negativeInfinity;
    double minY = double.infinity;
    double maxY = double.negativeInfinity;

    for (final it in items) {
      if (it.type == 'stroke') {
        final hw = math.max(1.5, it.width * 0.6);
        for (final pt in it.points) {
          if (pt.dx - hw < minX) minX = pt.dx - hw;
          if (pt.dx + hw > maxX) maxX = pt.dx + hw;
          if (pt.dy - hw < minY) minY = pt.dy - hw;
          if (pt.dy + hw > maxY) maxY = pt.dy + hw;
        }
      } else if (it.type == 'shape') {
        final hw = math.max(2.0, it.width * 0.6);
        minX = math.min(minX, math.min(it.x1, it.x2) - hw);
        maxX = math.max(maxX, math.max(it.x1, it.x2) + hw);
        minY = math.min(minY, math.min(it.y1, it.y2) - hw);
        maxY = math.max(maxY, math.max(it.y1, it.y2) + hw);
      } else if (it.type == 'text') {
        final lines = it.text.split('\n');
        double maxLineW = 40.0;
        for (final ln in lines) {
          maxLineW = math.max(maxLineW, _measureText(ln, it.fontSize));
        }
        final estW = math.max(it.sticky ? 140.0 : 40.0, maxLineW + 28.0);
        final estH = math.max(it.sticky ? 70.0 : it.fontSize * 1.4, lines.length * it.fontSize * 1.45 + 26.0);
        minX = math.min(minX, it.x);
        maxX = math.max(maxX, it.x + estW);
        minY = math.min(minY, it.y);
        maxY = math.max(maxY, it.y + estH);
      }
    }

    double mL = marginLeft;
    double mR = marginRight;
    if (mR <= mL + 80.0) {
      mL = 24.0;
      mR = 516.0;
    }

    final hasContent = minX.isFinite && maxX.isFinite;
    if (!hasContent) {
      final fy = frame?.y ?? 48.0;
      final fh = frame?.h ?? 480.0;
      return MBoardPdfBounds(
        hasContent: false,
        exportLeft: mL,
        exportRight: mR,
        usedWidth: math.max(240.0, mR - mL),
        minY: fy,
        maxY: fy + fh,
        marginLeft: mL,
        marginRight: mR,
      );
    }

    final exportLeft = math.min(mL - 12.0, minX - 24.0);
    final exportRight = math.max(mR + 12.0, maxX + 24.0);
    return MBoardPdfBounds(
      hasContent: true,
      exportLeft: exportLeft,
      exportRight: exportRight,
      usedWidth: math.max(240.0, exportRight - exportLeft),
      minY: minY - 28.0,
      maxY: maxY + 28.0,
      marginLeft: mL,
      marginRight: mR,
    );
  }

  /// Step 2: Top-to-bottom vertical slicing with 12% bottom-band zero-ink anti-split gap detection.
  static List<(double, double)> computeSlices({
    required double minY,
    required double maxY,
    required double firstPageWorldH,
    required double nextPageWorldH,
    required List<BoardItem> items,
  }) {
    if (maxY <= minY + 1.0) {
      return [(minY, minY + math.max(100.0, firstPageWorldH))];
    }

    final intervals = <(double, double)>[];
    for (final it in items) {
      if (it.type == 'stroke') {
        final hw = math.max(1.5, it.width * 0.6);
        if (it.points.length == 1) {
          intervals.add((it.points.first.dy - hw, it.points.first.dy + hw));
        } else {
          for (int i = 0; i < it.points.length - 1; i++) {
            final y0 = it.points[i].dy;
            final y1 = it.points[i + 1].dy;
            intervals.add((math.min(y0, y1) - hw, math.max(y0, y1) + hw));
          }
        }
      } else if (it.type == 'shape') {
        intervals.add((math.min(it.y1, it.y2) - 2.0, math.max(it.y1, it.y2) + 2.0));
      } else if (it.type == 'text') {
        final lines = it.text.split('\n');
        final estH = math.max(it.sticky ? 70.0 : it.fontSize * 1.4, lines.length * it.fontSize * 1.45 + 24.0);
        intervals.add((it.y, it.y + estH));
      }
    }

    final slices = <(double, double)>[];
    double cursor = minY;
    int pageIdx = 0;
    while (cursor < maxY - 0.5 && pageIdx < 80) {
      final availH = math.max(80.0, pageIdx == 0 ? firstPageWorldH : nextPageWorldH);
      final nominalCut = cursor + availH;
      if (nominalCut >= maxY) {
        slices.add((cursor, maxY));
        break;
      }

      double bestCut = nominalCut;
      int bestCross = 1 << 30;
      const steps = 24;
      for (int s = 0; s <= steps; s++) {
        final candY = nominalCut - (availH * 0.12) * (s / steps);
        if (candY <= cursor + availH * 0.5) break;
        int cross = 0;
        for (final iv in intervals) {
          if (iv.$1 <= candY && candY <= iv.$2) {
            cross++;
            if (cross >= bestCross) break;
          }
        }
        if (cross < bestCross) {
          bestCross = cross;
          bestCut = candY;
          if (cross == 0) break;
        }
      }
      if (bestCut <= cursor + 20.0) bestCut = nominalCut;
      slices.add((cursor, bestCut));
      cursor = bestCut;
      pageIdx++;
    }
    return slices.isEmpty ? [(minY, maxY)] : slices;
  }

  /// Generates the complete print-ready compressed vector A4 PDF for a board.
  static MBoardPdfResult generateBoardPdf({
    required String title,
    required String paperStyle,
    required String origin,
    required List<BoardItem> items,
    required double marginLeft,
    required double marginRight,
    BoardFrame? frame,
    String createdAt = '',
    String updatedAt = '',
  }) {
    final cleanTitle = title.trim().isEmpty ? 'Untitled Diary Board' : title.trim();
    final normStyle = paperStyle.toLowerCase().trim();
    final docTypeLabel = switch (normStyle) {
      'grid' => 'GRAPH BOARD',
      'blank' => 'BLANK BOARD',
      _ => 'DIARY BOARD',
    };
    final paperLabel = switch (normStyle) {
      'grid' => 'Graph Grid',
      'blank' => 'Blank Cream',
      _ => 'Ruled Diary',
    };
    final originLabel =
        BoardAccessPolicy.normalizeOrigin(origin) == 'mobile' ? 'Mobile Pad' : 'Gateway PC';

    final bounds = computeBounds(
      items: items,
      marginLeft: marginLeft,
      marginRight: marginRight,
      frame: frame,
    );
    final scale = contentW / bounds.usedWidth;

    final dummyMeta = <(String, String)>[
      ('Origin', originLabel),
      ('Paper Style', paperLabel),
      ('Items', '${items.length} strokes & notes'),
      ('Pages', '1 A4 page'),
      ('Last Updated', _formatDate(updatedAt)),
      ('Created', _formatDate(createdAt)),
    ];
    final p1Top = _renderFirstHeader(StringBuffer(), cleanTitle, docTypeLabel, dummyMeta);
    final pnTop = _renderContinuationHeader(StringBuffer(), cleanTitle, docTypeLabel);
    final p1Avail = math.max(140.0, p1Top - footerReserve);
    final pnAvail = math.max(200.0, pnTop - footerReserve);

    final slices = computeSlices(
      minY: bounds.minY,
      maxY: bounds.maxY,
      firstPageWorldH: p1Avail / scale,
      nextPageWorldH: pnAvail / scale,
      items: items,
    );

    final lastSliceHPt = (slices.last.$2 - slices.last.$1) * scale;
    final lastAvailPt = slices.length == 1 ? p1Avail : pnAvail;
    final colophonNeedsNewPage = (lastAvailPt - lastSliceHPt) < 98.0;
    final totalPages = slices.length + (colophonNeedsNewPage ? 1 : 0);

    final metadata = <(String, String)>[
      ('Origin', originLabel),
      ('Paper Style', paperLabel),
      ('Items', '${items.length} strokes & notes'),
      ('Pages', '$totalPages A4 ${totalPages == 1 ? "page" : "pages"}'),
      ('Last Updated', _formatDate(updatedAt)),
      ('Created', _formatDate(createdAt)),
    ];

    final pageBuffers = <StringBuffer>[];
    for (int idx = 0; idx < slices.length; idx++) {
      final (y0, y1) = slices[idx];
      final buf = StringBuffer();
      _drawRect(buf, 0, 0, pageW, pageH, fill: _white);
      final topY = idx == 0
          ? _renderFirstHeader(buf, cleanTitle, docTypeLabel, metadata)
          : _renderContinuationHeader(buf, cleanTitle, docTypeLabel);
      final avail = math.max(100.0, topY - footerReserve);
      final sliceHPt = math.min(avail, math.max(60.0, (y1 - y0) * scale));

      _renderSliceVector(
        buf: buf,
        items: items,
        paperStyle: normStyle,
        exportLeft: bounds.exportLeft,
        usedWidth: bounds.usedWidth,
        sliceTopY: y0,
        sliceBottomY: y1,
        boxX: marginL,
        boxTopPdfY: topY,
        boxW: contentW,
        boxH: sliceHPt,
        scale: scale,
        marginLeft: bounds.marginLeft,
        marginRight: bounds.marginRight,
      );

      if (idx == slices.length - 1 && !colophonNeedsNewPage) {
        _renderColophon(buf, topY - sliceHPt - 12.0);
      }
      pageBuffers.add(buf);
    }

    if (colophonNeedsNewPage) {
      final buf = StringBuffer();
      _drawRect(buf, 0, 0, pageW, pageH, fill: _white);
      final topY = _renderContinuationHeader(buf, cleanTitle, docTypeLabel);
      _renderColophon(buf, topY - 6.0);
      pageBuffers.add(buf);
    }

    for (int i = 0; i < pageBuffers.length; i++) {
      _appendFooter(pageBuffers[i], i + 1, pageBuffers.length);
    }

    return MBoardPdfResult(
      bytes: _assemblePdf(pageBuffers),
      pageCount: pageBuffers.length,
    );
  }

  /// Writes PDF to storage and presents a clean Preview / Save to Downloads sheet.
  static Future<void> exportAndPresentSheet({
    required BuildContext context,
    required MBoardPdfResult result,
    required String title,
  }) async {
    final safeBase = title
        .replaceAll(RegExp(r'[^a-zA-Z0-9_\-\s]'), '')
        .trim()
        .replaceAll(RegExp(r'\s+'), '_');
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    final baseName = safeBase.isEmpty
        ? 'mBoard_Diary'
        : safeBase.substring(0, math.min(safeBase.length, 40));
    final fileName = '${baseName}_$stamp.pdf';

    final tmpDir = await getTemporaryDirectory();
    final pdfDir = Directory(p.join(tmpDir.path, 'mboard_pdfs'));
    if (!await pdfDir.exists()) {
      await pdfDir.create(recursive: true);
    }
    final pdfFile = File(p.join(pdfDir.path, fileName));
    await pdfFile.writeAsBytes(result.bytes, flush: true);

    if (!context.mounted) return;
    final sizeKb = (result.bytes.length / 1024).toStringAsFixed(1);

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFFFFFDF8),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFFD6CEC0),
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFB47A2A).withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.picture_as_pdf_rounded,
                      color: Color(0xFFB47A2A),
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'mBoard Print-Ready PDF Ready',
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF1B2432),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${result.pageCount} A4 ${result.pageCount == 1 ? "page" : "pages"} • $sizeKb KB • $fileName',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: Color(0xFF64748B),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF1B2432),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await OpenFilex.open(pdfFile.path);
                      },
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      label: const Text('Open / Share PDF'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF1B2432),
                        side: const BorderSide(color: Color(0xFFD6CEC0)),
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                      onPressed: () async {
                        Navigator.pop(ctx);
                        String savedPath = pdfFile.path;
                        try {
                          if (Platform.isAndroid) {
                            final dlDir = Directory('/storage/emulated/0/Download');
                            if (await dlDir.exists()) {
                              final dst = File(p.join(dlDir.path, fileName));
                              await dst.writeAsBytes(result.bytes, flush: true);
                              savedPath = dst.path;
                            } else {
                              final ext = await getExternalStorageDirectory();
                              if (ext != null) {
                                final dst = File(p.join(ext.path, fileName));
                                await dst.writeAsBytes(result.bytes, flush: true);
                                savedPath = dst.path;
                              }
                            }
                          } else {
                            final docs = await getApplicationDocumentsDirectory();
                            final dst = File(p.join(docs.path, fileName));
                            await dst.writeAsBytes(result.bytes, flush: true);
                            savedPath = dst.path;
                          }
                        } catch (_) {}
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              behavior: SnackBarBehavior.floating,
                              content: Text('Saved PDF: $savedPath'),
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.download_rounded, size: 18),
                      label: const Text('Save PDF'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── LOW-LEVEL VECTOR DRAWING HELPERS ──

  static double _renderFirstHeader(
    StringBuffer buf,
    String title,
    String docTypeLabel,
    List<(String, String)> metadata,
  ) {
    _drawRect(buf, 0, pageH - 6, pageW * 0.72, 6, fill: _accent);
    _drawRect(buf, pageW * 0.72, pageH - 6, pageW * 0.28, 6, fill: _accentSec);

    final brandY = pageH - 40;
    _drawEmblem(buf, marginL, brandY - 2, 22);
    _drawText(buf, 'mBOARD', marginL + 30, brandY + 8, 'F2', 13.5, _inkPrimary);
    _drawText(
      buf,
      'DIARY WHITEBOARD STUDIO  |  PRINT & SHARE EDITION',
      marginL + 30,
      brandY - 2.5,
      'F1',
      7.2,
      _inkMuted,
    );

    final pillTxt = _sanitize(docTypeLabel).toUpperCase();
    final pillW = _measureText(pillTxt, 8.0, bold: true) + 20;
    final pillX = pageW - marginR - pillW;
    _drawRoundedRect(
      buf,
      pillX,
      brandY + 1,
      pillW,
      18,
      5,
      fill: _accentSoft,
      stroke: _accent,
      lineW: 0.8,
    );
    _drawText(buf, pillTxt, pillX + 10, brandY + 7, 'F2', 8.0, _accent);
    _drawLine(buf, marginL, brandY - 11, pageW - marginR, brandY - 11, _borderColor, 0.7);

    double y = brandY - 32;
    final titleLines = _wrap(title, contentW, 18.0, bold: true).take(2);
    for (final ln in titleLines) {
      _drawText(buf, ln, marginL, y, 'F2', 18.0, _inkPrimary);
      y -= 21.5;
    }
    y += 4;

    if (metadata.isNotEmpty) {
      final rows = (metadata.length / 2).ceil();
      final cardH = 14.0 + rows * 22.0;
      final cardBottom = y - cardH;
      _drawRoundedRect(
        buf,
        marginL,
        cardBottom,
        contentW,
        cardH,
        6,
        fill: _accentSoft,
        stroke: _borderColor,
        lineW: 0.7,
      );
      _drawRect(buf, marginL, cardBottom, 4.0, cardH, fill: _accent);

      final colW = (contentW - 28.0) / 2.0;
      for (int i = 0; i < metadata.length; i++) {
        final col = i % 2;
        final row = i ~/ 2;
        final cx = marginL + 14.0 + col * colW;
        final cy = y - 12.0 - row * 22.0;
        _drawText(buf, metadata[i].$1.toUpperCase(), cx, cy, 'F2', 6.6, _inkMuted);
        _drawText(
          buf,
          _truncate(metadata[i].$2, colW - 8.0, 9.0, bold: true),
          cx,
          cy - 10.0,
          'F2',
          9.0,
          _inkPrimary,
        );
      }
      y = cardBottom - 14.0;
    } else {
      y -= 8.0;
    }
    return y;
  }

  static double _renderContinuationHeader(
    StringBuffer buf,
    String title,
    String docTypeLabel,
  ) {
    _drawRect(buf, 0, pageH - 4, pageW * 0.72, 4, fill: _accent);
    _drawRect(buf, pageW * 0.72, pageH - 4, pageW * 0.28, 4, fill: _accentSec);

    final headerY = pageH - 28;
    _drawEmblem(buf, marginL, headerY - 3, 13);
    final shortTitle = _truncate(title, 300, 9.0, bold: true);
    _drawText(buf, 'mBOARD  |  $shortTitle', marginL + 19, headerY, 'F2', 9.0, _inkSecondary);
    final badge = _sanitize(docTypeLabel).toUpperCase();
    final bw = _measureText(badge, 7.4, bold: true);
    _drawText(buf, badge, pageW - marginR - bw, headerY, 'F2', 7.4, _accent);
    _drawLine(buf, marginL, headerY - 9, pageW - marginR, headerY - 9, _borderColor, 0.6);
    return headerY - 18.0;
  }

  static void _renderSliceVector({
    required StringBuffer buf,
    required List<BoardItem> items,
    required String paperStyle,
    required double exportLeft,
    required double usedWidth,
    required double sliceTopY,
    required double sliceBottomY,
    required double boxX,
    required double boxTopPdfY,
    required double boxW,
    required double boxH,
    required double scale,
    required double marginLeft,
    required double marginRight,
  }) {
    final boxBottom = boxTopPdfY - boxH;
    _drawRoundedRect(
      buf,
      boxX,
      boxBottom,
      boxW,
      boxH,
      4,
      fill: _paperSliceBg,
      stroke: _borderColor,
      lineW: 0.55,
    );

    double wxToPx(double wx) => boxX + (wx - exportLeft) * scale;
    double wyToPy(double wy) => boxTopPdfY - (wy - sliceTopY) * scale;

    buf.writeln('q ${_f(boxX + 0.5)} ${_f(boxBottom + 0.5)} ${_f(boxW - 1.0)} ${_f(boxH - 1.0)} re W n');

    // Faint Print-Friendly Diary Lines / Grid
    if (paperStyle == 'diary') {
      const spacing = 36.0;
      double wy = (sliceTopY / spacing).floor() * spacing;
      buf.writeln('q ${_faintRule.stroke} 0.45 w');
      while (wy <= sliceBottomY + spacing) {
        final py = wyToPy(wy);
        if (py >= boxBottom - 1 && py <= boxTopPdfY + 1) {
          buf.writeln('${_f(boxX)} ${_f(py)} m ${_f(boxX + boxW)} ${_f(py)} l');
        }
        wy += spacing;
      }
      buf.writeln('S Q');
    } else if (paperStyle == 'grid') {
      const step = 32.0;
      buf.writeln('q ${_faintGrid.stroke} 0.40 w');
      double wx = (exportLeft / step).floor() * step;
      while (wx <= exportLeft + usedWidth + step) {
        final px = wxToPx(wx);
        if (px >= boxX - 1 && px <= boxX + boxW + 1) {
          buf.writeln('${_f(px)} ${_f(boxBottom)} m ${_f(px)} ${_f(boxTopPdfY)} l');
        }
        wx += step;
      }
      double wy = (sliceTopY / step).floor() * step;
      while (wy <= sliceBottomY + step) {
        final py = wyToPy(wy);
        if (py >= boxBottom - 1 && py <= boxTopPdfY + 1) {
          buf.writeln('${_f(boxX)} ${_f(py)} m ${_f(boxX + boxW)} ${_f(py)} l');
        }
        wy += step;
      }
      buf.writeln('S Q');
    }

    // Faint vertical left & right red margin rails
    buf.writeln('q ${_faintMargin.stroke} 0.60 w');
    for (final mx in [marginLeft, marginRight]) {
      final px = wxToPx(mx);
      if (px >= boxX + 1 && px <= boxX + boxW - 1) {
        buf.writeln('${_f(px)} ${_f(boxBottom)} m ${_f(px)} ${_f(boxTopPdfY)} l');
      }
    }
    buf.writeln('S Q');

    // Highlighters first, then crisp vector ink / shapes / text
    final ordered = [
      ...items.where((it) => it.type == 'stroke' && it.tool == 'highlighter'),
      ...items.where((it) => !(it.type == 'stroke' && it.tool == 'highlighter')),
    ];

    const pad = 40.0;
    for (final it in ordered) {
      if (it.type == 'stroke') {
        if (it.points.isEmpty) continue;
        double sMinY = double.infinity, sMaxY = double.negativeInfinity;
        for (final pt in it.points) {
          if (pt.dy < sMinY) sMinY = pt.dy;
          if (pt.dy > sMaxY) sMaxY = pt.dy;
        }
        if (sMaxY < sliceTopY - pad || sMinY > sliceBottomY + pad) continue;

        final isHl = it.tool == 'highlighter';
        final baseRgb = _parseHex(it.colorHex);
        final rgb = isHl ? _blendOnPaper(baseRgb, 0.30) : baseRgb;
        final wWorld = isHl ? math.max(14.0, it.width * 5.2) : it.width;
        final lw = math.max(0.55, wWorld * scale);

        buf.writeln('q ${rgb.stroke} ${_f(lw)} w 1 J 1 j');
        final x0 = wxToPx(it.points.first.dx);
        final y0 = wyToPy(it.points.first.dy);
        buf.writeln('${_f(x0)} ${_f(y0)} m');
        if (it.points.length == 1) {
          buf.writeln('${_f(x0 + 0.3)} ${_f(y0)} l');
        } else if (it.points.length == 2) {
          buf.writeln('${_f(wxToPx(it.points[1].dx))} ${_f(wyToPy(it.points[1].dy))} l');
        } else {
          double curX = x0, curY = y0;
          for (int i = 1; i < it.points.length - 1; i++) {
            final cx = wxToPx(it.points[i].dx);
            final cy = wyToPy(it.points[i].dy);
            final nx = (cx + wxToPx(it.points[i + 1].dx)) * 0.5;
            final ny = (cy + wyToPy(it.points[i + 1].dy)) * 0.5;
            final c1x = curX + (2.0 / 3.0) * (cx - curX);
            final c1y = curY + (2.0 / 3.0) * (cy - curY);
            final c2x = nx + (2.0 / 3.0) * (cx - nx);
            final c2y = ny + (2.0 / 3.0) * (cy - ny);
            buf.writeln('${_f(c1x)} ${_f(c1y)} ${_f(c2x)} ${_f(c2y)} ${_f(nx)} ${_f(ny)} c');
            curX = nx;
            curY = ny;
          }
          buf.writeln('${_f(wxToPx(it.points.last.dx))} ${_f(wyToPy(it.points.last.dy))} l');
        }
        buf.writeln('S Q');
      } else if (it.type == 'shape') {
        if (math.max(it.y1, it.y2) < sliceTopY - pad ||
            math.min(it.y1, it.y2) > sliceBottomY + pad) {
          continue;
        }
        final rgb = _parseHex(it.colorHex);
        final lw = math.max(0.65, it.width * scale);
        final x1 = wxToPx(it.x1), y1 = wyToPy(it.y1);
        final x2 = wxToPx(it.x2), y2 = wyToPy(it.y2);
        if (it.shape == 'rect') {
          final rx = math.min(x1, x2), ry = math.min(y1, y2);
          final rw = (x2 - x1).abs(), rh = (y2 - y1).abs();
          _drawRoundedRect(buf, rx, ry, rw, rh, math.min(5.0, math.min(rw, rh) * 0.2), stroke: rgb, lineW: lw);
        } else if (it.shape == 'ellipse') {
          final cx = (x1 + x2) * 0.5, cy = (y1 + y2) * 0.5;
          final rx = (x2 - x1).abs() * 0.5, ry = (y2 - y1).abs() * 0.5;
          final kx = rx * 0.55228475, ky = ry * 0.55228475;
          buf.writeln(
            'q ${rgb.stroke} ${_f(lw)} w '
            '${_f(cx + rx)} ${_f(cy)} m '
            '${_f(cx + rx)} ${_f(cy + ky)} ${_f(cx + kx)} ${_f(cy + ry)} ${_f(cx)} ${_f(cy + ry)} c '
            '${_f(cx - kx)} ${_f(cy + ry)} ${_f(cx - rx)} ${_f(cy + ky)} ${_f(cx - rx)} ${_f(cy)} c '
            '${_f(cx - rx)} ${_f(cy - ky)} ${_f(cx - kx)} ${_f(cy - ry)} ${_f(cx)} ${_f(cy - ry)} c '
            '${_f(cx + kx)} ${_f(cy - ry)} ${_f(cx + rx)} ${_f(cy - ky)} ${_f(cx + rx)} ${_f(cy)} c S Q',
          );
        } else if (it.shape == 'diamond') {
          final cx = (x1 + x2) * 0.5, cy = (y1 + y2) * 0.5;
          buf.writeln(
            'q ${rgb.stroke} ${_f(lw)} w 1 J 1 j '
            '${_f(cx)} ${_f(math.max(y1, y2))} m ${_f(math.max(x1, x2))} ${_f(cy)} l '
            '${_f(cx)} ${_f(math.min(y1, y2))} l ${_f(math.min(x1, x2))} ${_f(cy)} l h S Q',
          );
        } else {
          buf.writeln('q ${rgb.stroke} ${_f(lw)} w 1 J 1 j ${_f(x1)} ${_f(y1)} m ${_f(x2)} ${_f(y2)} l S Q');
          if (it.shape == 'arrow') {
            final ang = math.atan2(y2 - y1, x2 - x1);
            final head = math.max(6.0, lw * 4.2);
            buf.writeln(
              'q ${rgb.stroke} ${_f(lw)} w 1 J '
              '${_f(x2)} ${_f(y2)} m ${_f(x2 - head * math.cos(ang - 0.45))} ${_f(y2 - head * math.sin(ang - 0.45))} l '
              '${_f(x2)} ${_f(y2)} m ${_f(x2 - head * math.cos(ang + 0.45))} ${_f(y2 - head * math.sin(ang + 0.45))} l S Q',
            );
          }
        }
      } else if (it.type == 'text') {
        final lines = it.text.split('\n');
        final estHWorld = math.max(it.sticky ? 70.0 : it.fontSize * 1.4, lines.length * it.fontSize * 1.45 + 24.0);
        if (it.y + estHWorld < sliceTopY - pad || it.y > sliceBottomY + pad) continue;

        final fsPt = (it.fontSize * scale).clamp(6.5, 28.0);
        final tx = wxToPx(it.x);
        final tyTop = wyToPy(it.y);
        if (it.sticky) {
          double maxW = 40.0;
          for (final ln in lines) {
            maxW = math.max(maxW, _measureText(ln, fsPt));
          }
          final estWPt = math.max(64.0, maxW + 16.0);
          final estHPt = math.max(32.0, lines.length * fsPt * 1.38 + 14.0);
          _drawRoundedRect(
            buf,
            tx,
            tyTop - estHPt,
            estWPt,
            estHPt,
            5,
            fill: const _PdfRgb(0.996, 0.953, 0.780),
            stroke: const _PdfRgb(0.851, 0.467, 0.024),
            lineW: 0.65,
          );
          double curY = tyTop - fsPt - 5.0;
          for (final ln in lines) {
            _drawText(buf, ln, tx + 8.0, curY, 'F1', fsPt, _inkPrimary);
            curY -= fsPt * 1.38;
          }
        } else {
          final rgb = _parseHex(it.colorHex);
          double curY = tyTop - fsPt;
          for (final ln in lines) {
            _drawText(buf, ln, tx, curY, 'F1', fsPt, rgb);
            curY -= fsPt * 1.38;
          }
        }
      }
    }

    buf.writeln('Q');
  }

  static void _renderColophon(StringBuffer buf, double topY) {
    const cardH = 84.0;
    final bottom = topY - cardH;
    _drawRoundedRect(buf, marginL, bottom, contentW, cardH, 8, fill: _accentSoft, stroke: _accent, lineW: 0.85);
    _drawRect(buf, marginL, bottom + cardH - 4, contentW * 0.68, 4, fill: _accent);
    _drawRect(buf, marginL + contentW * 0.68, bottom + cardH - 4, contentW * 0.32, 4, fill: _accentSec);

    _drawEmblem(buf, marginL + 14, bottom + cardH - 34, 19);
    _drawText(buf, 'Document generated by mBoard Diary Studio (v$appVersion)', marginL + 40, bottom + cardH - 21, 'F2', 9.4, _inkPrimary);
    _drawText(
      buf,
      'Crafted by mphatic  --  The Teqmaster   |   Zero-Latency Offline Whiteboard & Mobile Slate',
      marginL + 40,
      bottom + cardH - 33,
      'F1',
      8.0,
      _inkSecondary,
    );
    _drawLine(buf, marginL + 14, bottom + 36, marginL + contentW - 14, bottom + 36, _borderColor, 0.6);

    const quote = '"$colophonQuote"';
    final qw = _measureText(quote, 10.2);
    final qx = marginL + math.max(14.0, (contentW - qw) * 0.5);
    _drawText(buf, quote, qx, bottom + 17, 'F3', 10.2, _accent);
  }

  static void _appendFooter(StringBuffer buf, int pageNum, int totalPages) {
    _drawLine(buf, marginL, 44.0, pageW - marginR, 44.0, _borderColor, 0.6);
    _drawCircle(buf, marginL + 3.0, 31.2, 2.2, _accent);
    _drawText(buf, 'mBoard Diary Studio  |  mphatic -- The Teqmaster', marginL + 10.0, 28.2, 'F1', 7.8, _inkMuted);
    final pStr = 'Page $pageNum of $totalPages';
    final pw = _measureText(pStr, 8.2, bold: true);
    _drawText(buf, pStr, pageW - marginR - pw, 28.2, 'F2', 8.2, _inkSecondary);
  }

  static void _drawEmblem(StringBuffer buf, double x, double y, double size) {
    _drawRoundedRect(buf, x, y, size, size, size * 0.24, fill: _accentSec);
    final pad = size * 0.24;
    final sw = math.max(1.3, size * 0.12);
    buf.writeln('q ${_accent.stroke} ${_f(sw)} w 1 J 1 j');
    buf.writeln(
      '${_f(x + pad)} ${_f(y + pad)} m '
      '${_f(x + pad)} ${_f(y + size - pad)} l '
      '${_f(x + size * 0.5)} ${_f(y + size * 0.45)} l '
      '${_f(x + size - pad)} ${_f(y + size - pad)} l '
      '${_f(x + size - pad)} ${_f(y + pad)} l S Q',
    );
  }

  static void _drawRect(StringBuffer buf, double x, double y, double w, double h, {_PdfRgb? fill}) {
    if (fill == null) return;
    buf.writeln('q ${fill.fill} ${_f(x)} ${_f(y)} ${_f(w)} ${_f(h)} re f Q');
  }

  static void _drawRoundedRect(
    StringBuffer buf,
    double x,
    double y,
    double w,
    double h,
    double r, {
    _PdfRgb? fill,
    _PdfRgb? stroke,
    double lineW = 0.8,
  }) {
    final rad = math.min(r, math.min(w * 0.5, h * 0.5));
    final k = rad * 0.55228475;
    buf.writeln('q');
    if (fill != null) buf.writeln(fill.fill);
    if (stroke != null) buf.writeln('${stroke.stroke} ${_f(lineW)} w');
    buf.writeln('${_f(x + rad)} ${_f(y)} m');
    buf.writeln('${_f(x + w - rad)} ${_f(y)} l');
    buf.writeln('${_f(x + w - rad + k)} ${_f(y)} ${_f(x + w)} ${_f(y + rad - k)} ${_f(x + w)} ${_f(y + rad)} c');
    buf.writeln('${_f(x + w)} ${_f(y + h - rad)} l');
    buf.writeln('${_f(x + w)} ${_f(y + h - rad + k)} ${_f(x + w - rad + k)} ${_f(y + h)} ${_f(x + w - rad)} ${_f(y + h)} c');
    buf.writeln('${_f(x + rad)} ${_f(y + h)} l');
    buf.writeln('${_f(x + rad - k)} ${_f(y + h)} ${_f(x)} ${_f(y + h - rad + k)} ${_f(x)} ${_f(y + h - rad)} c');
    buf.writeln('${_f(x)} ${_f(y + rad)} l');
    buf.writeln('${_f(x)} ${_f(y + rad - k)} ${_f(x + rad - k)} ${_f(y)} ${_f(x + rad)} ${_f(y)} c h');
    if (fill != null && stroke != null) {
      buf.writeln('B');
    } else if (fill != null) {
      buf.writeln('f');
    } else if (stroke != null) {
      buf.writeln('S');
    }
    buf.writeln('Q');
  }

  static void _drawLine(StringBuffer buf, double x1, double y1, double x2, double y2, _PdfRgb color, double width) {
    buf.writeln('q ${color.stroke} ${_f(width)} w ${_f(x1)} ${_f(y1)} m ${_f(x2)} ${_f(y2)} l S Q');
  }

  static void _drawCircle(StringBuffer buf, double cx, double cy, double r, _PdfRgb fill) {
    final k = r * 0.55228475;
    buf.writeln(
      'q ${fill.fill} '
      '${_f(cx + r)} ${_f(cy)} m '
      '${_f(cx + r)} ${_f(cy + k)} ${_f(cx + k)} ${_f(cy + r)} ${_f(cx)} ${_f(cy + r)} c '
      '${_f(cx - k)} ${_f(cy + r)} ${_f(cx - r)} ${_f(cy + k)} ${_f(cx - r)} ${_f(cy)} c '
      '${_f(cx - r)} ${_f(cy - k)} ${_f(cx - k)} ${_f(cy - r)} ${_f(cx)} ${_f(cy - r)} c '
      '${_f(cx + k)} ${_f(cy - r)} ${_f(cx + r)} ${_f(cy - k)} ${_f(cx + r)} ${_f(cy)} c f Q',
    );
  }

  static void _drawText(StringBuffer buf, String text, double x, double y, String font, double size, _PdfRgb color) {
    final esc = _escape(text);
    buf.writeln('BT ${color.fill} /$font ${_f(size)} Tf 1 0 0 1 ${_f(x)} ${_f(y)} Tm ($esc) Tj ET');
  }

  static Uint8List _assemblePdf(List<StringBuffer> pages) {
    final n = pages.length;
    final totalObjs = 6 + n * 2;
    final pageObjIds = List.generate(n, (i) => 8 + i * 2);
    final offsets = List<int>.filled(totalObjs + 1, 0);
    final out = BytesBuilder(copy: false);

    void writeAscii(String s) => out.add(latin1.encode(s));
    void writeObj(int id, String body) {
      offsets[id] = out.length;
      writeAscii('$id 0 obj\n$body\nendobj\n');
    }

    writeAscii('%PDF-1.4\n%\xE2\xE3\xCF\xD3\n');
    writeObj(1, '<< /Type /Catalog /Pages 2 0 R >>');
    writeObj(2, '<< /Type /Pages /Kids [${pageObjIds.map((id) => '$id 0 R').join(' ')}] /Count $n >>');
    writeObj(3, '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>');
    writeObj(4, '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>');
    writeObj(5, '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Oblique /Encoding /WinAnsiEncoding >>');
    writeObj(6, '<< /Type /Font /Subtype /Type1 /BaseFont /Courier /Encoding /WinAnsiEncoding >>');

    for (int i = 0; i < n; i++) {
      final cid = 7 + i * 2;
      final pid = 8 + i * 2;
      final rawBytes = latin1.encode(pages[i].toString());
      final compBytes = zlib.encode(rawBytes);
      offsets[cid] = out.length;
      writeAscii('$cid 0 obj\n<< /Filter /FlateDecode /Length ${compBytes.length} >>\nstream\n');
      out.add(compBytes);
      writeAscii('\nendstream\nendobj\n');

      writeObj(
        pid,
        '<< /Type /Page /Parent 2 0 R '
        '/MediaBox [0 0 ${pageW.toStringAsFixed(2)} ${pageH.toStringAsFixed(2)}] '
        '/Resources << /Font << /F1 3 0 R /F2 4 0 R /F3 5 0 R /F4 6 0 R >> >> '
        '/Contents $cid 0 R >>',
      );
    }

    final xrefOff = out.length;
    writeAscii('xref\n0 ${totalObjs + 1}\n');
    writeAscii('0000000000 65535 f \n');
    for (int id = 1; id <= totalObjs; id++) {
      writeAscii('${offsets[id].toString().padLeft(10, '0')} 00000 n \n');
    }
    writeAscii('trailer\n<< /Size ${totalObjs + 1} /Root 1 0 R >>\nstartxref\n$xrefOff\n%%EOF\n');
    return out.takeBytes();
  }
}
