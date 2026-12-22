import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:lampy_audyt/services/local_db.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
// ignore: implementation_imports
import 'package:sqflite_common/src/factory.dart';

/// Tworzy mały poprawny plik PNG/JPEG w katalogu tymczasowym (do testów aparatu i PhotoService).
File createTinyTestImage(Directory dir, String fileName, {int width = 64, int height = 48}) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(40, 120, 200));
  final file = File(p.join(dir.path, fileName));
  file.writeAsBytesSync(img.encodeJpg(image, quality: 85));
  return file;
}

// ---------------------------------------------------------------------------
// Mock: Google OAuth (google_sign_in)
// ---------------------------------------------------------------------------
class FakeGoogleSignInPlatform extends GoogleSignInPlatform {
  GoogleSignInUserData? user;
  String accessToken;
  int signInCalls = 0;
  int signInSilentlyCalls = 0;
  int disconnectCalls = 0;
  bool shouldReturnNullOnSignIn = false;

  FakeGoogleSignInPlatform({
    this.user,
    this.accessToken = 'fake-oauth-access-token',
  });

  @override
  Future<void> init({
    List<String> scopes = const <String>[],
    SignInOption signInOption = SignInOption.standard,
    String? hostedDomain,
    String? clientId,
  }) async {}

  @override
  Future<void> initWithParams(SignInInitParameters params) async {}

  @override
  Future<GoogleSignInUserData?> signInSilently() async {
    signInSilentlyCalls++;
    return user;
  }

  @override
  Future<GoogleSignInUserData?> signIn() async {
    signInCalls++;
    if (shouldReturnNullOnSignIn) return null;
    user ??= GoogleSignInUserData(
      email: 'audytor@example.com',
      id: 'user-123',
      displayName: 'Jan Audytor',
    );
    return user;
  }

  @override
  Future<GoogleSignInTokenData> getTokens({
    required String email,
    bool? shouldRecoverAuth,
  }) async {
    return GoogleSignInTokenData(
      accessToken: accessToken,
      idToken: 'fake-id-token',
    );
  }

  @override
  Future<void> signOut() async {
    user = null;
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    user = null;
  }

  @override
  Future<bool> isSignedIn() async => user != null;

  @override
  Future<void> clearAuthCache({required String token}) async {}

  @override
  Future<bool> requestScopes(List<String> scopes) async => true;

  @override
  Future<bool> canAccessScopes(List<String> scopes, {String? accessToken}) async => true;
}

// ---------------------------------------------------------------------------
// Mock: Aparat (image_picker)
// ---------------------------------------------------------------------------
class FakeImagePickerPlatform extends ImagePickerPlatform {
  XFile? nextImage;
  int calls = 0;
  ImageSource? lastSource;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    calls++;
    lastSource = source;
    return nextImage;
  }

  @override
  Future<XFile?> getImage({
    required ImageSource source,
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
  }) async {
    calls++;
    lastSource = source;
    return nextImage;
  }
}

// ---------------------------------------------------------------------------
// Mock: Katalogi systemowe (path_provider)
// ---------------------------------------------------------------------------
class FakePathProviderPlatform extends PathProviderPlatform {
  final String docsPath;
  final String tempPath;

  FakePathProviderPlatform({required this.docsPath, required this.tempPath});

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;

  @override
  Future<String?> getTemporaryPath() async => tempPath;

  @override
  Future<String?> getApplicationSupportPath() async => docsPath;

  @override
  Future<String?> getApplicationCachePath() async => tempPath;
}

// ---------------------------------------------------------------------------
// Mock: Google Sheets & Drive API przez HttpOverrides
// ---------------------------------------------------------------------------
class RecordedHttpRequest {
  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final String body;

  RecordedHttpRequest({
    required this.method,
    required this.uri,
    required this.headers,
    required this.body,
  });
}

class FakeGoogleBackend {
  String sheetTitle = 'Arkusz1';
  List<List<String>> sheetRows = [];
  List<Map<String, dynamic>> driveFolders = [];
  List<Map<String, dynamic>> driveFiles = [];
  int _nextDriveFileId = 1;
  bool failBatchUpdate = false;
  final List<RecordedHttpRequest> requests = [];
  final List<Map<String, dynamic>> capturedBatchUpdates = [];
  final List<String> capturedUploadedFileNames = [];

