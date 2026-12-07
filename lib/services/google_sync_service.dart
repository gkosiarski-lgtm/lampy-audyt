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
  final int ostWymBat; // Ost.Wym.Bat.
  final int currentMonthBat; // np. XII 26 / XII 2026
  final List<int> recentMonthCols; // IX 2026, X 2026, XI 2026, XII 26...
  final int notes; // Uwagi
  final int photoUrl; // Weryfikacja zdjęciowa
  final int batComment; // Komentarz
  final int deletedLamps; // lampy usunięte
  final int author; // Autor
  final int pdfCoords; // Współrzędne PDF

  _SheetColumns({
    required this.drawingName,
    required this.oldNumber,
    required this.actualNumber,
    required this.lastModDate,
    required this.ostWymBat,
    required this.currentMonthBat,
    required this.recentMonthCols,
    required this.notes,
    required this.photoUrl,
    required this.batComment,
    required this.deletedLamps,
    required this.author,
    required this.pdfCoords,
  });

  static String _normHeader(String h) {
    return h.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static int _findColumn(Sheet sheet, List<String> matchSubstrings) {
    if (sheet.maxRows == 0) return -1;
    final headerRow = sheet.row(0);
    for (int c = 0; c < headerRow.length; c++) {
      final raw = headerRow[c]?.value?.toString() ?? '';
      final norm = _normHeader(raw);
      if (norm.isEmpty) continue;
      for (final sub in matchSubstrings) {
        if (norm.contains(sub)) return c;
      }
    }
    return -1;
  }

  static List<String> _currentMonthSubstrings() {
    const romans = ['i', 'ii', 'iii', 'iv', 'v', 'vi', 'vii', 'viii', 'ix', 'x', 'xi', 'xii'];
    final now = DateTime.now();
    final roman = romans[now.month - 1];
    final yyyy = now.year.toString();
    final yy = yyyy.substring(2);
    return ['$roman $yyyy', '$roman $yy'];
  }

  static List<int> _findRecentMonthColumns(Sheet sheet) {
    final List<int> cols = [];
    if (sheet.maxRows == 0) return cols;
    final headerRow = sheet.row(0);
    const markers = [
      'ix 2026', 'x 2026', 'xi 2026', 'xii 2026',
      'ix 26', 'x 26', 'xi 26', 'xii 26',
    ];
    for (int c = 0; c < headerRow.length; c++) {
      final norm = _normHeader(headerRow[c]?.value?.toString() ?? '');
      if (norm.isEmpty) continue;
      if (markers.any((m) => norm == m || norm.contains(m))) {
        cols.add(c);
      }
    }
    return cols;
  }

  factory _SheetColumns.resolve(Sheet sheet) {
    final monthSubs = _currentMonthSubstrings();
    return _SheetColumns(
      drawingName: _findColumn(sheet, ['nazwa rysunku']),
      oldNumber: _findColumn(sheet, ['stary numer']),
      actualNumber: _findColumn(sheet, ['aktualny numer']),
      lastModDate: _findColumn(sheet, ['ost.wym. mod', 'ost. wym. mod', 'ost.wym.mod']),
      ostWymBat: _findColumn(sheet, ['ost.wym.bat', 'ost. wym. bat', 'ost.wym.bat.']),
      currentMonthBat: _findColumn(sheet, monthSubs),
      recentMonthCols: _findRecentMonthColumns(sheet),
      notes: _findColumn(sheet, ['uwagi']),
      photoUrl: _findColumn(sheet, ['weryfikacja zdjęciowa', 'weryfikacja zdjeciowa']),
      batComment: _findColumn(sheet, ['komentarz']),
      deletedLamps: _findColumn(sheet, ['lampy usunięte', 'lampy usuniete']),
      author: _findColumn(sheet, ['autor']),
      pdfCoords: _findColumn(sheet, ['współrzędne pdf', 'wspolrzedne pdf']),
    );
  }
}

class GoogleSyncService {
  GoogleSyncService._();
  static final GoogleSyncService instance = GoogleSyncService._();

  static const String _kLastErrorKey = 'last_sync_error_log';

