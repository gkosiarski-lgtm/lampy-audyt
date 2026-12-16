import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import '../models/lamp_record.dart';
import 'id_utils.dart';
import 'awex_model_catalog.dart';
import 'local_db.dart';

typedef PinRawMap = Map<String, dynamic>;

class _ModelToken {
  final String model;
  final double cx;
  final double cy;

  _ModelToken({
    required this.model,
    required this.cx,
    required this.cy,
  });
}

class PdfIndexerService {
  static const double defaultOffsetX = 7.0;
  static const double defaultOffsetY = -13.0;

  static double _median(List<double> values) {
    if (values.isEmpty) return 0.0;
    final sorted = List<double>.from(values)..sort();
    final mid = sorted.length ~/ 2;
    if (sorted.length.isOdd) return sorted[mid];
    return (sorted[mid - 1] + sorted[mid]) / 2.0;
  }

  static String? _extractModelLabel(String text) {
    return AwexModelCatalog.extractPlanModelCode(text);
  }

  static List<PinRawMap> _extractPinsInBackground({
    required String filePath,
    required String pdfName,
    required double offsetX,
    required double offsetY,
    required String lampMask,
    required List<String> knownIds,
  }) {
    final bytes = File(filePath).readAsBytesSync();
    final PdfDocument document = PdfDocument(inputBytes: bytes);
    final PdfTextExtractor extractor = PdfTextExtractor(document);

    final List<PinRawMap> rawPins = [];
    final maskRegex = IdUtils.buildMaskRegExp(lampMask);
    final Set<String> knownNormSet = {
      for (final k in knownIds)
        if (IdUtils.normalizeRaw(k).isNotEmpty) IdUtils.normalizeRaw(k),
    };
    final Map<String, String> normToCanonical = {
      for (final k in knownIds)
        if (IdUtils.normalizeRaw(k).isNotEmpty) IdUtils.normalizeRaw(k): k.trim().toUpperCase(),
    };

    for (int pageIdx = 0; pageIdx < document.pages.count; pageIdx++) {
      final page = document.pages[pageIdx];
      final double pageW = page.size.width;
      final double pageH = page.size.height;

      final List<TextLine> lines =
          extractor.extractTextLines(startPageIndex: pageIdx, endPageIndex: pageIdx);

      final List<double> candidateHeights = [];
      final List<double> candidateWidths = [];
      final List<_ModelToken> modelTokens = [];

      for (final line in lines) {
        for (final word in line.wordCollection) {
          final rawTxt = word.text.trim();
          if (rawTxt.isEmpty) continue;
          final wRaw = (word.bounds.right - word.bounds.left).abs();
          final hRaw = (word.bounds.bottom - word.bounds.top).abs();
          if (wRaw <= 0 || hRaw <= 0) continue;

          final modelTag = _extractModelLabel(rawTxt);
          if (modelTag != null && hRaw <= 28.0 && wRaw <= 60.0) {
            modelTokens.add(
              _ModelToken(
                model: modelTag,
                cx: (word.bounds.left + word.bounds.right) / 2.0,
                cy: (word.bounds.top + word.bounds.bottom) / 2.0,
              ),
            );
          }

          final normWord = IdUtils.normalizeRaw(rawTxt);
          final isKnown = knownNormSet.contains(normWord) ||
              normToCanonical.keys.any((k) => k.length >= 6 && normWord.contains(k));
          final hasMask = maskRegex.hasMatch(rawTxt);
          if (isKnown || hasMask) {
            if (hRaw <= 22.0 && wRaw <= 120.0) {
              candidateHeights.add(hRaw);
              candidateWidths.add(wRaw);
            }
          }
        }
      }

      final double medianH = _median(candidateHeights);
      final double medianW = _median(candidateWidths);
      final double maxAllowedH = medianH > 0 ? (medianH * 2.1).clamp(10.0, 22.0) : 16.0;
      final double maxAllowedW = medianW > 0 ? (medianW * 2.4).clamp(55.0, 125.0) : 115.0;

      final Set<String> doneLocs = {};

      for (final line in lines) {
        String? lineModel;
        for (final w in line.wordCollection) {
          final tag = _extractModelLabel(w.text);
          if (tag != null) {
            lineModel = tag;
            break;
          }
        }

        for (final word in line.wordCollection) {
          final rawTxt = word.text.trim();
          if (rawTxt.isEmpty) continue;

          final double wBoxRaw = (word.bounds.right - word.bounds.left).abs();
          final double hBoxRaw = (word.bounds.bottom - word.bounds.top).abs();
          if (wBoxRaw == 0 || hBoxRaw == 0) continue;

          final normWord = IdUtils.normalizeRaw(rawTxt);
          String? matchedCanonical;
          bool isExplicitlyKnown = false;

          if (knownNormSet.contains(normWord)) {
            matchedCanonical = normToCanonical[normWord] ?? rawTxt.toUpperCase();
            isExplicitlyKnown = true;
          } else {
            for (final entry in normToCanonical.entries) {
              if (entry.key.length >= 6 && normWord.contains(entry.key)) {
                matchedCanonical = entry.value;
                isExplicitlyKnown = true;
                break;
              }
            }
          }

          if (matchedCanonical == null) {
            if (rawTxt.toUpperCase().contains('HUB')) continue;
            final match = maskRegex.firstMatch(rawTxt);
            if (match == null) continue;
            matchedCanonical = IdUtils.formatWithMask(match.group(0)!, mask: lampMask);
          }

          if (!isExplicitlyKnown) {
            if (hBoxRaw > maxAllowedH || wBoxRaw > maxAllowedW) continue;
          } else {
            if (hBoxRaw > 36.0 || wBoxRaw > 160.0) continue;
          }

          final double rawCx = (word.bounds.left + word.bounds.right) / 2.0;
          final double rawCy = (word.bounds.top + word.bounds.bottom) / 2.0;

          String resolvedModel = _extractModelLabel(rawTxt) ?? lineModel ?? '';
          if (resolvedModel.isEmpty && modelTokens.isNotEmpty) {
            double bestScore = 75.0;
            for (final tok in modelTokens) {
              final dx = (tok.cx - rawCx).abs();
              final dy = tok.cy - rawCy; // ujemne = nad tekstem oprawy (np. Q1 nad 00-15-...)
              // Preferuj etykiety bezpośrednio nad lub blisko w poziomie nad etykietą oprawy
              final double weightedDist = (dy <= 8.0 && dy >= -65.0 && dx <= 45.0)
                  ? sqrt(pow(dx * 0.6, 2) + pow(dy * 0.5, 2))
                  : sqrt(pow(dx, 2) + pow(dy, 2));
              if (weightedDist < bestScore) {
                bestScore = weightedDist;
                resolvedModel = tok.model;
              }
            }
          }

          final double x0 = word.bounds.left + offsetX;
          final double y0 = word.bounds.top + offsetY;
          final double x1 = word.bounds.right + offsetX;
          final double y1 = word.bounds.bottom + offsetY;

          final double wBox = (x1 - x0).abs();
          final double hBox = (y1 - y0).abs();
          if (wBox == 0 || hBox == 0 || wBox > 160 || hBox > 40) continue;

          final String locKey =
              '${(x0 / 2.0).round()}_${(y0 / 2.0).round()}_${matchedCanonical.toLowerCase()}';
          if (doneLocs.contains(locKey)) continue;
          doneLocs.add(locKey);

          final bool isVertical = hBox > (wBox * 1.2);
          final double boxX0 = isVertical ? (x0 - 2.0) : (x0 - 3.0);
          final double boxY0 = isVertical ? (y0 - 3.0) : (y0 - 2.0);
          final double boxX1 = isVertical ? (x1 + 2.0) : (x1 + 3.0);
          final double boxY1 = isVertical ? (y1 + 3.0) : (y1 + 2.0);

          rawPins.add({
            'pdf_name': pdfName,
            'page_index': pageIdx,
            'raw_id': matchedCanonical,
            'current_id': '',
            'detected_model': resolvedModel,
            'x0': boxX0,
            'y0': boxY0,
            'x1': boxX1,
            'y1': boxY1,
            'page_width': pageW,
            'page_height': pageH,
            'is_manual_pin': 0,
          });
        }
      }
    }

    document.dispose();
    return rawPins;
  }

  static Future<int> indexPdfFile(
    String filePath,
    String pdfName, {
    double offsetX = defaultOffsetX,
    double offsetY = defaultOffsetY,
    String lampMask = IdUtils.defaultLampMask,
    List<String> knownIds = const [],
  }) async {
    final rawMaps = await Isolate.run(
      () => _extractPinsInBackground(
        filePath: filePath,
        pdfName: pdfName,
        offsetX: offsetX,
        offsetY: offsetY,
        lampMask: lampMask,
        knownIds: knownIds,
      ),
    );
    final extractedPins = rawMaps.map((m) => LampPin.fromMap(m)).toList();
    await LocalDb.instance.replacePinsForPdf(pdfName, extractedPins);
    return extractedPins.length;
  }
}
