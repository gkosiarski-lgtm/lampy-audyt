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
    final exactIdRegex = RegExp(r'^00-?15-?[0-9A-F]{4}-?[0-9A-F]{4}$', caseSensitive: false);
    final embeddedIdRegex = RegExp(r'00-?15-?[0-9A-F]{4}-?[0-9A-F]{4}', caseSensitive: false);

    for (int pageIdx = 0; pageIdx < document.pages.count; pageIdx++) {
      final page = document.pages[pageIdx];
      final double pageW = page.size.width;
      final double pageH = page.size.height;

      final List<TextLine> lines = extractor.extractTextLines(startPageIndex: pageIdx, endPageIndex: pageIdx);
      final Set<String> seenOnPage = {};

      for (final line in lines) {
        final String lineText = line.text.trim();
        if (lineText.isEmpty) continue;

        bool matchedAnyWord = false;

        for (final word in line.wordCollection) {
          final raw = word.text.trim();
          if (exactIdRegex.hasMatch(raw)) {
            matchedAnyWord = true;
            final norm = IdUtils.formatMacId(raw);
            final double rawW = word.bounds.width;
            final double rawH = word.bounds.height;

            if (rawW > 450 || rawH > 450) continue;

            final double cx = (word.bounds.left + word.bounds.right) / 2.0;
            final double cy = (word.bounds.top + word.bounds.bottom) / 2.0;
            final bool isVertical = rawH > rawW * 1.15;

            final double finalW = isVertical
                ? rawW.clamp(4.0, 24.0)
                : rawW.clamp(14.0, 80.0);
            final double finalH = isVertical
                ? rawH.clamp(14.0, 80.0)
                : rawH.clamp(4.0, 24.0);

            final locKey = '${(cx / 3).round()}_${(cy / 3).round()}_${norm.toLowerCase()}';
            if (seenOnPage.contains(locKey)) continue;
            seenOnPage.add(locKey);

            rawPins.add({
              'pdf_name': pdfName,
              'page_index': pageIdx,
              'raw_id': norm,
              'current_id': '',
              'x0': cx - (finalW / 2.0),
              'y0': cy - (finalH / 2.0),
              'x1': cx + (finalW / 2.0),
              'y1': cy + (finalH / 2.0),
              'page_width': pageW,
              'page_height': pageH,
              'is_manual_pin': 0,
            });
          }
        }

        // Awaryjnie sprawdzamy całą linię (np. gdy numer jest sklejony z innym napisem)
        if (!matchedAnyWord && embeddedIdRegex.hasMatch(lineText)) {
          final double rawW = line.bounds.width;
          final double rawH = line.bounds.height;
          if (rawW <= 450 && rawH <= 450) {
            for (final m in embeddedIdRegex.allMatches(lineText)) {
              final token = m.group(0);
              if (token == null) continue;
              final norm = IdUtils.formatMacId(token);
              final double cx = (line.bounds.left + line.bounds.right) / 2.0;
              final double cy = (line.bounds.top + line.bounds.bottom) / 2.0;
              final bool isVertical = rawH > rawW * 1.15;

              final double finalW = isVertical
                  ? rawW.clamp(4.0, 24.0)
                  : rawW.clamp(14.0, 80.0);
              final double finalH = isVertical
                  ? rawH.clamp(14.0, 80.0)
                  : rawH.clamp(4.0, 24.0);

              final locKey = '${(cx / 3).round()}_${(cy / 3).round()}_${norm.toLowerCase()}';
              if (seenOnPage.contains(locKey)) continue;
              seenOnPage.add(locKey);

              rawPins.add({
                'pdf_name': pdfName,
                'page_index': pageIdx,
                'raw_id': norm,
                'current_id': '',
                'x0': cx - (finalW / 2.0),
                'y0': cy - (finalH / 2.0),
                'x1': cx + (finalW / 2.0),
                'y1': cy + (finalH / 2.0),
                'page_width': pageW,
                'page_height': pageH,
                'is_manual_pin': 0,
              });
            }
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
