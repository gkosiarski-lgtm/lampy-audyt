import 'dart:io';
import 'dart:isolate';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import '../models/lamp_record.dart';
import 'id_utils.dart';
import 'local_db.dart';

typedef PinRawMap = Map<String, dynamic>;

class PdfIndexerService {
  static List<PinRawMap> _extractPinsInBackground(String filePath, String pdfName) {
    final bytes = File(filePath).readAsBytesSync();
    final PdfDocument document = PdfDocument(inputBytes: bytes);
    final PdfTextExtractor extractor = PdfTextExtractor(document);

    final List<PinRawMap> rawPins = [];
    final idRegex = RegExp(r'^00-15-[0-9A-F]{4}-[0-9A-F]{4}$', caseSensitive: false);

    for (int pageIdx = 0; pageIdx < document.pages.count; pageIdx++) {
      final page = document.pages[pageIdx];
      final double pageW = page.size.width;
      final double pageH = page.size.height;

      final List<TextLine> lines = extractor.extractTextLines(startPageIndex: pageIdx, endPageIndex: pageIdx);
      final Set<String> seenOnPage = {};

      for (final line in lines) {
        for (final word in line.wordCollection) {
          final raw = word.text.trim();
          if (idRegex.hasMatch(raw)) {
            final norm = IdUtils.formatMacId(raw);
            final double rawW = word.bounds.width;
            final double rawH = word.bounds.height;

            // Odrzucamy uszkodzone, wielkie prostokąty graniczne z PDF CAD
            if (rawW > 180 || rawH > 180) continue;

            final double cx = (word.bounds.left + word.bounds.right) / 2.0;
            final double cy = (word.bounds.top + word.bounds.bottom) / 2.0;
            final bool isVertical = rawH > rawW * 1.2;

            // Zachowujemy rzeczywisty rozmiar etykiety z ograniczeniem do bezpiecznego przedziału
            final double finalW = isVertical
                ? rawW.clamp(4.0, 12.0)
                : rawW.clamp(14.0, 48.0);
            final double finalH = isVertical
                ? rawH.clamp(14.0, 48.0)
                : rawH.clamp(4.0, 12.0);

            final double x0 = cx - (finalW / 2.0);
            final double y0 = cy - (finalH / 2.0);
            final double x1 = cx + (finalW / 2.0);
            final double y1 = cy + (finalH / 2.0);

            final locKey = '${(cx / 3).round()}_${(cy / 3).round()}_${norm.toLowerCase()}';
            if (seenOnPage.contains(locKey)) continue;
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
              'page_width': pageW,
              'page_height': pageH,
              'is_manual_pin': 0,
            });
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
