import 'dart:math';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import '../models/lamp_record.dart';

typedef LampStatusMap = Map<String, LampStatus>;

class LocalDb {
  static final LocalDb instance = LocalDb._init();
  static Database? _database;

  LocalDb._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDB('lampy_audyt_v4.db');
    return _database!;
  }

  Future<Database> _initDB(String filePath) async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, filePath);
    return await openDatabase(
      path,
      version: 1,
      onCreate: _createDB,
    );
  }

  Future _createDB(Database db, int version) async {
    await db.execute('''
      CREATE TABLE lamp_pins (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        pdf_name TEXT NOT NULL,
        page_index INTEGER NOT NULL,
        raw_id TEXT NOT NULL,
        current_id TEXT,
        x0 REAL NOT NULL,
        y0 REAL NOT NULL,
        x1 REAL NOT NULL,
        y1 REAL NOT NULL,
        page_width REAL NOT NULL,
        page_height REAL NOT NULL,
        is_manual_pin INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE lamp_statuses (
        base_id TEXT PRIMARY KEY,
        actual_id TEXT,
        has_battery INTEGER NOT NULL DEFAULT 0,
        battery_capacity TEXT,
        battery_tech TEXT,
        has_module INTEGER NOT NULL DEFAULT 0,
        module_spec TEXT,
        is_deleted INTEGER NOT NULL DEFAULT 0,
        deleted_at TEXT,
        comment TEXT,
        author TEXT,
        photo_local_path TEXT,
        photo_drive_url TEXT,
        updated_at TEXT,
        is_out_of_base INTEGER NOT NULL DEFAULT 0,
        has_relocated_coords INTEGER NOT NULL DEFAULT 0,
        coords_raw TEXT,
        pdf_name TEXT,
        page_index INTEGER NOT NULL DEFAULT 0,
        pin_x REAL,
        pin_y REAL
      )
    ''');

    await db.execute('''
      CREATE TABLE sync_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        base_id TEXT NOT NULL,
        actual_id TEXT,
        has_battery INTEGER NOT NULL DEFAULT 0,
        battery_capacity TEXT,
        battery_tech TEXT,
        has_module INTEGER NOT NULL DEFAULT 0,
        module_spec TEXT,
        is_deleted INTEGER NOT NULL DEFAULT 0,
        deleted_at TEXT,
        comment TEXT,
        author TEXT,
        photo_local_path TEXT,
        photo_file_name TEXT,
        photo_taken_at TEXT,
        is_out_of_base INTEGER NOT NULL DEFAULT 0,
        has_relocated_coords INTEGER NOT NULL DEFAULT 0,
        coords_entry TEXT,
        append_coords INTEGER NOT NULL DEFAULT 0,
        add_new_excel_row INTEGER NOT NULL DEFAULT 0,
        pdf_name TEXT,
        page_index INTEGER NOT NULL DEFAULT 0,
        pin_x REAL,
        pin_y REAL,
        created_at TEXT NOT NULL,
        synced INTEGER NOT NULL DEFAULT 0
      )
    ''');
  }

  // --- PINS ---
  Future<void> replacePinsForPdf(String pdfName, List<LampPin> pins) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('lamp_pins', where: 'pdf_name = ? AND is_manual_pin = 0', whereArgs: [pdfName]);
      for (final pin in pins) {
        await txn.insert('lamp_pins', pin.toMap());
      }
    });
  }

  Future<void> insertOrUpdateManualPin(LampPin pin) async {
    final db = await database;
    final existing = await db.query(
      'lamp_pins',
      where: 'pdf_name = ? AND page_index = ? AND is_manual_pin = 1 AND (LOWER(raw_id) = ? OR LOWER(current_id) = ?)',
      whereArgs: [pin.pdfName, pin.pageIndex, pin.rawId.toLowerCase(), pin.rawId.toLowerCase()],
    );
    if (existing.isEmpty) {
      await db.insert('lamp_pins', pin.toMap());
    } else {
      final firstId = existing.first['id'] as int;
      await db.update(
        'lamp_pins',
        pin.copyWith(id: firstId, isManualPin: true).toMap(),
        where: 'id = ?',
        whereArgs: [firstId],
      );
    }
  }

  Future<void> deleteManualPin(String rawId, String pdfName, int pageIndex) async {
    final db = await database;
    await db.delete(
      'lamp_pins',
      where: 'LOWER(raw_id) = ? AND pdf_name = ? AND page_index = ? AND is_manual_pin = 1',
      whereArgs: [rawId.toLowerCase(), pdfName, pageIndex],
    );
  }

  Future<void> updatePinCurrentId(String rawId, String newCurrentId) async {
    final db = await database;
    await db.update(
      'lamp_pins',
      {'current_id': newCurrentId},
      where: 'LOWER(raw_id) = ?',
      whereArgs: [rawId.toLowerCase()],
    );
  }

  Future<void> updateSpecificPinCurrentId(int pinId, String newCurrentId) async {
    final db = await database;
    await db.update(
      'lamp_pins',
      {'current_id': newCurrentId},
      where: 'id = ?',
      whereArgs: [pinId],
    );
  }

  Future<List<LampPin>> getPinsForPage(String pdfName, int pageIndex) async {
    final db = await database;
    final rows = await db.query(
      'lamp_pins',
      where: 'pdf_name = ? AND page_index = ?',
      whereArgs: [pdfName, pageIndex],
    );
    return rows.map((r) => LampPin.fromMap(r)).toList();
  }

  Future<List<LampPin>> getAllPins() async {
    final db = await database;
    final rows = await db.query('lamp_pins');
    return rows.map((r) => LampPin.fromMap(r)).toList();
  }

  Future<List<LampPin>> findAllPinsByAnyId(String idQuery) async {
    final db = await database;
    final q = idQuery.trim().toLowerCase();
    if (q.isEmpty) return const [];

    final rowsActual = await db.query(
      'lamp_pins',
      where: 'LOWER(current_id) = ?',
      whereArgs: [q],
    );
    final rowsRaw = await db.query(
      'lamp_pins',
      where: 'LOWER(raw_id) = ?',
      whereArgs: [q],
    );

    final Map<String, LampPin> uniqueByKey = {};
    for (final r in [...rowsActual, ...rowsRaw]) {
      final pin = LampPin.fromMap(r);
      final key = pin.id != null
          ? 'id:${pin.id}'
          : '${pin.pdfName.toLowerCase()}|${pin.pageIndex}\vert{}${pin.rawId.toLowerCase()}|${pin.x0.toStringAsFixed(1)}\vert{}${pin.y0.toStringAsFixed(1)}';
      uniqueByKey.putIfAbsent(key, () => pin);
    }
    return uniqueByKey.values.toList();
  }

  Future<LampPin?> findPinByAnyId(
    String idQuery, {
    String? preferredPdf,
    int? preferredPage,
    double? px,
    double? py,
  }) async {
    final db = await database;
    final q = idQuery.trim().toLowerCase();
    final statuses = await getAllStatusesMap();

    final rowsActual = await db.query(
      'lamp_pins',
      where: 'LOWER(current_id) = ?',
      whereArgs: [q],
    );
    final rowsRaw = await db.query(
      'lamp_pins',
      where: 'LOWER(raw_id) = ?',
      whereArgs: [q],
    );

    final candidates = <LampPin>[
      ...rowsActual.map((r) => LampPin.fromMap(r)),
      ...rowsRaw.map((r) => LampPin.fromMap(r)),
    ];
    if (candidates.isEmpty) return null;

    LampPin? best;
    double bestScore = double.infinity;

    for (final c in candidates) {
      final st = statuses[c.rawId.toLowerCase()];
      final bool isDel = st?.isDeleted ?? false;
      double score = isDel ? 100000.0 : 0.0;

      if (preferredPdf != null && preferredPdf.isNotEmpty) {
        score += (c.pdfName.toLowerCase() == preferredPdf.toLowerCase()) ? 0.0 : 5000.0;
        if (preferredPage != null && c.pageIndex != preferredPage) {
          score += 1000.0;
        }
      }
      if (px != null && py != null) {
        score += sqrt(pow(c.centerX - px, 2) + pow(c.centerY - py, 2));
      }
      if (score < bestScore) {
        bestScore = score;
        best = c;
      }
    }

    return best;
  }

  // --- STATUSES ---
  Future<void> upsertStatus(LampStatus status) async {
    final db = await database;
    await db.insert(
      'lamp_statuses',
      status.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<LampStatusMap> getAllStatusesMap() async {
    final db = await database;
    final rows = await db.query('lamp_statuses');
    final LampStatusMap map = {};
    for (final r in rows) {
      final s = LampStatus.fromMap(r);
      map[s.baseId.toLowerCase()] = s;
      if (!s.isDeleted &&
          s.actualId.trim().isNotEmpty &&
          s.actualId.trim().toLowerCase() != 'brak') {
        map.putIfAbsent(s.actualId.trim().toLowerCase(), () => s);
      }
    }
    return map;
  }

  // --- SYNC QUEUE ---
  Future<int> enqueueAction(SyncQueueItem item) async {
    final db = await database;
    return await db.insert('sync_queue', item.toMap());
  }

  Future<List<SyncQueueItem>> getPendingQueue() async {
    final db = await database;
    final rows = await db.query('sync_queue', where: 'synced = 0', orderBy: 'id ASC');
    return rows.map((r) => SyncQueueItem.fromMap(r)).toList();
  }

  Future<int> getPendingCount() async {
    final db = await database;
    final res = await db.rawQuery('SELECT COUNT(*) as cnt FROM sync_queue WHERE synced = 0');
    return (res.first['cnt'] as int?) ?? 0;
  }

  Future<void> markQueueItemSynced(int id) async {
    final db = await database;
    await db.update('sync_queue', {'synced': 1}, where: 'id = ?', whereArgs: [id]);
  }
}
```[cite: 4, 9]

---

### 2. `google_sync_service.dart`

```dart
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
  final List<int> monthCols; // IX 2026, X 2026, XI 2026, XII 26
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
      ostWymBat: _findColumn(sheet, ['ost.wym.bat', 'ost. wym. bat', 'ost.wym.bat.']),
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

  final CellStyle _plainTextStyle = CellStyle(
    fontColorHex: ExcelColor.black,
    underline: Underline.None,
  );

  final CellStyle _linkTextStyle = CellStyle(
    fontColorHex: ExcelColor.blue,
    underline: Underline.Single,
  );

  void _setPlainTextCell(Sheet sheet, int colIdx, int rowIdx, String text) {
    if (colIdx < 0) return;
    final cell = sheet.cell(CellIndex.indexByColumnRow(columnIndex: colIdx, rowIndex: rowIdx));
    cell.value = TextCellValue(text);
    try {
      cell.cellStyle = _plainTextStyle;
    } catch (_) {}
  }

  void _setPhotoHyperlinkCell(Sheet sheet, int colIdx, int rowIdx, String url, String label) {
    if (colIdx < 0) return;
    final cell = sheet.cell(CellIndex.indexByColumnRow(columnIndex: colIdx, rowIndex: rowIdx));
    final safeUrl = url.trim().replaceAll('"', '%22');
    final safeLabel = label.trim().replaceAll('"', "'");
    // OpenXML wymaga angielskiego separatora argumentów (przecinek),
    // Excel w wersji PL automatycznie wyświetla go jako średnik na pasku formuły.
    cell.value = FormulaCellValue('=HYPERLINK("$safeUrl","$safeLabel")');
    try {
      cell.cellStyle = _linkTextStyle;
    } catch (_) {}
  }

  void _applyPhotoColumnEntry({
    required Sheet sheet,
    required _SheetColumns cols,
    required int rowIdx,
    required String uploadedPhotoUrl,
    required String timestampLabel,
  }) {
    if (cols.photoUrl < 0) return;
    final cleanTs = timestampLabel.trim().isNotEmpty
        ? timestampLabel.trim()
        : DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now());

    if (uploadedPhotoUrl.trim().isNotEmpty) {
      _setPhotoHyperlinkCell(sheet, cols.photoUrl, rowIdx, uploadedPhotoUrl.trim(), cleanTs);
      return;
    }

    final existingRaw = _cellStr(sheet.row(rowIdx), cols.photoUrl);
    final existingUrl = _extractUrlFromCell(existingRaw);
    if (existingUrl.isNotEmpty) {
      _setPhotoHyperlinkCell(sheet, cols.photoUrl, rowIdx, existingUrl, cleanTs);
    } else {
      _setPlainTextCell(sheet, cols.photoUrl, rowIdx, cleanTs);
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
      final updatedBytes = excel.encode();
      if (updatedBytes != null) {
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

    for (int r = 1; r < sheet.maxRows; r++) {
      final row = sheet.row(r);
      final oldRaw = cols.oldNumber != -1 ? _cellStr(row, cols.oldNumber) : '';
      final actRaw = cols.actualNumber != -1 ? _cellStr(row, cols.actualNumber) : '';
      final drawingName = cols.drawingName != -1 ? _cellStr(row, cols.drawingName) : '';

      final isNewOutOfBase = oldRaw.toLowerCase().contains('brak-nowa') || oldRaw.isEmpty;
      final primaryRaw = !isNewOutOfBase ? oldRaw : actRaw;
      if (primaryRaw.isEmpty || primaryRaw.toLowerCase() == 'brak') continue;

      final extractedBase = _resolveLampToken(primaryRaw, lampMask);
      if (extractedBase == null || extractedBase.isEmpty) continue;

      final extractedActual = _isValidNewActualId(actRaw)
          ? (_resolveLampToken(actRaw, lampMask) ?? '')
          : '';

      final modVal = cols.lastModDate != -1 ? _cellStr(row, cols.lastModDate) : '';
      final ostBatVal = cols.ostWymBat != -1 ? _cellStr(row, cols.ostWymBat) : '';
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
      final bool hasBatEntry = ostBatVal.isNotEmpty || anyMonthVal.isNotEmpty;
      final rawEffectiveBat = ostBatVal.isNotEmpty
          ? ostBatVal
          : (anyMonthVal.isNotEmpty ? anyMonthVal : batCommVal);
      final effectiveBatCap = _normalizeBatteryCapacityToMah(rawEffectiveBat);
      final parsedCoordsList = parseAllPdfCoords(coordsRaw);
      final firstCoord = parsedCoordsList.isNotEmpty ? parsedCoordsList.first : null;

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
        hasBattery: hasBatEntry,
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

      String uploadedPhotoUrl = '';
      if (localPhotoPath.isNotEmpty && File(localPhotoPath).existsSync()) {
        final photoFile = File(localPhotoPath);
        final ts = DateFormat('yyyy-MM-dd_HHmmss').format(DateTime.now());
        final idForName = (actualId.isNotEmpty ? actualId : baseId).replaceAll(':', '-');
        final drivePhotoName = item.photoFileName.trim().isNotEmpty
            ? item.photoFileName.trim()
            : '${ts}_$idForName${p.extension(localPhotoPath)}';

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
          uploadedPhotoUrl = 'https://drive.google.com/file/d/$fileId/view?usp=sharing';
        } else {
          uploadedPhotoUrl = createdPhoto.webViewLink ?? '';
        }
      }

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
        _setPlainTextCell(sheet, cols.lastModDate, targetRow, modSpec);
        expectedTokens.add(modSpec);
      }

      if (item.hasBattery) {
        final normCap = _normalizeBatteryCapacityToMah(item.batteryCapacity);
        final batParts = <String>[];
        if (normCap.isNotEmpty) batParts.add(normCap);
        if (item.batteryTech.trim().isNotEmpty) batParts.add(item.batteryTech.trim());
        final batSpec = batParts.isNotEmpty ? batParts.join(' ') : 'wymieniona';
        _setPlainTextCell(sheet, cols.ostWymBat, targetRow, batSpec);
        expectedTokens.add(batSpec);
      }

      _applyPhotoColumnEntry(
        sheet: sheet,
        cols: cols,
        rowIdx: targetRow,
        uploadedPhotoUrl: uploadedPhotoUrl,
        timestampLabel: entryTimestamp,
      );
      expectedTokens.add(entryTimestamp);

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

    final updatedBytes = excel.encode();
    if (updatedBytes == null) {
      throw Exception('Nie udało się zakodować pliku XLSX przed wysłaniem.');
    }

    await _uploadAndVerifyExcel(api, targetFileId, updatedBytes, expectedTokens);

    for (final qId in processedQueueIds) {
      await LocalDb.instance.markQueueItemSynced(qId);
    }

    final activeName = prefs.getString('daily_excel_file_name') ?? '';
    return 'Zsynchronizowano i zweryfikowano $syncedCount zmian w pliku ${activeName.isNotEmpty ? activeName : "Excel"} na Dysku Google.';
  }
}
```[cite: 5, 8]

---

### 3. `map_home_screen.dart`

```dart
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  Map<String, LampStatus> _pinStatusCache = {};
  int _pendingSyncCount = 0;
  bool _isSyncing = false;

  bool _deleteMode = false;
  bool _diagEnabled = false;
  String _lampMask = IdUtils.defaultLampMask;
  final TextEditingController _searchCtrl = TextEditingController();

  int? _lastHighlightedPinId;
  String? _lastHighlightedId;
  List<LampPin> _conflictPins = const [];
  String? _conflictQueryId;
  LampPin? _pendingVerifyPin;
  String? _pendingVerifyScannedId;
  String? _diagInfo;

  String? _pendingRelocateBaseId;
  String? _pendingNewLampIdToPlace;

  List<LampPin> _dupQueue = [];
  int _dupIndex = 0;
  final List<LampPin> _dupGoodPins = [];
  final List<LampPin> _dupBadPins = [];
  bool _dupSummaryOpen = false;
  bool _awaitingNewLocForRejectedDup = false;
  String? _dupOriginalBaseId;
  String? _dupNewActualId;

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
    if ((z - _currentZoom).abs() > 0.35 && mounted) {
      setState(() => _currentZoom = z);
    }
  }

  @override
  void dispose() {
    _pdfController.removeListener(_onPdfCameraChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  String _pinKey(LampPin pin) {
    return '${pin.id ?? -1}|${pin.rawId.toLowerCase()}|${pin.centerX.toStringAsFixed(1)}|${pin.centerY.toStringAsFixed(1)}';
  }

  Map<String, LampStatus> _buildPinStatusCache(List<LampPin> pins, List<LampStatus> allStatuses) {
    final Map<String, LampStatus> cache = {};
    if (pins.isEmpty || allStatuses.isEmpty) return cache;

    final Map<String, List<LampStatus>> byNormId = {};
    for (final st in allStatuses) {
      final b = IdUtils.normalizeRaw(st.baseId).toLowerCase();
      if (b.isNotEmpty) {
        byNormId.putIfAbsent(b, () => []).add(st);
      }
      if (st.actualId.trim().isNotEmpty && st.actualId.trim().toLowerCase() != 'brak') {
        final a = IdUtils.normalizeRaw(st.actualId).toLowerCase();
        if (a.isNotEmpty && a != b) {
          byNormId.putIfAbsent(a, () => []).add(st);
        }
      }
    }

    for (final pin in pins) {
      final normRaw = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
      final normCur = IdUtils.normalizeRaw(pin.currentId).toLowerCase();

      final List<LampStatus> candidates = [
        ...?byNormId[normRaw],
        if (normCur.isNotEmpty && normCur != normRaw) ...?byNormId[normCur],
      ];
      if (candidates.isEmpty) continue;

      if (candidates.length == 1) {
        cache[_pinKey(pin)] = candidates.first;
        continue;
      }

      LampStatus? best;
      double bestScore = double.infinity;
      for (final st in candidates) {
        double score = 0.0;
        if (st.pdfName.isNotEmpty) {
          score += (st.pdfName.toLowerCase() == pin.pdfName.toLowerCase()) ? 0.0 : 5000.0;
        }
        final pts = GoogleSyncService.parseAllPdfCoords(st.coordsRaw);
        if (pts.isNotEmpty) {
          double minPtDist = double.infinity;
          for (final pt in pts) {
            final d = sqrt(pow(pt.x - pin.centerX, 2) + pow(pt.y - pin.centerY, 2));
            if (d < minPtDist) minPtDist = d;
          }
          score += minPtDist;
        } else if (st.pinX != null && st.pinY != null) {
          score += sqrt(pow(st.pinX! - pin.centerX, 2) + pow(st.pinY! - pin.centerY, 2));
        } else {
          score += 500.0;
        }
        if (score < bestScore) {
          bestScore = score;
          best = st;
        }
      }
      if (best != null) {
        cache[_pinKey(pin)] = best;
      }
    }

    return cache;
  }

  LampStatus? _resolveStatusForPin(LampPin pin) {
    final cached = _pinStatusCache[_pinKey(pin)];
    if (cached != null) return cached;
    return _statuses[pin.rawId.toLowerCase()] ??
        (pin.currentId.isNotEmpty ? _statuses[pin.currentId.toLowerCase()] : null);
  }

  String _buildDiagText(LampPin pin) {
    final page = _pdfController.isReady
        ? _pdfController.pages.where((pg) => pg.pageNumber == pin.pageIndex + 1).firstOrNull
        : null;
    final pdfW = page?.width;
    final pdfH = page?.height;
    final cx = pin.centerX;
    final cy = pin.centerY;
    final ratioW = (pdfW != null && pin.pageWidth > 0) ? (pdfW / pin.pageWidth) : null;
    final ratioH = (pdfH != null && pin.pageHeight > 0) ? (pdfH / pin.pageHeight) : null;

    return 'AP=${pin.rawId}${pin.currentId.isNotEmpty ? " -> ${pin.currentId}" : ""} (man=${pin.isManualPin}) | '
        'środek=(${cx.toStringAsFixed(1)}, ${cy.toStringAsFixed(1)}) | '
        'box=(${pin.x0.toStringAsFixed(1)}, ${pin.y0.toStringAsFixed(1)}, ${pin.x1.toStringAsFixed(1)}, ${pin.y1.toStringAsFixed(1)}) | '
        'db=${pin.pageWidth.toStringAsFixed(0)}x${pin.pageHeight.toStringAsFixed(0)} | '
        'pdf=${pdfW?.toStringAsFixed(0) ?? "?"}x${pdfH?.toStringAsFixed(0) ?? "?"} | '
        'skala=${ratioW?.toStringAsFixed(3) ?? "?"}x${ratioH?.toStringAsFixed(3) ?? "?"}';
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

  double _pinBoxWidth(LampPin pin) => max((pin.x1 - pin.x0).abs(), 1.0);
  double _pinBoxHeight(LampPin pin) => max((pin.y1 - pin.y0).abs(), 1.0);
  double _pinBoxArea(LampPin pin) => _pinBoxWidth(pin) * _pinBoxHeight(pin);

  bool _isClearlyOversizedNoisePin(LampPin pin, double medianArea, double medianH) {
    if (pin.isManualPin) return false;
    final w = _pinBoxWidth(pin);
    final h = _pinBoxHeight(pin);
    final area = _pinBoxArea(pin);
    if (w > 150.0 || h > 36.0) return true;
    if (medianH > 0 && h > medianH * 2.2) return true;
    if (medianArea > 0 && area > medianArea * 5.0) return true;
    return false;
  }

  bool _shouldKeepCandidatePin(LampPin candidate, LampPin existing) {
    final candArea = _pinBoxArea(candidate);
    final existArea = _pinBoxArea(existing);
    final bool candOversized = candArea > existArea * 2.2;
    final bool existOversized = existArea > candArea * 2.2;

    if (candOversized && !existOversized) return false;
    if (existOversized && !candOversized) return true;
    if (candidate.isManualPin && !existing.isManualPin) return true;
    if (!candidate.isManualPin && existing.isManualPin) return false;
    return candArea < existArea;
  }

  List<LampPin> _deduplicatePins(List<LampPin> rawPins) {
    if (rawPins.isEmpty) return const [];

    final autoPins = rawPins.where((p) => !p.isManualPin).toList();
    final areas = autoPins.where((p) => _pinBoxArea(p) > 0).map(_pinBoxArea).toList()..sort();
    final heights = autoPins.where((p) => _pinBoxHeight(p) > 0).map(_pinBoxHeight).toList()..sort();

    final double medianArea = areas.isEmpty ? 0.0 : areas[areas.length ~/ 2];
    final double medianH = heights.isEmpty ? 0.0 : heights[heights.length ~/ 2];

    final filtered =
        rawPins.where((p) => !_isClearlyOversizedNoisePin(p, medianArea, medianH)).toList();
    final List<LampPin> result = [];

    for (final pin in filtered) {
      final normId = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
      int? matchedIdx;

      for (int i = 0; i < result.length; i++) {
        final existing = result[i];
        final existingNorm = IdUtils.normalizeRaw(existing.rawId).toLowerCase();
        final dist = sqrt(
          pow(pin.centerX - existing.centerX, 2) + pow(pin.centerY - existing.centerY, 2),
        );

        final bool sameId = normId.isNotEmpty && normId == existingNorm;
        if (sameId && dist < 45.0) {
          matchedIdx = i;
          break;
        }
        if (dist < 10.0 && (sameId || normId.isEmpty || existingNorm.isEmpty)) {
          matchedIdx = i;
          break;
        }
      }

      if (matchedIdx == null) {
        result.add(pin);
      } else {
        final existing = result[matchedIdx];
        if (_shouldKeepCandidatePin(pin, existing)) {
          result[matchedIdx] = pin;
        }
      }
    }

    return result;
  }

  Future<String?> _findExistingPdfFile(String pdfName) async {
    final cleanName = p.basename(pdfName.trim());
    if (cleanName.isEmpty) return null;
    final appDir = await getApplicationDocumentsDirectory();

    final primary = File(p.join(appDir.path, 'rzuty_pdf', cleanName));
    if (primary.existsSync()) return primary.path;

    final legacyPdfs = File(p.join(appDir.path, 'pdfs', cleanName));
    if (legacyPdfs.existsSync()) {
      final targetDir = Directory(p.join(appDir.path, 'rzuty_pdf'));
      if (!targetDir.existsSync()) {
        targetDir.createSync(recursive: true);
      }
      final migrated = await legacyPdfs.copy(p.join(targetDir.path, cleanName));
      return migrated.path;
    }

    final rootFile = File(p.join(appDir.path, cleanName));
    if (rootFile.existsSync()) return rootFile.path;

    return null;
  }

  Future<void> _reloadAll() async {
    final prefs = await SharedPreferences.getInstance();
    final diagPref = prefs.getBool('diag_coords_enabled') ?? false;
    final maskPref = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
    final appDir = await getApplicationDocumentsDirectory();
    final combinedSet = <String>{};

    for (final n in prefs.getStringList('loaded_pdfs') ?? const <String>[]) {
      final clean = p.basename(n.trim());
      if (clean.isNotEmpty) combinedSet.add(clean);
    }

    final allPins = await LocalDb.instance.getAllPins();
    for (final pin in allPins) {
      final clean = p.basename(pin.pdfName.trim());
      if (clean.isNotEmpty) combinedSet.add(clean);
    }

    for (final folder in ['rzuty_pdf', 'pdfs']) {
      final dir = Directory(p.join(appDir.path, folder));
      if (dir.existsSync()) {
        for (final entity in dir.listSync()) {
          if (entity is File && entity.path.toLowerCase().endsWith('.pdf')) {
            combinedSet.add(p.basename(entity.path));
          }
        }
      }
    }

    final pdfs = combinedSet.toList()..sort();
    await prefs.setStringList('loaded_pdfs', pdfs);

    final statusesMap = await LocalDb.instance.getAllStatusesMap();
    final uniqueStatuses = <String, LampStatus>{};
    for (final s in statusesMap.values) {
      uniqueStatuses[s.baseId.toLowerCase()] = s;
    }
    final pending = await LocalDb.instance.getPendingCount();

    final selectedPdfNext = pdfs.isEmpty
        ? ''
        : (_selectedPdf.isEmpty || !pdfs.contains(_selectedPdf) ? pdfs.first : _selectedPdf);

    List<LampPin> pagePinsNext = [];
    String? resolvedPathNext;
    if (selectedPdfNext.isNotEmpty) {
      final rawPins = await LocalDb.instance.getPinsForPage(selectedPdfNext, _selectedPage);
      pagePinsNext = _deduplicatePins(rawPins);
      resolvedPathNext = await _findExistingPdfFile(selectedPdfNext);
    }

    final pinCacheNext = _buildPinStatusCache(pagePinsNext, uniqueStatuses.values.toList());

    if (!mounted) return;
    setState(() {
      _diagEnabled = diagPref;
      _lampMask = maskPref;
      if (!_diagEnabled) _diagInfo = null;
      _pdfNames = pdfs;
      _selectedPdf = selectedPdfNext;
      _selectedPdfFilePath = resolvedPathNext;
      _pagePins = pagePinsNext;
      _statuses = statusesMap;
      _pinStatusCache = pinCacheNext;
      _pendingSyncCount = pending;
    });
  }

  Future<void> _loadPdfPageData(String pdfName, int pageIndex) async {
    final rawPins = await LocalDb.instance.getPinsForPage(pdfName, pageIndex);
    final pins = _deduplicatePins(rawPins);
    final resolvedPath = await _findExistingPdfFile(pdfName);
    final allStatuses = _statuses.values.toList();
    final pinCache = _buildPinStatusCache(pins, allStatuses);

    if (!mounted) return;
    setState(() {
      _pagePins = pins;
      _selectedPdfFilePath = resolvedPath;
      _pinStatusCache = pinCache;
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

  void _zoomToPins(List<LampPin> pins) {
    if (pins.isEmpty) return;
    if (pins.length == 1) {
      _zoomToPin(pins.first);
      return;
    }
    if (!_pdfController.isReady) return;
    final first = pins.first;
    final page = _pdfController.pages.where((pg) => pg.pageNumber == first.pageIndex + 1).firstOrNull;
    if (page == null) {
      _zoomToPin(first);
      return;
    }

    double minX = min(first.x0, first.x1);
    double maxX = max(first.x0, first.x1);
    double minY = min(first.y0, first.y1);
    double maxY = max(first.y0, first.y1);
    for (final p in pins.skip(1)) {
      minX = min(minX, min(p.x0, p.x1));
      maxX = max(maxX, max(p.x0, p.x1));
      minY = min(minY, min(p.y0, p.y1));
      maxY = max(maxY, max(p.y0, p.y1));
    }

    const double margin = 90.0;
    final rect = Rect.fromLTRB(
      (minX - margin).clamp(0.0, page.width),
      (minY - margin).clamp(0.0, page.height),
      (maxX + margin).clamp(0.0, page.width),
      (maxY + margin).clamp(0.0, page.height),
    );
    _pdfController.goTo(_pdfController.calcMatrixForRect(rect));
  }

  String _formatPolishLampCount(int count) {
    if (count == 1) return '1 oprawę';
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod10 >= 2 && mod10 <= 4 && !(mod100 >= 12 && mod100 <= 14)) {
      return '$count oprawy';
    }
    return '$count opraw';
  }

  Future<void> _locateIdOnMap(String rawQuery, {bool openSheetAfter = false}) async {
    final clean = rawQuery.trim();
    if (clean.isEmpty) return;

    final formattedId = IdUtils.formatMacId(clean, mask: _lampMask);
    final allMatches = await LocalDb.instance.findAllPinsByAnyId(formattedId);

    if (!openSheetAfter && allMatches.length > 1) {
      final first = allMatches.first;
      if (_selectedPdf != first.pdfName || _selectedPage != first.pageIndex) {
        setState(() {
          _selectedPdf = first.pdfName;
          _selectedPage = first.pageIndex;
        });
        await _loadPdfPageData(first.pdfName, first.pageIndex);
      }
      setState(() {
        _conflictPins = allMatches;
        _conflictQueryId = formattedId;
        _lastHighlightedPinId = first.id;
        _lastHighlightedId = first.rawId;
        _pendingVerifyPin = null;
        _pendingVerifyScannedId = formattedId;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _zoomToPins(allMatches);
      });
      return;
    }

    LampPin? foundPin = await LocalDb.instance.findPinByAnyId(
      formattedId,
      preferredPdf: _selectedPdf,
      preferredPage: _selectedPage,
    );

    if (foundPin == null) {
      final qLower = IdUtils.normalizeRaw(clean).toLowerCase();
      for (final pin in _pagePins) {
        final st = _resolveStatusForPin(pin);
        final rNorm = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
        final cNorm = IdUtils.normalizeRaw(pin.currentId).toLowerCase();
        final sNorm = IdUtils.normalizeRaw(st?.actualId ?? '').toLowerCase();
        if (rNorm.contains(qLower) || cNorm.contains(qLower) || sNorm.contains(qLower)) {
          foundPin = pin;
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
        _conflictPins = const [];
        _conflictQueryId = null;
        _lastHighlightedPinId = foundPin!.id;
        _lastHighlightedId = foundPin.rawId;
        _pendingVerifyPin = openSheetAfter ? null : foundPin;
        _pendingVerifyScannedId = formattedId;
        _diagInfo = _diagEnabled ? _buildDiagText(foundPin) : null;
      });

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _diagEnabled) {
          setState(() => _diagInfo = _buildDiagText(foundPin!));
        }
        _zoomToPin(foundPin!);
      });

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
    final double pad = (16.0 / safeZoom).clamp(4.0, 24.0);
    final double maxRadius = (26.0 / safeZoom).clamp(8.0, 34.0);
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

      final dx = pin.centerX - tapX;
      final dy = pin.centerY - tapY;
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

  void _startDuplicateVerification(List<LampPin> pins, {String? newActualId}) {
    if (pins.isEmpty) return;
    setState(() {
      _dupQueue = List<LampPin>.from(pins);
      _dupIndex = 0;
      _dupGoodPins.clear();
      _dupBadPins.clear();
      _dupSummaryOpen = false;
      _awaitingNewLocForRejectedDup = false;
      _dupOriginalBaseId = pins.first.rawId;
      _dupNewActualId = newActualId;
      _lastHighlightedPinId = pins.first.id;
      _lastHighlightedId = pins.first.rawId;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _zoomToPin(pins.first));
  }

  void _cancelDuplicateVerification() {
    setState(() {
      _dupQueue = [];
      _dupIndex = 0;
      _dupGoodPins.clear();
      _dupBadPins.clear();
      _dupSummaryOpen = false;
      _awaitingNewLocForRejectedDup = false;
      _dupOriginalBaseId = null;
      _dupNewActualId = null;
    });
  }

  void _recordDupDecision({required bool isGood}) {
    if (_dupIndex >= _dupQueue.length) return;
    final current = _dupQueue[_dupIndex];
    setState(() {
      if (isGood) {
        _dupGoodPins.add(current);
      } else {
        _dupBadPins.add(current);
      }
      if (_dupIndex + 1 < _dupQueue.length) {
        _dupIndex++;
        final nextPin = _dupQueue[_dupIndex];
        _lastHighlightedPinId = nextPin.id;
        _lastHighlightedId = nextPin.rawId;
        WidgetsBinding.instance.addPostFrameCallback((_) => _zoomToPin(nextPin));
      } else {
        _dupSummaryOpen = true;
      }
    });
  }

  Future<void> _confirmDuplicateVerification() async {
    if (_dupGoodPins.isEmpty) {
      setState(() {
        _dupSummaryOpen = false;
        _awaitingNewLocForRejectedDup = true;
      });
      return;
    }

    final prefs = await SharedPreferences.getInstance();
    final author = prefs.getString('author_name') ?? '';
    final now = DateTime.now();
    final stamp = DateFormat('yyyy-MM-dd HH:mm').format(now);
    final baseId = IdUtils.formatMacId(
      _dupOriginalBaseId ?? _dupGoodPins.first.rawId,
      mask: _lampMask,
    );

    for (int i = 0; i < _dupGoodPins.length; i++) {
      final gp = _dupGoodPins[i];
      final existing = _resolveStatusForPin(gp);
      final entry = GoogleSyncService.formatShortCoordEntry(gp.pdfName, gp.centerX, gp.centerY);
      final mergedCoords = GoogleSyncService.mergeCoordEntries(existing?.coordsRaw ?? '', entry);

      final st = LampStatus(
        baseId: baseId,
        actualId: existing?.actualId ?? '',
        hasBattery: existing?.hasBattery ?? false,
        batteryCapacity: existing?.batteryCapacity ?? '',
        batteryTech: existing?.batteryTech ?? '',
        hasModule: existing?.hasModule ?? false,
        moduleSpec: existing?.moduleSpec ?? '',
        isDeleted: existing?.isDeleted ?? false,
        deletedAt: existing?.deletedAt ?? '',
        comment: existing?.comment ?? '',
        author: author,
        photoLocalPath: existing?.photoLocalPath ?? '',
        photoDriveUrl: existing?.photoDriveUrl ?? '',
        isOutOfBase: existing?.isOutOfBase ?? false,
        hasRelocatedCoords: true,
        coordsRaw: mergedCoords,
        pdfName: gp.pdfName,
        pageIndex: gp.pageIndex,
        pinX: gp.centerX,
        pinY: gp.centerY,
        updatedAt: stamp,
      );
      await LocalDb.instance.upsertStatus(st);

      await LocalDb.instance.enqueueAction(
        SyncQueueItem(
          baseId: baseId,
          actualId: st.actualId,
          hasBattery: st.hasBattery,
          batteryCapacity: st.batteryCapacity,
          batteryTech: st.batteryTech,
          hasModule: st.hasModule,
          moduleSpec: st.moduleSpec,
          isDeleted: st.isDeleted,
          deletedAt: st.deletedAt,
          comment: st.comment,
          author: author,
          photoLocalPath: '',
          photoFileName: '',
          photoTakenAt: stamp,
          isOutOfBase: st.isOutOfBase,
          hasRelocatedCoords: true,
          coordsEntry: entry,
          appendCoords: i > 0,
          addNewExcelRow: false,
          pdfName: gp.pdfName,
          pageIndex: gp.pageIndex,
          pinX: gp.centerX,
          pinY: gp.centerY,
          createdAt: now.toIso8601String(),
          synced: 0,
        ),
      );
    }

    _cancelDuplicateVerification();
    await _reloadAll();
    GoogleSyncService.instance.flushOfflineQueue().then((_) => _reloadAll()).catchError((_) {});
  }

  Future<void> _markPinDeletedWithTrace(LampPin pin) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Skreślić lampę z planu?'),
        content: Text(
          'Oprawa ${pin.displayId} zostanie przekreślona na czerwono na planie, '
          'a jej data usunięcia trafi do arkusza.',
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
    final existing = _resolveStatusForPin(pin);
    const bool isRelocated = true;
    final entry = GoogleSyncService.formatShortCoordEntry(pin.pdfName, pin.centerX, pin.centerY);

    final status = LampStatus(
      baseId: IdUtils.formatMacId(pin.rawId, mask: _lampMask),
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
      hasRelocatedCoords: isRelocated,
      coordsRaw: GoogleSyncService.mergeCoordEntries(existing?.coordsRaw ?? '', entry),
      pdfName: pin.pdfName,
      pageIndex: pin.pageIndex,
      pinX: pin.centerX,
      pinY: pin.centerY,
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
        hasRelocatedCoords: isRelocated,
        coordsEntry: entry,
        appendCoords: false,
        addNewExcelRow: false,
        pdfName: pin.pdfName,
        pageIndex: pin.pageIndex,
        pinX: pin.centerX,
        pinY: pin.centerY,
        createdAt: now.toIso8601String(),
        synced: 0,
      ),
    );

    setState(() {
      _deleteMode = false;
      _lastHighlightedPinId = pin.id;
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
          content: Text('Czy usunąć z rysunku ręcznie dodaną oprawę ${hitPin.displayId}?'),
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
        if (_lastHighlightedPinId == hitPin.id) {
          _lastHighlightedPinId = null;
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

    if (_dupQueue.isNotEmpty && !_dupSummaryOpen && !_awaitingNewLocForRejectedDup) {
      final activeDup = _dupQueue[_dupIndex];
      final choice = await showModalBottomSheet<String>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(
                  'Duplikat ${_dupIndex + 1}/${_dupQueue.length}: ${activeDup.rawId}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text('Rysunek: ${activeDup.pdfName}'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.check_circle, color: Colors.green),
                title: const Text('Dobra lokalizacja'),
                subtitle: const Text('Zapisuje koordynaty tego wystąpienia'),
                onTap: () => Navigator.of(ctx).pop('good'),
              ),
              ListTile(
                leading: const Icon(Icons.help_outline, color: Colors.orange),
                title: const Text('Błędna lokalizacja'),
                subtitle: const Text('Nie zapisuje koordynatów ani nie skreśla'),
                onTap: () => Navigator.of(ctx).pop('bad'),
              ),
              ListTile(
                leading: const Icon(Icons.close),
                title: const Text('Anuluj weryfikację'),
                onTap: () => Navigator.of(ctx).pop('cancel'),
              ),
            ],
          ),
        ),
      );
      if (choice == 'good') {
        _recordDupDecision(isGood: true);
      } else if (choice == 'bad') {
        _recordDupDecision(isGood: false);
      } else if (choice == 'cancel') {
        _cancelDuplicateVerification();
      }
      return;
    }

    if (_awaitingNewLocForRejectedDup) {
      final existingUnderTap = _hitTestPin(tapX, tapY);
      if (existingUnderTap != null) {
        if (!mounted) return;
        final editExisting = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Wskazano istniejącą oprawę'),
            content: Text(
              'W tym miejscu znajduje się oprawa ${existingUnderTap.displayId}'
              '${_dupOriginalBaseId != null ? " (pierwotny numer $_dupOriginalBaseId występował jako dubel)" : ""}.\n\n'
              'Czy chcesz edytować wskazaną oprawę?',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Nie, wskażę inne miejsce')),
              ElevatedButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Tak, edytuj')),
            ],
          ),
        );
        if (editExisting == true) {
          final origBase = _dupOriginalBaseId;
          final newAct = _dupNewActualId;
          _cancelDuplicateVerification();
          await _openLampActionSheet(
            existingUnderTap,
            prefilledScannedId: newAct,
            initialComment: origBase != null
                ? 'Dubel pierwotnego numeru $origBase — potwierdzenie nowego numeru'
                : null,
            forceSaveCoords: true,
          );
        }
        return;
      }

      final newId = IdUtils.formatMacId(
        _dupNewActualId ?? _dupOriginalBaseId ?? '',
        mask: _lampMask,
      );
      final newPin = LampPin(
        pdfName: _selectedPdf,
        pageIndex: _selectedPage,
        rawId: _dupOriginalBaseId ?? newId,
        currentId: newId,
        x0: tapX - 10,
        y0: tapY - 3.5,
        x1: tapX + 10,
        y1: tapY + 3.5,
        pageWidth: page.width,
        pageHeight: page.height,
        isManualPin: true,
      );
      await LocalDb.instance.insertOrUpdateManualPin(newPin);
      final updatedPins =
          _deduplicatePins(await LocalDb.instance.getPinsForPage(_selectedPdf, _selectedPage));
      _cancelDuplicateVerification();
      if (!mounted) return;
      setState(() {
        _pagePins = updatedPins;
        _pinStatusCache = _buildPinStatusCache(updatedPins, _statuses.values.toList());
        _lastHighlightedId = newPin.rawId;
      });
      await _openLampActionSheet(
        newPin,
        prefilledScannedId: newId,
        forceSaveCoords: true,
        addNewExcelRowMode: true,
      );
      return;
    }

    if (_pendingNewLampIdToPlace != null) {
      final newId = IdUtils.formatMacId(_pendingNewLampIdToPlace!, mask: _lampMask);
      final existingUnderTap = _hitTestPin(tapX, tapY);
      if (existingUnderTap != null) {
        if (!mounted) return;
        final editExisting = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Wskazano istniejącą oprawę'),
            content: Text(
              'W tym miejscu znajduje się już oprawa ${existingUnderTap.displayId}. '
              'Czy chcesz edytować istniejącą oprawę?',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Nie, wskażę inne miejsce')),
              ElevatedButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Tak, edytuj')),
            ],
          ),
        );
        if (editExisting == true) {
          setState(() => _pendingNewLampIdToPlace = null);
          await _openLampActionSheet(
            existingUnderTap,
            prefilledScannedId: newId,
            forceSaveCoords: true,
          );
        }
        return;
      }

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
        _pinStatusCache = _buildPinStatusCache(updatedPins, _statuses.values.toList());
        _lastHighlightedId = newId;
        _diagInfo = _diagEnabled ? _buildDiagText(newPin) : null;
      });

      await _openLampActionSheet(newPin, prefilledScannedId: newId, forceSaveCoords: true);
      return;
    }

    if (_pendingRelocateBaseId != null) {
      final targetId = IdUtils.formatMacId(_pendingRelocateBaseId!, mask: _lampMask);
      final existingUnderTap = _hitTestPin(tapX, tapY);
      if (existingUnderTap != null) {
        if (!mounted) return;
        final editExisting = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Wskazano istniejącą oprawę'),
            content: Text(
              'W tym miejscu znajduje się już oprawa ${existingUnderTap.displayId}. '
              'Czy chcesz edytować istniejącą oprawę?',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Nie, wskażę inne miejsce')),
              ElevatedButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Tak, edytuj')),
            ],
          ),
        );
        if (editExisting == true) {
          setState(() => _pendingRelocateBaseId = null);
          await _openLampActionSheet(
            existingUnderTap,
            prefilledScannedId: targetId,
            forceSaveCoords: true,
          );
        }
        return;
      }

      final oldPin = await LocalDb.instance.findPinByAnyId(
        targetId,
        preferredPdf: _selectedPdf,
        preferredPage: _selectedPage,
      );
      final now = DateTime.now();
      final stamp = DateFormat('yyyy-MM-dd HH:mm').format(now);
      final prefs = await SharedPreferences.getInstance();
      final author = prefs.getString('author_name') ?? '';

      if (oldPin != null) {
        final existingOldSt = _resolveStatusForPin(oldPin);
        final oldStatus = LampStatus(
          baseId: IdUtils.formatMacId(oldPin.rawId, mask: _lampMask),
          actualId: existingOldSt?.actualId ?? '',
          hasBattery: false,
          batteryCapacity: '',
          batteryTech: '',
          hasModule: false,
          moduleSpec: '',
          isDeleted: true,
          deletedAt: stamp,
          comment: 'Przeniesiono do (${tapX.round()}, ${tapY.round()})',
          author: author,
          photoLocalPath: '',
          photoDriveUrl: '',
          isOutOfBase: oldPin.isManualPin,
          hasRelocatedCoords: false,
          coordsRaw: existingOldSt?.coordsRaw ?? '',
          pdfName: oldPin.pdfName,
          pageIndex: oldPin.pageIndex,
          pinX: oldPin.centerX,
          pinY: oldPin.centerY,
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
            comment: 'Przeniesiono do (${tapX.round()}, ${tapY.round()})',
            author: author,
            photoLocalPath: '',
            photoFileName: '',
            photoTakenAt: stamp,
            isOutOfBase: oldPin.isManualPin,
            hasRelocatedCoords: false,
            pdfName: oldPin.pdfName,
            pageIndex: oldPin.pageIndex,
            pinX: oldPin.centerX,
            pinY: oldPin.centerY,
            createdAt: now.toIso8601String(),
            synced: 0,
          ),
        );
      }

      final newId = oldPin != null ? IdUtils.formatMacId(oldPin.rawId, mask: _lampMask) : targetId;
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
        _pinStatusCache = _buildPinStatusCache(updatedPins, _statuses.values.toList());
        _lastHighlightedId = newPin.rawId;
        _diagInfo = _diagEnabled ? _buildDiagText(newPin) : null;
      });

      await _openLampActionSheet(
        newPin,
        prefilledScannedId: targetId,
        initialComment: 'Nowe miejsce po przeniesieniu (poprzednie skreślone)',
        forceSaveCoords: true,
      );
      return;
    }

    final closestPin = _hitTestPin(tapX, tapY);
    if (closestPin != null) {
      setState(() {
        _conflictPins = const [];
        _conflictQueryId = null;
        _lastHighlightedPinId = closestPin.id;
        _lastHighlightedId = closestPin.rawId;
        _pendingVerifyPin = null;
        _diagInfo = _diagEnabled ? _buildDiagText(closestPin) : null;
      });
      await _openLampActionSheet(closestPin);
    } else if (_diagEnabled) {
      setState(() {
        _diagInfo = 'Punkt mapy (${tapX.toStringAsFixed(1)}, ${tapY.toStringAsFixed(1)}) pt | '
            'strona ${page.width.toStringAsFixed(0)}x${page.height.toStringAsFixed(0)} pt';
      });
    }
  }

  Future<void> _openLampActionSheet(
    LampPin pin, {
    String? prefilledScannedId,
    String? initialComment,
    bool forceSaveCoords = false,
    bool appendCoordsMode = false,
    bool addNewExcelRowMode = false,
  }) async {
    LampPin activePin = pin;
    String? activeScannedId = prefilledScannedId;
    String? activeComment = initialComment;
    bool activeForceCoords = forceSaveCoords;
    bool activeAppendCoords = appendCoordsMode;
    bool activeAddNewRow = addNewExcelRowMode;

    while (mounted) {
      final existing = _resolveStatusForPin(activePin);

      final res = await showModalBottomSheet<LampActionSheetResult>(
        context: context,
        isScrollControlled: true,
        builder: (_) => LampActionSheet(
          pin: activePin,
          existingStatus: existing,
          prefilledScannedId: activeScannedId,
          initialComment: activeComment,
          pagePins: _pagePins,
          allStatuses: _statuses,
          forceSaveCoords: activeForceCoords,
          appendCoordsMode: activeAppendCoords,
          addNewExcelRowMode: activeAddNewRow,
        ),
      );

      if (res?.triggerScan == true) {
        final scanned = await Navigator.of(context).push<String>(
          MaterialPageRoute(builder: (_) => const ScannerScreen()),
        );
        if (!mounted) return;
        if (scanned != null && scanned.trim().isNotEmpty) {
          activeScannedId = scanned.trim();
        }
        continue;
      }

      if (res != null && res.showConflictingPinsOnMap.isNotEmpty) {
        final conflicts = List<LampPin>.from(res.showConflictingPinsOnMap);
        setState(() {
          _conflictPins = conflicts;
          _conflictQueryId = res.conflictQueryId;
          _lastHighlightedPinId = conflicts.first.id;
          _lastHighlightedId = conflicts.first.rawId;
        });
        Future.delayed(const Duration(milliseconds: 120), () {
          if (mounted) _zoomToPins(conflicts);
        });
        break;
      }

      if (res?.saved == true) {
        setState(() {
          _conflictPins = const [];
          _conflictQueryId = null;
          _lastHighlightedPinId = activePin.id;
          _lastHighlightedId = activePin.rawId;
        });
        await _reloadAll();
        if (res!.startDuplicateVerificationPins.isNotEmpty) {
          _startDuplicateVerification(
            res.startDuplicateVerificationPins,
            newActualId: res.duplicateNewActualId,
          );
        } else {
          GoogleSyncService.instance.flushOfflineQueue().then((_) => _reloadAll()).catchError((_) {});
        }
      }
      break;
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
    final activeDupPin =
        (_dupQueue.isNotEmpty && !_dupSummaryOpen && !_awaitingNewLocForRejectedDup)
            ? _dupQueue[_dupIndex]
            : null;

    final highlightedPin = activeDupPin ??
        _pendingVerifyPin ??
        _pagePins.where((p) {
          if (_lastHighlightedPinId != null && p.id == _lastHighlightedPinId) return true;
          return _lastHighlightedId != null &&
              p.rawId.toLowerCase() == _lastHighlightedId!.toLowerCase();
        }).firstOrNull;
    final highlightedStatus =
        highlightedPin != null ? _resolveStatusForPin(highlightedPin) : null;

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

          if (_conflictPins.isNotEmpty)
            Container(
              width: double.infinity,
              color: Colors.amber.shade900,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  const Icon(Icons.warning_amber_rounded, color: Colors.white),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Podświetlono ${_formatPolishLampCount(_conflictPins.length)} z numerem ${_conflictQueryId ?? ""} — dotknij wybraną na planie, aby edytować',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () => setState(() {
                      _conflictPins = const [];
                      _conflictQueryId = null;
                    }),
                  ),
                ],
              ),
            ),

          if (activeDupPin != null)
            Container(
              width: double.infinity,
              color: Colors.amber.shade900,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Duplikat ${_dupIndex + 1} z ${_dupQueue.length}: ${activeDupPin.rawId}',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(backgroundColor: Colors.green, foregroundColor: Colors.white),
                        icon: const Icon(Icons.check, size: 16),
                        label: const Text('Dobra lokalizacja', style: TextStyle(fontSize: 12)),
                        onPressed: () => _recordDupDecision(isGood: true),
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white70),
                        ),
                        icon: const Icon(Icons.close, size: 16),
                        label: const Text('Błędna lokalizacja', style: TextStyle(fontSize: 12)),
                        onPressed: () => _recordDupDecision(isGood: false),
                      ),
                      TextButton(
                        onPressed: _cancelDuplicateVerification,
                        child: const Text('Anuluj', style: TextStyle(color: Colors.white70, fontSize: 12)),
                      ),
                    ],
                  ),
                ],
              ),
            ),

          if (_dupSummaryOpen)
            Container(
              width: double.infinity,
              color: Colors.indigo.shade900,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Podsumowanie dubli (${_dupOriginalBaseId ?? ""}): '
                    'dobre=${_dupGoodPins.length}, błędne=${_dupBadPins.length}',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(backgroundColor: Colors.green, foregroundColor: Colors.white),
                        icon: const Icon(Icons.done_all, size: 16),
                        label: Text(
                          _dupGoodPins.isEmpty ? 'Wskaż nową lokalizację' : 'Zatwierdź',
                          style: const TextStyle(fontSize: 12),
                        ),
                        onPressed: _confirmDuplicateVerification,
                      ),
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white70),
                        ),
                        onPressed: () {
                          setState(() {
                            _dupSummaryOpen = false;
                            _dupIndex = 0;
                            _dupGoodPins.clear();
                            _dupBadPins.clear();
                          });
                        },
                        child: const Text('Wróć', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                ],
              ),
            ),

          if (_awaitingNewLocForRejectedDup)
            Container(
              width: double.infinity,
              color: Colors.deepPurple.shade800,
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  const Icon(Icons.add_location_alt, color: Colors.white),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Wszystkie duble odrzucone — wskaż nową lokalizację na planie dla ${_dupNewActualId ?? _dupOriginalBaseId ?? ""}',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: _cancelDuplicateVerification,
                  ),
                ],
              ),
            ),

          if (_diagEnabled && _diagInfo != null)
            Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: Colors.amber.shade100,
                border: Border.all(color: Colors.amber.shade700, width: 1.5),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Row(
                children: [
                  Icon(Icons.gps_fixed, size: 15, color: Colors.amber.shade900),
                  const SizedBox(width: 6),
                  Expanded(
                    child: SelectableText(
                      _diagInfo!,
                      style: const TextStyle(fontSize: 10.5, fontFamily: 'monospace', color: Colors.black87),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Kopiuj dane diagnostyczne',
                    icon: const Icon(Icons.copy, size: 15),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: _diagInfo!));
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Skopiowano dane współrzędnych')),
                      );
                    },
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Ukryj pasek diagnostyczny',
                    icon: const Icon(Icons.close, size: 15),
                    onPressed: () => setState(() => _diagInfo = null),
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

          if (_pendingVerifyPin != null && activeDupPin == null)
            Container(
              width: double.infinity,
              color: Colors.blue.shade900,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Oprawa: ${_pendingVerifyPin!.displayId}'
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
                              child: RepaintBoundary(
                                child: CustomPaint(
                                  painter: _PinsOverlayPainter(
                                    pins: _pagePins,
                                    pinStatusCache: _pinStatusCache,
                                    statuses: _statuses,
                                    scale: scale,
                                    zoom: _currentZoom,
                                    lastHighlightedPinId: highlightedPin?.id ?? _lastHighlightedPinId,
                                    lastHighlightedId: highlightedPin?.rawId ?? _lastHighlightedId,
                                    conflictPins: _conflictPins,
                                    dupQueue: _dupQueue,
                                    activeDupPinId: activeDupPin?.id,
                                    diagEnabled: _diagEnabled,
                                  ),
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
  final Map<String, LampStatus> pinStatusCache;
  final LampStatusMap statuses;
  final double scale;
  final double zoom;
  final int? lastHighlightedPinId;
  final String? lastHighlightedId;
  final List<LampPin> conflictPins;
  final List<LampPin> dupQueue;
  final int? activeDupPinId;
  final bool diagEnabled;

  final Paint highlightPaintCache = Paint()..style = PaintingStyle.stroke;
  final Paint highlightFillCache = Paint()..style = PaintingStyle.fill;

  _PinsOverlayPainter({
    required this.pins,
    required this.pinStatusCache,
    required this.statuses,
    required this.scale,
    required this.zoom,
    this.lastHighlightedPinId,
    this.lastHighlightedId,
    this.conflictPins = const [],
    this.dupQueue = const [],
    this.activeDupPinId,
    this.diagEnabled = false,
  });

  bool _isInDupQueue(LampPin pin) {
    if (dupQueue.isEmpty) return false;
    return dupQueue.any((d) {
      if (pin.id != null && d.id != null && pin.id == d.id) return true;
      return d.rawId.toLowerCase() == pin.rawId.toLowerCase() &&
          (d.centerX - pin.centerX).abs() < 2.0 &&
          (d.centerY - pin.centerY).abs() < 2.0;
    });
  }

  bool _isConflictPin(LampPin pin) {
    if (conflictPins.isEmpty) return false;
    return conflictPins.any((c) {
      if (pin.id != null && c.id != null && pin.id == c.id) return true;
      return c.rawId.toLowerCase() == pin.rawId.toLowerCase() &&
          (c.centerX - pin.centerX).abs() < 2.0 &&
          (c.centerY - pin.centerY).abs() < 2.0;
    });
  }

  void _drawHighlightHalo(Canvas canvas, Rect rect, double safeZoom, bool isActiveDup, bool isDupMember) {
    final double pad = (4.5 / safeZoom).clamp(2.0, 6.0);
    final haloRect = rect.inflate(pad);

    if (isActiveDup) {
      highlightFillCache.color = const Color(0xFFFF6D00).withOpacity(0.35);
      canvas.drawRect(haloRect, highlightFillCache);
      highlightPaintCache
        ..color = const Color(0xFFFF6D00)
        ..strokeWidth = (3.6 / safeZoom).clamp(1.6, 4.4);
      canvas.drawRect(haloRect, highlightPaintCache);
    } else if (isDupMember) {
      highlightFillCache.color = const Color(0xFFFFEE58).withOpacity(0.42);
      canvas.drawRect(haloRect, highlightFillCache);
      highlightPaintCache
        ..color = const Color(0xFFF57F17)
        ..strokeWidth = (3.0 / safeZoom).clamp(1.4, 3.8);
      canvas.drawRect(haloRect, highlightPaintCache);
    } else {
      highlightFillCache.color = const Color(0xFFFFEE58).withOpacity(0.48);
      canvas.drawRect(haloRect, highlightFillCache);
      highlightPaintCache
        ..color = const Color(0xFFF57F17)
        ..strokeWidth = (3.2 / safeZoom).clamp(1.5, 4.0);
      canvas.drawRect(haloRect, highlightPaintCache);
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final safeZoom = zoom.clamp(1.0, 24.0);
    final Paint strokePaint = Paint()..style = PaintingStyle.stroke;
    final Paint fillPaint = Paint()..style = PaintingStyle.fill;
    final Paint delStroke = Paint()..style = PaintingStyle.stroke;

    for (final pin in pins) {
      final key =
          '${pin.id ?? -1}|${pin.rawId.toLowerCase()}|${pin.centerX.toStringAsFixed(1)}|${pin.centerY.toStringAsFixed(1)}';
      final st = pinStatusCache[key] ??
          statuses[pin.rawId.toLowerCase()] ??
          (pin.currentId.isNotEmpty ? statuses[pin.currentId.toLowerCase()] : null);

      double left = (pin.x0 < pin.x1 ? pin.x0 : pin.x1) * scale;
      double right = (pin.x0 > pin.x1 ? pin.x0 : pin.x1) * scale;
      double top = (pin.y0 < pin.y1 ? pin.y0 : pin.y1) * scale;
      double bottom = (pin.y0 > pin.y1 ? pin.y0 : pin.y1) * scale;

      if (right <= left || bottom <= top) continue;

      final bool isDupMember = _isInDupQueue(pin);
      final bool isActiveDup = activeDupPinId != null && pin.id == activeDupPinId;
      final bool isConflictPin = _isConflictPin(pin);

      final bool isSelected = isConflictPin ||
          isDupMember ||
          (lastHighlightedPinId != null && pin.id == lastHighlightedPinId) ||
          (lastHighlightedPinId == null &&
              lastHighlightedId != null &&
              (pin.rawId.toLowerCase() == lastHighlightedId!.toLowerCase() ||
                  pin.currentId.toLowerCase() == lastHighlightedId!.toLowerCase()));

      final bool isDeleted = st?.isDeleted ?? false;
      final bool hasBattery = !isDeleted && (st?.hasBattery ?? false);
      final bool hasModule = !isDeleted && (st?.hasModule ?? false);
      final bool hasCommentOnly =
          !isDeleted && !hasBattery && !hasModule && st != null && st.comment.trim().isNotEmpty;

      if (isDeleted) {
        final rect = Rect.fromLTRB(left, top, right, bottom);
        delStroke
          ..color = const Color(0xFFD50000)
          ..strokeWidth = (2.0 / safeZoom).clamp(0.8, 2.8);
        canvas.drawRect(rect, delStroke);
        canvas.drawLine(rect.topLeft, rect.bottomRight, delStroke);
        canvas.drawLine(rect.bottomLeft, rect.topRight, delStroke);
        if (isSelected) {
          _drawHighlightHalo(canvas, rect, safeZoom, isActiveDup, isDupMember);
        }
        continue;
      }

      final double cx = (left + right) / 2.0;
      final double cy = (top + bottom) / 2.0;
      final double origW = right - left;
      final double origH = bottom - top;

      if (!hasBattery && !hasModule && !hasCommentOnly) {
        final double compactW = origW.clamp(12.0, 88.0);
        final double compactH = origH.clamp(5.0, 11.0);
        final rect = Rect.fromCenter(
          center: Offset(cx, cy - (1.2 * scale).clamp(0.5, 2.0)),
          width: compactW,
          height: compactH,
        );

        strokePaint
          ..color = isActiveDup
              ? const Color(0xFFFF6D00)
              : (isDupMember ? const Color(0xFFF9A825) : const Color(0xFF1565C0))
          ..strokeWidth = (1.8 / safeZoom).clamp(0
