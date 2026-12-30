import 'dart:ui';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import '../models/lamp_record.dart';
import 'id_utils.dart';
import 'local_db.dart';

class OcrCalibrationProgress {
  final int currentPlanIndex;
  final int totalPlans;
  final String currentPlanName;
  final int currentTile;
  final int totalTiles;
  final String logLine;

  const OcrCalibrationProgress({
    required this.currentPlanIndex,
    required this.totalPlans,
    required this.currentPlanName,
    required this.currentTile,
    required this.totalTiles,
    required this.logLine,
  });

  double get fraction => totalTiles > 0 ? (currentTile / totalTiles).clamp(0.0, 1.0) : 0.0;
}

class OcrCalibrationSummary {
  final int totalPinsCreated;
  final int plansProcessed;
  final Map<String, List<LampPin>> pinsByPdf;

  const OcrCalibrationSummary({
    required this.totalPinsCreated,
    required this.plansProcessed,
    required this.pinsByPdf,
  });
}

class RedOcrCalibratorService {
  RedOcrCalibratorService._();

  static Uint8List _buildRedMaskPngInIsolate(_IsolateTilePayload payload) {
  final raw = img.Image.fromBytes(
   width: payload.width,
   height: payload.height,
   bytes: payload.rgbaBytes.buffer,
   numChannels: 4,
   order: img.ChannelOrder.bgra,
 );


    final out = img.Image(width: payload.width, height: payload.height, numChannels: 3);
    img.fill(out, color: img.ColorRgb8(255, 255, 255));

    for (int y = 0; y < raw.height; y++) {
      for (int x = 0; x < raw.width; x++) {
        final px = raw.getPixel(x, y);
        final r = px.r.toInt();
        final g = px.g.toInt();
        final b = px.b.toInt();
        final a = px.a.toInt();
        if (a < 80) continue;

        final bool isRed = r >= 120 && (r - g) >= 28 && (r - b) >= 28;
        if (isRed) {
          out.setPixelRgb(x, y, 15, 15, 15);
        }
      }
    }

    final finalImg = payload.rotateClockwise90 ? img.copyRotate(out, angle: 90) : out;
    return Uint8List.fromList(img.encodePng(finalImg, level: 1));
  }

  static String? matchOcrTextToLampId(
    String rawText, {
    required Map<String, String> normToCanonical,
    required RegExp maskRegex,
    required String lampMask,
  }) {
    final cleaned = rawText.replaceAll(RegExp(r'\s+'), '').toUpperCase();
    if (cleaned.length < 6) return null;

    String fixOcrDigits(String s) {
      return s
          .replaceAll('O', '0')
          .replaceAll('Q', '0')
          .replaceAll('I', '1')
          .replaceAll('L', '1')
          .replaceAll('Z', '2')
          .replaceAll('S', '5')
          .replaceAll('G', '6')
          .replaceAll('B', '8');
    }

    final variants = <String>{
      IdUtils.normalizeRaw(cleaned),
      IdUtils.normalizeRaw(fixOcrDigits(cleaned)),
    };

    for (final v in variants) {
      if (v.isEmpty) continue;
      if (normToCanonical.containsKey(v)) {
        return normToCanonical[v];
      }
      for (final entry in normToCanonical.entries) {
        if (entry.key.length >= 8 && v.contains(entry.key) && v.length <= entry.key.length + 4) {
          return entry.value;
        }
      }
    }

    final m = maskRegex.firstMatch(cleaned) ?? maskRegex.firstMatch(fixOcrDigits(cleaned));
    if (m != null) {
      final rawM = m.group(0)!;
      final normM = IdUtils.normalizeRaw(rawM);
      if (normToCanonical.containsKey(normM)) {
        return normToCanonical[normM];
      }
      if (RegExp(r'[0-9]').allMatches(normM).length >= 5) {
        return IdUtils.formatWithMask(rawM, mask: lampMask);
      }
    }
    return null;
  }

