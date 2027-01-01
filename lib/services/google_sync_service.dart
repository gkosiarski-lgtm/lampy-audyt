import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis/sheets/v4.dart' as sheets;
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/lamp_record.dart';
import 'id_utils.dart';
import 'awex_model_catalog.dart';
import 'local_db.dart';
import 'photo_service.dart';

enum SyncStopReason {
  none,
  networkCircuitOpen,
  hardItemError,
}

class SyncCycleResult {
  final int pushedCount;
  final int pulledCount;
  final int pendingQueueCount;
  final SyncStopReason stopReason;
  final String? message;

  const SyncCycleResult({
    required this.pushedCount,
    required this.pulledCount,
    required this.pendingQueueCount,
    this.stopReason = SyncStopReason.none,
    this.message,
  });
}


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
  final int lampModel;
  final int deletedLamps;
  final int author;
  final int idl;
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
    required this.lampModel,
    required this.deletedLamps,
    required this.author,
    this.idl = -1,
    required this.pdfCoords,
  });

  static String _normHeader(String h) {
    return h.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static int _findColumn(List<String> headerRow, List<String> matchSubstrings) {
    for (int c = 0; c < headerRow.length; c++) {
      final norm = _normHeader(headerRow[c]);
      if (norm.isEmpty) continue;
      for (final sub in matchSubstrings) {
        if (norm.contains(sub)) return c;
      }
    }
    return -1;
  }

  static int _findExactOrPrefixColumn(List<String> headerRow, List<String> candidates) {
    for (int c = 0; c < headerRow.length; c++) {
      final norm = _normHeader(headerRow[c]);
      if (norm.isEmpty) continue;
      for (final cand in candidates) {
        if (norm == cand) return c;
      }
    }
    return _findColumn(headerRow, candidates);
  }

  static List<int> _findMonthColumns(List<String> headerRow) {
    final List<int> cols = [];
    const markers = [
      'ix 2026', 'x 2026', 'xi 2026', 'xii 2026',
      'ix 26', 'x 26', 'xi 26', 'xii 26',
      'ix2026', 'x2026', 'xi2026', 'xii2026',
      'ix26', 'x26', 'xi26', 'xii26',
      'xii 2026', 'xii26', 'xii_26', 'xii-26',
    ];
    for (int c = 0; c < headerRow.length; c++) {
      final norm = _normHeader(headerRow[c]);
      if (norm.isEmpty) continue;
      if (markers.any((m) => norm == m || norm.contains(m))) {
        cols.add(c);
      }
    }
    return cols;
  }

  factory _SheetColumns.resolve(List<String> headerRow) {
    return _SheetColumns(
      drawingName: _findColumn(headerRow, ['nazwa rysunku']),
      oldNumber: _findColumn(headerRow, ['stary numer']),
      actualNumber: _findColumn(headerRow, ['aktualny numer']),
      lastModDate: _findColumn(headerRow, ['ost.wym. mod', 'ost. wym. mod', 'ost.wym.mod']),
      modulePower: _findColumn(headerRow, ['moc modułu', 'moc modulu']),
      modulePhoto: _findColumn(headerRow, ['zdjęcie modułu', 'zdjecie modulu']),
      ostWymBat: _findColumn(headerRow, ['ost.wym.bat', 'ost. wym. bat', 'ost.wym.bat.']),
      batCapacity: _findColumn(headerRow, ['pojemność bat', 'pojemnosc bat']),
      batTech: _findColumn(headerRow, ['technologia bat']),
      monthCols: _findMonthColumns(headerRow),
      notes: _findColumn(headerRow, ['uwagi']),
      photoUrl: _findExactOrPrefixColumn(headerRow, [
        'weryfikacja zdjęciowa',
        'weryfikacja zdjeciowa',
        'dokumentacja zdjęciowa',
        'dokumentacja zdjeciowa',
      ]),
      lampModel: _findColumn(headerRow, ['model oprawy']),
      deletedLamps: _findColumn(headerRow, ['lampy usunięte', 'lampy usuniete']),
      author: _findColumn(headerRow, ['autor']),
      idl: _findColumn(headerRow, ['idl', 'id_l']),
      pdfCoords: _findColumn(headerRow, ['współrzędne pdf', 'wspolrzedne pdf']),
    );
  }
}

class GoogleSyncService {
  GoogleSyncService._();
  static final GoogleSyncService instance = GoogleSyncService._();

  static const String _kLastErrorKey = 'last_sync_error_log';
  static const String _kAuthorCustomKey = 'author_custom_override';
  static const String _kSheetRowCountsKey = 'sheet_id_row_counts_json';
  static const String _kServerClientId =
      '762203038449-61em8ts6906pm5qj0nujrq544jgfc6qu.apps.googleusercontent.com';

  final Map<String, String> _dateFolderIdCache = {};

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

  static String _resolveFolderDateName(String timestampOrFileName) {
    final m = RegExp(r'(\d{4}-\d{2}-\d{2})').firstMatch(timestampOrFileName);
    if (m != null) {
      return m.group(1)!;
    }
    return DateFormat('yyyy-MM-dd').format(DateTime.now());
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


  static String formatIdl(int number, {int width = 5}) {
    final safe = number < 0 ? 0 : number;
    return safe.toString().padLeft(width, '0');
  }

      static String mergeCoordEntries(String existingRaw, String newEntry) {
    final cleanNew = newEntry.trim();
    if (cleanNew.isEmpty) return existingRaw.trim();
    final parts = existingRaw
        .split(';')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    ({String prefix, double x, double y})? extractSimpleCoord(String token) {
      final clean = token.trim();
      final prefixMatch = RegExp(r'^([a-zA-Z0-9_-]+)').firstMatch(clean);
      if (prefixMatch == null) return null;
      final prefix = IdUtils.extractPlanPrefix(prefixMatch.group(1)!).toLowerCase();

      // Bierzemy zawsze dwie ostatnie liczby z wpisu — czyli (X, Y), pomijając numer planu (E-01) i strony (s1)
      final nums = RegExp(r'-?\d+(?:\.\d+)?')
          .allMatches(clean)
          .map((m) => double.tryParse(m.group(0)!))
          .whereType<double>()
          .toList();
      if (nums.length < 2) return null;
      return (
        prefix: prefix,
        x: nums[nums.length - 2],
        y: nums[nums.length - 1],
      );
    }

    final incomingList = cleanNew
        .split(';')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty);

    for (final inc in incomingList) {
      if (parts.any((p) => p.toLowerCase() == inc.toLowerCase())) continue;

      final incCoord = extractSimpleCoord(inc);
      final bool duplicatePoint = incCoord != null &&
          parts.any((p) {
            final ep = extractSimpleCoord(p);
            if (ep == null) return false;
            return ep.prefix == incCoord.prefix &&
                (ep.x - incCoord.x).abs() <= 12.0 &&
                (ep.y - incCoord.y).abs() <= 12.0;
          });

      if (!duplicatePoint) {
        parts.add(inc);
      }
    }

    return parts.join(';');
  }

  static String removeCoordEntry(
    String existingRaw,
    String targetEntry,
    String pdfName,
    double x,
    double y,
  ) {
    final trimmed = existingRaw.trim();
    if (trimmed.isEmpty) return '';
    final cleanTarget = targetEntry.trim().toLowerCase();
    final prefix = IdUtils.extractPlanPrefix(pdfName).toUpperCase();
    final rx = x.round();
    final ry = y.round();
    final alt1 = '$prefix:$rx,$ry'.toLowerCase();
    final alt2 = '$x,$y'.toLowerCase();

    final parts = trimmed
        .split(';')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .where((part) {
          final pLow = part.toLowerCase();
          if (cleanTarget.isNotEmpty && pLow == cleanTarget) return false;
          if (pLow == alt1 || pLow == alt2) return false;
          final m = RegExp(r'^([A-Za-z0-9_-]+)\s*:\s*(-?\d+(?:[.,]\d+)?)\s*,\s*(-?\d+(?:[.,]\d+)?)$')
              .firstMatch(part);
          if (m != null) {
            final pPrefix = m.group(1)!.toUpperCase();
            final px = double.tryParse(m.group(2)!.replaceAll(',', '.'));
            final py = double.tryParse(m.group(3)!.replaceAll(',', '.'));
            if (pPrefix == prefix && px != null && py != null) {
              if ((px - x).abs() <= 2.0 && (py - y).abs() <= 2.0) return false;
            }
          }
          return true;
        })
        .toList();
    return parts.join(';');
  }