  void reset({
    String sheetTitle = 'Arkusz1',
    List<List<String>>? rows,
  }) {
    this.sheetTitle = sheetTitle;
    sheetRows = rows != null ? rows.map((r) => List<String>.from(r)).toList() : [];
    driveFolders = [];
    driveFiles = [];
    _nextDriveFileId = 1;
    failBatchUpdate = false;
    requests.clear();
    capturedBatchUpdates.clear();
    capturedUploadedFileNames.clear();
  }

  Map<String, dynamic> handleJsonRequest(RecordedHttpRequest req) {
    final host = req.uri.host;
    final path = req.uri.path;

    // --- Google Sheets API v4 ---
    if (host.contains('sheets.googleapis.com')) {
      // GET spreadsheets/{id} (metadata)
      if (req.method == 'GET' && RegExp(r'^/v4/spreadsheets/[^/]+$').hasMatch(path)) {
        return {
          'sheets': [
            {
              'properties': {'title': sheetTitle, 'index': 0}
            }
          ]
        };
      }

      // GET spreadsheets/{id}/values/{range}
      if (req.method == 'GET' && path.contains('/values/') && !path.endsWith('values:batchGet')) {
        return {
          'range': "'$sheetTitle'!A1:Z5000",
          'majorDimension': 'ROWS',
          'values': sheetRows,
        };
      }

      // POST spreadsheets/{id}/values:batchUpdate
      if (req.method == 'POST' && path.endsWith('/values:batchUpdate')) {
        if (failBatchUpdate) {
          throw const HttpException('Simulated Sheets 500 error');
        }
        final decoded = jsonDecode(req.body) as Map<String, dynamic>;
        final data = (decoded['data'] as List<dynamic>? ?? const []);
        for (final item in data) {
          if (item is Map<String, dynamic>) {
            capturedBatchUpdates.add(item);
            _applyRangeUpdate(item);
          }
        }
        return {
          'totalUpdatedCells': data.length,
          'totalUpdatedRows': data.length,
        };
      }

      // GET spreadsheets/{id}/values:batchGet
      if (req.method == 'GET' && path.endsWith('/values:batchGet')) {
        final ranges = req.uri.queryParametersAll['ranges'] ?? const <String>[];
        return {
          'valueRanges': [
            for (final r in ranges)
              {
                'range': r,
                'values': [
                  [_readRangeCell(r)]
                ]
              }
          ]
        };
      }
    }

    // --- Google Drive API v3 ---
    if (host.contains('www.googleapis.com')) {
      // GET /drive/v3/files (list)
      if (req.method == 'GET' && path.endsWith('/drive/v3/files')) {
        final q = req.uri.queryParameters['q'] ?? '';
        if (q.contains("application/vnd.google-apps.folder")) {
          final nameMatch = RegExp(r"name = '([^']+)'").firstMatch(q);
          final filtered = nameMatch != null
              ? driveFolders.where((f) => f['name'] == nameMatch.group(1)).toList()
              : driveFolders;
          return {'files': filtered};
        }
        return {'files': driveFiles};
      }

      // POST /drive/v3/files (create folder) or /upload/drive/v3/files (upload photo)
      if (req.method == 'POST' && (path.endsWith('/drive/v3/files'))) {
        final id = 'fake-drive-${_nextDriveFileId++}';
        final isUpload = path.contains('/upload/');
        String name = 'file-$id';
        String? mimeType;
        final nameMatch = RegExp(r'"name"\s*:\s*"([^"]+)"').firstMatch(req.body);
        if (nameMatch != null) name = nameMatch.group(1)!;
        final mimeMatch = RegExp(r'"mimeType"\s*:\s*"([^"]+)"').firstMatch(req.body);
        if (mimeMatch != null) mimeType = mimeMatch.group(1);

        final created = {
          'id': id,
          'name': name,
          if (mimeType != null) 'mimeType': mimeType,
          'webViewLink': 'https://drive.google.com/file/d/$id/view?usp=sharing',
        };
        if (mimeType == 'application/vnd.google-apps.folder') {
          driveFolders.add(created);
        } else {
          driveFiles.add(created);
          if (isUpload) capturedUploadedFileNames.add(name);
        }
        return created;
      }

      // POST /drive/v3/files/{id}/permissions
      if (req.method == 'POST' && path.contains('/permissions')) {
        return {'id': 'perm-1', 'type': 'anyone', 'role': 'reader'};
      }
    }

    return <String, dynamic>{};
  }

