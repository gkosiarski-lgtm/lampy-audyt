import 'package:lampy_audyt/services/google_sync_service.dart';
import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:lampy_audyt/models/lamp_record.dart';
import 'package:lampy_audyt/services/duplicates.dart';
import 'package:lampy_audyt/services/id_utils.dart';

List<LampPin> _dedupOverlappingIndexedPins(List<LampPin> preFiltered) {
  final filteredPins = <LampPin>[];
  for (final pin in preFiltered) {
    final norm = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
    final bool isDuplicateOverlap = norm.isNotEmpty &&
        filteredPins.any((existing) {
          if (existing.pageIndex != pin.pageIndex) return false;
          if (IdUtils.normalizeRaw(existing.rawId).toLowerCase() != norm) return false;
          final dx = existing.centerX - pin.centerX;
          final dy = existing.centerY - pin.centerY;
          return sqrt(dx * dx + dy * dy) <= 45.0;
        });
    if (!isDuplicateOverlap) {
      filteredPins.add(pin);
    }
  }
  return filteredPins;
}

bool _shouldBypassDuplicatePrompt({
  required List<LampPin> fields,
  required List<LampStatus> rows,
  bool force = false,
}) {
  if (fields.length < 2) return true;
  if (force) return false;

  final bool allOverlappingOnSamePage = fields.every((p) =>
      p.pdfName.toLowerCase() == fields.first.pdfName.toLowerCase() &&
      p.pageIndex == fields.first.pageIndex &&
      pinDistance(p, fields.first) <= 45.0);
  if (allOverlappingOnSamePage) return true;

  final distinctIdls = rows
      .map((s) => s.idl.trim())
      .where((id) => id.isNotEmpty && !id.startsWith('TMP-'))
      .toSet();
  return rows.length == 1 && distinctIdls.length == 1;
}

LampPin _makePin(String id, double x, double y, {int page = 0}) {
  return LampPin(
    pdfName: 'E-01.pdf',
    pageIndex: page,
    rawId: id,
    currentId: id,
    x0: x - 5,
    y0: y - 5,
    x1: x + 5,
    y1: y + 5,
    pageWidth: 1000,
    pageHeight: 1000,
  );
}
String? _matchKnownIdInAnnotationText(
  String annotText, {
  required Set<String> knownNormSet,
  required Map<String, String> normToCanonical,
  required RegExp maskRegex,
  required String lampMask,
}) {
  final clean = annotText.trim();
  if (clean.isEmpty) return null;
  final normAnnot = IdUtils.normalizeRaw(clean);
  if (normAnnot.isEmpty) return null;

  if (knownNormSet.contains(normAnnot)) {
    return normToCanonical[normAnnot] ?? clean.toUpperCase();
  }
  for (final entry in normToCanonical.entries) {
    if (entry.key.length >= 6 && normAnnot.contains(entry.key)) {
      return entry.value;
    }
  }
  final m = maskRegex.firstMatch(clean);
  if (m != null) {
    final rawM = m.group(0)!;
    if (RegExp(r'[0-9]').allMatches(IdUtils.normalizeRaw(rawM)).length >= 3) {
      return IdUtils.formatWithMask(rawM, mask: lampMask);
    }
  }
  return null;
}

Future<bool> _waitForPdfPageReadyAndZoom({
  required Future<bool> Function(int attempt) isPageReady,
  required void Function() performZoom,
  int maxAttempts = 30,
}) async {
  for (int attempt = 0; attempt < maxAttempts; attempt++) {
    if (await isPageReady(attempt)) {
      performZoom();
      return true;
    }
  }
  return false;
}
({double x, double y})? _resolveValidStreamHitPosition({
  required double pdfX,
  required double pdfY,
  required double pageWidth,
  required double pageHeight,
  double offsetX = 0.0,
  double offsetY = 0.0,
}) {
  if (pdfX < 0.0 || pdfX > pageWidth || pdfY < 0.0 || pdfY > pageHeight) {
    return null;
  }
  return (
    x: pdfX + offsetX,
    y: (pageHeight - pdfY) + offsetY,
  );
}

class _FakeConflictPageSwitcher {
  String selectedPdf = 'E-01.pdf';
  LampPin? pendingZoomAfterPdfLoad;
  LampPin? zoomedPin;

  void stepTo(LampPin target) {
    final bool pdfChanged = selectedPdf != target.pdfName;
    if (pdfChanged) {
      pendingZoomAfterPdfLoad = target;
      selectedPdf = target.pdfName;
    } else {
      zoomedPin = target;
    }
  }

  void onViewerReady(String loadedPdf) {
    final pending = pendingZoomAfterPdfLoad;
    if (pending != null && pending.pdfName == loadedPdf) {
      pendingZoomAfterPdfLoad = null;
      zoomedPin = pending;
    }
  }
}

