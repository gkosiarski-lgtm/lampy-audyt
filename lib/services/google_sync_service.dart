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

class ParsedCoordPoint {
  final String planPrefix;
  final double x;
  final double y;
  final int pageIndex;
  final double width;
  final double height;

  ParsedCoordPoint({
    required this.planPrefix,
    required this.x,
    required this.y,
    this.pageIndex = 0,
    this.width = 20.0,
    this.height = 7.0,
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
  final List<int> monthCols; // IX 2026, X 2026, XI 2026, XII 26 / XII 2026
  final int currentMonthBat;
  final int notes; // Uwagi
  final int photoUrl; // Weryfikacja zdjęciowa
  final int batComment; // Komentarz
  final int deletedLamps; // lampy usunięte
  final int author; // Autor
  final int pdfCoords; // współrzędne PDF

  _SheetColumns({
    required this.drawingName,
    required this.oldNumber,
    required this.actualNumber,
    required this.lastModDate,
    required this.ostWymBat,
    required this.monthCols,
    required this.currentMonthBat,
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
    return ['$roman$yyyy', '$roman$yy'];
  }

  static List<int> _findMonthColumns(Sheet sheet) {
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
    final monthCols = _findMonthColumns(sheet);
    int curMonthCol = _findColumn(sheet, monthSubs);
    if (curMonthCol == -1 && monthCols.isNotEmpty) {
      curMonthCol = monthCols.last;
    }
    return _SheetColumns(
      drawingName: _findColumn(sheet, ['nazwa rysunku']),
      oldNumber: _findColumn(sheet, ['stary numer']),
      actualNumber: _findColumn(sheet, ['aktualny numer']),
      lastModDate: _findColumn(sheet, ['ost.wym. mod', 'ost. wym. mod', 'ost.wym.mod']),
      ostWymBat: _findColumn(sheet, ['ost.wym.bat', 'ost. wym. bat', 'ost.wym.bat.']),
      monthCols: monthCols,
      currentMonthBat: curMonthCol,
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

  static Future<void> _applyAccountEmailAsAuthor(GoogleSignInAccount? acc) async {
    final email = acc?.email.trim() ?? '';
    if (email.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('google_user_email', email);
    await prefs.setString('author_name', email);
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
      return '${isoMatch.group(1)}${isoMatch.group(2)}';
    }

    final dateOnly = RegExp(r'(?:^|[^0-9])(\d{4}-\d{2}-\d{2})(?:[^0-9]|$)').firstMatch(s);
    if (dateOnly != null) {
      return dateOnly.group(1)!;
    }

    return s.replaceAll('T', ' ').split('.').first.trim();
  }

  static List<ParsedCoordPoint> parseAllPdfCoords(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const [];

    final List<ParsedCoordPoint> result = [];

    // Format z wyróżnikiem planu: np. E01:120,340;E02:210.5,410.2
    final planMatches = RegExp(
      r'([A-Za-z0-9_-]+)\s*:\s*(-?\d+(?:[.,]\d+)?)\s*,\s*(-?\d+(?:[.,]\d+)?)',
    ).allMatches(trimmed);
    if (planMatches.isNotEmpty) {
      for (final m in planMatches) {
        final px = double.tryParse(m.group(2)!.replaceAll(',', '.'));
        final py = double.tryParse(m.group(3)!.replaceAll(',', '.'));
        if (px != null && py != null) {
          result.add(
            ParsedCoordPoint(
              planPrefix: m.group(1)!.trim().toUpperCase(),
              x: px,
              y: py,
            ),
          );
        }
      }
      if (result.isNotEmpty) return result;
    }

    // Format klucz=wartość: strona=0; x=1013.3; y=762.3; w=31.0; h=4.0
    final Map<String, double> kvMap = {};
    for (final part in trimmed.split(';')) {
      final kv = part.split('=');
      if (kv.length == 2) {
        final v = double.tryParse(kv[1].trim().replaceAll(',', '.'));
        if (v != null) kvMap[kv[0].trim().toLowerCase()] = v;
      }
    }
    if (kvMap.containsKey('x') && kvMap.containsKey('y')) {
      result.add(
        ParsedCoordPoint(
          planPrefix: '',
          x: kvMap['x']!,
          y: kvMap['y']!,
          pageIndex: kvMap['strona']?.toInt() ?? 0,
          width: kvMap['w'] ?? 20.0,
          height: kvMap['h'] ?? 7.0,
        ),
      );
    }

    return result;
  }

  static String formatShortCoordEntry(String pdfName, double x, double y) {
    final prefix = IdUtils.extractPlanPrefix(pdfName);
    return '$prefix:${x.round()},${y.round()}';
  }

  static String mergeCoordEntries(String existingRaw, String newEntry) {
    final cleanNew = newEntry.trim();
    if (cleanNew.isEmpty) return existingRaw.trim();
    final parts = existingRaw
        .split(';')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (!parts.contains(cleanNew)) {
      parts.add(cleanNew);
    }
    return parts.join(';');
  }

  final GoogleSignIn _googleSignIn = GoogleSignIn(
    scopes: [
      drive.DriveApi.driveScope,
    ],
  );

  GoogleSignInAccount? get currentUser => _googleSignIn.currentUser;

  Future<GoogleSignInAccount?> signInInteractive() async {
    final acc = await _googleSignIn.signIn();
    await _applyAccountEmailAsAuthor(acc);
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

    await _applyAccountEmailAsAuthor(account);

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

  String? _resolveLampToken(String raw, String mask) {
    final t = raw.trim();
    if (t.isEmpty) return null;
    final extracted = IdUtils.extractLampIdFromText(t, mask: mask);
    if (extracted != null) return extracted;
    if (IdUtils.normalizeRaw(t).length >= 6) {
      return IdUtils.formatMacId(t, mask: mask);
    }
    return t.toUpperCase();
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
    return 'Zaktualizowano kolumnę "Nazwa rysunku" dla $updatedRows opraw w pliku${activeName.isNotEmpty ? activeName : "Excel"}.';
  }

  Future<String> pullExcelStateToLocal() async {
    final prefs = await SharedPreferences.getInstance();
    final folderId = prefs.getString('drive_folder
