import 'dart:io';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import '../models/lamp_record.dart';
import 'id_utils.dart';
import 'local_db.dart';

class PdfIndexerService {
  /// Wyciąga współrzędne wszystkich numerów opraw (00-15-XXXX-XXXX) ze wszystkich stron pliku PDF.
  /// Działa na dokładnie tych samych czystych planach wektorowych co C_aplikacja_lampy15.py.
  static Future<int> indexPdfFile(String filePath, String pdfName) async {
    final bytes = await File(filePath).readAsBytes();
    final PdfDocument document = PdfDocument(inputBytes: bytes);
    final PdfTextExtractor extractor = PdfTextExtractor(document);

    final List<LampPin> extractedPins = [];
    final idRegex = RegExp(r'^00-15-[0-9A-F]{4}-[0-9A-F]{4}$', caseSensitive: false);

    for (int pageIdx = 0; pageIdx < document.pages.count; pageIdx++) {
      final page = document.pages[pageIdx];
      final pageW = page.size.width;
      final pageH = page.size.height;

      final List<TextLine> lines = extractor.extractTextLines(startPageIndex: pageIdx, endPageIndex: pageIdx);
      final Set<String> seenOnPage = {};

      for (final line in lines) {
        for (final word in line.wordCollection) {
          final raw = word.text.trim();
          if (idRegex.hasMatch(raw)) {
            final norm = IdUtils.formatMacId(raw);
            final locKey = '${(word.bounds.left / 2).round()}_${(word.bounds.top / 2).round()}_${norm.toLowerCase()}';
            if (seenOnPage.contains(locKey)) continue;
            seenOnPage.add(locKey);

            extractedPins.add(
              LampPin(
                pdfName: pdfName,
                pageIndex: pageIdx,
                rawId: norm,
                currentId: '',
                x0: word.bounds.left,
                y0: word.bounds.top,
                x1: word.bounds.right,
                y1: word.bounds.bottom,
                pageWidth: pageW,
                pageHeight: pageH,
                isManualPin: false,
              ),
            );
          }
        }
      }
    }

    document.dispose();
    await LocalDb.instance.replacePinsForPdf(pdfName, extractedPins);
    return extractedPins.length;
  }
}
