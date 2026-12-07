Future<void> _persistDriveSelection(
    SharedPreferences prefs, {
    String? folderName,
    String? photosFolderName,
    String? baseExcelName,
  }) async {
    final folderId = _folderIdCtrl.text.trim();
    final rawPhotosId = _photosFolderIdCtrl.text.trim();
    final photosId = rawPhotosId.isEmpty ? folderId : rawPhotosId;
    final baseExcelId = _baseExcelIdCtrl.text.trim();

    if (rawPhotosId.isEmpty && folderId.isNotEmpty) {
      _photosFolderIdCtrl.text = folderId;
    }

    if (folderName != null) {
      _folderName = folderName;
    } else if (folderId.isEmpty) {
      _folderName = '';
    }

    if (photosFolderName != null) {
      _photosFolderName = photosFolderName;
    } else if (rawPhotosId.isEmpty && _folderName.isNotEmpty) {
      _photosFolderName = _folderName;
    } else if (photosId.isEmpty) {
      _photosFolderName = '';
    }

    if (baseExcelName != null) {
      _baseExcelName = baseExcelName;
    } else if (baseExcelId.isEmpty) {
      _baseExcelName = '';
    }

    await prefs.setString('drive_folder_id', folderId);
    await prefs.setString('drive_folder_name', _folderName);
    await prefs.setString('photos_folder_id', photosId);
    await prefs.setString('photos_folder_name', _photosFolderName);
    await prefs.setString('base_excel_id', baseExcelId);
    await prefs.setString('base_excel_name', _baseExcelName);
  }
