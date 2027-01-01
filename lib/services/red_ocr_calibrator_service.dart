import 'google_sync_service.dart';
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
import 'pdf_indexer_service.dart';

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

  static String? matchOcrTextToLampId(
    String rawText, {
    required Map<String, String> normToCanonical,
    required RegExp maskRegex,
    required String lampMask,
  }) {
    final fuzzy = _normalizeForFuzzy(rawText);
    if (fuzzy.length < 8) return null;
    for (final entry in normToCanonical.entries) {
      final fKey = _normalizeForFuzzy(entry.key);
      if (fKey == fuzzy) return entry.value;
    }
    return null;
  }

  /// Tryb CELOWNIKA:
  /// 1) Startuje zawsze ze świeżego indeksowania wektorowego PDF (zachowuje 100% opraw, w tym na klatkach schodowych).
  /// 2) Gdy OCR znajdzie czerwony napis w promieniu 45 pt od pinu wektorowego o zgodnej końcówce -> precyzyjnie centruje ramkę na czerwonym napisie.
  /// 3) Gdy OCR nie odczyta napisu (np. przeciętego linią schodów) -> pin wektorowy zostaje nietknięty na swoim miejscu!
  /// 4) Uzupełnia brakujące w wektorze oprawy z bazy (np. 00-15-1ec2-0011).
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
    final docsDir = await getApplicationDocumentsDirectory();
    final tileFile = File(p.join(tempDir.path, 'ocr_tile_scratch.png'));
    final diagLogFile = File(p.join(docsDir.path, 'audyt_diagnostyka.log'));
    final StringBuffer fullLogBuffer = StringBuffer();

    void emitLog(
      int planIdx,
      int totalPlans,
      String planName,
      int curTile,
      int totTiles,
      String msg,
    ) {
      fullLogBuffer.writeln(msg);
      onProgress(
        OcrCalibrationProgress(
          currentPlanIndex: planIdx,
          totalPlans: totalPlans,
          currentPlanName: planName,
          currentTile: curTile,
          totalTiles: totTiles,
          logLine: msg,
        ),
      );
    }

    emitLog(0, plans.length, '', 0, 1, '=== START DIAGNOSTYKI I KALIBRACJI OCR (${DateTime.now().toIso8601String()}) ===');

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
        final List<LampPin> workingPins;
        if (existingAutoPins.isNotEmpty) {
          emitLog(pIdx + 1, plans.length, pdfName, 0, 1,
              'Krok 1/2: Pomijam ponowną indeksację planu $pdfName (w bazie: ${existingAutoPins.length} pinów)…');
          workingPins = existingAutoPins;
        } else {
          emitLog(pIdx + 1, plans.length, pdfName, 0, 1, 'Krok 1/2: Indeksowanie wektorowe planu $pdfName…');
          await PdfIndexerService.indexPdfFile(
            plan.filePath,
            pdfName,
            knownIds: knownIds,
            lampMask: lampMask,
            offsetX: 0.0,
            offsetY: 0.0,
          );
          workingPins = (await LocalDb.instance.getAllPins())
              .where((pin) => pin.pdfName == pdfName && !pin.isManualPin)
              .toList();
        }

        // Zbiór wszystkich numerów już obecnych w wektorze na tym planie
        final Set<String> vectorNormIdsOnPlan = {
          for (final pin in workingPins)
            if (IdUtils.normalizeRaw(pin.rawId).isNotEmpty) IdUtils.normalizeRaw(pin.rawId).toLowerCase(),
        };

        // Słownik numerów z bazy, których wektor na tym planie nie znalazł (np. dopisane w edytorze PDF)
        final Map<String, String> missingOnPlanFuzzyToCanonical = {};
        for (final k in knownIds) {
          final normLower = IdUtils.normalizeRaw(k).toLowerCase();
          if (normLower.length >= 10 && !vectorNormIdsOnPlan.contains(normLower)) {
            missingOnPlanFuzzyToCanonical[_normalizeForFuzzy(k)] = k.trim().toUpperCase();
          }
        }

        final Set<int> calibratedPinIndices = {};
        final List<({int page, double x, double y})> claimedOcrSpots = [];

        onProgress(
          OcrCalibrationProgress(
            currentPlanIndex: pIdx + 1,
            totalPlans: plans.length,
            currentPlanName: pdfName,
            currentTile: 0,
            totalTiles: 1,
            logLine: 'Krok 2/2: Celownik OCR dla $pdfName (pinów wektorowych: ${workingPins.length})…',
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

                  for (final block in recognized.blocks) {
                    for (final line in block.lines) {
                      final fuzzyOcr = _normalizeForFuzzy(line.text);
                      if (fuzzyOcr.length < 10) continue;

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
final double boxW = (x1 - x0).abs();
final double boxH = (y1 - y0).abs();
if (!rotate90 && boxW < boxH * 1.2) continue;
if (rotate90 && boxH < boxW * 1.2) continue;
final double ocrCx = (x0 + x1) / 2.0;
final double ocrCy = (y0 + y1) / 2.0;
final bool spotAlreadyClaimed = claimedOcrSpots.any((s) =>
s.page == pageIdx &&
sqrt(pow(s.x - ocrCx, 2) + pow(s.y - ocrCy, 2)) <= 24.0);
if (spotAlreadyClaimed) continue;
// Celownik: szukamy wyłącznie w bliskim sąsiedztwie (<= 45 pt) pinu wektorowego o 100% zgodnej końcówce
int bestIdx = -1;
double bestScore = double.infinity;
for (int i = 0; i < workingPins.length; i++) {
if (calibratedPinIndices.contains(i)) continue;
final wp = workingPins[i];
if (wp.pageIndex != pageIdx) continue;
final dist = sqrt(pow(wp.centerX - ocrCx, 2) + pow(wp.centerY - ocrCy, 2));
if (dist > 45.0) continue;
final fuzzyPin = _normalizeForFuzzy(wp.rawId);
if (fuzzyPin.length < 4 || fuzzyOcr.length < 4) continue;
if (fuzzyPin.substring(fuzzyPin.length - 4) != fuzzyOcr.substring(fuzzyOcr.length - 4)) {
continue;
}
final bool exactOrContains =
fuzzyPin == fuzzyOcr ||
(fuzzyOcr.length >= fuzzyPin.length && fuzzyOcr.contains(fuzzyPin));
final int diff = _charDiffCount(fuzzyPin, fuzzyOcr);
if (!exactOrContains && diff > 1) continue;
final double score = dist + (exactOrContains ? 0.0 : diff * 20.0);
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
rawId: oldPin.rawId,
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
claimedOcrSpots.add((page: pageIdx, x: ocrCx, y: ocrCy));
hitsInTile++;
continue;
}
// Uzupełnienie brakujących w wektorze opraw z bazy (np. 00-15-1ec2-0011)
final bool hasAnyNearbyPin = workingPins.any((p) =>
p.pageIndex == pageIdx &&
sqrt(pow(p.centerX - ocrCx, 2) + pow(p.centerY - ocrCy, 2)) <= 45.0);
if (!hasAnyNearbyPin) {
String? matchedMissingCanonical;
int bestDiff = 2;
for (final entry in missingOnPlanFuzzyToCanonical.entries) {
if (entry.key.length != fuzzyOcr.length) continue;
if (entry.key.substring(entry.key.length - 4) !=
fuzzyOcr.substring(fuzzyOcr.length - 4)) {
continue;
}
final diff = _charDiffCount(entry.key, fuzzyOcr);
if (diff < bestDiff) {
bestDiff = diff;
matchedMissingCanonical = entry.value;
}
}
if (matchedMissingCanonical != null) {
final normMatched = IdUtils.normalizeRaw(matchedMissingCanonical).toLowerCase();
final alreadyOnPlan = workingPins.any((p) =>
p.pageIndex == pageIdx &&
IdUtils.normalizeRaw(p.rawId).toLowerCase() == normMatched);
if (!alreadyOnPlan) {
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
claimedOcrSpots.add((page: pageIdx, x: ocrCx, y: ocrCy));
hitsInTile++;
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
'[$pdfName] Kafelek $doneTiles/$totalTiles: docelowano +$hitsInTile (łącznie: ${calibratedPinIndices.length}/${workingPins.length})',
),
);
}
}
}
} finally {
await doc.dispose();
}
if (isCancelled?.call() != true) {
// Deduplikacja pozornych nakładek tego samego numeru w tym samym punkcie (<= 30 pt)
final List<LampPin> deduplicatedPins = [];
for (int i = 0; i < workingPins.length; i++) {
final p = workingPins[i];
final normP = IdUtils.normalizeRaw(p.rawId).toLowerCase();
final bool isCalibrated = calibratedPinIndices.contains(i);
final int dupIdx = deduplicatedPins.indexWhere((existing) =>
existing.pageIndex == p.pageIndex &&
IdUtils.normalizeRaw(existing.rawId).toLowerCase() == normP &&
sqrt(pow(existing.centerX - p.centerX, 2) + pow(existing.centerY - p.centerY, 2)) <= 115.0);
if (dupIdx == -1) {
deduplicatedPins.add(p);
} else if (isCalibrated) {
deduplicatedPins[dupIdx] = p;
}
}
// Odsiewamy punkty-widma blokow CAD (np. E02:1430,300, E03:1389,1581, E01:549,951), gdzie >2 rozne oprawy leza w promieniu <=18pt
        final Map<String, Set<String>> idsPerSpot = {};
        for (final dp in deduplicatedPins) {
          final normDp = IdUtils.normalizeRaw(dp.rawId).toLowerCase();
          if (normDp.isEmpty) continue;
          final sKey = '${dp.pageIndex}|${(dp.centerX / 18.0).round()}|${(dp.centerY / 18.0).round()}';
          idsPerSpot.putIfAbsent(sKey, () => <String>{}).add(normDp);
        }
        final cleanFinalPins = deduplicatedPins.where((dp) {
          final sKey = '${dp.pageIndex}|${(dp.centerX / 18.0).round()}|${(dp.centerY / 18.0).round()}';
          return (idsPerSpot[sKey]?.length ?? 0) <= 2;
        }).toList();
        emitLog(pIdx + 1, plans.length, pdfName, 1, 1, 'Krok 3/3: Dopasowanie modeli opraw wg docelowanych ramek…');
        final recalibratedPins = await PdfIndexerService.recalibrateModelsForPins(
          filePath: plan.filePath,
          pins: cleanFinalPins,
        );
        await LocalDb.instance.replacePinsForPdf(pdfName, recalibratedPins);
        resultByPdf[pdfName] = recalibratedPins;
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
    await generateAndUploadAuditReport(throwOnError: false);

    return OcrCalibrationSummary(
      totalPinsCreated: totalCalibratedOrAdded,
      plansProcessed: processedPlans,
      pinsByPdf: resultByPdf,
    );
  }

  static Future<String> generateAndUploadAuditReport({bool throwOnError = true}) async {
    final appDir = await getApplicationDocumentsDirectory();
    final diagLogFile = File(p.join(appDir.path, 'raport_zgodnosci_latest.txt'));
    final StringBuffer reportBuf = StringBuffer();
    reportBuf.writeln('=== RAPORT ZGODNOSCI: GOOGLE SHEETS <-> PLANY PDF (${DateTime.now().toIso8601String()}) ===');
    await LocalDb.instance.ensurePinsFromStatuses();
    final allFinalPins = await LocalDb.instance.getAllPins();
    final allStatuses = await LocalDb.instance.getAllStatusesMap();
    final Set<String> pinNormIds = {};
    final Map<String, int> pinCountByPdf = {};
    for (final pin in allFinalPins) {
      pinCountByPdf[pin.pdfName] = (pinCountByPdf[pin.pdfName] ?? 0) + 1;
      final r = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
      final c = IdUtils.normalizeRaw(pin.currentId).toLowerCase();
      if (r.isNotEmpty) pinNormIds.add(r);
      if (c.isNotEmpty) pinNormIds.add(c);
    }
    for (final entry in pinCountByPdf.entries) { reportBuf.writeln('[PLAN PDF] ${entry.key} -> pinow w bazie: ${entry.value}'); }
    final Set<String> sheetNormIds = {};
    int missingOnPdfCount = 0;
    for (final st in allStatuses.values) {
      final b = IdUtils.normalizeRaw(st.baseId).toLowerCase();
      final a = IdUtils.normalizeRaw(st.actualId).toLowerCase();
      if (b.isNotEmpty) sheetNormIds.add(b);
      if (a.isNotEmpty) sheetNormIds.add(a);
      if (!((b.isNotEmpty && pinNormIds.contains(b)) || (a.isNotEmpty && pinNormIds.contains(a))) && (b.isNotEmpty || a.isNotEmpty)) {
        missingOnPdfCount++;
        reportBuf.writeln('[BRAK NA PDF] IDL=${st.idl} | Stary=${st.baseId} | Aktualny=${st.actualId} | Rysunek=${st.pdfName}');
      }
    }
    int extraOnPdfCount = 0;
    for (final pin in allFinalPins) {
      final r = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
      final c = IdUtils.normalizeRaw(pin.currentId).toLowerCase();
      if (!((r.isNotEmpty && sheetNormIds.contains(r)) || (c.isNotEmpty && sheetNormIds.contains(c)))) {
        extraOnPdfCount++;
        reportBuf.writeln('[NADMIAR NA PDF - BRAK W ARKUSZU] Plan=${pin.pdfName} | Numer=${pin.rawId} | Pos=(${pin.centerX.round()},${pin.centerY.round()})');
      }
    }
    // Sekcja diagnostyczna duplikatow (1 wiersz w arkuszu vs wiele wierszy w arkuszu)
    reportBuf.writeln('\n=== RAPORT DUPLIKATOW (KLATKI SCHODOWE I WIELE WYSTAPIEN) ===');
    final Map<String, List<LampPin>> pinsByNormId = {};
    for (final pin in allFinalPins) {
      final r = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
      final c = IdUtils.normalizeRaw(pin.currentId).toLowerCase();
      final key = r.isNotEmpty ? r : c;
      if (key.isNotEmpty) {
        pinsByNormId.putIfAbsent(key, () => []).add(pin);
      }
    }
    final Map<String, int> sheetRowCountByNormId = {};
    for (final st in allStatuses.values) {
      final b = IdUtils.normalizeRaw(st.baseId).toLowerCase();
      final a = IdUtils.normalizeRaw(st.actualId).toLowerCase();
      final key = b.isNotEmpty ? b : a;
      if (key.isNotEmpty) {
        sheetRowCountByNormId[key] = (sheetRowCountByNormId[key] ?? 0) + 1;
      }
    }
    int duplikatyRzutuCount = 0;
    int osobneOprawyDupCount = 0;
    for (final entry in pinsByNormId.entries) {
      if (entry.value.length <= 1) continue;
      final sheetRows = sheetRowCountByNormId[entry.key] ?? 0;
      final coordsList = entry.value
          .map((p) => '${IdUtils.extractPlanPrefix(p.pdfName)}:${p.centerX.round()},${p.centerY.round()}')
          .join(';');
      final sampleId = entry.value.first.rawId;
      if (sheetRows <= 1) {
        duplikatyRzutuCount++;
        reportBuf.writeln('[DUPLIKAT RZUTU (1 wiersz w arkuszu -> ${entry.value.length} pkt)] ID=$sampleId | Punkty=$coordsList');
      } else {
        osobneOprawyDupCount++;
        reportBuf.writeln('[OSOBNE OPRAWY ($sheetRows wierszy w arkuszu -> ${entry.value.length} pkt)] ID=$sampleId | Punkty=$coordsList');
      }
    }
    reportBuf.writeln('=== PODSUMOWANIE DUPLIKATOW: Duplikaty rzutu (klatki)=$duplikatyRzutuCount | Osobne oprawy o tym samym ID=$osobneOprawyDupCount ===');

    reportBuf.writeln('=== PODSUMOWANIE: Wierszy w bazie=${allStatuses.length} | Pinow na planach=${allFinalPins.length} | Brak na PDF=$missingOnPdfCount | Nadmiar na PDF=$extraOnPdfCount ===');
    await diagLogFile.writeAsString(reportBuf.toString(), flush: true);
    try {
      await GoogleSyncService.uploadDiagnosticLogToDrive(diagLogFile);
      return 'Wysłano raport zgodności na Google Drive.';
    } catch (e) {
      if (throwOnError) rethrow;
      return 'Zapisano lokalnie, ale błąd wysyłki na Dysk: $e';
    }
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
