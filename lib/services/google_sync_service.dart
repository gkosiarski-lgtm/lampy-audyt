import 'dart:convert';
import 'dart:io';
import 'package:excel/excel.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis_auth/auth_io.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/lamp_record.dart';
import 'id_utils.dart';
import 'local_db.dart';

class GoogleSyncService {
  static final GoogleSyncService instance = GoogleSyncService._init();
  GoogleSyncService._init();

  static const _scopes = [drive.DriveApi.driveScope];

  Future<drive.DriveApi?> _getDriveApi() async {
    final prefs = await SharedPreferences.getInstance();
    final jsonKeyStr = prefs.getString('service_account_json') ?? '';
    if (jsonKeyStr.trim().isEmpty) return null;

    final credentials = ServiceAccountCredentials.fromJson(json.decode(jsonKeyStr));
    final client = await clientViaServiceAccount(credentials, _scopes);
    return drive.DriveApi(client);
  }

  /// Znajduje w folderze Google Drive plik Excela dla dzisiejszego dnia (lub kopiuje najnowszy plik bazowy,
  /// tworząc przyrostowy arkusz dzienny, np. Wymiana_Baterii_2026-12-01.xlsx).
  Future<String?> _ensureDailyExcelFileOnDrive(drive.DriveApi api, String folderId, String baseExcelFileId) async {
    final todayTag = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final dailyName = 'Wymiana_Baterii_$todayTag.xlsx';

    final query = "'$folderId' in parents and name = '$dailyName' and trashed = false";
    final existing = await api.files.list(q: query, $fields: 'files(id, name)');
    if (existing.files != null && existing.files!.isNotEmpty) {
      return existing.files!.first.id;
    }

    if (baseExcelFileId.trim().isEmpty) return null;

    final copiedMeta = drive.File()
      ..name = dailyName
      ..parents = [folderId];
    final copied = await api.files.copy(copiedMeta, baseExcelFileId);
    return copied.id;
  }

