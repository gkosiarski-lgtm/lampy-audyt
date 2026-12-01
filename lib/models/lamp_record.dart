class LampPin {
  final int? id;
  final String pdfName;
  final int pageIndex; // 0-based
  final String rawId; // oryginalny tekst na PDF (kolumna B)
  final String currentId; // aktualny numer z natury (kolumna C)
  final double x0;
  final double y0;
  final double x1;
  final double y1;
  final double pageWidth;
  final double pageHeight;
  final bool isManualPin; // czy dodane ręcznie palcem na mapie

  LampPin({
    this.id,
    required this.pdfName,
    required this.pageIndex,
    required this.rawId,
    required this.currentId,
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
    required this.pageWidth,
    required this.pageHeight,
    this.isManualPin = false,
  });

  String get displayId => currentId.isNotEmpty ? currentId : rawId;

  Map<String, dynamic> toMap() => {
        'id': id,
        'pdf_name': pdfName,
        'page_index': pageIndex,
        'raw_id': rawId,
        'current_id': currentId,
        'x0': x0,
        'y0': y0,
        'x1': x1,
        'y1': y1,
        'page_width': pageWidth,
        'page_height': pageHeight,
        'is_manual_pin': isManualPin ? 1 : 0,
      };

  factory LampPin.fromMap(Map<String, dynamic> m) => LampPin(
        id: m['id'] as int?,
        pdfName: m['pdf_name'] as String,
        pageIndex: m['page_index'] as int,
        rawId: m['raw_id'] as String,
        currentId: (m['current_id'] as String?) ?? '',
        x0: (m['x0'] as num).toDouble(),
        y0: (m['y0'] as num).toDouble(),
        x1: (m['x1'] as num).toDouble(),
        y1: (m['y1'] as num).toDouble(),
        pageWidth: (m['page_width'] as num).toDouble(),
        pageHeight: (m['page_height'] as num).toDouble(),
        isManualPin: (m['is_manual_pin'] as int? ?? 0) == 1,
      );
}

class LampStatus {
  final String baseId; // klucz z kolumny B (lub nowy ID jeśli spoza bazy)
  final String actualId; // kolumna C (jeśli podmieniony)
  final bool hasBattery; // wpis w kolumnach E..H
  final String batteryCapacity; // np. 1500, 2500, 8000
  final bool hasModule; // wpis w kolumnie D
  final String comment; // komentarz
  final String author; // autor (Marcin / Dominik)
  final String photoLocalPath; // lokalne zdjęcie w telefonie
  final String photoDriveUrl; // link Google Drive
  final String updatedAt;
  final bool isOutOfBase;
  final String pdfName;
  final int pageIndex;
  final double? pinX;
  final double? pinY;

  LampStatus({
    required this.baseId,
    this.actualId = '',
    this.hasBattery = false,
    this.batteryCapacity = '',
    this.hasModule = false,
    this.comment = '',
    this.author = '',
    this.photoLocalPath = '',
    this.photoDriveUrl = '',
    this.updatedAt = '',
    this.isOutOfBase = false,
    this.pdfName = '',
    this.pageIndex = 0,
    this.pinX,
    this.pinY,
  });

  /// Status wizualny zgodnie z C_aplikacja_lampy15.py + akcja sam komentarz:
  /// BOTH -> fioletowa ramka + czerwony tekst
  /// BAT -> fioletowa ramka + biały tekst
  /// MOD -> czerwona ramka + biały tekst
  /// COMMENT_ONLY -> żółta/pomarańczowa ramka + czarny tekst
  /// NONE -> brak ramki
  String get visualType {
    if (hasBattery && hasModule) return 'BOTH';
    if (hasBattery) return 'BAT';
    if (hasModule) return 'MOD';
    if (comment.trim().isNotEmpty) return 'COMMENT_ONLY';
    return 'NONE';
  }

