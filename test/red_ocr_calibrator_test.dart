import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lampy_audyt/models/lamp_record.dart';
import 'package:lampy_audyt/services/id_utils.dart';
import 'package:lampy_audyt/services/local_db.dart';
import 'package:lampy_audyt/services/red_ocr_calibrator_service.dart';
import 'test_mocks.dart';

void main() {
  final env = AuditTestEnv();

  setUp(() async => await env.setUp());
  tearDown(() async => await env.tearDown());

  test('matchOcrTextToLampId poprawia pomylki OCR (O->0, I->1, S->5, B->8)', () {
    final known = ['00-15-1808-0247', '00-15-1EC2-0011', '00-15-5800-1234'];
    final normMap = {for (final k in known) IdUtils.normalizeRaw(k): k};
    final rx = IdUtils.buildMaskRegExp(IdUtils.defaultLampMask);

    expect(RedOcrCalibratorService.matchOcrTextToLampId('OO-15-18O8-O247', normToCanonical: normMap, maskRegex: rx, lampMask: IdUtils.defaultLampMask), '00-15-1808-0247');
    expect(RedOcrCalibratorService.matchOcrTextToLampId('00-15-1EC2-00II', normToCanonical: normMap, maskRegex: rx, lampMask: IdUtils.defaultLampMask), '00-15-1EC2-0011');
    expect(RedOcrCalibratorService.matchOcrTextToLampId('00-15-S800-1234', normToCanonical: normMap, maskRegex: rx, lampMask: IdUtils.defaultLampMask), '00-15-5800-1234');
    expect(RedOcrCalibratorService.matchOcrTextToLampId('123', normToCanonical: normMap, maskRegex: rx, lampMask: IdUtils.defaultLampMask), isNull);
  });

  test('buildRedMaskPngBytes izoluje czerwone piksele, pomija CAD i obraca o 90 st.', () {
    const w = 4, h = 2;
    final bgra = Uint8List(w * h * 4);
    void setPx(int x, int y, int r, int g, int b, int a) {
      final i = (y * w + x) * 4;
      bgra[i] = b; bgra[i + 1] = g; bgra[i + 2] = r; bgra[i + 3] = a;
    }
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) { setPx(x, y, 255, 255, 255, 255); }
    }
    setPx(0, 0, 220, 20, 20, 255);
    setPx(1, 0, 10, 10, 10, 255);
    setPx(3, 0, 240, 10, 10, 40);

    final png = RedOcrCalibratorService.buildRedMaskPngBytes(width: w, height: h, rgbaBytes: bgra, rotateClockwise90: false);
    final dec = img.decodePng(png)!;
    expect(dec.getPixel(0, 0).r.toInt(), 15);
    expect(dec.getPixel(1, 0).r.toInt(), 255);
    expect(dec.getPixel(3, 0).r.toInt(), 255);

    final pngRot = RedOcrCalibratorService.buildRedMaskPngBytes(width: w, height: h, rgbaBytes: bgra, rotateClockwise90: true);
    final decRot = img.decodePng(pngRot)!;
    expect(decRot.width, 2);
    expect(decRot.height, 4);
    expect(decRot.getPixel(1, 0).r.toInt(), 15);
  });

  test('normalizeForFuzzyForTest i charDiffCountForTest licza roznice znakow', () {
    expect(RedOcrCalibratorService.normalizeForFuzzyForTest('oo-15-ibsz'), '00151852');
    expect(RedOcrCalibratorService.charDiffCountForTest('001518080247', '001518080247'), 0);
    expect(RedOcrCalibratorService.charDiffCountForTest('001518080247', '001518080248'), 1);
    expect(RedOcrCalibratorService.charDiffCountForTest('001518080247', '0015'), 99);
  });

  test('ensurePinsFromStatuses nie dubluje istniejacych pinow OCR/wektorowych', () async {
    final db = LocalDb.instance;
    await db.replacePinsForPdf('E-01.pdf', [
      LampPin(
        pdfName: 'E-01.pdf',
        pageIndex: 0,
        rawId: '00-15-17CB-0062',
        currentId: '',
        x0: 430,
        y0: 150,
        x1: 458,
        y1: 160,
        pageWidth: 2000,
        pageHeight: 1500,
        isManualPin: false,
      ),
    ]);
    await db.upsertStatus(
      LampStatus(
        idl: '00062',
        baseId: '00-15-17CB-0062',
        coordsRaw: 'OCR:E01:444,155',
        pdfName: 'E-01.pdf',
      ),
    );
    await db.ensurePinsFromStatuses();
    final pins = (await db.getAllPins()).where((p) => p.rawId == '00-15-17CB-0062').toList();
    expect(pins.length, 1);
  });
  test('getPinsForPage zwraca piny po prefiksie planu E-01 nawet przy innej nazwie pliku PDF (np. z dopiskiem (2))', () async {
    final db = LocalDb.instance;
    await db.replacePinsForPdf('E-01_Instalacja - WSZYSTKIE ZMIANY (2).pdf', [
      LampPin(
        pdfName: 'E-01_Instalacja - WSZYSTKIE ZMIANY (2).pdf',
        pageIndex: 0,
        rawId: '00-15-17CB-0062',
        currentId: '',
        x0: 430,
        y0: 150,
        x1: 458,
        y1: 160,
        pageWidth: 2000,
        pageHeight: 1500,
      ),
    ]);
    final found = await db.getPinsForPage('E-01_Instalacja - WSZYSTKIE ZMIANY.pdf', 0);
    expect(found.length, 1);
    expect(found.first.rawId, '00-15-17CB-0062');
  });
}