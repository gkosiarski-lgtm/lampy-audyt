import 'package:flutter_test/flutter_test.dart';
import 'package:lampy_audyt/models/lamp_record.dart';

SyncQueueItem _mergeDeleteIntoPrevious(SyncQueueItem prev, SyncQueueItem q) {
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

  return SyncQueueItem(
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
}

void main() {
  test('usunięcie oprawy zeruje daty baterii i modułu oraz zachowuje autora', () {
    final prev = SyncQueueItem(
      id: 1,
      idl: 'IDL-42',
      baseId: 'E-01/04',
      actualId: 'E-01/04',
      hasBattery: true,
      batteryCapacity: '2Ah',
      batteryTech: 'LiFePO4',
      hasModule: true,
      moduleSpec: 'MOD-1',
      isDeleted: false,
      deletedAt: '',
      comment: '',
      author: 'jan.kowalski@example.com',
      photoLocalPath: '/tmp/bat.jpg',
      photoFileName: 'bat.jpg',
      photoTakenAt: '2026-12-20 10:00',
      modulePhotoLocalPath: '/tmp/mod.jpg',
      modulePhotoFileName: 'mod.jpg',
      modulePhotoTakenAt: '2026-12-20 10:05',
      isOutOfBase: false,
      coordsEntry: 'E-01:100,200',
      pdfName: 'E-01.pdf',
      pageIndex: 0,
      createdAt: '2026-12-20T10:05:00',
    );

    final deleteAction = SyncQueueItem(
      id: 2,
      idl: 'IDL-42',
      baseId: 'E-01/04',
      actualId: 'E-01/04',
      hasBattery: true,
      batteryCapacity: '2Ah',
      batteryTech: 'LiFePO4',
      hasModule: true,
      moduleSpec: 'MOD-1',
      isDeleted: true,
      deletedAt: '2026-12-23 21:00',
      comment: '',
      author: '',
      photoLocalPath: '',
      photoFileName: '',
      photoTakenAt: '2026-12-23 21:00',
      modulePhotoLocalPath: '',
      modulePhotoFileName: '',
      modulePhotoTakenAt: '2026-12-23 21:00',
      isOutOfBase: false,
      coordsEntry: '',
      pdfName: 'E-01.pdf',
      pageIndex: 0,
      createdAt: '2026-12-23T21:00:00',
    );

    final merged = _mergeDeleteIntoPrevious(prev, deleteAction);

    expect(merged.isDeleted, isTrue);
    expect(merged.deletedAt, equals('2026-12-23 21:00'));
    expect(merged.hasBattery, isFalse);
    expect(merged.hasModule, isFalse);
    expect(merged.photoTakenAt, isEmpty);
    expect(merged.modulePhotoTakenAt, isEmpty);
    expect(merged.comment, contains('__CLEAR_BAT__'));
    expect(merged.comment, contains('__CLEAR_MOD__'));
    expect(merged.author, equals('jan.kowalski@example.com'));
  });
}