  static Future<void> saveLastError(String text) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kLastErrorKey, text);
  }

  static Future<String> getLastError() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kLastErrorKey) ?? '';
  }

  static Future<void> clearLastError() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kLastErrorKey);
  }

  /// Wyciąga czytelny znacznik czasu (YYYY-MM-DD HH:mm lub YYYY-MM-DD)
  /// z nazwy pliku zdjęcia lub ciągu daty bez surowego ISO "T" i mikrosekund.
  static String extractHumanDateTimeFromText(String? input) {
    if (input == null || input.trim().isEmpty) return '';
    final s = input.trim();

    // Wzorzec YYYY-MM-DD_HHmmss lub YYYY-MM-DD_HH-mm-ss lub YYYY-MM-DD_HHmm
    final dtUnderscore = RegExp(
      r'(\d{4}-\d{2}-\d{2})[_\sT](\d{2})[:\-]?(\d{2})(?:[:\-]?\d{2})?',
    ).firstMatch(s);
    if (dtUnderscore != null) {
      return '${dtUnderscore.group(1)} ${dtUnderscore.group(2)}:${dtUnderscore.group(3)}';
    }

    // Wzorzec ISO YYYY-MM-DDTHH:mm...
    final isoMatch = RegExp(r'^(\d{4}-\d{2}-\d{2})[T\s](\d{2}:\d{2})').firstMatch(s);
    if (isoMatch != null) {
      return '${isoMatch.group(1)} ${isoMatch.group(2)}';
    }

    // Sam dzień YYYY-MM-DD (np. w nazwie pliku 2026-11-11_00-15-...)
    final dateOnly = RegExp(r'(?:^|[^0-9])(\d{4}-\d{2}-\d{2})(?:[^0-9]|$)').firstMatch(s);
    if (dateOnly != null) {
      return dateOnly.group(1)!;
    }

    return s.replaceAll('T', ' ').split('.').first.trim();
  }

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

  String _extractUrlFromCell(String rawCell) {
    final trimmed = rawCell.trim();
    if (trimmed.isEmpty) return '';
    final hypMatch = RegExp(r'HYPERLINK\s*\(\s*"([^"]+)"', caseSensitive: false).firstMatch(trimmed);
    if (hypMatch != null) {
      return hypMatch.group(1)!.trim();
    }
    final urlMatch = RegExp(r'https?://[^\s")]+').firstMatch(trimmed);
    if (urlMatch != null) {
      return urlMatch.group(0)!.trim();
    }
    return trimmed;
  }

  String _extractLabelFromCell(String rawCell) {
    final trimmed = rawCell.trim();
    if (trimmed.isEmpty) return '';
    final hypLabelMatch =
        RegExp(r'HYPERLINK\s*\(\s*"[^"]+"\s*,\s*"([^"]+)"', caseSensitive: false).firstMatch(trimmed);
    if (hypLabelMatch != null) {
      return hypLabelMatch.group(1)!.trim();
    }
    return trimmed;
  }

  String? _extractDriveFileId(String rawUrl) {
    final cleanUrl = _extractUrlFromCell(rawUrl);
    if (cleanUrl.isEmpty) return null;
    final dMatch = RegExp(r'/file/d/([a-zA-Z0-9_-]+)').firstMatch(cleanUrl);
    if (dMatch != null) return dMatch.group(1);
    final idMatch = RegExp(r'[?&]id=([a-zA-Z0-9_-]+)').firstMatch(cleanUrl);
    if (idMatch != null) return idMatch.group(1);
    return null;
  }

  Future<Uint8List?> downloadPhotoBytesByUrl(String rawUrl) async {
    final fileId = _extractDriveFileId(rawUrl);
    if (fileId == null) return null;
    try {
      final api = await _getDriveApi();
      return await _downloadDriveFileBytes(api, fileId);
    } catch (_) {
      return null;
    }
  }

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

  Future<String> _resolveTargetExcelFileId(
    drive.DriveApi api,
    String folderId,
    String baseExcelId,
  ) async {
    final todayStr = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final todayFileName = 'Baza_$todayStr.xlsx';
    final prefs = await SharedPreferences.getInstance();

    final folderFilter = folderId.trim().isNotEmpty ? " and '${folderId.trim()}' in parents" : '';

    final todayQuery = await api.files.list(
      q: "name = '$todayFileName' and mimeType = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' and trashed = false$folderFilter",
      pageSize: 10,
      spaces: 'drive',
      includeItemsFromAllDrives: true,
      supportsAllDrives: true,
      $fields: 'files(id, name)',
    );

    final todayFiles = todayQuery.files ?? [];
    if (todayFiles.isNotEmpty && todayFiles.first.id != null) {
      final id = todayFiles.first.id!;
      await prefs.setString('daily_excel_date', todayStr);
      await prefs.setString('daily_excel_file_id', id);
      await prefs.setString('daily_excel_file_name', todayFileName);
      return id;
    }

    final chainQuery = await api.files.list(
      q: "name contains 'Baza_' and mimeType = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' and trashed = false$folderFilter",
      orderBy: 'name desc',
      pageSize: 50,
      spaces: 'drive',
      includeItemsFromAllDrives: true,
      supportsAllDrives: true,
      $fields: 'files(id, name)',
    );

    String sourceId = baseExcelId;
    final chainFiles = chainQuery.files ?? [];
    for (final f in chainFiles) {
      final name = f.name ?? '';
      final id = f.id ?? '';
      if (id.isEmpty || name == todayFileName) continue;
      if (RegExp(r'^Baza_\d{4}-\d{2}-\d{2}\.xlsx$').hasMatch(name)) {
        sourceId = id;
        break;
      }
    }

    final sourceBytes = await _downloadDriveFileBytes(api, sourceId);
    final newMeta = drive.File()
      ..name = todayFileName
      ..mimeType = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    if (folderId.trim().isNotEmpty) {
      newMeta.parents = [folderId.trim()];
    }

    final created = await api.files.create(
      newMeta,
      uploadMedia: drive.Media(Stream.value(sourceBytes), sourceBytes.length),
      supportsAllDrives: true,
      $fields: 'id, name',
    );

    final createdId = created.id ?? baseExcelId;
    await prefs.setString('daily_excel_date', todayStr);
    await prefs.setString('daily_excel_file_id', createdId);
    await prefs.setString('daily_excel_file_name', created.name ?? todayFileName);
    return createdId;
  }

  Future<Uint8List> _downloadDriveFileBytes(drive.DriveApi api, String fileId) async {
    final media = await api.files.get(
      fileId,
      downloadOptions: drive.DownloadOptions.fullMedia,
      supportsAllDrives: true,
    ) as drive.Media;

    final List<int> dataStore = [];
    await for (final chunk in media.stream) {
      dataStore.addAll(chunk);
    }
    return Uint8List.fromList(dataStore);
  }

  String _cellStr(List<Data?> row, int idx) {
    if (idx < 0 || idx >= row.length || row[idx]?.value == null) return '';
    final val = row[idx]!.value.toString().trim();
    if (val.startsWith('#') || val.startsWith('Err:')) return '';
    return val;
  }

  void _setPlainTextCell(Sheet sheet, int colIdx, int rowIdx, String text) {
    if (colIdx < 0) return;
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: colIdx, rowIndex: rowIdx)).value =
        TextCellValue(text);
  }

  String _normalizeBatteryCapacityToMah(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final ahMatch = RegExp(r'(\d+(?:[.,]\d+)?)\s*ah\b', caseSensitive: false).firstMatch(trimmed);
    if (ahMatch != null && !trimmed.toLowerCase().contains('mah')) {
      final numVal = double.tryParse(ahMatch.group(1)!.replaceAll(',', '.'));
      if (numVal != null) {
        final mah = (numVal * 1000).round();
        return trimmed.replaceRange(ahMatch.start, ahMatch.end, '${mah}mAh');
      }
    }
    final mahMatch = RegExp(r'(\d+)\s*mah\b', caseSensitive: false).firstMatch(trimmed);
    if (mahMatch != null) {
      return trimmed.replaceRange(mahMatch.start, mahMatch.end, '${mahMatch.group(1)}mAh');
    }
    return trimmed;
  }

  int _findNextInsertRow(Sheet sheet, _SheetColumns cols) {
    int lastDataRow = 0;
    for (int r = 1; r < sheet.maxRows; r++) {
      final row = sheet.row(r);
      final oldVal = _cellStr(row, cols.oldNumber);
      final actVal = _cellStr(row, cols.actualNumber);
      final drawVal = _cellStr(row, cols.drawingName);
      if (oldVal.isNotEmpty || actVal.isNotEmpty || drawVal.isNotEmpty) {
        lastDataRow = r;
      }
    }
    return lastDataRow + 1;
  }

  Map<String, double>? _parsePdfCoords(String raw) {
    if (raw.trim().isEmpty) return null;
    final Map<String, double> out = {};
    for (final part in raw.split(';')) {
      final kv = part.split('=');
      if (kv.length == 2) {
        final v = double.tryParse(kv[1].trim());
        if (v != null) out[kv[0].trim().toLowerCase()] = v;
      }
    }
    if (out.containsKey('x') && out.containsKey('y')) return out;
    return null;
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
    final targetFileId = await _resolveTargetExcelFileId(api, folderId, baseExcelId);
    final bytes = await _downloadDriveFileBytes(api, targetFileId);

    final excel = Excel.decodeBytes(bytes);
    final sheetName = excel.tables.keys.first;
    final sheet = excel.tables[sheetName]!;
    final cols = _SheetColumns.resolve(sheet);

    int updatedRows = 0;
    if (cols.drawingName != -1) {
      for (int r = 1; r < sheet.maxRows; r++) {
        final row = sheet.row(r);
        final oldVal = cols.oldNumber != -1 ? _cellStr(row, cols.oldNumber) : '';
        final actVal = cols.actualNumber != -1 ? _cellStr(row, cols.actualNumber) : '';

        String? matchedPdf;
        if (actVal.isNotEmpty && actVal.toLowerCase() != 'brak') {
          matchedPdf = idToPdf[IdUtils.normalizeRaw(actVal)];
        }
        matchedPdf ??= oldVal.isNotEmpty ? idToPdf[IdUtils.normalizeRaw(oldVal)] : null;

        if (matchedPdf != null && matchedPdf.isNotEmpty) {
          final currentPdf = _cellStr(row, cols.drawingName);
          if (currentPdf != matchedPdf) {
            _setPlainTextCell(sheet, cols.drawingName, r, matchedPdf);
            updatedRows++;
          }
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
        await api.files.update(drive.File(), targetFileId, uploadMedia: uploadMedia, supportsAllDrives: true);
      }
    }

    final activeName = prefs.getString('daily_excel_file_name') ?? '';
    return 'Zaktualizowano kolumnę "Nazwa rysunku" dla $updatedRows opraw w pliku ${activeName.isNotEmpty ? activeName : "Excel"}.';
  }

  Future<String> pullExcelStateToLocal() async {
    final prefs = await SharedPreferences.getInstance();
    final folderId = prefs.getString('drive_folder_id') ?? '';
    final baseExcelId = prefs.getString('base_excel_id') ?? '';
    if (folderId.isEmpty || baseExcelId.isEmpty) {
      throw Exception('Wybierz folder oraz bazowy plik Excel z Dysku Google w Ustawieniach.');
    }

    final api = await _getDriveApi();
    final targetFileId = await _resolveTargetExcelFileId(api, folderId, baseExcelId);
    final bytes = await _downloadDriveFileBytes(api, targetFileId);

    final excel = Excel.decodeBytes(bytes);
    final sheetName = excel.tables.keys.first;
    final sheet = excel.tables[sheetName]!;
    final cols = _SheetColumns.resolve(sheet);

    int importedCount = 0;

    for (int r = 1; r < sheet.maxRows; r++) {
      final row = sheet.row(r);
      final oldRaw = cols.oldNumber != -1 ? _cellStr(row, cols.oldNumber) : '';
      final actRaw = cols.actualNumber != -1 ? _cellStr(row, cols.actualNumber) : '';
      final drawingName = cols.drawingName != -1 ? _cellStr(row, cols.drawingName) : '';

      final isNewOutOfBase = oldRaw.toLowerCase().contains('brak-nowa') || oldRaw.isEmpty;
      final primaryRaw = !isNewOutOfBase ? oldRaw : actRaw;
      if (primaryRaw.isEmpty || primaryRaw.toLowerCase() == 'brak') continue;

      final extractedBase = IdUtils.extractLampIdFromText(primaryRaw);
      if (extractedBase == null) continue;

      final extractedActual = (actRaw.isNotEmpty && actRaw.toLowerCase() != 'brak')
          ? (IdUtils.extractLampIdFromText(actRaw) ?? '')
          : '';

      final modVal = cols.lastModDate != -1 ? _cellStr(row, cols.lastModDate) : '';
      final ostBatVal = cols.ostWymBat != -1 ? _cellStr(row, cols.ostWymBat) : '';
      final batMonthVal = cols.currentMonthBat != -1 ? _cellStr(row, cols.currentMonthBat) : '';
      final batCommVal = cols.batComment != -1 ? _cellStr(row, cols.batComment) : '';

      String recentMonthInfo = '';
      for (int i = cols.recentMonthCols.length - 1; i >= 0; i--) {
        final cIdx = cols.recentMonthCols[i];
        final v = _cellStr(row, cIdx);
        if (v.isNotEmpty) {
          final hName = sheet.row(0)[cIdx]?.value?.toString().trim() ?? '';
          recentMonthInfo = hName.isNotEmpty ? '$hName: $v' : v;
          break;
        }
      }

      final notes = cols.notes != -1 ? _cellStr(row, cols.notes) : '';
      final rawPhotoCell = cols.photoUrl != -1 ? _cellStr(row, cols.photoUrl) : '';
      final photoUrl = _extractUrlFromCell(rawPhotoCell);
      final photoLabel = _extractLabelFromCell(rawPhotoCell);
      final delDate = cols.deletedLamps != -1 ? _cellStr(row, cols.deletedLamps) : '';
      final author = cols.author != -1 ? _cellStr(row, cols.author) : '';
      final coordsRaw = cols.pdfCoords != -1 ? _cellStr(row, cols.pdfCoords) : '';

      final isDeleted = delDate.isNotEmpty;
      final rawEffectiveBat = batMonthVal.isNotEmpty
          ? batMonthVal
          : (recentMonthInfo.isNotEmpty
              ? recentMonthInfo
              : (ostBatVal.isNotEmpty ? ostBatVal : batCommVal));
      final effectiveBatCap = _normalizeBatteryCapacityToMah(rawEffectiveBat);
      final parsedCoords = _parsePdfCoords(coordsRaw);

      final photoDate = extractHumanDateTimeFromText(photoLabel).isNotEmpty
          ? extractHumanDateTimeFromText(photoLabel)
          : extractHumanDateTimeFromText(photoUrl);
      final resolvedDate = photoDate.isNotEmpty
          ? photoDate
          : (delDate.isNotEmpty
              ? extractHumanDateTimeFromText(delDate)
              : extractHumanDateTimeFromText(ostBatVal));

      final status = LampStatus(
        baseId: extractedBase,
        actualId: extractedActual,
        hasBattery: effectiveBatCap.isNotEmpty,
        batteryCapacity: effectiveBatCap,
        batteryTech: '',
        hasModule: modVal.isNotEmpty,
        moduleSpec: modVal,
        isDeleted: isDeleted,
        deletedAt: delDate.isNotEmpty ? extractHumanDateTimeFromText(delDate) : '',
        comment: notes,
        author: author,
        photoDriveUrl: photoUrl,
        isOutOfBase: isNewOutOfBase,
        pdfName: drawingName,
        pageIndex: parsedCoords?['strona']?.toInt() ?? 0,
        pinX: parsedCoords?['x'],
        pinY: parsedCoords?['y'],
        updatedAt: resolvedDate,
      );

      await LocalDb.instance.upsertStatus(status);

      if (parsedCoords != null && drawingName.isNotEmpty) {
        final cx = parsedCoords['x']!;
        final cy = parsedCoords['y']!;
        final halfW = (parsedCoords['w'] ?? 18.0) / 2.0;
        final halfH = (parsedCoords['h'] ?? 5.0) / 2.0;
        final pageIdx = parsedCoords['strona']?.toInt() ?? 0;

        await LocalDb.instance.insertOrUpdateManualPin(
          LampPin(
            pdfName: drawingName,
            pageIndex: pageIdx,
            rawId: extractedBase,
            currentId: extractedActual,
            x0: cx - halfW,
            y0: cy - halfH,
            x1: cx + halfW,
            y1: cy + halfH,
            pageWidth: 2384.0,
            pageHeight: 1684.0,
            isManualPin: true,
          ),
        );
      }

      if (!isDeleted && extractedActual.isNotEmpty && extractedActual != extractedBase) {
        await LocalDb.instance.updatePinCurrentId(extractedBase, extractedActual);
      }
      importedCount++;
    }

    final activeName = prefs.getString('daily_excel_file_name') ?? '';
    return 'Zalogowano (${_googleSignIn.currentUser?.email}) i zsynchronizowano $importedCount opraw z pliku ${activeName.isNotEmpty ? activeName : "Excel"}.';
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
    final targetFileId = await _resolveTargetExcelFileId(api, folderId, baseExcelId);
    final bytes = await _downloadDriveFileBytes(api, targetFileId);
    final excel = Excel.decodeBytes(bytes);
    final sheetName = excel.tables.keys.first;
    final sheet = excel.tables[sheetName]!;
    final cols = _SheetColumns.resolve(sheet);

    int syncedCount = 0;

    for (final item in pending) {
      final int? qId = item.id;
      final String baseId = IdUtils.formatMacId(item.baseId.trim());
      final String actualId = (item.actualId.trim().isNotEmpty && item.actualId.trim().toLowerCase() != 'brak')
          ? IdUtils.formatMacId(item.actualId.trim())
          : '';
      final String localPhotoPath = item.photoLocalPath.trim();

      final fromPhotoName = extractHumanDateTimeFromText(
        item.photoFileName.isNotEmpty ? item.photoFileName : p.basename(localPhotoPath),
      );
      final String photoTimestamp = fromPhotoName.isNotEmpty
          ? fromPhotoName
          : (extractHumanDateTimeFromText(item.photoTakenAt).isNotEmpty
              ? extractHumanDateTimeFromText(item.photoTakenAt)
              : extractHumanDateTimeFromText(item.createdAt));

      String uploadedPhotoUrl = '';
      String uploadedPhotoLabel = '';
      if (localPhotoPath.isNotEmpty && File(localPhotoPath).existsSync()) {
        final photoFile = File(localPhotoPath);
        final ts = DateFormat('yyyy-MM-dd_HHmmss').format(DateTime.now());
        final idForName = (actualId.isNotEmpty ? actualId : baseId).replaceAll(':', '-');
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

        final fileId = createdPhoto.id;
        if (fileId != null && fileId.isNotEmpty) {
          try {
            await api.permissions.create(
              drive.Permission()
                ..type = 'anyone'
                ..role = 'reader',
              fileId,
              supportsAllDrives: true,
            );
          } catch (_) {}
          uploadedPhotoUrl = 'https://drive.google.com/file/d/$fileId/view?usp=sharing';
          uploadedPhotoLabel = drivePhotoName;
        } else {
          uploadedPhotoUrl = createdPhoto.webViewLink ?? '';
          uploadedPhotoLabel = drivePhotoName;
        }
      }

      int targetRow = -1;
      final normBase = IdUtils.normalizeRaw(baseId);
      final normActual = actualId.isNotEmpty ? IdUtils.normalizeRaw(actualId) : '';

      for (int r = 1; r < sheet.maxRows; r++) {
        final row = sheet.row(r);
        final oldVal = cols.oldNumber != -1 ? _cellStr(row, cols.oldNumber) : '';
        final actVal = cols.actualNumber != -1 ? _cellStr(row, cols.actualNumber) : '';

        if (oldVal.isNotEmpty && !oldVal.toLowerCase().contains('brak-nowa') && IdUtils.normalizeRaw(oldVal) == normBase) {
          targetRow = r;
          break;
        }
        if (actVal.isNotEmpty && actVal.toLowerCase() != 'brak') {
          final normRowAct = IdUtils.normalizeRaw(actVal);
          if (normRowAct == normBase || (normActual.isNotEmpty && normRowAct == normActual)) {
            targetRow = r;
            break;
          }
        }
      }

      if (targetRow == -1) {
        targetRow = _findNextInsertRow(sheet, cols);
        final idToInsert = actualId.isNotEmpty ? actualId : baseId;
        _setPlainTextCell(sheet, cols.oldNumber, targetRow, 'brak-nowa oprawa');
        _setPlainTextCell(sheet, cols.actualNumber, targetRow, idToInsert);
      } else {
        final existingOld = cols.oldNumber != -1 ? _cellStr(sheet.row(targetRow), cols.oldNumber) : '';
        if (actualId.isNotEmpty && IdUtils.normalizeRaw(actualId) != IdUtils.normalizeRaw(existingOld)) {
          _setPlainTextCell(sheet, cols.actualNumber, targetRow, actualId);
        }
      }

      if (item.pdfName.trim().isNotEmpty) {
        _setPlainTextCell(sheet, cols.drawingName, targetRow, item.pdfName.trim());
      }

      if (item.hasModule) {
        final modEntry = item.moduleSpec.trim().isNotEmpty
            ? '$photoTimestamp (${item.moduleSpec.trim()})'
            : photoTimestamp;
        _setPlainTextCell(sheet, cols.lastModDate, targetRow, modEntry);
      }

      if (item.hasBattery) {
        final normCap = _normalizeBatteryCapacityToMah(item.batteryCapacity);
        final batParts = <String>[];
        if (normCap.isNotEmpty) batParts.add(normCap);
        if (item.batteryTech.trim().isNotEmpty) batParts.add(item.batteryTech.trim());
        final batEntry = batParts.isNotEmpty ? batParts.join(' ') : photoTimestamp;

        _setPlainTextCell(sheet, cols.currentMonthBat, targetRow, batEntry);
        _setPlainTextCell(sheet, cols.ostWymBat, targetRow, photoTimestamp);
        if (cols.batComment != -1) {
          _setPlainTextCell(sheet, cols.batComment, targetRow, batEntry);
        }
      }

      if (item.isDeleted) {
        final delTime = item.deletedAt.trim().isNotEmpty
            ? extractHumanDateTimeFromText(item.deletedAt)
            : photoTimestamp;
        _setPlainTextCell(sheet, cols.deletedLamps, targetRow, delTime);
      }

      if (item.comment.trim().isNotEmpty) {
        _setPlainTextCell(sheet, cols.notes, targetRow, item.comment.trim());
      }

      if (uploadedPhotoUrl.isNotEmpty && cols.photoUrl != -1) {
        final safeLabel = (uploadedPhotoLabel.isNotEmpty ? uploadedPhotoLabel : uploadedPhotoUrl)
            .replaceAll('"', '');
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.photoUrl, rowIndex: targetRow)).value =
            FormulaCellValue('=HYPERLINK("$uploadedPhotoUrl", "$safeLabel")');
      }

      if (item.author.trim().isNotEmpty) {
        _setPlainTextCell(sheet, cols.author, targetRow, item.author.trim());
      }

      final pinOnMap = await LocalDb.instance.findPinByAnyId(actualId.isNotEmpty ? actualId : baseId);
      if (pinOnMap != null && (pinOnMap.isManualPin || item.pinX != null)) {
        final cx = ((pinOnMap.x0 + pinOnMap.x1) / 2.0).toStringAsFixed(1);
        final cy = ((pinOnMap.y0 + pinOnMap.y1) / 2.0).toStringAsFixed(1);
        final w = (pinOnMap.x1 - pinOnMap.x0).abs().toStringAsFixed(1);
        final h = (pinOnMap.y1 - pinOnMap.y0).abs().toStringAsFixed(1);
        final coordsStr = 'strona=${pinOnMap.pageIndex}; x=$cx; y=$cy; w=$w; h=$h';
        _setPlainTextCell(sheet, cols.pdfCoords, targetRow, coordsStr);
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
      await api.files.update(drive.File(), targetFileId, uploadMedia: uploadMedia, supportsAllDrives: true);
    }

    final appDir = await getApplicationDocumentsDirectory();
    final localBackup = File(p.join(appDir.path, 'ostatni_stan_excel.xlsx'));
    if (updatedBytes != null) {
      await localBackup.writeAsBytes(updatedBytes);
    }

    final activeName = prefs.getString('daily_excel_file_name') ?? '';
    return 'Zsynchronizowano $syncedCount zmian do pliku ${activeName.isNotEmpty ? activeName : "Excel"} na Dysku Google.';
  }

  Future<String> exportAllPinsCoordsToExcel() async {
    final prefs = await SharedPreferences.getInstance();
    final folderId = prefs.getString('drive_folder_id') ?? '';
    final baseExcelId = prefs.getString('base_excel_id') ?? '';
    if (folderId.isEmpty || baseExcelId.isEmpty) {
      throw Exception('Wybierz folder oraz plik Excel na Dysku Google w Ustawieniach.');
    }

    final allPins = await LocalDb.instance.getAllPins();
    if (allPins.isEmpty) {
      return 'Brak zaindeksowanych opraw do wyeksportowania.';
    }

    final Map<String, LampPin> pinByNormId = {};
    for (final pin in allPins) {
      pinByNormId.putIfAbsent(IdUtils.normalizeRaw(pin.rawId), () => pin);
      if (pin.currentId.isNotEmpty && pin.currentId.toLowerCase() != 'brak') {
        pinByNormId.putIfAbsent(IdUtils.normalizeRaw(pin.currentId), () => pin);
      }
    }

    final api = await _getDriveApi();
    final targetFileId = await _resolveTargetExcelFileId(api, folderId, baseExcelId);
    final bytes = await _downloadDriveFileBytes(api, targetFileId);

    final excel = Excel.decodeBytes(bytes);
    final sheetName = excel.tables.keys.first;
    final sheet = excel.tables[sheetName]!;
    final cols = _SheetColumns.resolve(sheet);

    if (cols.pdfCoords == -1) {
      return 'W arkuszu nie znaleziono kolumny "Współrzędne PDF".';
    }

    int updatedRows = 0;
    for (int r = 1; r < sheet.maxRows; r++) {
      final row = sheet.row(r);
      final oldVal = cols.oldNumber != -1 ? _cellStr(row, cols.oldNumber) : '';
      final actVal = cols.actualNumber != -1 ? _cellStr(row, cols.actualNumber) : '';

      LampPin? matchedPin;
      if (actVal.isNotEmpty && actVal.toLowerCase() != 'brak') {
        matchedPin = pinByNormId[IdUtils.normalizeRaw(actVal)];
      }
      matchedPin ??= oldVal.isNotEmpty ? pinByNormId[IdUtils.normalizeRaw(oldVal)] : null;
      if (matchedPin == null) continue;

      final cx = ((matchedPin.x0 + matchedPin.x1) / 2.0).toStringAsFixed(1);
      final cy = ((matchedPin.y0 + matchedPin.y1) / 2.0).toStringAsFixed(1);
      final w = (matchedPin.x1 - matchedPin.x0).abs().toStringAsFixed(1);
      final h = (matchedPin.y1 - matchedPin.y0).abs().toStringAsFixed(1);
      final coordsStr = 'strona=${matchedPin.pageIndex}; x=$cx; y=$cy; w=$w; h=$h';

      if (_cellStr(row, cols.pdfCoords) != coordsStr) {
        _setPlainTextCell(sheet, cols.pdfCoords, r, coordsStr);
        updatedRows++;
      }
      if (cols.drawingName != -1 && _cellStr(row, cols.drawingName).isEmpty) {
        _setPlainTextCell(sheet, cols.drawingName, r, matchedPin.pdfName);
      }
    }

    if (updatedRows > 0) {
      final encoded = excel.encode();
      if (encoded != null) {
        await api.files.update(
          drive.File(),
          targetFileId,
          uploadMedia: drive.Media(Stream.value(Uint8List.fromList(encoded)), encoded.length),
          supportsAllDrives: true,
        );
      }
    }

    return 'Zapisano współrzędne PDF dla $updatedRows opraw w arkuszu Excel.';
  }
}
```[cite: 10]

---

### 2. `lib/widgets/lamp_action_sheet.dart`

```dart
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/lamp_record.dart';
import '../services/google_sync_service.dart';
import '../services/id_utils.dart';
import '../services/local_db.dart';