  /// Pobiera aktualny stan z Excela na Dysku Google i aktualizuje lokalną mapę (w tym wpisy kolegi).
  Future<String> pullExcelStateToLocal() async {
    final api = await _getDriveApi();
    if (api == null) return 'Brak klucza Google Service Account (tryb lokalny).';

    final prefs = await SharedPreferences.getInstance();
    final folderId = prefs.getString('drive_folder_id') ?? '';
    final baseExcelId = prefs.getString('base_excel_id') ?? '';
    final colB = prefs.getString('col_b') ?? 'B';
    final colC = prefs.getString('col_c') ?? 'C';
    final colD = prefs.getString('col_d') ?? 'D';
    final colBatFrom = prefs.getString('col_bat_from') ?? 'E';
    final colBatTo = prefs.getString('col_bat_to') ?? 'H';
    final colPhoto = prefs.getString('col_photo') ?? 'K';
    final colOutBase = prefs.getString('col_out_base') ?? 'M';

    if (folderId.isEmpty || baseExcelId.isEmpty) {
      return 'Nie skonfigurowano ID folderu lub pliku Excel.';
    }

    final targetFileId = await _ensureDailyExcelFileOnDrive(api, folderId, baseExcelId);
    if (targetFileId == null) return 'Nie udało się otworzyć dziennego pliku Excel.';

    await prefs.setString('active_daily_excel_id', targetFileId);

    final media = await api.files.get(targetFileId, downloadOptions: drive.DownloadOptions.fullMedia) as drive.Media;
    final List<int> bytes = [];
    await for (final chunk in media.stream) {
      bytes.addAll(chunk);
    }

    final excel = Excel.decodeBytes(bytes);
    if (excel.tables.isEmpty) return 'Pusty plik Excel.';
    final sheet = excel.tables[excel.tables.keys.first]!;

    final idxB = IdUtils.colLetterToIndex(colB);
    final idxC = IdUtils.colLetterToIndex(colC);
    final idxD = IdUtils.colLetterToIndex(colD);
    final idxBatFrom = IdUtils.colLetterToIndex(colBatFrom);
    final idxBatTo = IdUtils.colLetterToIndex(colBatTo);
    final idxPhoto = IdUtils.colLetterToIndex(colPhoto);
    final idxComment = idxPhoto + 1;
    final idxAuthor = idxPhoto + 2;
    final idxOutBase = IdUtils.colLetterToIndex(colOutBase);

    int importedCount = 0;

    for (int r = 1; r < sheet.maxRows; r++) {
      final row = sheet.rows[r];
      String cellStr(int idx) => (idx < row.length && row[idx]?.value != null) ? row[idx]!.value.toString().trim() : '';

      final idB = cellStr(idxB);
      if (idB.isEmpty) continue;

      final idC = cellStr(idxC);
      final modVal = cellStr(idxD);
      String batCap = '';
      for (int c = idxBatFrom; c <= idxBatTo; c++) {
        final v = cellStr(c);
        if (v.isNotEmpty) {
          batCap = v;
        }
      }

      final photoLink = cellStr(idxPhoto);
      final comment = cellStr(idxComment);
      final author = cellStr(idxAuthor);

      if (batCap.isNotEmpty || modVal.isNotEmpty || comment.isNotEmpty || idC.isNotEmpty) {
        await LocalDb.instance.upsertStatus(
          LampStatus(
            baseId: IdUtils.formatMacId(idB),
            actualId: idC.isNotEmpty ? IdUtils.formatMacId(idC) : '',
            hasBattery: batCap.isNotEmpty,
            batteryCapacity: batCap,
            hasModule: modVal.isNotEmpty,
            comment: comment,
            author: author,
            photoDriveUrl: photoLink,
            isOutOfBase: false,
          ),
        );
        if (idC.isNotEmpty) {
          await LocalDb.instance.updatePinCurrentId(IdUtils.formatMacId(idB), IdUtils.formatMacId(idC));
        }
        importedCount++;
      }

      // Odczyt pozycji spoza bazy (kolumna M + współrzędne mapy jeśli dodane z terenu)
      final outVal = cellStr(idxOutBase);
      if (outVal.isNotEmpty) {
        final outComment = cellStr(idxOutBase + 1);
        final outAuthor = cellStr(idxOutBase + 2);
        final pinMeta = cellStr(idxOutBase + 3); // format: PDF_NAME|PAGE|X|Y|ID

        final mId = RegExp(r'\[([0-9A-F-]{12,17})\]', caseSensitive: false).firstMatch(outVal);
        final extractedId = mId != null ? IdUtils.formatMacId(mId.group(1)!) : outVal;

        String pdfName = '';
        int pageIdx = 0;
        double? px;
        double? py;

        if (pinMeta.contains('|')) {
          final parts = pinMeta.split('|');
          if (parts.length >= 4) {
            pdfName = parts[0];
            pageIdx = int.tryParse(parts[1]) ?? 0;
            px = double.tryParse(parts[2]);
            py = double.tryParse(parts[3]);
            if (px != null && py != null && pdfName.isNotEmpty) {
              await LocalDb.instance.insertOrUpdateManualPin(
                LampPin(
                  pdfName: pdfName,
                  pageIndex: pageIdx,
                  rawId: extractedId,
                  currentId: extractedId,
                  x0: px - 22,
                  y0: py - 7,
                  x1: px + 22,
                  y1: py + 7,
                  pageWidth: 1000,
                  pageHeight: 1000,
                  isManualPin: true,
                ),
              );
            }
          }
        }

        await LocalDb.instance.upsertStatus(
          LampStatus(
            baseId: extractedId,
            actualId: extractedId,
            hasBattery: outVal.contains('BAT:'),
            hasModule: outVal.contains('MOD:TAK'),
            comment: outComment,
            author: outAuthor,
            isOutOfBase: true,
            pdfName: pdfName,
            pageIndex: pageIdx,
            pinX: px,
            pinY: py,
          ),
        );
      }
    }

    return 'Zsynchronizowano $importedCount opraw z Excela ($dailyName).';
  }

