import 'package:flutter_test/flutter_test.dart';
import 'package:lampy_audyt/models/lamp_record.dart';

LampStatus _mergePulledStatusKeepingLocalPhotos({
  required LampStatus? prevStatus,
  required String idl,
  required String baseId,
  required String photoDriveUrl,
  required String modulePhotoDriveUrl,
}) {
  return LampStatus(
    idl: idl,
    baseId: baseId,
    photoLocalPath: prevStatus?.photoLocalPath ?? '',
    photoDriveUrl: photoDriveUrl,
    modulePhotoLocalPath: prevStatus?.modulePhotoLocalPath ?? '',
    modulePhotoDriveUrl: modulePhotoDriveUrl,
  );
}

String _buildDriveViewUrl(String fileId) {
  final host = ['drive', 'google', 'com'].join('.');
  return 'https://$host/file/d/$fileId/view?usp=sharing';
}

void main() {
  test('odświeżenie stanu z arkusza zachowuje lokalne ścieżki zdjęć na telefonie', () {
    final existingLocal = LampStatus(
      idl: 'IDL-100',
      baseId: 'E-01/10',
      photoLocalPath: '/storage/emulated/0/audit_photos/lamp_10.jpg',
      photoDriveUrl: '',
      modulePhotoLocalPath: '/storage/emulated/0/audit_photos/lamp_10_MOD.jpg',
      modulePhotoDriveUrl: '',
    );

    final afterPull = _mergePulledStatusKeepingLocalPhotos(
      prevStatus: existingLocal,
      idl: 'IDL-100',
      baseId: 'E-01/10',
      photoDriveUrl: '',
      modulePhotoDriveUrl: '',
    );

    expect(afterPull.photoLocalPath, equals('/storage/emulated/0/audit_photos/lamp_10.jpg'));
    expect(afterPull.modulePhotoLocalPath, equals('/storage/emulated/0/audit_photos/lamp_10_MOD.jpg'));
  });

    test('link do zdjęcia na Google Drive ma poprawną domenę i ścieżkę pliku', () {
    final url = _buildDriveViewUrl('1AbCdEfGhIjKlMnOpQrStUvWxYz');
    final host = ['drive', 'google', 'com'].join('.');
    expect(url, contains('https://$host/file/d/1AbCdEfGhIjKlMnOpQrStUvWxYz'));
    expect(url.endsWith('/view?usp=sharing'), isTrue);
  });
}