     static int _charDiffCount(String a, String b) {
    if (a.length != b.length) return 99;
    int diff = 0;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) diff++;
    }
    return diff;
  }

  static String _normalizeForFuzzy(String raw) {
    return IdUtils.normalizeRaw(raw)
        .toUpperCase()
        .replaceAll('O', '0')
        .replaceAll('Q', '0')
        .replaceAll('I', '1')
        .replaceAll('L', '1')
        .replaceAll('Z', '2')
        .replaceAll('S', '5')
        .replaceAll('G', '6')
        .replaceAll('B', '8');
  }

    /// Tryb CELOWNIKA: używa dokładnych numerów z istniejących pinów wektorowych (oraz brakujących z bazy)
  /// i przesuwa ich ramki dokładnie na czerwone napisy wykryte przez OCR + (offsetX, offsetY).
  static Future<OcrCalibrationSummary> calibratePlans({
    required List<({String pdfName, String filePath})> plans,
    required List<String> knownIds,
    required String lampMask,
    required void Function(OcrCalibrationProgress progress) onProgress,
    bool Function()? isCancelled,
    double offsetX = 0.0,
    double offsetY = 0.0,
  }) async {

    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    final tempDir = await getTemporaryDirectory();
    final tileFile = File(p.join(tempDir.path, 'ocr_tile_scratch.png'));

    final allExistingPins = await LocalDb.instance.getAllPins();
    final Set<String> alreadyIndexedNormIds = {
      for (final pin in allExistingPins)
        if (IdUtils.normalizeRaw(pin.rawId).isNotEmpty) IdUtils.normalizeRaw(pin.rawId).toLowerCase(),
    };

    // Zliczamy ile razy dany numer występuje w bazie (arkuszu) vs na planach PDF,
    // aby dopuszczać również brakujące drugie wystąpienia prawdziwych duplikatów (np. klatka K-1).
    final Map<String, int> dbCountByNorm = {};
    final Map<String, String> canonicalByFuzzy = {};
    for (final k in knownIds) {
      final normLower = IdUtils.normalizeRaw(k).toLowerCase();
      if (normLower.length >= 8) {
        dbCountByNorm[normLower] = (dbCountByNorm[normLower] ?? 0) + 1;
        canonicalByFuzzy[_normalizeForFuzzy(k)] = k.trim().toUpperCase();
      }
    }
    // Słownik wszystkich numerów z bazy (100% zgodna końcówka), aby uzupełnić również drugi rzut na innym planie
    final Map<String, String> missingFromDbFuzzyToCanonical = Map<String, String>.from(canonicalByFuzzy);
    int totalCalibratedOrAdded = 0;
    int processedPlans = 0;
    final Map<String, List<LampPin>> resultByPdf = {};
    try {
      for (int pIdx = 0; pIdx < plans.length; pIdx++) {
        if (isCancelled?.call() == true) break;
        final plan = plans[pIdx];
        final pdfName = p.basename(plan.pdfName);
        final existingAutoPins = (await LocalDb.instance.getAllPins())
    .where((pin) => pin.pdfName == pdfName && !pin.isManualPin)
    .toList();

        final List<LampPin> workingPins = List<LampPin>.from(existingAutoPins);
        final Set<int> calibratedPinIndices = {};

        onProgress(
          OcrCalibrationProgress(
            currentPlanIndex: pIdx + 1,
            totalPlans: plans.length,
            currentPlanName: pdfName,
            currentTile: 0,
            totalTiles: 1,
            logLine: 'Celownik OCR: $pdfName (pinów bazowych: ${workingPins.length})…',
          ),
        );

        final doc = await PdfDocument.openFile(plan.filePath);

        try {
          for (int pageIdx = 0; pageIdx < doc.pages.length; pageIdx++) {
            if (isCancelled?.call() == true) break;
            final page = doc.pages[pageIdx];
            final double pW = page.width;
            final double pH = page.height;

            const double tilePdfSpan = 450.0;
            const double overlapPdf = 130.0;
            final int cols = max(1, (pW / (tilePdfSpan - overlapPdf)).ceil());
            final int rows = max(1, (pH / (tilePdfSpan - overlapPdf)).ceil());
            final int totalTiles = cols * rows;
            int doneTiles = 0;

            for (int r = 0; r < rows; r++) {
              for (int c = 0; c < cols; c++) {
                if (isCancelled?.call() == true) break;
                doneTiles++;

                final double leftPt = (c * (tilePdfSpan - overlapPdf)).clamp(0.0, pW);
                final double topPt = (r * (tilePdfSpan - overlapPdf)).clamp(0.0, pH);
                final double rightPt = min(pW, leftPt + tilePdfSpan);
                final double bottomPt = min(pH, topPt + tilePdfSpan);
                final double cropW = rightPt - leftPt;
                final double cropH = bottomPt - topPt;
                if (cropW <= 10 || cropH <= 10) continue;

                const double renderScale = 3.2;
                final int outW = max(1, (cropW * renderScale).round());
                final int outH = max(1, (cropH * renderScale).round());

                final pdfImage = await page.render(
                  x: (leftPt * renderScale).round(),
                  y: (topPt * renderScale).round(),
                  width: outW,
                  height: outH,
                  fullWidth: pW * renderScale,
                  fullHeight: pH * renderScale,
                  backgroundColor: const Color(0xFFFFFFFF),
                );

                if (pdfImage == null) continue;
                final Uint8List rgbaCopy = Uint8List.fromList(pdfImage.pixels);
                pdfImage.dispose();

                int hitsInTile = 0;
                String sampleRaw = '';

                for (final rotate90 in [false, true]) {
                  final pngBytes = await compute(
                    _buildRedMaskPngInIsolate,
                    _IsolateTilePayload(
                      width: outW,
                      height: outH,
                      rgbaBytes: rgbaCopy,
                      rotateClockwise90: rotate90,
                    ),
                  );
                  await tileFile.writeAsBytes(pngBytes, flush: true);

                  final inputImage = InputImage.fromFilePath(tileFile.path);
                  final recognized = await recognizer.processImage(inputImage);

                  if (sampleRaw.isEmpty) {
                    sampleRaw = recognized.blocks
                        .expand((b) => b.lines)
                        .map((l) => l.text.trim())
                        .where((t) => t.length >= 4)
                        .take(2)
                        .join(' | ');
                  }

                  for (final block in recognized.blocks) {
                    for (final line in block.lines) {
                      final fuzzyOcr = _normalizeForFuzzy(line.text);
                      if (fuzzyOcr.length < 5) continue;

                      final rect = line.boundingBox;
                      double origPxX0, origPxY0, origPxX1, origPxY1;
                      if (!rotate90) {
                        origPxX0 = rect.left;
                        origPxY0 = rect.top;
                        origPxX1 = rect.right;
                        origPxY1 = rect.bottom;
                      } else {
                        origPxX0 = rect.top;
                        origPxY0 = outH - rect.right;
                        origPxX1 = rect.bottom;
                        origPxY1 = outH - rect.left;
                      }

                      final double x0 = leftPt + (min(origPxX0, origPxX1) / renderScale) + offsetX;
                      final double y0 = topPt + (min(origPxY0, origPxY1) / renderScale) + offsetY;
                      final double x1 = leftPt + (max(origPxX0, origPxX1) / renderScale) + offsetX;
                      final double y1 = topPt + (max(origPxY0, origPxY1) / renderScale) + offsetY;
                      final double ocrCx = (x0 + x1) / 2.0;
                      final double ocrCy = (y0 + y1) / 2.0;

                      // 1. Szukamy najbliższego istniejącego pinu wektorowego w promieniu 140 pt
                      int bestIdx = -1;
                      double bestScore = double.infinity;
                      for (int i = 0; i < workingPins.length; i++) {
                        if (calibratedPinIndices.contains(i)) continue;
                        final wp = workingPins[i];
                        if (wp.pageIndex != pageIdx) continue;
                        final dist = sqrt(pow(wp.centerX - ocrCx, 2) + pow(wp.centerY - ocrCy, 2));
                        if (dist > 85.0) continue;

                        final fuzzyPin = _normalizeForFuzzy(wp.rawId);
                        final bool exactOrContains =
                            fuzzyPin == fuzzyOcr || fuzzyPin.contains(fuzzyOcr) || fuzzyOcr.contains(fuzzyPin);
                        final int diff = _charDiffCount(fuzzyPin, fuzzyOcr);
                        if (!exactOrContains && diff > 1) continue;

                        final double score = dist + (exactOrContains ? 0.0 : diff * 25.0);
                        if (score < bestScore) {
                          bestScore = score;
                          bestIdx = i;
                        }
                      }

                      if (bestIdx != -1) {
                        final oldPin = workingPins[bestIdx];
                        workingPins[bestIdx] = LampPin(
                          pdfName: oldPin.pdfName,
                          pageIndex: oldPin.pageIndex,
                          rawId: oldPin.rawId, // zachowujemy bezbłędny numer z wektora!
                          currentId: oldPin.currentId,
                          detectedModel: oldPin.detectedModel,
                          x0: x0 - 2.0,
                          y0: y0 - 2.0,
                          x1: x1 + 2.0,
                          y1: y1 + 2.0,
                          pageWidth: pW,
                          pageHeight: pH,
                          isManualPin: false,
                        );
                        calibratedPinIndices.add(bestIdx);
                        hitsInTile++;
                        continue;
                      }

                      // 2. Jeśli brak w pinach wektorowych — sprawdzamy brakujące numery z bazy (np. 00-15-1ec2-0011)
                      if (fuzzyOcr.length >= 10) {
                        final bool hasAnyNearbyPin = workingPins.any((p) =>
                            p.pageIndex == pageIdx &&
                            sqrt(pow(p.centerX - ocrCx, 2) + pow(p.centerY - ocrCy, 2)) <= 45.0);
                        if (!hasAnyNearbyPin) {
                          String? matchedMissingCanonical;
                          int bestDiff = 1;
                          for (final entry in missingFromDbFuzzyToCanonical.entries) {
                            if (entry.key.length != fuzzyOcr.length) continue;
                            final diff = _charDiffCount(entry.key, fuzzyOcr);
                            if (diff < bestDiff) {
                              bestDiff = diff;
                              matchedMissingCanonical = entry.value;
                            }
                          }
                          if (matchedMissingCanonical != null) {
                            final normMatched = IdUtils.normalizeRaw(matchedMissingCanonical).toLowerCase();
                            // Prawdziwy duplikat (np. klatka K-1) stoi w innym miejscu (> 120 pt) i ma wolny limit w bazie
                            final currentCount = workingPins
                                .where((p) => IdUtils.normalizeRaw(p.rawId).toLowerCase() == normMatched)
                                .length;
                            final allowedCount = max(1, dbCountByNorm[normMatched] ?? 1);
                            final tooCloseToSameId = workingPins.any((p) =>
                                p.pageIndex == pageIdx &&
                                IdUtils.normalizeRaw(p.rawId).toLowerCase() == normMatched &&
                                sqrt(pow(p.centerX - ocrCx, 2) + pow(p.centerY - ocrCy, 2)) <= 120.0);
                            if (currentCount < allowedCount && !tooCloseToSameId) {
                              workingPins.add(
                                LampPin(
                                  pdfName: pdfName,
                                  pageIndex: pageIdx,
                                  rawId: matchedMissingCanonical,
                                  currentId: '',
                                  x0: x0 - 2.0,
                                  y0: y0 - 2.0,
                                  x1: x1 + 2.0,
                                  y1: y1 + 2.0,
                                  pageWidth: pW,
                                  pageHeight: pH,
                                  isManualPin: false,
                                ),
                              );
                              calibratedPinIndices.add(workingPins.length - 1);
                              hitsInTile++;
                            }
                          }
                        }
                      }
}
}
}
onProgress(
OcrCalibrationProgress(
currentPlanIndex: pIdx + 1,
totalPlans: plans.length,
currentPlanName: pdfName,
currentTile: doneTiles,
totalTiles: totalTiles,
logLine:
'[$pdfName] Kafelek $doneTiles/$totalTiles: skalibrowano +$hitsInTile (łącznie: ${calibratedPinIndices.length}/${workingPins.length})${sampleRaw.isNotEmpty ? " [OCR: $sampleRaw]" : ""}',
),
);
}
}
}
} finally {
await doc.dispose();
}
if (isCancelled?.call() != true) {
await LocalDb.instance.replacePinsForPdf(pdfName, workingPins);
resultByPdf[pdfName] = workingPins;
totalCalibratedOrAdded += calibratedPinIndices.length;
processedPlans++;
}
}
} finally {
await recognizer.close();
if (tileFile.existsSync()) {
try {
await tileFile.delete();
} catch (_) {}
}
}
return OcrCalibrationSummary(
totalPinsCreated: totalCalibratedOrAdded,
plansProcessed: processedPlans,
pinsByPdf: resultByPdf,
);
}
}

class _IsolateTilePayload {
  final int width;
  final int height;
  final Uint8List rgbaBytes;
  final bool rotateClockwise90;

  const _IsolateTilePayload({
    required this.width,
    required this.height,
    required this.rgbaBytes,
    required this.rotateClockwise90,
  });
}
