import 'package:flutter_test/flutter_test.dart';
import 'package:lampy_audyt/models/lamp_record.dart';
import 'package:lampy_audyt/services/duplicates.dart';

void main() {
  LampPin makePin({
    String pdfName = 'E-01_Parter.pdf',
    String rawId = '00-15-AAAA-0001',
    double x = 100,
    double y = 200,
  }) {
    return LampPin(
      pdfName: pdfName,
      pageIndex: 0,
      rawId: rawId,
      currentId: '',
      x0: x - 10,
      y0: y - 5,
      x1: x + 10,
      y1: y + 5,
      pageWidth: 1000,
      pageHeight: 800,
    );
  }

  group('isFieldReplaced (duplicates.dart)', () {
    test('zwraca false gdy brak statusów dla danego numeru', () {
      final pin = makePin(rawId: '00-15-AAAA-0001');
      final statuses = [
        LampStatus(idl: '1', baseId: '00-15-BBBB-0002', coordsRaw: 'E01:100,200'),
      ];

      expect(isFieldReplaced(pin, statuses), isFalse);
    });

    test('zwraca true gdy wszystkie wiersze numeru mają niepuste współrzędne', () {
      final pin = makePin(pdfName: 'E-01_Parter.pdf', rawId: '00-15-AAAA-0001', x: 100, y: 200);
      final statuses = [
        LampStatus(idl: '1', baseId: '00-15-AAAA-0001', coordsRaw: 'E01:500,600'),
        LampStatus(idl: '2', baseId: '00-15-AAAA-0001', coordsRaw: 'E02:700,800'),
      ];

      expect(isFieldReplaced(pin, statuses), isTrue);
    });

    test('zwraca true gdy przynajmniej jeden wiersz ma punkt w promieniu < 10 na tym samym rzucie', () {
      final pin = makePin(pdfName: 'E-01_Parter.pdf', rawId: '00-15-AAAA-0001', x: 100, y: 200);
      final statuses = [
        LampStatus(idl: '1', baseId: '00-15-AAAA-0001', coordsRaw: 'E01:106,207'), // dist = sqrt(85) ≈ 9.22
        LampStatus(idl: '2', baseId: '00-15-AAAA-0001', coordsRaw: ''),
      ];

      expect(isFieldReplaced(pin, statuses), isTrue);
    });

    test('zwraca false gdy punkt jest dalej niż 10 lub na innym rzucie (i nie wszystkie wiersze mają współrzędne)', () {
      final pin = makePin(pdfName: 'E-01_Parter.pdf', rawId: '00-15-AAAA-0001', x: 100, y: 200);
      final statusesFar = [
        LampStatus(idl: '1', baseId: '00-15-AAAA-0001', coordsRaw: 'E01:115,200'),
        LampStatus(idl: '2', baseId: '00-15-AAAA-0001', coordsRaw: ''),
      ];
      final statusesOtherPlan = [
        LampStatus(idl: '1', baseId: '00-15-AAAA-0001', coordsRaw: 'E02:100,200'),
        LampStatus(idl: '2', baseId: '00-15-AAAA-0001', coordsRaw: ''),
      ];

      expect(isFieldReplaced(pin, statusesFar), isFalse);
      expect(isFieldReplaced(pin, statusesOtherPlan), isFalse);
    });

    test('ignoruje wpisy isOutOfBase przy ocenie zastąpienia pola PDF', () {
      final pin = makePin(pdfName: 'E-01_Parter.pdf', rawId: '00-15-AAAA-0001', x: 100, y: 200);
      final statuses = [
        LampStatus(
          idl: 'TMP-1',
          baseId: '00-15-AAAA-0001',
          coordsRaw: 'E01:100,200',
          isOutOfBase: true,
        ),
      ];

      expect(isFieldReplaced(pin, statuses), isFalse);
    });

    test('normalizuje myślniki, wielkość liter oraz O->0 przy dopasowaniu', () {
      final pin = makePin(rawId: '00-15-aaao-0001', x: 100, y: 200);
      final statuses = [
        LampStatus(idl: '10', baseId: '0015AAA00001', coordsRaw: 'E01:100,200'),
      ];

      expect(isFieldReplaced(pin, statuses), isTrue);
    });

    test('wykrywa błąd przestarzałego cache gdy lista statuses jest mutowana w miejscu', () {
      final pin = makePin(rawId: '00-15-CCCC-0003', x: 50, y: 50);
      final mutableStatuses = <LampStatus>[];

      // Pierwsze wywołanie cachuje pustą mapę dla tej instancji listy.
      expect(isFieldReplaced(pin, mutableStatuses), isFalse);

      // Dodajemy status do tej samej instancji listy.
      mutableStatuses.add(
        LampStatus(idl: '99', baseId: '00-15-CCCC-0003', coordsRaw: 'E01:50,50'),
      );

      // Poprawny wynik powinien być true, ale cache oparty na identical() zwraca false.
      expect(
        isFieldReplaced(pin, mutableStatuses),
        isTrue,
        reason: 'Po modyfikacji tej samej instancji listy isFieldReplaced używa przestarzałego cache (_indexedFor).',
      );
    });
  });
}