  void _applyRangeUpdate(Map<String, dynamic> item) {
    final range = (item['range'] as String?) ?? '';
    final values = (item['values'] as List<dynamic>?) ?? const [];
    final m = RegExp(r'!([A-Z]+)(\d+)$').firstMatch(range);
    if (m == null || values.isEmpty) return;
    final col = _colToIndex(m.group(1)!);
    final row = int.parse(m.group(2)!) - 1;
    final firstRow = values.first as List<dynamic>;
    final val = firstRow.isNotEmpty ? firstRow.first.toString() : '';
    while (sheetRows.length <= row) {
      sheetRows.add(<String>[]);
    }
    while (sheetRows[row].length <= col) {
      sheetRows[row].add('');
    }
    sheetRows[row][col] = val;
  }

  String _readRangeCell(String range) {
    final m = RegExp(r'!([A-Z]+)(\d+)$').firstMatch(range);
    if (m == null) return '';
    final col = _colToIndex(m.group(1)!);
    final row = int.parse(m.group(2)!) - 1;
    if (row < 0 || row >= sheetRows.length) return '';
    if (col < 0 || col >= sheetRows[row].length) return '';
    return sheetRows[row][col];
  }

  int _colToIndex(String col) {
    var idx = 0;
    for (final code in col.codeUnits) {
      idx = idx * 26 + (code - 64);
    }
    return idx - 1;
  }
}

class FakeGoogleHttpOverrides extends HttpOverrides {
  final FakeGoogleBackend backend;

  FakeGoogleHttpOverrides(this.backend);

  @override
  HttpClient createHttpClient(SecurityContext? context) => _FakeHttpClient(backend);
}

