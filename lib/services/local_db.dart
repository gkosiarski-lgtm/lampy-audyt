import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import 'dart:math';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import 'google_sync_service.dart';
import 'duplicates.dart';
import '../models/lamp_record.dart';
import 'id_utils.dart';

typedef LampStatusMap = Map<String, LampStatus>;

class LocalDb {
  static final LocalDb instance = LocalDb._init();
  static Database? _database;

  LocalDb._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDB('lampy_audyt_v5.db');
    return _database!;
  }

  Future<Database> _initDB(String filePath) async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, filePath);
    return await openDatabase(
      path,
      version: 8,
      onCreate: _createDB,
      onUpgrade: _upgradeDB,
      onOpen: _onOpenDB,
    );
  }

  Future<void> _upgradeDB(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await _addColumnIfMissing(db, 'lamp_statuses', 'module_photo_local_path', 'TEXT');
      await _addColumnIfMissing(db, 'lamp_statuses', 'module_photo_drive_url', 'TEXT');
      await _addColumnIfMissing(db, 'sync_queue', 'module_photo_local_path', 'TEXT');
      await _addColumnIfMissing(db, 'sync_queue', 'module_photo_file_name', 'TEXT');
      await _addColumnIfMissing(db, 'sync_queue', 'module_photo_taken_at', 'TEXT');
    }
    if (oldVersion < 3) {
      await _addColumnIfMissing(db, 'lamp_pins', 'detected_model', 'TEXT');
      await _addColumnIfMissing(db, 'lamp_statuses', 'lamp_model', 'TEXT');
      await _addColumnIfMissing(db, 'sync_queue', 'lamp_model', 'TEXT');
    }
    if (oldVersion < 4) {
      await _addColumnIfMissing(db, 'sync_queue', 'existing_photo_drive_url', 'TEXT');
      await _addColumnIfMissing(db, 'sync_queue', 'existing_module_photo_drive_url', 'TEXT');
    }
    if (oldVersion < 6) {
      await _addColumnIfMissing(db, 'lamp_statuses', 'idl', 'TEXT');
      await _addColumnIfMissing(db, 'sync_queue', 'idl', 'TEXT');
    }
    if (oldVersion < 7) {
      await _addColumnIfMissing(db, 'lamp_pins', 'idl', 'TEXT');
      await db.execute('''
        UPDATE lamp_pins
        SET idl = COALESCE((
          SELECT s.idl FROM lamp_statuses s
          WHERE s.idl != ''
            AND (lower(trim(s.base_id)) = lower(trim(lamp_pins.raw_id))
              OR (lamp_pins.current_id != '' AND lower(trim(s.base_id)) = lower(trim(lamp_pins.current_id))))
          LIMIT 1
        ), idl)
        WHERE idl = ''
      ''');
    }
    if (oldVersion < 8) {
      await _addColumnIfMissing(db, 'sync_queue', 'attempts', 'INTEGER NOT NULL DEFAULT 0');
      await _addColumnIfMissing(db, 'sync_queue', 'last_error', "TEXT NOT NULL DEFAULT ''");
      await _addColumnIfMissing(db, 'sync_queue', 'last_attempt_at', "TEXT NOT NULL DEFAULT ''");
      await _addColumnIfMissing(db, 'sync_queue', 'verified_at', "TEXT NOT NULL DEFAULT ''");
    }
    if (oldVersion < 5) {
      await _addColumnIfMissing(db, 'lamp_pins', 'pin_uid', 'TEXT');
      await _addColumnIfMissing(db, 'lamp_pins', 'manual_locked', 'INTEGER NOT NULL DEFAULT 0');
      await _addColumnIfMissing(db, 'lamp_pins', 'moved_at_ms', 'INTEGER');
      await _addColumnIfMissing(db, 'lamp_pins', 'deleted_by_user', 'INTEGER NOT NULL DEFAULT 0');

      await _addColumnIfMissing(db, 'lamp_statuses', 'updated_at_ms', 'INTEGER');
      await _addColumnIfMissing(db, 'lamp_statuses', 'updated_by', 'TEXT');
      await _addColumnIfMissing(db, 'lamp_statuses', 'dirty_local', 'INTEGER NOT NULL DEFAULT 0');
      await _addColumnIfMissing(db, 'lamp_statuses', 'has_conflict', 'INTEGER NOT NULL DEFAULT 0');

      await _addColumnIfMissing(db, 'sync_queue', 'pin_uid', 'TEXT');
      await _addColumnIfMissing(db, 'sync_queue', 'op_type', 'TEXT');
    }
  }

  Future<void> _onOpenDB(Database db) async {
    await _ensureSyncQueueDiagnosticsColumns(db);
    await _ensureControlColumns(db);
    await _addColumnIfMissing(db, 'lamp_pins', 'idl', "TEXT NOT NULL DEFAULT ''");
    await _ensureStatusKey(db);
    await _ensureIndexes(db);
    await db.update('lamp_pins', {'idl': ''}, where: 'is_manual_pin = 0');
  }

  Future<void> _ensureControlColumns(Database db) async {
    await _addColumnIfMissing(db, 'lamp_pins', 'manual_locked', 'INTEGER NOT NULL DEFAULT 0');
    await _addColumnIfMissing(db, 'lamp_pins', 'moved_at_ms', 'INTEGER');
    await _addColumnIfMissing(db, 'lamp_pins', 'deleted_by_user', 'INTEGER NOT NULL DEFAULT 0');

    await _addColumnIfMissing(db, 'lamp_statuses', 'updated_at_ms', 'INTEGER');
    await _addColumnIfMissing(db, 'lamp_statuses', 'updated_by', 'TEXT');
    await _addColumnIfMissing(db, 'lamp_statuses', 'dirty_local', 'INTEGER NOT NULL DEFAULT 0');
    await _addColumnIfMissing(db, 'lamp_statuses', 'has_conflict', 'INTEGER NOT NULL DEFAULT 0');
  }

  /// Klucz statusu: IDL, a dla wpisów bez IDL numer bazowy.
  static String statusKey(String idl, String baseId) => idl.trim().isNotEmpty
      ? idl.trim().toLowerCase()
      : 'id:${baseId.trim().toLowerCase()}';

  /// Przebudowuje lamp_statuses: kluczem głównym staje się skey zamiast base_id.
  Future<void> _ensureStatusKey(Database db) async {
    final info = await db.rawQuery('PRAGMA table_info(lamp_statuses)');
    if (info.any((r) => r['name'] == 'skey')) return;
    final def = await db.rawQuery(
        "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'lamp_statuses'");
    final oldSql = def.first['sql'] as String;
    final newSql = oldSql
        .replaceFirst('lamp_statuses', 'lamp_statuses_new')
        .replaceFirst(RegExp(r'base_id\s+TEXT\s+PRIMARY\s+KEY'),
            'base_id TEXT, skey TEXT PRIMARY KEY');
    if (!newSql.contains('skey')) throw StateError('Nieznany schemat lamp_statuses');
    final cols = info.map((r) => r['name'] as String).join(', ');
    await db.transaction((txn) async {
      await txn.execute(newSql);
      await txn.execute('''
        INSERT OR REPLACE INTO lamp_statuses_new ($cols, skey)
        SELECT $cols, CASE WHEN TRIM(COALESCE(idl, '')) != ''
          THEN LOWER(TRIM(idl)) ELSE 'id:' || LOWER(TRIM(base_id)) END
        FROM lamp_statuses
      ''');
      await txn.execute('DROP TABLE lamp_statuses');
      await txn.execute('ALTER TABLE lamp_statuses_new RENAME TO lamp_statuses');
    });
  }

  // Tymczasowe IDL zamienione na numery z arkusza (do restartu aplikacji).
  static final Map<String, String> idlAliases = {};

  Future<void> remapIdl(String tmp, String real) async {
    final db = await database;
    idlAliases[tmp] = real;
    await db.transaction((txn) async {
      await txn.update('lamp_statuses', {'idl': real, 'skey': statusKey(real, '')},
          where: 'idl = ?', whereArgs: [tmp], conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.update('lamp_pins', {'idl': real}, where: 'idl = ?', whereArgs: [tmp]);
      await txn.update('sync_queue', {'idl': real, 'add_new_excel_row': 0},
          where: 'idl = ?', whereArgs: [tmp]);
    });
  }

  SyncQueueItem _rowItem(LampStatus s, String comment, String coords, String pdfName) => SyncQueueItem(
        idl: s.idl,
        baseId: s.baseId,
        actualId: '',
        hasBattery: false,
        batteryCapacity: '',
        hasModule: false,
        comment: comment,
        author: '',
        photoLocalPath: '',
        photoFileName: '',
        isOutOfBase: false,
        coordsEntry: coords,
        pdfName: pdfName,
        pageIndex: 0,
        createdAt: DateTime.now().toIso8601String(),
      );

  Future<void> queueClearRow(LampStatus s) async {
    final db = await database;
    await db.delete('sync_queue', where: 'idl = ?', whereArgs: [s.idl]);
    await db.insert('sync_queue', _rowItem(s, '__CLEAR_ROW_KEEP_IDL__', '', '').toMap());
    await db.delete('lamp_statuses', where: 'idl = ?', whereArgs: [s.idl]);
    await db.delete('lamp_pins', where: 'idl = ? AND is_manual_pin = 1', whereArgs: [s.idl]);
  }

  /// Zapisuje, które pola planu należą do wiersza (lokalnie i do kolejki).
  Future<void> saveFieldDecision(LampStatus s, List<LampPin> fields, String coords) async {
    final db = await database;
    final first = fields.first;
    await upsertStatus(LampStatus.fromMap({
      ...s.toMap(),
      'has_relocated_coords': 1,
      'coords_raw': coords,
      'pdf_name': first.pdfName,
      'page_index': first.pageIndex,
      'pin_x': first.centerX,
      'pin_y': first.centerY,
    }));
    await deleteManualPinsByIdl(s.idl);
    for (final f in fields) {
      await db.insert('lamp_pins', {
        ...f.toMap(),
        'id': null,
        'idl': s.idl,
        'current_id': s.actualId,
        'is_manual_pin': 1,
      });
    }
    await db.insert('sync_queue', _rowItem(s, '__SET_COORDS__', coords, first.pdfName).toMap());
  }

  /// Po imporcie telefon ma dokładnie to, co arkusz (poza wpisami czekającymi na wysłanie).
  Future<void> dropNotInSheet({
    required Set<String> statusKeys,
    required Set<String> idlsWithPins,
    required Set<String> pendingIdls,
    required Set<String> pendingNumbers,
  }) async {
    final db = await database;
    bool pending(Object? idl, List<Object?> numbers) =>
        pendingIdls.contains((idl?.toString() ?? '').trim().toLowerCase()) ||
        numbers.any((n) => pendingNumbers.contains(IdUtils.normalizeRaw(n?.toString())));
    await db.transaction((txn) async {
      for (final r in await txn.query('lamp_statuses', columns: ['skey', 'idl', 'base_id', 'actual_id'])) {
        if (statusKeys.contains(r['skey']) || pending(r['idl'], [r['base_id'], r['actual_id']])) continue;
        await txn.delete('lamp_statuses', where: 'skey = ?', whereArgs: [r['skey']]);
      }
      for (final r in await txn.query('lamp_pins', where: 'is_manual_pin = 1')) {
        final idl = (r['idl']?.toString() ?? '').trim();
        if (idlsWithPins.contains(idl) || pending(idl, [r['raw_id'], r['current_id']])) continue;
        await txn.delete('lamp_pins', where: 'id = ?', whereArgs: [r['id']]);
      }
    });
  }

    Future<void> discardQueueForIdl(String idl) async {
    final clean = idl.trim().toLowerCase();
    if (clean.isEmpty) return;
    final db = await database;
    await db.delete('sync_queue', where: 'LOWER(TRIM(idl)) = ? AND synced = 0', whereArgs: [clean]);
  }

  /// Usuwa wyłącznie automatyczne (niebieskie) piny z indeksowania PDF,
  /// których znormalizowany numer nie występuje w ogóle w arkuszu Google Sheets.
  Future<int> pruneUnmatchedAutoPins(Set<String> validSheetNormIds) async {
    if (validSheetNormIds.isEmpty) return 0;
    final db = await database;
    final rows = await db.query('lamp_pins', where: 'is_manual_pin = 0');
    final List<int> toDeleteIds = [];
    for (final r in rows) {
      final id = r['id'] as int?;
      if (id == null) continue;
      final rawNorm = IdUtils.normalizeRaw((r['raw_id'] ?? '').toString()).toLowerCase();
      final curNorm = IdUtils.normalizeRaw((r['current_id'] ?? '').toString()).toLowerCase();
      final bool matched = (rawNorm.isNotEmpty && validSheetNormIds.contains(rawNorm)) ||
          (curNorm.isNotEmpty && validSheetNormIds.contains(curNorm));
      if (!matched) {
        toDeleteIds.add(id);
      }
    }
    if (toDeleteIds.isEmpty) return 0;
    for (int i = 0; i < toDeleteIds.length; i += 200) {
      final chunk = toDeleteIds.sublist(i, i + 200 > toDeleteIds.length ? toDeleteIds.length : i + 200);
      final placeholders = List.filled(chunk.length, '?').join(',');
      await db.delete('lamp_pins', where: 'id IN ($placeholders)', whereArgs: chunk);
    }
    return toDeleteIds.length;
  }

/// Skreślenie (demontaż): zapis lokalny i data w kolumnie „lampy usunięte”.
  Future<void> strikeLamp(LampStatus s, String pdfName, String stamp) async {
    await upsertStatus(LampStatus.fromMap({
      ...s.toMap(),
      'has_battery': 0,
      'battery_capacity': '',
      'battery_tech': '',
      'has_module': 0,
      'module_spec': '',
      'photo_taken_at': '',
      'module_photo_taken_at': '',
      'is_deleted': 1,
      'deleted_at': stamp,
    }));
    await enqueueAction(SyncQueueItem(
      idl: s.idl,
      baseId: s.baseId,
      actualId: s.actualId,
      hasBattery: false,
      batteryCapacity: '',
      batteryTech: '',
      hasModule: false,
      moduleSpec: '',
      isDeleted: true,
      deletedAt: stamp,
      comment: '__CLEAR_BAT__ __CLEAR_MOD__',
      author: s.author,
      photoLocalPath: '',
      photoFileName: '',
      photoTakenAt: '',
      modulePhotoLocalPath: '',
      modulePhotoFileName: '',
      modulePhotoTakenAt: '',
      isOutOfBase: s.isOutOfBase,
      coordsEntry: '',
      pdfName: pdfName,
      pageIndex: s.pageIndex,
      createdAt: DateTime.now().toIso8601String(),
    ));
  }

  /// Każdy punkt współrzędnych z bazy musi mieć pinezkę na planie.
  Future<void> ensurePinsFromStatuses() async {
    final db = await database;
    final allStatuses = (await getAllStatusesMap()).values.toList();
    // Budujemy mape par (znormalizowany_numer|prefiks_planu) obecnych w coordsRaw arkusza,
    // aby usuwac surowe piny wektorowe TYLKO na tych konkretnych rzutach, gdzie arkusz ma juz wlasne wspolrzedne
    // (chroniac np. drugi rzut na klatce schodowej K1, jesli w arkuszu ma tylko 1 pare wspolrzednych).
    final Set<String> normIdAndPrefixWithSheetCoords = {};
    final Set<String> normIdsWithSheetCoords = {};
    for (final s in allStatuses) {
      final parsedCoords = GoogleSyncService.parseAllPdfCoords(s.coordsRaw);
      if (parsedCoords.isNotEmpty) {
        final b = IdUtils.normalizeRaw(s.baseId).toLowerCase();
        final a = IdUtils.normalizeRaw(s.actualId).toLowerCase();
        if (b.isNotEmpty) normIdsWithSheetCoords.add(b);
        if (a.isNotEmpty && a != 'brak') normIdsWithSheetCoords.add(a);
        for (final pt in parsedCoords) {
          final pref = pt.planPrefix.toLowerCase();
          if (b.isNotEmpty) normIdAndPrefixWithSheetCoords.add('$b|$pref');
          if (a.isNotEmpty && a != 'brak') normIdAndPrefixWithSheetCoords.add('$a|$pref');
        }
      }
    }
    if (normIdsWithSheetCoords.isNotEmpty) {
      final rawAuto = (await db.query('lamp_pins', where: 'is_manual_pin = 0')).map(LampPin.fromMap).toList();
      for (final ap in rawAuto) {
        final ar = IdUtils.normalizeRaw(ap.rawId).toLowerCase();
        final ac = IdUtils.normalizeRaw(ap.currentId).toLowerCase();
        final apPref = IdUtils.extractPlanPrefix(ap.pdfName).toLowerCase();
        final matchExactPlan = (ar.isNotEmpty && (normIdAndPrefixWithSheetCoords.contains('$ar|$apPref') || normIdAndPrefixWithSheetCoords.contains('$ar|'))) ||
            (ac.isNotEmpty && (normIdAndPrefixWithSheetCoords.contains('$ac|$apPref') || normIdAndPrefixWithSheetCoords.contains('$ac|')));
        if (matchExactPlan && ap.id != null) {
          await db.delete('lamp_pins', where: 'id = ?', whereArgs: [ap.id]);
        }
      }
    }

    final pins = (await db.query('lamp_pins')).map(LampPin.fromMap).toList();
    final manual = pins.where((p) => p.isManualPin).toList();
    final autoPins = pins.where((p) => !p.isManualPin).toList();
    final List<LampPin> cleanManual = [];
    for (final m in manual) {
      final normM = IdUtils.normalizeRaw(m.rawId).toLowerCase();
      final normMCur = IdUtils.normalizeRaw(m.currentId).toLowerCase();
      final bool overlapsAuto = autoPins.any((a) {
        if (a.pdfName.toLowerCase() != m.pdfName.toLowerCase() || a.pageIndex != m.pageIndex) return false;
        if (sqrt(pow(a.centerX - m.centerX, 2) + pow(a.centerY - m.centerY, 2)) > 45.0) return false;
        if (m.idl.trim().isNotEmpty && a.idl.trim() == m.idl.trim()) return true;
        final aRaw = IdUtils.normalizeRaw(a.rawId).toLowerCase();
        final aCur = IdUtils.normalizeRaw(a.currentId).toLowerCase();
        return (normM.isNotEmpty && (aRaw == normM || aCur == normM)) || (normMCur.isNotEmpty && (aRaw == normMCur || aCur == normMCur));
      });
      final bool overlapsManual = cleanManual.any((prev) => prev.pdfName.toLowerCase() == m.pdfName.toLowerCase() && prev.pageIndex == m.pageIndex && sqrt(pow(prev.centerX - m.centerX, 2) + pow(prev.centerY - m.centerY, 2)) <= 45.0 && (prev.idl.trim() == m.idl.trim() || IdUtils.normalizeRaw(prev.rawId).toLowerCase() == normM));
      if ((overlapsAuto || overlapsManual) && m.id != null) { await db.delete('lamp_pins', where: 'id = ?', whereArgs: [m.id]); } else { cleanManual.add(m); }
    }
    manual..clear()..addAll(cleanManual);
    final plans = <String, LampPin>{};
    for (final p in pins) {
      plans.putIfAbsent('${p.pdfName}|${p.pageIndex}', () => p);
    }
    final prefs = await SharedPreferences.getInstance();
    final loadedPdfNames = prefs.getStringList('loaded_pdfs') ?? const <String>[];
    for (final rawName in loadedPdfNames) {
      final cleanName = rawName.split(RegExp(r'[/\\]')).last.trim();
      if (cleanName.isEmpty) continue;
      final existingForPdf = plans.values.where((p) => p.pdfName == cleanName).firstOrNull;
      plans.putIfAbsent(
        '$cleanName|0',
        () => LampPin(
          pdfName: cleanName,
          pageIndex: 0,
          rawId: '',
          currentId: '',
          x0: 0,
          y0: 0,
          x1: 0,
          y1: 0,
          pageWidth: existingForPdf?.pageWidth ?? 2384.0,
          pageHeight: existingForPdf?.pageHeight ?? 1684.0,
          isManualPin: false,
        ),
      );
    }
    for (final s in (await getAllStatusesMap()).values) {
      for (final pt in GoogleSyncService.parseAllPdfCoords(s.coordsRaw)) {
        final exists = manual.any((p) =>
            p.idl.trim() == s.idl.trim() &&
            (s.idl.trim().isNotEmpty || IdUtils.normalizeRaw(p.rawId) == IdUtils.normalizeRaw(s.baseId)) &&
            sqrt(pow(p.centerX - pt.x, 2) + pow(p.centerY - pt.y, 2)) < 10.0 &&
            plans.values.any((q) => q.pdfName == p.pdfName));
        if (exists) continue;
        bool fits(LampPin q) =>
            pt.planPrefix.isEmpty || IdUtils.extractPlanPrefix(q.pdfName) == pt.planPrefix;
        final candidates = plans.values.where(fits).toList();
        if (candidates.isEmpty) continue;
        final plan = candidates.firstWhere(
            (q) => q.pdfName == s.pdfName && q.pageIndex == s.pageIndex,
            orElse: () => candidates.first);
        final pin = LampPin(
          pdfName: plan.pdfName,
          pageIndex: plan.pageIndex,
          rawId: s.baseId,
          currentId: s.actualId,
          idl: s.idl,
          x0: pt.x - 18,
          y0: pt.y - 10,
          x1: pt.x + 18,
          y1: pt.y + 10,
          pageWidth: plan.pageWidth,
          pageHeight: plan.pageHeight,
          isManualPin: true,
        );
        await db.insert('lamp_pins', pin.toMap());
        manual.add(pin);
      }
    }
  }

  Future<void> deletePinById(int pinId) async {
    final db = await database;
    await db.delete('lamp_pins', where: 'id = ?', whereArgs: [pinId]);
  }

  Future<void> setPinIdl(int pinId, String idl) async {
    final db = await database;
    await db.update('lamp_pins', {'idl': idl}, where: 'id = ?', whereArgs: [pinId]);
  }

  Future<void> deleteManualPinsByIdl(String idl) async {
    if (idl.trim().isEmpty) return;
    final db = await database;
    await db.delete('lamp_pins', where: 'idl = ? AND is_manual_pin = 1', whereArgs: [idl.trim()]);
  }

  Future<void> _ensureIndexes(Database db) async {
    const indexes = {
      'idx_pins_page': 'lamp_pins(pdf_name, page_index)',
      'idx_pins_raw': 'lamp_pins(LOWER(raw_id))',
      'idx_pins_current': 'lamp_pins(LOWER(current_id))',
      'idx_statuses_idl': 'lamp_statuses(idl)',
    };
    for (final e in indexes.entries) {
      try {
        await db.execute('CREATE INDEX IF NOT EXISTS ${e.key} ON ${e.value}');
      } catch (_) {
        // Starszy SQLite może nie obsługiwać indeksów na wyrażeniach.
      }
    }
  }

  Future<void> _ensureSyncQueueDiagnosticsColumns(Database db) async {
    await _addColumnIfMissing(db, 'sync_queue', 'attempts', 'INTEGER NOT NULL DEFAULT 0');
    await _addColumnIfMissing(db, 'sync_queue', 'last_error', "TEXT NOT NULL DEFAULT ''");
    await _addColumnIfMissing(db, 'sync_queue', 'last_attempt_at', "TEXT NOT NULL DEFAULT ''");
    await _addColumnIfMissing(db, 'sync_queue', 'verified_at', "TEXT NOT NULL DEFAULT ''");
  }

  Future<void> _addColumnIfMissing(Database db, String table, String column, String type) async {
    final info = await db.rawQuery('PRAGMA table_info($table)');
    final exists = info.any((row) => row['name'] == column);
    if (!exists) {
      await db.execute('ALTER TABLE $table ADD COLUMN $column $type');
    }
  }

  Future _createDB(Database db, int version) async {
    await db.execute('''
      CREATE TABLE lamp_pins (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        pdf_name TEXT NOT NULL,
        page_index INTEGER NOT NULL,
        raw_id TEXT NOT NULL,
        current_id TEXT,
        detected_model TEXT,
        x0 REAL NOT NULL,
        y0 REAL NOT NULL,
        x1 REAL NOT NULL,
        y1 REAL NOT NULL,
        page_width REAL NOT NULL,
        page_height REAL NOT NULL,
        is_manual_pin INTEGER NOT NULL DEFAULT 0
      ,
          idl TEXT NOT NULL DEFAULT ''
        )
    ''');

    await db.execute('''
      CREATE TABLE lamp_statuses (
        idl TEXT,
        base_id TEXT PRIMARY KEY,
        actual_id TEXT,
        lamp_model TEXT,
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
        module_photo_local_path TEXT,
        module_photo_drive_url TEXT,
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
        idl TEXT,
        base_id TEXT NOT NULL,
        actual_id TEXT,
        lamp_model TEXT,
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
        existing_photo_drive_url TEXT,
        module_photo_local_path TEXT,
        module_photo_file_name TEXT,
        module_photo_taken_at TEXT,
        existing_module_photo_drive_url TEXT,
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

  String allocateTempIdl() {
    return 'TMP-${DateTime.now().microsecondsSinceEpoch}';
  }

  Future<LampStatus?> getStatusByIdl(String idl) async {
    final clean = idl.trim();
    if (clean.isEmpty) return null;
    final db = await database;
    final rows = await db.query(
      'lamp_statuses',
      where: 'idl = ?',
      whereArgs: [clean],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return LampStatus.fromMap(rows.first);
  }

  Future<int> insertNewManualPin(LampPin pin) async {
    final db = await database;
    return db.insert('lamp_pins', pin.copyWith(isManualPin: true).toMap());
  }

  Future<void> insertOrUpdateManualPin(LampPin pin) async {
    final db = await database;
    if (pin.id != null) {
      final byId = await db.query(
        'lamp_pins',
        where: 'id = ? AND is_manual_pin = 1',
        whereArgs: [pin.id],
        limit: 1,
      );
      if (byId.isNotEmpty) {
        await db.update(
          'lamp_pins',
          pin.copyWith(id: pin.id, isManualPin: true).toMap(),
          where: 'id = ?',
          whereArgs: [pin.id],
        );
        return;
      }
    }
    // Ręczna pinezka należy do jednego IDL. Nigdy nie przejmujemy pinezki innego IDL.
    final idl = pin.idl.trim();
    final isNewPlaceholder = pin.rawId.trim().toLowerCase().startsWith('brak-nowa');
    final rows = await db.query(
      'lamp_pins',
      where: 'pdf_name = ? AND page_index = ? AND is_manual_pin = 1',
      whereArgs: [pin.pdfName, pin.pageIndex],
      orderBy: 'id ASC',
    );
    int? matchId;
    for (final r in rows) {
      final old = LampPin.fromMap(r);
      final sameNumber = !isNewPlaceholder &&
          (old.rawId.toLowerCase() == pin.rawId.toLowerCase() ||
              old.currentId.toLowerCase() == pin.rawId.toLowerCase());
      final near = sqrt(pow(old.centerX - pin.centerX, 2) + pow(old.centerY - pin.centerY, 2)) < 10.0;
      final match = idl.isEmpty
          ? sameNumber && old.idl.trim().isEmpty
          : near && (old.idl.trim() == idl || (old.idl.trim().isEmpty && sameNumber));
      if (match) {
        matchId = old.id;
        break;
      }
    }
    if (matchId == null) {
      await db.insert('lamp_pins', pin.toMap());
    } else {
      await db.update(
        'lamp_pins',
        pin.copyWith(id: matchId, isManualPin: true).toMap(),
        where: 'id = ?',
        whereArgs: [matchId],
      );
    }
  }

  Future<void> deleteLampCompletely({
    required String baseId,
    required String rawId,
    int? pinId,
    String idl = '',
  }) async {
    final db = await database;
    final cleanIdl = idl.trim();
    if (cleanIdl.isNotEmpty) {
      // Gdy ten sam numer ma też inny IDL, usuwamy wyłącznie wskazaną oprawę.
      final target = IdUtils.normalizeRaw(baseId);
      final others = await db.query('lamp_statuses', columns: ['idl', 'base_id', 'actual_id']);
      final shared = others.any((r) =>
          (r['idl']?.toString() ?? '').trim() != cleanIdl &&
          (IdUtils.normalizeRaw(r['base_id']?.toString()) == target ||
              IdUtils.normalizeRaw(r['actual_id']?.toString()) == target));
      if (shared) {
        await db.transaction((txn) async {
          if (pinId != null) {
            await txn.delete('lamp_pins', where: 'id = ? AND is_manual_pin = 1', whereArgs: [pinId]);
          }
          for (final t in ['lamp_pins', 'lamp_statuses', 'sync_queue']) {
            await txn.delete(t,
                where: t == 'lamp_pins' ? 'idl = ? AND is_manual_pin = 1' : 'idl = ?',
                whereArgs: [cleanIdl]);
          }
        });
        return;
      }
    }
    final cleanBase = baseId.trim().toLowerCase();
    final cleanRaw = rawId.trim().toLowerCase();
    await db.transaction((txn) async {
      if (pinId != null) {
        await txn.delete('lamp_pins', where: 'id = ? AND is_manual_pin = 1', whereArgs: [pinId]);
      }
      final normRaw = IdUtils.normalizeRaw(rawId).toLowerCase();
      final normBase = IdUtils.normalizeRaw(baseId).toLowerCase();
      final keys = <String>{
        if (cleanRaw.isNotEmpty) cleanRaw,
        if (cleanBase.isNotEmpty) cleanBase,
        if (normRaw.isNotEmpty) normRaw,
        if (normBase.isNotEmpty) normBase,
      };
      if (keys.isNotEmpty) {
        final allPins = await txn.query('lamp_pins',
            columns: ['id', 'raw_id', 'current_id'], where: 'is_manual_pin = 1');
        final idsToDelete = <int>[];
        for (final row in allPins) {
          final rNorm = IdUtils.normalizeRaw(row['raw_id']?.toString()).toLowerCase();
          final cNorm = IdUtils.normalizeRaw(row['current_id']?.toString()).toLowerCase();
          final rLow = (row['raw_id']?.toString() ?? '').trim().toLowerCase();
          final cLow = (row['current_id']?.toString() ?? '').trim().toLowerCase();
          if (keys.contains(rNorm) || keys.contains(cNorm) || keys.contains(rLow) || keys.contains(cLow)) {
            final idVal = row['id'];
            if (idVal is int) idsToDelete.add(idVal);
          }
        }
        for (final idVal in idsToDelete) {
          await txn.delete('lamp_pins', where: 'id = ?', whereArgs: [idVal]);
        }
      }
      if (cleanBase.isNotEmpty || normBase.isNotEmpty) {
        final statuses = await txn.query('lamp_statuses', columns: ['base_id']);
        for (final row in statuses) {
          final bRaw = (row['base_id']?.toString() ?? '').trim();
          final bLow = bRaw.toLowerCase();
          final bNorm = IdUtils.normalizeRaw(bRaw).toLowerCase();
          if (keys.contains(bLow) || keys.contains(bNorm)) {
            await txn.delete('lamp_statuses', where: 'base_id = ?', whereArgs: [bRaw]);
          }
        }
        final queueRows = await txn.query('sync_queue', columns: ['id', 'base_id']);
        for (final row in queueRows) {
          final bRaw = (row['base_id']?.toString() ?? '').trim();
          final bLow = bRaw.toLowerCase();
          final bNorm = IdUtils.normalizeRaw(bRaw).toLowerCase();
          if (keys.contains(bLow) || keys.contains(bNorm)) {
            await txn.delete('sync_queue', where: 'id = ?', whereArgs: [row['id']]);
          }
        }
      }
    });
  }

  Future<void> deletePinsForPdf(String pdfName) async {
    final db = await database;
    final clean = pdfName.trim();
    if (clean.isEmpty) return;
    await db.delete(
      'lamp_pins',
      where: 'LOWER(pdf_name) = ?',
      whereArgs: [clean.toLowerCase()],
    );
  }

  Future<void> deleteManualPin(String rawId, String pdfName, int pageIndex) async {
    final db = await database;
    await db.delete(
      'lamp_pins',
      where: 'LOWER(raw_id) = ? AND LOWER(pdf_name) = ? AND page_index = ? AND is_manual_pin = 1',
      whereArgs: [rawId.toLowerCase(), pdfName.toLowerCase(), pageIndex],
    );
  }

  Future<void> deleteManualPinById(int? pinId, String rawId, String pdfName, int pageIndex) async {
    final db = await database;
    if (pinId != null) {
      final deleted = await db.delete(
        'lamp_pins',
        where: 'id = ? AND is_manual_pin = 1',
        whereArgs: [pinId],
      );
      if (deleted > 0) return;
    }
    await deleteManualPin(rawId, pdfName, pageIndex);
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


  Future<Directory> _backupsDir() async {
    final dbPath = await getDatabasesPath();
    final dir = Directory(join(dbPath, 'db_backups'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File?> createBackupSnapshot({String tag = 'daily', int keepLast = 14}) async {
    final dbPath = await getDatabasesPath();
    final activePath = join(dbPath, 'lampy_audyt_v5.db');
    final activeFile = File(activePath);
    if (!await activeFile.exists()) return null;

    if (_database != null && _database!.isOpen) {
      await _database!.close();
      _database = null;
    }

    final backupsDir = await _backupsDir();
    final now = DateTime.now();
    final datePart = '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final timePart = '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
    final cleanTag = tag.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    final outFile = File(join(backupsDir.path, 'lampy_audyt_${datePart}_${timePart}_$cleanTag.db'));

    await activeFile.copy(outFile.path);

    final files = backupsDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.db'))
        .toList()
      ..sort((a, b) => b.path.compareTo(a.path));

    if (files.length > keepLast) {
      for (final oldFile in files.sublist(keepLast)) {
        try {
          await oldFile.delete();
        } catch (_) {}
      }
    }

    return outFile;
  }

  Future<void> runDailySnapshotIfNeeded({int keepLast = 14}) async {
    final backupsDir = await _backupsDir();
    final now = DateTime.now();
    final todayPrefix = 'lampy_audyt_${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}_';
    final alreadyToday = backupsDir
        .listSync()
        .whereType<File>()
        .any((f) => basename(f.path).startsWith(todayPrefix));
    if (!alreadyToday) {
      await createBackupSnapshot(tag: 'daily', keepLast: keepLast);
    }
  }

  Future<List<File>> listBackupSnapshots() async {
    final backupsDir = await _backupsDir();
    if (!await backupsDir.exists()) return const [];
    final files = backupsDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.db'))
        .toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    return files;
  }

  Future<void> restoreFromSnapshot(File snapshotFile) async {
    if (!await snapshotFile.exists()) {
      throw Exception('Plik kopii zapasowej nie istnieje.');
    }
    await createBackupSnapshot(tag: 'pre_restore', keepLast: 14);
    if (_database != null && _database!.isOpen) {
      await _database!.close();
      _database = null;
    }
    final dbPath = await getDatabasesPath();
    final activePath = join(dbPath, 'lampy_audyt_v5.db');
    await snapshotFile.copy(activePath);
    await database;
  }

  Future<List<LampPin>> findAllPinsByPartialId(String query) async {
    final cleanNorm = query.trim().toUpperCase().replaceAll(RegExp(r'[^0-9A-Z]'), '');
    if (cleanNorm.isEmpty) return const [];

    final db = await database;
    final pinRows = await db.query('lamp_pins');
    final statuses = await getAllStatusesMap();
    final statusList = statuses.values.toList();
    final byNumber = <String, List<LampStatus>>{};
    for (final s in statusList) {
      byNumber.putIfAbsent(IdUtils.normalizeRaw(s.baseId), () => []).add(s);
    }

    final Map<String, LampPin> uniqueByKey = {};
    for (final r in pinRows) {
      final pin = LampPin.fromMap(r);
      final rawNorm = pin.rawId.toUpperCase().replaceAll(RegExp(r'[^0-9A-Z]'), '');
      final curNorm = pin.currentId.toUpperCase().replaceAll(RegExp(r'[^0-9A-Z]'), '');
      // Status należy do ramki tylko po IDL albo gdy numer ma jeden jedyny wiersz.
      final same = byNumber[IdUtils.normalizeRaw(pin.rawId)];
      final st = pin.idl.trim().isNotEmpty
          ? statuses['idl:${pin.idl.trim().toLowerCase()}']
          : (same != null && same.length == 1 ? same.first : null);
      if (!pin.isManualPin && isFieldReplaced(pin, statusList)) continue;
      final actualNorm = (st?.actualId ?? '').toUpperCase().replaceAll(RegExp(r'[^0-9A-Z]'), '');

      // Pełny numer lub jego końcówka (np. ostatni blok). Środek i początek się nie liczą.
      final matched = rawNorm.endsWith(cleanNorm) ||
          curNorm.endsWith(cleanNorm) ||
          actualNorm.endsWith(cleanNorm);

      if (matched) {
        final key = pin.id != null
            ? 'id:${pin.id}'
            : '${pin.pdfName.toLowerCase()}|${pin.pageIndex}|${pin.rawId.toLowerCase()}|${pin.x0.toStringAsFixed(1)}|${pin.y0.toStringAsFixed(1)}';
        uniqueByKey.putIfAbsent(key, () => pin);
      }
    }

    final result = uniqueByKey.values.toList();
    result.sort((a, b) {
      final aRaw = a.rawId.toUpperCase().replaceAll(RegExp(r'[^0-9A-Z]'), '');
      final bRaw = b.rawId.toUpperCase().replaceAll(RegExp(r'[^0-9A-Z]'), '');
      final aSuffix = aRaw.endsWith(cleanNorm) ? 0 : 1;
      final bSuffix = bRaw.endsWith(cleanNorm) ? 0 : 1;
      if (aSuffix != bSuffix) return aSuffix.compareTo(bSuffix);
      final pdfCmp = a.pdfName.compareTo(b.pdfName);
      if (pdfCmp != 0) return pdfCmp;
      final pageCmp = a.pageIndex.compareTo(b.pageIndex);
      if (pageCmp != 0) return pageCmp;
      return a.rawId.compareTo(b.rawId);
    });
    return result;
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
          : '${pin.pdfName.toLowerCase()}|${pin.pageIndex}|${pin.rawId.toLowerCase()}|${pin.x0.toStringAsFixed(1)}|${pin.y0.toStringAsFixed(1)}';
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
      final cleanIdl = c.idl.trim().toLowerCase();
      final st = cleanIdl.isNotEmpty
          ? (statuses['idl:$cleanIdl'] ?? statuses[c.rawId.trim().toLowerCase()])
          : statuses[c.rawId.trim().toLowerCase()];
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
    // Wpis z IDL zastępuje dawny wpis tego numeru zapisany bez IDL.
    if (status.idl.trim().isNotEmpty) {
      await db.delete('lamp_statuses',
          where: 'skey = ?', whereArgs: [statusKey('', status.baseId)]);
    }
    await db.insert(
      'lamp_statuses',
      {...status.toMap(), 'skey': statusKey(status.idl, status.baseId)},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<LampStatusMap> getAllStatusesMap() async {
    final db = await database;
    final rows = await db.query('lamp_statuses');
    final LampStatusMap map = {};
    for (final r in rows) {
      final s = LampStatus.fromMap(r);
      final idlKey = s.idl.trim().toLowerCase();
      if (idlKey.isNotEmpty) {
        map['idl:$idlKey'] = s;
      }
    }
    for (final r in rows) {
      final s = LampStatus.fromMap(r);
      final idlKey = s.idl.trim().toLowerCase();
      final baseKey = s.baseId.trim().toLowerCase();
      if (baseKey.isNotEmpty && idlKey.isEmpty) {
        map.putIfAbsent(baseKey, () => s);
      }
    }
    return map;
  }

  // --- SYNC QUEUE ---
  Future<int> enqueueAction(SyncQueueItem item) async {
    GoogleSyncService.instance.notifyHighPriorityTextQueued();
    final db = await database;
    final cleanIdl = item.idl.trim().toLowerCase();
    final cleanBase = item.baseId.trim().toLowerCase();
    final cleanActual = item.actualId.trim().toLowerCase();
    final lookupKey = cleanIdl.isNotEmpty
        ? cleanIdl
        : (cleanActual.isNotEmpty ? cleanActual : cleanBase);
    if (lookupKey.isNotEmpty) {
      final whereClause = cleanIdl.isNotEmpty
          ? "synced = 0 AND LOWER(TRIM(COALESCE(idl, ''))) = ?"
          : (cleanActual.isNotEmpty
              ? "synced = 0 AND (LOWER(TRIM(COALESCE(actual_id, ''))) = ? OR LOWER(TRIM(base_id)) = ?)"
              : "synced = 0 AND LOWER(TRIM(base_id)) = ?");
      // Wpis bez IDL nie może dołączyć do wpisu konkretnej oprawy.
      final guard = cleanIdl.isNotEmpty ? '' : " AND COALESCE(idl, '') = ''";
      final whereArgs = cleanIdl.isNotEmpty
          ? [cleanIdl]
          : (cleanActual.isNotEmpty ? [cleanActual, cleanBase] : [cleanBase]);
      final existing = await db.query(
        'sync_queue',
        where: "($whereClause)$guard AND COALESCE(comment, '') NOT LIKE '%SET_COORDS%'",
        whereArgs: whereArgs,
        orderBy: 'id DESC',
        limit: 1,
      );
      if (existing.isNotEmpty) {
        final existingId = existing.first['id'] as int;
        final prevRow = existing.first;
        final map = item.toMap()..remove('id');
        // Zachowaj najpełniejsze dane z poprzedniego niezsynchronizowanego wpisu dla tego samego IDL
        final prevModel = (prevRow['lamp_model'] as String? ?? '').trim();
        final nextModel = (map['lamp_model'] as String? ?? '').trim();
        if (nextModel.isEmpty && prevModel.isNotEmpty) map['lamp_model'] = prevModel;
        final prevBat = (prevRow['has_battery'] as int? ?? 0) == 1;
        if ((map['has_battery'] as int? ?? 0) == 0 && prevBat) {
          map['has_battery'] = 1;
          if ((map['battery_capacity'] as String? ?? '').trim().isEmpty) {
            map['battery_capacity'] = prevRow['battery_capacity'];
          }
          if ((map['battery_tech'] as String? ?? '').trim().isEmpty) {
            map['battery_tech'] = prevRow['battery_tech'];
          }
        }
        final prevMod = (prevRow['has_module'] as int? ?? 0) == 1;
        if ((map['has_module'] as int? ?? 0) == 0 && prevMod) {
          map['has_module'] = 1;
          if ((map['module_spec'] as String? ?? '').trim().isEmpty) {
            map['module_spec'] = prevRow['module_spec'];
          }
        }
        await db.update('sync_queue', map, where: 'id = ?', whereArgs: [existingId]);
        return existingId;
      }
    }
    return await db.insert('sync_queue', item.toMap());
  }

  Future<int> getPendingQueueCount() async {
    final db = await database;
    final res = await db.rawQuery('SELECT COUNT(*) AS cnt FROM sync_queue WHERE synced = 0');
    if (res.isEmpty) return 0;
    return (res.first['cnt'] as int?) ?? 0;
  }

  Future<void> deleteQueueItemById(int id) async {
    final db = await database;
    await db.delete('sync_queue', where: 'id = ?', whereArgs: [id]);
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

  Future<void> cancelPendingCoordUpdatesForLamp(String baseId, {String? pdfName, String idl = ''}) async {
    final db = await database;
    final normTarget = IdUtils.normalizeRaw(baseId).toLowerCase();
    if (normTarget.isEmpty) return;
    final rows = await db.query('sync_queue', where: 'synced = 0');
    final cleanPdf = (pdfName ?? '').trim().toLowerCase();
    for (final r in rows) {
      final id = r['id'] as int?;
      if (id == null) continue;
      final qBase = (r['base_id'] ?? '').toString();
      final qIdl = (r['idl'] ?? '').toString().trim();
      if (idl.isNotEmpty && qIdl.isNotEmpty && qIdl != idl) continue;
      if (IdUtils.normalizeRaw(qBase).toLowerCase() != normTarget) continue;
      final comment = (r['comment'] ?? '').toString();
      if (comment.trim().startsWith('__CLEAR_COORD__:')) continue;
      final hasReloc = (r['has_relocated_coords'] ?? 0) == 1;
      final coordsEntry = (r['coords_entry'] ?? '').toString().trim();
      final qPdf = (r['pdf_name'] ?? '').toString().trim().toLowerCase();
      if (hasReloc || coordsEntry.isNotEmpty) {
        if (cleanPdf.isEmpty || qPdf.isEmpty || qPdf == cleanPdf) {
          await db.update(
            'sync_queue',
            {
              'has_relocated_coords': 0,
              'coords_entry': '',
              'append_coords': 0,
            },
            where: 'id = ?',
            whereArgs: [id],
          );
        }
      }
    }
  }

  Future<void> markQueueItemSynced(int id) async {
    final db = await database;
    await db.update('sync_queue', {'synced': 1}, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> markQueueItemVerified(int id, String verifiedAt) async {
    final db = await database;
    try {
      await db.update(
        'sync_queue',
        {'synced': 1, 'verified_at': verifiedAt, 'last_error': ''},
        where: 'id = ?',
        whereArgs: [id],
      );
    } catch (_) {
      try {
        await _ensureSyncQueueDiagnosticsColumns(db);
        await db.update(
          'sync_queue',
          {'synced': 1, 'verified_at': verifiedAt, 'last_error': ''},
          where: 'id = ?',
          whereArgs: [id],
        );
      } catch (_) {
        await db.update(
          'sync_queue',
          {'synced': 1},
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    }
  }

  Future<void> recordQueueAttemptError(int id, String error, String attemptAt) async {
    final db = await database;
    final trimmedErr = error.length > 500 ? error.substring(0, 500) : error;
    try {
      await db.rawUpdate(
        '''
        UPDATE sync_queue
        SET attempts = COALESCE(attempts, 0) + 1,
            last_error = ?,
            last_attempt_at = ?
        WHERE id = ?
        ''',
        [trimmedErr, attemptAt, id],
      );
    } catch (_) {
      try {
        await _ensureSyncQueueDiagnosticsColumns(db);
        await db.rawUpdate(
          '''
          UPDATE sync_queue
          SET attempts = COALESCE(attempts, 0) + 1,
              last_error = ?,
              last_attempt_at = ?
          WHERE id = ?
          ''',
          [trimmedErr, attemptAt, id],
        );
      } catch (_) {
        // Nie blokuj kolejki, jeśli schemat bazy na urządzeniu nie przyjmuje kolumn diagnostycznych.
      }
    }
  }

  Future<int> getFailedQueueCount() async {
    final db = await database;
    final res = await db.rawQuery(
      "SELECT COUNT(*) AS cnt FROM sync_queue WHERE synced = 0 AND COALESCE(last_error, '') != ''",
    );
    if (res.isEmpty) return 0;
    return (res.first['cnt'] as int?) ?? 0;
  }

  Future<void> markPinManualLock(int pinId, {int? movedAtMs, bool locked = true}) async {
    final db = await database;
    await db.update(
      'lamp_pins',
      {
        'manual_locked': locked ? 1 : 0,
        'moved_at_ms': movedAtMs ?? DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [pinId],
    );
  }

  Future<void> setPinDeletedByUser(int pinId, {bool deleted = true}) async {
    final db = await database;
    await db.update(
      'lamp_pins',
      {'deleted_by_user': deleted ? 1 : 0},
      where: 'id = ?',
      whereArgs: [pinId],
    );
  }

  Future<void> markStatusControl({
    required String baseId,
    required int updatedAtMs,
    String? updatedBy,
    int dirtyLocal = 1,
    int hasConflict = 0,
  }) async {
    final db = await database;
    final clean = baseId.trim();
    if (clean.isEmpty) return;
    await db.update(
      'lamp_statuses',
      {
        'updated_at_ms': updatedAtMs,
        if (updatedBy != null) 'updated_by': updatedBy,
        'dirty_local': dirtyLocal,
        'has_conflict': hasConflict,
      },
      where: 'LOWER(base_id) = ?',
      whereArgs: [clean.toLowerCase()],
    );
  }

  /// Last-Write-Wins helper: zwraca true, jeśli zdalny rekord ma nowszy timestamp.
  bool shouldApplyRemoteLww({
    required int? remoteUpdatedAtMs,
    required int? localUpdatedAtMs,
    bool dirtyLocal = false,
  }) {
    if (remoteUpdatedAtMs == null) return false;
    if (localUpdatedAtMs == null) return !dirtyLocal;
    return remoteUpdatedAtMs > localUpdatedAtMs;
  }

  Future<List<Map<String, dynamic>>> getQueueDiagnostics({int limit = 40}) async {
    final db = await database;
    return await db.query(
      'sync_queue',
      orderBy: 'synced ASC, id DESC',
      limit: limit,
    );
  }
}