class LampActionSheet extends StatefulWidget {
  final LampPin pin;
  final LampStatus? existingStatus;
  final String? prefilledScannedId;
  final String? initialComment;

  const LampActionSheet({
    super.key,
    required this.pin,
    this.existingStatus,
    this.prefilledScannedId,
    this.initialComment,
  });

  @override
  State<LampActionSheet> createState() => _LampActionSheetState();
}

class _LampActionSheetState extends State<LampActionSheet> {
  late TextEditingController _actualIdCtrl;
  late TextEditingController _batteryCapCtrl;
  late TextEditingController _batteryTechCtrl;
  late TextEditingController _moduleSpecCtrl;
  late TextEditingController _commentCtrl;

  bool _hasBattery = false;
  bool _hasModule = false;
  bool _isDeleted = false;

  bool _showManualCapField = false;
  bool _showManualTechField = false;
  bool _showManualModField = false;

  String _photoLocalPath = '';
  String _photoFileName = '';
  String _photoTakenAt = '';
  String _historyDateLabel = '';
  Uint8List? _remotePhotoBytes;
  bool _loadingRemotePhoto = false;
  bool _saving = false;

  static const List<String> _batteryCapacities = [
    '1500mAh',
    '1600mAh',
    '2400mAh',
    '3000mAh',
    '4000mAh',
    '4500mAh',
    '8000mAh',
  ];
  static const List<String> _batteryTechs = ['LiFePO4', 'NiMH', 'NiCd'];
  static const List<String> _modulePowers = ['1W', '2W', '3W', '5W'];

