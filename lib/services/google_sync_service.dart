import 'dart:io';
import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/lamp_record.dart';
import 'id_utils.dart';
import 'local_db.dart';

class _GoogleAuthClient extends http.BaseClient {
  final Map<String, String> _headers;
  final http.Client _client = http.Client();

  _GoogleAuthClient(this._headers);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers.addAll(_headers);
    return _client.send(request);
  }
}

class GoogleSyncService {
  GoogleSyncService._();
  static final GoogleSyncService instance = GoogleSyncService._();

  final GoogleSignIn _googleSignIn = GoogleSignIn(
    scopes: [
      drive.DriveApi.driveScope,
    ],
  );

  GoogleSignInAccount? get currentUser => _googleSignIn.currentUser;

  Future<GoogleSignInAccount?> signInInteractive() async {
    final acc = await _googleSignIn.signIn();
    if (acc != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('google_user_email', acc.email);
    }
    return acc;
  }

  Future<void> signOut() async {
    await _googleSignIn.disconnect();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('google_user_email');
  }

  Future<drive.DriveApi> _getDriveApi() async {
    GoogleSignInAccount? account = _googleSignIn.currentUser;
    account ??= await _googleSignIn.signInSilently();
    account ??= await _googleSignIn.signIn();

    if (account == null) {
      throw Exception('Nie zalogowano na konto Google. Kliknij "Zaloguj przez Google" w Ustawieniach.');
    }

    final authHeaders = await account.authHeaders;
    final authClient = _GoogleAuthClient(authHeaders);
    return drive.DriveApi(authClient);
  }

  int _colToIndex(String colLetter) {
    final clean = colLetter.trim().toUpperCase();
    int res = 0;
    for (int i = 0; i < clean.length; i++) {
      res = res * 26 + (clean.codeUnitAt(i) - 64);
    }
    return (res - 1).clamp(0, 100);
  }

  Future<String> _ensureDailyExcelFileOnDrive(
    drive.DriveApi api,
    String folderId,
    String baseExcelId,
  ) async {
    final todayStr = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final dailyFileName = 'Wymiana_Baterii_$todayStr.xlsx';

    final q = "name = '$dailyFileName' and '$folderId' in parents and trashed = false";
    final existing = await api.files.list(q: q, spaces: 'drive', $fields: 'files(id, name)');
    if (existing.files != null && existing.files!.isNotEmpty) {
      return existing.files!.first.id!;
    }

    final copyMeta = drive.File()
      ..name = dailyFileName
      ..parents = [folderId];
    final copied = await api.files.copy(copyMeta, baseExcelId, $fields: 'id');
    return copied.id!;
  }

  Future<Uint8List> _downloadDriveFileBytes(drive.DriveApi api, String fileId) async {
    final media = await api.files.get(
      fileId,
      downloadOptions: drive.DownloadOptions.fullMedia,
    ) as drive.Media;

    final List<int> dataStore = [];
    await for (final chunk in media.stream) {
      dataStore.addAll(chunk);
    }
    return Uint8List.fromList(dataStore);
  }

