import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:archive/archive.dart';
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
  final int drawingName;
  final int oldNumber;
  final int actualNumber;
  final int lastModDate;
  final int modulePower;
  final int modulePhoto;
  final int ostWymBat;
  final int batCapacity;
  final int batTech;
  final List<int> monthCols;
  final int notes;
  final int photoUrl;
  final int batComment;
  final int deletedLamps;
  final int author;
  final int pdfCoords;

  _SheetColumns({
    required this.drawingName,
    required this.oldNumber,
    required this.actualNumber,
    required this.lastModDate,
    required this.modulePower,
    required this.modulePhoto,
    required this.ostWymBat,
    required this.batCapacity,
    required this.batTech,
    required this.monthCols,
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

  static int _findExactOrPrefixColumn(Sheet sheet, List<String> candidates) {
    if (sheet.maxRows == 0) return -1;
    final headerRow = sheet.row(0);
    for (int c = 0; c < headerRow.length; c++) {
      final norm = _normHeader(headerRow[c]?.value?.toString() ?? '');
      if (norm.isEmpty) continue;
      for (final cand in candidates) {
        if (norm == cand) return c;
      }
    }
    return _findColumn(sheet, candidates);
  }

  static List<int> _findMonthColumns(Sheet sheet) {
    final List<int> cols = [];
    if (sheet.maxRows == 0) return cols;
    final headerRow = sheet.row(0);
    const markers = [
      'ix 2026', 'x 2026', 'xi 2026', 'xii 2026',
      'ix 26', 'x 26', 'xi 26', 'xii 26',
      'ix2026', 'x2026', 'xi2026', 'xii2026',
      'ix26', 'x26', 'xi26', 'xii26',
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
    return _SheetColumns(
      drawingName: _findColumn(sheet, ['nazwa rysunku']),
      oldNumber: _findColumn(sheet, ['stary numer']),
      actualNumber: _findColumn(sheet, ['aktualny numer']),
      lastModDate: _findColumn(sheet, ['ost.wym. mod', 'ost. wym. mod', 'ost.wym.mod']),
      modulePower: _findColumn(sheet, ['moc modułu', 'moc modulu']),
      modulePhoto: _findColumn(sheet, ['zdjęcie modułu', 'zdjecie modulu']),
      ostWymBat: _findColumn(sheet, ['ost.wym.bat', 'ost. wym. bat', 'ost.wym.bat.']),
      batCapacity: _findColumn(sheet, ['pojemność bat', 'pojemnosc bat']),
      batTech: _findColumn(sheet, ['technologia bat']),
      monthCols: _findMonthColumns(sheet),
      notes: _findColumn(sheet, ['uwagi']),
      photoUrl: _findExactOrPrefixColumn(sheet, [
        'weryfikacja zdjęciowa',
        'weryfikacja zdjeciowa',
        'dokumentacja zdjęciowa',
        'dokumentacja zdjeciowa',
      ]),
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
  static const String _kAuthorCustomKey = 'author_custom_override';
  static const String _kSheetRowCountsKey = 'sheet_id_row_counts_json';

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

  static Future<void> saveSheetRowCounts(Map<String, int> counts) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kSheetRowCountsKey, jsonEncode(counts));
  }

  static Future<Map<String, int>> getSheetRowCounts() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kSheetRowCountsKey) ?? '';
    if (raw.isEmpty) return <String, int>{};
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, int>{};
      final Map<String, int> result = <String, int>{};
      decoded.forEach((dynamic key, dynamic value) {
        final String k = key.toString();
        final int v = value is int
            ? value
            : (value is num ? value.toInt() : (int.tryParse(value.toString()) ?? 0));
        result[k] = v;
      });
      return result;
    } catch (_) {
      return <String, int>{};
    }
  }

  static Future<int> getSheetRowCountForId(String id) async {
    final counts = await getSheetRowCounts();
    final norm = IdUtils.normalizeRaw(id).toLowerCase();
    if (norm.isEmpty) return 0;
    return counts[norm] ?? 0;
  }

  static Future<void> setCustomAuthor(String author) async {
    final prefs = await SharedPreferences.getInstance();
    final trimmed = author.trim();
    if (trimmed.isNotEmpty) {
      await prefs.setString('author_name', trimmed);
      await prefs.setBool(_kAuthorCustomKey, true);
    } else {
      final email = prefs.getString('google_user_email')?.trim() ?? '';
      await prefs.setBool(_kAuthorCustomKey, false);
      await prefs.setString('author_name', email);
    }
  }

  static Future<void> _applyAccountEmailAsAuthor(GoogleSignInAccount? acc) async {
    final email = acc?.email.trim() ?? '';
    if (email.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('google_user_email', email);
    final isCustom = prefs.getBool(_kAuthorCustomKey) ?? false;
    final currentAuthor = prefs.getString('author_name')?.trim() ?? '';
    if (!isCustom && currentAuthor.isEmpty) {
      await prefs.setString('author_name', email);
    }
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

  static List<ParsedCoordPoint> parseAllPdfCoords(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const [];

    final List<ParsedCoordPoint> result = [];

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
    final trimmed = rawCell.trim().replaceFirst(RegExp(r'^=+'), '').trim();
    if (trimmed.isEmpty) return '';
    final hypMatch = RegExp(r'HYPERLINK\s*\(\s*"([^"]+)"', caseSensitive: false).firstMatch(trimmed);
    if (hypMatch != null) {
      return hypMatch.group(1)!.trim();
    }
    final urlMatch = RegExp(r'https?://[^\s";,)]+').firstMatch(trimmed);
    if (urlMatch != null) {
      return urlMatch.group(0)!.trim();
    }
    return '';
  }

  String _extractLabelFromCell(String rawCell) {
    final trimmed = rawCell.trim().replaceFirst(RegExp(r'^=+'), '').trim();
    if (trimmed.isEmpty) return '';
    final hypLabelMatch = RegExp(
      r'HYPERLINK\s*\(\s*"[^"]+"\s*[,;]\s*"([^"]+)"',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (hypLabelMatch != null) {
      return hypLabelMatch.group(1)!.trim();
    }
    return trimmed;
  }

  String? _extractDriveFileId(String rawUrl) {
    final cleanUrl = _extractUrlFromCell(rawUrl).isNotEmpty
        ? _extractUrlFromCell(rawUrl)
        : rawUrl.trim();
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
    final cell = sheet.cell(CellIndex.indexByColumnRow(columnIndex: colIdx, rowIndex: rowIdx));
    cell.value = TextCellValue(text);
  }

  void _setPhotoHyperlinkCell(Sheet sheet, int colIdx, int rowIdx, String url, String label) {
    if (colIdx < 0) return;
    final cell = sheet.cell(CellIndex.indexByColumnRow(columnIndex: colIdx, rowIndex: rowIdx));
    final safeUrl = url.trim().replaceAll('"', '%22');
    final safeLabel = label.trim().replaceAll('"', "'");
    cell.value = FormulaCellValue('HYPERLINK("$safeUrl","$safeLabel")');
  }

  void _applyPhotoColumnEntry({
    required Sheet sheet,
    required int colIdx,
    required int rowIdx,
    required String uploadedPhotoUrl,
    required String timestampLabel,
  }) {
    if (colIdx < 0) return;
    final cleanTs = timestampLabel.trim().isNotEmpty
        ? timestampLabel.trim()
        : DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now());

    if (uploadedPhotoUrl.trim().isNotEmpty) {
      _setPhotoHyperlinkCell(sheet, colIdx, rowIdx, uploadedPhotoUrl.trim(), cleanTs);
      return;
    }

    final existingRaw = _cellStr(sheet.row(rowIdx), colIdx);
    final existingUrl = _extractUrlFromCell(existingRaw);
    if (existingUrl.isNotEmpty) {
      _setPhotoHyperlinkCell(sheet, colIdx, rowIdx, existingUrl, cleanTs);
    } else {
      _setPlainTextCell(sheet, colIdx, rowIdx, cleanTs);
    }
  }

  List<int> _repairStylesXmlCounts(List<int> xlsxBytes) {
    try {
      final archive = ZipDecoder().decodeBytes(Uint8List.fromList(xlsxBytes), verify: false);
      final Archive outArchive = Archive();
      bool changed = false;

      const List<String> countedSections = [
        'numFmts',
        'fonts',
        'fills',
        'borders',
        'cellStyleXfs',
        'cellXfs',
        'cellStyles',
        'dxfs',
        'tableStyles',
      ];

      for (final file in archive.files) {
        if (!file.isFile) {
          outArchive.addFile(file);
          continue;
        }

        final rawContent = file.content as List<int>;
        if (file.name == 'xl/styles.xml') {
          final String xmlStr = utf8.decode(rawContent, allowMalformed: true);
          String updatedXml = xmlStr;

          for (final tag in countedSections) {
            final sectionPattern = RegExp(
              '<([A-Za-z0-9_]+:)?$tag\\b([^>]*)>([\\s\\S]*?)</([A-Za-z0-9_]+:)?$tag>',
            );
            updatedXml = updatedXml.replaceAllMapped(sectionPattern, (match) {
              final prefix = match.group(1) ?? '';
              final attrs = match.group(2) ?? '';
              final inner = match.group(3) ?? '';
              final closePrefix = match.group(4) ?? '';

              final directChildrenCount = RegExp(
                r'<([A-Za-z0-9_]+:)?[A-Za-z0-9_-]+(?:\s[^>]*)?(?:/>|>[\s\S]*?</(?:[A-Za-z0-9_]+:)?[A-Za-z0-9_-]+>)',
              ).allMatches(inner.trim()).length;

              String newAttrs = attrs;
              if (RegExp(r'\bcount="[^"]*"').hasMatch(newAttrs)) {
                newAttrs = newAttrs.replaceFirst(
                  RegExp(r'\bcount="[^"]*"'),
                  'count="$directChildrenCount"',
                );
              } else if (directChildrenCount > 0 || tag == 'fonts' || tag == 'cellXfs') {
                newAttrs = '$newAttrs count="$directChildrenCount"';
              }

              return '<$prefix$tag$newAttrs>$inner</$closePrefix$tag>';
            });
          }

          if (updatedXml != xmlStr) {
            changed = true;
            final encoded = utf8.encode(updatedXml);
            outArchive.addFile(ArchiveFile(file.name, encoded.length, encoded));
            continue;
          }
        }

        outArchive.addFile(ArchiveFile(file.name, rawContent.length, rawContent));
      }

      if (!changed) return xlsxBytes;
      final encodedZip = ZipEncoder().encode(outArchive);
      return encodedZip ?? xlsxBytes;
    } catch (_) {
      return xlsxBytes;
    }
  }

  Future<void> _uploadAndVerifyExcel(
    drive.DriveApi api,
    String targetFileId,
    List<int> updatedBytes,
    Set<String> expectedTokens,
  ) async {
    final uploadMedia = drive.Media(
      Stream.value(Uint8List.fromList(updatedBytes)),
      updatedBytes.length,
    );
    await api.files.update(
      drive.File(),
      targetFileId,
      uploadMedia: uploadMedia,
      supportsAllDrives: true,
      $fields: 'id, modifiedTime',
    );

    final verifyBytes = await _downloadDriveFileBytes(api, targetFileId);
    if (verifyBytes.isEmpty) {
      throw Exception('Weryfikacja zapisu nieudana: pobrany plik z Dysku Google jest pusty.');
    }

    if (expectedTokens.isNotEmpty) {
      final verifyExcel = Excel.decodeBytes(verifyBytes);
      final verifySheet = verifyExcel.tables[verifyExcel.tables.keys.first];
      if (verifySheet == null) {
        throw Exception('Weryfikacja zapisu nieudana: brak arkusza po ponownym odczycie.');
      }
      final fullText = StringBuffer();
      for (int r = 1; r < verifySheet.maxRows; r++) {
        for (final cell in verifySheet.row(r)) {
          final v = cell?.value?.toString() ?? '';
          if (v.isNotEmpty) fullText.writeln(v);
        }
      }
      final dumped = fullText.toString().toLowerCase();
      final missing = expectedTokens
          .where((tok) => tok.trim().isNotEmpty && !dumped.contains(tok.trim().toLowerCase()))
          .toList();
      if (missing.isNotEmpty) {
        throw Exception(
          'Weryfikacja zapisu nieudana (plik mógł być otwarty/zablokowany): brak w arkuszu po zapisie: ${missing.join(", ")}',
        );
      }
    }

    final appDir = await getApplicationDocumentsDirectory();
    final localBackup = File(p.join(appDir.path, 'ostatni_stan_excel.xlsx'));
    await localBackup.writeAsBytes(verifyBytes);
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
    final Set<String> verifiedTokens = {};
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
            verifiedTokens.add(matchedPdf);
            updatedRows++;
          }
        }
      }
    }

    if (updatedRows > 0) {
      final rawEncodedBytes = excel.encode();
      if (rawEncodedBytes != null) {
        final updatedBytes = _repairStylesXmlCounts(rawEncodedBytes);
        await _uploadAndVerifyExcel(api, targetFileId, updatedBytes, verifiedTokens);
      }
    }

    final activeName = prefs.getString('daily_excel_file_name') ?? '';
    return 'Zaktualizowano i zweryfikowano kolumnę "Nazwa rysunku" dla $updatedRows opraw w pliku ${activeName.isNotEmpty ? activeName : "Excel"}.';
  }

  Future<String> pullExcelStateToLocal() async {
    final prefs = await SharedPreferences.getInstance();
    final folderId = prefs.getString('drive_folder_id') ?? '';
    final baseExcelId = prefs.getString('base_excel_id') ?? '';
    final lampMask = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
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
    final Map<String, int> normCounts = {};
    for (final pin in allPins) {
      final k = IdUtils.normalizeRaw(pin.rawId);
      normCounts[k] = (normCounts[k] ?? 0) + 1;
    }
    final Set<String> duplicateNormIds = {
      for (final e in normCounts.entries)
        if (e.value > 1) e.key,
    };

    int importedCount = 0;
    final Map<String, int> sheetRowCountsByNormId = {};

    void bumpSheetCount(String rawVal) {
      final t = rawVal.trim();
      if (t.isEmpty || t.toLowerCase() == 'brak' || t.toLowerCase().startsWith('brak-nowa')) {
        return;
      }
      final resolved = _resolveLampToken(t, lampMask) ?? t;
      final norm = IdUtils.normalizeRaw(resolved).toLowerCase();
      if (norm.isNotEmpty) {
        sheetRowCountsByNormId[norm] = (sheetRowCountsByNormId[norm] ?? 0) + 1;
      }
    }

    for (int r = 1; r < sheet.maxRows; r++) {
      final row = sheet.row(r);
      final oldRaw = cols.oldNumber != -1 ? _cellStr(row, cols.oldNumber) : '';
      final actRaw = cols.actualNumber != -1 ? _cellStr(row, cols.actualNumber) : '';
      final drawingName = cols.drawingName != -1 ? _cellStr(row, cols.drawingName) : '';

      final isNewOutOfBase = oldRaw.toLowerCase().contains('brak-nowa') || oldRaw.isEmpty;
      final primaryRaw = !isNewOutOfBase ? oldRaw : actRaw;
      bumpSheetCount(oldRaw);
      if (_isValidNewActualId(actRaw)) {
        bumpSheetCount(actRaw);
      }
      if (primaryRaw.isEmpty || primaryRaw.toLowerCase() == 'brak') continue;

      final extractedBase = _resolveLampToken(primaryRaw, lampMask);
      if (extractedBase == null || extractedBase.isEmpty) continue;

      final extractedActual = _isValidNewActualId(actRaw)
          ? (_resolveLampToken(actRaw, lampMask) ?? '')
          : '';

      final modDateVal = cols.lastModDate != -1 ? _cellStr(row, cols.lastModDate) : '';
      final modPowerVal = cols.modulePower != -1 ? _cellStr(row, cols.modulePower) : '';
      final rawModPhotoCell = cols.modulePhoto != -1 ? _cellStr(row, cols.modulePhoto) : '';
      final modPhotoUrl = _extractUrlFromCell(rawModPhotoCell);
      final modPhotoLabel = _extractLabelFromCell(rawModPhotoCell);

      final ostBatVal = cols.ostWymBat != -1 ? _cellStr(row, cols.ostWymBat) : '';
      final batCapColVal = cols.batCapacity != -1 ? _cellStr(row, cols.batCapacity) : '';
      final batTechColVal = cols.batTech != -1 ? _cellStr(row, cols.batTech) : '';
      final batCommVal = cols.batComment != -1 ? _cellStr(row, cols.batComment) : '';

      String anyMonthVal = '';
      for (int i = cols.monthCols.length - 1; i >= 0; i--) {
        final cIdx = cols.monthCols[i];
        final v = _cellStr(row, cIdx);
        if (v.isNotEmpty) {
          final hName = sheet.row(0)[cIdx]?.value?.toString().trim() ?? '';
          anyMonthVal = hName.isNotEmpty ? '$hName: $v' : v;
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
      final bool hasBatEntry = ostBatVal.isNotEmpty || batCapColVal.isNotEmpty || anyMonthVal.isNotEmpty;
      final rawEffectiveBatCap = batCapColVal.isNotEmpty
          ? batCapColVal
          : (ostBatVal.isNotEmpty
              ? ostBatVal
              : (anyMonthVal.isNotEmpty ? anyMonthVal : batCommVal));
      final effectiveBatCap = _normalizeBatteryCapacityToMah(rawEffectiveBatCap);

      final bool hasModEntry = modDateVal.isNotEmpty || modPowerVal.isNotEmpty || rawModPhotoCell.isNotEmpty;
      final String effectiveModSpec = modPowerVal.isNotEmpty
          ? modPowerVal
          : (RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(modDateVal) ? '' : modDateVal);

      final parsedCoordsList = parseAllPdfCoords(coordsRaw);
      final firstCoord = parsedCoordsList.isNotEmpty ? parsedCoordsList.first : null;

      final photoDate = extractHumanDateTimeFromText(photoLabel).isNotEmpty
          ? extractHumanDateTimeFromText(photoLabel)
          : (extractHumanDateTimeFromText(photoUrl).isNotEmpty
              ? extractHumanDateTimeFromText(photoUrl)
              : extractHumanDateTimeFromText(modPhotoLabel));
      final resolvedDate = photoDate.isNotEmpty
          ? photoDate
          : (delDate.isNotEmpty
              ? extractHumanDateTimeFromText(delDate)
              : (extractHumanDateTimeFromText(ostBatVal).isNotEmpty
                  ? extractHumanDateTimeFromText(ostBatVal)
                  : extractHumanDateTimeFromText(modDateVal)));

      final status = LampStatus(
        baseId: extractedBase,
        actualId: extractedActual,
        hasBattery: hasBatEntry,
        batteryCapacity: effectiveBatCap,
        batteryTech: batTechColVal,
        hasModule: hasModEntry,
        moduleSpec: effectiveModSpec,
        isDeleted: isDeleted,
        deletedAt: delDate.isNotEmpty ? extractHumanDateTimeFromText(delDate) : '',
        comment: notes,
        author: author,
        photoDriveUrl: photoUrl.isNotEmpty ? photoUrl : photoLabel,
        modulePhotoDriveUrl: modPhotoUrl.isNotEmpty ? modPhotoUrl : modPhotoLabel,
        isOutOfBase: isNewOutOfBase,
        hasRelocatedCoords: parsedCoordsList.isNotEmpty,
        coordsRaw: coordsRaw,
        pdfName: drawingName,
        pageIndex: firstCoord?.pageIndex ?? 0,
        pinX: firstCoord?.x,
        pinY: firstCoord?.y,
        updatedAt: resolvedDate,
      );

      await LocalDb.instance.upsertStatus(status);

      for (final pt in parsedCoordsList) {
        final targetPdf = drawingName.isNotEmpty
            ? drawingName
            : (pt.planPrefix.isNotEmpty ? pt.planPrefix : '');
        if (targetPdf.isEmpty) continue;
        final halfW = (pt.width > 0 ? pt.width : 20.0) / 2.0;
        final halfH = (pt.height > 0 ? pt.height : 7.0) / 2.0;
        await LocalDb.instance.insertOrUpdateManualPin(
          LampPin(
            pdfName: targetPdf,
            pageIndex: pt.pageIndex,
            rawId: extractedBase,
            currentId: extractedActual,
            x0: pt.x - halfW,
            y0: pt.y - halfH,
            x1: pt.x + halfW,
            y1: pt.y + halfH,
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
        } else if (firstCoord != null) {
          final matched = await LocalDb.instance.findPinByAnyId(
            extractedBase,
            preferredPdf: drawingName,
            preferredPage: firstCoord.pageIndex,
            px: firstCoord.x,
            py: firstCoord.y,
          );
          if (matched != null && matched.id != null) {
            await LocalDb.instance.updateSpecificPinCurrentId(matched.id!, extractedActual);
          }
        }
      }
      importedCount++;
    }

    await saveSheetRowCounts(sheetRowCountsByNormId);

    final activeName = prefs.getString('daily_excel_file_name') ?? '';
    return 'Zalogowano (${_googleSignIn.currentUser?.email}) i zsynchronizowano $importedCount opraw z pliku ${activeName.isNotEmpty ? activeName : "Excel"}.';
  }

  Future<String> _uploadSinglePhotoToDrive(
    drive.DriveApi api,
    String localPath,
    String preferredFileName,
    String fallbackId,
    String photosFolderId,
  ) async {
    final cleanPath = localPath.trim();
    if (cleanPath.isEmpty || !File(cleanPath).existsSync()) return '';
    final photoFile = File(cleanPath);
    final ts = DateFormat('yyyy-MM-dd_HHmmss').format(DateTime.now());
    final idForName = fallbackId.replaceAll(':', '-');
    final drivePhotoName = preferredFileName.trim().isNotEmpty
        ? preferredFileName.trim()
        : '${ts}_$idForName${p.extension(cleanPath)}';

    final drivePhotoMeta = drive.File()
      ..name = drivePhotoName
      ..parents = [if (photosFolderId.isNotEmpty) photosFolderId];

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
      return 'https://drive.google.com/file/d/$fileId/view?usp=sharing';
    }
    return createdPhoto.webViewLink ?? '';
  }

  Future<String> flushOfflineQueue() async {
    final pending = await LocalDb.instance.getPendingQueue();
    if (pending.isEmpty) {
      return 'Wszystkie dane są już zsynchronizowane.';
    }

    final prefs = await SharedPreferences.getInstance();
    final folderId = prefs.getString('drive_folder_id') ?? '';
    final rawPhotosFolderId = prefs.getString('photos_folder_id')?.trim() ?? '';
    final photosFolderId = rawPhotosFolderId.isNotEmpty ? rawPhotosFolderId : folderId;
    final baseExcelId = prefs.getString('base_excel_id') ?? '';
    final lampMask = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
    if (folderId.isEmpty || baseExcelId.isEmpty) {
      throw Exception('Brak konfiguracji folderów Google Drive.');
    }

    final api = await _getDriveApi();
    final isCustomAuthor = prefs.getBool(_kAuthorCustomKey) ?? false;
    final configuredAuthor = prefs.getString('author_name')?.trim() ?? '';
    final fallbackEmail = _googleSignIn.currentUser?.email.trim() ??
        (prefs.getString('google_user_email')?.trim() ?? '');
    if (!isCustomAuthor && configuredAuthor.isEmpty && fallbackEmail.isNotEmpty) {
      await prefs.setString('author_name', fallbackEmail);
    }

    final targetFileId = await _resolveTargetExcelFileId(api, folderId, baseExcelId);
    final bytes = await _downloadDriveFileBytes(api, targetFileId);
    final excel = Excel.decodeBytes(bytes);
    final sheetName = excel.tables.keys.first;
    final sheet = excel.tables[sheetName]!;
    final cols = _SheetColumns.resolve(sheet);

    int syncedCount = 0;
    final List<int> processedQueueIds = [];
    final Set<String> expectedTokens = {};

    for (final item in pending) {
      final int? qId = item.id;
      final String baseId = _resolveLampToken(item.baseId, lampMask) ?? item.baseId.trim().toUpperCase();
      final String actualId = _isValidNewActualId(item.actualId)
          ? (_resolveLampToken(item.actualId, lampMask) ?? item.actualId.trim().toUpperCase())
          : '';
      final String localPhotoPath = item.photoLocalPath.trim();
      final String localModulePhotoPath = item.modulePhotoLocalPath.trim();
      final String idForPhoto = actualId.isNotEmpty ? actualId : baseId;

      final fromPhotoName = extractHumanDateTimeFromText(
        item.photoFileName.isNotEmpty ? item.photoFileName : p.basename(localPhotoPath),
      );
      final String entryTimestamp = fromPhotoName.isNotEmpty
          ? fromPhotoName
          : (extractHumanDateTimeFromText(item.photoTakenAt).isNotEmpty
              ? extractHumanDateTimeFromText(item.photoTakenAt)
              : (extractHumanDateTimeFromText(item.createdAt).isNotEmpty
                  ? extractHumanDateTimeFromText(item.createdAt)
                  : DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now())));

      final fromModPhotoName = extractHumanDateTimeFromText(
        item.modulePhotoFileName.isNotEmpty
            ? item.modulePhotoFileName
            : p.basename(localModulePhotoPath),
      );
      final String modTimestamp = fromModPhotoName.isNotEmpty
          ? fromModPhotoName
          : (extractHumanDateTimeFromText(item.modulePhotoTakenAt).isNotEmpty
              ? extractHumanDateTimeFromText(item.modulePhotoTakenAt)
              : entryTimestamp);

      final uploadedPhotoUrl = await _uploadSinglePhotoToDrive(
        api,
        localPhotoPath,
        item.photoFileName,
        idForPhoto,
        photosFolderId,
      );

      final uploadedModulePhotoUrl = await _uploadSinglePhotoToDrive(
        api,
        localModulePhotoPath,
        item.modulePhotoFileName,
        '${idForPhoto}_MOD',
        photosFolderId,
      );

      final normBase = IdUtils.normalizeRaw(baseId);
      final normActual = actualId.isNotEmpty ? IdUtils.normalizeRaw(actualId) : '';

      final List<int> matchingRows = [];
      for (int r = 1; r < sheet.maxRows; r++) {
        final row = sheet.row(r);
        final oldVal = cols.oldNumber != -1 ? _cellStr(row, cols.oldNumber) : '';
        final actVal = cols.actualNumber != -1 ? _cellStr(row, cols.actualNumber) : '';

        bool matches = false;
        if (oldVal.isNotEmpty &&
            !oldVal.toLowerCase().contains('brak-nowa') &&
            IdUtils.normalizeRaw(oldVal) == normBase) {
          matches = true;
        }
        if (!matches && actVal.isNotEmpty && actVal.toLowerCase() != 'brak') {
          final normRowAct = IdUtils.normalizeRaw(actVal);
          if (normRowAct == normBase || (normActual.isNotEmpty && normRowAct == normActual)) {
            matches = true;
          }
        }
        if (matches) matchingRows.add(r);
      }

      final allPins = await LocalDb.instance.getAllPins();
      final int pdfOccurrenceCount = allPins
          .where((pin) => IdUtils.normalizeRaw(pin.rawId) == normBase)
          .length;

      int targetRow = -1;
      if (item.addNewExcelRow) {
        targetRow = _findNextInsertRow(sheet, cols);
        _setPlainTextCell(sheet, cols.oldNumber, targetRow, baseId);
        if (actualId.isNotEmpty) {
          _setPlainTextCell(sheet, cols.actualNumber, targetRow, actualId);
        }
      } else if (matchingRows.isEmpty) {
        targetRow = _findNextInsertRow(sheet, cols);
        final idToInsert = actualId.isNotEmpty ? actualId : baseId;
        _setPlainTextCell(sheet, cols.oldNumber, targetRow, 'brak-nowa oprawa');
        _setPlainTextCell(sheet, cols.actualNumber, targetRow, idToInsert);
      } else if (matchingRows.length > pdfOccurrenceCount && pdfOccurrenceCount > 0) {
        targetRow = matchingRows.first;
      } else if (matchingRows.length == 1) {
        targetRow = matchingRows.first;
      } else {
        targetRow = -1;
        if (item.pinX != null && item.pinY != null && cols.pdfCoords != -1) {
          double bestDist = double.infinity;
          for (final r in matchingRows) {
            final pts = parseAllPdfCoords(_cellStr(sheet.row(r), cols.pdfCoords));
            for (final pt in pts) {
              final d = sqrt(pow(pt.x - item.pinX!, 2) + pow(pt.y - item.pinY!, 2));
              if (d < bestDist) {
                bestDist = d;
                targetRow = r;
              }
            }
          }
        }
        if (targetRow == -1 && item.pdfName.trim().isNotEmpty && cols.drawingName != -1) {
          final itemPdfNorm = item.pdfName.trim().toLowerCase();
          for (final r in matchingRows) {
            final rowPdfNorm = _cellStr(sheet.row(r), cols.drawingName).toLowerCase();
            if (rowPdfNorm.isNotEmpty &&
                (rowPdfNorm == itemPdfNorm ||
                    rowPdfNorm.contains(itemPdfNorm) ||
                    itemPdfNorm.contains(rowPdfNorm))) {
              targetRow = r;
              break;
            }
          }
        }
        if (targetRow == -1) {
          targetRow = _findNextInsertRow(sheet, cols);
          _setPlainTextCell(sheet, cols.oldNumber, targetRow, 'brak-nowa oprawa');
          if (actualId.isNotEmpty) {
            _setPlainTextCell(sheet, cols.actualNumber, targetRow, actualId);
          } else {
            _setPlainTextCell(sheet, cols.actualNumber, targetRow, baseId);
          }
          if (cols.notes != -1) {
            final prevNote = _cellStr(sheet.row(targetRow), cols.notes);
            final conflictNote = 'Konflikt wielu wierszy dla $baseId — dopisano osobno';
            _setPlainTextCell(
              sheet,
              cols.notes,
              targetRow,
              prevNote.isEmpty ? conflictNote : '$prevNote | $conflictNote',
            );
          }
        }
      }

      final existingOld = cols.oldNumber != -1 ? _cellStr(sheet.row(targetRow), cols.oldNumber) : '';
      if (actualId.isNotEmpty && IdUtils.normalizeRaw(actualId) != IdUtils.normalizeRaw(existingOld)) {
        _setPlainTextCell(sheet, cols.actualNumber, targetRow, actualId);
        expectedTokens.add(actualId);
      }

      if (item.pdfName.trim().isNotEmpty) {
        _setPlainTextCell(sheet, cols.drawingName, targetRow, item.pdfName.trim());
      }

      if (item.hasModule) {
        final modSpec = item.moduleSpec.trim().isNotEmpty ? item.moduleSpec.trim() : 'wymieniony';
        if (cols.modulePower != -1) {
          _setPlainTextCell(sheet, cols.lastModDate, targetRow, modTimestamp);
          _setPlainTextCell(sheet, cols.modulePower, targetRow, modSpec);
          expectedTokens.add(modTimestamp);
          expectedTokens.add(modSpec);
        } else {
          _setPlainTextCell(sheet, cols.lastModDate, targetRow, modSpec);
          expectedTokens.add(modSpec);
        }

        if (cols.modulePhoto != -1 &&
            (uploadedModulePhotoUrl.isNotEmpty || localModulePhotoPath.isNotEmpty)) {
          _applyPhotoColumnEntry(
            sheet: sheet,
            colIdx: cols.modulePhoto,
            rowIdx: targetRow,
            uploadedPhotoUrl: uploadedModulePhotoUrl,
            timestampLabel: modTimestamp,
          );
          expectedTokens.add(modTimestamp);
        }
      }

      if (item.hasBattery) {
        final normCap = _normalizeBatteryCapacityToMah(item.batteryCapacity);
        final cleanTech = item.batteryTech.trim();
        if (cols.batCapacity != -1 || cols.batTech != -1) {
          _setPlainTextCell(sheet, cols.ostWymBat, targetRow, entryTimestamp);
          expectedTokens.add(entryTimestamp);
          if (normCap.isNotEmpty && cols.batCapacity != -1) {
            _setPlainTextCell(sheet, cols.batCapacity, targetRow, normCap);
            expectedTokens.add(normCap);
          }
          if (cleanTech.isNotEmpty && cols.batTech != -1) {
            _setPlainTextCell(sheet, cols.batTech, targetRow, cleanTech);
            expectedTokens.add(cleanTech);
          }
        } else {
          final batParts = <String>[];
          if (normCap.isNotEmpty) batParts.add(normCap);
          if (cleanTech.isNotEmpty) batParts.add(cleanTech);
          final batSpec = batParts.isNotEmpty ? batParts.join(' ') : 'wymieniona';
          _setPlainTextCell(sheet, cols.ostWymBat, targetRow, batSpec);
          expectedTokens.add(batSpec);
        }
      }

      final bool hasLampPhoto = uploadedPhotoUrl.isNotEmpty || localPhotoPath.isNotEmpty;
      if (hasLampPhoto || !item.hasModule || cols.modulePhoto == -1) {
        _applyPhotoColumnEntry(
          sheet: sheet,
          colIdx: cols.photoUrl,
          rowIdx: targetRow,
          uploadedPhotoUrl: uploadedPhotoUrl,
          timestampLabel: entryTimestamp,
        );
        expectedTokens.add(entryTimestamp);
      }

      if (item.isDeleted) {
        final delTime = item.deletedAt.trim().isNotEmpty
            ? extractHumanDateTimeFromText(item.deletedAt)
            : entryTimestamp;
        _setPlainTextCell(sheet, cols.deletedLamps, targetRow, delTime);
        expectedTokens.add(delTime);
      }

      if (item.comment.trim().isNotEmpty) {
        _setPlainTextCell(sheet, cols.notes, targetRow, item.comment.trim());
        expectedTokens.add(item.comment.trim());
      }

      final currentPrefsAuthor = prefs.getString('author_name')?.trim() ?? '';
      final effectiveAuthor = isCustomAuthor
          ? (currentPrefsAuthor.isNotEmpty ? currentPrefsAuthor : item.author.trim())
          : (currentPrefsAuthor.isNotEmpty
              ? currentPrefsAuthor
              : (item.author.trim().isNotEmpty ? item.author.trim() : fallbackEmail));
      if (effectiveAuthor.isNotEmpty) {
        _setPlainTextCell(sheet, cols.author, targetRow, effectiveAuthor);
      }

      final bool shouldSaveCoords = item.hasRelocatedCoords || item.isOutOfBase || item.addNewExcelRow;
      if (shouldSaveCoords && cols.pdfCoords != -1) {
        final double? cxVal = item.pinX;
        final double? cyVal = item.pinY;
        if (cxVal != null && cyVal != null) {
          final entry = item.coordsEntry.trim().isNotEmpty
              ? item.coordsEntry.trim()
              : formatShortCoordEntry(item.pdfName, cxVal, cyVal);
          final existingCoords = _cellStr(sheet.row(targetRow), cols.pdfCoords);
          final finalCoords = item.appendCoords
              ? mergeCoordEntries(existingCoords, entry)
              : entry;
          _setPlainTextCell(sheet, cols.pdfCoords, targetRow, finalCoords);
          expectedTokens.add(entry);
        }
      }

      if (qId != null) {
        processedQueueIds.add(qId);
      }
      syncedCount++;
    }

    final rawEncodedBytes = excel.encode();
    if (rawEncodedBytes == null) {
      throw Exception('Nie udało się zakodować pliku XLSX przed wysłaniem.');
    }
    final updatedBytes = _repairStylesXmlCounts(rawEncodedBytes);

    await _uploadAndVerifyExcel(api, targetFileId, updatedBytes, expectedTokens);

    for (final qId in processedQueueIds) {
      await LocalDb.instance.markQueueItemSynced(qId);
    }

    final activeName = prefs.getString('daily_excel_file_name') ?? '';
    return 'Zsynchronizowano i zweryfikowano $syncedCount zmian w pliku ${activeName.isNotEmpty ? activeName : "Excel"} na Dysku Google.';
  }
}
