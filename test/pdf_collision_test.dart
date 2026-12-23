import 'package:flutter_test/flutter_test.dart';
import 'package:lampy_audyt/models/lamp_record.dart';
import 'package:lampy_audyt/services/duplicates.dart';

LampPin _makePin({
  required String rawId,
  required String pdfName,
  required int pageIndex,
  required double x,
  required double y,
  bool isManualPin = false,
}) {
  return LampPin(
    rawId: rawId,
    currentId: rawId,
    pdfName: pdfName,
    pageIndex: pageIndex,
    pageWidth: 1000.0,
    pageHeight: 1000.0,
    x0: x - 4,
    y0: y - 4,
    x1: x + 4,
    y1: y + 4,
    isManualPin: isManualPin,
  );
}

void main() {
  group('Punkt 2: kolizje z indeksowania PDF', () {
    test('pomija okno duplikatu dla dwóch auto-pinów blisko siebie na tym samym planie', () {
      final a = _makePin(rawId: 'E-01/05', pdfName: 'E-01_parter.pdf', pageIndex: 0, x: 120, y: 300);
      final b = _makePin(rawId: 'e-01/05', pdfName: 'E-01_parter.pdf', pageIndex: 0, x: 126, y: 304);

      expect(isSamePdfIndexingCollision(a, b), isTrue);
      expect(shouldSuppressDuplicateDialog(a, b), isTrue);
    });

    test('nie pomija okna duplikatu, gdy piny są oddalone ponad próg', () {
      final a = _makePin(rawId: 'E-01/05', pdfName: 'E-01_parter.pdf', pageIndex: 0, x: 120, y: 300);
      final b = _makePin(rawId: 'E-01/05', pdfName: 'E-01_parter.pdf', pageIndex: 0, x: 220, y: 300);

      expect(isSamePdfIndexingCollision(a, b), isFalse);
      expect(shouldSuppressDuplicateDialog(a, b), isFalse);
    });

    test('nie pomija okna duplikatu dla różnych stron / planów', () {
      final a = _makePin(rawId: 'E-01/05', pdfName: 'E-01_parter.pdf', pageIndex: 0, x: 120, y: 300);
      final b = _makePin(rawId: 'E-01/05', pdfName: 'E-02_pietro.pdf', pageIndex: 1, x: 121, y: 301);

      expect(isSamePdfIndexingCollision(a, b), isFalse);
      expect(shouldSuppressDuplicateDialog(a, b), isFalse);
    });

    test('nie pomija okna duplikatu, jeśli któryś pin jest ręczny lub bez PDF', () {
      final pdfPin = _makePin(rawId: 'E-01/05', pdfName: 'E-01_parter.pdf', pageIndex: 0, x: 120, y: 300);
      final manualPin = _makePin(
        rawId: 'E-01/05',
        pdfName: 'E-01_parter.pdf',
        pageIndex: 0,
        x: 121,
        y: 301,
        isManualPin: true,
      );
      final noPdfPin = _makePin(rawId: 'E-01/05', pdfName: '', pageIndex: 0, x: 121, y: 301);

      expect(shouldSuppressDuplicateDialog(pdfPin, manualPin), isFalse);
      expect(shouldSuppressDuplicateDialog(pdfPin, noPdfPin), isFalse);
    });

    test('nie pomija okna duplikatu dla różnych numerów', () {
      final a = _makePin(rawId: 'E-01/05', pdfName: 'E-01_parter.pdf', pageIndex: 0, x: 120, y: 300);
      final b = _makePin(rawId: 'E-01/06', pdfName: 'E-01_parter.pdf', pageIndex: 0, x: 121, y: 301);

      expect(isSamePdfIndexingCollision(a, b), isFalse);
    });
  });
}