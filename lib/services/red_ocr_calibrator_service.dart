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

  static Future<OcrCalibrationSummary> calibratePlans({
    required List<({String pdfName, String filePath})> plans,
    required List<String> knownIds,
    required String lampMask,
    required void Function(OcrCalibrationProgress progress) onProgress,
    bool Function()? isCancelled,
  }) async {
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    final tempDir = await getTemporaryDirectory();
    final tileFile = File(p.join(tempDir.path, 'ocr_tile_scratch.png'));

    final maskRegex = IdUtils.buildMaskRegExp(lampMask);
    final Map<String, String> normToCanonical = {
      for (final k in knownIds)
        if (IdUtils.normalizeRaw(k).isNotEmpty) IdUtils.normalizeRaw(k): k.trim().toUpperCase(),
    };

    int totalCreated = 0;
    int processedPlans = 0;
    final Map<String, List<LampPin>> resultByPdf = {};

    try {
      for (int pIdx = 0; pIdx < plans.length; pIdx++) {
        if (isCancelled?.call() == true) break;
        final plan = plans[pIdx];
        final pdfName = p.basename(plan.pdfName);

        onProgress(
          OcrCalibrationProgress(
            currentPlanIndex: pIdx + 1,
            totalPlans: plans.length,
            currentPlanName: pdfName,
            currentTile: 0,
            totalTiles: 1,
            logLine: 'Otwieranie planu: $pdfName…',
          ),
        );

        final doc = await PdfDocument.openFile(plan.filePath);
        final List<LampPin> planPins = [];

        try {
          for (int pageIdx = 0; pageIdx < doc.pages.length; pageIdx++) {
            if (isCancelled?.call() == true) break;
            final page = doc.pages[pageIdx];
            final double pW = page.width;
            final double pH = page.height;

            const double tilePdfSpan = 450.0;
            const double overlapPdf = 75.0;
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
                  sampleRaw = recognized.blocks
                   .expand((b) => b.lines)
                   .map((l) => l.text.trim())
                   .where((t) => t.length >= 4)
                   .take(2)
                   .join(' | ');
                  for (final block in recognized.blocks) {
                    for (final line in block.lines) {
                      final matchedId = matchOcrTextToLampId(
                        line.text,
                        normToCanonical: normToCanonical,
                        maskRegex: maskRegex,
                        lampMask: lampMask,
                      );
                      if (matchedId == null) continue;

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

                      final double x0 = leftPt + (min(origPxX0, origPxX1) / renderScale);
                      final double y0 = topPt + (min(origPxY0, origPxY1) / renderScale);
                      final double x1 = leftPt + (max(origPxX0, origPxX1) / renderScale);
                      final double y1 = topPt + (max(origPxY0, origPxY1) / renderScale);
                      final double cx = (x0 + x1) / 2.0;
                      final double cy = (y0 + y1) / 2.0;

                      final normMatched = IdUtils.normalizeRaw(matchedId).toLowerCase();
                      final bool alreadyOnPage = planPins.any((existing) =>
                          existing.pageIndex == pageIdx &&

IdUtils.normalizeRaw(existing.rawId).toLowerCase() == normMatched &&
sqrt(pow(existing.centerX - cx, 2) + pow(existing.centerY - cy, 2)) <= 45.0);
if (alreadyOnPage) continue;
planPins.add(
LampPin(
pdfName: pdfName,
pageIndex: pageIdx,
rawId: matchedId,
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
hitsInTile++;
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
    '[$pdfName] Kafelek $doneTiles/$totalTiles: +$hitsInTile czerwonych opraw (razem na planie: ${planPins.length})${sampleRaw.isNotEmpty ? " [OCR: $sampleRaw]" : ""}',

),
);
}
}
}
} finally {
await doc.dispose();
}
if (isCancelled?.call() != true) {
await LocalDb.instance.replacePinsForPdf(pdfName, planPins);
resultByPdf[pdfName] = planPins;
totalCreated += planPins.length;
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
totalPinsCreated: totalCreated,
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
