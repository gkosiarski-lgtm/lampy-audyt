import 'dart:io';
import 'dart:isolate';
import 'dart:ui';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import '../models/lamp_record.dart';
import 'id_utils.dart';
import 'local_db.dart';

class PdfIndexerService {
  static List> _extractPinsInBackground(String filePath, String pdfName) {
    final bytes = File(filePath).readAsBytesSync();
    final PdfDocument document = PdfDocument(inputBytes: bytes);
    final PdfTextExtractor extractor = PdfTextExtractor(document);

    final List> rawPins = [];
    final idRegex = RegExp(r'^00-15-[0-9A-F]{4}-[0-9A-F]{4}$', caseSensitive: false);

    for (int pageIdx = 0; pageIdx < document.pages.count; pageIdx++) {
      final page = document.pages[pageIdx];

      final Rect crop = page.cropBox;
      final double offsetX = crop.width > 0 ? crop.left : 0.0;
      final double offsetY = crop.height > 0 ? crop.top : 0.0;
      final double pageW = crop.width > 0 ? crop.width : page.size.width;
      final double pageH = crop.height > 0 ? crop.height : page.size.height;

      final List<TextLine> lines = extractor.extractTextLines(startPageIndex: pageIdx, endPageIndex: pageIdx);
      final Set<String> seenOnPage = {};

      for (final line in lines) {
        for (final word in line.wordCollection) {
          final raw = word.text.trim();
          if (idRegex.hasMatch(raw)) {
            final norm = IdUtils.formatMacId(raw);
            final double x0 = word.bounds.left - offsetX;
            final double y0 = word.bounds.top - offsetY;
            final double x1 = word.bounds.right - offsetX;
            final double y1 = word.bounds.bottom - offsetY;

            final locKey = '${(x0 / 2).round()}_${(y0 / 2).round()}_${norm.toLowerCase()}';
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

  /// Wyciąga współrzędne wszystkich numerów opraw w osobnym wątku (Isolate),
  /// dzięki czemu interfejs użytkownika nigdy się nie zawiesza.
  static Future<int> indexPdfFile(String filePath, String pdfName) async {
    final rawMaps = await Isolate.run(() => _extractPinsInBackground(filePath, pdfName));
    final extractedPins = rawMaps.map((m) => LampPin.fromMap(m)).toList();
    await LocalDb.instance.replacePinsForPdf(pdfName, extractedPins);
    return extractedPins.length;
  }
}