  Map<String, dynamic> toMap() => {
        'base_id': baseId,
        'actual_id': actualId,
        'has_battery': hasBattery ? 1 : 0,
        'battery_capacity': batteryCapacity,
        'has_module': hasModule ? 1 : 0,
        'comment': comment,
        'author': author,
        'photo_local_path': photoLocalPath,
        'photo_drive_url': photoDriveUrl,
        'updated_at': updatedAt,
        'is_out_of_base': isOutOfBase ? 1 : 0,
        'pdf_name': pdfName,
        'page_index': pageIndex,
        'pin_x': pinX,
        'pin_y': pinY,
      };

  factory LampStatus.fromMap(Map<String, dynamic> m) => LampStatus(
        baseId: m['base_id'] as String,
        actualId: (m['actual_id'] as String?) ?? '',
        hasBattery: (m['has_battery'] as int? ?? 0) == 1,
        batteryCapacity: (m['battery_capacity'] as String?) ?? '',
        hasModule: (m['has_module'] as int? ?? 0) == 1,
        comment: (m['comment'] as String?) ?? '',
        author: (m['author'] as String?) ?? '',
        photoLocalPath: (m['photo_local_path'] as String?) ?? '',
        photoDriveUrl: (m['photo_drive_url'] as String?) ?? '',
        updatedAt: (m['updated_at'] as String?) ?? '',
        isOutOfBase: (m['is_out_of_base'] as int? ?? 0) == 1,
        pdfName: (m['pdf_name'] as String?) ?? '',
        pageIndex: (m['page_index'] as int?) ?? 0,
        pinX: (m['pin_x'] as num?)?.toDouble(),
        pinY: (m['pin_y'] as num?)?.toDouble(),
      );
}

class SyncQueueItem {
  final int? id;
  final String baseId;
  final String actualId;
  final bool hasBattery;
  final String batteryCapacity;
  final bool hasModule;
  final String comment;
  final String author;
  final String photoLocalPath;
  final String photoFileName;
  final bool isOutOfBase;
  final String pdfName;
  final int pageIndex;
  final double? pinX;
  final double? pinY;
  final String createdAt;
  final int synced; // 0 = oczekuje, 1 = zsynchronizowane

  SyncQueueItem({
    this.id,
    required this.baseId,
    required this.actualId,
    required this.hasBattery,
    required this.batteryCapacity,
    required this.hasModule,
    required this.comment,
    required this.author,
    required this.photoLocalPath,
    required this.photoFileName,
    required this.isOutOfBase,
    required this.pdfName,
    required this.pageIndex,
    this.pinX,
    this.pinY,
    required this.createdAt,
    this.synced = 0,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'base_id': baseId,
        'actual_id': actualId,
        'has_battery': hasBattery ? 1 : 0,
        'battery_capacity': batteryCapacity,
        'has_module': hasModule ? 1 : 0,
        'comment': comment,
        'author': author,
        'photo_local_path': photoLocalPath,
        'photo_file_name': photoFileName,
        'is_out_of_base': isOutOfBase ? 1 : 0,
        'pdf_name': pdfName,
        'page_index': pageIndex,
        'pin_x': pinX,
        'pin_y': pinY,
        'created_at': createdAt,
        'synced': synced,
      };

  factory SyncQueueItem.fromMap(Map<String, dynamic> m) => SyncQueueItem(
        id: m['id'] as int?,
        baseId: m['base_id'] as String,
        actualId: (m['actual_id'] as String?) ?? '',
        hasBattery: (m['has_battery'] as int? ?? 0) == 1,
        batteryCapacity: (m['battery_capacity'] as String?) ?? '',
        hasModule: (m['has_module'] as int? ?? 0) == 1,
        comment: (m['comment'] as String?) ?? '',
        author: (m['author'] as String?) ?? '',
        photoLocalPath: (m['photo_local_path'] as String?) ?? '',
        photoFileName: (m['photo_file_name'] as String?) ?? '',
        isOutOfBase: (m['is_out_of_base'] as int? ?? 0) == 1,
        pdfName: (m['pdf_name'] as String?) ?? '',
        pageIndex: (m['page_index'] as int?) ?? 0,
        pinX: (m['pin_x'] as num?)?.toDouble(),
        pinY: (m['pin_y'] as num?)?.toDouble(),
        createdAt: (m['created_at'] as String?) ?? '',
        synced: (m['synced'] as int?) ?? 0,
      );
}