  Future<String> pullExcelStateToLocal() async {
    final prefs = await SharedPreferences.getInstance();
    final folderId = prefs.getString('drive_folder_id') ?? '';
    final baseExcelId = prefs.getString('base_excel_id') ?? '';
    if (folderId.isEmpty || baseExcelId.isEmpty) {
      throw Exception('Uzupełnij ID folderu i ID bazowego pliku Excel w Ustawieniach.');
    }

    final api = await _getDriveApi();
    final targetFileId = await _ensureDailyExcelFileOnDrive(api, folderId, baseExcelId);
    final bytes = await _downloadDriveFileBytes(api, targetFileId);

    final excel = Excel.decodeBytes(bytes);
    final sheetName = excel.tables.keys.first;
    final sheet = excel.tables[sheetName]!;

    final idxB = _colToIndex(prefs.getString('col_b') ?? 'B');
    final idxC = _colToIndex(prefs.getString('col_c') ?? 'C');
    final idxD = _colToIndex(prefs.getString('col_d') ?? 'D');
    final idxBatFrom = _colToIndex(prefs.getString('col_bat_from') ?? 'E');
    final idxBatTo = _colToIndex(prefs.getString('col_bat_to') ?? 'H');
    final idxPhoto = _colToIndex(prefs.getString('col_photo') ?? 'K');
    final idxOutBase = _colToIndex(prefs.getString('col_out_base') ?? 'M');

    int importedCount = 0;

    for (int r = 1; r < sheet.maxRows; r++) {
      final row = sheet.row(r);
      String cellStr(int cIdx) {
        if (cIdx >= row.length || row[cIdx]?.value == null) return '';
        return row[cIdx]!.value.toString().trim();
      }

      final idB = cellStr(idxB);
      final idC = cellStr(idxC);
      final idOut = cellStr(idxOutBase);

      final rawId = idB.isNotEmpty ? idB : (idC.isNotEmpty ? idC : idOut);
      if (rawId.isEmpty) continue;

      final extracted = IdUtils.extractLampIdFromText(rawId);
      if (extracted == null) continue;

      final modVal = cellStr(idxD);
      String batVal = '';
      for (int c = idxBatFrom; c <= idxBatTo; c++) {
        final v = cellStr(c);
        if (v.isNotEmpty) batVal = v;
      }

      String photoUrl = '';
      for (int c = idxPhoto; c <= idxPhoto + 1 && c < row.length; c++) {
        final v = cellStr(c);
        if (v.startsWith('http')) {
          photoUrl = v;
          break;
        }
      }

      final status = LampStatus(
        baseId: extracted,
        actualId: idC.isNotEmpty ? (IdUtils.extractLampIdFromText(idC) ?? idC) : '',
        hasBattery: batVal.isNotEmpty,
        batteryCapacity: batVal,
        hasModule: modVal.isNotEmpty,
        photoDriveUrl: photoUrl,
        isOutOfBase: idB.isEmpty && idC.isEmpty && idOut.isNotEmpty,
        updatedAt: DateTime.now().toIso8601String(),
      );

      await LocalDb.instance.upsertStatus(status);
      importedCount++;
    }

    final todayStr = DateFormat('yyyy-MM-dd').format(DateTime.now());
    return 'Zalogowano (${_googleSignIn.currentUser?.email}) i zsynchronizowano $importedCount opraw z pliku Wymiana_Baterii_$todayStr.xlsx.';
  }

