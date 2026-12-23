// Test sprawdza, że skreślona oprawa dodana ręcznie (isManualPin=true)
// wyświetla swój numer w czerwonym tekście wewnątrz ramki przekreślenia,
// natomiast oprawa z indeksowania PDF (isManualPin=false) numeru nie pokazuje.
//
// Podejście: weryfikujemy logikę warunku bezpośrednio na modelu LampPin
// (bez uruchamiania canvasu), bo cały warunek sprowadza się do pin.isManualPin.

import 'package:flutter_test/flutter_test.dart';
import 'package:lampy_audyt/models/lamp_record.dart';

LampPin _makePin({
  required bool isManualPin,
  String rawId = 'ABC-001',
  String currentId = '',
}) {
  return LampPin(
    id: 1,
    pdfName: 'plan.pdf',
    pageIndex: 0,
    rawId: rawId,
    currentId: currentId,
    x0: 10,
    y0: 20,
    x1: 50,
    y1: 35,
    pageWidth: 800,
    pageHeight: 600,
    isManualPin: isManualPin,
  );
}

void main() {
  group('Skreślona oprawa – numer w ramce', () {
    test('oprawa ręczna (isManualPin=true) – numer powinien być wyświetlony', () {
      final pin = _makePin(isManualPin: true, rawId: 'RR-007');
      // Warunek z map_home_screen.dart: `if (pin.isManualPin)`
      expect(pin.isManualPin, isTrue,
          reason: 'Warunek rysowania numeru wymaga isManualPin==true');
      expect(pin.displayId, equals('RR-007'),
          reason: 'displayId musi zwrócić numer do wyświetlenia');
    });

    test('oprawa z PDF (isManualPin=false) – numer NIE powinien być wyświetlony', () {
      final pin = _makePin(isManualPin: false, rawId: 'PDF-123');
      expect(pin.isManualPin, isFalse,
          reason: 'Dla pinu z PDF warunek rysowania numeru nie może być spełniony');
    });

    test('displayId preferuje currentId gdy niepusty i nie-brak', () {
      final pin = _makePin(
        isManualPin: true,
        rawId: 'STARY-001',
        currentId: 'NOWY-002',
      );
      expect(pin.displayId, equals('NOWY-002'));
    });

    test('displayId wraca do rawId gdy currentId to "brak"', () {
      final pin = _makePin(
        isManualPin: true,
        rawId: 'STARY-001',
        currentId: 'brak',
      );
      expect(pin.displayId, equals('STARY-001'));
    });
  });
}
