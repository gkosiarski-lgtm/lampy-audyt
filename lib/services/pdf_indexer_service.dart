import 'dart:convert';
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

class _TextCandidate {
  final String text;
  final double left;
  final double top;
  final double right;
  final double bottom;
  final String? lineModel;

  const _TextCandidate({
    required this.text,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    this.lineModel,
  });

  double get width => (right - left).abs();
  double get height => (bottom - top).abs();
  double get shortSide => min(width, height);
  double get longSide => max(width, height);
  bool get isVertical => height > (width * 1.2);
}
class _StreamTextHit {
  final String text;
  final double pdfX;
  final double pdfY;

  const _StreamTextHit(this.text, this.pdfX, this.pdfY);
}

List<_StreamTextHit> _extractPdfStreamHits(List<int> pdfBytes) {
  final hits = <_StreamTextHit>[];
  final rawLatin = latin1.decode(pdfBytes, allowInvalid: true);
  final streamRegex = RegExp(r'<<(.*?)>>\s*stream\r?\n', dotAll: true);
  final List<String> decodedStreams = [];

  for (final m in streamRegex.allMatches(rawLatin)) {
    final dict = m.group(1) ?? '';
    final dataStart = m.end;
    final endIdx = rawLatin.indexOf('endstream', dataStart);
    if (endIdx <= dataStart) continue;

    var slice = pdfBytes.sublist(dataStart, endIdx);
    while (slice.isNotEmpty && (slice.last == 10 || slice.last == 13)) {
      slice = slice.sublist(0, slice.length - 1);
    }

    if (dict.contains('/FlateDecode')) {
      try {
        final inflated = zlib.decode(slice);
        decodedStreams.add(latin1.decode(inflated, allowInvalid: true));
      } catch (_) {}
    } else if (!dict.contains('/Filter')) {
      decodedStreams.add(latin1.decode(slice, allowInvalid: true));
    }
  }

  final opRegex = RegExp(
    r'(?:^|\s)(q|Q|BT|ET)(?=\s|$)|(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(cm|Tm)|\(([^()\\]*(?:\\.[^()\\]*)*)\)\s*Tj|\[([^\]]*)\]\s*TJ',
  );

  for (final content in decodedStreams) {
    if (!content.contains('Tj') && !content.contains('TJ')) continue;
    final List<({double e, double f})> stack = [];
    double cmE = 0.0;
    double cmF = 0.0;
    double tmE = 0.0;
    double tmF = 0.0;

    for (final op in opRegex.allMatches(content)) {
      final stateOp = op.group(1);
      if (stateOp == 'q') {
        stack.add((e: cmE, f: cmF));
        continue;
      } else if (stateOp == 'Q') {
        if (stack.isNotEmpty) {
          final prev = stack.removeLast();
          cmE = prev.e;
          cmF = prev.f;
        } else {
          cmE = 0.0;
          cmF = 0.0;
        }
        continue;
      } else if (stateOp == 'BT') {
        tmE = 0.0;
        tmF = 0.0;
        continue;
      }

      final kind = op.group(8);
      if (kind == 'cm') {
        cmE += double.tryParse(op.group(6) ?? '') ?? 0.0;
        cmF += double.tryParse(op.group(7) ?? '') ?? 0.0;
      } else if (kind == 'Tm') {
        tmE = double.tryParse(op.group(6) ?? '') ?? 0.0;
        tmF = double.tryParse(op.group(7) ?? '') ?? 0.0;
      } else {
        String txt = '';
        if (op.group(9) != null) {
          txt = op.group(9)!;
        } else if (op.group(10) != null) {
          final inner = RegExp(r'\(([^()\\]*(?:\\.[^()\\]*)*)\)').allMatches(op.group(10)!);
          txt = inner.map((im) => im.group(1) ?? '').join();
        }
        txt = txt.replaceAll(r'\(', '(').replaceAll(r'\)', ')').replaceAll(r'\\', r'\').trim();
        if (txt.isNotEmpty) {
          hits.add(_StreamTextHit(txt, cmE + tmE, cmF + tmF));
        }
      }
    }
  }
  return hits;
}

class PdfIndexerService {
  static const double defaultOffsetX = 0.0;
  static const double defaultOffsetY = 0.0;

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

  /// Łączy pojedyncze słowa, całe linie, przesuwne okna sąsiednich słów oraz pionowo rozbite segmenty
  /// (np. gdy pionowy numer `00-15-1804-303B` na klatce schodowej jest rozbity przez PDF na osobne znaki/słowa).
  static List<_TextCandidate> _buildLineCandidates(List<TextLine> lines) {
    final List<_TextCandidate> candidates = [];

    for (final line in lines) {
      String? lineModel;
      final List<TextWord> validWords = [];

      for (final w in line.wordCollection) {
        final t = w.text.trim();
        if (t.isEmpty) continue;
        final ww = (w.bounds.right - w.bounds.left).abs();
        final wh = (w.bounds.bottom - w.bounds.top).abs();
        if (ww <= 0 || wh <= 0) continue;
        validWords.add(w);
        if (lineModel == null) {
          final tag = _extractModelLabel(t);
          if (tag != null) lineModel = tag;
        }
      }

      if (validWords.isEmpty) continue;

      // 1. Pojedyncze słowa
      for (final w in validWords) {
        candidates.add(
          _TextCandidate(
            text: w.text.trim(),
            left: min(w.bounds.left, w.bounds.right),
            top: min(w.bounds.top, w.bounds.bottom),
            right: max(w.bounds.left, w.bounds.right),
            bottom: max(w.bounds.top, w.bounds.bottom),
            lineModel: lineModel,
          ),
        );
      }

      // 2. Cała linia oraz przesuwne okna 2..6 słów (gdy numer jest podzielony np. na "00-15-" i "1804-303B")
      if (validWords.length > 1) {
        double l = double.infinity;
        double t = double.infinity;
        double r = double.negativeInfinity;
        double b = double.negativeInfinity;
        final joined = StringBuffer();
        for (final w in validWords) {
          l = min(l, min(w.bounds.left, w.bounds.right));
          t = min(t, min(w.bounds.top, w.bounds.bottom));
          r = max(r, max(w.bounds.left, w.bounds.right));
          b = max(b, max(w.bounds.top, w.bounds.bottom));
          joined.write(w.text.trim());
        }
        candidates.add(
          _TextCandidate(
            text: joined.toString(),
            left: l,
            top: t,
            right: r,
            bottom: b,
            lineModel: lineModel,
          ),
        );

        final maxWin = min(18, validWords.length);
        for (int winSize = 2; winSize <= maxWin; winSize++) {
          for (int start = 0; start + winSize <= validWords.length; start++) {
            double wl = double.infinity;
            double wt = double.infinity;
            double wr = double.negativeInfinity;
            double wb = double.negativeInfinity;
            final sb = StringBuffer();
            for (int k = start; k < start + winSize; k++) {
              final w = validWords[k];
              wl = min(wl, min(w.bounds.left, w.bounds.right));
              wt = min(wt, min(w.bounds.top, w.bounds.bottom));
              wr = max(wr, max(w.bounds.left, w.bounds.right));
              wb = max(wb, max(w.bounds.top, w.bounds.bottom));
              sb.write(w.text.trim());
            }
            candidates.add(
              _TextCandidate(
                text: sb.toString(),
                left: wl,
                top: wt,
                right: wr,
                bottom: wb,
                lineModel: lineModel,
              ),
            );
          }
        }
      }
    }

    // 3. Łączenie rozbitych pionowo segmentów (gdy CAD zapisał obrócony o 90° napis jako osobne linie/znaki)
    final List<_TextCandidate> verticalFragments = candidates
        .where((c) =>
            c.text.length <= 20 &&
            c.shortSide <= 34.0 &&
            c.longSide <= 160.0 &&
            RegExp(r'^[0-9A-Za-z\-]+$').hasMatch(c.text))
        .toList();

    if (verticalFragments.length >= 2) {
      verticalFragments.sort((a, b) {
        final cxDiff = ((a.left + a.right) / 2.0) - ((b.left + b.right) / 2.0);
        if (cxDiff.abs() > 22.0) return cxDiff.compareTo(0.0);
        return a.top.compareTo(b.top);
      });

      int i = 0;
      while (i < verticalFragments.length) {
        final group = <_TextCandidate>[verticalFragments[i]];
        final baseCx = (verticalFragments[i].left + verticalFragments[i].right) / 2.0;
        int j = i + 1;
        while (j < verticalFragments.length) {
          final next = verticalFragments[j];
          final nextCx = (next.left + next.right) / 2.0;
          if ((nextCx - baseCx).abs() > 14.0) break;
          final gap = next.top - group.last.bottom;
          if (gap >= -15.0 && gap <= 55.0) {
            group.add(next);
            j++;
          } else {
            break;
          }
        }

        if (group.length >= 2) {
          final topToBottom = group.map((g) => g.text).join();
          final bottomToTop = group.reversed.map((g) => g.text).join();
          final double gl = group.map((g) => g.left).reduce(min);
          final double gt = group.map((g) => g.top).reduce(min);
          final double gr = group.map((g) => g.right).reduce(max);
          final double gb = group.map((g) => g.bottom).reduce(max);

          candidates.add(
            _TextCandidate(
              text: bottomToTop,
              left: gl,
              top: gt,
              right: gr,
              bottom: gb,
            ),
          );
          if (topToBottom != bottomToTop) {
            candidates.add(
              _TextCandidate(
                text: topToBottom,
                left: gl,
                top: gt,
                right: gr,
                bottom: gb,
              ),
            );
          }
        }
        i = j;
      }
    }

    return candidates;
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

      final List<double> candidateShortSides = [];
      final List<double> candidateLongSides = [];
      final List<_ModelToken> modelTokens = [];

      for (final line in lines) {
        for (final word in line.wordCollection) {
          final rawTxt = word.text.trim();
          if (rawTxt.isEmpty) continue;
          final wRaw = (word.bounds.right - word.bounds.left).abs();
          final hRaw = (word.bounds.bottom - word.bounds.top).abs();
          if (wRaw <= 0 || hRaw <= 0) continue;

          final shortRaw = min(wRaw, hRaw);
          final longRaw = max(wRaw, hRaw);

          final modelTag = _extractModelLabel(rawTxt);
          if (modelTag != null && shortRaw <= 28.0 && longRaw <= 65.0) {
            modelTokens.add(
              _ModelToken(
                model: modelTag,
                cx: (word.bounds.left + word.bounds.right) / 2.0,
                cy: (word.bounds.top + word.bounds.bottom) / 2.0,
              ),
            );
          }
          
     // Jeśli sklejone okno objęło dwa lub więcej osobne numery opraw naraz (np. dwa sąsiednie piny w jednej linii),
     // pomijamy taki zlepek, aby ramka nie wylądowała pod sąsiednim numerem.
          if (maskRegex.allMatches(rawTxt).length >= 2) continue;

          final normWord = IdUtils.normalizeRaw(rawTxt);
          final isKnown = knownNormSet.contains(normWord) ||
              normToCanonical.keys.any((k) => k.length >= 6 && normWord.contains(k));
          final hasMask = maskRegex.hasMatch(rawTxt);
          if (isKnown || hasMask) {
            if (shortRaw <= 24.0 && longRaw <= 130.0) {
              candidateShortSides.add(shortRaw);
              candidateLongSides.add(longRaw);
            }
          }
        }
      }

      final double medianShort = _median(candidateShortSides);
      final double medianLong = _median(candidateLongSides);
      final double maxAllowedShort =
          medianShort > 0 ? (medianShort * 2.2).clamp(10.0, 24.0) : 18.0;
      final double maxAllowedLong =
          medianLong > 0 ? (medianLong * 2.4).clamp(55.0, 135.0) : 125.0;

      final Set<String> doneLocs = {};
      final List<_TextCandidate> candidates = _buildLineCandidates(lines);

      for (final cand in candidates) {
        final rawTxt = cand.text.trim();
        if (rawTxt.isEmpty) continue;

        final double shortSideRaw = cand.shortSide;
        final double longSideRaw = cand.longSide;
        if (shortSideRaw == 0 || longSideRaw == 0) continue;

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
          if (knownNormSet.isNotEmpty) continue;
          if (rawTxt.toUpperCase().contains('HUB')) continue;
          final match = maskRegex.firstMatch(rawTxt);
          if (match == null) continue;
          final matchedRaw = match.group(0)!;
          final matchedNorm = IdUtils.normalizeRaw(matchedRaw);
          // Odrzucaj czysto literowe zlepki z legendy i tabelki (np. "FI-RM-YFIR-MYAW"):
          // dla dopasowań wyłącznie z maski (poza knownIds) wymagaj co najmniej 3 cyfr
          final digitCount = RegExp(r'[0-9]').allMatches(matchedNorm).length;
          if (digitCount < 3) continue;
          matchedCanonical = IdUtils.formatWithMask(matchedRaw, mask: lampMask);
        }

        // Wymiary sprawdzane niezależnie od orientacji (pozioma vs pionowa 90°)
        if (!isExplicitlyKnown) {
          if (shortSideRaw > maxAllowedShort || longSideRaw > maxAllowedLong) continue;
        } else {
          if (shortSideRaw > 65.0 || longSideRaw > 260.0) continue;
        }

        final double rawCx = (cand.left + cand.right) / 2.0;
        final double rawCy = (cand.top + cand.bottom) / 2.0;
        final bool isVertical = cand.isVertical;

        String resolvedModel = _extractModelLabel(rawTxt) ?? cand.lineModel ?? '';
        if (resolvedModel.isEmpty && modelTokens.isNotEmpty) {
          double bestScore = 80.0;
          for (final tok in modelTokens) {
            final dx = tok.cx - rawCx;
            final dy = tok.cy - rawCy;
            final double weightedDist;
            if (isVertical) {
              // Dla tekstu pionowego (obróconego o 90° CCW) etykieta modelu bywa po lewej stronie lub tuż obok
              weightedDist = (dx <= 12.0 && dx >= -65.0 && dy.abs() <= 55.0)
                  ? sqrt(pow(dx * 0.5, 2) + pow(dy * 0.6, 2))
                  : sqrt(pow(dx, 2) + pow(dy, 2));
            } else {
              // Dla tekstu poziomego etykieta modelu jest zwykle bezpośrednio nad nim (dy < 0)
              weightedDist = (dy <= 8.0 && dy >= -65.0 && dx.abs() <= 45.0)
                  ? sqrt(pow(dx * 0.6, 2) + pow(dy * 0.5, 2))
                  : sqrt(pow(dx, 2) + pow(dy, 2));
            }
            if (weightedDist < bestScore) {
              bestScore = weightedDist;
              resolvedModel = tok.model;
            }
          }
        }

        double rx0 = cand.left;
        double ry0 = cand.top;
        double rx1 = cand.right;
        double ry1 = cand.bottom;
        double effPageW = pageW;
        double effPageH = pageH;
        bool effIsVertical = isVertical;

        // Uwzględnienie obrotu strony PDF (np. 90° / 270°), gdy Syncfusion podaje wymiary/koordynaty sprzed rotacji
        switch (page.rotation) {
          case PdfPageRotateAngle.rotateAngle90:
            effPageW = pageH;
            effPageH = pageW;
            final double tx0 = pageH - cand.bottom;
            final double ty0 = cand.left;
            final double tx1 = pageH - cand.top;
            final double ty1 = cand.right;
            rx0 = min(tx0, tx1);
            rx1 = max(tx0, tx1);
            ry0 = min(ty0, ty1);
            ry1 = max(ty0, ty1);
            effIsVertical = (ry1 - ry0).abs() > ((rx1 - rx0).abs() * 1.2);
            break;
          case PdfPageRotateAngle.rotateAngle180:
            final double tx0 = pageW - cand.right;
            final double ty0 = pageH - cand.bottom;
            final double tx1 = pageW - cand.left;
            final double ty1 = pageH - cand.top;
            rx0 = min(tx0, tx1);
            rx1 = max(tx0, tx1);
            ry0 = min(ty0, ty1);
            ry1 = max(ty0, ty1);
            effIsVertical = (ry1 - ry0).abs() > ((rx1 - rx0).abs() * 1.2);
            break;
          case PdfPageRotateAngle.rotateAngle270:
            effPageW = pageH;
            effPageH = pageW;
            final double tx0 = cand.top;
            final double ty0 = pageW - cand.right;
            final double tx1 = cand.bottom;
            final double ty1 = pageW - cand.left;
            rx0 = min(tx0, tx1);
            rx1 = max(tx0, tx1);
            ry0 = min(ty0, ty1);
            ry1 = max(ty0, ty1);
            effIsVertical = (ry1 - ry0).abs() > ((rx1 - rx0).abs() * 1.2);
            break;
          case PdfPageRotateAngle.rotateAngle0:
            break;
        }

        final double x0 = rx0 + offsetX;
        final double y0 = ry0 + offsetY;
        final double x1 = rx1 + offsetX;
        final double y1 = ry1 + offsetY;

        final double wBox = (x1 - x0).abs();
        final double hBox = (y1 - y0).abs();
        final double shortBox = min(wBox, hBox);
        final double longBox = max(wBox, hBox);
        if (shortBox == 0 || longBox == 0 || shortBox > 70 || longBox > 260) continue;

        final String locKey =
            '${(x0 / 4.0).round()}_${(y0 / 4.0).round()}_${matchedCanonical.toLowerCase()}';
        if (doneLocs.contains(locKey)) continue;
        doneLocs.add(locKey);

        final double boxX0 = effIsVertical ? (x0 - 2.0) : (x0 - 3.0);
        final double boxY0 = effIsVertical ? (y0 - 3.0) : (y0 - 2.0);
        final double boxX1 = effIsVertical ? (x1 + 2.0) : (x1 + 3.0);
        final double boxY1 = effIsVertical ? (y1 + 3.0) : (y1 + 2.0);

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
          'page_width': effPageW,
          'page_height': effPageH,
          'is_manual_pin': 0,
        });
                    }

      // 4. Przeszukiwanie adnotacji PDF (np. dopisanych ręcznie w edytorze PDF)
      for (int aIdx = 0; aIdx < page.annotations.count; aIdx++) {
        final annot = page.annotations[aIdx];
        final annotText = annot.text.trim();
        if (annotText.isEmpty) continue;
        final normAnnot = IdUtils.normalizeRaw(annotText);
        if (normAnnot.isEmpty) continue;

        String? matchedId;
        if (knownNormSet.contains(normAnnot)) {
          matchedId = normToCanonical[normAnnot] ?? annotText.toUpperCase();
        } else {
          for (final entry in normToCanonical.entries) {
            if (entry.key.length >= 6 && normAnnot.contains(entry.key)) {
              matchedId = entry.value;
              break;
            }
          }
        }
        if (matchedId == null) {
          final m = maskRegex.firstMatch(annotText);
          if (m != null) {
            final rawM = m.group(0)!;
            if (RegExp(r'[0-9]').allMatches(IdUtils.normalizeRaw(rawM)).length >= 3) {
              matchedId = IdUtils.formatWithMask(rawM, mask: lampMask);
            }
          }
        }
        if (matchedId == null) continue;

        final b = annot.bounds;
        final ax0 = min(b.left, b.right);
        final ay0 = min(b.top, b.bottom);
        final ax1 = max(b.left, b.right);
        final ay1 = max(b.top, b.bottom);
        if (ax1 <= ax0 || ay1 <= ay0) continue;

        rawPins.add({
          'pdf_name': pdfName,
          'page_index': pageIdx,
          'raw_id': matchedId,
          'current_id': '',
          'detected_model': _extractModelLabel(annotText) ?? '',
          'x0': ax0,
          'y0': ay0,
          'x1': ax1,
          'y1': ay1,
          'page_width': pageW,
          'page_height': pageH,
          'is_manual_pin': 0,
        });
      }
    }

    // 5. Fallback dla etykiet dopisanych w edytorze PDF jako Form XObject (np. 00-15-1EC2-0011)
    if (document.pages.count > 0) {
      final firstPage = document.pages[0];
      final double pW = firstPage.size.width;
      final double pH = firstPage.size.height;
      final streamHits = _extractPdfStreamHits(bytes);

      for (final hit in streamHits) {
        final normHit = IdUtils.normalizeRaw(hit.text);
        if (normHit.isEmpty) continue;

        String? matchedId;
        if (knownNormSet.contains(normHit)) {
          matchedId = normToCanonical[normHit] ?? hit.text.toUpperCase();
        } else {
          for (final entry in normToCanonical.entries) {
            if (entry.key.length >= 6 && normHit.contains(entry.key)) {
              matchedId = entry.value;
              break;
            }
          }
        }
        if (matchedId == null) {
          final m = maskRegex.firstMatch(hit.text);
          if (m != null) {
            final rawM = m.group(0)!;
            if (RegExp(r'[0-9]').allMatches(IdUtils.normalizeRaw(rawM)).length >= 3) {
              matchedId = IdUtils.formatWithMask(rawM, mask: lampMask);
            }
          }
        }
        if (matchedId == null) continue;

        if (hit.pdfX <= 1.0 || hit.pdfX >= pW - 1.0 || hit.pdfY <= 1.0 || hit.pdfY >= pH - 1.0) {
          continue;
        }

        final double screenX = hit.pdfX + offsetX;
        final double screenY = (pH - hit.pdfY) + offsetY;

        final bool alreadyPresent = rawPins.any((p) =>
            IdUtils.normalizeRaw(p['raw_id'].toString()) == IdUtils.normalizeRaw(matchedId!) &&
            sqrt(pow(((p['x0'] as double) + (p['x1'] as double)) / 2.0 - screenX, 2) +
                    pow(((p['y0'] as double) + (p['y1'] as double)) / 2.0 - screenY, 2)) <=
                50.0);
        if (alreadyPresent) continue;

        rawPins.add({
          'pdf_name': pdfName,
          'page_index': 0,
          'raw_id': matchedId,
          'current_id': '',
          'detected_model': _extractModelLabel(hit.text) ?? '',
          'x0': screenX - 22.0,
          'y0': screenY - 7.0,
          'x1': screenX + 22.0,
          'y1': screenY + 7.0,
          'page_width': pW,
          'page_height': pH,
          'is_manual_pin': 0,
        });
      }
    }

    
    // 6. Natywne wyszukiwanie Syncfusion findText dla wszystkich znanych numerów z bazy (knownIds) —
    // wyłapuje również obrócone o 90° napisy CAD (np. 00-15-1804-303B) zakodowane czcionkami CID/HEX.
    if (knownIds.isNotEmpty) {
      final uniqueSearchIds = <String>{
        for (final k in knownIds)
          if (k.trim().length >= 6) k.trim(),
      }.toList();

      if (uniqueSearchIds.isNotEmpty) {
        final matchedItems = extractor.findText(uniqueSearchIds);
        // Odsiewamy punkty-widma blokow CAD (np. 1430,300), gdzie findText wrzuca >2 rozne oprawy w ten sam punkt (<=15pt)
        final Map<String, Set<String>> distinctIdsAtSpot = {};
        for (final it in matchedItems) {
          final normIt = IdUtils.normalizeRaw(it.text);
          if (normIt.isEmpty) continue;
          final spotKey = '${it.pageIndex}|${(it.bounds.center.dx / 15.0).round()}|${(it.bounds.center.dy / 15.0).round()}';
          distinctIdsAtSpot.putIfAbsent(spotKey, () => <String>{}).add(normIt);
        }
        for (final item in matchedItems) {
          final normMatched = IdUtils.normalizeRaw(item.text);
          final spotKey = '${item.pageIndex}|${(item.bounds.center.dx / 15.0).round()}|${(item.bounds.center.dy / 15.0).round()}';
          if ((distinctIdsAtSpot[spotKey]?.length ?? 0) > 2) continue;
          final canonical = normToCanonical[normMatched] ?? item.text.trim().toUpperCase();
          if (canonical.isEmpty) continue;

          final page = document.pages[item.pageIndex];
          final double pW = page.size.width;
          final double pH = page.size.height;
          final b = item.bounds;

          final double x0 = min(b.left, b.right) + offsetX;
          final double y0 = min(b.top, b.bottom) + offsetY;
          final double x1 = max(b.left, b.right) + offsetX;
          final double y1 = max(b.top, b.bottom) + offsetY;
          if (x1 <= x0 || y1 <= y0) continue;

          final double cx = (x0 + x1) / 2.0;
          final double cy = (y0 + y1) / 2.0;
          if (cx <= 1.0 || cx >= pW - 1.0 || cy <= 1.0 || cy >= pH - 1.0) continue;

          final bool alreadyPresent = rawPins.any((p) =>
              p['page_index'] == item.pageIndex &&
              IdUtils.normalizeRaw(p['raw_id'].toString()) == normMatched &&
              sqrt(pow(((p['x0'] as double) + (p['x1'] as double)) / 2.0 - cx, 2) +
                      pow(((p['y0'] as double) + (p['y1'] as double)) / 2.0 - cy, 2)) <=
                  45.0);
          if (alreadyPresent) continue;

          final double rawW = (x1 - x0).abs();
          final double rawH = (y1 - y0).abs();
          final bool isVert = rawH > (rawW * 1.2);
          final double normShort = min(rawW, rawH).clamp(8.0, 16.0);
          final double normLong = max(rawW, rawH).clamp(36.0, 68.0);
          final double halfW = (isVert ? normShort : normLong) / 2.0;
          final double halfH = (isVert ? normLong : normShort) / 2.0;

          rawPins.add({
            'pdf_name': pdfName,
            'page_index': item.pageIndex,
            'raw_id': canonical,
            'current_id': '',
            'detected_model': '',
            'x0': cx - halfW,
            'y0': cy - halfH,
            'x1': cx + halfW,
            'y1': cy + halfH,
            'page_width': pW,
            'page_height': pH,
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
    final verticalGroups = <String, List<LampPin>>{};
    for (final pin in extractedPins) {
      final w = (pin.x1 - pin.x0).abs();
      final h = (pin.y1 - pin.y0).abs();
      final isVert = h > w * 1.35;
      final norm = IdUtils.normalizeRaw(pin.rawId);
      if (isVert && norm.length >= 2) {
        final key = '${pin.pdfName}|${pin.pageIndex}|${(pin.centerX / 35.0).round()}';
        verticalGroups.putIfAbsent(key, () => []).add(pin);
      }
    }
    final synthesizedVerticalPins = <LampPin>[];
    for (final entry in verticalGroups.entries) {
      final group = entry.value..sort((a, b) => a.centerY.compareTo(b.centerY));
      if (group.length >= 2) {
        final combinedRaw = IdUtils.normalizeRaw(group.map((p) => p.rawId).join());
        final letterCount = RegExp(r'[A-Z]').allMatches(combinedRaw).length;
        if (combinedRaw.length >= 8 && letterCount <= 4) {
          final first = group.first;
          final last = group.last;
          final minX = group.map((p) => min(p.x0, p.x1)).reduce(min);
          final maxX = group.map((p) => max(p.x0, p.x1)).reduce(max);
          final minY = min(first.y0, first.y1);
          final maxY = max(last.y0, last.y1);
          synthesizedVerticalPins.add(
            LampPin(
              id: null,
              pdfName: first.pdfName,
              pageIndex: first.pageIndex,
              rawId: combinedRaw,
              currentId: combinedRaw,
              detectedModel: first.detectedModel,
              x0: minX,
              y0: minY,
              x1: maxX,
              y1: maxY,
              pageWidth: first.pageWidth,
              pageHeight: first.pageHeight,
              isManualPin: false,
            ),
          );
        }
      }
    }
        final knownSetLower = {
      for (final k in knownIds)
        if (IdUtils.normalizeRaw(k).isNotEmpty) IdUtils.normalizeRaw(k).toLowerCase(),
    };
    final validSynthesized = synthesizedVerticalPins.where((p) {
      final norm = IdUtils.normalizeRaw(p.rawId).toLowerCase();
      if (norm.length > 14) return false;
      return knownSetLower.isEmpty || knownSetLower.contains(norm);
    }).toList();
    final mergedExtracted = <LampPin>[...extractedPins, ...validSynthesized];
    final counts = <String, int>{};
    for (final pin in mergedExtracted) {
      final key = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
      if (key.isNotEmpty) {
        counts[key] = (counts[key] ?? 0) + 1;
      }
    }
          final preFiltered = mergedExtracted.where((pin) {
      final key = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
      if (key.isEmpty) return true;
      final letterCount = RegExp(r'[A-Z]').allMatches(key.toUpperCase()).length;
      if (letterCount > 8) return false;
      final count = counts[key] ?? 0;
      if (count > 10 && key.contains('y3')) return false;
      if (count > 20) return false;
      if (knownSetLower.isNotEmpty && !knownSetLower.contains(key)) return false;
      return true;
    }).toList();

        // Usuwanie nakładających się kopii z warstw PDF (dist <= 45.0 pt na tej samej stronie)
    // już na etapie indeksacji, aby w bazie SQLite zapisywał się tylko jeden czysty pin.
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

    await LocalDb.instance.replacePinsForPdf(pdfName, filteredPins);
    return filteredPins.length;
  }

  /// Przelicza symbole modeli (Q1-Y4) dla juz docelowanych wspolrzednych OCR na podstawie wektorowych etykiet w PDF.
  static Future<List<LampPin>> recalibrateModelsForPins({
    required String filePath,
    required List<LampPin> pins,
  }) async {
    if (pins.isEmpty) return pins;
    final File f = File(filePath);
    if (!f.existsSync()) return pins;

    final bytes = await f.readAsBytes();
    final PdfDocument document = PdfDocument(inputBytes: bytes);
    final PdfTextExtractor extractor = PdfTextExtractor(document);

    final Map<int, List<_ModelToken>> tokensByPage = {};
    for (int pageIdx = 0; pageIdx < document.pages.count; pageIdx++) {
      final lines = extractor.extractTextLines(startPageIndex: pageIdx, endPageIndex: pageIdx);
      final List<_ModelToken> pageTokens = [];
      for (final line in lines) {
        for (final word in line.wordCollection) {
          final rawTxt = word.text.trim();
          if (rawTxt.isEmpty) continue;
          final wRaw = (word.bounds.right - word.bounds.left).abs();
          final hRaw = (word.bounds.bottom - word.bounds.top).abs();
          final shortRaw = min(wRaw, hRaw);
          final longRaw = max(wRaw, hRaw);
          final modelTag = _extractModelLabel(rawTxt);
          if (modelTag != null && shortRaw <= 28.0 && longRaw <= 65.0) {
            pageTokens.add(
              _ModelToken(
                model: modelTag,
                cx: (word.bounds.left + word.bounds.right) / 2.0,
                cy: (word.bounds.top + word.bounds.bottom) / 2.0,
              ),
            );
          }
        }
      }
      tokensByPage[pageIdx] = pageTokens;
    }
    document.dispose();

    final List<LampPin> updated = [];
    for (final pin in pins) {
      final pageTokens = tokensByPage[pin.pageIndex] ?? const <_ModelToken>[];
      if (pageTokens.isEmpty) {
        updated.add(pin);
        continue;
      }
      final double rawCx = pin.centerX;
      final double rawCy = pin.centerY;
      final bool isVertical = (pin.y1 - pin.y0).abs() > (pin.x1 - pin.x0).abs() * 1.25;

      String bestModel = '';
      double bestScore = 80.0;
      for (final tok in pageTokens) {
        final dx = tok.cx - rawCx;
        final dy = tok.cy - rawCy;
        final double weightedDist;
        if (isVertical) {
          weightedDist = (dx <= 12.0 && dx >= -65.0 && dy.abs() <= 55.0)
              ? sqrt(pow(dx * 0.5, 2) + pow(dy * 0.6, 2))
              : sqrt(pow(dx, 2) + pow(dy, 2));
        } else {
          weightedDist = (dy <= 8.0 && dy >= -65.0 && dx.abs() <= 45.0)
              ? sqrt(pow(dx * 0.6, 2) + pow(dy * 0.5, 2))
              : sqrt(pow(dx, 2) + pow(dy, 2));
        }
        if (weightedDist < bestScore) {
          bestScore = weightedDist;
          bestModel = tok.model;
        }
      }

      if (bestModel.isNotEmpty && bestModel != pin.detectedModel) {
        updated.add(
          LampPin(
            id: pin.id,
            pdfName: pin.pdfName,
            pageIndex: pin.pageIndex,
            rawId: pin.rawId,
            currentId: pin.currentId,
            idl: pin.idl,
            detectedModel: bestModel,
            x0: pin.x0,
            y0: pin.y0,
            x1: pin.x1,
            y1: pin.y1,
            pageWidth: pin.pageWidth,
            pageHeight: pin.pageHeight,
            isManualPin: pin.isManualPin,
          ),
        );
      } else {
        updated.add(pin);
      }
    }
    return updated;
  }
}
