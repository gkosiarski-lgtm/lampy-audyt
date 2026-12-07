import 'dart:io';
import 'dart:math';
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
  final List<int> recentMonthCols;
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

  static String extractHumanDateTimeFromText(String? input) {
    if (input == null || input.trim().isEmpty) return '';
    final s = input.trim();

    final dtUnderscore = RegExp(
      r'(\d{4}-\d{2}-\d{2})[_\sT](\d{2})[:\-]?(\d{2})(?:[:\-]?\d{2})?',
    ).firstMatch(s);
    if (dtUnderscore != null) {
      return '${dtUnderscore.group(1)} ${dtUnderscore.group(2)}:${dtUnderscore.group(3)}';
    }

    final isoMatch = RegExp(r'^(\d{4}-\d{2}-\d{2})[T\s](\d{2}:\d{2})').firstMatch(s);
    if (isoMatch != null) {
      return '${isoMatch.group(1)} ${isoMatch.group(2)}';
    }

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
    return downloadPhotoBytesByUrlOrName(rawUrl);
  }

  Future<Uint8List?> downloadPhotoBytesByUrlOrName(String rawValue) async {
    final trimmed = rawValue.trim();
    if (trimmed.isEmpty) return null;

    final fileId = _extractDriveFileId(trimmed);
    if (fileId != null) {
      try {
        final api = await _getDriveApi();
        return await _downloadDriveFileBytes(api, fileId);
      } catch (_) {}
    }

    final fileName = _extractLabelFromCell(trimmed);
    if (fileName.isEmpty) return null;

    try {
      final api = await _getDriveApi();
      final safeName = fileName.replaceAll("'", "\\'");
      final res = await api.files.list(
        q: "name = '$safeName' and trashed = false",
        pageSize: 5,
        spaces: 'drive',
        includeItemsFromAllDrives: true,
        supportsAllDrives: true,
        $fields: 'files(id, name, webViewLink)',
      );
      final foundId = res.files?.firstOrNull?.id;
      if (foundId != null && foundId.isNotEmpty) {
        return await _downloadDriveFileBytes(api, foundId);
      }
    } catch (_) {}

    return null;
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

  String _buildPhotoHyperlinkLabel({
    required String dateOrTime,
    required String lampId,
    required String comment,
    required String fallbackFileName,
  }) {
    final cleanDate = dateOrTime.trim();
    final cleanId = lampId.trim();
    final cleanComment = comment.trim();
    final parts = <String>[
      if (cleanDate.isNotEmpty) cleanDate,
      if (cleanId.isNotEmpty) cleanId,
      if (cleanComment.isNotEmpty) cleanComment,
    ];
    final joined = parts.join(' | ');
    final finalText = joined.isNotEmpty
        ? joined
        : (fallbackFileName.trim().isNotEmpty ? fallbackFileName.trim() : 'Zdjęcie');
    return finalText.replaceAll('"', "'");
  }

  bool _isValidNewActualId(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return false;
    final low = t.toLowerCase();
    return low != 'brak' && !low.startsWith('brak-nowa') && low != 'brak nowa';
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
      if (_isValidNewActualId(pin.currentId)) {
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
        if (_isValidNewActualId(actVal)) {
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

    final allPins = await LocalDb.instance.getAllPins();
    final Set<String> duplicateNormIds = {};
    final Map<String, int> normCounts = {};
    for (final pin in allPins) {
      final k = IdUtils.normalizeRaw(pin.rawId);
      normCounts[k] = (normCounts[k] ?? 0) + 1;
    }
    for (final entry in normCounts.entries) {
      if (entry.value > 1) duplicateNormIds.add(entry.key);
    }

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

      final extractedActual = _isValidNewActualId(actRaw)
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
        photoDriveUrl: photoUrl.isNotEmpty ? photoUrl : photoLabel,
        isOutOfBase: isNewOutOfBase,
        hasRelocatedCoords: parsedCoords != null,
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
        final normBaseKey = IdUtils.normalizeRaw(extractedBase);
        if (!duplicateNormIds.contains(normBaseKey)) {
          await LocalDb.instance.updatePinCurrentId(extractedBase, extractedActual);
        } else if (parsedCoords != null) {
          final matched = await LocalDb.instance.findPinByAnyId(
            extractedBase,
            preferredPdf: drawingName,
            preferredPage: parsedCoords['strona']?.toInt(),
            px: parsedCoords['x'],
            py: parsedCoords['y'],
          );
          if (matched != null && matched.id != null) {
            await LocalDb.instance.updateSpecificPinCurrentId(matched.id!, extractedActual);
          }
        }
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
      final String actualId = _isValidNewActualId(item.actualId)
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
        } else {
          uploadedPhotoUrl = createdPhoto.webViewLink ?? '';
        }

        uploadedPhotoLabel = _buildPhotoHyperlinkLabel(
          dateOrTime: photoTimestamp,
          lampId: actualId.isNotEmpty ? actualId : baseId,
          comment: item.comment,
          fallbackFileName: drivePhotoName,
        );
      }

      int targetRow = -1;
      final normBase = IdUtils.normalizeRaw(baseId);
      final normActual = actualId.isNotEmpty ? IdUtils.normalizeRaw(actualId) : '';

      final List<int> candidateRows = [];
      for (int r = 1; r < sheet.maxRows; r++) {
        final row = sheet.row(r);
        final oldVal = cols.oldNumber != -1 ? _cellStr(row, cols.oldNumber) : '';
        final actVal = cols.actualNumber != -1 ? _cellStr(row, cols.actualNumber) : '';

        bool matches = false;
        if (oldVal.isNotEmpty && !oldVal.toLowerCase().contains('brak-nowa') && IdUtils.normalizeRaw(oldVal) == normBase) {
          matches = true;
        }
        if (!matches && actVal.isNotEmpty && actVal.toLowerCase() != 'brak') {
          final normRowAct = IdUtils.normalizeRaw(actVal);
          if (normRowAct == normBase || (normActual.isNotEmpty && normRowAct == normActual)) {
            matches = true;
          }
        }
        if (matches) candidateRows.add(r);
      }

      if (candidateRows.length == 1) {
        targetRow = candidateRows.first;
      } else if (candidateRows.length > 1) {
        targetRow = candidateRows.first;
        if (item.pinX != null && item.pinY != null && cols.pdfCoords != -1) {
          double bestDist = double.infinity;
          for (final r in candidateRows) {
            final parsed = _parsePdfCoords(_cellStr(sheet.row(r), cols.pdfCoords));
            if (parsed != null && parsed['x'] != null && parsed['y'] != null) {
              final d = sqrt(pow(parsed['x']! - item.pinX!, 2) + pow(parsed['y']! - item.pinY!, 2));
              if (d < bestDist) {
                bestDist = d;
                targetRow = r;
              }
            }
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
            .replaceAll('"', "'");
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: cols.photoUrl, rowIndex: targetRow)).value =
            FormulaCellValue('=HYPERLINK("$uploadedPhotoUrl", "$safeLabel")');
      }

      if (item.author.trim().isNotEmpty) {
        _setPlainTextCell(sheet, cols.author, targetRow, item.author.trim());
      }

      // Zapis współrzędnych PDF wyłącznie dla opraw ręcznie dodanych lub przeniesionych
      final bool shouldSaveCoords = item.hasRelocatedCoords || item.isOutOfBase;
      if (shouldSaveCoords && cols.pdfCoords != -1) {
        final pinOnMap = await LocalDb.instance.findPinByAnyId(
          actualId.isNotEmpty ? actualId : baseId,
          preferredPdf: item.pdfName,
          preferredPage: item.pageIndex,
          px: item.pinX,
          py: item.pinY,
        );
        final double? cxVal = pinOnMap != null ? pinOnMap.centerX : item.pinX;
        final double? cyVal = pinOnMap != null ? pinOnMap.centerY : item.pinY;
        final double wVal = pinOnMap != null ? (pinOnMap.x1 - pinOnMap.x0).abs() : 20.0;
        final double hVal = pinOnMap != null ? (pinOnMap.y1 - pinOnMap.y0).abs() : 7.0;
        final int pgVal = pinOnMap != null ? pinOnMap.pageIndex : item.pageIndex;

        if (cxVal != null && cyVal != null) {
          final coordsStr =
              'strona=$pgVal; x=${cxVal.toStringAsFixed(1)}; y=${cyVal.toStringAsFixed(1)}; w=${wVal.toStringAsFixed(1)}; h=${hVal.toStringAsFixed(1)}';
          _setPlainTextCell(sheet, cols.pdfCoords, targetRow, coordsStr);
        }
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
}