  Future<String> flushOfflineQueue() async {
    final pending = await LocalDb.instance.getPendingQueue();
    if (pending.isEmpty) {
      return 'Wszystkie dane są już zsynchronizowane.';
    }

    final prefs = await SharedPreferences.getInstance();
    final folderId = prefs.getString('drive_folder_id') ?? '';
    final photosFolderId = prefs.getString('photos_folder_id') ?? folderId;
    final baseExcelId = prefs.getString('base_excel_id') ?? '';
    if (folderId.isEmpty || baseExcelId.isEmpty) {
      throw Exception('Brak konfiguracji folderów Google Drive.');
    }

    final api = await _getDriveApi();
    final dailyFileId = await _ensureDailyExcelFileOnDrive(api, folderId, baseExcelId);
    final bytes = await _downloadDriveFileBytes(api, dailyFileId);
    final excel = Excel.decodeBytes(bytes);
    final sheetName = excel.tables.keys.first;
    final sheet = excel.tables[sheetName]!;

    final idxB = _colToIndex(prefs.getString('col_b') ?? 'B');
    final idxC = _colToIndex(prefs.getString('col_c') ?? 'C');
    final idxD = _colToIndex(prefs.getString('col_d') ?? 'D');
    final idxBatActive = _colToIndex(prefs.getString('col_bat_active') ?? 'H');
    final idxPhoto = _colToIndex(prefs.getString('col_photo') ?? 'K');
    final idxOutBase = _colToIndex(prefs.getString('col_out_base') ?? 'M');

    int idxComment = idxPhoto + 1;
    int idxAuthor = idxPhoto + 2;
    if (sheet.maxRows > 0) {
      final headerRow = sheet.row(0);
      bool foundComment = false;
      bool foundAuthor = false;
      for (int c = 0; c < headerRow.length; c++) {
        final h = (headerRow[c]?.value?.toString() ?? '').toLowerCase();
        if (h.contains('uwag') || h.contains('koment')) {
          idxComment = c;
          foundComment = true;
        }
        if (h.contains('autor') || h.contains('wykon')) {
          idxAuthor = c;
          foundAuthor = true;
        }
      }
      if (!foundComment) {
        idxComment = headerRow.length;
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxComment, rowIndex: 0)).value = TextCellValue('Uwagi');
      }
      if (!foundAuthor) {
        idxAuthor = idxComment + 1;
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxAuthor, rowIndex: 0)).value = TextCellValue('Autor');
      }
    }

    int syncedCount = 0;

    for (final item in pending) {
      final int? qId = item.id;
      final String rawId = item.baseId.trim();
      final String newId = item.actualId.trim();
      final bool moduleDone = item.hasModule;
      final String batCap = item.batteryCapacity.trim();
      final String comment = item.comment.trim();
      final String localPhotoPath = item.photoLocalPath.trim();
      final String author = item.author.trim();

      String uploadedPhotoUrl = '';
      if (localPhotoPath.isNotEmpty && File(localPhotoPath).existsSync()) {
        final photoFile = File(localPhotoPath);
        final ts = DateFormat('yyyy-MM-dd_HHmmss').format(DateTime.now());
        final idForName = (newId.isNotEmpty ? newId : rawId).replaceAll(':', '-');
        final drivePhotoName = item.photoFileName.trim().isNotEmpty
            ? item.photoFileName.trim()
            : '${ts}_$idForName${p.extension(localPhotoPath)}';

        final drivePhotoMeta = drive.File()
          ..name = drivePhotoName
          ..parents = [photosFolderId];

        final media = drive.Media(photoFile.openRead(), await photoFile.length());
        final createdPhoto = await api.files.create(
          drivePhotoMeta,
          uploadMedia: media,
          $fields: 'id, webViewLink',
        );
        uploadedPhotoUrl = createdPhoto.webViewLink ?? 'https://drive.google.com/file/d/${createdPhoto.id}/view';
      }

      int targetRow = -1;
      final normSearch = IdUtils.normalizeRaw(rawId);

      for (int r = 1; r < sheet.maxRows; r++) {
        final row = sheet.row(r);
        final bVal = idxB < row.length ? (row[idxB]?.value?.toString() ?? '') : '';
        final cVal = idxC < row.length ? (row[idxC]?.value?.toString() ?? '') : '';
        final mVal = idxOutBase < row.length ? (row[idxOutBase]?.value?.toString() ?? '') : '';

        if (IdUtils.normalizeRaw(bVal) == normSearch ||
            IdUtils.normalizeRaw(cVal) == normSearch ||
            IdUtils.normalizeRaw(mVal) == normSearch) {
          targetRow = r;
          break;
        }
      }

      if (targetRow == -1) {
        targetRow = sheet.maxRows;
        final idToInsert = newId.isNotEmpty ? newId : rawId;
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxOutBase, rowIndex: targetRow)).value =
            TextCellValue(idToInsert);
      } else if (newId.isNotEmpty && IdUtils.normalizeRaw(newId) != normSearch) {
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxC, rowIndex: targetRow)).value = TextCellValue(newId);
      }

      if (moduleDone) {
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxD, rowIndex: targetRow)).value = TextCellValue('X');
      }
      if (batCap.isNotEmpty) {
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxBatActive, rowIndex: targetRow)).value =
            TextCellValue(batCap);
      }
      if (uploadedPhotoUrl.isNotEmpty) {
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxPhoto, rowIndex: targetRow)).value =
            TextCellValue(uploadedPhotoUrl);
      }
      if (comment.isNotEmpty) {
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxComment, rowIndex: targetRow)).value =
            TextCellValue(comment);
      }
      if (author.isNotEmpty) {
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: idxAuthor, rowIndex: targetRow)).value =
            TextCellValue(author);
      }

      if (qId != null) {
        await LocalDb.instance.markQueueItemSynced(qId);
      }
      syncedCount++;
    }

    final updatedBytes = excel.encode();
    if (updatedBytes != null) {
      final uploadMedia = drive.Media(
        Stream.value(Uint8List.fromList(updatedBytes)),
        updatedBytes.length,
      );
      await api.files.update(drive.File(), dailyFileId, uploadMedia: uploadMedia);
    }

    final appDir = await getApplicationDocumentsDirectory();
    final localBackup = File(p.join(appDir.path, 'ostatni_stan_excel.xlsx'));
    if (updatedBytes != null) {
      await localBackup.writeAsBytes(updatedBytes);
    }

    return 'Zsynchronizowano $syncedCount zmian (Excel + zdjęcia) na Twoje konto Google Drive.';
  }
}