void main() {
  
  test('indekser PDF scala nakładające się kopie tego samego numeru (dist <= 45) w jeden pin', () {
    final p1 = _makePin('00-15-1808-023C', 200, 300);
    final p2Overlap = _makePin('00-15-1808-023C', 228, 315);
    final p3Far = _makePin('00-15-1808-023C', 500, 600);

    final result = _dedupOverlappingIndexedPins([p1, p2Overlap, p3Far]);
    expect(result.length, equals(2));
    expect(result.first.centerX, closeTo(200, 0.01));
    expect(result.last.centerX, closeTo(500, 0.01));
  });

  test('kliknięcie w podwójne piny leżące na sobie (<= 45 px) od razu otwiera szczegóły', () {
    final p1 = _makePin('00-15-1808-0233', 150, 250);
    final p2 = _makePin('00-15-1808-0233', 180, 265);

    expect(_shouldBypassDuplicatePrompt(fields: [p1, p2], rows: const []), isTrue);
  });

  test('kliknięcie w oddalone piny z jednym wierszem (jeden IDL) w arkuszu od razu otwiera szczegóły', () {
    final p1 = _makePin('00-15-1808-0247', 150, 250);
    final p2 = _makePin('00-15-1808-0247', 450, 550);
    final singleRow = LampStatus(
      idl: '00412',
      baseId: '00-15-1808-0247',
      hasBattery: false,
      hasModule: false,
    );

    expect(_shouldBypassDuplicatePrompt(fields: [p1, p2], rows: [singleRow]), isTrue);
  });

  test('dwa oddalone piny z dwoma różnymi IDL w arkuszu nadal pytają o rozstrzygnięcie duplikatu', () {
    final p1 = _makePin('00-15-1808-0247', 150, 250);
    final p2 = _makePin('00-15-1808-0247', 450, 550);
    final row1 = LampStatus(idl: '00412', baseId: '00-15-1808-0247');
    final row2 = LampStatus(idl: '00413', baseId: '00-15-1808-0247');

    expect(_shouldBypassDuplicatePrompt(fields: [p1, p2], rows: [row1, row2]), isFalse);
  });
  test('dopasowuje numer znany z bazy (np. 00-15-1ec2-0011) zapisany w adnotacji PDF', () {
    final known = ['00-15-1EC2-0011'];
    final knownNormSet = {for (final k in known) IdUtils.normalizeRaw(k)};
    final normToCanonical = {for (final k in known) IdUtils.normalizeRaw(k): k};
    final maskRegex = IdUtils.buildMaskRegExp(IdUtils.defaultLampMask);

    final matched = _matchKnownIdInAnnotationText(
      'Oprawa 00-15-1ec2-0011 (dopisana na rzucie)',
      knownNormSet: knownNormSet,
      normToCanonical: normToCanonical,
      maskRegex: maskRegex,
      lampMask: IdUtils.defaultLampMask,
    );

    expect(matched, equals('00-15-1EC2-0011'));
  });

  test('zoom na strzałce konfliktu czeka aż strona PDF będzie gotowa po przełączeniu rzutu', () async {
    bool zoomed = false;
    int checks = 0;

    final ok = await _waitForPdfPageReadyAndZoom(
      isPageReady: (attempt) async {
        checks++;
        return attempt >= 4;
      },
      performZoom: () => zoomed = true,
    );

    expect(ok, isTrue);
    expect(zoomed, isTrue);
    expect(checks, equals(5));
  });
  test('odczyt z Form XObject akceptuje trafienie wewnątrz strony (1469.5, 619.6) i odrzuca kopię spoza strony (4483.0, -256.8)', () {
    const double pW = 2384.0;
    const double pH = 3370.0;

    final inside = _resolveValidStreamHitPosition(
      pdfX: 1469.5,
      pdfY: 619.6,
      pageWidth: pW,
      pageHeight: pH,
      offsetX: 7.0,
      offsetY: -13.0,
    );
    final outside = _resolveValidStreamHitPosition(
      pdfX: 4483.0,
      pdfY: -256.8,
      pageWidth: pW,
      pageHeight: pH,
    );

    expect(inside, isNotNull);
    expect(inside!.x, closeTo(1476.5, 0.01));
    expect(inside.y, closeTo(3370.0 - 619.6 - 13.0, 0.01));
    expect(outside, isNull);
  });

  test('przełączenie strzałką na inny plan PDF odkłada zoom do momentu onViewerReady nowego dokumentu', () {
    final switcher = _FakeConflictPageSwitcher();
    final pinOnE02 = LampPin(
      pdfName: 'E-02.pdf',
      pageIndex: 0,
      rawId: '00-15-1808-0247',
      currentId: '',
      x0: 500,
      y0: 600,
      x1: 520,
      y1: 610,
      pageWidth: 2384,
      pageHeight: 3370,
    );

    switcher.stepTo(pinOnE02);
    expect(switcher.zoomedPin, isNull);
    expect(switcher.pendingZoomAfterPdfLoad, equals(pinOnE02));

    switcher.onViewerReady('E-02.pdf');
    expect(switcher.pendingZoomAfterPdfLoad, isNull);
    expect(switcher.zoomedPin, equals(pinOnE02));
  });
  test('mergeCoordEntries nie dubluje pierwszej pary koordynatów przy dopisywaniu drugiego rzutu', () {
    final first = GoogleSyncService.formatShortCoordEntry('E-01_Instalacja.pdf', 1476.4, 2737.2);
    final mergedSameAgain = GoogleSyncService.mergeCoordEntries('E-01:1476,2737', first);
    expect(mergedSameAgain.split(';').where((e) => e.trim().isNotEmpty).length, equals(1));

    final secondView = GoogleSyncService.formatShortCoordEntry('E-02_Instalacja.pdf', 812.0, 1190.0);
    final mergedTwoViews = GoogleSyncService.mergeCoordEntries(mergedSameAgain, secondView);
    expect(mergedTwoViews.split(';').where((e) => e.trim().isNotEmpty).length, equals(2));
  });
}