class _FakeHttpClient implements HttpClient {
  final FakeGoogleBackend backend;
  _FakeHttpClient(this.backend);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    return _FakeHttpClientRequest(method, url, backend);
  }

  @override
  Future<HttpClientRequest> open(String method, String host, int port, String path) async {
    return _FakeHttpClientRequest(method, Uri(scheme: 'https', host: host, port: port, path: path), backend);
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientRequest implements HttpClientRequest {
  @override
  final String method;
  @override
  final Uri uri;
  final FakeGoogleBackend backend;
  final _headers = _FakeHttpHeaders();
  final BytesBuilder _body = BytesBuilder();
  @override
  bool followRedirects = true;
  @override
  int maxRedirects = 5;
  @override
  int contentLength = -1;
  @override
  bool bufferOutput = true;
  @override
  bool persistentConnection = true;
  @override
  Encoding encoding = utf8;

  _FakeHttpClientRequest(this.method, this.uri, this.backend);

  @override
  HttpHeaders get headers => _headers;

  @override
  void add(List<int> data) => _body.add(data);

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      _body.add(chunk);
    }
  }

  @override
  void write(Object? object) {
    _body.add(encoding.encode(object?.toString() ?? ''));
  }

  @override
  Future<void> flush() async {}

  @override
  Future<HttpClientResponse> close() async {
    final rawBody = _body.toBytes();
    final bodyStr = utf8.decode(rawBody, allowMalformed: true);
    final recorded = RecordedHttpRequest(
      method: method,
      uri: uri,
      headers: _headers.toFlatMap(),
      body: bodyStr,
    );
    backend.requests.add(recorded);

    try {
      final json = backend.handleJsonRequest(recorded);
      final bytes = utf8.encode(jsonEncode(json));
      return _FakeHttpClientResponse(200, bytes);
    } catch (e) {
      final bytes = utf8.encode(jsonEncode({
        'error': {'code': 500, 'message': e.toString()}
      }));
      return _FakeHttpClientResponse(500, bytes);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, List<String>> _map = {};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _map[name.toLowerCase()] = [value.toString()];
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    _map.putIfAbsent(name.toLowerCase(), () => []).add(value.toString());
  }

  @override
  void removeAll(String name) => _map.remove(name.toLowerCase());

  @override
  String? value(String name) => _map[name.toLowerCase()]?.firstOrNull;

  @override
  void forEach(void Function(String name, List<String> values) action) {
    _map.forEach(action);
  }

  @override
  ContentType? contentType;

  Map<String, String> toFlatMap() => {
        for (final e in _map.entries) e.key: e.value.join(','),
      };

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHttpClientResponse extends Stream<List<int>> implements HttpClientResponse {
  @override
  final int statusCode;
  final List<int> _bytes;
  final _headers = _FakeHttpHeaders();

  _FakeHttpClientResponse(this.statusCode, this._bytes) {
    _headers.set('content-type', 'application/json; charset=utf-8');
  }

  @override
  int get contentLength => _bytes.length;

  @override
  HttpHeaders get headers => _headers;

  @override
  String get reasonPhrase => statusCode == 200 ? 'OK' : 'Error';

  @override
  bool get isRedirect => false;

  @override
  bool get persistentConnection => false;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  List<RedirectInfo> get redirects => const [];

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(_bytes).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// ---------------------------------------------------------------------------
// Mock: Lokalna baza danych (sqflite DatabaseFactory in-memory)
// ---------------------------------------------------------------------------
class FakeDatabaseFactory implements SqfliteDatabaseFactory {
  final String dbDir;
  final Map<String, FakeDatabase> dbs = {};

  FakeDatabaseFactory({required this.dbDir});

  @override
  Future<String> getDatabasesPath() async => dbDir;

  @override
  Future<void> setDatabasesPath(String path) async {}

  @override
  Future<bool> databaseExists(String path) async => dbs.containsKey(path);

  @override
  Future<void> deleteDatabase(String path) async => dbs.remove(path);

  @override
  Future<Database> openDatabase(String path, {OpenDatabaseOptions? options}) async {
    final existing = dbs[path];
    if (existing != null && existing.isOpen) {
      return existing;
    }
    final db = FakeDatabase(path: path);
    dbs[path] = db;
    if (options?.onCreate != null) {
      await options!.onCreate!(db, options.version ?? 1);
    }
    if (options?.onOpen != null) {
      await options!.onOpen!(db);
    }
    return db;
  }

  void resetAll() {
    for (final db in dbs.values) {
      db.resetTables();
    }
  }

  @override
  Future<Uint8List> readDatabaseBytes(String path) async => Uint8List(0);

  @override
  Future<void> writeDatabaseBytes(String path, Uint8List bytes) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeTable {
  final String name;
  final List<String> columns = [];
  String? primaryKey;
  bool autoIncrement = false;
  int nextAutoId = 1;
  final List<Map<String, Object?>> rows = [];
  String createSql = '';

  _FakeTable(this.name);
}

class FakeDatabase implements Database, Transaction {
  @override
  final String path;
  final Map<String, _FakeTable> _tables = {};
  bool _open = true;
  int _totalChanges = 0;

  FakeDatabase({required this.path});

  @override
  bool get isOpen => _open;

  @override
  Database get database => this;

  void resetTables() {
    for (final t in _tables.values) {
      t.rows.clear();
      t.nextAutoId = 1;
    }
    _totalChanges = 0;
  }

  @override
  Future<void> close() async {
    _open = false;
  }

  @override
  Future<T> transaction<T>(
    Future<T> Function(Transaction txn) action, {
    bool? exclusive,
  }) async {
    return await action(this);
  }

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) async {
    final trimmed = sql.trim();
    final upper = trimmed.toUpperCase();

    if (upper.startsWith('CREATE TABLE')) {
      final m = RegExp(r'CREATE\s+TABLE\s+(\w+)\s*\(([\s\S]*)\)', caseSensitive: false).firstMatch(trimmed);
      if (m != null) {
        final name = m.group(1)!;
        final body = m.group(2)!;
        final table = _FakeTable(name)..createSql = trimmed;
        for (final rawDef in body.split(',')) {
          final def = rawDef.trim();
          if (def.isEmpty) continue;
          final parts = def.split(RegExp(r'\s+'));
          final colName = parts.first;
          table.columns.add(colName);
          final defUpper = def.toUpperCase();
          if (defUpper.contains('PRIMARY KEY')) {
            table.primaryKey = colName;
            if (defUpper.contains('AUTOINCREMENT')) {
              table.autoIncrement = true;
            }
          }
        }
        _tables[name] = table;
      }
      return;
    }

    if (upper.startsWith('ALTER TABLE')) {
      final addCol = RegExp(r'ALTER\s+TABLE\s+(\w+)\s+ADD\s+COLUMN\s+(\w+)', caseSensitive: false).firstMatch(trimmed);
      if (addCol != null) {
        final table = _tables[addCol.group(1)!];
        final col = addCol.group(2)!;
        if (table != null && !table.columns.contains(col)) {
          table.columns.add(col);
          final defMatch = RegExp(r"DEFAULT\s+('[^']*'|\d+)", caseSensitive: false).firstMatch(trimmed);
          Object? defVal;
          if (defMatch != null) {
            final raw = defMatch.group(1)!;
            defVal = raw.startsWith("'") ? raw.substring(1, raw.length - 1) : int.tryParse(raw);
          }
          for (final row in table.rows) {
            row[col] = defVal;
          }
        }
        return;
      }
      final rename = RegExp(r'ALTER\s+TABLE\s+(\w+)\s+RENAME\s+TO\s+(\w+)', caseSensitive: false).firstMatch(trimmed);
      if (rename != null) {
        final oldName = rename.group(1)!;
        final newName = rename.group(2)!;
        final table = _tables.remove(oldName);
        if (table != null) {
          final renamed = _FakeTable(newName)
            ..columns.addAll(table.columns)
            ..primaryKey = table.primaryKey
            ..autoIncrement = table.autoIncrement
            ..nextAutoId = table.nextAutoId
            ..createSql = table.createSql.replaceFirst(oldName, newName)
            ..rows.addAll(table.rows);
          _tables[newName] = renamed;
        }
        return;
      }
      return;
    }

    if (upper.startsWith('DROP TABLE')) {
      final m = RegExp(r'DROP\s+TABLE\s+(?:IF\s+EXISTS\s+)?(\w+)', caseSensitive: false).firstMatch(trimmed);
      if (m != null) _tables.remove(m.group(1)!);
      return;
    }

    if (upper.startsWith('INSERT OR REPLACE INTO') && upper.contains('SELECT')) {
      final m = RegExp(
        r'INSERT\s+OR\s+REPLACE\s+INTO\s+(\w+)\s*\(([^)]+)\)\s*SELECT\s+([\s\S]+?)\s+FROM\s+(\w+)',
        caseSensitive: false,
      ).firstMatch(trimmed);
      if (m != null) {
        final dst = _tables[m.group(1)!];
        final src = _tables[m.group(4)!];
        final dstCols = m.group(2)!.split(',').map((s) => s.trim()).toList();
        if (dst != null && src != null) {
          for (final r in src.rows) {
            final copy = <String, Object?>{};
            for (final c in dstCols) {
              if (c == 'skey') {
                final idl = (r['idl']?.toString() ?? '').trim();
                final baseId = (r['base_id']?.toString() ?? '').trim();
                copy[c] = idl.isNotEmpty ? idl.toLowerCase() : 'id:${baseId.toLowerCase()}';
              } else {
                copy[c] = r[c];
              }
            }
            dst.rows.add(copy);
          }
        }
      }
      return;
    }

    if (upper.startsWith('CREATE INDEX')) return;
  }

  @override
  Future<List<Map<String, Object?>>> rawQuery(String sql, [List<Object?>? arguments]) async {
    final trimmed = sql.trim();
    final upper = trimmed.toUpperCase();

    final pragma = RegExp(r'^PRAGMA\s+table_info\((\w+)\)', caseSensitive: false).firstMatch(trimmed);
    if (pragma != null) {
      final t = _tables[pragma.group(1)!];
      if (t == null) return const [];
      return [
        for (int i = 0; i < t.columns.length; i++)
          {'cid': i, 'name': t.columns[i], 'type': 'TEXT'}
      ];
    }

    if (upper.contains('SQLITE_MASTER') && upper.contains("TYPE = 'TABLE'")) {
      final nameMatch = RegExp(r"name\s*=\s*'([^']+)'", caseSensitive: false).firstMatch(trimmed);
      final t = nameMatch != null ? _tables[nameMatch.group(1)!] : null;
      if (t == null) return const [];
      return [
        {'sql': t.createSql}
      ];
    }

    if (upper.contains('TOTAL_CHANGES()')) {
      return [
        {'c': _totalChanges}
      ];
    }

    if (upper.startsWith('SELECT COUNT(*)')) {
      final m = RegExp(r'FROM\s+(\w+)(?:\s+WHERE\s+(.+))?$', caseSensitive: false).firstMatch(trimmed);
      if (m == null) return const [{'cnt': 0}];
      final t = _tables[m.group(1)!];
      if (t == null) return const [{'cnt': 0}];
      final where = m.group(2);
      final count = where == null
          ? t.rows.length
          : t.rows.where((r) => _evalWhere(r, where, arguments)).length;
      return [
        {'cnt': count}
      ];
    }

    return const [];
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async {
    final t = _tables[table];
    if (t == null) return const [];
    var rows = t.rows.where((r) => where == null || _evalWhere(r, where, whereArgs)).toList();

    if (orderBy != null && orderBy.trim().isNotEmpty) {
      final parts = orderBy.trim().split(RegExp(r'\s+'));
      final col = parts[0];
      final desc = parts.length > 1 && parts[1].toUpperCase() == 'DESC';
      rows.sort((a, b) {
        final av = a[col];
        final bv = b[col];
        int cmp = 0;
        if (av is num && bv is num) {
          cmp = av.compareTo(bv);
        } else {
          cmp = (av?.toString() ?? '').compareTo(bv?.toString() ?? '');
        }
        return desc ? -cmp : cmp;
      });
    }

    if (offset != null && offset > 0) {
      rows = rows.skip(offset).toList();
    }
    if (limit != null) {
      rows = rows.take(limit).toList();
    }

    return rows.map((r) {
      if (columns == null) return Map<String, Object?>.from(r);
      return {for (final c in columns) c: r[c]};
    }).toList();
  }

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    final t = _tables[table];
    if (t == null) throw StateError('No such table: $table');
    final row = Map<String, Object?>.from(values);
    for (final col in row.keys) {
      if (!t.columns.contains(col)) {
        throw _FakeDatabaseException('no such column: $col');
      }
    }
    for (final col in t.columns) {
      row.putIfAbsent(col, () => null);
    }
    if (t.autoIncrement && row[t.primaryKey] == null) {
      row[t.primaryKey!] = t.nextAutoId++;
    }
    final pk = t.primaryKey;
    if (pk != null && row[pk] != null) {
      final idx = t.rows.indexWhere((r) => r[pk] == row[pk]);
      if (idx != -1) {
        if (conflictAlgorithm == ConflictAlgorithm.replace) {
          t.rows[idx] = row;
          _totalChanges++;
          return row[pk] is int ? row[pk] as int : idx + 1;
        }
        throw _FakeDatabaseException('UNIQUE constraint failed: $table.$pk');
      }
    }
    t.rows.add(row);
    _totalChanges++;
    final pkVal = pk != null ? row[pk] : null;
    return pkVal is int ? pkVal : t.rows.length;
  }

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    final t = _tables[table];
    if (t == null) throw StateError('No such table: $table');
    for (final col in values.keys) {
      if (!t.columns.contains(col)) {
        throw _FakeDatabaseException('no such column: $col');
      }
    }
    int changed = 0;
    final pk = t.primaryKey;
    final toRemove = <Map<String, Object?>>[];
    for (final row in List<Map<String, Object?>>.from(t.rows)) {
      if (where == null || _evalWhere(row, where, whereArgs)) {
        final next = Map<String, Object?>.from(row)..addAll(values);
        if (pk != null && next[pk] != row[pk]) {
          final dup = t.rows.where((r) => !identical(r, row) && r[pk] == next[pk]).toList();
          if (dup.isNotEmpty) {
            if (conflictAlgorithm == ConflictAlgorithm.replace) {
              toRemove.addAll(dup);
            } else {
              throw _FakeDatabaseException('UNIQUE constraint failed: $table.$pk');
            }
          }
        }
        row.addAll(values);
        changed++;
        _totalChanges++;
      }
    }
    for (final rem in toRemove) {
      t.rows.remove(rem);
    }
    return changed;
  }

  @override
  Future<int> rawUpdate(String sql, [List<Object?>? arguments]) async {
    final trimmed = sql.trim();
    if (trimmed.toUpperCase().contains('SET ATTEMPTS = COALESCE(ATTEMPTS, 0) + 1')) {
      final t = _tables['sync_queue'];
      if (t == null) return 0;
      if (!t.columns.contains('attempts') ||
          !t.columns.contains('last_error') ||
          !t.columns.contains('last_attempt_at')) {
        throw _FakeDatabaseException('no such column: attempts');
      }
      final err = arguments?[0];
      final at = arguments?[1];
      final id = arguments?[2];
      int count = 0;
      for (final row in t.rows) {
        if (row['id'] == id) {
          final prev = (row['attempts'] as int?) ?? 0;
          row['attempts'] = prev + 1;
          row['last_error'] = err;
          row['last_attempt_at'] = at;
          count++;
          _totalChanges++;
        }
      }
      return count;
    }
    return 0;
  }

  @override
  Future<int> delete(String table, {String? where, List<Object?>? whereArgs}) async {
    final t = _tables[table];
    if (t == null) throw StateError('No such table: $table');
    final before = t.rows.length;
    t.rows.removeWhere((r) => where == null || _evalWhere(r, where, whereArgs));
    final removed = before - t.rows.length;
    _totalChanges += removed;
    return removed;
  }

  // --- Prosty ewaluator WHERE wystarczający dla zapytań z LocalDb ---
  bool _evalWhere(Map<String, Object?> row, String where, List<Object?>? args) {
    final argQueue = List<Object?>.from(args ?? const []);
    final replaced = where.replaceAllMapped(RegExp(r'\?'), (_) {
      final v = argQueue.removeAt(0);
      if (v == null) return 'NULL';
      if (v is num) return v.toString();
      final esc = v.toString().replaceAll("'", "''");
      return "'$esc'";
    });
    return _evalExpr(row, replaced.trim());
  }

  bool _evalExpr(Map<String, Object?> row, String expr) {
    var s = expr.trim();
    while (s.startsWith('(') && s.endsWith(')') && _isOuterParens(s)) {
      s = s.substring(1, s.length - 1).trim();
    }

    final orParts = _splitTopLevel(s, 'OR');
    if (orParts.length > 1) return orParts.any((p) => _evalExpr(row, p));

    final andParts = _splitTopLevel(s, 'AND');
    if (andParts.length > 1) return andParts.every((p) => _evalExpr(row, p));

    final notLike = RegExp(r'^(.+?)\s+NOT\s+LIKE\s+(.+)$', caseSensitive: false).firstMatch(s);
    if (notLike != null) {
      final lhs = _evalValue(row, notLike.group(1)!)?.toString() ?? '';
      final pat = _evalValue(row, notLike.group(2)!)?.toString() ?? '';
      return !_matchLike(lhs, pat);
    }

    final like = RegExp(r'^(.+?)\s+LIKE\s+(.+)$', caseSensitive: false).firstMatch(s);
    if (like != null) {
      final lhs = _evalValue(row, like.group(1)!)?.toString() ?? '';
      final pat = _evalValue(row, like.group(2)!)?.toString() ?? '';
      return _matchLike(lhs, pat);
    }

    final neq = _splitTopLevelOp(s, '!=');
    if (neq != null) {
      final a = _evalValue(row, neq[0]);
      final b = _evalValue(row, neq[1]);
      return !_sqlEq(a, b);
    }

    final eq = _splitTopLevelOp(s, '=');
    if (eq != null) {
      final a = _evalValue(row, eq[0]);
      final b = _evalValue(row, eq[1]);
      return _sqlEq(a, b);
    }

    return false;
  }

  bool _sqlEq(Object? a, Object? b) {
    if (a == null && b == null) return true;
    if (a == null || b == null) return false;
    if (a is num && b is num) return a == b;
    return a.toString() == b.toString();
  }

  bool _matchLike(String value, String pattern) {
    final escaped = RegExp.escape(pattern).replaceAll('%', '.*').replaceAll('_', '.');
    return RegExp('^$escaped\$', caseSensitive: false, dotAll: true).hasMatch(value);
  }

  Object? _evalValue(Map<String, Object?> row, String raw) {
    final s = raw.trim();
    if (s.toUpperCase() == 'NULL') return null;
    if (s.startsWith("'") && s.endsWith("'") && s.length >= 2) {
      return s.substring(1, s.length - 1).replaceAll("''", "'");
    }
    final numVal = num.tryParse(s);
    if (numVal != null) return numVal;

    final lowerM = RegExp(r'^LOWER\(([\s\S]+)\)$', caseSensitive: false).firstMatch(s);
    if (lowerM != null) return (_evalValue(row, lowerM.group(1)!)?.toString() ?? '').toLowerCase();

    final trimM = RegExp(r'^TRIM\(([\s\S]+)\)$', caseSensitive: false).firstMatch(s);
    if (trimM != null) return (_evalValue(row, trimM.group(1)!)?.toString() ?? '').trim();

    final coalM = RegExp(r'^COALESCE\(([\s\S]+)\)$', caseSensitive: false).firstMatch(s);
    if (coalM != null) {
      final parts = _splitArgs(coalM.group(1)!);
      for (final part in parts) {
        final v = _evalValue(row, part);
        if (v != null) return v;
      }
      return null;
    }

    return row[s];
  }

  List<String> _splitArgs(String s) {
    final out = <String>[];
    var depth = 0;
    var inStr = false;
    var start = 0;
    for (int i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == "'") inStr = !inStr;
      if (!inStr) {
        if (ch == '(') depth++;
        if (ch == ')') depth--;
        if (ch == ',' && depth == 0) {
          out.add(s.substring(start, i));
          start = i + 1;
        }
      }
    }
    out.add(s.substring(start));
    return out;
  }

  List<String> _splitTopLevel(String s, String kw) {
    final out = <String>[];
    var depth = 0;
    var inStr = false;
    var start = 0;
    final upper = s.toUpperCase();
    for (int i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == "'") inStr = !inStr;
      if (!inStr) {
        if (ch == '(') depth++;
        if (ch == ')') depth--;
        if (depth == 0 && i + kw.length <= s.length) {
          final beforeOk = i == 0 || !RegExp(r'[A-Z0-9_]').hasMatch(upper[i - 1]);
          final afterIdx = i + kw.length;
          final afterOk = afterIdx == s.length || !RegExp(r'[A-Z0-9_]').hasMatch(upper[afterIdx]);
          if (beforeOk && afterOk && upper.substring(i, afterIdx) == kw) {
            out.add(s.substring(start, i).trim());
            start = afterIdx;
            i = afterIdx - 1;
          }
        }
      }
    }
    out.add(s.substring(start).trim());
    return out;
  }

  List<String>? _splitTopLevelOp(String s, String op) {
    var depth = 0;
    var inStr = false;
    for (int i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == "'") inStr = !inStr;
      if (!inStr) {
        if (ch == '(') depth++;
        if (ch == ')') depth--;
        if (depth == 0 && s.startsWith(op, i)) {
          if (op == '=' && (i > 0 && s[i - 1] == '!')) continue;
          return [s.substring(0, i), s.substring(i + op.length)];
        }
      }
    }
    return null;
  }

  bool _isOuterParens(String s) {
    var depth = 0;
    var inStr = false;
    for (int i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == "'") inStr = !inStr;
      if (!inStr) {
        if (ch == '(') depth++;
        if (ch == ')') depth--;
        if (depth == 0 && i < s.length - 1) return false;
      }
    }
    return depth == 0;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDatabaseException implements DatabaseException {
  final String message;
  _FakeDatabaseException(this.message);

  @override
  String toString() => 'DatabaseException($message)';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// ---------------------------------------------------------------------------
// Wspólny harness środowiska testowego
// ---------------------------------------------------------------------------
class AuditTestEnv {
  late Directory tempDir;
  late FakeGoogleSignInPlatform googleSignIn;
  late FakeImagePickerPlatform imagePicker;
  late FakePathProviderPlatform pathProvider;
  late FakeGoogleBackend googleBackend;
  late FakeDatabaseFactory dbFactory;
  HttpOverrides? _prevHttpOverrides;

  Future<void> setUp({
    Map<String, Object> prefs = const {},
    GoogleSignInUserData? signedInUser,
  }) async {
    WidgetsFlutterBinding.ensureInitialized();
    tempDir = Directory.systemTemp.createTempSync('lampy_audyt_test_');
    final docsDir = Directory(p.join(tempDir.path, 'docs'))..createSync();
    final tmpDir = Directory(p.join(tempDir.path, 'tmp'))..createSync();
    final dbDir = Directory(p.join(tempDir.path, 'db'))..createSync();

    SharedPreferences.setMockInitialValues(prefs);

    googleSignIn = FakeGoogleSignInPlatform(
      user: signedInUser ??
          GoogleSignInUserData(
            email: 'audytor@example.com',
            id: 'user-1',
            displayName: 'Jan Audytor',
          ),
    );
    GoogleSignInPlatform.instance = googleSignIn;

    imagePicker = FakeImagePickerPlatform();
    ImagePickerPlatform.instance = imagePicker;

    pathProvider = FakePathProviderPlatform(
      docsPath: docsDir.path,
      tempPath: tmpDir.path,
    );
    PathProviderPlatform.instance = pathProvider;

    googleBackend = FakeGoogleBackend();
    _prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = FakeGoogleHttpOverrides(googleBackend);

    dbFactory = FakeDatabaseFactory(dbDir: dbDir.path);
    if (databaseFactoryOrNull is! FakeDatabaseFactory) {
      databaseFactory = dbFactory;
    }

    LocalDb.idlAliases.clear();
    final db = await LocalDb.instance.database;
    if (db is FakeDatabase) {
      db.resetTables();
    } else {
      await db.delete('lamp_pins');
      await db.delete('lamp_statuses');
      await db.delete('sync_queue');
    }
  }

  Future<void> tearDown() async {
    HttpOverrides.global = _prevHttpOverrides;
    LocalDb.idlAliases.clear();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}