  String _normalizeInitCapToMah(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final ahMatch = RegExp(r'^(\d+(?:[.,]\d+)?)\s*ah$', caseSensitive: false).firstMatch(trimmed);
    if (ahMatch != null) {
      final val = double.tryParse(ahMatch.group(1)!.replaceAll(',', '.'));
      if (val != null) return '${(val * 1000).round()}mAh';
    }
    final numOnly = RegExp(r'^(\d+)$').firstMatch(trimmed);
    if (numOnly != null) {
      return '${numOnly.group(1)}mAh';
    }
    final mahMatch = RegExp(r'^(\d+)\s*mah$', caseSensitive: false).firstMatch(trimmed);
    if (mahMatch != null) {
      return '${mahMatch.group(1)}mAh';
    }
    return trimmed;
  }

  String _resolvePhotoDateLabel({
    required String localPath,
    required String fileName,
    required String driveUrl,
    required String fallbackUpdatedAt,
  }) {
    for (final candidate in [fileName, p.basename(localPath), driveUrl]) {
      final extracted = GoogleSyncService.extractHumanDateTimeFromText(candidate);
      if (extracted.isNotEmpty) return extracted;
    }
    return GoogleSyncService.extractHumanDateTimeFromText(fallbackUpdatedAt);
  }

  @override
  void initState() {
    super.initState();
    final st = widget.existingStatus;

    final initialActual = (widget.prefilledScannedId != null && widget.prefilledScannedId!.isNotEmpty)
        ? IdUtils.formatMacId(widget.prefilledScannedId!)
        : (st?.actualId.isNotEmpty == true ? st!.actualId : '');

    final initCap = _normalizeInitCapToMah(st?.batteryCapacity ?? '');
    final initTech = st?.batteryTech ?? '';
    final initMod = st?.moduleSpec ?? '';
    final initComment = (widget.initialComment != null && widget.initialComment!.isNotEmpty)
        ? widget.initialComment!
        : (st?.comment ?? '');

    _actualIdCtrl = TextEditingController(text: initialActual);
    _batteryCapCtrl = TextEditingController(text: initCap);
    _batteryTechCtrl = TextEditingController(text: initTech);
    _moduleSpecCtrl = TextEditingController(text: initMod);
    _commentCtrl = TextEditingController(text: initComment);

    _hasBattery = st?.hasBattery ?? false;
    _hasModule = st?.hasModule ?? false;
    _isDeleted = st?.isDeleted ?? false;
    _photoLocalPath = st?.photoLocalPath ?? '';
    _photoFileName = _photoLocalPath.isNotEmpty ? p.basename(_photoLocalPath) : '';

    final resolvedPhotoDate = _resolvePhotoDateLabel(
      localPath: _photoLocalPath,
      fileName: _photoFileName,
      driveUrl: st?.photoDriveUrl ?? '',
      fallbackUpdatedAt: st?.updatedAt ?? '',
    );
    _photoTakenAt = resolvedPhotoDate;
    _historyDateLabel = resolvedPhotoDate;

    _showManualCapField = initCap.isNotEmpty && !_batteryCapacities.contains(initCap);
    _showManualTechField = initTech.isNotEmpty && !_batteryTechs.contains(initTech);
    _showManualModField = initMod.isNotEmpty && !_modulePowers.contains(initMod);

    if ((_photoLocalPath.isEmpty || !File(_photoLocalPath).existsSync()) &&
        (st?.photoDriveUrl ?? '').isNotEmpty) {
      _tryLoadDrivePhoto(st!.photoDriveUrl);
    }
  }

  Future<void> _tryLoadDrivePhoto(String driveUrl) async {
    if (_loadingRemotePhoto) return;
    setState(() => _loadingRemotePhoto = true);
    try {
      final bytes = await GoogleSyncService.instance.downloadPhotoBytesByUrl(driveUrl);
      if (mounted && bytes != null && bytes.isNotEmpty) {
        setState(() => _remotePhotoBytes = bytes);
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingRemotePhoto = false);
    }
  }

  @override
  void dispose() {
    _actualIdCtrl.dispose();
    _batteryCapCtrl.dispose();
    _batteryTechCtrl.dispose();
    _moduleSpecCtrl.dispose();
    _commentCtrl.dispose();
    super.dispose();
  }

  Future<void> _takePhoto() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(source: ImageSource.camera, imageQuality: 85);
    if (picked == null) return;

    final now = DateTime.now();
    final tsStamp = DateFormat('yyyy-MM-dd_HHmmss').format(now);
    final humanDateTime = DateFormat('yyyy-MM-dd HH:mm').format(now);

    final rawActual = _actualIdCtrl.text.trim();
    final idPart = (rawActual.isNotEmpty && rawActual.toLowerCase() != 'brak')
        ? IdUtils.formatMacId(rawActual).replaceAll(':', '-')
        : widget.pin.rawId.replaceAll(':', '-');

    final ext = p.extension(picked.path).isNotEmpty ? p.extension(picked.path) : '.jpg';
    final fileName = '${tsStamp}_$idPart$ext';

    final appDir = await getApplicationDocumentsDirectory();
    final photosDir = Directory(p.join(appDir.path, 'zdjecia_audyt'));
    if (!photosDir.existsSync()) photosDir.createSync(recursive: true);

    final savedPath = p.join(photosDir.path, fileName);
    await File(picked.path).copy(savedPath);

