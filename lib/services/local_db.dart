import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import '../models/lamp_record.dart';

class LocalDb {
  static final LocalDb instance = LocalDb._init();
  static Database? _database;

  LocalDb._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDB('lampy_audyt_v1.db');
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
        has_module INTEGER NOT NULL DEFAULT 0,
        comment TEXT,
        author TEXT,
        photo_local_path TEXT,
        photo_drive_url TEXT,
        updated_at TEXT,
        is_out_of_base INTEGER NOT NULL DEFAULT 0,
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
        has_module INTEGER NOT NULL DEFAULT 0,
        comment TEXT,
        author TEXT,
        photo_local_path TEXT,
        photo_file_name TEXT,
        is_out_of_base INTEGER NOT NULL DEFAULT 0,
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
      for (final p in pins) {
        await txn.insert('lamp_pins', p.toMap());
      }
    });
  }

  Future<void> insertOrUpdateManualPin(LampPin pin) async {
    final db = await database;
    final existing = await db.query(
      'lamp_pins',
      where: 'LOWER(raw_id) = ? OR LOWER(current_id) = ?',
      whereArgs: [pin.rawId.toLowerCase(), pin.rawId.toLowerCase()],
    );
    if (existing.isEmpty) {
      await db.insert('lamp_pins', pin.toMap());
    }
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

  Future<LampPin?> findPinByAnyId(String idQuery) async {
    final db = await database;
    final q = idQuery.trim().toLowerCase();
    final rows = await db.query(
      'lamp_pins',
      where: 'LOWER(raw_id) = ? OR LOWER(current_id) = ?',
      whereArgs: [q, q],
      limit: 1,
    );
    if (rows.isNotEmpty) return LampPin.fromMap(rows.first);
    return null;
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

  Future<Map<String, LampStatus>> getAllStatusesMap() async {
    final db = await database;
    final rows = await db.query('lamp_statuses');
    final map = <String, LampStatus>{};
    for (final r in rows) {
      final s = LampStatus.fromMap(r);
      map[s.baseId.toLowerCase()] = s;
      if (s.actualId.isNotEmpty) {
        map[s.actualId.toLowerCase()] = s;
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