  final GoogleSignIn _googleSignIn = GoogleSignIn(
    serverClientId: _kServerClientId,
    scopes: [
      drive.DriveApi.driveScope,
      sheets.SheetsApi.spreadsheetsScope,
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

  Future<_GoogleAuthClient> _getAuthClient() async {
    GoogleSignInAccount? account = _googleSignIn.currentUser;
    account ??= await _googleSignIn.signInSilently();
    account ??= await _googleSignIn.signIn();

    if (account == null) {
      throw Exception('Nie zalogowano na konto Google. Kliknij "Zaloguj przez Google" w Ustawieniach.');
    }

    await _applyAccountEmailAsAuthor(account);
    final authHeaders = await account.authHeaders;
    return _GoogleAuthClient(authHeaders);
  }

  Future<drive.DriveApi> _getDriveApi() async {
    final client = await _getAuthClient();
    return drive.DriveApi(client);
  }

  Future<sheets.SheetsApi> _getSheetsApi() async {
    final client = await _getAuthClient();
    return sheets.SheetsApi(client);
  }

  Future<String> _getOrCreateDateSubfolderId(
    drive.DriveApi api,
    String parentFolderId,
    String dateFolderName,
  ) async {
    final cleanDate = dateFolderName.trim();
    if (cleanDate.isEmpty) return parentFolderId;

    final cacheKey = '${parentFolderId.trim()}::$cleanDate';
    final cached = _dateFolderIdCache[cacheKey];
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }

    final safeName = cleanDate.replaceAll("'", "\\'");
    final parentClause = parentFolderId.trim().isNotEmpty
        ? " and '${parentFolderId.trim()}' in parents"
        : '';

    final existing = await api.files.list(
      q: "mimeType = 'application/vnd.google-apps.folder' and name = '$safeName' and trashed = false$parentClause",
      pageSize: 5,
      spaces: 'drive',
      includeItemsFromAllDrives: true,
      supportsAllDrives: true,
      $fields: 'files(id, name)',
    );

    final foundId = existing.files?.firstOrNull?.id;
    if (foundId != null && foundId.isNotEmpty) {
      _dateFolderIdCache[cacheKey] = foundId;
      return foundId;
    }

    final folderMeta = drive.File()
      ..name = cleanDate
      ..mimeType = 'application/vnd.google-apps.folder'
      ..parents = [if (parentFolderId.trim().isNotEmpty) parentFolderId.trim()];

    final created = await api.files.create(
      folderMeta,
      supportsAllDrives: true,
      $fields: 'id, name',
    );

    final createdId = created.id ?? parentFolderId;
    _dateFolderIdCache[cacheKey] = createdId;
    return createdId;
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

  Future<List<DriveItemInfo>> listGoogleSpreadsheets({String? insideFolderId}) async {
    final api = await _getDriveApi();
    final folderFilter = (insideFolderId != null && insideFolderId.trim().isNotEmpty)
        ? " and '${insideFolderId.trim()}' in parents"
        : '';
    final res = await api.files.list(
      q: "mimeType = 'application/vnd.google-apps.spreadsheet' and trashed = false$folderFilter",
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

  Future<String> _resolveFirstSheetTitle(sheets.SheetsApi sheetsApi, String spreadsheetId) async {
    final meta = await sheetsApi.spreadsheets.get(
      spreadsheetId,
      $fields: 'sheets.properties(title,index)',
    );
    final list = meta.sheets ?? const [];
    if (list.isEmpty) return 'Arkusz1';
    list.sort((a, b) => (a.properties?.index ?? 0).compareTo(b.properties?.index ?? 0));
    final title = list.first.properties?.title?.trim() ?? '';
    return title.isNotEmpty ? title : 'Arkusz1';
  }

  String _quoteSheetRange(String sheetTitle, String a1Range) {
    final escaped = sheetTitle.replaceAll("'", "''");
    return "'$escaped'!$a1Range";
  }

  String _cellStr(List<String> row, int idx) {
    if (idx < 0 || idx >= row.length) return '';
    final val = row[idx].trim();
    if (val.startsWith('#') || val.startsWith('Err:')) return '';
    return val;
  }

  String _formatHyperlinkFormula(String url, String label) {
    final safeUrl = url.trim().replaceAll('"', '%22').replaceAll(RegExp(r'[\r\n]+'), '');
    final safeLabel = label.trim().replaceAll('"', "'").replaceAll(RegExp(r'[\r\n]+'), ' ');
    return '=HYPERLINK("$safeUrl";"$safeLabel")';
  }

  String _normalizeBatteryCapacityToMah(String raw) {
    return AwexModelCatalog.normalizeBatteryToMah(raw);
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

  int _findNextInsertRow(List<List<String>> rows, _SheetColumns cols) {
    int lastDataRow = 0;
    for (int r = 1; r < rows.length; r++) {
      final row = rows[r];
      final oldVal = _cellStr(row, cols.oldNumber);
      final actVal = _cellStr(row, cols.actualNumber);
      final drawVal = _cellStr(row, cols.drawingName);
      if (oldVal.isNotEmpty || actVal.isNotEmpty || drawVal.isNotEmpty) {
        lastDataRow = r;
      }
    }
    return lastDataRow + 1;
  }

  void _queueCellUpdate(
    List<sheets.ValueRange> batch,
    String sheetTitle,
    int colIdx,
    int rowIdxZeroBased,
    Object value,
  ) {
    if (colIdx < 0) return;
    final colLetter = IdUtils.indexToColLetter(colIdx);
    final rowNumberOneBased = rowIdxZeroBased + 1;
    batch.add(
      sheets.ValueRange(
        range: _quoteSheetRange(sheetTitle, '$colLetter$rowNumberOneBased'),
        values: [
          [value],
        ],
      ),
    );
  }

  Future<List<List<String>>> _fetchSheetGrid(
    sheets.SheetsApi sheetsApi,
    String spreadsheetId,
    String sheetTitle, {
    String valueRenderOption = 'FORMULA',
  }) async {
    final resp = await sheetsApi.spreadsheets.values.get(
      spreadsheetId,
      _quoteSheetRange(sheetTitle, 'A1:Z5000'),
      valueRenderOption: valueRenderOption,
    );
    final rawRows = resp.values ?? const [];
    return rawRows
        .map((r) => r.map((cell) => cell?.toString() ?? '').toList())
        .toList();
  }

  List<List<String>> _deduplicateSheetRowsByNormalizedId(List<List<String>> rows) {
    if (rows.isEmpty) return const [];
    final cols = _SheetColumns.resolve(rows.first);
    final hasHeader = cols.oldNumber != -1 || cols.actualNumber != -1;
    final keyCol = hasHeader
        ? (cols.oldNumber != -1 ? cols.oldNumber : cols.actualNumber)
        : -1;
    final seen = <String, int>{};
    final out = <List<String>>[];
    if (hasHeader) {
      out.add(List<String>.from(rows.first));
    }
    final startIdx = hasHeader ? 1 : 0;
    for (int r = startIdx; r < rows.length; r++) {
      final row = rows[r];
      if (row.isEmpty) continue;
      final rawKey = keyCol != -1
          ? (keyCol < row.length ? row[keyCol] : '')
          : (row.length > 1 ? row[1] : row[0]);
      final norm = IdUtils.normalizeRaw(rawKey).toLowerCase();
      if (norm.isEmpty) {
        out.add(List<String>.from(row));
        continue;
      }
      if (!seen.containsKey(norm)) {
        seen[norm] = out.length;
        out.add(List<String>.from(row));
      } else {
        final idx = seen[norm]!;
        final existing = out[idx];
        for (int i = 0; i < row.length; i++) {
          final val = row[i];
          final isEmpty = val.trim().isEmpty;
          if (i >= existing.length) {
            existing.add(val);
          } else if (existing[i].trim().isEmpty && !isEmpty) {
            existing[i] = val;
          }
        }
      }
    }
    return out;
  }

  List<List<String>> deduplicateRowsForExport(List<List<String>> rows) {
    return _deduplicateSheetRowsByNormalizedId(rows);
  }

  Future<String> updateDrawingNamesAndModelsInSheet() async {
    final prefs = await SharedPreferences.getInstance();
    final spreadsheetId = prefs.getString('base_excel_id')?.trim() ?? '';
    if (spreadsheetId.isEmpty) {
      return 'Brak wybranego arkusza Google Sheets — pominięto aktualizację nazw rysunków i modeli.';
    }

    final allPins = await LocalDb.instance.getAllPins();
    if (allPins.isEmpty) {
      return 'Brak zaindeksowanych numerów na planach PDF.';
    }

    final Map<String, String> idToPdf = {};
    final Map<String, String> idToModel = {};
    for (final pin in allPins) {
      final normRaw = IdUtils.normalizeRaw(pin.rawId);
      if (normRaw.isNotEmpty) {
        idToPdf[normRaw] = pin.pdfName;
        if (pin.detectedModel.trim().isNotEmpty) {
          idToModel[normRaw] = pin.detectedModel.trim();
        }
      }
      if (_isValidNewActualId(pin.currentId)) {
        final normCur = IdUtils.normalizeRaw(pin.currentId);
        if (normCur.isNotEmpty) {
          idToPdf[normCur] = pin.pdfName;
          if (pin.detectedModel.trim().isNotEmpty) {
            idToModel[normCur] = pin.detectedModel.trim();
          }
        }
      }
    }

    final sheetsApi = await _getSheetsApi();
    final sheetTitle = await _resolveFirstSheetTitle(sheetsApi, spreadsheetId);
    final rawRows = await _fetchSheetGrid(sheetsApi, spreadsheetId, sheetTitle, valueRenderOption: 'FORMATTED_VALUE');
    final rows = _deduplicateSheetRowsByNormalizedId(rawRows);
    if (rows.isEmpty) return 'Arkusz Google Sheets jest pusty.';

    final cols = _SheetColumns.resolve(rows.first);
    final List<sheets.ValueRange> updates = [];
    int updatedRows = 0;

    for (int r = 1; r < rows.length; r++) {
      final row = rows[r];
      final oldVal = cols.oldNumber != -1 ? _cellStr(row, cols.oldNumber) : '';
      final actVal = cols.actualNumber != -1 ? _cellStr(row, cols.actualNumber) : '';
      final normAct = _isValidNewActualId(actVal) ? IdUtils.normalizeRaw(actVal) : '';
      final normOld = oldVal.isNotEmpty ? IdUtils.normalizeRaw(oldVal) : '';

      bool rowChanged = false;

      if (cols.drawingName != -1) {
        final matchedPdf = (normAct.isNotEmpty ? idToPdf[normAct] : null) ??
            (normOld.isNotEmpty ? idToPdf[normOld] : null);
        if (matchedPdf != null && matchedPdf.isNotEmpty) {
          final currentPdf = _cellStr(row, cols.drawingName);
          if (currentPdf != matchedPdf) {
            _queueCellUpdate(updates, sheetTitle, cols.drawingName, r, matchedPdf);
            rowChanged = true;
          }
        }
      }

      if (cols.lampModel != -1) {
        final matchedModel = (normAct.isNotEmpty ? idToModel[normAct] : null) ??
            (normOld.isNotEmpty ? idToModel[normOld] : null);
        if (matchedModel != null && matchedModel.isNotEmpty) {
          final currentModel = _cellStr(row, cols.lampModel);
          if (currentModel.isEmpty) {
            _queueCellUpdate(updates, sheetTitle, cols.lampModel, r, matchedModel);
            rowChanged = true;
          }
        }
      }

      if (rowChanged) updatedRows++;
    }

    if (updates.isNotEmpty) {
      await sheetsApi.spreadsheets.values.batchUpdate(
        sheets.BatchUpdateValuesRequest(
          valueInputOption: 'USER_ENTERED',
          data: updates,
        ),
        spreadsheetId,
      );
    }

    final sheetName = prefs.getString('base_excel_name') ?? 'Google Sheets';
    return 'Zaktualizowano nazwę rysunku i model oprawy dla $updatedRows wierszy w "$sheetName" ($sheetTitle).';
  }

  String _extractBatteryFromMonthCell(String rawCell) {
    final s = rawCell.trim();
    if (s.isEmpty) return '';
    final afterColon = s.contains(':') ? s.split(':').last.trim() : s;
    final paren = RegExp(r'\(([^)]+)\)').firstMatch(afterColon);
    final cand = paren != null ? paren.group(1)!.trim() : afterColon;

    final pMahMatch = RegExp(r'(\d{3,5})\s*p\s*(?:mah)?', caseSensitive: false).firstMatch(cand);
    if (pMahMatch != null) {
      return '${pMahMatch.group(1)}p mAh';
    }

    final ahMatch = RegExp(r'(\d+(?:[.,]\d+)?)\s*ah\b', caseSensitive: false).firstMatch(cand);
    if (ahMatch != null && !cand.toLowerCase().contains('mah')) {
      final v = double.tryParse(ahMatch.group(1)!.replaceAll(',', '.'));
      if (v != null && v > 0) return '${(v * 1000).round()}mAh';
    }

    final numMatch = RegExp(r'(\d{3,5})\s*mah\b', caseSensitive: false).firstMatch(cand);
    if (numMatch != null) {
      return '${numMatch.group(1)}mAh';
    }

    // Obsługa gołej liczby w kolumnach miesięcznych (np. "8000", "8000.0", "2500", "1600")
    final bareNumMatch = RegExp(r'^(\d{3,5})(?:\.0+)?$').firstMatch(cand);
    if (bareNumMatch != null) {
      final numVal = int.tryParse(bareNumMatch.group(1)!) ?? 0;
      if (numVal >= 500 && numVal <= 20000) {
        return '${bareNumMatch.group(1)}mAh';
      }
    }

    return '';
  }

  Future<String> prefillInventoryModelsAndHistoryInSheet() async {
    final prefs = await SharedPreferences.getInstance();
    final spreadsheetId = prefs.getString('base_excel_id')?.trim() ?? '';
    if (spreadsheetId.isEmpty) {
      throw Exception('Wybierz arkusz Google Sheets w Ustawieniach.');
    }

    final allPins = await LocalDb.instance.getAllPins();
    if (allPins.isEmpty) {
      throw Exception('Brak zaindeksowanych rzutów PDF. Najpierw wczytaj pliki PDF w Ustawieniach.');
    }

    final Map<String, String> idToPdf = {};
    final Map<String, String> idToPlanCode = {};
    for (final pin in allPins) {
      final normRaw = IdUtils.normalizeRaw(pin.rawId);
      final code = pin.detectedModel.trim();
      if (normRaw.isNotEmpty) {
        idToPdf[normRaw] = pin.pdfName;
        if (code.isNotEmpty) idToPlanCode[normRaw] = code;
      }
      if (_isValidNewActualId(pin.currentId)) {
        final normCur = IdUtils.normalizeRaw(pin.currentId);
        if (normCur.isNotEmpty) {
          idToPdf[normCur] = pin.pdfName;
          if (code.isNotEmpty) idToPlanCode[normCur] = code;
        }
      }
    }

    final sheetsApi = await _getSheetsApi();
    final sheetTitle = await _resolveFirstSheetTitle(sheetsApi, spreadsheetId);
    final rows = await _fetchSheetGrid(sheetsApi, spreadsheetId, sheetTitle, valueRenderOption: 'FORMULA');
    if (rows.isEmpty) {
      throw Exception('Arkusz Google Sheets jest pusty.');
    }

    final cols = _SheetColumns.resolve(rows.first);

    final Map<String, Map<String, int>> capFreqByBaseCode = {};
    for (int r = 1; r < rows.length; r++) {
      final row = rows[r];
      final oldVal = cols.oldNumber != -1 ? _cellStr(row, cols.oldNumber) : '';
      final actVal = cols.actualNumber != -1 ? _cellStr(row, cols.actualNumber) : '';
      final normAct = _isValidNewActualId(actVal) ? IdUtils.normalizeRaw(actVal) : '';
      final normOld = oldVal.isNotEmpty ? IdUtils.normalizeRaw(oldVal) : '';

      final existingModel = cols.lampModel != -1 ? _cellStr(row, cols.lampModel) : '';
      final parsedModel = AwexModelCatalog.parseModelEntry(existingModel);
      final planCode = parsedModel.code.isNotEmpty
          ? parsedModel.code
          : ((normAct.isNotEmpty ? idToPlanCode[normAct] : null) ??
              (normOld.isNotEmpty ? idToPlanCode[normOld] : null) ??
              '');
      if (planCode.isEmpty) continue;
      final baseCode = AwexModelCatalog.baseCodeFromPlanCode(planCode);

      String histCap = cols.batCapacity != -1
          ? _normalizeBatteryCapacityToMah(_cellStr(row, cols.batCapacity))
          : '';
      if (histCap.isEmpty) {
        for (int i = cols.monthCols.length - 1; i >= 0; i--) {
          final extracted = _extractBatteryFromMonthCell(_cellStr(row, cols.monthCols[i]));
          if (extracted.isNotEmpty) {
            histCap = extracted;
            break;
          }
        }
      }
      if (histCap.isNotEmpty) {
        final freqMap = capFreqByBaseCode.putIfAbsent(baseCode, () => <String, int>{});
        freqMap[histCap] = (freqMap[histCap] ?? 0) + 1;
      }
    }

    String estimatedBatteryForPlanCode(String planCode) {
      final baseCode = AwexModelCatalog.baseCodeFromPlanCode(planCode);
      final freqMap = capFreqByBaseCode[baseCode];
      if (freqMap != null && freqMap.isNotEmpty) {
        String bestCap = '';
        int bestCnt = -1;
        freqMap.forEach((cap, cnt) {
          if (cnt > bestCnt) {
            bestCnt = cnt;
            bestCap = cap;
          }
        });
        if (bestCap.isNotEmpty) return bestCap;
      }
      return AwexModelCatalog.defaultBatteryForCode(planCode);
    }

    final List<sheets.ValueRange> updates = [];
    int prefilledModelsCount = 0;
    int updatedDoneBatteriesCount = 0;

    for (int r = 1; r < rows.length; r++) {
      final row = rows[r];
      final oldVal = cols.oldNumber != -1 ? _cellStr(row, cols.oldNumber) : '';
      final actVal = cols.actualNumber != -1 ? _cellStr(row, cols.actualNumber) : '';
      final normAct = _isValidNewActualId(actVal) ? IdUtils.normalizeRaw(actVal) : '';
      final normOld = oldVal.isNotEmpty ? IdUtils.normalizeRaw(oldVal) : '';
      if (normAct.isEmpty && normOld.isEmpty) continue;

      final delDate = cols.deletedLamps != -1 ? _cellStr(row, cols.deletedLamps) : '';
      if (delDate.isNotEmpty) continue;

      if (cols.drawingName != -1) {
        final curPdf = _cellStr(row, cols.drawingName);
        if (curPdf.isEmpty) {
          final matchedPdf = (normAct.isNotEmpty ? idToPdf[normAct] : null) ??
              (normOld.isNotEmpty ? idToPdf[normOld] : null);
          if (matchedPdf != null && matchedPdf.isNotEmpty) {
            _queueCellUpdate(updates, sheetTitle, cols.drawingName, r, matchedPdf);
          }
        }
      }

      final rawPhotoCell = cols.photoUrl != -1 ? _cellStr(row, cols.photoUrl) : '';
      final photoLabel = _extractLabelFromCell(rawPhotoCell);
      final photoUrl = _extractUrlFromCell(rawPhotoCell);
      final photoDate = extractHumanDateTimeFromText(photoLabel).isNotEmpty
          ? extractHumanDateTimeFromText(photoLabel)
          : extractHumanDateTimeFromText(photoUrl);

      final ostBatVal = cols.ostWymBat != -1 ? _cellStr(row, cols.ostWymBat) : '';
      final batCapVal = cols.batCapacity != -1 ? _cellStr(row, cols.batCapacity) : '';
      final notesVal = cols.notes != -1 ? _cellStr(row, cols.notes) : '';

      String monthBatCap = '';
      for (int i = cols.monthCols.length - 1; i >= 0; i--) {
        final extracted = _extractBatteryFromMonthCell(_cellStr(row, cols.monthCols[i]));
        if (extracted.isNotEmpty) {
          monthBatCap = extracted;
          break;
        }
      }

      final bool isAlreadyDone = ostBatVal.isNotEmpty ||
          batCapVal.isNotEmpty ||
          monthBatCap.isNotEmpty ||
          rawPhotoCell.isNotEmpty;

      if (isAlreadyDone) {
        bool touchedDoneRow = false;
        final normExistingBat = _normalizeBatteryCapacityToMah(batCapVal);
        final effectiveDoneBat = normExistingBat.isNotEmpty ? normExistingBat : monthBatCap;

        if (cols.batCapacity != -1 && effectiveDoneBat.isNotEmpty && batCapVal != effectiveDoneBat) {
          _queueCellUpdate(updates, sheetTitle, cols.batCapacity, r, effectiveDoneBat);
          touchedDoneRow = true;
        }
        if (cols.batTech != -1) {
          final curTech = _cellStr(row, cols.batTech);
          final resolvedTech = AwexModelCatalog.resolveBatteryTech(
            notes: notesVal,
            explicitTech: curTech,
          );
          if (curTech != resolvedTech) {
            _queueCellUpdate(updates, sheetTitle, cols.batTech, r, resolvedTech);
            touchedDoneRow = true;
          }
        }
        if (cols.ostWymBat != -1 && ostBatVal.isEmpty && photoDate.isNotEmpty) {
          _queueCellUpdate(updates, sheetTitle, cols.ostWymBat, r, photoDate);
          touchedDoneRow = true;
        }
        if (touchedDoneRow) updatedDoneBatteriesCount++;
      }

      if (cols.lampModel != -1) {
        final curModel = _cellStr(row, cols.lampModel);
        if (curModel.isEmpty) {
          final matchedCode = (normAct.isNotEmpty ? idToPlanCode[normAct] : null) ??
              (normOld.isNotEmpty ? idToPlanCode[normOld] : null) ??
              '';
          if (matchedCode.isNotEmpty) {
            final estBat = estimatedBatteryForPlanCode(matchedCode);
            final formattedEst = AwexModelCatalog.formatEstimatedSheetValue(
              planCode: matchedCode,
              estimatedBattery: estBat,
            );
            if (formattedEst.isNotEmpty) {
              _queueCellUpdate(updates, sheetTitle, cols.lampModel, r, formattedEst);
              prefilledModelsCount++;
            }
          }
        }
      }
    }

    if (updates.isNotEmpty) {
      await sheetsApi.spreadsheets.values.batchUpdate(
        sheets.BatchUpdateValuesRequest(
          valueInputOption: 'USER_ENTERED',
          data: updates,
        ),
        spreadsheetId,
      );
    }

    final sheetName = prefs.getString('base_excel_name') ?? 'Google Sheets';
    return 'Wstępna inwentaryzacja "$sheetName" ($sheetTitle) zakończona:\n'
        '• Wstępnie uzupełniono model z "?" dla $prefilledModelsCount opraw.\n'
        '• Uzupełniono pojemność z historii / datę ze zdjęcia dla $updatedDoneBatteriesCount zrobionych opraw.';
  }

  // Odcisk ostatniego pełnego importu (tylko w pamięci, do restartu aplikacji).
  static String? _lastImportFingerprint;
  static DateTime? _lastImportAt;

  Future<String> _importFingerprint(String source) async {
    final db = await LocalDb.instance.database;
    // total_changes() rośnie przy każdym zapisie w bazie na tym połączeniu.
    final res = await db.rawQuery('SELECT total_changes() AS c');
    return '${identityHashCode(db)}|${res.first['c']}|$source';
  }

  /// [onlyIfChanged]: pomiń import, gdy ani arkusz, ani lokalna baza się nie
  /// zmieniły (najdłużej przez 15 minut). Zwraca wtedy pusty tekst.
  Future<String> pullSheetStateToLocal({bool onlyIfChanged = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final spreadsheetId = prefs.getString('base_excel_id')?.trim() ?? '';
    final lampMask = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
    if (spreadsheetId.isEmpty) {
      throw Exception('Wybierz arkusz Google Sheets w Ustawieniach.');
    }

    final sheetsApi = await _getSheetsApi();
    final sheetTitle = await _resolveFirstSheetTitle(sheetsApi, spreadsheetId);
    final rows = await _fetchSheetGrid(sheetsApi, spreadsheetId, sheetTitle, valueRenderOption: 'FORMULA');
    if (rows.isEmpty) {
      throw Exception('Wybrany arkusz Google Sheets nie zawiera danych.');
    }

    final source = '$spreadsheetId|$sheetTitle|$lampMask|${jsonEncode(rows)}';
    if (onlyIfChanged &&
        _lastImportAt != null &&
        DateTime.now().difference(_lastImportAt!) < const Duration(minutes: 15) &&
        _lastImportFingerprint == await _importFingerprint(source)) {
      return '';
    }

    final cols = _SheetColumns.resolve(rows.first);
    final allPins = await LocalDb.instance.getAllPins();
    final Map<String, int> normCounts = {};
    final Map<String, String> detectedModelByNormId = {};
    for (final pin in allPins) {
      final k = IdUtils.normalizeRaw(pin.rawId);
      normCounts[k] = (normCounts[k] ?? 0) + 1;
      if (pin.detectedModel.trim().isNotEmpty) {
        detectedModelByNormId[k] = pin.detectedModel.trim();
      }
    }
    final Set<String> duplicateNormIds = {
      for (final e in normCounts.entries)
        if (e.value > 1) e.key,
    };

    int importedCount = 0;
    final Map<String, int> sheetRowCountsByNormId = {};

    // Oprawy z niewysłanymi zmianami zostają bez zmian; reszta przychodzi z arkusza.
    final pendingIdls = <String>{};
    final pendingNumbers = <String>{};
    for (final q in await LocalDb.instance.getPendingQueue()) {
      if (q.idl.trim().isNotEmpty) {
        pendingIdls.add(q.idl.trim().toLowerCase());
      } else {
        pendingNumbers.add(IdUtils.normalizeRaw(q.baseId));
      }
    }
    final importedKeys = <String>{};
    final idlsWithPins = <String>{};
    final signatures = _readSignatures(prefs);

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

    for (int r = 1; r < rows.length; r++) {
      final row = rows[r];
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

      final sheetIdl = cols.idl != -1 ? _cellStr(row, cols.idl).trim().toLowerCase() : '';
      if (pendingIdls.contains(sheetIdl) || pendingNumbers.contains(IdUtils.normalizeRaw(extractedBase))) {
        continue;
      }
      if (sheetIdl.isNotEmpty) signatures[sheetIdl] = _rowSignature(row);

      final sheetModel = cols.lampModel != -1 ? _cellStr(row, cols.lampModel) : '';
      final fallbackDetectedModel = detectedModelByNormId[IdUtils.normalizeRaw(extractedBase)] ??
          (extractedActual.isNotEmpty ? (detectedModelByNormId[IdUtils.normalizeRaw(extractedActual)] ?? '') : '');
      final effectiveModel = sheetModel.isNotEmpty ? sheetModel : fallbackDetectedModel;

      final modDateVal = cols.lastModDate != -1 ? _cellStr(row, cols.lastModDate) : '';
      final modPowerVal = cols.modulePower != -1 ? _cellStr(row, cols.modulePower) : '';
      final rawModPhotoCell = cols.modulePhoto != -1 ? _cellStr(row, cols.modulePhoto) : '';
      final modPhotoUrl = _extractUrlFromCell(rawModPhotoCell);
      final modPhotoLabel = _extractLabelFromCell(rawModPhotoCell);

      final ostBatVal = cols.ostWymBat != -1 ? _cellStr(row, cols.ostWymBat) : '';
      final batCapColVal = cols.batCapacity != -1 ? _cellStr(row, cols.batCapacity) : '';
      final batTechColVal = cols.batTech != -1 ? _cellStr(row, cols.batTech) : '';

      String anyMonthVal = '';
      for (int i = cols.monthCols.length - 1; i >= 0; i--) {
        final cIdx = cols.monthCols[i];
        final v = _cellStr(row, cIdx);
        if (v.isNotEmpty) {
          final hName = rows.first[cIdx].trim();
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
          : (ostBatVal.isNotEmpty ? ostBatVal : anyMonthVal);
      final effectiveBatCap = _normalizeBatteryCapacityToMah(rawEffectiveBatCap);
      final effectiveBatTech = AwexModelCatalog.resolveBatteryTech(
        notes: notes,
        explicitTech: batTechColVal,
      );

      final bool hasModEntry = modDateVal.isNotEmpty || modPowerVal.isNotEmpty;
      final String effectiveModSpec = modPowerVal.isNotEmpty
          ? modPowerVal
          : (modDateVal.isNotEmpty ? extractHumanDateTimeFromText(modDateVal) : '');

      final rowIdl = cols.idl != -1 ? _cellStr(row, cols.idl) : '';
      final effectiveIdl = rowIdl.trim();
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
      final prevStatus = effectiveIdl.trim().isNotEmpty
          ? await LocalDb.instance.getStatusByIdl(effectiveIdl.trim())
          : null;        
      final status = LampStatus(
        idl: effectiveIdl,
        baseId: extractedBase,
        actualId: extractedActual,
        lampModel: effectiveModel,
        hasBattery: hasBatEntry,
        batteryCapacity: effectiveBatCap,
        batteryTech: effectiveBatTech,
        hasModule: hasModEntry,
        moduleSpec: effectiveModSpec,
        isDeleted: isDeleted,
        deletedAt: delDate.isNotEmpty ? extractHumanDateTimeFromText(delDate) : '',
        comment: notes,
        author: author,
        photoLocalPath: prevStatus?.photoLocalPath ?? '',
        photoDriveUrl: photoUrl.isNotEmpty ? photoUrl : photoLabel,
        modulePhotoLocalPath: prevStatus?.modulePhotoLocalPath ?? '',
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
      importedKeys.add(LocalDb.statusKey(status.idl, status.baseId));
      if (parsedCoordsList.isNotEmpty) idlsWithPins.add(status.idl.trim());

      if (parsedCoordsList.isNotEmpty) {
        await LocalDb.instance.deleteManualPinsByIdl(effectiveIdl);
      }

      for (final pt in parsedCoordsList) {
        final samePlan = allPins
            .where((p) => !p.isManualPin && IdUtils.extractPlanPrefix(p.pdfName) == pt.planPrefix)
            .map((p) => p.pdfName);
        final targetPdf = drawingName.isNotEmpty &&
                (samePlan.isEmpty || IdUtils.extractPlanPrefix(drawingName) == pt.planPrefix)
            ? drawingName
            : (samePlan.firstOrNull ?? pt.planPrefix);
        if (targetPdf.isEmpty) continue;
        final halfW = (pt.width > 0 ? pt.width : 20.0) / 2.0;
        final halfH = (pt.height > 0 ? pt.height : 7.0) / 2.0;
        await LocalDb.instance.insertOrUpdateManualPin(
          LampPin(
            pdfName: targetPdf,
            pageIndex: pt.pageIndex,
            rawId: extractedBase,
            currentId: extractedActual,
            idl: effectiveIdl,
            detectedModel: effectiveModel,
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
    if (importedKeys.length >= 10 && sheetRowCountsByNormId.isNotEmpty) {
      await LocalDb.instance.pruneUnmatchedAutoPins(sheetRowCountsByNormId.keys.toSet());
    }

    // Zabezpieczenie: arkusz bez kolumny IDL lub bez danych niczego nie kasuje.
    if (cols.idl != -1 && importedKeys.isNotEmpty) {
      await LocalDb.instance.dropNotInSheet(
        statusKeys: importedKeys,
        idlsWithPins: idlsWithPins,
        pendingIdls: pendingIdls,
        pendingNumbers: pendingNumbers,
      );
    }
    await prefs.setString('row_signatures', jsonEncode(signatures));

    _lastImportFingerprint = await _importFingerprint(source);
    _lastImportAt = DateTime.now();

    final activeName = prefs.getString('base_excel_name') ?? 'Google Sheets';
    return 'Zalogowano (${_googleSignIn.currentUser?.email}) i pobrano $importedCount opraw z arkusza "$activeName" ($sheetTitle).';
  }
   static const String _kPhotoUploadAbortedMsg = '__PHOTO_UPLOAD_ABORTED__';

  Future<String> _uploadSinglePhotoToDrive(
    drive.DriveApi api,
    String localPath,
    String preferredFileName,
    String fallbackId,
    String photosFolderId, {
    String? folderDateName,
    String captionLine = '',
  }) async {
    final cleanPath = localPath.trim();
    if (cleanPath.isEmpty || !File(cleanPath).existsSync()) return '';
    File photoFile = File(cleanPath);
    if (captionLine.trim().isNotEmpty) {
      photoFile = await PhotoService.createPhotoFileWithCaptionBar(
        sourcePath: cleanPath,
        captionLine: captionLine,
      );
    }
    final ts = DateFormat('yyyy-MM-dd_HHmmss').format(DateTime.now());
    final idForName = fallbackId.replaceAll(':', '-');
    final drivePhotoName = preferredFileName.trim().isNotEmpty
        ? preferredFileName.trim()
        : '${ts}_$idForName${p.extension(cleanPath)}';

    final resolvedDateFolder = _resolveFolderDateName(
      folderDateName?.trim().isNotEmpty == true ? folderDateName! : drivePhotoName,
    );
    final targetParentId = photosFolderId.trim().isNotEmpty
        ? await _getOrCreateDateSubfolderId(api, photosFolderId.trim(), resolvedDateFolder)
        : '';

    final drivePhotoMeta = drive.File()
      ..name = drivePhotoName
      ..parents = [if (targetParentId.isNotEmpty) targetParentId];

    if (_abortPhotoUpload || _textPriorityPending) {
      throw StateError(_kPhotoUploadAbortedMsg);
    }

    final photoClient = await _getAuthClient();
    _activePhotoClient = photoClient;
    final drive.DriveApi uploadApi = drive.DriveApi(photoClient);
    final media = drive.Media(photoFile.openRead(), await photoFile.length());
    late final drive.File createdPhoto;
    try {
      createdPhoto = await uploadApi.files.create(
        drivePhotoMeta,
        uploadMedia: media,
        supportsAllDrives: true,
        $fields: 'id, webViewLink',
      );
    } catch (e) {
      if (_abortPhotoUpload ||
          _textPriorityPending ||
          e.toString().contains(_kPhotoUploadAbortedMsg)) {
        throw StateError(_kPhotoUploadAbortedMsg);
      }
      rethrow;
    } finally {
      if (identical(_activePhotoClient, photoClient)) {
        _activePhotoClient = null;
      }
      photoClient.close();
    }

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
            final host = ['drive', 'google', 'com'].join('.');
      return 'https://$host/file/d/$fileId/view?usp=sharing';
    }
    return createdPhoto.webViewLink ?? '';
  }


  static Future<void> _flushChain = Future<void>.value();

  static Map<String, String> _readSignatures(SharedPreferences prefs) =>
      Map<String, String>.from(jsonDecode(prefs.getString('row_signatures') ?? '{}') as Map);

  static String _rowSignature(List<String> row) =>
      row.map((c) => c.trim()).join('\u0001').replaceAll(RegExp('\u0001+\$'), '');

  /// Decyzja operatora „wyślij moje”: pomija kontrolę dla tego wiersza.
  Future<void> acceptOverwrite(String idl) async {
    final prefs = await SharedPreferences.getInstance();
    final sig = _readSignatures(prefs)..remove(idl);
    await prefs.setString('row_signatures', jsonEncode(sig));
  }

  /// Co właśnie robi synchronizacja (pusty tekst = nic).
  static final ValueNotifier<String> activity = ValueNotifier<String>('');
  bool _photosDeferred = false;

  bool _textPriorityPending = false;
  bool _abortPhotoUpload = false;
  http.Client? _activePhotoClient;

  void notifyHighPriorityTextQueued() {
    _textPriorityPending = true;
    _abortPhotoUpload = true;
    final client = _activePhotoClient;
    _activePhotoClient = null;
    client?.close();
  }

  Future<String> flushOfflineQueue() {
    final run = _flushChain.then((_) async {
      try {
        String lastMsg = 'Wszystkie dane są już zsynchronizowane.';
        bool pulledSheetThisRun = false;
        while (true) {
          // KOLEJKA 1 (wysoki priorytet): dane tekstowe -> Google Sheets + jednorazowe pobranie zmian z bazy
          if (_textPriorityPending) pulledSheetThisRun = false;
          _textPriorityPending = false;
          _abortPhotoUpload = false;
          _photosDeferred = false;
          activity.value = 'Wysyłanie danych…';
          lastMsg = await _flushOfflineQueueInternal(withPhotos: false);

          // Pobieramy arkusz tylko raz w jednym cyklu synchronizacji (unikamy podwójnego pobierania po zdjęciach)
          if (!pulledSheetThisRun) {
            activity.value = 'Pobieranie zmian z bazy…';
            await pullSheetStateToLocal();
            pulledSheetThisRun = true;
          }

          // Jeśli w międzyczasie użytkownik zapisał nowe dane tekstowe — ponawiamy Kolejkę 1
          if (_textPriorityPending) {
            continue;
          }

          // Jeśli nie ma oczekujących zdjęć do wysłania, kończymy
          if (!_photosDeferred) {
            return lastMsg;
          }

          // KOLEJKA 2 (niski priorytet): wysyłka zdjęć na Google Drive
          activity.value = 'Dane wysłane. Wysyłanie zdjęć…';
          _abortPhotoUpload = false;
          try {
            await _flushOfflineQueueInternal(withPhotos: true);
          } on StateError catch (e) {
            if (e.message == _kPhotoUploadAbortedMsg) {
              _photosDeferred = true;
            } else {
              rethrow;
            }
          }
          // Jeśli zdjęcie zostało przerwane przez nowe dane w Kolejce 1 — wracamy na początek pętli
          if (_textPriorityPending || _abortPhotoUpload) {
            continue;
          }

          // Pobieramy zaktualizowane linki =HYPERLINK zdjęć z arkusza do lokalnej bazy
          await pullSheetStateToLocal();

          return lastMsg;
        }
      } finally {
        activity.value = '';
      }
    });
    _flushChain = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  Future<String> _flushOfflineQueueInternal({required bool withPhotos}) async {
    final rawPending = await LocalDb.instance.getPendingQueue();
    if (rawPending.isEmpty) {
      return 'Wszystkie dane są już zsynchronizowane.';
    }
    // Zwijanie wielokrotnych wpisów dla tego samego baseId (bez zmiany kolejności między różnymi lampami)
    final Map<String, SyncQueueItem> latestByBase = {};
    final Map<String, List<int>> supersededIdsByBase = {};
    final List<SyncQueueItem> pending = [];
    for (final q in rawPending) {
      final isSpecial = q.comment.trim().startsWith('__CLEAR_COORD__:') || q.comment.contains('__CLEAR_ROW_KEEP_IDL__') || q.comment.contains('__SET_COORDS__') || q.addNewExcelRow;
      if (isSpecial || q.baseId.trim().isEmpty) {
        pending.add(q);
        continue;
      }
      // Klucz z IDL: różne oprawy o tym samym numerze nie mogą się zlać.
      final key = '${q.idl.trim().toLowerCase()}|${IdUtils.normalizeWithSuffix(q.baseId)}';
      if (latestByBase.containsKey(key)) {
        final prev = latestByBase[key]!;
        if (prev.id != null) {
          supersededIdsByBase.putIfAbsent(key, () => []).add(prev.id!);
        }
        final prevFlags = <String>[
          if (q.isDeleted) '__CLEAR_BAT__',
          if (q.isDeleted) '__CLEAR_MOD__',
          if (prev.comment.contains('__CLEAR_BAT__') && !q.hasBattery) '__CLEAR_BAT__',
          if (prev.comment.contains('__CLEAR_MOD__') && !q.hasModule) '__CLEAR_MOD__',
          if (prev.comment.contains('__CLEAR_DEL__') && !q.isDeleted) '__CLEAR_DEL__',
        ];
        final mergedComment = [
          q.comment.trim(),
          ...prevFlags.where((f) => !q.comment.contains(f)),
        ].where((e) => e.isNotEmpty).join(' ');
        latestByBase[key] = SyncQueueItem(
          id: q.id,
          idl: q.idl,
          baseId: q.baseId,
          actualId: q.actualId,
          lampModel: q.lampModel,
          hasBattery: q.isDeleted ? false : q.hasBattery,
          batteryCapacity: q.isDeleted ? '' : q.batteryCapacity,
          batteryTech: q.isDeleted ? '' : q.batteryTech,
          hasModule: q.isDeleted ? false : q.hasModule,
          moduleSpec: q.isDeleted ? '' : q.moduleSpec,
          isDeleted: q.isDeleted,
          deletedAt: q.deletedAt,
          comment: mergedComment,
          author: q.author.isNotEmpty ? q.author : prev.author,
          photoLocalPath: q.isDeleted
              ? ''
              : (q.photoLocalPath.isNotEmpty ? q.photoLocalPath : prev.photoLocalPath),
          photoFileName: q.isDeleted
              ? ''
              : (q.photoFileName.isNotEmpty ? q.photoFileName : prev.photoFileName),
          photoTakenAt: q.isDeleted
              ? ''
              : (q.photoTakenAt.isNotEmpty ? q.photoTakenAt : prev.photoTakenAt),
          existingPhotoDriveUrl: q.isDeleted
              ? ''
              : (q.existingPhotoDriveUrl.isNotEmpty ? q.existingPhotoDriveUrl : prev.existingPhotoDriveUrl),
          modulePhotoLocalPath: q.isDeleted
              ? ''
              : (q.modulePhotoLocalPath.isNotEmpty ? q.modulePhotoLocalPath : prev.modulePhotoLocalPath),
          modulePhotoFileName: q.isDeleted
              ? ''
              : (q.modulePhotoFileName.isNotEmpty ? q.modulePhotoFileName : prev.modulePhotoFileName),
          modulePhotoTakenAt: q.isDeleted
              ? ''
              : (q.modulePhotoTakenAt.isNotEmpty ? q.modulePhotoTakenAt : prev.modulePhotoTakenAt),
          existingModulePhotoDriveUrl: q.isDeleted
              ? ''
              : (q.existingModulePhotoDriveUrl.isNotEmpty
                  ? q.existingModulePhotoDriveUrl
                  : prev.existingModulePhotoDriveUrl),
          isOutOfBase: q.isOutOfBase,
          hasRelocatedCoords: q.hasRelocatedCoords || prev.hasRelocatedCoords,
          coordsEntry: q.coordsEntry.isNotEmpty ? q.coordsEntry : prev.coordsEntry,
          appendCoords: q.hasRelocatedCoords ? q.appendCoords : prev.appendCoords,
          addNewExcelRow: q.addNewExcelRow,
          pdfName: q.pdfName,
          pageIndex: q.pageIndex,
          pinX: q.pinX ?? prev.pinX,
          pinY: q.pinY ?? prev.pinY,
          createdAt: q.createdAt,
          synced: q.synced,
        );
      } else {
        latestByBase[key] = q;
      }
    }
    pending.addAll(latestByBase.values);
    // Zastąpione wpisy wiążemy z id wpisu, który faktycznie zostanie wysłany.
    final Map<int, List<int>> supersededByQueueId = {
      for (final e in latestByBase.entries)
        if (e.value.id != null && supersededIdsByBase[e.key] != null)
          e.value.id!: supersededIdsByBase[e.key]!,
    };

    final prefs = await SharedPreferences.getInstance();
    final folderId = prefs.getString('drive_folder_id') ?? '';
    final rawPhotosFolderId = prefs.getString('photos_folder_id')?.trim() ?? '';
    final photosFolderId = rawPhotosFolderId.isNotEmpty ? rawPhotosFolderId : folderId;
    final spreadsheetId = prefs.getString('base_excel_id')?.trim() ?? '';
    final lampMask = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
    if (spreadsheetId.isEmpty) {
      throw Exception('Brak wybranego arkusza Google Sheets w Ustawieniach.');
    }

    final driveApi = await _getDriveApi();
    final sheetsApi = await _getSheetsApi();
    final sheetTitle = await _resolveFirstSheetTitle(sheetsApi, spreadsheetId);

    final isCustomAuthor = prefs.getBool(_kAuthorCustomKey) ?? false;
    final configuredAuthor = prefs.getString('author_name')?.trim() ?? '';
    final fallbackEmail = _googleSignIn.currentUser?.email.trim() ??
        (prefs.getString('google_user_email')?.trim() ?? '');
    if (!isCustomAuthor && configuredAuthor.isEmpty && fallbackEmail.isNotEmpty) {
      await prefs.setString('author_name', fallbackEmail);
    }

    final rows = await _fetchSheetGrid(sheetsApi, spreadsheetId, sheetTitle, valueRenderOption: 'FORMULA');
    if (rows.isEmpty) {
      throw Exception('Arkusz Google Sheets jest pusty (brak wiersza nagłówków).');
    }
    final cols = _SheetColumns.resolve(rows.first);
    final allPins = await LocalDb.instance.getAllPins();

    int syncedCount = 0;
    final Map<String, String> tmpToReal = {};
    final signatures = _readSignatures(prefs);
    final current = <String, String>{
      if (cols.idl != -1)
        for (final r in rows.skip(1))
          _cellStr(r, cols.idl).trim().toLowerCase(): _rowSignature(r),
    };
    final conflicts = <String>{};
    final List<int> processedQueueIds = [];
    final List<sheets.ValueRange> batchUpdates = [];

    List<String> ensureRowBuffer(int targetRow) {
      while (rows.length <= targetRow) {
        rows.add(<String>[]);
      }
      return rows[targetRow];
    }

    // Stan wiersza z ostatniego pobrania i z arkusza przed tą wysyłką.
    List<String> baseRow = const [];
    List<String> remoteRow = const [];
    var mineBat = '';
    var mineMod = '';
    var mineDel = '';
    var itemConflict = false;
    final keptRemote = <String>{};
    String cellOf(List<String> r, int c) => c >= 0 && c < r.length ? r[c].trim() : '';

    void writeCell(int colIdx, int targetRow, String value) {
      if (colIdx < 0) return;
      if (baseRow.isNotEmpty) {
        final base = cellOf(baseRow, colIdx);
        final remote = cellOf(remoteRow, colIdx);
        final mine = value.trim();
        final isHyperlinkUpgrade = (colIdx == cols.photoUrl || colIdx == cols.modulePhoto) &&
            mine.toUpperCase().startsWith('=HYPERLINK(');
        if (remote != base && remote != mine && !isHyperlinkUpgrade) {
          if (mine == base) return; // tego nie zmieniałem: zostaje z arkusza
          var dateCol = -1;
          var myDate = '';
          if ([cols.ostWymBat, cols.batCapacity, cols.batTech, cols.photoUrl].contains(colIdx)) {
            dateCol = cols.ostWymBat;
            myDate = mineBat;
          } else if ([cols.lastModDate, cols.modulePower, cols.modulePhoto].contains(colIdx)) {
            dateCol = cols.lastModDate;
            myDate = mineMod;
          } else if (colIdx == cols.deletedLamps) {
            dateCol = colIdx;
            myDate = mineDel;
          }
          final theirDate = extractHumanDateTimeFromText(cellOf(remoteRow, dateCol));
          if (myDate.isEmpty || theirDate.isEmpty) {
            if (colIdx != cols.author) {
              itemConflict = true; // brak daty do porównania: pytamy operatora
              return;
            }
          } else if (myDate.compareTo(theirDate) < 0) {
            keptRemote.add(cellOf(remoteRow, cols.idl));
            return; // w arkuszu jest nowsza zmiana
          }
        }

        // Zapisana komórka staje się nowym punktem odniesienia.
        while (baseRow.length <= colIdx) {
          baseRow.add('');
        }
        baseRow[colIdx] = mine;
      }
      final rowBuf = ensureRowBuffer(targetRow);
      while (rowBuf.length <= colIdx) {
        rowBuf.add('');
      }
      rowBuf[colIdx] = value;
      _queueCellUpdate(batchUpdates, sheetTitle, colIdx, targetRow, value);
    }

    for (final item in pending) {
    if (withPhotos && (_abortPhotoUpload || _textPriorityPending)) {
    _photosDeferred = true;
    break;
  }
      final int? qId = item.id;
      final checkIdl = item.idl.trim().toLowerCase();
      final known = signatures[checkIdl];
      baseRow = known == null ? <String>[] : known.split('\u0001');
      remoteRow = (current[checkIdl] ?? '').split('\u0001');
      itemConflict = false;
      String dateOf(String v) => extractHumanDateTimeFromText(v);
      mineBat = item.hasBattery
          ? dateOf(item.photoTakenAt.isNotEmpty ? item.photoTakenAt : item.createdAt)
          : '';
      mineMod = item.hasModule
          ? dateOf(item.modulePhotoTakenAt.isNotEmpty ? item.modulePhotoTakenAt : item.createdAt)
          : '';
      mineDel = item.isDeleted ? dateOf(item.deletedAt) : '';
      if (item.comment == '__SET_COORDS__') {
        final idl = item.idl.trim();
        var row = -1;
        for (var r = 1; r < rows.length; r++) {
          if (_cellStr(rows[r], cols.idl).trim() == (tmpToReal[idl] ?? idl)) row = r;
        }
        if (row == -1 && idl.startsWith('TMP-')) {
          row = _findNextInsertRow(rows, cols);
          var real = _cellStr(ensureRowBuffer(row), cols.idl).trim();
          if (real.isEmpty) {
            var maxIdl = 0;
            for (final r in rows.skip(1)) {
              maxIdl = max(maxIdl, int.tryParse(_cellStr(r, cols.idl).trim()) ?? 0);
            }
            real = '${maxIdl + 1}';
            writeCell(cols.idl, row, real);
          }
          tmpToReal[idl] = real;
          writeCell(cols.oldNumber, row, item.baseId);
        }
        // Bez wiersza lub kolumny współrzędnych wpis zostaje w kolejce.
        if (row == -1 || cols.pdfCoords == -1) continue;
        writeCell(cols.drawingName, row, item.pdfName);
        writeCell(cols.pdfCoords, row, item.coordsEntry);
        if (qId != null) processedQueueIds.add(qId);
        syncedCount++;
        continue;
      }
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

      final photoCaption = PhotoService.formatPhotoCaptionLine(
        lampId: idForPhoto,
        capacity: item.hasBattery ? _normalizeBatteryCapacityToMah(item.batteryCapacity) : '',
        batteryTech: item.hasBattery
            ? AwexModelCatalog.resolveBatteryTech(
                notes: item.comment,
                explicitTech: item.batteryTech,
              )
            : '',
        moduleSpec: item.hasModule ? item.moduleSpec : '',
        timestamp: entryTimestamp,
        isDeleted: item.isDeleted,
        isModule: false,
      );

      // Bez IDL nie odkładamy zdjęć, bo druga wysyłka nie znalazłaby wiersza.
      final bool defer = !withPhotos &&
          item.idl.trim().isNotEmpty &&
          (localPhotoPath.isNotEmpty || localModulePhotoPath.isNotEmpty);
      if (defer) _photosDeferred = true;

      final uploadedPhotoUrl = await _uploadSinglePhotoToDrive(
        driveApi,
        defer ? '' : localPhotoPath,
        item.photoFileName,
        idForPhoto,
        photosFolderId,
        folderDateName: _resolveFolderDateName(entryTimestamp),
        captionLine: photoCaption,
      );

      final modPhotoCaption = PhotoService.formatPhotoCaptionLine(
        lampId: idForPhoto,
        moduleSpec: item.moduleSpec,
        timestamp: modTimestamp,
        isDeleted: item.isDeleted,
        isModule: true,
      );

      final uploadedModulePhotoUrl = await _uploadSinglePhotoToDrive(
        driveApi,
        defer ? '' : localModulePhotoPath,
        item.modulePhotoFileName,
        '${idForPhoto}_MOD',
        photosFolderId,
        folderDateName: _resolveFolderDateName(modTimestamp),
        captionLine: modPhotoCaption,
      );

      final normBase = IdUtils.normalizeRaw(baseId);
      final normActual = actualId.isNotEmpty ? IdUtils.normalizeRaw(actualId) : '';

      final List<int> matchingRows = [];
      final cleanItemIdl = (tmpToReal[item.idl.trim()] ?? item.idl).trim().toLowerCase();
      if (cleanItemIdl.isNotEmpty && cols.idl != -1) {
        for (int r = 1; r < rows.length; r++) {
          final rowIdl = _cellStr(rows[r], cols.idl).trim().toLowerCase();
          if (rowIdl == cleanItemIdl) {
            matchingRows.add(r);
          }
        }
      }
      if (matchingRows.isEmpty) {
        for (int r = 1; r < rows.length; r++) {
          final row = rows[r];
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
      }

      final int pdfOccurrenceCount = allPins
          .where((pin) => IdUtils.normalizeRaw(pin.rawId) == normBase)
          .length;

      // Tymczasowy IDL oznacza nową oprawę: zawsze osobny wiersz.
      final bool isTmpIdl = cleanItemIdl.startsWith('tmp-');
      int targetRow = -1;
      if (item.addNewExcelRow || isTmpIdl) {
        targetRow = _findNextInsertRow(rows, cols);
        writeCell(cols.oldNumber, targetRow, 'brak-nowa oprawa');
        final newNumber = actualId.isNotEmpty ? actualId : baseId;
        if (_isValidNewActualId(newNumber)) {
          writeCell(cols.actualNumber, targetRow, newNumber);
        }
      } else if (matchingRows.isEmpty) {
        targetRow = _findNextInsertRow(rows, cols);
        final idToInsert = actualId.isNotEmpty ? actualId : baseId;
        writeCell(cols.oldNumber, targetRow, 'brak-nowa oprawa');
        writeCell(cols.actualNumber, targetRow, idToInsert);
      } else if (matchingRows.length > pdfOccurrenceCount && pdfOccurrenceCount > 0) {
        targetRow = matchingRows.first;
      } else if (matchingRows.length == 1) {
        targetRow = matchingRows.first;
      } else {
        targetRow = -1;
        if (item.pinX != null && item.pinY != null && cols.pdfCoords != -1) {
          double bestDist = double.infinity;
          for (final r in matchingRows) {
            final pts = parseAllPdfCoords(_cellStr(rows[r], cols.pdfCoords));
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
            final rowPdfNorm = _cellStr(rows[r], cols.drawingName).toLowerCase();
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
          targetRow = _findNextInsertRow(rows, cols);
          writeCell(cols.oldNumber, targetRow, 'brak-nowa oprawa');
          writeCell(cols.actualNumber, targetRow, actualId.isNotEmpty ? actualId : baseId);
          if (cols.notes != -1) {
            final prevNote = _cellStr(ensureRowBuffer(targetRow), cols.notes);
            final conflictNote = 'Konflikt wielu wierszy dla $baseId — dopisano osobno';
            writeCell(
              cols.notes,
              targetRow,
              prevNote.isEmpty ? conflictNote : '$prevNote | $conflictNote',
            );
          }
        }
      }

      final rowBuf = ensureRowBuffer(targetRow);
      if (isTmpIdl && cols.idl != -1) {
        var realIdl = _cellStr(rowBuf, cols.idl).trim();
        if (realIdl.isEmpty) {
          var maxIdl = 0;
          for (final r in rows.skip(1)) {
            final n = int.tryParse(_cellStr(r, cols.idl).trim()) ?? 0;
            if (n > maxIdl) maxIdl = n;
          }
          realIdl = '${maxIdl + 1}';
          writeCell(cols.idl, targetRow, realIdl);
        }
        tmpToReal[item.idl.trim()] = realIdl;
      }
      final existingOld = cols.oldNumber != -1 ? _cellStr(rowBuf, cols.oldNumber) : '';
      if (actualId.isNotEmpty && IdUtils.normalizeRaw(actualId) != IdUtils.normalizeRaw(existingOld)) {
        writeCell(cols.actualNumber, targetRow, actualId);
      }

      if (item.pdfName.trim().isNotEmpty) {
        writeCell(cols.drawingName, targetRow, item.pdfName.trim());
      }

      String effectiveModel = item.lampModel.trim();
      if (effectiveModel.isEmpty) {
        final matchedPin = allPins.where((pin) => IdUtils.normalizeRaw(pin.rawId) == normBase).firstOrNull;
        effectiveModel = matchedPin?.detectedModel.trim() ?? '';
      }
      if (effectiveModel.isNotEmpty && cols.lampModel != -1) {
        writeCell(cols.lampModel, targetRow, effectiveModel);
      }

      final String rawComment = item.comment.trim();
      final bool clearRowKeepIdl = rawComment.contains('__CLEAR_ROW_KEEP_IDL__');
      final bool clearBat = clearRowKeepIdl || rawComment.contains('__CLEAR_BAT__');
      final bool clearMod = clearRowKeepIdl || rawComment.contains('__CLEAR_MOD__');
      final bool clearDel = clearRowKeepIdl || rawComment.contains('__CLEAR_DEL__');
      final String cleanComment = rawComment
          .replaceAll('__CLEAR_ROW_KEEP_IDL__', '')
          .replaceAll('__CLEAR_BAT__', '')
          .replaceAll('__CLEAR_MOD__', '')
          .replaceAll('__CLEAR_DEL__', '')
          .replaceAll(RegExp(r'\s*\|\s*\|'), ' | ')
          .trim();
      final bool isClearCoordOnly = cleanComment.startsWith('__CLEAR_COORD__:');
      final String removedCoordEntry = isClearCoordOnly
          ? cleanComment.substring('__CLEAR_COORD__:'.length).trim()
          : '';

      if (clearRowKeepIdl) {
        final clearCols = <int>[
          cols.drawingName,
          cols.oldNumber,
          cols.actualNumber,
          cols.lastModDate,
          cols.modulePower,
          cols.modulePhoto,
          cols.ostWymBat,
          cols.batCapacity,
          cols.batTech,
          ...cols.monthCols,
          cols.notes,
          cols.photoUrl,
          cols.lampModel,
          cols.deletedLamps,
          cols.author,
          cols.pdfCoords,
        ];
        for (final c in clearCols.toSet()) {
          if (c != -1 && c != cols.idl) {
            writeCell(c, targetRow, '');
          }
        }
      }

      final notesText = cleanComment.isNotEmpty
          ? cleanComment
          : (cols.notes != -1 ? _cellStr(rowBuf, cols.notes) : '');

      if (clearMod) {
        if (cols.lastModDate != -1) writeCell(cols.lastModDate, targetRow, '');
        if (cols.modulePower != -1) writeCell(cols.modulePower, targetRow, '');
            } else if (item.hasModule) {
        final modSpec = item.moduleSpec.trim().isNotEmpty ? item.moduleSpec.trim() : 'wymieniony';
        final existingModDate = cols.lastModDate != -1 ? _cellStr(rowBuf, cols.lastModDate) : '';
        final existingModSpec = cols.modulePower != -1 ? _cellStr(rowBuf, cols.modulePower) : '';
        final bool moduleModified = existingModDate.isEmpty ||
            localModulePhotoPath.isNotEmpty ||
            (modSpec.isNotEmpty && modSpec != existingModSpec);

        if (cols.modulePower != -1) {
          if (moduleModified) {
            writeCell(cols.lastModDate, targetRow, modTimestamp);
          }
          writeCell(cols.modulePower, targetRow, modSpec);
        } else if (moduleModified) {
          writeCell(cols.lastModDate, targetRow, modSpec);
        }

        if (cols.modulePhoto != -1 &&
            (uploadedModulePhotoUrl.isNotEmpty || localModulePhotoPath.isNotEmpty)) {
          if (uploadedModulePhotoUrl.isNotEmpty) {
            writeCell(cols.modulePhoto, targetRow, _formatHyperlinkFormula(uploadedModulePhotoUrl, modTimestamp));
          } else {
            final sheetModUrl = _extractUrlFromCell(_cellStr(rowBuf, cols.modulePhoto));
            final existingUrl = sheetModUrl.isNotEmpty
                ? sheetModUrl
                : _extractUrlFromCell(item.existingModulePhotoDriveUrl);
            if (existingUrl.isNotEmpty) {
              final existingLabel = _extractLabelFromCell(_cellStr(rowBuf, cols.modulePhoto));
              writeCell(
                cols.modulePhoto,
                targetRow,
                _formatHyperlinkFormula(existingUrl, existingLabel.isNotEmpty ? existingLabel : modTimestamp),
              );
            } else if (_cellStr(rowBuf, cols.modulePhoto).isEmpty) {
              writeCell(cols.modulePhoto, targetRow, modTimestamp);
            }
          }
        }
      }

      if (clearBat) {
        if (cols.ostWymBat != -1) writeCell(cols.ostWymBat, targetRow, '');
        if (cols.batCapacity != -1) writeCell(cols.batCapacity, targetRow, '');
        if (cols.batTech != -1) writeCell(cols.batTech, targetRow, '');
      } else if (item.hasBattery) {
        final normCap = _normalizeBatteryCapacityToMah(item.batteryCapacity);
        final cleanTech = AwexModelCatalog.resolveBatteryTech(
          notes: notesText,
          explicitTech: item.batteryTech,
        );
        final existingBatDate = cols.ostWymBat != -1 ? _cellStr(rowBuf, cols.ostWymBat) : '';
        final existingBatCap = cols.batCapacity != -1
            ? _normalizeBatteryCapacityToMah(_cellStr(rowBuf, cols.batCapacity))
            : '';
        final existingBatTech = cols.batTech != -1 ? _cellStr(rowBuf, cols.batTech) : '';
        final bool batteryModified = existingBatDate.isEmpty ||
            localPhotoPath.isNotEmpty ||
            (normCap.isNotEmpty && normCap != existingBatCap) ||
            (cleanTech.isNotEmpty && cleanTech != existingBatTech);

        if (cols.batCapacity != -1 || cols.batTech != -1) {
          if (batteryModified) {
            writeCell(cols.ostWymBat, targetRow, entryTimestamp);
          }
          if (normCap.isNotEmpty && cols.batCapacity != -1) {
            writeCell(cols.batCapacity, targetRow, normCap);
          }
          if (cleanTech.isNotEmpty && cols.batTech != -1) {
            writeCell(cols.batTech, targetRow, cleanTech);
          }
        } else {
          final batParts = <String>[];
          if (normCap.isNotEmpty) batParts.add(normCap);
          if (cleanTech.isNotEmpty) batParts.add(cleanTech);
          final batSpec = batParts.isNotEmpty ? batParts.join(' ') : 'wymieniona';
          if (batteryModified) {
            writeCell(cols.ostWymBat, targetRow, batSpec);
          }
        }
      }

      final bool hasLampPhoto = uploadedPhotoUrl.isNotEmpty || localPhotoPath.isNotEmpty;
      if (uploadedPhotoUrl.isNotEmpty) {
        writeCell(cols.photoUrl, targetRow, _formatHyperlinkFormula(uploadedPhotoUrl, entryTimestamp));
      } else {
        final rawExistingCell = _cellStr(rowBuf, cols.photoUrl);
        final sheetPhotoUrl = _extractUrlFromCell(rawExistingCell);
        final existingUrl = sheetPhotoUrl.isNotEmpty
            ? sheetPhotoUrl
            : _extractUrlFromCell(item.existingPhotoDriveUrl);
        if (existingUrl.isNotEmpty) {
          final existingLabel = _extractLabelFromCell(rawExistingCell);
          final preservedLabel = existingLabel.isNotEmpty
              ? existingLabel
              : (extractHumanDateTimeFromText(item.existingPhotoDriveUrl).isNotEmpty
                  ? extractHumanDateTimeFromText(item.existingPhotoDriveUrl)
                  : entryTimestamp);
          writeCell(cols.photoUrl, targetRow, _formatHyperlinkFormula(existingUrl, preservedLabel));
        } else if (hasLampPhoto && rawExistingCell.isEmpty) {
          writeCell(cols.photoUrl, targetRow, entryTimestamp);
        }
      }



      if (clearDel && cols.deletedLamps != -1) {
        writeCell(cols.deletedLamps, targetRow, '');
      } else if (item.isDeleted) {
        final delTime = item.deletedAt.trim().isNotEmpty
            ? extractHumanDateTimeFromText(item.deletedAt)
            : entryTimestamp;
        writeCell(cols.deletedLamps, targetRow, delTime);
      }

      if (cleanComment.isNotEmpty && !isClearCoordOnly) {
        writeCell(cols.notes, targetRow, cleanComment);
      }

      final currentPrefsAuthor = prefs.getString('author_name')?.trim() ?? '';
      final effectiveAuthor = isCustomAuthor
          ? (currentPrefsAuthor.isNotEmpty ? currentPrefsAuthor : item.author.trim())
          : (currentPrefsAuthor.isNotEmpty
              ? currentPrefsAuthor
              : (item.author.trim().isNotEmpty ? item.author.trim() : fallbackEmail));
      if (effectiveAuthor.isNotEmpty && !isClearCoordOnly) {
        writeCell(cols.author, targetRow, effectiveAuthor);
      }

      if (isClearCoordOnly && cols.pdfCoords != -1) {
        final existingCoords = _cellStr(rowBuf, cols.pdfCoords);
        final nextCoords = removeCoordEntry(
          existingCoords,
          removedCoordEntry,
          item.pdfName,
          item.pinX ?? 0.0,
          item.pinY ?? 0.0,
        );
        writeCell(cols.pdfCoords, targetRow, nextCoords);
        final existingLocal = await LocalDb.instance.getStatusByIdl(tmpToReal[item.idl.trim()] ?? item.idl);
        if (existingLocal != null) {
          final remainingPts = parseAllPdfCoords(nextCoords);
          final firstPt = remainingPts.isNotEmpty ? remainingPts.first : null;
          await LocalDb.instance.upsertStatus(
            LampStatus(
              idl: existingLocal.idl,
              baseId: existingLocal.baseId,
              actualId: existingLocal.actualId,
              lampModel: existingLocal.lampModel,
              hasBattery: existingLocal.hasBattery,
              batteryCapacity: existingLocal.batteryCapacity,
              batteryTech: existingLocal.batteryTech,
              hasModule: existingLocal.hasModule,
              moduleSpec: existingLocal.moduleSpec,
              isDeleted: existingLocal.isDeleted,
              deletedAt: existingLocal.deletedAt,
              comment: existingLocal.comment,
              author: existingLocal.author,
              photoLocalPath: existingLocal.photoLocalPath,
              photoDriveUrl: existingLocal.photoDriveUrl,
              modulePhotoLocalPath: existingLocal.modulePhotoLocalPath,
              modulePhotoDriveUrl: existingLocal.modulePhotoDriveUrl,
              updatedAt: existingLocal.updatedAt,
              isOutOfBase: existingLocal.isOutOfBase,
              hasRelocatedCoords: remainingPts.isNotEmpty,
              coordsRaw: nextCoords,
              pdfName: firstPt != null ? item.pdfName : existingLocal.pdfName,
              pageIndex: firstPt?.pageIndex ?? existingLocal.pageIndex,
              pinX: firstPt?.x,
              pinY: firstPt?.y,
            ),
          );
        }
      } else {
        final bool shouldSaveCoords = item.hasRelocatedCoords || item.isOutOfBase || item.addNewExcelRow;
        if (shouldSaveCoords && cols.pdfCoords != -1) {
          final double? cxVal = item.pinX;
          final double? cyVal = item.pinY;
          final String trimmedEntry = item.coordsEntry.trim();
          final String? entry = trimmedEntry.isNotEmpty
              ? trimmedEntry
              : ((cxVal != null && cyVal != null)
                  ? formatShortCoordEntry(item.pdfName, cxVal, cyVal)
                  : null);
          if (entry != null && entry.isNotEmpty) {
            final existingCoords = _cellStr(rowBuf, cols.pdfCoords);
            final finalCoords = item.appendCoords
                ? mergeCoordEntries(existingCoords, entry)
                : entry;
            writeCell(cols.pdfCoords, targetRow, finalCoords);
          }
        }
      }

      if (itemConflict) conflicts.add(checkIdl);
      if (known != null) signatures[checkIdl] = baseRow.join('\u0001');
      if (qId != null && !defer && !itemConflict) {
        processedQueueIds.add(qId);
      }
      syncedCount++;
    }

    final attemptTs = DateTime.now().toIso8601String();
    bool batchOk = true;
    String batchError = '';
    int verifiedRanges = 0;

    if (batchUpdates.isNotEmpty) {
      try {
        await sheetsApi.spreadsheets.values.batchUpdate(
          sheets.BatchUpdateValuesRequest(
            valueInputOption: 'USER_ENTERED',
            data: batchUpdates,
          ),
          spreadsheetId,
        );
        final ranges = batchUpdates
            .map((u) => u.range ?? '')
            .where((r) => r.isNotEmpty)
            .toSet()
            .take(40)
            .toList();
        if (ranges.isNotEmpty) {
          final readBack = await sheetsApi.spreadsheets.values.batchGet(
            spreadsheetId,
            ranges: ranges,
          );
          final valueRanges = readBack.valueRanges ?? const [];
          for (final vr in valueRanges) {
            final vals = vr.values;
            if (vals != null && vals.isNotEmpty) {
              verifiedRanges++;
            }
          }
        }
      } catch (e) {
        batchOk = false;
        batchError = e.toString();
      }
    }

    if (!batchOk) {
      for (final qId in processedQueueIds) {
        await LocalDb.instance.recordQueueAttemptError(qId, batchError, attemptTs);
      }
      final activeName = prefs.getString('base_excel_name') ?? 'Google Sheets';
      throw Exception(
        'Błąd zapisu/weryfikacji w arkuszu "$activeName" ($sheetTitle): $batchError',
      );
    }

    if (keptRemote.isNotEmpty) {
      await prefs.setStringList('merge_info', keptRemote.toList());
    }
    await prefs.setString('row_signatures', jsonEncode(signatures));
    await prefs.setStringList('row_conflicts', conflicts.toList());

    for (final e in tmpToReal.entries) {
      await LocalDb.instance.remapIdl(e.key, e.value);
    }

    for (final qId in processedQueueIds) {
      await LocalDb.instance.markQueueItemVerified(qId, attemptTs);
      for (final oldId in supersededByQueueId[qId] ?? const <int>[]) {
        await LocalDb.instance.markQueueItemVerified(oldId, attemptTs);
      }
    }

    final activeName = prefs.getString('base_excel_name') ?? 'Google Sheets';
    final verifyNote = batchUpdates.isEmpty
        ? ''
        : ' (zweryfikowano odczytem $verifiedRanges/${batchUpdates.length} zakresów)';
    return 'Zsynchronizowano $syncedCount zmian bezpośrednio z arkuszem "$activeName" ($sheetTitle)$verifyNote.';
  }
  
  Future<String> pushOcrCoordinatesToSheet(Map<String, List<LampPin>> pinsByPdf) async {
  final prefs = await SharedPreferences.getInstance();
  final spreadsheetId = prefs.getString('base_excel_id')?.trim() ?? '';
  if (spreadsheetId.isEmpty) {
    throw Exception('Wybierz arkusz Google Sheets w Ustawieniach.');
  }

  final Map<String, List<String>> ocrCoordsByNormId = {};
  for (final entry in pinsByPdf.entries) {
    for (final pin in entry.value) {
      final norm = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
      if (norm.isEmpty) continue;
      final shortCoord = formatShortCoordEntry(pin.pdfName, pin.centerX, pin.centerY);
      final list = ocrCoordsByNormId.putIfAbsent(norm, () => <String>[]);
      if (!list.contains(shortCoord)) {
        list.add(shortCoord);
      }
    }
  }

  if (ocrCoordsByNormId.isEmpty) {
    return 'Brak współrzędnych OCR do wysłania.';
  }

  final sheetsApi = await _getSheetsApi();
  final sheetTitle = await _resolveFirstSheetTitle(sheetsApi, spreadsheetId);
  final rows = await _fetchSheetGrid(sheetsApi, spreadsheetId, sheetTitle, valueRenderOption: 'FORMULA');
  if (rows.isEmpty) return 'Arkusz Google Sheets jest pusty.';

  final cols = _SheetColumns.resolve(rows.first);
  if (cols.pdfCoords == -1) {
    throw Exception('W arkuszu brakuje kolumny „Współrzędne PDF”.');
  }

  final List<sheets.ValueRange> updates = [];
  int updatedCount = 0;
  int skippedManualCount = 0;

  // Liczymy ile wierszy w arkuszu przypada na dany znormalizowany numer ID
  final Map<String, int> remainingSheetRowsByNormId = {};
  for (int r = 1; r < rows.length; r++) {
    final row = rows[r];
    final oldVal = cols.oldNumber != -1 ? _cellStr(row, cols.oldNumber) : '';
    final actVal = cols.actualNumber != -1 ? _cellStr(row, cols.actualNumber) : '';
    final normAct = _isValidNewActualId(actVal) ? IdUtils.normalizeRaw(actVal).toLowerCase() : '';
    final normOld = oldVal.isNotEmpty ? IdUtils.normalizeRaw(oldVal).toLowerCase() : '';
    final key = normOld.isNotEmpty ? normOld : normAct;
    if (key.isNotEmpty) {
      remainingSheetRowsByNormId[key] = (remainingSheetRowsByNormId[key] ?? 0) + 1;
    }
  }

  for (int r = 1; r < rows.length; r++) {
    final row = rows[r];
    final oldVal = cols.oldNumber != -1 ? _cellStr(row, cols.oldNumber) : '';
    final actVal = cols.actualNumber != -1 ? _cellStr(row, cols.actualNumber) : '';

    final normAct = _isValidNewActualId(actVal) ? IdUtils.normalizeRaw(actVal).toLowerCase() : '';
    final normOld = oldVal.isNotEmpty ? IdUtils.normalizeRaw(oldVal).toLowerCase() : '';
    final idKey = normOld.isNotEmpty ? normOld : normAct;
    final int remRows = idKey.isNotEmpty ? (remainingSheetRowsByNormId[idKey] ?? 1) : 1;
    if (idKey.isNotEmpty && remRows > 0) {
      remainingSheetRowsByNormId[idKey] = remRows - 1;
    }

    final matchedCoords = (normOld.isNotEmpty ? ocrCoordsByNormId[normOld] : null) ??
        (normAct.isNotEmpty ? ocrCoordsByNormId[normAct] : null);
    if (matchedCoords == null || matchedCoords.isEmpty) continue;

    final String chosenCoordStr;
    if (remRows <= 1 && matchedCoords.length > 1) {
      // 1 wiersz w arkuszu, ale wiele punktow na planach (duplikat rzutu, np. klatka K-1) -> spinamy srednikiem
      final uniqueOrdered = <String>[];
      for (final c in matchedCoords) {
        if (!uniqueOrdered.contains(c)) uniqueOrdered.add(c);
      }
      chosenCoordStr = uniqueOrdered.join(';');
      matchedCoords.clear();
    } else {
      final rowPlanRaw = cols.drawingName != -1 ? _cellStr(row, cols.drawingName) : '';
      final rowPlanPrefix = rowPlanRaw.isNotEmpty
          ? IdUtils.extractPlanPrefix(rowPlanRaw).toUpperCase()
          : '';
      final matchingForPlan = rowPlanPrefix.isNotEmpty
          ? matchedCoords.where((c) => c.toUpperCase().startsWith('$rowPlanPrefix:')).toList()
          : matchedCoords;
      final single = matchingForPlan.isNotEmpty
          ? matchingForPlan.removeAt(0)
          : matchedCoords.removeAt(0);
      matchedCoords.remove(single);
      chosenCoordStr = single;
    }

    final existingCell = _cellStr(row, cols.pdfCoords);
    final bool isSafeToOverwrite =
        existingCell.isEmpty || existingCell.toUpperCase().startsWith('OCR:');
    if (!isSafeToOverwrite) {
      skippedManualCount++;
      continue;
    }

    final newCellValue = 'OCR:$chosenCoordStr';
    if (existingCell != newCellValue) {
      _queueCellUpdate(updates, sheetTitle, cols.pdfCoords, r, newCellValue);
      updatedCount++;
    }
  }

  if (updates.isNotEmpty) {
    await sheetsApi.spreadsheets.values.batchUpdate(
      sheets.BatchUpdateValuesRequest(
        valueInputOption: 'USER_ENTERED',
        data: updates,
      ),
      spreadsheetId,
    );
  }

  return 'Wysłano współrzędne OCR: dla $updatedCount opraw do arkusza (pominięto ręczne wpisy: $skippedManualCount).';
}

  static Future<String> uploadDiagnosticLogToDrive(File logFile) async {
    if (!logFile.existsSync()) throw Exception('Brak pliku logu.');
    final prefs = await SharedPreferences.getInstance();
    final folderId = (prefs.getString('drive_folder_id') ?? '').trim();
    if (folderId.isEmpty) throw Exception('Brak folderu roboczego Drive.');
    final driveApi = await GoogleSyncService.instance._getDriveApi();
    try {
      const fileName = 'audyt_diagnostyka.log';
      final existing = await driveApi.files.list(q: "name = '$fileName' and '$folderId' in parents and trashed = false", spaces: 'drive', $fields: 'files(id, name)');
      final bytes = await logFile.readAsBytes();
      final media = drive.Media(Stream.value(bytes), bytes.length, contentType: 'text/plain; charset=utf-8');
      if (existing.files != null && existing.files!.isNotEmpty && existing.files!.first.id != null) {
        await driveApi.files.update(drive.File()..name = fileName, existing.files!.first.id!, uploadMedia: media);
      } else {
        await driveApi.files.create(drive.File()..name = fileName..parents = [folderId], uploadMedia: media);
      }
      return 'Wysłano audyt_diagnostyka.log (${bytes.length} B) na Dysk Google.';
    } finally {}
  }
}
