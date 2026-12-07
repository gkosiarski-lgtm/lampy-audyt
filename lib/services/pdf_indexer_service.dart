import 'dart:io';
import 'dart:isolate';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import '../models/lamp_record.dart';
import 'id_utils.dart';
import 'local_db.dart';

typedef PinRawMap = Map<String, dynamic>;

class PdfIndexerService {
  static const double defaultOffsetX = 2.5;
  static const double defaultOffsetY = -16.0;

  static List<PinRawMap> _extractPinsInBackground({
    required String filePath,
    required String pdfName,
    required double offsetX,
    required double offsetY,
  }) {
    final bytes = File(filePath).readAsBytesSync();
    final PdfDocument document = PdfDocument(inputBytes: bytes);
    final PdfTextExtractor extractor = PdfTextExtractor(document);

    final List<PinRawMap> rawPins = [];
    final idRegex = RegExp(r'00-?15-?[0-9A-F]{4}-?[0-9A-F]{4}', caseSensitive: false);

    for (int pageIdx = 0; pageIdx < document.pages.count; pageIdx++) {
      final page = document.pages[pageIdx];
      final double pageW = page.size.width;
      final double pageH = page.size.height;

      final List<TextLine> lines = extractor.extractTextLines(startPageIndex: pageIdx, endPageIndex: pageIdx);
      final Set<String> doneLocs = {};

      for (final line in lines) {
        for (final word in line.wordCollection) {
          final rawTxt = word.text.trim();
          if (rawTxt.isEmpty) continue;

          final match = idRegex.firstMatch(rawTxt);
          if (match == null) continue;

          final double x0 = word.bounds.left + offsetX;
          final double y0 = word.bounds.top + offsetY;
          final double x1 = word.bounds.right + offsetX;
          final double y1 = word.bounds.bottom + offsetY;

          final double wBox = (x1 - x0).abs();
          final double hBox = (y1 - y0).abs();
          if (wBox == 0 || hBox == 0 || wBox > 450 || hBox > 450) continue;

          final String norm = IdUtils.formatMacId(match.group(0)!);
          final String locKey = '${(x0 / 2.0).round()}_${(y0 / 2.0).round()}_${norm.toLowerCase()}';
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
            'raw_id': norm,
            'current_id': '',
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
  }) async {
    final rawMaps = await Isolate.run(
      () => _extractPinsInBackground(
        filePath: filePath,
        pdfName: pdfName,
        offsetX: offsetX,
        offsetY: offsetY,
      ),
    );
    final extractedPins = rawMaps.map((m) => LampPin.fromMap(m)).toList();
    await LocalDb.instance.replacePinsForPdf(pdfName, extractedPins);
    return extractedPins.length;
  }
}
