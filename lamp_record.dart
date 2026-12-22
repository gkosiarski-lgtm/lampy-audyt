class LampPin {
  final int? id;
  final String pdfName;
  final int pageIndex; // 0-based
  final String rawId; // oryginalny tekst na PDF (kolumna Stary numer (czerwony))
  final String currentId; // aktualny numer z natury (kolumna Aktualny numer)
  final String detectedModel; // wykryty model oprawy z rzutu PDF (np. q1, q2, q5)
  final double x0;
  final double y0;
  final double x1;
  final double y1;
  final double pageWidth;
  final double pageHeight;
  final bool isManualPin;
  final String idl;

  LampPin({
    this.id,
    required this.pdfName,
    required this.pageIndex,
    required this.rawId,
    required this.currentId,
    this.detectedModel = '',
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
    required this.pageWidth,
    required this.pageHeight,
    this.isManualPin = false,
    this.idl = '',
  });

  double get centerX => (x0 + x1) / 2.0;
  double get centerY => (y0 + y1) / 2.0;

  String get displayId {
    final cur = currentId.trim();
    if (cur.isNotEmpty &&
        cur.toLowerCase() != 'brak' &&
        !cur.toLowerCase().startsWith('brak-nowa')) {
      return cur;
    }
    return rawId.trim();
  }

  LampPin copyWith({
    int? id,
    String? pdfName,
    int? pageIndex,
    String? rawId,
    String? currentId,
    String? detectedModel,
    double? x0,
    double? y0,
    double? x1,
    double? y1,
    double? pageWidth,
    double? pageHeight,
    bool? isManualPin,
    String? idl,
  }) {
    return LampPin(
      id: id ?? this.id,
      pdfName: pdfName ?? this.pdfName,
      pageIndex: pageIndex ?? this.pageIndex,
      rawId: rawId ?? this.rawId,
      currentId: currentId ?? this.currentId,
      detectedModel: detectedModel ?? this.detectedModel,
      x0: x0 ?? this.x0,
      y0: y0 ?? this.y0,
      x1: x1 ?? this.x1,
      y1: y1 ?? this.y1,
      pageWidth: pageWidth ?? this.pageWidth,
      pageHeight: pageHeight ?? this.pageHeight,
      isManualPin: isManualPin ?? this.isManualPin,
      idl: idl ?? this.idl,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'pdf_name': pdfName,
        'page_index': pageIndex,
        'raw_id': rawId,
        'current_id': currentId,
        'detected_model': detectedModel,
        'x0': x0,
        'y0': y0,
        'x1': x1,
        'y1': y1,
        'page_width': pageWidth,
        'page_height': pageHeight,
        'is_manual_pin': isManualPin ? 1 : 0,
        'idl': idl,
      };

  factory LampPin.fromMap(Map<String, dynamic> m) => LampPin(
        id: m['id'] as int?,
        pdfName: m['pdf_name'] as String,
        pageIndex: m['page_index'] as int,
        rawId: m['raw_id'] as String,
        currentId: (m['current_id'] as String?) ?? '',
        detectedModel: (m['detected_model'] as String?) ?? '',
        x0: (m['x0'] as num).toDouble(),
        y0: (m['y0'] as num).toDouble(),
        x1: (m['x1'] as num).toDouble(),
        y1: (m['y1'] as num).toDouble(),
        pageWidth: (m['page_width'] as num).toDouble(),
        pageHeight: (m['page_height'] as num).toDouble(),
        isManualPin: (m['is_manual_pin'] as int? ?? 0) == 1,
        idl: (m['idl'] as String?) ?? '',
      );
}

class LampStatus {
  final String idl; // unikalny klucz wiersza w arkuszu (np. 00001-99999)
  final String baseId; // klucz z kolumny Stary numer (czerwony) lub ID dla nowej oprawy
  final String actualId; // kolumna Aktualny numer
  final String lampModel; // kolumna Model Oprawy (np. q1, q2, q5)
  final bool hasBattery;
  final String batteryCapacity;
  final String batteryTech;
  final bool hasModule;
  final String moduleSpec;
  final bool isDeleted;
  final String deletedAt; // kolumna lampy usunięte
  final String comment; // kolumna Uwagi
  final String author; // kolumna Autor
  final String photoLocalPath;
  final String photoDriveUrl; // kolumna Weryfikacja zdjęciowa
  final String modulePhotoLocalPath;
  final String modulePhotoDriveUrl; // kolumna Zdjęcie modułu
  final String updatedAt;
  final bool isOutOfBase;
  final bool hasRelocatedCoords;
  final String coordsRaw; // kolumna współrzędne PDF
  final String pdfName; // kolumna Nazwa rysunku
  final int pageIndex;
  final double? pinX;
  final double? pinY;

  LampStatus({
    this.idl = '',
    required this.baseId,
    this.actualId = '',
    this.lampModel = '',
    this.hasBattery = false,
    this.batteryCapacity = '',
    this.batteryTech = '',
    this.hasModule = false,
    this.moduleSpec = '',
    this.isDeleted = false,
    this.deletedAt = '',
    this.comment = '',
    this.author = '',
    this.photoLocalPath = '',
    this.photoDriveUrl = '',
    this.modulePhotoLocalPath = '',
    this.modulePhotoDriveUrl = '',
    this.updatedAt = '',
    this.isOutOfBase = false,
    this.hasRelocatedCoords = false,
    this.coordsRaw = '',
    this.pdfName = '',
    this.pageIndex = 0,
    this.pinX,
    this.pinY,
  });

  String get visualType {
    if (isDeleted) return 'DELETED';
    if (hasBattery) return 'BAT';
    if (hasModule) return 'MOD';
    if (comment.trim().isNotEmpty) return 'COMMENT_ONLY';
    return 'NONE';
  }

  Map<String, dynamic> toMap() => {
        'idl': idl,
      'base_id': baseId,
        'actual_id': actualId,
        'lamp_model': lampModel,
        'has_battery': hasBattery ? 1 : 0,
        'battery_capacity': batteryCapacity,
        'battery_tech': batteryTech,
        'has_module': hasModule ? 1 : 0,
        'module_spec': moduleSpec,
        'is_deleted': isDeleted ? 1 : 0,
        'deleted_at': deletedAt,
        'comment': comment,
        'author': author,
        'photo_local_path': photoLocalPath,
        'photo_drive_url': photoDriveUrl,
        'module_photo_local_path': modulePhotoLocalPath,
        'module_photo_drive_url': modulePhotoDriveUrl,
        'updated_at': updatedAt,
        'is_out_of_base': isOutOfBase ? 1 : 0,
        'has_relocated_coords': hasRelocatedCoords ? 1 : 0,
        'coords_raw': coordsRaw,
        'pdf_name': pdfName,
        'page_index': pageIndex,
        'pin_x': pinX,
        'pin_y': pinY,
      };

  factory LampStatus.fromMap(Map<String, dynamic> m) => LampStatus(
        idl: (m['idl'] as String?) ?? '',
        baseId: m['base_id'] as String,
        actualId: (m['actual_id'] as String?) ?? '',
        lampModel: (m['lamp_model'] as String?) ?? '',
        hasBattery: (m['has_battery'] as int? ?? 0) == 1,
        batteryCapacity: (m['battery_capacity'] as String?) ?? '',
        batteryTech: (m['battery_tech'] as String?) ?? '',
        hasModule: (m['has_module'] as int? ?? 0) == 1,
        moduleSpec: (m['module_spec'] as String?) ?? '',
        isDeleted: (m['is_deleted'] as int? ?? 0) == 1,
        deletedAt: (m['deleted_at'] as String?) ?? '',
        comment: (m['comment'] as String?) ?? '',
        author: (m['author'] as String?) ?? '',
        photoLocalPath: (m['photo_local_path'] as String?) ?? '',
        photoDriveUrl: (m['photo_drive_url'] as String?) ?? '',
        modulePhotoLocalPath: (m['module_photo_local_path'] as String?) ?? '',
        modulePhotoDriveUrl: (m['module_photo_drive_url'] as String?) ?? '',
        updatedAt: (m['updated_at'] as String?) ?? '',
        isOutOfBase: (m['is_out_of_base'] as int? ?? 0) == 1,
        hasRelocatedCoords: (m['has_relocated_coords'] as int? ?? 0) == 1,
        coordsRaw: (m['coords_raw'] as String?) ?? '',
        pdfName: (m['pdf_name'] as String?) ?? '',
        pageIndex: (m['page_index'] as int?) ?? 0,
        pinX: (m['pin_x'] as num?)?.toDouble(),
        pinY: (m['pin_y'] as num?)?.toDouble(),
      );
}

class SyncQueueItem {
  final int? id;
  final String idl;
  final String baseId;
  final String actualId;
  final String lampModel;
  final bool hasBattery;
  final String batteryCapacity;
  final String batteryTech;
  final bool hasModule;
  final String moduleSpec;
  final bool isDeleted;
  final String deletedAt;
  final String comment;
  final String author;
  final String photoLocalPath;
  final String photoFileName;
  final String photoTakenAt;
  final String existingPhotoDriveUrl;
  final String modulePhotoLocalPath;
  final String modulePhotoFileName;
  final String modulePhotoTakenAt;
  final String existingModulePhotoDriveUrl;
  final bool isOutOfBase;
  final bool hasRelocatedCoords;
  final String coordsEntry;
  final bool appendCoords;
  final bool addNewExcelRow;
  final String pdfName;
  final int pageIndex;
  final double? pinX;
  final double? pinY;
  final String createdAt;
  final int synced;

  SyncQueueItem({
    this.id,
    this.idl = '',
    required this.baseId,
    required this.actualId,
    this.lampModel = '',
    required this.hasBattery,
    required this.batteryCapacity,
    this.batteryTech = '',
    required this.hasModule,
    this.moduleSpec = '',
    this.isDeleted = false,
    this.deletedAt = '',
    required this.comment,
    required this.author,
    required this.photoLocalPath,
    required this.photoFileName,
    this.photoTakenAt = '',
    this.existingPhotoDriveUrl = '',
    this.modulePhotoLocalPath = '',
    this.modulePhotoFileName = '',
    this.modulePhotoTakenAt = '',
    this.existingModulePhotoDriveUrl = '',
    required this.isOutOfBase,
    this.hasRelocatedCoords = false,
    this.coordsEntry = '',
    this.appendCoords = false,
    this.addNewExcelRow = false,
    required this.pdfName,
    required this.pageIndex,
    this.pinX,
    this.pinY,
    required this.createdAt,
    this.synced = 0,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'idl': idl,
        'base_id': baseId,
        'actual_id': actualId,
        'lamp_model': lampModel,
        'has_battery': hasBattery ? 1 : 0,
        'battery_capacity': batteryCapacity,
        'battery_tech': batteryTech,
        'has_module': hasModule ? 1 : 0,
        'module_spec': moduleSpec,
        'is_deleted': isDeleted ? 1 : 0,
        'deleted_at': deletedAt,
        'comment': comment,
        'author': author,
        'photo_local_path': photoLocalPath,
        'photo_file_name': photoFileName,
        'photo_taken_at': photoTakenAt,
        'existing_photo_drive_url': existingPhotoDriveUrl,
        'module_photo_local_path': modulePhotoLocalPath,
        'module_photo_file_name': modulePhotoFileName,
        'module_photo_taken_at': modulePhotoTakenAt,
        'existing_module_photo_drive_url': existingModulePhotoDriveUrl,
        'is_out_of_base': isOutOfBase ? 1 : 0,
        'has_relocated_coords': hasRelocatedCoords ? 1 : 0,
        'coords_entry': coordsEntry,
        'append_coords': appendCoords ? 1 : 0,
        'add_new_excel_row': addNewExcelRow ? 1 : 0,
        'pdf_name': pdfName,
        'page_index': pageIndex,
        'pin_x': pinX,
        'pin_y': pinY,
        'created_at': createdAt,
        'synced': synced,
      };

  factory SyncQueueItem.fromMap(Map<String, dynamic> m) => SyncQueueItem(
        id: m['id'] as int?,
        idl: (m['idl'] as String?) ?? '',
        baseId: m['base_id'] as String,
        actualId: (m['actual_id'] as String?) ?? '',
        lampModel: (m['lamp_model'] as String?) ?? '',
        hasBattery: (m['has_battery'] as int? ?? 0) == 1,
        batteryCapacity: (m['battery_capacity'] as String?) ?? '',
        batteryTech: (m['battery_tech'] as String?) ?? '',
        hasModule: (m['has_module'] as int? ?? 0) == 1,
        moduleSpec: (m['module_spec'] as String?) ?? '',
        isDeleted: (m['is_deleted'] as int? ?? 0) == 1,
        deletedAt: (m['deleted_at'] as String?) ?? '',
        comment: (m['comment'] as String?) ?? '',
        author: (m['author'] as String?) ?? '',
        photoLocalPath: (m['photo_local_path'] as String?) ?? '',
        photoFileName: (m['photo_file_name'] as String?) ?? '',
        photoTakenAt: (m['photo_taken_at'] as String?) ?? '',
        existingPhotoDriveUrl: (m['existing_photo_drive_url'] as String?) ?? '',
        modulePhotoLocalPath: (m['module_photo_local_path'] as String?) ?? '',
        modulePhotoFileName: (m['module_photo_file_name'] as String?) ?? '',
        modulePhotoTakenAt: (m['module_photo_taken_at'] as String?) ?? '',
        existingModulePhotoDriveUrl: (m['existing_module_photo_drive_url'] as String?) ?? '',
        isOutOfBase: (m['is_out_of_base'] as int? ?? 0) == 1,
        hasRelocatedCoords: (m['has_relocated_coords'] as int? ?? 0) == 1,
        coordsEntry: (m['coords_entry'] as String?) ?? '',
        appendCoords: (m['append_coords'] as int? ?? 0) == 1,
        addNewExcelRow: (m['add_new_excel_row'] as int? ?? 0) == 1,
        pdfName: (m['pdf_name'] as String?) ?? '',
        pageIndex: (m['page_index'] as int?) ?? 0,
        pinX: (m['pin_x'] as num?)?.toDouble(),
        pinY: (m['pin_y'] as num?)?.toDouble(),
        createdAt: (m['created_at'] as String?) ?? '',
        synced: (m['synced'] as int?) ?? 0,
      );
}