  /// Wysyła kolejkę offline (zdjęcia na Google Drive + dopisanie wierszy/komórek do dziennego Excela)
  Future<String> flushOfflineQueue() async {
    final pending = await LocalDb.instance.getPendingQueue();
    if (pending.isEmpty) {
      return await pullExcelStateToLocal();
    }

    final api = await _getDriveApi();
    if (api == null) return 'Brak klucza Google — zapisano lokalnie (${pending.length} w kolejce).';

    final prefs = await SharedPreferences.getInstance();
    final folderId = prefs.getString('drive_folder_id') ?? '';
    final photosFolderId = prefs.getString('photos_folder_id') ?? folderId;
    final baseExcelId = prefs.getString('base_excel_id') ?? '';
    final colB = prefs.getString('col_b') ?? 'B';
    final colC = prefs.getString('col_c') ?? 'C';
    final colD = prefs.getString('col_d') ?? 'D';
    final colBatActive = prefs.getString('col_bat_active') ?? 'H';
    final colPhoto = prefs.getString('col_photo') ?? 'K';
    final colOutBase = prefs.getString('col_out_base') ?? 'M';

    if (folderId.isEmpty || baseExcelId.isEmpty) {
      return 'Uzupełnij ID folderu i pliku Excel w Ustawieniach.';
    }

    final targetFileId = await _ensureDailyExcelFileOnDrive(api, folderId, baseExcelId);
    if (targetFileId == null) return 'Błąd dostępu do dziennego arkusza.';

    // 1. Wysyłka zdjęć na Google Drive
    final Map<int, String> uploadedLinks = {};
    for (final item in pending) {
      if (item.photoLocalPath.isNotEmpty && File(item.photoLocalPath).existsSync()) {
        final f = File(item.photoLocalPath);
        final driveFile = drive.File()
          ..name = item.photoFileName
          ..parents = [photosFolderId];
        final created = await api.files.create(
          driveFile,
          uploadMedia: drive.Media(f.openRead(), await f.length()),
        );
        if (created.id != null) {
          uploadedLinks[item.id!] = 'https://drive.google.com/file/d/${created.id}/view';
        }
      }
    }

    // 2. Pobranie najświeższej wersji pliku Excel z Dysku Google (aby nie nadpisać zmian kolegi)
    final media = await api.files.get(targetFileId, downloadOptions: drive.DownloadOptions.fullMedia) as drive.Media;
    final List<int> bytes = [];
    await for (final chunk in media.stream) {
      bytes.addAll(chunk);
    }

    final excel = Excel.decodeBytes(bytes);
    final sheetName = excel.tables.keys.first;
    final sheet = excel.tables[sheetName]!;

    final idxB = IdUtils.colLetterToIndex(colB);
    final idxC = IdUtils.colLetterToIndex(colC);
    final idxD = IdUtils.colLetterToIndex(colD);
    final idxBat = IdUtils.colLetterToIndex(colBatActive);
    final idxPhoto = IdUtils.colLetterToIndex(colPhoto);
    final idxComment = idxPhoto + 1;
    final idxAuthor = idxPhoto + 2;
    final idxOutBase = IdUtils.colLetterToIndex(colOutBase);

    // Nagłówki jeśli puste
    void ensureHeader(int colIdx, String title) {
      final cell = sheet.cell(CellIndex.indexByColumnRow(columnIndex: colIdx, rowIndex: 0));
      if (cell.value == null || cell.value.toString().trim().isEmpty) {
        cell.value = TextCellValue(title);
      }
    }

    ensureHeader(idxPhoto, 'Zdjęcie oprawy');
    ensureHeader(idxComment, 'Komentarz');
    ensureHeader(idxAuthor, 'Autor');
    ensureHeader(idxOutBase, 'Spoza bazy');
    ensureHeader(idxOutBase + 1, 'Komentarz (spoza bazy)');
    ensureHeader(idxOutBase + 2, 'Autor (spoza bazy)');
    ensureHeader(idxOutBase + 3, 'Współrzędne mapy');

    // Mapa wierszy po kolumnie B i C
    final Map<String, int> rowById = {};
    for (int r = 1; r < sheet.maxRows; r++) {
      final row = sheet.rows[r];
      if (idxB < row.length && row[idxB]?.value != null) {
        final vb = IdUtils.normalizeRaw(row[idxB]!.value.toString());
        if (vb.isNotEmpty) rowById[vb] = r;
      }
      if (idxC < row.length && row[idxC]?.value != null) {
        final vc = IdUtils.normalizeRaw(row[idxC]!.value.toString());
        if (vc.isNotEmpty) rowById[vc] = r;
      }
    }

    for (final item in pending) {
      final normBase = IdUtils.normalizeRaw(item.baseId);
      final targetRow = rowById[normBase];
      final photoUrl = uploadedLinks[item.id!] ?? '';

      if (targetRow != null && !item.isOutOfBase) {
        if (item.actualId.isNotEmpty && item.actualId != item.baseId) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxC, rowIndex: targetRow)).value =
              TextCellValue(item.actualId);
        }
        if (item.hasModule) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxD, rowIndex: targetRow)).value = TextCellValue('1');
        }
        if (item.hasBattery) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxBat, rowIndex: targetRow)).value =
              TextCellValue(item.batteryCapacity.isNotEmpty ? item.batteryCapacity : 'TAK');
        }
        if (photoUrl.isNotEmpty) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxPhoto, rowIndex: targetRow)).value =
              TextCellValue(photoUrl);
        }
        if (item.comment.isNotEmpty) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxComment, rowIndex: targetRow)).value =
              TextCellValue(item.comment);
        }
        if (item.author.isNotEmpty) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxAuthor, rowIndex: targetRow)).value =
              TextCellValue(item.author);
        }
      } else {
        // Dopisanie do sekcji "Spoza bazy" (pierwszy wolny wiersz w kolumnie idxOutBase)
        int freeRow = 1;
        while (freeRow < sheet.maxRows) {
          final v = sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxOutBase, rowIndex: freeRow)).value;
          if (v == null || v.toString().trim().isEmpty) break;
          freeRow++;
        }

        final displayId = item.actualId.isNotEmpty ? item.actualId : item.baseId;
        final tags = <String>[
          if (item.hasBattery) 'BAT:${item.batteryCapacity}',
          if (item.hasModule) 'MOD:TAK',
        ].join(' ');
        final summaryCell = '${item.photoFileName.isNotEmpty ? item.photoFileName : "BRAK_ZDJ"} [$displayId] $tags'.trim();

        sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxOutBase, rowIndex: freeRow)).value =
            TextCellValue(summaryCell);
        if (item.comment.isNotEmpty) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxOutBase + 1, rowIndex: freeRow)).value =
              TextCellValue(item.comment);
        }
        if (item.author.isNotEmpty) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxOutBase + 2, rowIndex: freeRow)).value =
              TextCellValue(item.author);
        }
        if (item.pinX != null && item.pinY != null && item.pdfName.isNotEmpty) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxOutBase + 3, rowIndex: freeRow)).value =
              TextCellValue('${item.pdfName}|${item.pageIndex}|${item.pinX!.toStringAsFixed(1)}|${item.pinY!.toStringAsFixed(1)}|$displayId');
        }
        if (photoUrl.isNotEmpty) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxOutBase + 4, rowIndex: freeRow)).value =
              TextCellValue(photoUrl);
        }
      }
    }

    // 3. Zapis i wysyłka zaktualizowanego pliku .xlsx na Dysk Google
    final updatedBytes = excel.encode();
    if (updatedBytes != null) {
      final tmpDir = await getTemporaryDirectory();
      final tmpFile = File(p.join(tmpDir.path, 'sync_upload.xlsx'));
      await tmpFile.writeAsBytes(updatedBytes);

      await api.files.update(
        drive.File(),
        targetFileId,
        uploadMedia: drive.Media(tmpFile.openRead(), updatedBytes.length),
      );

      for (final item in pending) {
        await LocalDb.instance.markQueueItemSynced(item.id!);
      }
    }

    await pullExcelStateToLocal();
    return 'Wysłano ${pending.length} wpisów do Excela na Google Drive.';
  }
}
