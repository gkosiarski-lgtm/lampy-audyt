import 'dart:io';
import 'dart:isolate';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import '../models/lamp_record.dart';
import 'id_utils.dart';
import 'local_db.dart';

typedef PinRawMap = Map<String, dynamic>;

class PdfIndexerService {
  static ({double x, double y}) _rotatePoint({
    required double x,
    required double y,
    required double rawW,
    required double rawH,
    required PdfPageRotateAngle rotation,
  }) {
    switch (rotation) {
      case PdfPageRotateAngle.rotateAngle90:
        return (x: rawH - y, y: x);
      case PdfPageRotateAngle.rotateAngle180:
        return (x: rawW - x, y: rawH - y);
      case PdfPageRotateAngle.rotateAngle270:
        return (x: y, y: rawW - x);
      case PdfPageRotateAngle.rotateAngle0:
        return (x: x, y: y);
    }
  }

  static ({double w, double h}) _rotatedPageSize({
    required double rawW,
    required double rawH,
    required PdfPageRotateAngle rotation,
  }) {
    switch (rotation) {
      case PdfPageRotateAngle.rotateAngle90:
      case PdfPageRotateAngle.rotateAngle270:
        return (w: rawH, h: rawW);
      case PdfPageRotateAngle.rotateAngle0:
      case PdfPageRotateAngle.rotateAngle180:
        return (w: rawW, h: rawH);
    }
  }

  static List<PinRawMap> _extractPinsInBackground(String filePath, String pdfName) {
    final bytes = File(filePath).readAsBytesSync();
    final PdfDocument document = PdfDocument(inputBytes: bytes);
    final PdfTextExtractor extractor = PdfTextExtractor(document);

    final List<PinRawMap> rawPins = [];
    final exactIdRegex = RegExp(r'^00-?15-?[0-9A-F]{4}-?[0-9A-F]{4}$', caseSensitive: false);
    final embeddedIdRegex = RegExp(r'00-?15-?[0-9A-F]{4}-?[0-9A-F]{4}', caseSensitive: false);

    for (int pageIdx = 0; pageIdx < document.pages.count; pageIdx++) {
      final page = document.pages[pageIdx];
      final double rawPageW = page.size.width;
      final double rawPageH = page.size.height;
      final PdfPageRotateAngle rotation = page.rotation;
      final orientedSize = _rotatedPageSize(
        rawW: rawPageW,
        rawH: rawPageH,
        rotation: rotation,
      );

      final List<TextLine> lines = extractor.extractTextLines(startPageIndex: pageIdx, endPageIndex: pageIdx);
      final Set<String> seenOnPage = {};

      void addPinFromBounds({
        required String idValue,
        required double left,
        required double top,
        required double right,
        required double bottom,
      }) {
        final double rawW = (right - left).abs();
        final double rawH = (bottom - top).abs();
        if (rawW == 0 || rawH == 0 || rawW > 450 || rawH > 450) return;

        final p1 = _rotatePoint(
          x: left,
          y: top,
          rawW: rawPageW,
          rawH: rawPageH,
          rotation: rotation,
        );
        final p2 = _rotatePoint(
          x: right,
          y: bottom,
          rawW: rawPageW,
          rawH: rawPageH,
          rotation: rotation,
        );

        const double pad = 1.0;
        final double x0 = ((p1.x < p2.x ? p1.x : p2.x) - pad).clamp(0.0, orientedSize.w);
        final double x1 = ((p1.x > p2.x ? p1.x : p2.x) + pad).clamp(0.0, orientedSize.w);
        final double y0 = ((p1.y < p2.y ? p1.y : p2.y) - pad).clamp(0.0, orientedSize.h);
        final double y1 = ((p1.y > p2.y ? p1.y : p2.y) + pad).clamp(0.0, orientedSize.h);

        final norm = IdUtils.formatMacId(idValue);
        final double cx = (x0 + x1) / 2.0;
        final double cy = (y0 + y1) / 2.0;
        final locKey = '${(cx / 3).round()}_${(cy / 3).round()}_${norm.toLowerCase()}';
        if (seenOnPage.contains(locKey)) return;
        seenOnPage.add(locKey);

        rawPins.add({
          'pdf_name': pdfName,
          'page_index': pageIdx,
          'raw_id': norm,
          'current_id': '',
          'x0': x0,
          'y0': y0,
          'x1': x1,
          'y1': y1,
          'page_width': orientedSize.w,
          'page_height': orientedSize.h,
          'is_manual_pin': 0,
        });
      }

      for (final line in lines) {
        final String lineText = line.text.trim();
        if (lineText.isEmpty) continue;

        bool matchedAnyWord = false;

        for (final word in line.wordCollection) {
          final raw = word.text.trim();
          if (exactIdRegex.hasMatch(raw)) {
            matchedAnyWord = true;
            addPinFromBounds(
              idValue: raw,
              left: word.bounds.left,
              top: word.bounds.top,
              right: word.bounds.right,
              bottom: word.bounds.bottom,
            );
          }
        }

        if (!matchedAnyWord && embeddedIdRegex.hasMatch(lineText)) {
          final match = embeddedIdRegex.firstMatch(lineText);
          final token = match?.group(0);
          if (token != null) {
            addPinFromBounds(
              idValue: token,
              left: line.bounds.left,
              top: line.bounds.top,
              right: line.bounds.right,
              bottom: line.bounds.bottom,
            );
          }
        }
      }
    }

    document.dispose();
    return rawPins;
  }

  static Future<int> indexPdfFile(String filePath, String pdfName) async {
    final rawMaps = await Isolate.run(() => _extractPinsInBackground(filePath, pdfName));
    final extractedPins = rawMaps.map((m) => LampPin.fromMap(m)).toList();
    await LocalDb.instance.replacePinsForPdf(pdfName, extractedPins);
    return extractedPins.length;
  }
}
