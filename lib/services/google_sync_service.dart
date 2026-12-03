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

class DriveItemInfo {
  final String id;
  final String name;
  final bool isShared;

  DriveItemInfo({
    required this.id,
    required this.name,
    this.isShared = false,
  });
}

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

class _SheetColumns {
  final int drawingName; // Nazwa rysunku
  final int oldNumber; // Stary numer (czerwony)
  final int actualNumber; // Aktualny numer
  final int lastModDate; // Ost.Wym. Mod.
  final int moduleSpec; // Moc/technologia modułu
  final int lastBatDate; // Ost.Wym.Bat.
  final int batCapacity; // Pojemność baterii
  final int batTech; // Technologia baterii
  final int notes; // Uwagi
  final int photoUrl; // Weryfikacja zdjęciowa
  final int deletedLamps; // lampy usunięte
  final int author; // Autor

  _SheetColumns({
    required this.drawingName,
    required this.oldNumber,
    required this.actualNumber,
    required this.lastModDate,
    required this.moduleSpec,
    required this.lastBatDate,
    required this.batCapacity,
    required this.batTech,
    required this.notes,
    required this.photoUrl,
    required this.deletedLamps,
    required this.author,
  });

  static String _normHeader(String h) {
    return h.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static int _findOrCreateColumn(Sheet sheet, List<String> matchSubstrings, String defaultHeaderName) {
    if (sheet.maxRows == 0) {
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0)).value =
          TextCellValue(defaultHeaderName);
      return 0;
    }
    final headerRow = sheet.row(0);
    for (int c = 0; c < headerRow.length; c++) {
      final raw = headerRow[c]?.value?.toString() ?? '';
      final norm = _normHeader(raw);
      if (norm.isEmpty) continue;
      for (final sub in matchSubstrings) {
        if (norm.contains(sub)) {
          return c;
        }
      }
    }
    final newIdx = headerRow.length;
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: newIdx, rowIndex: 0)).value =
        TextCellValue(defaultHeaderName);
    return newIdx;
  }

  factory _SheetColumns.resolve(Sheet sheet) {
    return _SheetColumns(
      drawingName: _findOrCreateColumn(sheet, ['nazwa rysunku'], 'Nazwa rysunku'),
      oldNumber: _findOrCreateColumn(sheet, ['stary numer'], 'Stary numer (czerwony)'),
      actualNumber: _findOrCreateColumn(sheet, ['aktualny numer'], 'Aktualny numer'),
      lastModDate: _findOrCreateColumn(sheet, ['ost.wym. mod', 'ost. wym. mod', 'ost.wym.mod'], 'Ost.Wym. Mod.'),
      moduleSpec: _findOrCreateColumn(sheet, ['moc/technologia modu', 'technologia modu'], 'Moc/technologia modułu'),
      lastBatDate: _findOrCreateColumn(sheet, ['ost.wym.bat', 'ost. wym. bat', 'ost.wym. bat'], 'Ost.Wym.Bat.'),
      batCapacity: _findOrCreateColumn(sheet, ['pojemność baterii', 'pojemnosc baterii'], 'Pojemność baterii'),
      batTech: _findOrCreateColumn(sheet, ['technologia baterii'], 'Technologia baterii'),
      notes: _findOrCreateColumn(sheet, ['uwagi'], 'Uwagi'),
      photoUrl: _findOrCreateColumn(sheet, ['weryfikacja zdjęciowa', 'weryfikacja zdjeciowa'], 'Weryfikacja zdjęciowa'),
      deletedLamps: _findOrCreateColumn(sheet, ['lampy usunięte', 'lampy usuniete'], 'lampy usunięte'),
      author: _findOrCreateColumn(sheet, ['autor'], 'Autor'),
    );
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

  /// Pobiera listę folderów z Dysku Google (własnych i udostępnionych).
  Future<List<DriveItemInfo>> listDriveFolders() async {
    final api = await _getDriveApi();
    final res = await api.files.list(
      q: "mimeType = 'application/vnd.google-apps.folder' and trashed = false",
      orderBy: 'modifiedTime desc',
      pageSize: 100,
      spaces: 'drive',
      includeItemsFromAllDrives: true,
      supportsAllDrives: true,
      $fields: 'files(id, name, shared)',
    );
    final files = res.files ?? [];
    return files
        .where((f) => f.id != null && f.name != null)
        .map((f) => DriveItemInfo(id: f.id!, name: f.name!, isShared: f.shared ?? false))
        .toList();
  }

  /// Pobiera listę plików Excel (.xlsx) z podanego folderu (lub całego Dysku, jeśli folderId jest pusty).
  Future<List<DriveItemInfo>> listExcelFiles({String? insideFolderId}) async {
    final api = await _getDriveApi();
    final folderFilter = (insideFolderId != null && insideFolderId.trim().isNotEmpty)
        ? " and '${insideFolderId.trim()}' in parents"
        : '';
    final res = await api.files.list(
      q: "mimeType = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' and trashed = false$folderFilter",
      orderBy: 'modifiedTime desc',
      pageSize: 100,
      spaces: 'drive',
      includeItemsFromAllDrives: true,
      supportsAllDrives: true,
      $fields: 'files(id, name, shared)',
    );
    final files = res.files ?? [];
    return files
        .where((f) => f.id != null && f.name != null)
        .map((f) => DriveItemInfo(id: f.id!, name: f.name!, isShared: f.shared ?? false))
        .toList();
  }

  Future<String> _ensureDailyExcelFileOnDrive(
    drive.DriveApi api,
    String folderId,
    String baseExcelId,
  ) async {
    final todayStr = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final dailyFileName = 'Wymiana_Baterii_$todayStr.xlsx';

    final q = "name = '$dailyFileName' and '$folderId' in parents and trashed = false";
    final existing = await api.files.list(
      q: q,
      spaces: 'drive',
      includeItemsFromAllDrives: true,
      supportsAllDrives: true,
      $fields: 'files(id, name)',
    );
    if (existing.files != null && existing.files!.isNotEmpty) {
      return existing.files!.first.id!;
    }

    final copyMeta = drive.File()
      ..name = dailyFileName
      ..parents = [folderId];
    final copied = await api.files.copy(
      copyMeta,
      baseExcelId,
      supportsAllDrives: true,
      $fields: 'id',
    );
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

  String _cellStr(List<Data?> row, int idx) {
    if (idx < 0 || idx >= row.length || row[idx]?.value == null) return '';
    return row[idx]!.value.toString().trim();
  }

  Future<String> updateDrawingNamesInExcel() async {
    final prefs = await SharedPreferences.getInstance();
    final folderId = prefs.getString('drive_folder_id') ?? '';
    final baseExcelId = prefs.getString('base_excel_id') ?? '';
    if (folderId.isEmpty || baseExcelId.isEmpty) {
      return 'Brak wybranego folderu/pliku Excel — pominięto aktualizację kolumny Nazwa rysunku.';
    }

    final allPins = await LocalDb.instance.getAllPins();
    if (allPins.isEmpty) {
      return 'Brak zaindeksowanych numerów na planach PDF.';
    }

    final Map<String, String> idToPdf = {};
    for (final pin in allPins) {
      idToPdf[IdUtils.normalizeRaw(pin.rawId)] = pin.pdfName;
      if (pin.currentId.isNotEmpty && pin.currentId.toLowerCase() != 'brak') {
        idToPdf[IdUtils.normalizeRaw(pin.currentId)] = pin.pdfName;
      }
    }

    final api = await _getDriveApi();
    final dailyFileId = await _ensureDailyExcelFileOnDrive(api, folderId, baseExcelId);
    final bytes = await _downloadDriveFileBytes(api, dailyFileId);

    final excel = Excel.decodeBytes(bytes);
    final sheetName = excel.tables.keys.first;
    final sheet = excel.tables[sheetName]!;
    final cols = _SheetColumns.resolve(sheet);

    int updatedRows = 0;
    for (int r = 1; r < sheet.maxRows; r++) {
      final row = sheet.row(r);
      final oldVal = _cellStr(row, cols.oldNumber);
      final actVal = _cellStr(row, cols.actualNumber);

      String? matchedPdf;
      if (actVal.isNotEmpty && actVal.toLowerCase() != 'brak') {
        matchedPdf = idToPdf[IdUtils.normalizeRaw(actVal)];
      }
      matchedPdf ??= oldVal.isNotEmpty ? idToPdf[IdUtils.normalizeRaw(oldVal)] : null;

      if (matchedPdf != null && matchedPdf.isNotEmpty) {
        final currentPdf = _cellStr(row, cols.drawingName);
        if (currentPdf != matchedPdf) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.drawingName, rowIndex: r)).value =
              TextCellValue(matchedPdf);
          updatedRows++;
        }
      }
    }

    if (updatedRows > 0) {
      final updatedBytes = excel.encode();
      if (updatedBytes != null) {
        final uploadMedia = drive.Media(
          Stream.value(Uint8List.fromList(updatedBytes)),
          updatedBytes.length,
        );
        await api.files.update(drive.File(), dailyFileId, uploadMedia: uploadMedia, supportsAllDrives: true);
      }
    }

    return 'Zaktualizowano kolumnę "Nazwa rysunku" dla $updatedRows opraw w Excelu.';
  }

  Future<String> pullExcelStateToLocal() async {
    final prefs = await SharedPreferences.getInstance();
    final folderId = prefs.getString('drive_folder_id') ?? '';
    final baseExcelId = prefs.getString('base_excel_id') ?? '';
    if (folderId.isEmpty || baseExcelId.isEmpty) {
      throw Exception('Wybierz folder oraz bazowy plik Excel z Dysku Google w Ustawieniach.');
    }

    final api = await _getDriveApi();
    final targetFileId = await _ensureDailyExcelFileOnDrive(api, folderId, baseExcelId);
    final bytes = await _downloadDriveFileBytes(api, targetFileId);

    final excel = Excel.decodeBytes(bytes);
    final sheetName = excel.tables.keys.first;
    final sheet = excel.tables[sheetName]!;
    final cols = _SheetColumns.resolve(sheet);

    int importedCount = 0;

    for (int r = 1; r < sheet.maxRows; r++) {
      final row = sheet.row(r);
      final oldRaw = _cellStr(row, cols.oldNumber);
      final actRaw = _cellStr(row, cols.actualNumber);
      final drawingName = _cellStr(row, cols.drawingName);

      final isNewOutOfBase = oldRaw.toLowerCase().contains('brak-nowa') || oldRaw.isEmpty;
      final primaryRaw = !isNewOutOfBase ? oldRaw : actRaw;
      if (primaryRaw.isEmpty || primaryRaw.toLowerCase() == 'brak') continue;

      final extractedBase = IdUtils.extractLampIdFromText(primaryRaw);
      if (extractedBase == null) continue;

      final extractedActual = (actRaw.isNotEmpty && actRaw.toLowerCase() != 'brak')
          ? (IdUtils.extractLampIdFromText(actRaw) ?? actRaw)
          : '';

      final modDate = _cellStr(row, cols.lastModDate);
      final modSpec = _cellStr(row, cols.moduleSpec);
      final batDate = _cellStr(row, cols.lastBatDate);
      final batCap = _cellStr(row, cols.batCapacity);
      final batTech = _cellStr(row, cols.batTech);
      final notes = _cellStr(row, cols.notes);
      final photoUrl = _cellStr(row, cols.photoUrl);
      final delDate = _cellStr(row, cols.deletedLamps);
      final author = _cellStr(row, cols.author);

      final isDeleted = delDate.isNotEmpty;

      final status = LampStatus(
        baseId: extractedBase,
        actualId: extractedActual,
        hasBattery: batDate.isNotEmpty || batCap.isNotEmpty,
        batteryCapacity: batCap,
        batteryTech: batTech,
        hasModule: modDate.isNotEmpty || modSpec.isNotEmpty,
        moduleSpec: modSpec,
        isDeleted: isDeleted,
        deletedAt: delDate,
        comment: notes,
        author: author,
        photoDriveUrl: photoUrl,
        isOutOfBase: isNewOutOfBase,
        pdfName: drawingName,
        updatedAt: DateTime.now().toIso8601String(),
      );

      await LocalDb.instance.upsertStatus(status);
      if (!isDeleted && extractedActual.isNotEmpty && extractedActual != extractedBase) {
        await LocalDb.instance.updatePinCurrentId(extractedBase, extractedActual);
      }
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
    final cols = _SheetColumns.resolve(sheet);

    int syncedCount = 0;

    for (final item in pending) {
      final int? qId = item.id;
      final String baseId = item.baseId.trim();
      final String actualId = item.actualId.trim();
      final String localPhotoPath = item.photoLocalPath.trim();
      final String photoTimestamp = item.photoTakenAt.trim().isNotEmpty
          ? item.photoTakenAt.trim()
          : item.createdAt.trim();

      String uploadedPhotoUrl = '';
      if (localPhotoPath.isNotEmpty && File(localPhotoPath).existsSync()) {
        final photoFile = File(localPhotoPath);
        final ts = DateFormat('yyyy-MM-dd_HHmmss').format(DateTime.now());
        final idForName = (actualId.isNotEmpty && actualId.toLowerCase() != 'brak' ? actualId : baseId)
            .replaceAll(':', '-');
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
          supportsAllDrives: true,
          $fields: 'id, webViewLink',
        );
        uploadedPhotoUrl =
            createdPhoto.webViewLink ?? 'https://drive.google.com/file/d/${createdPhoto.id}/view';
      }

      int targetRow = -1;
      final normBase = IdUtils.normalizeRaw(baseId);

      for (int r = 1; r < sheet.maxRows; r++) {
        final row = sheet.row(r);
        final oldVal = _cellStr(row, cols.oldNumber);
        final actVal = _cellStr(row, cols.actualNumber);

        if (!oldVal.toLowerCase().contains('brak-nowa') && IdUtils.normalizeRaw(oldVal) == normBase) {
          targetRow = r;
          break;
        }
        if (actVal.isNotEmpty && actVal.toLowerCase() != 'brak' && IdUtils.normalizeRaw(actVal) == normBase) {
          targetRow = r;
          break;
        }
      }

      if (targetRow == -1) {
        targetRow = sheet.maxRows;
        final idToInsert = (actualId.isNotEmpty && actualId.toLowerCase() != 'brak') ? actualId : baseId;
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.oldNumber, rowIndex: targetRow)).value =
            TextCellValue('brak-nowa oprawa');
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.actualNumber, rowIndex: targetRow)).value =
            TextCellValue(idToInsert);
      } else {
        final existingOld = _cellStr(sheet.row(targetRow), cols.oldNumber);
        if (actualId.isNotEmpty &&
            actualId.toLowerCase() != 'brak' &&
            IdUtils.normalizeRaw(actualId) != IdUtils.normalizeRaw(existingOld)) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.actualNumber, rowIndex: targetRow)).value =
              TextCellValue(actualId);
        }
      }

      if (item.pdfName.trim().isNotEmpty) {
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.drawingName, rowIndex: targetRow)).value =
            TextCellValue(item.pdfName.trim());
      }

      if (item.hasModule) {
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.lastModDate, rowIndex: targetRow)).value =
            TextCellValue(photoTimestamp);
        if (item.moduleSpec.trim().isNotEmpty) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.moduleSpec, rowIndex: targetRow)).value =
              TextCellValue(item.moduleSpec.trim());
        }
      }

      if (item.hasBattery) {
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.lastBatDate, rowIndex: targetRow)).value =
            TextCellValue(photoTimestamp);
        if (item.batteryCapacity.trim().isNotEmpty) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.batCapacity, rowIndex: targetRow)).value =
              TextCellValue(item.batteryCapacity.trim());
        }
        if (item.batteryTech.trim().isNotEmpty) {
          sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.batTech, rowIndex: targetRow)).value =
              TextCellValue(item.batteryTech.trim());
        }
      }

      if (item.isDeleted) {
        final delTime = item.deletedAt.trim().isNotEmpty ? item.deletedAt.trim() : photoTimestamp;
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.deletedLamps, rowIndex: targetRow)).value =
            TextCellValue(delTime);
      }

      if (item.comment.trim().isNotEmpty) {
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.notes, rowIndex: targetRow)).value =
            TextCellValue(item.comment.trim());
      }

      if (uploadedPhotoUrl.isNotEmpty) {
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.photoUrl, rowIndex: targetRow)).value =
            TextCellValue(uploadedPhotoUrl);
      }

      if (item.author.trim().isNotEmpty) {
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.author, rowIndex: targetRow)).value =
            TextCellValue(item.author.trim());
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
      await api.files.update(drive.File(), dailyFileId, uploadMedia: uploadMedia, supportsAllDrives: true);
    }

    final appDir = await getApplicationDocumentsDirectory();
    final localBackup = File(p.join(appDir.path, 'ostatni_stan_excel.xlsx'));
    if (updatedBytes != null) {
      await localBackup.writeAsBytes(updatedBytes);
    }

    return 'Zsynchronizowano $syncedCount zmian (Excel + zdjęcia) na Twoje konto Google Drive.';
  }
}
