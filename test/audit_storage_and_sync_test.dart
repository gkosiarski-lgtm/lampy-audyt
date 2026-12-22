import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lampy_audyt/models/lamp_record.dart';
import 'package:lampy_audyt/services/google_sync_service.dart';
import 'package:lampy_audyt/services/local_db.dart';
import 'package:lampy_audyt/services/photo_service.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'test_mocks.dart';

void main() {
  final env = AuditTestEnv();

  setUp(() async {
    await env.setUp(
      prefs: {
        'base_excel_id': 'sheet-123',
        'base_excel_name': 'Audyt Test',
        'drive_folder_id': 'root-folder-1',
        'photos_folder_id': 'photos-folder-1',
        'author_name': 'Jan Audytor',
      },
    );
  });

  tearDown(() async {
    await env.tearDown();
  });

  group('LocalDb - logika zapisu audytu i kolejki', () {
    test('upsertStatus i getAllStatusesMap zapisują i indeksują po IDL lub baseId', () async {
      await LocalDb.instance.upsertStatus(
        LampStatus(
          idl: '00101',
          baseId: '00-15-AAAA-0001',
          actualId: '00-15-AAAA-0009',
          hasBattery: true,
          batteryCapacity: '8000mAh',
          batteryTech: 'NiMH',
        ),
      );
      await LocalDb.instance.upsertStatus(
        LampStatus(
          idl: '',
          baseId: '00-15-BBBB-0002',
          comment: 'Bez IDL',
        ),
      );

      final map = await LocalDb.instance.getAllStatusesMap();
      expect(map.containsKey('idl:00101'), isTrue);
      expect(map['idl:00101']!.batteryCapacity, '8000mAh');
      expect(map.containsKey('00-15-bbbb-0002'), isTrue);
    });

    test('upsertStatus z IDL pozwala przechowywać dwie różne oprawy o tym samym numerze baseId', () async {
      await LocalDb.instance.upsertStatus(
        LampStatus(idl: '1', baseId: '00-15-AAAA-0001', batteryCapacity: '1500mAh'),
      );
      await LocalDb.instance.upsertStatus(
        LampStatus(idl: '2', baseId: '00-15-AAAA-0001', batteryCapacity: '8000mAh'),
      );

      final s1 = await LocalDb.instance.getStatusByIdl('1');
      final s2 = await LocalDb.instance.getStatusByIdl('2');
      expect(s1?.batteryCapacity, '1500mAh');
      expect(s2?.batteryCapacity, '8000mAh');
    });

    test('enqueueAction scala dwa niezsynchronizowane wpisy dla tego samego IDL zachowując dane baterii i modelu', () async {
      await LocalDb.instance.enqueueAction(
        SyncQueueItem(
          idl: '42',
          baseId: '00-15-AAAA-0001',
          actualId: '',
          lampModel: 'Q1_AXPO',
          hasBattery: true,
          batteryCapacity: '8000mAh',
          batteryTech: 'NiMH',
          hasModule: false,
          comment: 'pierwszy',
          author: 'Jan',
          photoLocalPath: '',
          photoFileName: '',
          isOutOfBase: false,
          pdfName: 'E-01.pdf',
          pageIndex: 0,
          createdAt: '2026-12-22T10:00:00',
        ),
      );
      await LocalDb.instance.enqueueAction(
        SyncQueueItem(
          idl: '42',
          baseId: '00-15-AAAA-0001',
          actualId: '',
          lampModel: '',
          hasBattery: false,
          batteryCapacity: '',
          batteryTech: '',
          hasModule: true,
          moduleSpec: '6W',
          comment: 'drugi',
          author: 'Jan',
          photoLocalPath: '',
          photoFileName: '',
          isOutOfBase: false,
          pdfName: 'E-01.pdf',
          pageIndex: 0,
          createdAt: '2026-12-22T10:05:00',
        ),
      );

      final pending = await LocalDb.instance.getPendingQueue();
      expect(pending, hasLength(1));
      expect(pending.first.lampModel, 'Q1_AXPO');
      expect(pending.first.hasBattery, isTrue);
      expect(pending.first.batteryCapacity, '8000mAh');
      expect(pending.first.hasModule, isTrue);
      expect(pending.first.moduleSpec, '6W');
    });

    test('remapIdl przepisuje tymczasowe IDL w statusach, pinezkach i kolejce', () async {
      await LocalDb.instance.upsertStatus(
        LampStatus(idl: 'TMP-1', baseId: '00-15-AAAA-0005', isOutOfBase: true),
      );
      await LocalDb.instance.insertNewManualPin(
        LampPin(
          pdfName: 'E-01.pdf',
          pageIndex: 0,
          rawId: '00-15-AAAA-0005',
          currentId: '',
          idl: 'TMP-1',
          x0: 10,
          y0: 10,
          x1: 30,
          y1: 20,
          pageWidth: 1000,
          pageHeight: 800,
        ),
      );
      await LocalDb.instance.enqueueAction(
        SyncQueueItem(
          idl: 'TMP-1',
          baseId: '00-15-AAAA-0005',
          actualId: '',
          hasBattery: false,
          batteryCapacity: '',
          hasModule: false,
          comment: '',
          author: 'Jan',
          photoLocalPath: '',
          photoFileName: '',
          isOutOfBase: true,
          addNewExcelRow: true,
          pdfName: 'E-01.pdf',
          pageIndex: 0,
          createdAt: '2026-12-22T10:00:00',
        ),
      );

      await LocalDb.instance.remapIdl('TMP-1', '500');

      expect(LocalDb.idlAliases['TMP-1'], '500');
      expect(await LocalDb.instance.getStatusByIdl('500'), isNotNull);
      expect((await LocalDb.instance.getAllPins()).first.idl, '500');
      expect((await LocalDb.instance.getPendingQueue()).first.idl, '500');
      expect((await LocalDb.instance.getPendingQueue()).first.addNewExcelRow, isFalse);
    });

    test('deleteLampCompletely usuwa wyłącznie wskazaną oprawę gdy numer jest współdzielony przez inny IDL', () async {
      await LocalDb.instance.upsertStatus(LampStatus(idl: '1', baseId: '00-15-AAAA-0001'));
      await LocalDb.instance.upsertStatus(LampStatus(idl: '2', baseId: '00-15-AAAA-0001'));
      await LocalDb.instance.insertNewManualPin(
        LampPin(
          pdfName: 'E-01.pdf',
          pageIndex: 0,
          rawId: '00-15-AAAA-0001',
          currentId: '',
          idl: '1',
          x0: 10,
          y0: 10,
          x1: 30,
          y1: 20,
          pageWidth: 1000,
          pageHeight: 800,
        ),
      );
      await LocalDb.instance.insertNewManualPin(
        LampPin(
          pdfName: 'E-01.pdf',
          pageIndex: 0,
          rawId: '00-15-AAAA-0001',
          currentId: '',
          idl: '2',
          x0: 100,
          y0: 100,
          x1: 120,
          y1: 110,
          pageWidth: 1000,
          pageHeight: 800,
        ),
      );

      await LocalDb.instance.deleteLampCompletely(
        baseId: '00-15-AAAA-0001',
        rawId: '00-15-AAAA-0001',
        idl: '1',
      );

      expect(await LocalDb.instance.getStatusByIdl('1'), isNull);
      expect(await LocalDb.instance.getStatusByIdl('2'), isNotNull);
      final pins = await LocalDb.instance.getAllPins();
      expect(pins, hasLength(1));
      expect(pins.first.idl, '2');
    });

    test('shouldApplyRemoteLww porównuje znaczniki czasu i dirtyLocal', () {
      expect(
        LocalDb.instance.shouldApplyRemoteLww(
          remoteUpdatedAtMs: null,
          localUpdatedAtMs: 100,
        ),
        isFalse,
      );
      expect(
        LocalDb.instance.shouldApplyRemoteLww(
          remoteUpdatedAtMs: 200,
          localUpdatedAtMs: null,
          dirtyLocal: true,
        ),
        isFalse,
      );
      expect(
        LocalDb.instance.shouldApplyRemoteLww(
          remoteUpdatedAtMs: 200,
          localUpdatedAtMs: 100,
        ),
        isTrue,
      );
      expect(
        LocalDb.instance.shouldApplyRemoteLww(
          remoteUpdatedAtMs: 50,
          localUpdatedAtMs: 100,
        ),
        isFalse,
      );
    });

    test('wykrywa błąd getPendingQueueCount: liczy również wpisy już zsynchronizowane (synced = 1)', () async {
      final id = await LocalDb.instance.enqueueAction(
        SyncQueueItem(
          idl: '77',
          baseId: '00-15-AAAA-0077',
          actualId: '',
          hasBattery: true,
          batteryCapacity: '1500mAh',
          hasModule: false,
          comment: '',
          author: 'Jan',
          photoLocalPath: '',
          photoFileName: '',
          isOutOfBase: false,
          pdfName: 'E-01.pdf',
          pageIndex: 0,
          createdAt: '2026-12-22T10:00:00',
        ),
      );
      await LocalDb.instance.markQueueItemVerified(id, '2026-12-22T10:01:00');

      expect(await LocalDb.instance.getPendingCount(), 0);
      expect(
        await LocalDb.instance.getPendingQueueCount(),
        0,
        reason: 'getPendingQueueCount() pomija warunek WHERE synced = 0.',
      );
    });

    test('wykrywa błąd discardQueueForIdl: nie normalizuje wielkości liter argumentu idl', () async {
      await LocalDb.instance.enqueueAction(
        SyncQueueItem(
          idl: 'TMP-ABC',
          baseId: '00-15-AAAA-0088',
          actualId: '',
          hasBattery: false,
          batteryCapacity: '',
          hasModule: false,
          comment: '',
          author: 'Jan',
          photoLocalPath: '',
          photoFileName: '',
          isOutOfBase: true,
          pdfName: 'E-01.pdf',
          pageIndex: 0,
          createdAt: '2026-12-22T10:00:00',
        ),
      );

      await LocalDb.instance.discardQueueForIdl('TMP-ABC');

      expect(
        await LocalDb.instance.getPendingQueue(),
        isEmpty,
        reason: 'discardQueueForIdl() porównuje LOWER(TRIM(idl)) z nieprzekonwertowanym argumentem idl.',
      );
    });

    test('wykrywa błąd findPinByAnyId: ignoruje status usunięcia dla opraw posiadających IDL', () async {
      await LocalDb.instance.upsertStatus(
        LampStatus(
          idl: '10',
          baseId: '00-15-AAAA-0010',
          isDeleted: true,
        ),
      );
      await LocalDb.instance.replacePinsForPdf('E-01.pdf', [
        LampPin(
          pdfName: 'E-01.pdf',
          pageIndex: 0,
          rawId: '00-15-AAAA-0010',
          currentId: '',
          idl: '10',
          x0: 10,
          y0: 10,
          x1: 30,
          y1: 20,
          pageWidth: 1000,
          pageHeight: 800,
        ),
        LampPin(
          pdfName: 'E-01.pdf',
          pageIndex: 0,
          rawId: '00-15-AAAA-0010',
          currentId: '',
          idl: '',
          x0: 500,
          y0: 500,
          x1: 520,
          y1: 510,
          pageWidth: 1000,
          pageHeight: 800,
        ),
      ]);

      final found = await LocalDb.instance.findPinByAnyId('00-15-AAAA-0010');
      // Pierwsza pinezka jest oznaczona jako usunięta (penalty 100000), więc powinna wygrać druga.
      expect(found, isNotNull);
      expect(
        found!.centerX,
        closeTo(510, 1),
        reason: 'findPinByAnyId() szuka statuses[rawId.toLowerCase()], zamiast klucza idl:<idl>.',
      );
    });
  });

  group('GoogleSyncService - logika pomocnicza i synchronizacja z zamockowanym API', () {
    test('parseAllPdfCoords, formatShortCoordEntry, mergeCoordEntries i removeCoordEntry', () {
      final parsed = GoogleSyncService.parseAllPdfCoords('E01:120,340;E02:50.5,60,5');
      expect(parsed, hasLength(2));
      expect(parsed[0].planPrefix, 'E01');
      expect(parsed[0].x, 120);
      expect(parsed[0].y, 340);
      expect(parsed[1].planPrefix, 'E02');
      expect(parsed[1].x, 50.5);
      expect(parsed[1].y, 60.5);

      final short = GoogleSyncService.formatShortCoordEntry('E-01_Parter.pdf', 120.4, 340.6);
      expect(short, 'E01:120,341');

      final merged = GoogleSyncService.mergeCoordEntries('E01:120,341', 'E02:10,20');
      expect(merged, 'E01:120,341;E02:10,20');
      expect(GoogleSyncService.mergeCoordEntries(merged, 'E02:10,20'), merged);

      final removed = GoogleSyncService.removeCoordEntry(merged, '', 'E-01_Parter.pdf', 121, 341);
      expect(removed, 'E02:10,20');
    });

    test('deduplicateRowsForExport scala zduplikowane wiersze i uzupełnia puste komórki', () {
      final rows = [
        ['Rysunek', '00-15-AAAA-0001', '', 'Uwaga 1'],
        ['', '0015aaaa0001', '00-15-AAAA-0009', ''],
        ['E-02.pdf', '00-15-BBBB-0002', '', ''],
      ];

      final out = GoogleSyncService.instance.deduplicateRowsForExport(rows);
      expect(out, hasLength(2));
      expect(out[0][0], 'Rysunek');
      expect(out[0][2], '00-15-AAAA-0009');
      expect(out[0][3], 'Uwaga 1');
    });

    test('extractHumanDateTimeFromText i formatIdl', () {
      expect(GoogleSyncService.extractHumanDateTimeFromText('2026-12-22_143022_lamp.jpg'), '2026-12-22 14:30');
      expect(GoogleSyncService.extractHumanDateTimeFromText('2026-12-22T09:15:00Z'), '2026-12-22 09:15');
      expect(GoogleSyncService.extractHumanDateTimeFromText('raport 2026-12-22 koniec'), '2026-12-22');
      expect(GoogleSyncService.formatIdl(7), '00007');
      expect(GoogleSyncService.formatIdl(-3), '00000');
    });

    test('signInInteractive i setCustomAuthor aktualizują SharedPreferences', () async {
      final acc = await GoogleSyncService.instance.signInInteractive();
      expect(acc?.email, 'audytor@example.com');

      await GoogleSyncService.setCustomAuthor('Marek Serwis');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('author_name'), 'Marek Serwis');

      await GoogleSyncService.setCustomAuthor('');
      expect(prefs.getString('author_name'), 'audytor@example.com');
    });

    test('flushOfflineQueue wysyła zmianę i zdjęcie do zamockowanego Google Sheets i Drive', () async {
      final photoFile = createTinyTestImage(env.tempDir, '2026-12-22_120000_00-15-AAAA-0001.jpg');

      env.googleBackend.reset(
        sheetTitle: 'Arkusz1',
        rows: [
          [
            'IDL',
            'Nazwa rysunku',
            'Stary numer',
            'Aktualny numer',
            'Model oprawy',
            'Ost.Wym.Bat.',
            'Pojemność bat',
            'Technologia bat',
            'Weryfikacja zdjęciowa',
            'Uwagi',
            'Autor',
            'Współrzędne PDF',
          ],
          [
            '10',
            'E-01.pdf',
            '00-15-AAAA-0001',
            '',
            '',
            '',
            '',
            '',
            '',
            '',
            '',
            'E01:100,200',
          ],
        ],
      );

      await LocalDb.instance.enqueueAction(
        SyncQueueItem(
          idl: '10',
          baseId: '00-15-AAAA-0001',
          actualId: '00-15-AAAA-0001',
          lampModel: '8000mAh_Q1_AXPO',
          hasBattery: true,
          batteryCapacity: '8000mAh',
          batteryTech: 'NiMH',
          hasModule: false,
          comment: 'Wymieniona bateria',
          author: 'Jan Audytor',
          photoLocalPath: photoFile.path,
          photoFileName: p.basename(photoFile.path),
          photoTakenAt: '2026-12-22 12:00',
          isOutOfBase: false,
          pdfName: 'E-01.pdf',
          pageIndex: 0,
          createdAt: '2026-12-22T12:00:00',
        ),
      );

      final msg = await GoogleSyncService.instance.flushOfflineQueue();

      expect(msg, contains('Zsynchronizowano'));
      expect(await LocalDb.instance.getPendingCount(), 0);
      expect(env.googleBackend.capturedUploadedFileNames, contains('2026-12-22_120000_00-15-AAAA-0001.jpg'));
      expect(env.googleBackend.sheetRows[1][6], '8000mAh');
      expect(env.googleBackend.sheetRows[1][7], 'NiMH');
      expect(env.googleBackend.sheetRows[1][8], contains('HYPERLINK'));
      expect(env.googleBackend.sheetRows[1][9], 'Wymieniona bateria');
    });

    test('flushOfflineQueue zapisuje błąd w kolejce gdy Google Sheets zwraca HTTP 500', () async {
      env.googleBackend.reset(
        sheetTitle: 'Arkusz1',
        rows: [
          ['IDL', 'Stary numer', 'Aktualny numer', 'Uwagi'],
          ['10', '00-15-AAAA-0001', '', ''],
        ],
      );
      env.googleBackend.failBatchUpdate = true;

      await LocalDb.instance.enqueueAction(
        SyncQueueItem(
          idl: '10',
          baseId: '00-15-AAAA-0001',
          actualId: '',
          hasBattery: false,
          batteryCapacity: '',
          hasModule: false,
          comment: 'Test błędu sieci',
          author: 'Jan',
          photoLocalPath: '',
          photoFileName: '',
          isOutOfBase: false,
          pdfName: 'E-01.pdf',
          pageIndex: 0,
          createdAt: '2026-12-22T12:00:00',
        ),
      );

      await expectLater(
        GoogleSyncService.instance.flushOfflineQueue(),
        throwsA(isA<Exception>()),
      );

      expect(await LocalDb.instance.getPendingCount(), 1);
      expect(await LocalDb.instance.getFailedQueueCount(), 1);
    });

    test('wykrywa błąd pullSheetStateToLocal: pomija pole idl podczas tworzenia LampStatus', () async {
      env.googleBackend.reset(
        sheetTitle: 'Arkusz1',
        rows: [
          ['IDL', 'Nazwa rysunku', 'Stary numer', 'Aktualny numer', 'Współrzędne PDF'],
          ['42', 'E-01.pdf', '00-15-AAAA-0042', '', 'E01:120,240'],
          ['43', 'E-01.pdf', '00-15-AAAA-0042', '', 'E01:300,400'],
        ],
      );

      await GoogleSyncService.instance.pullSheetStateToLocal();

      final s42 = await LocalDb.instance.getStatusByIdl('42');
      final s43 = await LocalDb.instance.getStatusByIdl('43');
      expect(
        s42,
        isNotNull,
        reason: 'pullSheetStateToLocal() nie przekazuje idl: effectiveIdl do konstruktora LampStatus.',
      );
      expect(s43, isNotNull);
    });
  });

  group('PhotoService - stopka i opis zdjęć', () {
    test('formatPhotoCaptionLine formatuje podpis dla oprawy, usuniętej oraz modułu', () {
      expect(
        PhotoService.formatPhotoCaptionLine(
          lampId: '00-15-AAAA-0001',
          capacity: '8000mAh',
          batteryTech: 'NiMH',
          moduleSpec: '6W',
          timestamp: '2026-12-22 10:15',
        ),
        'Oprawa: 00-15-AAAA-0001 | Bat: 8000mAh NiMH | Mod: 6W | Czas 2026-12-22 10:15',
      );
      expect(
        PhotoService.formatPhotoCaptionLine(
          lampId: '00-15-AAAA-0001',
          capacity: '8000mAh',
          isDeleted: true,
          timestamp: '2026-12-22 10:15',
        ),
        'Oprawa: 00-15-AAAA-0001 | STATUS: USUNIETA | Czas 2026-12-22 10:15',
      );
      expect(
        PhotoService.formatPhotoCaptionLine(
          lampId: '00-15-AAAA-0001',
          capacity: '8000mAh',
          moduleSpec: '3W',
          timestamp: '2026-12-22 10:15',
          isModule: true,
        ),
        'Oprawa: 00-15-AAAA-0001 | Mod: 3W | Czas 2026-12-22 10:15',
      );
    });

    test('createPhotoFileWithCaptionBar i savePhotoWithBanner tworzą pliki wynikowe z paskiem', () async {
      final src = createTinyTestImage(env.tempDir, 'src_lamp.jpg', width: 100, height: 80);

      final stamped = await PhotoService.createPhotoFileWithCaptionBar(
        sourcePath: src.path,
        captionLine: 'Oprawa: 00-15-AAAA-0001 | Bat: 8000mAh',
      );
      expect(stamped.existsSync(), isTrue);
      expect(stamped.path, contains('_stamped.jpg'));

      final bannerRes = await PhotoService.savePhotoWithBanner(
        sourcePath: src.path,
        lampId: '00-15-AAAA-0001',
        author: 'Łukasz Żółć',
        capacity: '8000mAh',
        batteryTech: 'NiMH',
        comment: 'Wymiana próbna',
      );
      expect(bannerRes.file.existsSync(), isTrue);
      expect(bannerRes.file.path, contains('zdjecia_audyt'));
      expect(bannerRes.takenAt, matches(RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$')));
    });
  });
}
