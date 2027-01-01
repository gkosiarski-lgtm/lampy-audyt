import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:lampy_audyt/models/lamp_record.dart';
import 'package:lampy_audyt/services/local_db.dart';
import 'package:lampy_audyt/widgets/lamp_action_sheet.dart';

import 'test_mocks.dart';

void main() {
  final env = AuditTestEnv();

  LampPin makePin({
    int? id = 1,
    String pdfName = 'E-01_Parter.pdf',
    String rawId = '00-15-AAAA-0001',
    String currentId = '',
    String idl = '10',
    double x = 100,
    double y = 200,
    bool isManualPin = false,
    String detectedModel = 'Q1',
  }) {
    return LampPin(
      id: id,
      pdfName: pdfName,
      pageIndex: 0,
      rawId: rawId,
      currentId: currentId,
      detectedModel: detectedModel,
      idl: idl,
      x0: x - 15,
      y0: y - 8,
      x1: x + 15,
      y1: y + 8,
      pageWidth: 1000,
      pageHeight: 800,
      isManualPin: isManualPin,
    );
  }

  Future<void> pumpSheet(
    WidgetTester tester, {
    required LampPin pin,
    LampStatus? existingStatus,
    List<LampPin> pagePins = const [],
    Map<String, LampStatus> allStatuses = const {},
    List<LampPin> duplicateGroupPins = const [],
    bool addNewExcelRowMode = false,
    void Function(LampActionSheetResult?)? onResult,
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                final res = await showModalBottomSheet<LampActionSheetResult>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => LampActionSheet(
                    pin: pin,
                    existingStatus: existingStatus,
                    pagePins: pagePins,
                    allStatuses: allStatuses,
                    duplicateGroupPins: duplicateGroupPins,
                    addNewExcelRowMode: addNewExcelRowMode,
                  ),
                );
                onResult?.call(res);
              },
              child: const Text('OPEN_SHEET'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('OPEN_SHEET'));
    await tester.pumpAndSettle();
  }

  setUp(() async {
    await env.setUp(
      prefs: {
        'author_name': 'Jan Audytor',
        'lamp_number_mask': 'xx-xx-xxxx-xxxx',
      },
    );
  });

  tearDown(() async {
    await env.tearDown();
  });

  group('LampActionSheet - renderowanie formularza', () {
    testWidgets('renderuje podstawowe pola, status „Nie zapisano” dla nowej oprawy i przycisk zapisu', (tester) async {
      await pumpSheet(tester, pin: makePin());

      expect(find.text('Oprawa:'), findsOneWidget);
      expect(find.text('00-15-AAAA-0001'), findsNWidgets(2)); // badge + pole tekstowe
      expect(find.text('Nie zapisano'), findsOneWidget);
      expect(find.text('E-01_Parter.pdf'), findsOneWidget);
      expect(find.text('Wymiana baterii (Ost.Wym.Bat.)'), findsOneWidget);
      expect(find.text('Wymiana modułu (Ost.Wym. Mod.)'), findsOneWidget);
      expect(find.text('Lampa usunięta / zdemontowana'), findsOneWidget);
      expect(find.text('Zaktualizuj / przenieś współrzędne PDF'), findsOneWidget);
      expect(find.text('Uwagi'), findsOneWidget);
      expect(find.text('Zrób zdjęcie'), findsOneWidget);
      expect(find.text('ZAPISZ DO KOLEJKI / SYNC'), findsOneWidget);
    });

    testWidgets('renderuje etykietę „Zapisano w bazie” i sufiks _BM gdy zapisano baterię i moduł', (tester) async {
      final st = LampStatus(
        idl: '10',
        baseId: '00-15-AAAA-0001',
        hasBattery: true,
        batteryCapacity: '8000mAh',
        batteryTech: 'NiMH',
        hasModule: true,
        moduleSpec: '6W',
      );
      await pumpSheet(tester, pin: makePin(), existingStatus: st);

      expect(find.text('Zapisano w bazie'), findsOneWidget);
      expect(find.text('00-15-AAAA-0001_BM'), findsOneWidget);
      expect(find.text('Pojemność baterii (np. 8000mAh)'), findsOneWidget);
      expect(find.text('Technologia baterii (np. NiMH)'), findsOneWidget);
      expect(find.text('Moc / specyfikacja modułu (np. 3W)'), findsOneWidget);
    });

    testWidgets('rozróżnia baner „Duplikat na planie” od „Oprawa na dwóch rzutach”', (tester) async {
      final p1 = makePin(id: 1, pdfName: 'E-01.pdf', x: 100, y: 100);
      final p2SamePdf = makePin(id: 2, pdfName: 'E-01.pdf', x: 300, y: 300);

      await pumpSheet(tester, pin: p1, duplicateGroupPins: [p1, p2SamePdf]);
      expect(find.text('Duplikat na planie: 1 / 2'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      final p2OtherPdf = makePin(id: 2, pdfName: 'E-02.pdf', x: 300, y: 300);
      await pumpSheet(tester, pin: p1, duplicateGroupPins: [p1, p2OtherPdf]);
      expect(find.text('Oprawa na dwóch rzutach: 1 / 2'), findsOneWidget);
    });

    testWidgets('odznaczenie zapisanej baterii otwiera dialog potwierdzenia wyczyszczenia', (tester) async {
      final st = LampStatus(
        idl: '10',
        baseId: '00-15-AAAA-0001',
        hasBattery: true,
        batteryCapacity: '1500mAh',
        batteryTech: 'NiMH',
      );
      await pumpSheet(tester, pin: makePin(), existingStatus: st);

      await tester.tap(find.text('Wymiana baterii (Ost.Wym.Bat.)'));
      await tester.pumpAndSettle();

      expect(find.text('Wyczyścić dane baterii?'), findsOneWidget);
      await tester.tap(find.text('Tak, wyczyść'));
      await tester.pumpAndSettle();

      expect(find.text('Pojemność baterii (np. 8000mAh)'), findsNothing);
    });
  });

  group('LampActionSheet - zapis audytu, aparat i dialog duplikatów', () {
    testWidgets('zapisuje audyt baterii, uwagi i zdjęcie z zamockowanego aparatu do bazy i kolejki', (tester) async {
      final camFile = createTinyTestImage(env.tempDir, 'camera_shot.jpg');
      env.imagePicker.nextImage = XFile(camFile.path);

      LampActionSheetResult? result;
      await pumpSheet(tester, pin: makePin(), onResult: (r) => result = r);

      // Zaznacz wymianę baterii i wybierz chip pojemności
      await tester.tap(find.text('Wymiana baterii (Ost.Wym.Bat.)'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, '8000mAh'));
      await tester.pumpAndSettle();

      // Wpisz uwagę
      await tester.enterText(
        find.widgetWithText(TextField, 'Uwagi'),
        'Testowa uwaga audytowa',
      );
      await tester.pumpAndSettle();

      // Nowe zdjęcie baterii (zamockowany ImagePicker; rzeczywiste File.copy wymaga runAsync w FakeAsync)
      await tester.ensureVisible(find.text('Zrób zdjęcie'));
      await tester.tap(find.text('Zrób zdjęcie'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(env.imagePicker.calls, 1);
      expect(env.imagePicker.lastSource, ImageSource.camera);
      expect(find.textContaining('Nowe zdjęcie:'), findsOneWidget);

      // Zapisz formularz i potwierdz model oprawy w nowym oknie przypomnienia
      await tester.ensureVisible(find.text('ZAPISZ DO KOLEJKI / SYNC'));
      await tester.tap(find.text('ZAPISZ DO KOLEJKI / SYNC'));
      await tester.pumpAndSettle();
      if (find.text('Potwierdź model').evaluate().isNotEmpty) {
        await tester.tap(find.text('Potwierdź model'));
        await tester.pumpAndSettle();
      }

      expect(result, isNotNull);
      expect(result!.saved, isTrue);
      expect(result!.hasBattery, isTrue);
      expect(result!.batteryCapacity, '8000mAh');
      expect(result!.batteryTech, 'NiMH'); // domyślne dla 8000mAh
      expect(result!.comment, 'Testowa uwaga audytowa');
      expect(result!.photoLocalPath, isNotNull);

      final savedStatus = await LocalDb.instance.getStatusByIdl('10');
      expect(savedStatus, isNotNull);
      expect(savedStatus!.batteryCapacity, '8000mAh');
      expect(savedStatus.comment, 'Testowa uwaga audytowa');

      final queue = await LocalDb.instance.getPendingQueue();
      expect(queue, hasLength(1));
      expect(queue.first.idl, '10');
      expect(queue.first.batteryCapacity, '8000mAh');
      expect(queue.first.photoFileName, isNotEmpty);
    });

    testWidgets('wykrywa duplikat numeru na planie i pozwala wybrać „Pokaż oba na planie”', (tester) async {
      final currentPin = makePin(id: 1, rawId: '00-15-AAAA-0001');
      final otherPin = makePin(id: 2, rawId: '00-15-BBBB-0002', idl: '20', x: 400, y: 400);

      LampActionSheetResult? result;
      await pumpSheet(
        tester,
        pin: currentPin,
        pagePins: [currentPin, otherPin],
        onResult: (r) => result = r,
      );

      // Zmień numer aktualnej oprawy na numer należący do otherPin
      await tester.enterText(
        find.widgetWithText(TextField, 'Aktualny numer oprawy (np. po wymianie)'),
        '00-15-BBBB-0002',
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('ZAPISZ DO KOLEJKI / SYNC'));
      await tester.tap(find.text('ZAPISZ DO KOLEJKI / SYNC'));
      await tester.pumpAndSettle();

      expect(find.text('Numer należy już do innej oprawy'), findsOneWidget);
      await tester.tap(find.text('Pokaż oba na planie'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.saved, isFalse);
      expect(result!.conflictQueryId, '00-15-BBBB-0002');
      expect(result!.showConflictingPinsOnMap, hasLength(2));
    });

    testWidgets('wykrywa duplikat w bazie i pozwala zapisać mimo to', (tester) async {
      final currentPin = makePin(id: 1, rawId: '00-15-AAAA-0001');
      final otherStatus = LampStatus(idl: '99', baseId: '00-15-CCCC-0003');

      LampActionSheetResult? result;
      await pumpSheet(
        tester,
        pin: currentPin,
        allStatuses: {'idl:99': otherStatus},
        onResult: (r) => result = r,
      );

      await tester.enterText(
        find.widgetWithText(TextField, 'Aktualny numer oprawy (np. po wymianie)'),
        '00-15-CCCC-0003',
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('ZAPISZ DO KOLEJKI / SYNC'));
      await tester.tap(find.text('ZAPISZ DO KOLEJKI / SYNC'));
      await tester.pumpAndSettle();

      expect(find.text('Numer należy już do innej oprawy'), findsOneWidget);
      await tester.tap(find.text('Zapisz mimo to'));
      await tester.pumpAndSettle();
      if (find.text('Potwierdź model').evaluate().isNotEmpty) {
        await tester.tap(find.text('Potwierdź model'));
        await tester.pumpAndSettle();
      }
      if (find.text('Potwierdź model').evaluate().isNotEmpty) {
        await tester.tap(find.text('Potwierdź model'));
        await tester.pumpAndSettle();
      }

      expect(result, isNotNull);
      expect(result!.saved, isTrue);
      expect(result!.selectedActualId, '00-15-CCCC-0003');
    });
  });
}
