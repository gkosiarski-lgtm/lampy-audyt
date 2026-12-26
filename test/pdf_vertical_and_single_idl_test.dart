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
}