    if (!mounted) return;
    setState(() {
      _photoLocalPath = savedPath;
      _photoFileName = fileName;
      _photoTakenAt = humanDateTime;
      _historyDateLabel = humanDateTime;
      _remotePhotoBytes = null;
    });
  }

  Future<void> _openFullPhotoPreview() async {
    final hasLocal = _photoLocalPath.isNotEmpty && File(_photoLocalPath).existsSync();
    final driveUrl = widget.existingStatus?.photoDriveUrl ?? '';

    if (!hasLocal && _remotePhotoBytes == null && driveUrl.isNotEmpty) {
      await _tryLoadDrivePhoto(driveUrl);
    }

    if (!mounted) return;
    if (!hasLocal && _remotePhotoBytes == null && driveUrl.isEmpty) return;

    final previewDate = _resolvePhotoDateLabel(
      localPath: _photoLocalPath,
      fileName: _photoFileName,
      driveUrl: driveUrl,
      fallbackUpdatedAt: _photoTakenAt.isNotEmpty ? _photoTakenAt : _historyDateLabel,
    );

    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppBar(
              backgroundColor: Colors.black87,
              foregroundColor: Colors.white,
              automaticallyImplyLeading: false,
              title: Text(
                'Zdjęcie: ${widget.pin.rawId}',
                style: const TextStyle(fontSize: 14),
              ),
              actions: [
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(ctx).pop(),
                ),
              ],
            ),
            Flexible(
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 5.0,
                child: hasLocal
                    ? Image.file(File(_photoLocalPath), fit: BoxFit.contain)
                    : (_remotePhotoBytes != null
                        ? Image.memory(_remotePhotoBytes!, fit: BoxFit.contain)
                        : Padding(
                            padding: const EdgeInsets.all(20),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.cloud_done, color: Colors.lightBlueAccent, size: 48),
                                const SizedBox(height: 12),
                                const Text(
                                  'Link do zdjęcia w arkuszu:',
                                  style: TextStyle(color: Colors.white70),
                                ),
                                const SizedBox(height: 6),
                                SelectableText(
                                  driveUrl,
                                  style: const TextStyle(color: Colors.lightBlueAccent, fontSize: 12),
                                ),
                              ],
                            ),
                          )),
              ),
            ),
            if (previewDate.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  'Data i godzina: $previewDate',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);

    try {
      final prefs = await SharedPreferences.getInstance();
      final author = prefs.getString('author_name') ?? '';
      final now = DateTime.now();
      final isoNow = now.toIso8601String();
      final dateTimeStr = _photoTakenAt.isNotEmpty
          ? _photoTakenAt
          : (_historyDateLabel.isNotEmpty
              ? _historyDateLabel
              : DateFormat('yyyy-MM-dd HH:mm').format(now));

      final baseId = IdUtils.formatMacId(widget.pin.rawId);
      final rawActual = _actualIdCtrl.text.trim();
      final actualId = (rawActual.isNotEmpty && rawActual.toLowerCase() != 'brak')
          ? IdUtils.formatMacId(rawActual)
          : '';

      final batCap = _normalizeInitCapToMah(_batteryCapCtrl.text);
      final batTech = _batteryTechCtrl.text.trim();
      final modSpec = _moduleSpecCtrl.text.trim();
      final comment = _commentCtrl.text.trim();
      final deletedAtStr = _isDeleted
          ? (widget.existingStatus?.deletedAt.isNotEmpty == true
              ? widget.existingStatus!.deletedAt
              : dateTimeStr)
          : '';

      final status = LampStatus(
        baseId: baseId,
        actualId: actualId,
        hasBattery: _hasBattery,
        batteryCapacity: _hasBattery ? batCap : '',
        batteryTech: _hasBattery ? batTech : '',
        hasModule: _hasModule,
        moduleSpec: _hasModule ? modSpec : '',
        isDeleted: _isDeleted,
        deletedAt: deletedAtStr,
        comment: comment,
        author: author,
        photoLocalPath: _photoLocalPath.isNotEmpty
            ? _photoLocalPath
            : (widget.existingStatus?.photoLocalPath ?? ''),
        photoDriveUrl: widget.existingStatus?.photoDriveUrl ?? '',
        isOutOfBase: widget.pin.isManualPin || (widget.existingStatus?.isOutOfBase ?? false),
        pdfName: widget.pin.pdfName,
        pageIndex: widget.pin.pageIndex,
        pinX: (widget.pin.x0 + widget.pin.x1) / 2,
        pinY: (widget.pin.y0 + widget.pin.y1) / 2,
        updatedAt: dateTimeStr,
      );

      await LocalDb.instance.upsertStatus(status);

      if (!_isDeleted && actualId.isNotEmpty && actualId != baseId) {
        await LocalDb.instance.updatePinCurrentId(baseId, actualId);
      }

      final resolvedFileName = _photoFileName.isNotEmpty
          ? _photoFileName
          : (_photoLocalPath.isNotEmpty ? p.basename(_photoLocalPath) : '');

      final queueItem = SyncQueueItem(
        baseId: baseId,
        actualId: actualId,
        hasBattery: _hasBattery,
        batteryCapacity: _hasBattery ? batCap : '',
        batteryTech: _hasBattery ? batTech : '',
        hasModule: _hasModule,
        moduleSpec: _hasModule ? modSpec : '',
        isDeleted: _isDeleted,
        deletedAt: deletedAtStr,
        comment: comment,
        author: author,
        photoLocalPath: _photoLocalPath,
        photoFileName: resolvedFileName,
        photoTakenAt: dateTimeStr,
        isOutOfBase: widget.pin.isManualPin || (widget.existingStatus?.isOutOfBase ?? false),
        pdfName: widget.pin.pdfName,
        pageIndex: widget.pin.pageIndex,
        pinX: (widget.pin.x0 + widget.pin.x1) / 2,
        pinY: (widget.pin.y0 + widget.pin.y1) / 2,
        createdAt: isoNow,
        synced: 0,
      );

      await LocalDb.instance.enqueueAction(queueItem);

      if (!mounted) return;
      Navigator.of(context).pop(true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.existingStatus;
    final hasLocalPhoto = _photoLocalPath.isNotEmpty && File(_photoLocalPath).existsSync();
    final hasRemotePhoto = _remotePhotoBytes != null;
    final hasDriveLink = (st?.photoDriveUrl ?? '').isNotEmpty;
    final hasAnyPhoto = hasLocalPhoto || hasRemotePhoto || hasDriveLink;

    Color badgeBg = const Color(0xFF1565C0);
    Color badgeText = Colors.white;
    if (_isDeleted) {
      badgeBg = Colors.red.shade900;
      badgeText = Colors.white;
    } else if (_hasBattery && _hasModule) {
      badgeBg = const Color(0xFF9C27B0);
      badgeText = const Color(0xFFFF1744);
    } else if (_hasBattery) {
      badgeBg = const Color(0xFF9C27B0);
      badgeText = Colors.white;
    } else if (_hasModule) {
      badgeBg = const Color(0xFFD32F2F);
      badgeText = Colors.white;
    }

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 14,
          bottom: MediaQuery.of(context).viewInsets.bottom + 14,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  IconButton(
                    tooltip: 'Powrót do mapy',
                    icon: const Icon(Icons.arrow_back),
                    onPressed: () => Navigator.of(context).pop(false),
                  ),
                  const Text('Oprawa: ', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: badgeBg,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      widget.pin.rawId,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: badgeText,
                      ),
                    ),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('Wróć'),
                  ),
                ],
              ),
              Text(
                'Rysunek: ${widget.pin.pdfName}',
                style: const TextStyle(fontSize: 12, color: Colors.black54),
                overflow: TextOverflow.ellipsis,
              ),
              const Divider(),

              if (st != null && (st.hasBattery || st.hasModule || st.isDeleted || st.comment.isNotEmpty || hasAnyPhoto))
                Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.amber.shade400),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (hasAnyPhoto)
                        GestureDetector(
                          onTap: _openFullPhotoPreview,
                          child: Container(
                            width: 72,
                            height: 72,
                            margin: const EdgeInsets.only(right: 10),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Colors.blueGrey),
                              color: Colors.grey.shade200,
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: hasLocalPhoto
                                ? Image.file(File(_photoLocalPath), fit: BoxFit.cover)
                                : (hasRemotePhoto
                                    ? Image.memory(_remotePhotoBytes!, fit: BoxFit.cover)
                                    : (_loadingRemotePhoto
                                        ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                                        : const Column(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            children: [
                                              Icon(Icons.cloud_done, color: Colors.blue),
                                              Text('Dysk foto', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
                                            ],
                                          ))),
                          ),
                        ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Historia oprawy:',
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                            if (st.hasBattery)
                              Text(
                                '• Bateria: ${st.batteryCapacity.isNotEmpty ? st.batteryCapacity : "wymieniona"}'
                                '${st.batteryTech.isNotEmpty ? " (${st.batteryTech})" : ""}',
                                style: const TextStyle(fontSize: 12, color: Color(0xFF6A1B9A), fontWeight: FontWeight.w600),
                              ),
                            if (st.hasModule)
                              Text(
                                '• Moduł: ${st.moduleSpec.isNotEmpty ? st.moduleSpec : "wymieniony"}',
                                style: const TextStyle(fontSize: 12, color: Color(0xFFC62828), fontWeight: FontWeight.w600),
                              ),
                            if (st.isDeleted)
                              Text(
                                '• Usunięta: ${st.deletedAt.isNotEmpty ? GoogleSyncService.extractHumanDateTimeFromText(st.deletedAt) : "tak"}',
                                style: const TextStyle(fontSize: 12, color: Colors.red, fontWeight: FontWeight.bold),
                              ),
                            if (_historyDateLabel.isNotEmpty)
                              Text(
                                '• Data / godzina: $_historyDateLabel',
                                style: const TextStyle(fontSize: 11, color: Colors.black87),
                              ),
                            if (hasAnyPhoto)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: InkWell(
                                  onTap: _openFullPhotoPreview,
                                  child: const Text(
                                    'Dotknij miniaturę, aby otworzyć zdjęcie',
                                    style: TextStyle(fontSize: 11, color: Colors.blue, decoration: TextDecoration.underline),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

              TextField(
                controller: _actualIdCtrl,
                decoration: const InputDecoration(
                  labelText: 'Aktualny numer oprawy (opcjonalnie po wymianie)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),

              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Wymiana baterii'),
                value: _hasBattery,
                onChanged: (v) => setState(() => _hasBattery = v ?? false),
              ),
              if (_hasBattery) ...[
                Row(
                  children: [
                    const Text('Pojemność (mAh): ', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final cap in _batteryCapacities)
                            ChoiceChip(
                              label: Text(cap, style: const TextStyle(fontSize: 12)),
                              selected: _batteryCapCtrl.text == cap && !_showManualCapField,
                              onSelected: (_) {
                                setState(() {
                                  _showManualCapField = false;
                                  _batteryCapCtrl.text = cap;
                                });
                              },
                            ),
                          IconButton(
                            tooltip: 'Wpisz ręcznie pojemność w mAh',
                            icon: const Icon(Icons.edit, size: 18),
                            onPressed: () => setState(() => _showManualCapField = !_showManualCapField),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (_showManualCapField) ...[
                  const SizedBox(height: 6),
                  TextField(
                    controller: _batteryCapCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Pojemność baterii w mAh (wpis ręczny, np. 2400mAh)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Text('Technologia: ', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final tech in _batteryTechs)
                            ChoiceChip(
                              label: Text(tech, style: const TextStyle(fontSize: 12)),
                              selected: _batteryTechCtrl.text == tech && !_showManualTechField,
                              onSelected: (_) {
                                setState(() {
                                  _showManualTechField = false;
                                  _batteryTechCtrl.text = tech;
                                });
                              },
                            ),
                          IconButton(
                            tooltip: 'Wpisz ręcznie technologię',
                            icon: const Icon(Icons.edit, size: 18),
                            onPressed: () => setState(() => _showManualTechField = !_showManualTechField),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (_showManualTechField) ...[
                  const SizedBox(height: 6),
                  TextField(
                    controller: _batteryTechCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Technologia baterii (wpis ręczny)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
              ],

              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Wymiana modułu'),
                value: _hasModule,
                onChanged: (v) => setState(() => _hasModule = v ?? false),
              ),
              if (_hasModule) ...[
                Row(
                  children: [
                    const Text('Moc modułu: ', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final pow in _modulePowers)
                            ChoiceChip(
                              label: Text(pow, style: const TextStyle(fontSize: 12)),
                              selected: _moduleSpecCtrl.text == pow && !_showManualModField,
                              onSelected: (_) {
                                setState(() {
                                  _showManualModField = false;
                                  _moduleSpecCtrl.text = pow;
                                });
                              },
                            ),
                          IconButton(
                            tooltip: 'Wpisz ręcznie moc / opis modułu',
                            icon: const Icon(Icons.edit, size: 18),
                            onPressed: () => setState(() => _showManualModField = !_showManualModField),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (_showManualModField) ...[
                  const SizedBox(height: 6),
                  TextField(
                    controller: _moduleSpecCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Moc / opis modułu (wpis ręczny)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
              ],

              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Lampa usunięta z obiektu (skreślenie na planie)'),
                value: _isDeleted,
                onChanged: (v) => setState(() => _isDeleted = v ?? false),
              ),
              const SizedBox(height: 6),

              TextField(
                controller: _commentCtrl,
                decoration: const InputDecoration(
                  labelText: 'Uwagi / komentarz',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),

              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _takePhoto,
                      icon: const Icon(Icons.camera_alt),
                      label: Text(hasAnyPhoto ? 'Zrób nowe zdjęcie' : 'Zrób zdjęcie'),
                    ),
                  ),
                  if (hasAnyPhoto) ...[
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _openFullPhotoPreview,
                      icon: const Icon(Icons.zoom_in),
                      label: const Text('Podgląd'),
                    ),
                  ],
                ],
              ),
              if (_photoTakenAt.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Data i godzina: $_photoTakenAt', style: const TextStyle(fontSize: 11, color: Colors.black54)),
                ),

              const SizedBox(height: 14),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 13)),
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.save),
                label: const Text('ZAPISZ I WRÓĆ DO MAPY'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
```[cite: 11]

---

### 3. `lib/screens/map_home_screen.dart`

```dart
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/lamp_record.dart';
import '../services/google_sync_service.dart';
import '../services/id_utils.dart';
import '../services/local_db.dart';
import '../widgets/lamp_action_sheet.dart';
import 'scanner_screen.dart';
import 'settings_screen.dart';

class MapHomeScreen extends StatefulWidget {
  const MapHomeScreen({super.key});

  @override
  State<MapHomeScreen> createState() => _MapHomeScreenState();
}

class _MapHomeScreenState extends State<MapHomeScreen> {
  List<String> _pdfNames = [];
  String _selectedPdf = '';
  String? _selectedPdfFilePath;
  int _selectedPage = 0;

  List<LampPin> _pagePins = [];
  LampStatusMap _statuses = {};
  int _pendingSyncCount = 0;
  bool _isSyncing = false;

  bool _deleteMode = false;
  final TextEditingController _searchCtrl = TextEditingController();

  String? _lastHighlightedId;
  LampPin? _pendingVerifyPin;
  String? _pendingVerifyScannedId;

  String? _pendingRelocateBaseId;
  String? _pendingNewLampIdToPlace;

  final PdfViewerController _pdfController = PdfViewerController();
  double _currentZoom = 1.0;

  @override
  void initState() {
    super.initState();
    _pdfController.addListener(_onPdfCameraChanged);
    _reloadAll();
  }

  void _onPdfCameraChanged() {
    if (!_pdfController.isReady) return;
    final z = _pdfController.currentZoom;
    if ((z - _currentZoom).abs() > 0.12 && mounted) {
      setState(() => _currentZoom = z);
    }
  }

  @override
  void dispose() {
    _pdfController.removeListener(_onPdfCameraChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _stepZoom(double factor) {
    if (!_pdfController.isReady) return;
    final current = _pdfController.currentZoom;
    final target = (current * factor).clamp(0.5, 24.0);
    final actualFactor = target / current;
    if ((actualFactor - 1.0).abs() < 0.001) return;

    final view = _pdfController.viewSize;
    final pivot = Offset(view.width / 2.0, view.height / 2.0);
    final nextMatrix = Matrix4.identity()
      ..translate(pivot.dx, pivot.dy)
      ..scale(actualFactor)
      ..translate(-pivot.dx, -pivot.dy)
      ..multiply(_pdfController.value);

    _pdfController.goTo(nextMatrix);
    setState(() => _currentZoom = target);
  }

  List<LampPin> _deduplicatePins(List<LampPin> rawPins) {
    final List<LampPin> unique = [];
    final Set<String> seenKeys = {};

    for (final pin in rawPins) {
      final normId = IdUtils.normalizeRaw(pin.rawId);
      final cx = (pin.x0 + pin.x1) / 2.0;
      final cy = (pin.y0 + pin.y1) / 2.0;
      final bucketX = (cx / 12.0).round();
      final bucketY = (cy / 12.0).round();
      final key = '$normId|$bucketX|$bucketY';

      if (!pin.isManualPin && seenKeys.contains(key)) {
        continue;
      }
      seenKeys.add(key);
      unique.add(pin);
    }
    return unique;
  }

  Future<void> _reloadAll() async {
    final prefs = await SharedPreferences.getInstance();
    final pdfs = prefs.getStringList('loaded_pdfs') ?? [];
    final statuses = await LocalDb.instance.getAllStatusesMap();
    final pending = await LocalDb.instance.getPendingCount();

    setState(() {
      _pdfNames = pdfs;
      if (_selectedPdf.isEmpty && pdfs.isNotEmpty) {
        _selectedPdf = pdfs.first;
      }
      _statuses = statuses;
      _pendingSyncCount = pending;
    });

    if (_selectedPdf.isNotEmpty) {
      await _loadPdfPageData(_selectedPdf, _selectedPage);
    }
  }

  Future<void> _loadPdfPageData(String pdfName, int pageIndex) async {
    final rawPins = await LocalDb.instance.getPinsForPage(pdfName, pageIndex);
    final pins = _deduplicatePins(rawPins);
    final appDir = await getApplicationDocumentsDirectory();
    final pdfPath = p.join(appDir.path, 'rzuty_pdf', pdfName);

    if (!mounted) return;
    setState(() {
      _pagePins = pins;
      _selectedPdfFilePath = File(pdfPath).existsSync() ? pdfPath : null;
    });
  }

  void _zoomToPin(LampPin pin) {
    if (!_pdfController.isReady) return;
    final pageNumber = pin.pageIndex + 1;
    final page = _pdfController.pages.where((pg) => pg.pageNumber == pageNumber).firstOrNull;
    if (page == null) return;

    const double margin = 60.0;
    final left = (pin.x0 - margin).clamp(0.0, page.width);
    final right = (pin.x1 + margin).clamp(0.0, page.width);
    final top = (pin.y0 - margin).clamp(0.0, page.height);
    final bottom = (pin.y1 + margin).clamp(0.0, page.height);

    final targetRect = Rect.fromLTRB(left, top, right, bottom);
    final matrix = _pdfController.calcMatrixForRect(targetRect);
    _pdfController.goTo(matrix);
  }

  Future<void> _locateIdOnMap(String rawQuery, {bool openSheetAfter = false}) async {
    final clean = rawQuery.trim();
    if (clean.isEmpty) return;

    final formattedId = IdUtils.formatMacId(clean);
    LampPin? foundPin = await LocalDb.instance.findPinByAnyId(formattedId);

    if (foundPin == null) {
      final qLower = clean.toLowerCase().replaceAll('-', '');
      for (final p in _pagePins) {
        final rNorm = p.rawId.toLowerCase().replaceAll('-', '');
        final cNorm = p.currentId.toLowerCase().replaceAll('-', '');
        if (rNorm.contains(qLower) || cNorm.contains(qLower)) {
          foundPin = p;
          break;
        }
      }
    }

    if (foundPin != null) {
      if (_selectedPdf != foundPin.pdfName || _selectedPage != foundPin.pageIndex) {
        setState(() {
          _selectedPdf = foundPin!.pdfName;
          _selectedPage = foundPin.pageIndex;
        });
        await _loadPdfPageData(foundPin.pdfName, foundPin.pageIndex);
      }

      setState(() {
        _lastHighlightedId = foundPin!.rawId;
        _pendingVerifyPin = openSheetAfter ? null : foundPin;
        _pendingVerifyScannedId = formattedId;
      });

      WidgetsBinding.instance.addPostFrameCallback((_) => _zoomToPin(foundPin!));

      if (openSheetAfter) {
        await _openLampActionSheet(foundPin, prefilledScannedId: formattedId);
      }
    } else if (!openSheetAfter) {
      if (!mounted) return;
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Nie znaleziono na planie: $formattedId'),
          content: const Text(
            'Ten numer nie występuje na żadnym załadowanym rysunku PDF.\n\n'
            '• Wybierz "Dodaj nową oprawę", jeśli to dodatkowa lampa spoza planu.\n'
            '• Wybierz "Przenieś / podmień oprawę", jeśli oprawa zmieniła miejsce lub numer.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop('cancel'), child: const Text('Anuluj')),
            OutlinedButton(
              onPressed: () => Navigator.of(ctx).pop('replace_old'),
              child: const Text('Przenieś / podmień (wskażę na planie)'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop('new_lamp'),
              child: const Text('Dodaj nową oprawę'),
            ),
          ],
        ),
      );

      if (choice == 'new_lamp') {
        setState(() {
          _pendingNewLampIdToPlace = formattedId;
          _pendingRelocateBaseId = null;
          _pendingVerifyPin = null;
          _deleteMode = false;
        });
      } else if (choice == 'replace_old') {
        setState(() {
          _pendingRelocateBaseId = formattedId;
          _pendingNewLampIdToPlace = null;
          _pendingVerifyPin = null;
          _deleteMode = false;
        });
      }
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Nie znaleziono oprawy pasującej do: $clean')),
      );
    }
  }

  Future<void> _startScanFlow({bool openSheetDirect = false}) async {
    final scannedId = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ScannerScreen()),
    );
    if (scannedId == null || scannedId.trim().isEmpty) return;
    _searchCtrl.text = scannedId.trim();
    await _locateIdOnMap(scannedId.trim(), openSheetAfter: openSheetDirect);
  }

  LampPin? _hitTestPin(double tapX, double tapY, {bool manualOnly = false}) {
    final double safeZoom = _currentZoom.clamp(0.5, 24.0);
    final double pad = (12.0 / safeZoom).clamp(3.0, 22.0);
    final double maxRadius = (20.0 / safeZoom).clamp(6.0, 28.0);
    final double maxRadiusSq = maxRadius * maxRadius;

    LampPin? rectHitPin;
    double bestRectDistSq = double.infinity;

    LampPin? nearestPin;
    double bestDistSq = maxRadiusSq;

    for (final pin in _pagePins) {
      if (manualOnly && !pin.isManualPin) continue;

      final left = (pin.x0 < pin.x1 ? pin.x0 : pin.x1) - pad;
      final right = (pin.x0 > pin.x1 ? pin.x0 : pin.x1) + pad;
      final top = (pin.y0 < pin.y1 ? pin.y0 : pin.y1) - pad;
      final bottom = (pin.y0 > pin.y1 ? pin.y0 : pin.y1) + pad;

      final cx = (pin.x0 + pin.x1) / 2.0;
      final cy = (pin.y0 + pin.y1) / 2.0;
      final dx = cx - tapX;
      final dy = cy - tapY;
      final distSq = dx * dx + dy * dy;

      if (tapX >= left && tapX <= right && tapY >= top && tapY <= bottom) {
        if (distSq < bestRectDistSq) {
          bestRectDistSq = distSq;
          rectHitPin = pin;
        }
      } else if (distSq < bestDistSq) {
        bestDistSq = distSq;
        nearestPin = pin;
      }
    }

    return rectHitPin ?? nearestPin;
  }

  Future<void> _markPinDeletedWithTrace(LampPin pin) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Skreślić lampę z planu?'),
        content: Text(
          'Oprawa ${pin.rawId} zostanie przekreślona na czerwono na planie, '
          'a jej współrzędne PDF i data usunięcia trafią do arkusza.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Anuluj')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Skreśl oprawę'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    final prefs = await SharedPreferences.getInstance();
    final author = prefs.getString('author_name') ?? '';
    final now = DateTime.now();
    final stamp = DateFormat('yyyy-MM-dd HH:mm').format(now);
    final existing = _statuses[pin.rawId.toLowerCase()];

    final status = LampStatus(
      baseId: IdUtils.formatMacId(pin.rawId),
      actualId: existing?.actualId ?? '',
      hasBattery: existing?.hasBattery ?? false,
      batteryCapacity: existing?.batteryCapacity ?? '',
      batteryTech: existing?.batteryTech ?? '',
      hasModule: existing?.hasModule ?? false,
      moduleSpec: existing?.moduleSpec ?? '',
      isDeleted: true,
      deletedAt: stamp,
      comment: existing?.comment ?? 'Usunięto z planu',
      author: author,
      photoLocalPath: existing?.photoLocalPath ?? '',
      photoDriveUrl: existing?.photoDriveUrl ?? '',
      isOutOfBase: pin.isManualPin || (existing?.isOutOfBase ?? false),
      pdfName: pin.pdfName,
      pageIndex: pin.pageIndex,
      pinX: (pin.x0 + pin.x1) / 2,
      pinY: (pin.y0 + pin.y1) / 2,
      updatedAt: stamp,
    );

    await LocalDb.instance.upsertStatus(status);
    await LocalDb.instance.enqueueAction(
      SyncQueueItem(
        baseId: status.baseId,
        actualId: status.actualId,
        hasBattery: status.hasBattery,
        batteryCapacity: status.batteryCapacity,
        batteryTech: status.batteryTech,
        hasModule: status.hasModule,
        moduleSpec: status.moduleSpec,
        isDeleted: true,
        deletedAt: stamp,
        comment: status.comment,
        author: author,
        photoLocalPath: '',
        photoFileName: '',
        photoTakenAt: stamp,
        isOutOfBase: status.isOutOfBase,
        pdfName: pin.pdfName,
        pageIndex: pin.pageIndex,
        pinX: (pin.x0 + pin.x1) / 2,
        pinY: (pin.y0 + pin.y1) / 2,
        createdAt: now.toIso8601String(),
        synced: 0,
      ),
    );

    setState(() {
      _deleteMode = false;
      _lastHighlightedId = pin.rawId;
    });
    await _reloadAll();
    GoogleSyncService.instance.flushOfflineQueue().then((_) => _reloadAll()).catchError((_) {});
  }

  Future<void> _handleLongPressOnPage(Offset localPosition, Size overlaySize, PdfPage page) async {
    final scaleX = page.width / overlaySize.width;
    final scaleY = page.height / overlaySize.height;
    final tapX = localPosition.dx * scaleX;
    final tapY = localPosition.dy * scaleY;

    final hitPin = _hitTestPin(tapX, tapY);
    if (hitPin == null) return;

    if (hitPin.isManualPin) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Usunąć ręczny znacznik z mapy?'),
          content: Text('Czy usunąć z rysunku ręcznie dodaną oprawę ${hitPin.rawId}?'),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Anuluj')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Usuń znacznik'),
            ),
          ],
        ),
      );
      if (confirm == true) {
        await LocalDb.instance.deleteManualPin(hitPin.rawId, hitPin.pdfName, hitPin.pageIndex);
        if (_lastHighlightedId?.toLowerCase() == hitPin.rawId.toLowerCase()) {
          _lastHighlightedId = null;
        }
        await _reloadAll();
      }
    } else {
      await _markPinDeletedWithTrace(hitPin);
    }
  }

  Future<void> _handleTapOnPage(Offset localPosition, Size overlaySize, PdfPage page) async {
    final scaleX = page.width / overlaySize.width;
    final scaleY = page.height / overlaySize.height;
    final tapX = localPosition.dx * scaleX;
    final tapY = localPosition.dy * scaleY;

    if (_deleteMode) {
      final targetPin = _hitTestPin(tapX, tapY);
      if (targetPin != null) {
        await _markPinDeletedWithTrace(targetPin);
      }
      return;
    }

    if (_pendingNewLampIdToPlace != null) {
      final newId = IdUtils.formatMacId(_pendingNewLampIdToPlace!);

      double halfW = 10.0;
      double halfH = 3.5;
      final autoPins = _pagePins.where((p) => !p.isManualPin).toList();
      if (autoPins.isNotEmpty) {
        final avgW = autoPins.map((p) => (p.x1 - p.x0).abs()).reduce((a, b) => a + b) / autoPins.length;
        final avgH = autoPins.map((p) => (p.y1 - p.y0).abs()).reduce((a, b) => a + b) / autoPins.length;
        halfW = (avgW / 2).clamp(6.0, 24.0);
        halfH = (avgH / 2).clamp(2.5, 9.0);
      }

      final newPin = LampPin(
        pdfName: _selectedPdf,
        pageIndex: _selectedPage,
        rawId: newId,
        currentId: newId,
        x0: tapX - halfW,
        y0: tapY - halfH,
        x1: tapX + halfW,
        y1: tapY + halfH,
        pageWidth: page.width,
        pageHeight: page.height,
        isManualPin: true,
      );

      await LocalDb.instance.insertOrUpdateManualPin(newPin);
      final updatedPins = _deduplicatePins(await LocalDb.instance.getPinsForPage(_selectedPdf, _selectedPage));

      if (!mounted) return;
      setState(() {
        _pendingNewLampIdToPlace = null;
        _pagePins = updatedPins;
        _lastHighlightedId = newId;
      });

      await _openLampActionSheet(newPin, prefilledScannedId: newId);
      return;
    }

    if (_pendingRelocateBaseId != null) {
      final targetId = IdUtils.formatMacId(_pendingRelocateBaseId!);
      final oldPin = await LocalDb.instance.findPinByAnyId(targetId);
      final now = DateTime.now();
      final stamp = DateFormat('yyyy-MM-dd HH:mm').format(now);
      final prefs = await SharedPreferences.getInstance();
      final author = prefs.getString('author_name') ?? '';

      if (oldPin != null) {
        final oldStatus = LampStatus(
          baseId: IdUtils.formatMacId(oldPin.rawId),
          actualId: _statuses[oldPin.rawId.toLowerCase()]?.actualId ?? '',
          hasBattery: false,
          batteryCapacity: '',
          batteryTech: '',
          hasModule: false,
          moduleSpec: '',
          isDeleted: true,
          deletedAt: stamp,
          comment: 'Przeniesiono do (${tapX.toStringAsFixed(1)}, ${tapY.toStringAsFixed(1)})',
          author: author,
          photoLocalPath: '',
          photoDriveUrl: '',
          isOutOfBase: oldPin.isManualPin,
          pdfName: oldPin.pdfName,
          pageIndex: oldPin.pageIndex,
          pinX: (oldPin.x0 + oldPin.x1) / 2,
          pinY: (oldPin.y0 + oldPin.y1) / 2,
          updatedAt: stamp,
        );
        await LocalDb.instance.upsertStatus(oldStatus);
        await LocalDb.instance.enqueueAction(
          SyncQueueItem(
            baseId: oldStatus.baseId,
            actualId: oldStatus.actualId,
            hasBattery: false,
            batteryCapacity: '',
            batteryTech: '',
            hasModule: false,
            moduleSpec: '',
            isDeleted: true,
            deletedAt: stamp,
            comment: 'Przeniesiono do (${tapX.toStringAsFixed(1)}, ${tapY.toStringAsFixed(1)})',
            author: author,
            photoLocalPath: '',
            photoFileName: '',
            photoTakenAt: stamp,
            isOutOfBase: oldPin.isManualPin,
            pdfName: oldPin.pdfName,
            pageIndex: oldPin.pageIndex,
            pinX: (oldPin.x0 + oldPin.x1) / 2,
            pinY: (oldPin.y0 + oldPin.y1) / 2,
            createdAt: now.toIso8601String(),
            synced: 0,
          ),
        );
      }

      final newId = oldPin != null ? IdUtils.formatMacId(oldPin.rawId) : targetId;
      final newPin = LampPin(
        pdfName: _selectedPdf,
        pageIndex: _selectedPage,
        rawId: newId,
        currentId: targetId != newId ? targetId : '',
        x0: tapX - 10,
        y0: tapY - 3.5,
        x1: tapX + 10,
        y1: tapY + 3.5,
        pageWidth: page.width,
        pageHeight: page.height,
        isManualPin: true,
      );

      await LocalDb.instance.insertOrUpdateManualPin(newPin);
      final updatedPins = _deduplicatePins(await LocalDb.instance.getPinsForPage(_selectedPdf, _selectedPage));

      if (!mounted) return;
      setState(() {
        _pendingRelocateBaseId = null;
        _pagePins = updatedPins;
        _lastHighlightedId = newPin.rawId;
      });

      await _openLampActionSheet(
        newPin,
        prefilledScannedId: targetId,
        initialComment: 'Nowe miejsce po przeniesieniu (poprzednie skreślone)',
      );
      return;
    }

    final closestPin = _hitTestPin(tapX, tapY);
    if (closestPin != null) {
      setState(() {
        _lastHighlightedId = closestPin.rawId;
        _pendingVerifyPin = null;
      });
      await _openLampActionSheet(closestPin);
    }
  }

  Future<void> _openLampActionSheet(
    LampPin pin, {
    String? prefilledScannedId,
    String? initialComment,
  }) async {
    final existing = _statuses[pin.rawId.toLowerCase()] ??
        (pin.currentId.isNotEmpty ? _statuses[pin.currentId.toLowerCase()] : null);

    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => LampActionSheet(
        pin: pin,
        existingStatus: existing,
        prefilledScannedId: prefilledScannedId,
        initialComment: initialComment,
      ),
    );

    if (saved == true) {
      setState(() => _lastHighlightedId = pin.rawId);
      await _reloadAll();
      GoogleSyncService.instance.flushOfflineQueue().then((_) => _reloadAll()).catchError((_) {});
    }
  }

  Future<void> _triggerManualSync() async {
    if (_isSyncing) return;
    setState(() => _isSyncing = true);
    try {
      final msg = await GoogleSyncService.instance.flushOfflineQueue();
      await _reloadAll();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (e, st) {
      await GoogleSyncService.saveLastError('$e\n\n--- STACKTRACE ---\n$st');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Błąd synchronizacji: $e (szczegóły w Ustawieniach)'),
            action: SnackBarAction(
              label: 'Ustawienia',
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SettingsScreen()),
              ),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final highlightedStatus = _lastHighlightedId != null
        ? _statuses[_lastHighlightedId!.toLowerCase()]
        : null;

    return Scaffold(
      appBar: AppBar(
        title: Text('Audyt (${_pagePins.length})'),
        actions: [
          IconButton(
            tooltip: 'Przybliż',
            icon: const Icon(Icons.zoom_in),
            onPressed: () => _stepZoom(1.5),
          ),
          IconButton(
            tooltip: 'Oddal',
            icon: const Icon(Icons.zoom_out),
            onPressed: () => _stepZoom(1 / 1.5),
          ),
          if (_lastHighlightedId != null)
            IconButton(
              tooltip: 'Wycentruj na: $_lastHighlightedId',
              icon: const Icon(Icons.my_location, color: Colors.blue),
              onPressed: () {
                final pin = _pagePins.where((p) => p.rawId == _lastHighlightedId).firstOrNull;
                if (pin != null) _zoomToPin(pin);
              },
            ),
          IconButton(
            tooltip: _deleteMode ? 'Wyłącz tryb skreślania' : 'Skreśl lampę z planu',
            icon: Icon(
              Icons.cancel_presentation,
              color: _deleteMode ? Colors.red : null,
            ),
            onPressed: () {
              setState(() {
                _deleteMode = !_deleteMode;
                _pendingVerifyPin = null;
                _pendingNewLampIdToPlace = null;
                _pendingRelocateBaseId = null;
              });
            },
          ),
          Stack(
            alignment: Alignment.center,
            children: [
              IconButton(
                tooltip: 'Synchronizuj z Google Drive',
                icon: _isSyncing
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.cloud_upload),
                onPressed: _triggerManualSync,
              ),
              if (_pendingSyncCount > 0)
                Positioned(
                  right: 6,
                  top: 6,
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: const BoxDecoration(color: Colors.red, shape: BoxShape.circle),
                    child: Text('$_pendingSyncCount', style: const TextStyle(color: Colors.white, fontSize: 10)),
                  ),
                ),
            ],
          ),
          IconButton(
            tooltip: 'Ustawienia',
            icon: const Icon(Icons.settings),
            onPressed: () async {
              await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
              await _reloadAll();
            },
          ),
        ],
      ),
      body: Column(
        children: [
          if (_pdfNames.isNotEmpty)
            Container(
              color: Colors.grey.shade200,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: DropdownButton<String>(
                isExpanded: true,
                value: _pdfNames.contains(_selectedPdf) ? _selectedPdf : _pdfNames.first,
                items: _pdfNames.map((n) => DropdownMenuItem(value: n, child: Text(n, overflow: TextOverflow.ellipsis))).toList(),
                onChanged: (val) async {
                  if (val == null) return;
                  setState(() {
                    _selectedPdf = val;
                    _selectedPage = 0;
                    _pendingVerifyPin = null;
                  });
                  await _loadPdfPageData(val, 0);
                },
              ),
            ),

          if (_pdfNames.isNotEmpty)
            Container(
              color: Colors.indigo.shade50,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      decoration: const InputDecoration(
                        hintText: 'Wyszukaj kod oprawy (wpisz ręcznie)...',
                        isDense: true,
                        filled: true,
                        fillColor: Colors.white,
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      ),
                      onSubmitted: (val) => _locateIdOnMap(val, openSheetAfter: false),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton.filled(
                    tooltip: 'Szukaj na planie',
                    onPressed: () => _locateIdOnMap(_searchCtrl.text, openSheetAfter: false),
                    icon: const Icon(Icons.search),
                  ),
                  const SizedBox(width: 4),
                  IconButton.filledTonal(
                    tooltip: 'Skanuj kod z oprawy',
                    onPressed: () => _startScanFlow(openSheetDirect: false),
                    icon: const Icon(Icons.qr_code_scanner),
                  ),
                ],
              ),
            ),

          if (_deleteMode)
            Container(
              width: double.infinity,
              color: Colors.red.shade800,
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  const Icon(Icons.block, color: Colors.white),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Dotknij na planie lampę, którą chcesz skreślić na czerwono',
                      style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () => setState(() => _deleteMode = false),
                  ),
                ],
              ),
            ),

          if (_pendingVerifyPin != null)
            Container(
              width: double.infinity,
              color: Colors.blue.shade900,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Oprawa: ${_pendingVerifyPin!.rawId}'
                    '${highlightedStatus != null && highlightedStatus.hasBattery ? " • Bateria: ${highlightedStatus.batteryCapacity}" : ""}'
                    '${highlightedStatus != null && highlightedStatus.hasModule ? " • Moduł: ${highlightedStatus.moduleSpec.isNotEmpty ? highlightedStatus.moduleSpec : "OK"}" : ""}',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.green,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        ),
                        icon: const Icon(Icons.check, size: 16),
                        label: const Text('Szczegóły / Edytuj', style: TextStyle(fontSize: 12)),
                        onPressed: () async {
                          final pin = _pendingVerifyPin!;
                          final scanned = _pendingVerifyScannedId;
                          setState(() => _pendingVerifyPin = null);
                          await _openLampActionSheet(pin, prefilledScannedId: scanned);
                        },
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.amberAccent,
                          side: const BorderSide(color: Colors.amberAccent),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        ),
                        icon: const Icon(Icons.wrong_location, size: 16),
                        label: const Text('Złe miejsce / skreśl stare', style: TextStyle(fontSize: 12)),
                        onPressed: () {
                          final pin = _pendingVerifyPin!;
                          setState(() {
                            _pendingRelocateBaseId = pin.rawId;
                            _pendingVerifyPin = null;
                          });
                        },
                      ),
                      TextButton(
                        onPressed: () => setState(() => _pendingVerifyPin = null),
                        child: const Text('Ukryj', style: TextStyle(color: Colors.white70, fontSize: 12)),
                      ),
                    ],
                  ),
                ],
              ),
            ),

          if (_pendingNewLampIdToPlace != null)
            Container(
              width: double.infinity,
              color: Colors.amber.shade800,
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  const Icon(Icons.touch_app, color: Colors.white),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Dotknij na rzucie miejsce nowej oprawy $_pendingNewLampIdToPlace',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () => setState(() => _pendingNewLampIdToPlace = null),
                  ),
                ],
              ),
            ),

          if (_pendingRelocateBaseId != null)
            Container(
              width: double.infinity,
              color: Colors.deepOrange.shade800,
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  const Icon(Icons.edit_location_alt, color: Colors.white),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Dotknij nowe miejsce dla oprawy $_pendingRelocateBaseId (stare zostanie skreślone)',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () => setState(() => _pendingRelocateBaseId = null),
                  ),
                ],
              ),
            ),

          Expanded(
            child: _pdfNames.isEmpty || _selectedPdfFilePath == null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.map_outlined, size: 64, color: Colors.grey),
                          const SizedBox(height: 12),
                          const Text('Brak wczytanych rzutów PDF.\nWejdź w Ustawienia i dodaj pliki PDF.', textAlign: TextAlign.center),
                          const SizedBox(height: 16),
                          ElevatedButton.icon(
                            onPressed: () async {
                              await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
                              await _reloadAll();
                            },
                            icon: const Icon(Icons.settings),
                            label: const Text('Otwórz Ustawienia'),
                          ),
                        ],
                      ),
                    ),
                  )
                : PdfViewer.file(
                    _selectedPdfFilePath!,
                    key: ValueKey(_selectedPdfFilePath),
                    controller: _pdfController,
                    params: PdfViewerParams(
                      panEnabled: true,
                      scaleEnabled: true,
                      backgroundColor: Colors.white,
                      pageOverlaysBuilder: (context, pageRect, page) {
                        if (page.pageNumber != _selectedPage + 1) {
                          return const [];
                        }
                        final scale = pageRect.width / page.width;
                        return [
                          Positioned.fill(
                            child: IgnorePointer(
                              child: CustomPaint(
                                painter: _PinsOverlayPainter(
                                  pins: _pagePins,
                                  statuses: _statuses,
                                  scale: scale,
                                  zoom: _currentZoom,
                                  lastHighlightedId: _lastHighlightedId,
                                ),
                              ),
                            ),
                          ),
                          Positioned.fill(
                            child: GestureDetector(
                              behavior: HitTestBehavior.translucent,
                              onTapUp: (details) => _handleTapOnPage(
                                details.localPosition,
                                pageRect.size,
                                page,
                              ),
                              onLongPressStart: (details) => _handleLongPressOnPage(
                                details.localPosition,
                                pageRect.size,
                                page,
                              ),
                            ),
                          ),
                        ];
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _PinsOverlayPainter extends CustomPainter {
  final List<LampPin> pins;
  final LampStatusMap statuses;
  final double scale;
  final double zoom;
  final String? lastHighlightedId;

  _PinsOverlayPainter({
    required this.pins,
    required this.statuses,
    required this.scale,
    required this.zoom,
    this.lastHighlightedId,
  });

  String _statusBadgeText({
    required LampPin pin,
    required LampStatus? st,
    required String displayId,
    required bool hasBattery,
    required bool hasModule,
    required bool hasCommentOnly,
  }) {
    final parts = <String>[displayId];
    if (hasBattery && hasModule) {
      parts.add('BAT+MOD');
    } else if (hasModule) {
      parts.add('MOD');
    } else if (hasBattery) {
      parts.add('BAT');
    } else if (hasCommentOnly) {
      parts.add('UW');
    }
    return parts.join(' • ');
  }

  double _fittedFontSize({
    required String text,
    required double maxTextSpan,
    required double maxHeightSpan,
  }) {
    final int len = text.trim().isEmpty ? 1 : text.trim().length;
    final double byHeight = maxHeightSpan * 0.86;
    final double byWidth = (maxTextSpan / (len * 0.56)).clamp(1.5, 16.0);
    return (byHeight < byWidth ? byHeight : byWidth).clamp(2.2, 13.0);
  }

  void _drawLabelBadge({
    required Canvas canvas,
    required String text,
    required Offset center,
    required Rect box,
    required bool isVertical,
    required Color textColor,
    required Color borderColor,
    required Color fillTintColor,
    required double safeZoom,
    required bool prominent,
  }) {
    if (text.trim().isEmpty) return;

    final double baseAlong = isVertical ? box.height.abs() : box.width.abs();
    final double baseAcross = isVertical ? box.width.abs() : box.height.abs();

    final double maxTextSpan = (baseAlong * 1.45).clamp(18.0, 140.0);
    final double maxHeightSpan = (baseAcross * 1.35).clamp(6.0, 18.0);
    final double fontSize = _fittedFontSize(
      text: text,
      maxTextSpan: maxTextSpan,
      maxHeightSpan: maxHeightSpan,
    );

    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: textColor,
          fontSize: fontSize,
          fontWeight: FontWeight.w900,
          height: 1.0,
          letterSpacing: -0.2,
        ),
      ),
      textDirection: ui.TextDirection.ltr,
      textAlign: TextAlign.center,
      maxLines: 1,
    )..layout(maxWidth: maxTextSpan);

    final double padX = (1.4 / safeZoom).clamp(0.4, 2.8);
    final double padY = (0.8 / safeZoom).clamp(0.3, 2.0);
    final double bgW = tp.width + padX * 2;
    final double bgH = tp.height + padY * 2;

    if (isVertical) {
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(-1.57079632679);
      final bgRect = Rect.fromCenter(center: Offset.zero, width: bgW, height: bgH);
      canvas.drawRect(
        bgRect,
        Paint()..color = fillTintColor.withOpacity(prominent ? 0.98 : 0.92),
      );
      canvas.drawRect(
        bgRect,
        Paint()
          ..color = borderColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = ((prominent ? 2.2 : 1.5) / safeZoom).clamp(0.4, 2.5),
      );
      tp.paint(canvas, Offset(-tp.width / 2.0, -tp.height / 2.0));
      canvas.restore();
    } else {
      final bgRect = Rect.fromCenter(center: center, width: bgW, height: bgH);
      canvas.drawRect(
        bgRect,
        Paint()..color = fillTintColor.withOpacity(prominent ? 0.98 : 0.92),
      );
      canvas.drawRect(
        bgRect,
        Paint()
          ..color = borderColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = ((prominent ? 2.2 : 1.5) / safeZoom).clamp(0.4, 2.5),
      );
      tp.paint(canvas, Offset(center.dx - tp.width / 2.0, center.dy - tp.height / 2.0));
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final safeZoom = zoom.clamp(1.0, 24.0);
    final bool showLabelsOnZoom = safeZoom >= 1.4;

    for (final pin in pins) {
      final st = statuses[pin.rawId.toLowerCase()] ??
          (pin.currentId.isNotEmpty ? statuses[pin.currentId.toLowerCase()] : null);

      final double rawW = (pin.x1 - pin.x0).abs() * scale;
      final double rawH = (pin.y1 - pin.y0).abs() * scale;
      final bool isVertical = rawH > (rawW * 1.2);

      final rect = Rect.fromLTRB(
        pin.x0 * scale - 0.8,
        pin.y0 * scale - 0.8,
        pin.x1 * scale + 0.8,
        pin.y1 * scale + 0.8,
      );

      final isLast = lastHighlightedId != null &&
          (pin.rawId.toLowerCase() == lastHighlightedId!.toLowerCase() ||
              pin.currentId.toLowerCase() == lastHighlightedId!.toLowerCase());

      final bool hasCustomId =
          st != null && st.actualId.isNotEmpty && st.actualId.toLowerCase() != 'brak';
      final displayId = hasCustomId ? st.actualId : pin.rawId;

      if (st != null && st.isDeleted) {
        final delStroke = Paint()
          ..color = const Color(0xFFD50000)
          ..style = PaintingStyle.stroke
          ..strokeWidth = (3.0 / safeZoom).clamp(0.8, 4.0);
        canvas.drawRect(rect.inflate(1.0 / safeZoom), Paint()..color = const Color(0xFFFFEBEE).withOpacity(0.85));
        canvas.drawRect(rect, delStroke);
        canvas.drawLine(rect.topLeft, rect.bottomRight, delStroke);
        canvas.drawLine(rect.bottomLeft, rect.topRight, delStroke);
        continue;
      }

      final bool hasBattery = st?.hasBattery ?? false;
      final bool hasModule = st?.hasModule ?? false;
      final bool hasCommentOnly =
          st != null && !hasBattery && !hasModule && st.comment.trim().isNotEmpty;
      final bool untouched =
          !hasBattery && !hasModule && !hasCommentOnly && !hasCustomId && !pin.isManualPin;

      Color borderColor;
      Color textColor;
      Color fillTintColor;

      if (untouched) {
        borderColor = const Color(0xFF0D47A1);
        textColor = const Color(0xFF0A2E6E);
        fillTintColor = const Color(0xFFE3F2FD);
      } else if (hasBattery && hasModule) {
        borderColor = const Color(0xFFB71C1C);
        textColor = const Color(0xFF4A148C);
        fillTintColor = const Color(0xFFF3E5F5);
      } else if (hasModule) {
        borderColor = const Color(0xFFC62828);
        textColor = const Color(0xFF7F0000);
        fillTintColor = const Color(0xFFFFEBEE);
      } else if (hasBattery) {
        borderColor = const Color(0xFF6A1B9A);
        textColor = const Color(0xFF38006B);
        fillTintColor = const Color(0xFFEDE7F6);
      } else if (hasCommentOnly) {
        borderColor = const Color(0xFF1B5E20);
        textColor = const Color(0xFF0D3B12);
        fillTintColor = const Color(0xFFE8F5E9);
      } else {
        borderColor = const Color(0xFF0D47A1);
        textColor = const Color(0xFF0A2E6E);
        fillTintColor = const Color(0xFFE3F2FD);
      }

      final double strokeW = ((untouched ? 2.4 : 3.2) / safeZoom).clamp(0.7, 4.5);

      canvas.drawRect(
        rect,
        Paint()..color = fillTintColor.withOpacity(0.55),
      );
      canvas.drawRect(
        rect,
        Paint()
          ..color = borderColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeW,
      );

      if (isLast) {
        canvas.drawRect(
          rect.inflate(2.2 / safeZoom),
          Paint()
            ..color = const Color(0xFF00B8D4)
            ..style = PaintingStyle.stroke
            ..strokeWidth = (3.2 / safeZoom).clamp(1.0, 4.5),
        );
      }

      if (showLabelsOnZoom || hasCustomId || pin.isManualPin || isLast) {
        final badgeText = _statusBadgeText(
          pin: pin,
          st: st,
          displayId: displayId,
          hasBattery: hasBattery,
          hasModule: hasModule,
          hasCommentOnly: hasCommentOnly,
        );
        _drawLabelBadge(
          canvas: canvas,
          text: badgeText,
          center: rect.center,
          box: rect,
          isVertical: isVertical,
          textColor: textColor,
          borderColor: borderColor,
          fillTintColor: fillTintColor,
          safeZoom: safeZoom,
          prominent: isLast || hasBattery || hasModule || pin.isManualPin,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PinsOverlayPainter oldDelegate) => true;
}
