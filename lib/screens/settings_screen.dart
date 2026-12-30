import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/google_sync_service.dart';
import '../services/id_utils.dart';
import '../services/local_db.dart';
import '../services/pdf_indexer_service.dart';
import '../services/red_ocr_calibrator_service.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _folderIdCtrl = TextEditingController();
  final _photosFolderIdCtrl = TextEditingController();
  final _baseExcelIdCtrl = TextEditingController();
  final _authorCtrl = TextEditingController();
  final _offsetXCtrl = TextEditingController();
  final _offsetYCtrl = TextEditingController();
  final _lampMaskCtrl = TextEditingController();

  String _folderName = '';
  String _photosFolderName = '';
  String _baseExcelName = '';

  bool _busy = false;
  bool _diagEnabled = false;
  bool _ocrModeEnabled = false;
  bool _ocrRunning = false;
  bool _ocrCancelRequested = false;
  double _ocrProgressValue = 0.0;
  String _ocrProgressHeader = '';
  final List<String> _ocrLiveLogs = [];

  String _statusLog = '';
  String _lastErrorLog = '';
  List<String> _loadedPdfs = [];

  @override
  void initState() {
    super.initState();
    _loadPrefs();
  }

  Future<Directory> _getPdfStorageDir() async {
    final docsDir = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docsDir.path, 'rzuty_pdf'));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  Future<List<String>> _fetchAndSyncLoadedPdfNames([SharedPreferences? existingPrefs]) async {
    final prefs = existingPrefs ?? await SharedPreferences.getInstance();
    final List<String> diskFiles = [];
    final pdfDir = await _getPdfStorageDir();
    if (pdfDir.existsSync()) {
      for (final entity in pdfDir.listSync()) {
        if (entity is File && entity.path.toLowerCase().endsWith('.pdf')) {
          diskFiles.add(p.basename(entity.path));
        }
      }
    }

    final fromPrefs = (prefs.getStringList('loaded_pdfs') ?? const <String>[])
        .map((n) => p.basename(n.trim()))
        .where((n) => n.toLowerCase().endsWith('.pdf'))
        .toList();

    final byNormKey = <String, String>{};
    for (final clean in [...diskFiles, ...fromPrefs]) {
      final low = clean.toLowerCase();
      if (!low.endsWith('.pdf')) continue;
      if (low.contains('wydrukowane')) continue;
      final key = low
          .replaceAll(RegExp(r'\.pdf

  String _normalizePdfKey(String name) {
    var base = p.basename(name.trim()).toLowerCase();
    if (base.endsWith('.pdf')) {
      base = base.substring(0, base.length - 4);
    }
    base = base.replaceAll(RegExp(r'\s*\(\d+\)\s*$'), '');
    base = base.replaceAll(RegExp(r'\.+'), '.');
    base = base.replaceAll(RegExp(r'\s+'), ' ').trim();
    while (base.endsWith('.')) {
      base = base.substring(0, base.length - 1).trim();
    }
    return base;
  }

  Future<void> _deletePdfFromApp(String pdfName) async {
    final baseName = p.basename(pdfName.trim());
    if (baseName.isEmpty) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Usunąć rzut PDF?'),
        content: Text(
          'Czy usunąć plik „$baseName” z aplikacji oraz wszystkie przypisane do niego piny z lokalnej bazy?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Anuluj'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Usuń PDF'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    setState(() => _busy = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      final docsDir = await getApplicationDocumentsDirectory();
      for (final folder in ['rzuty_pdf', 'pdfs']) {
        final f = File(p.join(docsDir.path, folder, baseName));
        if (f.existsSync()) {
          await f.delete();
        }
      }
      final rootF = File(p.join(docsDir.path, baseName));
      if (rootF.existsSync()) {
        await rootF.delete();
      }
      await LocalDb.instance.deletePinsForPdf(baseName);

      final list = (prefs.getStringList('loaded_pdfs') ?? <String>[])
          .where((n) => p.basename(n.trim()).toLowerCase() != baseName.toLowerCase())
          .toList()
        ..sort();
      await prefs.setStringList('loaded_pdfs', list);
      await _loadPrefs();
      if (!mounted) return;
      setState(() {
        _statusLog = 'Usunięto rzut PDF: $baseName oraz powiązane piny.';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _resolveLocalPdfPath(String pdfNameOrPath) async {
    if (File(pdfNameOrPath).existsSync()) {
      return pdfNameOrPath;
    }
    final baseName = p.basename(pdfNameOrPath).trim();
    final targetPrefix = IdUtils.extractPlanPrefix(baseName).toUpperCase();

    final List<File> allLocalPdfs = [];
    final pdfDir = await _getPdfStorageDir();
    if (pdfDir.existsSync()) {
      for (final entity in pdfDir.listSync()) {
        if (entity is File && entity.path.toLowerCase().endsWith('.pdf')) {
          allLocalPdfs.add(entity);
        }
      }
    }

    for (final f in allLocalPdfs) {
      if (p.basename(f.path).toLowerCase() == baseName.toLowerCase()) {
        return f.path;
      }
    }
    if (targetPrefix.isNotEmpty) {
      for (final f in allLocalPdfs) {
        if (IdUtils.extractPlanPrefix(p.basename(f.path)).toUpperCase() == targetPrefix) {
          return f.path;
        }
      }
    }
    return null;
  }

  Future<List<String>> _collectKnownLampIds() async {
    final Set<String> ids = {};
    final statuses = await LocalDb.instance.getAllStatusesMap();
    for (final st in statuses.values) {
      if (st.baseId.trim().isNotEmpty) ids.add(st.baseId.trim());
      if (st.actualId.trim().isNotEmpty && st.actualId.trim().toLowerCase() != 'brak') {
        ids.add(st.actualId.trim());
      }
    }
    final pins = await LocalDb.instance.getAllPins();
    for (final pin in pins) {
      if (pin.rawId.trim().isNotEmpty) ids.add(pin.rawId.trim());
      if (pin.currentId.trim().isNotEmpty) ids.add(pin.currentId.trim());
    }
    return ids.toList();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final pdfs = await _fetchAndSyncLoadedPdfNames(prefs);
    final errLog = await GoogleSyncService.getLastError();
    if (!mounted) return;
    setState(() {
      _folderIdCtrl.text = prefs.getString('drive_folder_id') ?? '';
      _folderName = prefs.getString('drive_folder_name') ?? '';
      _photosFolderIdCtrl.text = prefs.getString('photos_folder_id') ?? '';
      _photosFolderName = prefs.getString('photos_folder_name') ?? '';
      _baseExcelIdCtrl.text = prefs.getString('base_excel_id') ?? '';
      _baseExcelName = prefs.getString('base_excel_name') ?? '';
      _authorCtrl.text = prefs.getString('author_name') ?? '';
      _diagEnabled = prefs.getBool('diag_coords_enabled') ?? false;
      _ocrModeEnabled = prefs.getBool('use_red_ocr_indexer') ?? false;
      _lampMaskCtrl.text = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;

      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      _offsetXCtrl.text = _formatOffset(ox);
      _offsetYCtrl.text = _formatOffset(oy);

      _loadedPdfs = pdfs;
      _lastErrorLog = errLog;
    });
  }

  String _formatOffset(double val) {
    return val == val.roundToDouble() ? val.toInt().toString() : val.toString();
  }

  double _parseOffset(String raw, double fallback) {
    final parsed = double.tryParse(raw.trim().replaceAll(',', '.'));
    return parsed ?? fallback;
  }

  String _resolvedMaskValue() {
    final m = _lampMaskCtrl.text.trim();
    return m.isEmpty ? IdUtils.defaultLampMask : m;
  }

  Future<void> _saveAdvancedParamsToPrefs(SharedPreferences prefs) async {
    final double ox = _parseOffset(_offsetXCtrl.text, PdfIndexerService.defaultOffsetX);
    final double oy = _parseOffset(_offsetYCtrl.text, PdfIndexerService.defaultOffsetY);
    final maskVal = _resolvedMaskValue();
    _offsetXCtrl.text = _formatOffset(ox);
    _offsetYCtrl.text = _formatOffset(oy);
    _lampMaskCtrl.text = maskVal;
    await prefs.setDouble('pdf_offset_x', ox);
    await prefs.setDouble('pdf_offset_y', oy);
    await prefs.setString('lamp_number_mask', maskVal);
  }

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

  Future<void> _saveAdvancedOnly() async {
    setState(() {
      _busy = true;
      _statusLog = 'Zapisywanie parametrów zaawansowanych...';
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      final maskVal = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
      if (!mounted) return;
      setState(() {
        _statusLog =
            'Zapisano X=${_formatOffset(ox)}, Y=${_formatOffset(oy)}, Maska: "$maskVal".${_loadedPdfs.isNotEmpty ? " Kliknij „Przeindeksuj wczytane PDF”, aby odświeżyć punkty na mapie." : ""}';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) setState(() => _statusLog = 'Błąd zapisu parametrów: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleDiagMode(bool val) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('diag_coords_enabled', val);
    if (!mounted) return;
    setState(() {
      _diagEnabled = val;
      _statusLog = val
          ? 'Włączono diagnostykę współrzędnych AP na mapie (żółty pasek).'
          : 'Wyłączono diagnostykę współrzędnych AP na mapie.';
    });
  }

  Future<void> _recordError(Object error, [StackTrace? st]) async {
    final full = '$error${st != null ? '\n\n--- STACKTRACE ---\n$st' : ''}';
    await GoogleSyncService.saveLastError(full);
    if (mounted) {
      setState(() => _lastErrorLog = full);
    }
  }

  Future<void> _clearErrorLog() async {
    await GoogleSyncService.clearLastError();
    if (mounted) {
      setState(() => _lastErrorLog = '');
    }
  }

  Future<void> _copyErrorToClipboard() async {
    if (_lastErrorLog.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _lastErrorLog));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Skopiowano treść błędu do schowka.')),
      );
    }
  }

  Future<void> _signInGoogle() async {
    setState(() {
      _busy = true;
      _statusLog = 'Logowanie do konta Google...';
    });
    try {
      final acc = await GoogleSyncService.instance.signInInteractive();
      if (acc != null) {
        final prefs = await SharedPreferences.getInstance();
        await _clearErrorLog();
        final savedAuthor = prefs.getString('author_name')?.trim() ?? '';
        if (!mounted) return;
        setState(() {
          if (_authorCtrl.text.trim().isEmpty && savedAuthor.isNotEmpty) {
            _authorCtrl.text = savedAuthor;
          }
          _statusLog = 'Zalogowano jako: ${acc.email}';
        });
      } else {
        if (!mounted) return;
        setState(() => _statusLog = 'Anulowano logowanie (wybór konta zamknięty przez użytkownika).');
      }
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd logowania Google:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickDriveFolder({required bool forPhotos}) async {
    setState(() {
      _busy = true;
      _statusLog = 'Pobieranie listy folderów z Dysku Google...';
    });
    try {
      final folders = await GoogleSyncService.instance.listDriveFolders();
      if (!mounted) return;
      setState(() => _busy = false);

      if (folders.isEmpty) {
        setState(() => _statusLog = 'Nie znaleziono żadnych folderów na Twoim Dysku Google.');
        return;
      }

      final picked = await showDialog<DriveItemInfo>(
        context: context,
        builder: (ctx) => _DrivePickerDialog(
          title: forPhotos ? 'Wybierz folder na zdjęcia' : 'Wybierz folder roboczy na Dysku Google',
          items: folders,
          icon: Icons.folder,
        ),
      );

      if (picked != null) {
        final prefs = await SharedPreferences.getInstance();
        if (forPhotos) {
          _photosFolderIdCtrl.text = picked.id;
          await _persistDriveSelection(prefs, photosFolderName: picked.name);
        } else {
          _folderIdCtrl.text = picked.id;
          await _persistDriveSelection(
            prefs,
            folderName: picked.name,
            photosFolderName: _photosFolderIdCtrl.text.trim().isEmpty ? picked.name : null,
          );
        }
        if (!mounted) return;
        setState(() {
          _statusLog = 'Wybrano i zapisano folder: ${picked.name}';
        });
      }
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) {
        setState(() {
          _busy = false;
          _statusLog = 'Błąd pobierania folderów:\n$e';
        });
      }
    }
  }

  Future<void> _pickBaseExcelFromDrive() async {
    setState(() {
      _busy = true;
      _statusLog = 'Szukanie arkuszy Google Sheets na Dysku Google...';
    });
    try {
      final folderId = _folderIdCtrl.text.trim();
      var files = await GoogleSyncService.instance.listGoogleSpreadsheets(
        insideFolderId: folderId.isNotEmpty ? folderId : null,
      );
      if (files.isEmpty && folderId.isNotEmpty) {
        files = await GoogleSyncService.instance.listGoogleSpreadsheets();
      }
      if (!mounted) return;
      setState(() => _busy = false);

      if (files.isEmpty) {
        setState(() => _statusLog = 'Nie znaleziono arkuszy Google Sheets na Dysku Google.');
        return;
      }

      final picked = await showDialog<DriveItemInfo>(
        context: context,
        builder: (ctx) => _DrivePickerDialog(
          title: 'Wybierz arkusz bazy (Google Sheets)',
          items: files,
          icon: Icons.table_chart,
        ),
      );

      if (picked != null) {
        final prefs = await SharedPreferences.getInstance();
        _baseExcelIdCtrl.text = picked.id;
        await _persistDriveSelection(prefs, baseExcelName: picked.name);
        if (!mounted) return;
        setState(() {
          _statusLog = 'Wybrano i zapisano arkusz Google Sheets: ${picked.name}';
        });
      }
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) {
        setState(() {
          _busy = false;
          _statusLog = 'Błąd pobierania listy arkuszy Google Sheets:\n$e';
        });
      }
    }
  }

  Future<void> _saveAndSync() async {
    setState(() {
      _busy = true;
      _statusLog = 'Zapisywanie ustawień i pobieranie danych z Google Sheets...';
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      await GoogleSyncService.setCustomAuthor(_authorCtrl.text);
      await prefs.setBool('diag_coords_enabled', _diagEnabled);
      await _persistDriveSelection(prefs);

      final msg = await GoogleSyncService.instance.pullSheetStateToLocal();
      await _clearErrorLog();
      if (!mounted) return;
      setState(() {
        _authorCtrl.text = prefs.getString('author_name') ?? _authorCtrl.text;
        _statusLog = msg;
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd synchronizacji:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _prefillInventoryModelsInSheet() async {
    setState(() {
      _busy = true;
      _statusLog = 'Wstępne szacowanie modeli z mapy oraz uzupełnianie pojemności i dat zrobionych opraw...';
    });
    try {
      final msg = await GoogleSyncService.instance.prefillInventoryModelsAndHistoryInSheet();
      final pullMsg = await GoogleSyncService.instance.pullSheetStateToLocal();
      await _clearErrorLog();
      if (!mounted) return;
      setState(() {
        _statusLog = '$msg\n$pullMsg';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd wstępnej inwentaryzacji:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importPdfs() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      allowMultiple: true,
    );
    if (result == null || result.files.isEmpty) return;

    setState(() {
      _busy = true;
      _statusLog = 'Indeksowanie wybranych rzutów PDF...';
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      final maskVal = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
      final knownIds = await _collectKnownLampIds();

      final pdfStoreDir = await _getPdfStorageDir();
      final currentList = (prefs.getStringList('loaded_pdfs') ?? <String>[]).toSet();

      final existingNormKeys = currentList.map(_normalizePdfKey).toSet();
      int totalIndexed = 0;
      int importedFiles = 0;
      int skippedDuplicates = 0;
      for (final f in result.files) {
        final srcPath = f.path;
        if (srcPath == null) continue;
        final pdfName = p.basename(f.name.isNotEmpty ? f.name : srcPath);
        final normKey = _normalizePdfKey(pdfName);
        if (currentList.any((e) => p.basename(e).toLowerCase() == pdfName.toLowerCase()) ||
            existingNormKeys.contains(normKey)) {
          skippedDuplicates++;
          continue;
        }
        final storedFile = File(p.join(pdfStoreDir.path, pdfName));
        if (srcPath != storedFile.path) {
          await File(srcPath).copy(storedFile.path);
        }
        final count = await PdfIndexerService.indexPdfFile(
          storedFile.path,
          pdfName,
          offsetX: ox,
          offsetY: oy,
          lampMask: maskVal,
          knownIds: knownIds,
        );
        currentList.add(pdfName);
        existingNormKeys.add(normKey);
        totalIndexed += count;
        importedFiles++;
      }

      final sortedPdfs = currentList.toList()..sort();
      await prefs.setStringList('loaded_pdfs', sortedPdfs);

      String excelMsg = '';
      if (_baseExcelIdCtrl.text.trim().isNotEmpty) {
        try {
          excelMsg = '\n${await GoogleSyncService.instance.updateDrawingNamesAndModelsInSheet()}';
        } catch (e, st) {
          await _recordError(e, st);
          excelMsg = '\n(Nie zaktualizowano arkusza Google Sheets: $e)';
        }
      }

      await _loadPrefs();
      if (!mounted) return;
      setState(() {
        _statusLog =
            'Zaindeksowano $totalIndexed opraw z $importedFiles plików PDF (X=${_formatOffset(ox)}, Y=${_formatOffset(oy)}, maska: "$maskVal").$excelMsg' + (skippedDuplicates > 0 ? ' (pominięto duplikaty: $skippedDuplicates)' : '');
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd indeksowania PDF:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reindexExistingPdfs() async {
    setState(() {
      _busy = true;
      _statusLog = 'Przeindeksowywanie wczytanych rzutów PDF...';
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      final maskVal = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
      final knownIds = await _collectKnownLampIds();

      final pdfNames = await _fetchAndSyncLoadedPdfNames(prefs);
      int totalIndexed = 0;
      int reindexedCount = 0;
      final List<String> missingFiles = [];

      for (final pdfName in pdfNames) {
        final localPath = await _resolveLocalPdfPath(pdfName);
        if (localPath == null) {
          missingFiles.add(pdfName);
          continue;
        }
        final count = await PdfIndexerService.indexPdfFile(
          localPath,
          p.basename(pdfName),
          offsetX: ox,
          offsetY: oy,
          lampMask: maskVal,
          knownIds: knownIds,
        );
        totalIndexed += count;
        reindexedCount++;
      }

      await _loadPrefs();
      if (!mounted) return;
      final missingNote = missingFiles.isNotEmpty
          ? '\nBrak lokalnego pliku PDF dla: ${missingFiles.join(', ')} (wczytaj je ponownie).'
          : '';
      setState(() {
        _statusLog =
            'Przeindeksowano $totalIndexed opraw z $reindexedCount planów PDF (X=${_formatOffset(ox)}, Y=${_formatOffset(oy)}, maska: "$maskVal").$missingNote';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd przeindeksowania PDF:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runRedOcrCalibration({String? singlePdfName}) async {
    if (_busy || _ocrRunning) return;
    final prefs = await SharedPreferences.getInstance();
    final maskVal = _resolvedMaskValue();
    final knownIds = await _collectKnownLampIds();
    final targetNames = singlePdfName != null
        ? [singlePdfName]
        : await _fetchAndSyncLoadedPdfNames(prefs);

    final List<({String pdfName, String filePath})> plansToScan = [];
    for (final name in targetNames) {
      final resolved = await _resolveLocalPdfPath(name);
      if (resolved != null) {
        plansToScan.add((pdfName: p.basename(name), filePath: resolved));
      }
    }
    if (plansToScan.isEmpty) {
      if (mounted) {
        setState(() => _statusLog = 'Brak lokalnych plików PDF do skanowania OCR.');
      }
      return;
    }

    setState(() {
      _busy = true;
      _ocrRunning = true;
      _ocrCancelRequested = false;
      _ocrProgressValue = 0.0;
      _ocrProgressHeader = 'Przygotowanie skanera OCR…';
      _ocrLiveLogs.clear();
    });

    try {
      final summary = await RedOcrCalibratorService.calibratePlans(
        plans: plansToScan,
        knownIds: knownIds,
        lampMask: maskVal,
        isCancelled: () => _ocrCancelRequested,
        onProgress: (prog) {
          if (!mounted) return;
          setState(() {
            _ocrProgressValue = prog.fraction;
            _ocrProgressHeader =
                'Plan ${prog.currentPlanIndex}/${prog.totalPlans}: ${prog.currentPlanName} '
                '(${(prog.fraction * 100).round()}%)';
            _ocrLiveLogs.add(prog.logLine);
            if (_ocrLiveLogs.length > 60) {
              _ocrLiveLogs.removeAt(0);
            }
          });
        },
      );

      String sheetMsg = '';
      if (!_ocrCancelRequested &&
          _baseExcelIdCtrl.text.trim().isNotEmpty &&
          summary.pinsByPdf.isNotEmpty) {
        if (mounted) {
          setState(() => _ocrProgressHeader = 'Zapisywanie współrzędnych OCR: do Google Sheets…');
        }
        try {
          sheetMsg = '\n${await GoogleSyncService.instance.pushOcrCoordinatesToSheet(summary.pinsByPdf)}';
        } catch (e, st) {
          await _recordError(e, st);
          sheetMsg = '\n(Błąd wysyłki OCR: do arkusza: $e)';
        }
      }

      await _loadPrefs();
      if (!mounted) return;
      setState(() {
        _statusLog = _ocrCancelRequested
            ? 'Przerwano skanowanie OCR przez użytkownika.'
            : 'Skanowanie czerwonych numerów OCR zakończone: wykryto ${summary.totalPinsCreated} opraw na ${summary.plansProcessed} planach.$sheetMsg';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) {
        setState(() => _statusLog = 'Błąd kalibracji OCR:\n$e');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _ocrRunning = false;
        });
      }
    }
  }

  @override
  void dispose() {

    _folderIdCtrl.dispose();
    _photosFolderIdCtrl.dispose();
    _baseExcelIdCtrl.dispose();
    _authorCtrl.dispose();
    _offsetXCtrl.dispose();
    _offsetYCtrl.dispose();
    _lampMaskCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final userEmail = GoogleSyncService.instance.currentUser?.email;

    return Scaffold(
      appBar: AppBar(title: const Text('Ustawienia i Synchronizacja')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('1. Rzuty PDF (offline)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  ElevatedButton.icon(
                    onPressed: _busy ? null : _importPdfs,
                    icon: const Icon(Icons.picture_as_pdf),
                    label: const Text('Wczytaj pliki PDF (E-01, E-02, E-03...)'),
                  ),
                  if (_loadedPdfs.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text('Wczytane rzuty (${_loadedPdfs.length}):', style: const TextStyle(fontWeight: FontWeight.w600)),
                    ..._loadedPdfs.map(
                      (n) => Row(
                        children: [
                          Expanded(
                            child: Text('• ${p.basename(n)}', style: const TextStyle(fontSize: 13)),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline, size: 18, color: Colors.red),
                            tooltip: 'Usuń rzut PDF',
                            visualDensity: VisualDensity.compact,
                            onPressed: _busy ? null : () => _deletePdfFromApp(n),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('2. Konto Google i Dysk Google', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          userEmail != null ? 'Zalogowano: $userEmail' : 'Nie zalogowano do konta Google',
                          style: TextStyle(color: userEmail != null ? Colors.green.shade800 : Colors.red.shade800),
                        ),
                      ),
                      ElevatedButton(
                        onPressed: _busy ? null : _signInGoogle,
                        child: Text(userEmail != null ? 'Zmień konto' : 'Zaloguj przez Google'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _authorCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Imię / inicjały / e-mail technika (kolumna Autor)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text('Folder roboczy na Dysku Google (opcjonalny filtr arkuszy):', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : () => _pickDriveFolder(forPhotos: false),
                          icon: const Icon(Icons.folder_open),
                          label: Text(
                            _folderName.isNotEmpty
                                ? _folderName
                                : (_folderIdCtrl.text.trim().isNotEmpty
                                    ? 'Folder zapisany (${_folderIdCtrl.text.trim()})'
                                    : 'Wybierz folder z Dysku Google'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text('Folder na zdjęcia z Dysku Google:', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : () => _pickDriveFolder(forPhotos: true),
                          icon: const Icon(Icons.photo_library_outlined),
                          label: Text(
                            _photosFolderName.isNotEmpty
                                ? _photosFolderName
                                : (_photosFolderIdCtrl.text.trim().isNotEmpty
                                    ? 'Folder zdjęć zapisany (${_photosFolderIdCtrl.text.trim()})'
                                    : 'Wybierz folder na zdjęcia'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text('Arkusz bazy danych (Google Sheets):', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : _pickBaseExcelFromDrive,
                          icon: const Icon(Icons.table_chart_outlined),
                          label: Text(
                            _baseExcelName.isNotEmpty
                                ? _baseExcelName
                                : (_baseExcelIdCtrl.text.trim().isNotEmpty
                                    ? 'Plik Excel zapisany (${_baseExcelIdCtrl.text.trim()})'
                                    : 'Wybierz plik Excel z Dysku Google'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text('Zaawansowane', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    children: [
                      const SizedBox(height: 6),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Skaner czerwonych numerów (OCR)', style: TextStyle(fontSize: 13)),
                        subtitle: const Text(
                          'Kafelkowy odczyt czerwonych etykiet z PDF (offset=0) i zapis z prefiksem OCR: do arkusza',
                          style: TextStyle(fontSize: 11),
                        ),
                        value: _ocrModeEnabled,
                        onChanged: _busy
                            ? null
                            : (val) async {
                                final prefs = await SharedPreferences.getInstance();
                                await prefs.setBool('use_red_ocr_indexer', val);
                                if (!mounted) return;
                                setState(() {
                                  _ocrModeEnabled = val;
                                  _statusLog = val
                                      ? 'Włączono tryb skanera czerwonych numerów (OCR).'
                                      : 'Wyłączono tryb skanera OCR (przywrócono standardowy indekser PDF).';
                                });
                              },
                      ),
                      if (_ocrModeEnabled && _loadedPdfs.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.icon(
                              onPressed: _busy ? null : () => _runRedOcrCalibration(),
                              icon: const Icon(Icons.document_scanner_outlined, size: 18),
                              label: const Text('Skanuj wszystkie plany (OCR)'),
                            ),
                            if (_ocrRunning)
                              OutlinedButton.icon(
                                onPressed: () => setState(() => _ocrCancelRequested = true),
                                icon: const Icon(Icons.stop, color: Colors.red, size: 18),
                                label: const Text('Przerwij'),
                              ),
                          ],
                        ),
                      ],
                      if (_ocrRunning || _ocrLiveLogs.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.indigo.shade50,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.indigo.shade200),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (_ocrProgressHeader.isNotEmpty)
                                Text(
                                  _ocrProgressHeader,
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                                ),
                              if (_ocrRunning) ...[
                                const SizedBox(height: 6),
                                LinearProgressIndicator(value: _ocrProgressValue > 0 ? _ocrProgressValue : null),
                              ],
                              if (_ocrLiveLogs.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                SizedBox(
                                  height: 110,
                                  child: SingleChildScrollView(
                                    reverse: true,
                                    child: SelectableText(
                                      _ocrLiveLogs.join('\n'),
                                      style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],

                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Diagnostyka współrzędnych AP na mapie', style: TextStyle(fontSize: 13)),
                        subtitle: const Text('Pokazuje żółtą belkę z koordynatami oprawy na mapie', style: TextStyle(fontSize: 11)),
                        value: _diagEnabled,
                        onChanged: _busy ? null : _toggleDiagMode,
                      ),

                      const SizedBox(height: 6),
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () async {
                                final prefs = await SharedPreferences.getInstance();
                                final diag = prefs.getString('last_conflict_diag')?.trim() ?? '';
                                final text = diag.isNotEmpty
                                    ? diag
                                    : (_lastErrorLog.isNotEmpty ? _lastErrorLog : 'Brak zapisanego logu diagnostycznego.');
                                await Clipboard.setData(ClipboardData(text: text));
                                if (!mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('Skopiowano log diagnostyczny do schowka.')),
                                );
                              },
                        icon: const Icon(Icons.copy_all_outlined, size: 18),
                        label: const Text('Kopiuj log diagnostyczny'),
                      ),
                      const Divider(height: 16),
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Maska Numeracji Lamp (fallback gdy brak w arkuszu; x = znak):',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _lampMaskCtrl,
                        textCapitalization: TextCapitalization.characters,
                        decoration: const InputDecoration(
                          labelText: 'Maska Numeracji Lamp',
                          hintText: 'xx-xx-xxxx-xxxx',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Korekta pozycji napisów na mapie PDF (X, Y):',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _offsetXCtrl,
                              keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
                              decoration: const InputDecoration(
                                labelText: 'X =',
                                hintText: '7',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _offsetYCtrl,
                              keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
                              decoration: const InputDecoration(
                                labelText: 'Y =',
                                hintText: '-13',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: _busy ? null : _saveAdvancedOnly,
                              icon: const Icon(Icons.save_outlined),
                              label: const Text('Zapisz X, Y i maskę'),
                            ),
                            if (_loadedPdfs.isNotEmpty)
                              OutlinedButton.icon(
                                onPressed: _busy ? null : _reindexExistingPdfs,
                                icon: const Icon(Icons.refresh),
                                label: const Text('Przeindeksuj wczytane PDF'),
                              ),
                          ],
                        ),
                      ),
                      const Divider(height: 20),
                      TextField(
                        controller: _folderIdCtrl,
                        decoration: const InputDecoration(
                          labelText: 'ID folderu roboczego Google Drive',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _photosFolderIdCtrl,
                        decoration: const InputDecoration(
                          labelText: 'ID folderu zdjęć Google Drive',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _baseExcelIdCtrl,
                        decoration: const InputDecoration(
                          labelText: 'ID arkusza Google Sheets (spreadsheetId)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _saveAndSync,
                      icon: const Icon(Icons.cloud_download),
                      label: const Text('ZAPISZ USTAWIENIA I POBIERZ Z GOOGLE SHEETS'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _prefillInventoryModelsInSheet,
                      icon: const Icon(Icons.auto_fix_high),
                      label: const Text('WSTĘPNIE UZUPEŁNIJ MODELE (?) I POJEMNOŚCI ZROBIONYCH'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_statusLog.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.blueGrey.shade50,
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(_statusLog, style: const TextStyle(fontSize: 13)),
            ),
          ],
          if (_lastErrorLog.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              color: Colors.red.shade50,
              child: ExpansionTile(
                initiallyExpanded: true,
                title: Text(
                  'Ostatni błąd i stacktrace (do skopiowania)',
                  style: TextStyle(color: Colors.red.shade900, fontWeight: FontWeight.bold, fontSize: 14),
                ),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: Colors.red.shade200),
                          ),
                          child: SelectableText(
                            _lastErrorLog,
                            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton.icon(
                              onPressed: _copyErrorToClipboard,
                              icon: const Icon(Icons.copy, size: 18),
                              label: const Text('Kopiuj błąd'),
                            ),
                            const SizedBox(width: 8),
                            TextButton.icon(
                              onPressed: _clearErrorLog,
                              icon: const Icon(Icons.delete_outline, size: 18),
                              label: const Text('Wyczyść'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
            const Divider(),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('Wersja aplikacji'),
              subtitle: Text(
                const String.fromEnvironment('BUILD_DATE', defaultValue: '').isNotEmpty
                    ? '${const String.fromEnvironment('APP_VERSION', defaultValue: '1.1.0+local')} (${const String.fromEnvironment('BUILD_SHA', defaultValue: 'dev')}) • ${const String.fromEnvironment('BUILD_DATE', defaultValue: '')}'
                    : '${const String.fromEnvironment('APP_VERSION', defaultValue: '1.1.0+local')} (${const String.fromEnvironment('BUILD_SHA', defaultValue: 'dev')})',
              ),
            ),
        ],
      ),
    );
  }
}

class _DrivePickerDialog extends StatefulWidget {
  final String title;
  final List<DriveItemInfo> items;
  final IconData icon;

  const _DrivePickerDialog({
    required this.title,
    required this.items,
    required this.icon,
  });

  @override
  State<_DrivePickerDialog> createState() => _DrivePickerDialogState();
}

class _DrivePickerDialogState extends State<_DrivePickerDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final filtered = widget.items
        .where((it) => it.name.toLowerCase().contains(_query.trim().toLowerCase()))
        .toList();

    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: double.maxFinite,
        height: 400,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Filtruj po nazwie...',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(child: Text('Brak pasujących pozycji.'))
                  : ListView.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (ctx, i) {
                        final item = filtered[i];
                        return ListTile(
                          dense: true,
                          leading: Icon(widget.icon, color: Colors.blueGrey),
                          title: Text(item.name),
                          subtitle: Text(
                            item.isShared ? 'Udostępniony • ${item.id}' : item.id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11),
                          ),
                          onTap: () => Navigator.of(context).pop(item),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Anuluj'),
        ),
      ],
    );
  }
}
), '')
          .replaceAll(RegExp(r'\s*\(\d+\)\s*

  String _normalizePdfKey(String name) {
    var base = p.basename(name.trim()).toLowerCase();
    if (base.endsWith('.pdf')) {
      base = base.substring(0, base.length - 4);
    }
    base = base.replaceAll(RegExp(r'\s*\(\d+\)\s*$'), '');
    base = base.replaceAll(RegExp(r'\.+'), '.');
    base = base.replaceAll(RegExp(r'\s+'), ' ').trim();
    while (base.endsWith('.')) {
      base = base.substring(0, base.length - 1).trim();
    }
    return base;
  }

  Future<void> _deletePdfFromApp(String pdfName) async {
    final baseName = p.basename(pdfName.trim());
    if (baseName.isEmpty) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Usunąć rzut PDF?'),
        content: Text(
          'Czy usunąć plik „$baseName” z aplikacji oraz wszystkie przypisane do niego piny z lokalnej bazy?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Anuluj'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Usuń PDF'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    setState(() => _busy = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      final docsDir = await getApplicationDocumentsDirectory();
      for (final folder in ['rzuty_pdf', 'pdfs']) {
        final f = File(p.join(docsDir.path, folder, baseName));
        if (f.existsSync()) {
          await f.delete();
        }
      }
      final rootF = File(p.join(docsDir.path, baseName));
      if (rootF.existsSync()) {
        await rootF.delete();
      }
      await LocalDb.instance.deletePinsForPdf(baseName);

      final list = (prefs.getStringList('loaded_pdfs') ?? <String>[])
          .where((n) => p.basename(n.trim()).toLowerCase() != baseName.toLowerCase())
          .toList()
        ..sort();
      await prefs.setStringList('loaded_pdfs', list);
      await _loadPrefs();
      if (!mounted) return;
      setState(() {
        _statusLog = 'Usunięto rzut PDF: $baseName oraz powiązane piny.';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _resolveLocalPdfPath(String pdfNameOrPath) async {
    if (File(pdfNameOrPath).existsSync()) {
      return pdfNameOrPath;
    }
    final baseName = p.basename(pdfNameOrPath).trim();
    final targetPrefix = IdUtils.extractPlanPrefix(baseName).toUpperCase();

    final List<File> allLocalPdfs = [];
    final pdfDir = await _getPdfStorageDir();
    if (pdfDir.existsSync()) {
      for (final entity in pdfDir.listSync()) {
        if (entity is File && entity.path.toLowerCase().endsWith('.pdf')) {
          allLocalPdfs.add(entity);
        }
      }
    }

    for (final f in allLocalPdfs) {
      if (p.basename(f.path).toLowerCase() == baseName.toLowerCase()) {
        return f.path;
      }
    }
    if (targetPrefix.isNotEmpty) {
      for (final f in allLocalPdfs) {
        if (IdUtils.extractPlanPrefix(p.basename(f.path)).toUpperCase() == targetPrefix) {
          return f.path;
        }
      }
    }
    return null;
  }

  Future<List<String>> _collectKnownLampIds() async {
    final Set<String> ids = {};
    final statuses = await LocalDb.instance.getAllStatusesMap();
    for (final st in statuses.values) {
      if (st.baseId.trim().isNotEmpty) ids.add(st.baseId.trim());
      if (st.actualId.trim().isNotEmpty && st.actualId.trim().toLowerCase() != 'brak') {
        ids.add(st.actualId.trim());
      }
    }
    final pins = await LocalDb.instance.getAllPins();
    for (final pin in pins) {
      if (pin.rawId.trim().isNotEmpty) ids.add(pin.rawId.trim());
      if (pin.currentId.trim().isNotEmpty) ids.add(pin.currentId.trim());
    }
    return ids.toList();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final pdfs = await _fetchAndSyncLoadedPdfNames(prefs);
    final errLog = await GoogleSyncService.getLastError();
    if (!mounted) return;
    setState(() {
      _folderIdCtrl.text = prefs.getString('drive_folder_id') ?? '';
      _folderName = prefs.getString('drive_folder_name') ?? '';
      _photosFolderIdCtrl.text = prefs.getString('photos_folder_id') ?? '';
      _photosFolderName = prefs.getString('photos_folder_name') ?? '';
      _baseExcelIdCtrl.text = prefs.getString('base_excel_id') ?? '';
      _baseExcelName = prefs.getString('base_excel_name') ?? '';
      _authorCtrl.text = prefs.getString('author_name') ?? '';
      _diagEnabled = prefs.getBool('diag_coords_enabled') ?? false;
      _ocrModeEnabled = prefs.getBool('use_red_ocr_indexer') ?? false;
      _lampMaskCtrl.text = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;

      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      _offsetXCtrl.text = _formatOffset(ox);
      _offsetYCtrl.text = _formatOffset(oy);

      _loadedPdfs = pdfs;
      _lastErrorLog = errLog;
    });
  }

  String _formatOffset(double val) {
    return val == val.roundToDouble() ? val.toInt().toString() : val.toString();
  }

  double _parseOffset(String raw, double fallback) {
    final parsed = double.tryParse(raw.trim().replaceAll(',', '.'));
    return parsed ?? fallback;
  }

  String _resolvedMaskValue() {
    final m = _lampMaskCtrl.text.trim();
    return m.isEmpty ? IdUtils.defaultLampMask : m;
  }

  Future<void> _saveAdvancedParamsToPrefs(SharedPreferences prefs) async {
    final double ox = _parseOffset(_offsetXCtrl.text, PdfIndexerService.defaultOffsetX);
    final double oy = _parseOffset(_offsetYCtrl.text, PdfIndexerService.defaultOffsetY);
    final maskVal = _resolvedMaskValue();
    _offsetXCtrl.text = _formatOffset(ox);
    _offsetYCtrl.text = _formatOffset(oy);
    _lampMaskCtrl.text = maskVal;
    await prefs.setDouble('pdf_offset_x', ox);
    await prefs.setDouble('pdf_offset_y', oy);
    await prefs.setString('lamp_number_mask', maskVal);
  }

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

  Future<void> _saveAdvancedOnly() async {
    setState(() {
      _busy = true;
      _statusLog = 'Zapisywanie parametrów zaawansowanych...';
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      final maskVal = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
      if (!mounted) return;
      setState(() {
        _statusLog =
            'Zapisano X=${_formatOffset(ox)}, Y=${_formatOffset(oy)}, Maska: "$maskVal".${_loadedPdfs.isNotEmpty ? " Kliknij „Przeindeksuj wczytane PDF”, aby odświeżyć punkty na mapie." : ""}';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) setState(() => _statusLog = 'Błąd zapisu parametrów: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleDiagMode(bool val) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('diag_coords_enabled', val);
    if (!mounted) return;
    setState(() {
      _diagEnabled = val;
      _statusLog = val
          ? 'Włączono diagnostykę współrzędnych AP na mapie (żółty pasek).'
          : 'Wyłączono diagnostykę współrzędnych AP na mapie.';
    });
  }

  Future<void> _recordError(Object error, [StackTrace? st]) async {
    final full = '$error${st != null ? '\n\n--- STACKTRACE ---\n$st' : ''}';
    await GoogleSyncService.saveLastError(full);
    if (mounted) {
      setState(() => _lastErrorLog = full);
    }
  }

  Future<void> _clearErrorLog() async {
    await GoogleSyncService.clearLastError();
    if (mounted) {
      setState(() => _lastErrorLog = '');
    }
  }

  Future<void> _copyErrorToClipboard() async {
    if (_lastErrorLog.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _lastErrorLog));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Skopiowano treść błędu do schowka.')),
      );
    }
  }

  Future<void> _signInGoogle() async {
    setState(() {
      _busy = true;
      _statusLog = 'Logowanie do konta Google...';
    });
    try {
      final acc = await GoogleSyncService.instance.signInInteractive();
      if (acc != null) {
        final prefs = await SharedPreferences.getInstance();
        await _clearErrorLog();
        final savedAuthor = prefs.getString('author_name')?.trim() ?? '';
        if (!mounted) return;
        setState(() {
          if (_authorCtrl.text.trim().isEmpty && savedAuthor.isNotEmpty) {
            _authorCtrl.text = savedAuthor;
          }
          _statusLog = 'Zalogowano jako: ${acc.email}';
        });
      } else {
        if (!mounted) return;
        setState(() => _statusLog = 'Anulowano logowanie (wybór konta zamknięty przez użytkownika).');
      }
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd logowania Google:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickDriveFolder({required bool forPhotos}) async {
    setState(() {
      _busy = true;
      _statusLog = 'Pobieranie listy folderów z Dysku Google...';
    });
    try {
      final folders = await GoogleSyncService.instance.listDriveFolders();
      if (!mounted) return;
      setState(() => _busy = false);

      if (folders.isEmpty) {
        setState(() => _statusLog = 'Nie znaleziono żadnych folderów na Twoim Dysku Google.');
        return;
      }

      final picked = await showDialog<DriveItemInfo>(
        context: context,
        builder: (ctx) => _DrivePickerDialog(
          title: forPhotos ? 'Wybierz folder na zdjęcia' : 'Wybierz folder roboczy na Dysku Google',
          items: folders,
          icon: Icons.folder,
        ),
      );

      if (picked != null) {
        final prefs = await SharedPreferences.getInstance();
        if (forPhotos) {
          _photosFolderIdCtrl.text = picked.id;
          await _persistDriveSelection(prefs, photosFolderName: picked.name);
        } else {
          _folderIdCtrl.text = picked.id;
          await _persistDriveSelection(
            prefs,
            folderName: picked.name,
            photosFolderName: _photosFolderIdCtrl.text.trim().isEmpty ? picked.name : null,
          );
        }
        if (!mounted) return;
        setState(() {
          _statusLog = 'Wybrano i zapisano folder: ${picked.name}';
        });
      }
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) {
        setState(() {
          _busy = false;
          _statusLog = 'Błąd pobierania folderów:\n$e';
        });
      }
    }
  }

  Future<void> _pickBaseExcelFromDrive() async {
    setState(() {
      _busy = true;
      _statusLog = 'Szukanie arkuszy Google Sheets na Dysku Google...';
    });
    try {
      final folderId = _folderIdCtrl.text.trim();
      var files = await GoogleSyncService.instance.listGoogleSpreadsheets(
        insideFolderId: folderId.isNotEmpty ? folderId : null,
      );
      if (files.isEmpty && folderId.isNotEmpty) {
        files = await GoogleSyncService.instance.listGoogleSpreadsheets();
      }
      if (!mounted) return;
      setState(() => _busy = false);

      if (files.isEmpty) {
        setState(() => _statusLog = 'Nie znaleziono arkuszy Google Sheets na Dysku Google.');
        return;
      }

      final picked = await showDialog<DriveItemInfo>(
        context: context,
        builder: (ctx) => _DrivePickerDialog(
          title: 'Wybierz arkusz bazy (Google Sheets)',
          items: files,
          icon: Icons.table_chart,
        ),
      );

      if (picked != null) {
        final prefs = await SharedPreferences.getInstance();
        _baseExcelIdCtrl.text = picked.id;
        await _persistDriveSelection(prefs, baseExcelName: picked.name);
        if (!mounted) return;
        setState(() {
          _statusLog = 'Wybrano i zapisano arkusz Google Sheets: ${picked.name}';
        });
      }
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) {
        setState(() {
          _busy = false;
          _statusLog = 'Błąd pobierania listy arkuszy Google Sheets:\n$e';
        });
      }
    }
  }

  Future<void> _saveAndSync() async {
    setState(() {
      _busy = true;
      _statusLog = 'Zapisywanie ustawień i pobieranie danych z Google Sheets...';
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      await GoogleSyncService.setCustomAuthor(_authorCtrl.text);
      await prefs.setBool('diag_coords_enabled', _diagEnabled);
      await _persistDriveSelection(prefs);

      final msg = await GoogleSyncService.instance.pullSheetStateToLocal();
      await _clearErrorLog();
      if (!mounted) return;
      setState(() {
        _authorCtrl.text = prefs.getString('author_name') ?? _authorCtrl.text;
        _statusLog = msg;
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd synchronizacji:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _prefillInventoryModelsInSheet() async {
    setState(() {
      _busy = true;
      _statusLog = 'Wstępne szacowanie modeli z mapy oraz uzupełnianie pojemności i dat zrobionych opraw...';
    });
    try {
      final msg = await GoogleSyncService.instance.prefillInventoryModelsAndHistoryInSheet();
      final pullMsg = await GoogleSyncService.instance.pullSheetStateToLocal();
      await _clearErrorLog();
      if (!mounted) return;
      setState(() {
        _statusLog = '$msg\n$pullMsg';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd wstępnej inwentaryzacji:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importPdfs() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      allowMultiple: true,
    );
    if (result == null || result.files.isEmpty) return;

    setState(() {
      _busy = true;
      _statusLog = 'Indeksowanie wybranych rzutów PDF...';
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      final maskVal = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
      final knownIds = await _collectKnownLampIds();

      final pdfStoreDir = await _getPdfStorageDir();
      final currentList = (prefs.getStringList('loaded_pdfs') ?? <String>[]).toSet();

      final existingNormKeys = currentList.map(_normalizePdfKey).toSet();
      int totalIndexed = 0;
      int importedFiles = 0;
      int skippedDuplicates = 0;
      for (final f in result.files) {
        final srcPath = f.path;
        if (srcPath == null) continue;
        final pdfName = p.basename(f.name.isNotEmpty ? f.name : srcPath);
        final normKey = _normalizePdfKey(pdfName);
        if (currentList.any((e) => p.basename(e).toLowerCase() == pdfName.toLowerCase()) ||
            existingNormKeys.contains(normKey)) {
          skippedDuplicates++;
          continue;
        }
        final storedFile = File(p.join(pdfStoreDir.path, pdfName));
        if (srcPath != storedFile.path) {
          await File(srcPath).copy(storedFile.path);
        }
        final count = await PdfIndexerService.indexPdfFile(
          storedFile.path,
          pdfName,
          offsetX: ox,
          offsetY: oy,
          lampMask: maskVal,
          knownIds: knownIds,
        );
        currentList.add(pdfName);
        existingNormKeys.add(normKey);
        totalIndexed += count;
        importedFiles++;
      }

      final sortedPdfs = currentList.toList()..sort();
      await prefs.setStringList('loaded_pdfs', sortedPdfs);

      String excelMsg = '';
      if (_baseExcelIdCtrl.text.trim().isNotEmpty) {
        try {
          excelMsg = '\n${await GoogleSyncService.instance.updateDrawingNamesAndModelsInSheet()}';
        } catch (e, st) {
          await _recordError(e, st);
          excelMsg = '\n(Nie zaktualizowano arkusza Google Sheets: $e)';
        }
      }

      await _loadPrefs();
      if (!mounted) return;
      setState(() {
        _statusLog =
            'Zaindeksowano $totalIndexed opraw z $importedFiles plików PDF (X=${_formatOffset(ox)}, Y=${_formatOffset(oy)}, maska: "$maskVal").$excelMsg' + (skippedDuplicates > 0 ? ' (pominięto duplikaty: $skippedDuplicates)' : '');
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd indeksowania PDF:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reindexExistingPdfs() async {
    setState(() {
      _busy = true;
      _statusLog = 'Przeindeksowywanie wczytanych rzutów PDF...';
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      final maskVal = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
      final knownIds = await _collectKnownLampIds();

      final pdfNames = await _fetchAndSyncLoadedPdfNames(prefs);
      int totalIndexed = 0;
      int reindexedCount = 0;
      final List<String> missingFiles = [];

      for (final pdfName in pdfNames) {
        final localPath = await _resolveLocalPdfPath(pdfName);
        if (localPath == null) {
          missingFiles.add(pdfName);
          continue;
        }
        final count = await PdfIndexerService.indexPdfFile(
          localPath,
          p.basename(pdfName),
          offsetX: ox,
          offsetY: oy,
          lampMask: maskVal,
          knownIds: knownIds,
        );
        totalIndexed += count;
        reindexedCount++;
      }

      await _loadPrefs();
      if (!mounted) return;
      final missingNote = missingFiles.isNotEmpty
          ? '\nBrak lokalnego pliku PDF dla: ${missingFiles.join(', ')} (wczytaj je ponownie).'
          : '';
      setState(() {
        _statusLog =
            'Przeindeksowano $totalIndexed opraw z $reindexedCount planów PDF (X=${_formatOffset(ox)}, Y=${_formatOffset(oy)}, maska: "$maskVal").$missingNote';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd przeindeksowania PDF:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runRedOcrCalibration({String? singlePdfName}) async {
    if (_busy || _ocrRunning) return;
    final prefs = await SharedPreferences.getInstance();
    final maskVal = _resolvedMaskValue();
    final knownIds = await _collectKnownLampIds();
    final targetNames = singlePdfName != null
        ? [singlePdfName]
        : await _fetchAndSyncLoadedPdfNames(prefs);

    final List<({String pdfName, String filePath})> plansToScan = [];
    for (final name in targetNames) {
      final resolved = await _resolveLocalPdfPath(name);
      if (resolved != null) {
        plansToScan.add((pdfName: p.basename(name), filePath: resolved));
      }
    }
    if (plansToScan.isEmpty) {
      if (mounted) {
        setState(() => _statusLog = 'Brak lokalnych plików PDF do skanowania OCR.');
      }
      return;
    }

    setState(() {
      _busy = true;
      _ocrRunning = true;
      _ocrCancelRequested = false;
      _ocrProgressValue = 0.0;
      _ocrProgressHeader = 'Przygotowanie skanera OCR…';
      _ocrLiveLogs.clear();
    });

    try {
      final summary = await RedOcrCalibratorService.calibratePlans(
        plans: plansToScan,
        knownIds: knownIds,
        lampMask: maskVal,
        isCancelled: () => _ocrCancelRequested,
        onProgress: (prog) {
          if (!mounted) return;
          setState(() {
            _ocrProgressValue = prog.fraction;
            _ocrProgressHeader =
                'Plan ${prog.currentPlanIndex}/${prog.totalPlans}: ${prog.currentPlanName} '
                '(${(prog.fraction * 100).round()}%)';
            _ocrLiveLogs.add(prog.logLine);
            if (_ocrLiveLogs.length > 60) {
              _ocrLiveLogs.removeAt(0);
            }
          });
        },
      );

      String sheetMsg = '';
      if (!_ocrCancelRequested &&
          _baseExcelIdCtrl.text.trim().isNotEmpty &&
          summary.pinsByPdf.isNotEmpty) {
        if (mounted) {
          setState(() => _ocrProgressHeader = 'Zapisywanie współrzędnych OCR: do Google Sheets…');
        }
        try {
          sheetMsg = '\n${await GoogleSyncService.instance.pushOcrCoordinatesToSheet(summary.pinsByPdf)}';
        } catch (e, st) {
          await _recordError(e, st);
          sheetMsg = '\n(Błąd wysyłki OCR: do arkusza: $e)';
        }
      }

      await _loadPrefs();
      if (!mounted) return;
      setState(() {
        _statusLog = _ocrCancelRequested
            ? 'Przerwano skanowanie OCR przez użytkownika.'
            : 'Skanowanie czerwonych numerów OCR zakończone: wykryto ${summary.totalPinsCreated} opraw na ${summary.plansProcessed} planach.$sheetMsg';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) {
        setState(() => _statusLog = 'Błąd kalibracji OCR:\n$e');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _ocrRunning = false;
        });
      }
    }
  }

  @override
  void dispose() {

    _folderIdCtrl.dispose();
    _photosFolderIdCtrl.dispose();
    _baseExcelIdCtrl.dispose();
    _authorCtrl.dispose();
    _offsetXCtrl.dispose();
    _offsetYCtrl.dispose();
    _lampMaskCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final userEmail = GoogleSyncService.instance.currentUser?.email;

    return Scaffold(
      appBar: AppBar(title: const Text('Ustawienia i Synchronizacja')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('1. Rzuty PDF (offline)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  ElevatedButton.icon(
                    onPressed: _busy ? null : _importPdfs,
                    icon: const Icon(Icons.picture_as_pdf),
                    label: const Text('Wczytaj pliki PDF (E-01, E-02, E-03...)'),
                  ),
                  if (_loadedPdfs.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text('Wczytane rzuty (${_loadedPdfs.length}):', style: const TextStyle(fontWeight: FontWeight.w600)),
                    ..._loadedPdfs.map(
                      (n) => Row(
                        children: [
                          Expanded(
                            child: Text('• ${p.basename(n)}', style: const TextStyle(fontSize: 13)),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline, size: 18, color: Colors.red),
                            tooltip: 'Usuń rzut PDF',
                            visualDensity: VisualDensity.compact,
                            onPressed: _busy ? null : () => _deletePdfFromApp(n),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('2. Konto Google i Dysk Google', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          userEmail != null ? 'Zalogowano: $userEmail' : 'Nie zalogowano do konta Google',
                          style: TextStyle(color: userEmail != null ? Colors.green.shade800 : Colors.red.shade800),
                        ),
                      ),
                      ElevatedButton(
                        onPressed: _busy ? null : _signInGoogle,
                        child: Text(userEmail != null ? 'Zmień konto' : 'Zaloguj przez Google'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _authorCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Imię / inicjały / e-mail technika (kolumna Autor)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text('Folder roboczy na Dysku Google (opcjonalny filtr arkuszy):', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : () => _pickDriveFolder(forPhotos: false),
                          icon: const Icon(Icons.folder_open),
                          label: Text(
                            _folderName.isNotEmpty
                                ? _folderName
                                : (_folderIdCtrl.text.trim().isNotEmpty
                                    ? 'Folder zapisany (${_folderIdCtrl.text.trim()})'
                                    : 'Wybierz folder z Dysku Google'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text('Folder na zdjęcia z Dysku Google:', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : () => _pickDriveFolder(forPhotos: true),
                          icon: const Icon(Icons.photo_library_outlined),
                          label: Text(
                            _photosFolderName.isNotEmpty
                                ? _photosFolderName
                                : (_photosFolderIdCtrl.text.trim().isNotEmpty
                                    ? 'Folder zdjęć zapisany (${_photosFolderIdCtrl.text.trim()})'
                                    : 'Wybierz folder na zdjęcia'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text('Arkusz bazy danych (Google Sheets):', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : _pickBaseExcelFromDrive,
                          icon: const Icon(Icons.table_chart_outlined),
                          label: Text(
                            _baseExcelName.isNotEmpty
                                ? _baseExcelName
                                : (_baseExcelIdCtrl.text.trim().isNotEmpty
                                    ? 'Plik Excel zapisany (${_baseExcelIdCtrl.text.trim()})'
                                    : 'Wybierz plik Excel z Dysku Google'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text('Zaawansowane', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    children: [
                      const SizedBox(height: 6),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Skaner czerwonych numerów (OCR)', style: TextStyle(fontSize: 13)),
                        subtitle: const Text(
                          'Kafelkowy odczyt czerwonych etykiet z PDF (offset=0) i zapis z prefiksem OCR: do arkusza',
                          style: TextStyle(fontSize: 11),
                        ),
                        value: _ocrModeEnabled,
                        onChanged: _busy
                            ? null
                            : (val) async {
                                final prefs = await SharedPreferences.getInstance();
                                await prefs.setBool('use_red_ocr_indexer', val);
                                if (!mounted) return;
                                setState(() {
                                  _ocrModeEnabled = val;
                                  _statusLog = val
                                      ? 'Włączono tryb skanera czerwonych numerów (OCR).'
                                      : 'Wyłączono tryb skanera OCR (przywrócono standardowy indekser PDF).';
                                });
                              },
                      ),
                      if (_ocrModeEnabled && _loadedPdfs.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.icon(
                              onPressed: _busy ? null : () => _runRedOcrCalibration(),
                              icon: const Icon(Icons.document_scanner_outlined, size: 18),
                              label: const Text('Skanuj wszystkie plany (OCR)'),
                            ),
                            if (_ocrRunning)
                              OutlinedButton.icon(
                                onPressed: () => setState(() => _ocrCancelRequested = true),
                                icon: const Icon(Icons.stop, color: Colors.red, size: 18),
                                label: const Text('Przerwij'),
                              ),
                          ],
                        ),
                      ],
                      if (_ocrRunning || _ocrLiveLogs.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.indigo.shade50,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.indigo.shade200),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (_ocrProgressHeader.isNotEmpty)
                                Text(
                                  _ocrProgressHeader,
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                                ),
                              if (_ocrRunning) ...[
                                const SizedBox(height: 6),
                                LinearProgressIndicator(value: _ocrProgressValue > 0 ? _ocrProgressValue : null),
                              ],
                              if (_ocrLiveLogs.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                SizedBox(
                                  height: 110,
                                  child: SingleChildScrollView(
                                    reverse: true,
                                    child: SelectableText(
                                      _ocrLiveLogs.join('\n'),
                                      style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],

                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Diagnostyka współrzędnych AP na mapie', style: TextStyle(fontSize: 13)),
                        subtitle: const Text('Pokazuje żółtą belkę z koordynatami oprawy na mapie', style: TextStyle(fontSize: 11)),
                        value: _diagEnabled,
                        onChanged: _busy ? null : _toggleDiagMode,
                      ),

                      const SizedBox(height: 6),
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () async {
                                final prefs = await SharedPreferences.getInstance();
                                final diag = prefs.getString('last_conflict_diag')?.trim() ?? '';
                                final text = diag.isNotEmpty
                                    ? diag
                                    : (_lastErrorLog.isNotEmpty ? _lastErrorLog : 'Brak zapisanego logu diagnostycznego.');
                                await Clipboard.setData(ClipboardData(text: text));
                                if (!mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('Skopiowano log diagnostyczny do schowka.')),
                                );
                              },
                        icon: const Icon(Icons.copy_all_outlined, size: 18),
                        label: const Text('Kopiuj log diagnostyczny'),
                      ),
                      const Divider(height: 16),
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Maska Numeracji Lamp (fallback gdy brak w arkuszu; x = znak):',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _lampMaskCtrl,
                        textCapitalization: TextCapitalization.characters,
                        decoration: const InputDecoration(
                          labelText: 'Maska Numeracji Lamp',
                          hintText: 'xx-xx-xxxx-xxxx',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Korekta pozycji napisów na mapie PDF (X, Y):',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _offsetXCtrl,
                              keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
                              decoration: const InputDecoration(
                                labelText: 'X =',
                                hintText: '7',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _offsetYCtrl,
                              keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
                              decoration: const InputDecoration(
                                labelText: 'Y =',
                                hintText: '-13',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: _busy ? null : _saveAdvancedOnly,
                              icon: const Icon(Icons.save_outlined),
                              label: const Text('Zapisz X, Y i maskę'),
                            ),
                            if (_loadedPdfs.isNotEmpty)
                              OutlinedButton.icon(
                                onPressed: _busy ? null : _reindexExistingPdfs,
                                icon: const Icon(Icons.refresh),
                                label: const Text('Przeindeksuj wczytane PDF'),
                              ),
                          ],
                        ),
                      ),
                      const Divider(height: 20),
                      TextField(
                        controller: _folderIdCtrl,
                        decoration: const InputDecoration(
                          labelText: 'ID folderu roboczego Google Drive',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _photosFolderIdCtrl,
                        decoration: const InputDecoration(
                          labelText: 'ID folderu zdjęć Google Drive',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _baseExcelIdCtrl,
                        decoration: const InputDecoration(
                          labelText: 'ID arkusza Google Sheets (spreadsheetId)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _saveAndSync,
                      icon: const Icon(Icons.cloud_download),
                      label: const Text('ZAPISZ USTAWIENIA I POBIERZ Z GOOGLE SHEETS'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _prefillInventoryModelsInSheet,
                      icon: const Icon(Icons.auto_fix_high),
                      label: const Text('WSTĘPNIE UZUPEŁNIJ MODELE (?) I POJEMNOŚCI ZROBIONYCH'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_statusLog.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.blueGrey.shade50,
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(_statusLog, style: const TextStyle(fontSize: 13)),
            ),
          ],
          if (_lastErrorLog.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              color: Colors.red.shade50,
              child: ExpansionTile(
                initiallyExpanded: true,
                title: Text(
                  'Ostatni błąd i stacktrace (do skopiowania)',
                  style: TextStyle(color: Colors.red.shade900, fontWeight: FontWeight.bold, fontSize: 14),
                ),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: Colors.red.shade200),
                          ),
                          child: SelectableText(
                            _lastErrorLog,
                            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton.icon(
                              onPressed: _copyErrorToClipboard,
                              icon: const Icon(Icons.copy, size: 18),
                              label: const Text('Kopiuj błąd'),
                            ),
                            const SizedBox(width: 8),
                            TextButton.icon(
                              onPressed: _clearErrorLog,
                              icon: const Icon(Icons.delete_outline, size: 18),
                              label: const Text('Wyczyść'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
            const Divider(),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('Wersja aplikacji'),
              subtitle: Text(
                const String.fromEnvironment('BUILD_DATE', defaultValue: '').isNotEmpty
                    ? '${const String.fromEnvironment('APP_VERSION', defaultValue: '1.1.0+local')} (${const String.fromEnvironment('BUILD_SHA', defaultValue: 'dev')}) • ${const String.fromEnvironment('BUILD_DATE', defaultValue: '')}'
                    : '${const String.fromEnvironment('APP_VERSION', defaultValue: '1.1.0+local')} (${const String.fromEnvironment('BUILD_SHA', defaultValue: 'dev')})',
              ),
            ),
        ],
      ),
    );
  }
}

class _DrivePickerDialog extends StatefulWidget {
  final String title;
  final List<DriveItemInfo> items;
  final IconData icon;

  const _DrivePickerDialog({
    required this.title,
    required this.items,
    required this.icon,
  });

  @override
  State<_DrivePickerDialog> createState() => _DrivePickerDialogState();
}

class _DrivePickerDialogState extends State<_DrivePickerDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final filtered = widget.items
        .where((it) => it.name.toLowerCase().contains(_query.trim().toLowerCase()))
        .toList();

    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: double.maxFinite,
        height: 400,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Filtruj po nazwie...',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(child: Text('Brak pasujących pozycji.'))
                  : ListView.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (ctx, i) {
                        final item = filtered[i];
                        return ListTile(
                          dense: true,
                          leading: Icon(widget.icon, color: Colors.blueGrey),
                          title: Text(item.name),
                          subtitle: Text(
                            item.isShared ? 'Udostępniony • ${item.id}' : item.id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11),
                          ),
                          onTap: () => Navigator.of(context).pop(item),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Anuluj'),
        ),
      ],
    );
  }
}
), '')
          .replaceAll(RegExp(r'[\+\-]\s*wszystkie\s+zmiany.*

  String _normalizePdfKey(String name) {
    var base = p.basename(name.trim()).toLowerCase();
    if (base.endsWith('.pdf')) {
      base = base.substring(0, base.length - 4);
    }
    base = base.replaceAll(RegExp(r'\s*\(\d+\)\s*$'), '');
    base = base.replaceAll(RegExp(r'\.+'), '.');
    base = base.replaceAll(RegExp(r'\s+'), ' ').trim();
    while (base.endsWith('.')) {
      base = base.substring(0, base.length - 1).trim();
    }
    return base;
  }

  Future<void> _deletePdfFromApp(String pdfName) async {
    final baseName = p.basename(pdfName.trim());
    if (baseName.isEmpty) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Usunąć rzut PDF?'),
        content: Text(
          'Czy usunąć plik „$baseName” z aplikacji oraz wszystkie przypisane do niego piny z lokalnej bazy?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Anuluj'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Usuń PDF'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    setState(() => _busy = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      final docsDir = await getApplicationDocumentsDirectory();
      for (final folder in ['rzuty_pdf', 'pdfs']) {
        final f = File(p.join(docsDir.path, folder, baseName));
        if (f.existsSync()) {
          await f.delete();
        }
      }
      final rootF = File(p.join(docsDir.path, baseName));
      if (rootF.existsSync()) {
        await rootF.delete();
      }
      await LocalDb.instance.deletePinsForPdf(baseName);

      final list = (prefs.getStringList('loaded_pdfs') ?? <String>[])
          .where((n) => p.basename(n.trim()).toLowerCase() != baseName.toLowerCase())
          .toList()
        ..sort();
      await prefs.setStringList('loaded_pdfs', list);
      await _loadPrefs();
      if (!mounted) return;
      setState(() {
        _statusLog = 'Usunięto rzut PDF: $baseName oraz powiązane piny.';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _resolveLocalPdfPath(String pdfNameOrPath) async {
    if (File(pdfNameOrPath).existsSync()) {
      return pdfNameOrPath;
    }
    final baseName = p.basename(pdfNameOrPath).trim();
    final targetPrefix = IdUtils.extractPlanPrefix(baseName).toUpperCase();

    final List<File> allLocalPdfs = [];
    final pdfDir = await _getPdfStorageDir();
    if (pdfDir.existsSync()) {
      for (final entity in pdfDir.listSync()) {
        if (entity is File && entity.path.toLowerCase().endsWith('.pdf')) {
          allLocalPdfs.add(entity);
        }
      }
    }

    for (final f in allLocalPdfs) {
      if (p.basename(f.path).toLowerCase() == baseName.toLowerCase()) {
        return f.path;
      }
    }
    if (targetPrefix.isNotEmpty) {
      for (final f in allLocalPdfs) {
        if (IdUtils.extractPlanPrefix(p.basename(f.path)).toUpperCase() == targetPrefix) {
          return f.path;
        }
      }
    }
    return null;
  }

  Future<List<String>> _collectKnownLampIds() async {
    final Set<String> ids = {};
    final statuses = await LocalDb.instance.getAllStatusesMap();
    for (final st in statuses.values) {
      if (st.baseId.trim().isNotEmpty) ids.add(st.baseId.trim());
      if (st.actualId.trim().isNotEmpty && st.actualId.trim().toLowerCase() != 'brak') {
        ids.add(st.actualId.trim());
      }
    }
    final pins = await LocalDb.instance.getAllPins();
    for (final pin in pins) {
      if (pin.rawId.trim().isNotEmpty) ids.add(pin.rawId.trim());
      if (pin.currentId.trim().isNotEmpty) ids.add(pin.currentId.trim());
    }
    return ids.toList();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final pdfs = await _fetchAndSyncLoadedPdfNames(prefs);
    final errLog = await GoogleSyncService.getLastError();
    if (!mounted) return;
    setState(() {
      _folderIdCtrl.text = prefs.getString('drive_folder_id') ?? '';
      _folderName = prefs.getString('drive_folder_name') ?? '';
      _photosFolderIdCtrl.text = prefs.getString('photos_folder_id') ?? '';
      _photosFolderName = prefs.getString('photos_folder_name') ?? '';
      _baseExcelIdCtrl.text = prefs.getString('base_excel_id') ?? '';
      _baseExcelName = prefs.getString('base_excel_name') ?? '';
      _authorCtrl.text = prefs.getString('author_name') ?? '';
      _diagEnabled = prefs.getBool('diag_coords_enabled') ?? false;
      _ocrModeEnabled = prefs.getBool('use_red_ocr_indexer') ?? false;
      _lampMaskCtrl.text = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;

      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      _offsetXCtrl.text = _formatOffset(ox);
      _offsetYCtrl.text = _formatOffset(oy);

      _loadedPdfs = pdfs;
      _lastErrorLog = errLog;
    });
  }

  String _formatOffset(double val) {
    return val == val.roundToDouble() ? val.toInt().toString() : val.toString();
  }

  double _parseOffset(String raw, double fallback) {
    final parsed = double.tryParse(raw.trim().replaceAll(',', '.'));
    return parsed ?? fallback;
  }

  String _resolvedMaskValue() {
    final m = _lampMaskCtrl.text.trim();
    return m.isEmpty ? IdUtils.defaultLampMask : m;
  }

  Future<void> _saveAdvancedParamsToPrefs(SharedPreferences prefs) async {
    final double ox = _parseOffset(_offsetXCtrl.text, PdfIndexerService.defaultOffsetX);
    final double oy = _parseOffset(_offsetYCtrl.text, PdfIndexerService.defaultOffsetY);
    final maskVal = _resolvedMaskValue();
    _offsetXCtrl.text = _formatOffset(ox);
    _offsetYCtrl.text = _formatOffset(oy);
    _lampMaskCtrl.text = maskVal;
    await prefs.setDouble('pdf_offset_x', ox);
    await prefs.setDouble('pdf_offset_y', oy);
    await prefs.setString('lamp_number_mask', maskVal);
  }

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

  Future<void> _saveAdvancedOnly() async {
    setState(() {
      _busy = true;
      _statusLog = 'Zapisywanie parametrów zaawansowanych...';
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      final maskVal = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
      if (!mounted) return;
      setState(() {
        _statusLog =
            'Zapisano X=${_formatOffset(ox)}, Y=${_formatOffset(oy)}, Maska: "$maskVal".${_loadedPdfs.isNotEmpty ? " Kliknij „Przeindeksuj wczytane PDF”, aby odświeżyć punkty na mapie." : ""}';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) setState(() => _statusLog = 'Błąd zapisu parametrów: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleDiagMode(bool val) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('diag_coords_enabled', val);
    if (!mounted) return;
    setState(() {
      _diagEnabled = val;
      _statusLog = val
          ? 'Włączono diagnostykę współrzędnych AP na mapie (żółty pasek).'
          : 'Wyłączono diagnostykę współrzędnych AP na mapie.';
    });
  }

  Future<void> _recordError(Object error, [StackTrace? st]) async {
    final full = '$error${st != null ? '\n\n--- STACKTRACE ---\n$st' : ''}';
    await GoogleSyncService.saveLastError(full);
    if (mounted) {
      setState(() => _lastErrorLog = full);
    }
  }

  Future<void> _clearErrorLog() async {
    await GoogleSyncService.clearLastError();
    if (mounted) {
      setState(() => _lastErrorLog = '');
    }
  }

  Future<void> _copyErrorToClipboard() async {
    if (_lastErrorLog.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _lastErrorLog));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Skopiowano treść błędu do schowka.')),
      );
    }
  }

  Future<void> _signInGoogle() async {
    setState(() {
      _busy = true;
      _statusLog = 'Logowanie do konta Google...';
    });
    try {
      final acc = await GoogleSyncService.instance.signInInteractive();
      if (acc != null) {
        final prefs = await SharedPreferences.getInstance();
        await _clearErrorLog();
        final savedAuthor = prefs.getString('author_name')?.trim() ?? '';
        if (!mounted) return;
        setState(() {
          if (_authorCtrl.text.trim().isEmpty && savedAuthor.isNotEmpty) {
            _authorCtrl.text = savedAuthor;
          }
          _statusLog = 'Zalogowano jako: ${acc.email}';
        });
      } else {
        if (!mounted) return;
        setState(() => _statusLog = 'Anulowano logowanie (wybór konta zamknięty przez użytkownika).');
      }
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd logowania Google:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickDriveFolder({required bool forPhotos}) async {
    setState(() {
      _busy = true;
      _statusLog = 'Pobieranie listy folderów z Dysku Google...';
    });
    try {
      final folders = await GoogleSyncService.instance.listDriveFolders();
      if (!mounted) return;
      setState(() => _busy = false);

      if (folders.isEmpty) {
        setState(() => _statusLog = 'Nie znaleziono żadnych folderów na Twoim Dysku Google.');
        return;
      }

      final picked = await showDialog<DriveItemInfo>(
        context: context,
        builder: (ctx) => _DrivePickerDialog(
          title: forPhotos ? 'Wybierz folder na zdjęcia' : 'Wybierz folder roboczy na Dysku Google',
          items: folders,
          icon: Icons.folder,
        ),
      );

      if (picked != null) {
        final prefs = await SharedPreferences.getInstance();
        if (forPhotos) {
          _photosFolderIdCtrl.text = picked.id;
          await _persistDriveSelection(prefs, photosFolderName: picked.name);
        } else {
          _folderIdCtrl.text = picked.id;
          await _persistDriveSelection(
            prefs,
            folderName: picked.name,
            photosFolderName: _photosFolderIdCtrl.text.trim().isEmpty ? picked.name : null,
          );
        }
        if (!mounted) return;
        setState(() {
          _statusLog = 'Wybrano i zapisano folder: ${picked.name}';
        });
      }
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) {
        setState(() {
          _busy = false;
          _statusLog = 'Błąd pobierania folderów:\n$e';
        });
      }
    }
  }

  Future<void> _pickBaseExcelFromDrive() async {
    setState(() {
      _busy = true;
      _statusLog = 'Szukanie arkuszy Google Sheets na Dysku Google...';
    });
    try {
      final folderId = _folderIdCtrl.text.trim();
      var files = await GoogleSyncService.instance.listGoogleSpreadsheets(
        insideFolderId: folderId.isNotEmpty ? folderId : null,
      );
      if (files.isEmpty && folderId.isNotEmpty) {
        files = await GoogleSyncService.instance.listGoogleSpreadsheets();
      }
      if (!mounted) return;
      setState(() => _busy = false);

      if (files.isEmpty) {
        setState(() => _statusLog = 'Nie znaleziono arkuszy Google Sheets na Dysku Google.');
        return;
      }

      final picked = await showDialog<DriveItemInfo>(
        context: context,
        builder: (ctx) => _DrivePickerDialog(
          title: 'Wybierz arkusz bazy (Google Sheets)',
          items: files,
          icon: Icons.table_chart,
        ),
      );

      if (picked != null) {
        final prefs = await SharedPreferences.getInstance();
        _baseExcelIdCtrl.text = picked.id;
        await _persistDriveSelection(prefs, baseExcelName: picked.name);
        if (!mounted) return;
        setState(() {
          _statusLog = 'Wybrano i zapisano arkusz Google Sheets: ${picked.name}';
        });
      }
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) {
        setState(() {
          _busy = false;
          _statusLog = 'Błąd pobierania listy arkuszy Google Sheets:\n$e';
        });
      }
    }
  }

  Future<void> _saveAndSync() async {
    setState(() {
      _busy = true;
      _statusLog = 'Zapisywanie ustawień i pobieranie danych z Google Sheets...';
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      await GoogleSyncService.setCustomAuthor(_authorCtrl.text);
      await prefs.setBool('diag_coords_enabled', _diagEnabled);
      await _persistDriveSelection(prefs);

      final msg = await GoogleSyncService.instance.pullSheetStateToLocal();
      await _clearErrorLog();
      if (!mounted) return;
      setState(() {
        _authorCtrl.text = prefs.getString('author_name') ?? _authorCtrl.text;
        _statusLog = msg;
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd synchronizacji:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _prefillInventoryModelsInSheet() async {
    setState(() {
      _busy = true;
      _statusLog = 'Wstępne szacowanie modeli z mapy oraz uzupełnianie pojemności i dat zrobionych opraw...';
    });
    try {
      final msg = await GoogleSyncService.instance.prefillInventoryModelsAndHistoryInSheet();
      final pullMsg = await GoogleSyncService.instance.pullSheetStateToLocal();
      await _clearErrorLog();
      if (!mounted) return;
      setState(() {
        _statusLog = '$msg\n$pullMsg';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd wstępnej inwentaryzacji:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importPdfs() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      allowMultiple: true,
    );
    if (result == null || result.files.isEmpty) return;

    setState(() {
      _busy = true;
      _statusLog = 'Indeksowanie wybranych rzutów PDF...';
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      final maskVal = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
      final knownIds = await _collectKnownLampIds();

      final pdfStoreDir = await _getPdfStorageDir();
      final currentList = (prefs.getStringList('loaded_pdfs') ?? <String>[]).toSet();

      final existingNormKeys = currentList.map(_normalizePdfKey).toSet();
      int totalIndexed = 0;
      int importedFiles = 0;
      int skippedDuplicates = 0;
      for (final f in result.files) {
        final srcPath = f.path;
        if (srcPath == null) continue;
        final pdfName = p.basename(f.name.isNotEmpty ? f.name : srcPath);
        final normKey = _normalizePdfKey(pdfName);
        if (currentList.any((e) => p.basename(e).toLowerCase() == pdfName.toLowerCase()) ||
            existingNormKeys.contains(normKey)) {
          skippedDuplicates++;
          continue;
        }
        final storedFile = File(p.join(pdfStoreDir.path, pdfName));
        if (srcPath != storedFile.path) {
          await File(srcPath).copy(storedFile.path);
        }
        final count = await PdfIndexerService.indexPdfFile(
          storedFile.path,
          pdfName,
          offsetX: ox,
          offsetY: oy,
          lampMask: maskVal,
          knownIds: knownIds,
        );
        currentList.add(pdfName);
        existingNormKeys.add(normKey);
        totalIndexed += count;
        importedFiles++;
      }

      final sortedPdfs = currentList.toList()..sort();
      await prefs.setStringList('loaded_pdfs', sortedPdfs);

      String excelMsg = '';
      if (_baseExcelIdCtrl.text.trim().isNotEmpty) {
        try {
          excelMsg = '\n${await GoogleSyncService.instance.updateDrawingNamesAndModelsInSheet()}';
        } catch (e, st) {
          await _recordError(e, st);
          excelMsg = '\n(Nie zaktualizowano arkusza Google Sheets: $e)';
        }
      }

      await _loadPrefs();
      if (!mounted) return;
      setState(() {
        _statusLog =
            'Zaindeksowano $totalIndexed opraw z $importedFiles plików PDF (X=${_formatOffset(ox)}, Y=${_formatOffset(oy)}, maska: "$maskVal").$excelMsg' + (skippedDuplicates > 0 ? ' (pominięto duplikaty: $skippedDuplicates)' : '');
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd indeksowania PDF:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reindexExistingPdfs() async {
    setState(() {
      _busy = true;
      _statusLog = 'Przeindeksowywanie wczytanych rzutów PDF...';
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      final maskVal = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
      final knownIds = await _collectKnownLampIds();

      final pdfNames = await _fetchAndSyncLoadedPdfNames(prefs);
      int totalIndexed = 0;
      int reindexedCount = 0;
      final List<String> missingFiles = [];

      for (final pdfName in pdfNames) {
        final localPath = await _resolveLocalPdfPath(pdfName);
        if (localPath == null) {
          missingFiles.add(pdfName);
          continue;
        }
        final count = await PdfIndexerService.indexPdfFile(
          localPath,
          p.basename(pdfName),
          offsetX: ox,
          offsetY: oy,
          lampMask: maskVal,
          knownIds: knownIds,
        );
        totalIndexed += count;
        reindexedCount++;
      }

      await _loadPrefs();
      if (!mounted) return;
      final missingNote = missingFiles.isNotEmpty
          ? '\nBrak lokalnego pliku PDF dla: ${missingFiles.join(', ')} (wczytaj je ponownie).'
          : '';
      setState(() {
        _statusLog =
            'Przeindeksowano $totalIndexed opraw z $reindexedCount planów PDF (X=${_formatOffset(ox)}, Y=${_formatOffset(oy)}, maska: "$maskVal").$missingNote';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd przeindeksowania PDF:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runRedOcrCalibration({String? singlePdfName}) async {
    if (_busy || _ocrRunning) return;
    final prefs = await SharedPreferences.getInstance();
    final maskVal = _resolvedMaskValue();
    final knownIds = await _collectKnownLampIds();
    final targetNames = singlePdfName != null
        ? [singlePdfName]
        : await _fetchAndSyncLoadedPdfNames(prefs);

    final List<({String pdfName, String filePath})> plansToScan = [];
    for (final name in targetNames) {
      final resolved = await _resolveLocalPdfPath(name);
      if (resolved != null) {
        plansToScan.add((pdfName: p.basename(name), filePath: resolved));
      }
    }
    if (plansToScan.isEmpty) {
      if (mounted) {
        setState(() => _statusLog = 'Brak lokalnych plików PDF do skanowania OCR.');
      }
      return;
    }

    setState(() {
      _busy = true;
      _ocrRunning = true;
      _ocrCancelRequested = false;
      _ocrProgressValue = 0.0;
      _ocrProgressHeader = 'Przygotowanie skanera OCR…';
      _ocrLiveLogs.clear();
    });

    try {
      final summary = await RedOcrCalibratorService.calibratePlans(
        plans: plansToScan,
        knownIds: knownIds,
        lampMask: maskVal,
        isCancelled: () => _ocrCancelRequested,
        onProgress: (prog) {
          if (!mounted) return;
          setState(() {
            _ocrProgressValue = prog.fraction;
            _ocrProgressHeader =
                'Plan ${prog.currentPlanIndex}/${prog.totalPlans}: ${prog.currentPlanName} '
                '(${(prog.fraction * 100).round()}%)';
            _ocrLiveLogs.add(prog.logLine);
            if (_ocrLiveLogs.length > 60) {
              _ocrLiveLogs.removeAt(0);
            }
          });
        },
      );

      String sheetMsg = '';
      if (!_ocrCancelRequested &&
          _baseExcelIdCtrl.text.trim().isNotEmpty &&
          summary.pinsByPdf.isNotEmpty) {
        if (mounted) {
          setState(() => _ocrProgressHeader = 'Zapisywanie współrzędnych OCR: do Google Sheets…');
        }
        try {
          sheetMsg = '\n${await GoogleSyncService.instance.pushOcrCoordinatesToSheet(summary.pinsByPdf)}';
        } catch (e, st) {
          await _recordError(e, st);
          sheetMsg = '\n(Błąd wysyłki OCR: do arkusza: $e)';
        }
      }

      await _loadPrefs();
      if (!mounted) return;
      setState(() {
        _statusLog = _ocrCancelRequested
            ? 'Przerwano skanowanie OCR przez użytkownika.'
            : 'Skanowanie czerwonych numerów OCR zakończone: wykryto ${summary.totalPinsCreated} opraw na ${summary.plansProcessed} planach.$sheetMsg';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) {
        setState(() => _statusLog = 'Błąd kalibracji OCR:\n$e');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _ocrRunning = false;
        });
      }
    }
  }

  @override
  void dispose() {

    _folderIdCtrl.dispose();
    _photosFolderIdCtrl.dispose();
    _baseExcelIdCtrl.dispose();
    _authorCtrl.dispose();
    _offsetXCtrl.dispose();
    _offsetYCtrl.dispose();
    _lampMaskCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final userEmail = GoogleSyncService.instance.currentUser?.email;

    return Scaffold(
      appBar: AppBar(title: const Text('Ustawienia i Synchronizacja')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('1. Rzuty PDF (offline)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  ElevatedButton.icon(
                    onPressed: _busy ? null : _importPdfs,
                    icon: const Icon(Icons.picture_as_pdf),
                    label: const Text('Wczytaj pliki PDF (E-01, E-02, E-03...)'),
                  ),
                  if (_loadedPdfs.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text('Wczytane rzuty (${_loadedPdfs.length}):', style: const TextStyle(fontWeight: FontWeight.w600)),
                    ..._loadedPdfs.map(
                      (n) => Row(
                        children: [
                          Expanded(
                            child: Text('• ${p.basename(n)}', style: const TextStyle(fontSize: 13)),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline, size: 18, color: Colors.red),
                            tooltip: 'Usuń rzut PDF',
                            visualDensity: VisualDensity.compact,
                            onPressed: _busy ? null : () => _deletePdfFromApp(n),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('2. Konto Google i Dysk Google', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          userEmail != null ? 'Zalogowano: $userEmail' : 'Nie zalogowano do konta Google',
                          style: TextStyle(color: userEmail != null ? Colors.green.shade800 : Colors.red.shade800),
                        ),
                      ),
                      ElevatedButton(
                        onPressed: _busy ? null : _signInGoogle,
                        child: Text(userEmail != null ? 'Zmień konto' : 'Zaloguj przez Google'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _authorCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Imię / inicjały / e-mail technika (kolumna Autor)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text('Folder roboczy na Dysku Google (opcjonalny filtr arkuszy):', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : () => _pickDriveFolder(forPhotos: false),
                          icon: const Icon(Icons.folder_open),
                          label: Text(
                            _folderName.isNotEmpty
                                ? _folderName
                                : (_folderIdCtrl.text.trim().isNotEmpty
                                    ? 'Folder zapisany (${_folderIdCtrl.text.trim()})'
                                    : 'Wybierz folder z Dysku Google'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text('Folder na zdjęcia z Dysku Google:', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : () => _pickDriveFolder(forPhotos: true),
                          icon: const Icon(Icons.photo_library_outlined),
                          label: Text(
                            _photosFolderName.isNotEmpty
                                ? _photosFolderName
                                : (_photosFolderIdCtrl.text.trim().isNotEmpty
                                    ? 'Folder zdjęć zapisany (${_photosFolderIdCtrl.text.trim()})'
                                    : 'Wybierz folder na zdjęcia'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text('Arkusz bazy danych (Google Sheets):', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : _pickBaseExcelFromDrive,
                          icon: const Icon(Icons.table_chart_outlined),
                          label: Text(
                            _baseExcelName.isNotEmpty
                                ? _baseExcelName
                                : (_baseExcelIdCtrl.text.trim().isNotEmpty
                                    ? 'Plik Excel zapisany (${_baseExcelIdCtrl.text.trim()})'
                                    : 'Wybierz plik Excel z Dysku Google'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text('Zaawansowane', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    children: [
                      const SizedBox(height: 6),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Skaner czerwonych numerów (OCR)', style: TextStyle(fontSize: 13)),
                        subtitle: const Text(
                          'Kafelkowy odczyt czerwonych etykiet z PDF (offset=0) i zapis z prefiksem OCR: do arkusza',
                          style: TextStyle(fontSize: 11),
                        ),
                        value: _ocrModeEnabled,
                        onChanged: _busy
                            ? null
                            : (val) async {
                                final prefs = await SharedPreferences.getInstance();
                                await prefs.setBool('use_red_ocr_indexer', val);
                                if (!mounted) return;
                                setState(() {
                                  _ocrModeEnabled = val;
                                  _statusLog = val
                                      ? 'Włączono tryb skanera czerwonych numerów (OCR).'
                                      : 'Wyłączono tryb skanera OCR (przywrócono standardowy indekser PDF).';
                                });
                              },
                      ),
                      if (_ocrModeEnabled && _loadedPdfs.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.icon(
                              onPressed: _busy ? null : () => _runRedOcrCalibration(),
                              icon: const Icon(Icons.document_scanner_outlined, size: 18),
                              label: const Text('Skanuj wszystkie plany (OCR)'),
                            ),
                            if (_ocrRunning)
                              OutlinedButton.icon(
                                onPressed: () => setState(() => _ocrCancelRequested = true),
                                icon: const Icon(Icons.stop, color: Colors.red, size: 18),
                                label: const Text('Przerwij'),
                              ),
                          ],
                        ),
                      ],
                      if (_ocrRunning || _ocrLiveLogs.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.indigo.shade50,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.indigo.shade200),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (_ocrProgressHeader.isNotEmpty)
                                Text(
                                  _ocrProgressHeader,
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                                ),
                              if (_ocrRunning) ...[
                                const SizedBox(height: 6),
                                LinearProgressIndicator(value: _ocrProgressValue > 0 ? _ocrProgressValue : null),
                              ],
                              if (_ocrLiveLogs.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                SizedBox(
                                  height: 110,
                                  child: SingleChildScrollView(
                                    reverse: true,
                                    child: SelectableText(
                                      _ocrLiveLogs.join('\n'),
                                      style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],

                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Diagnostyka współrzędnych AP na mapie', style: TextStyle(fontSize: 13)),
                        subtitle: const Text('Pokazuje żółtą belkę z koordynatami oprawy na mapie', style: TextStyle(fontSize: 11)),
                        value: _diagEnabled,
                        onChanged: _busy ? null : _toggleDiagMode,
                      ),

                      const SizedBox(height: 6),
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () async {
                                final prefs = await SharedPreferences.getInstance();
                                final diag = prefs.getString('last_conflict_diag')?.trim() ?? '';
                                final text = diag.isNotEmpty
                                    ? diag
                                    : (_lastErrorLog.isNotEmpty ? _lastErrorLog : 'Brak zapisanego logu diagnostycznego.');
                                await Clipboard.setData(ClipboardData(text: text));
                                if (!mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('Skopiowano log diagnostyczny do schowka.')),
                                );
                              },
                        icon: const Icon(Icons.copy_all_outlined, size: 18),
                        label: const Text('Kopiuj log diagnostyczny'),
                      ),
                      const Divider(height: 16),
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Maska Numeracji Lamp (fallback gdy brak w arkuszu; x = znak):',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _lampMaskCtrl,
                        textCapitalization: TextCapitalization.characters,
                        decoration: const InputDecoration(
                          labelText: 'Maska Numeracji Lamp',
                          hintText: 'xx-xx-xxxx-xxxx',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Korekta pozycji napisów na mapie PDF (X, Y):',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _offsetXCtrl,
                              keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
                              decoration: const InputDecoration(
                                labelText: 'X =',
                                hintText: '7',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _offsetYCtrl,
                              keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
                              decoration: const InputDecoration(
                                labelText: 'Y =',
                                hintText: '-13',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: _busy ? null : _saveAdvancedOnly,
                              icon: const Icon(Icons.save_outlined),
                              label: const Text('Zapisz X, Y i maskę'),
                            ),
                            if (_loadedPdfs.isNotEmpty)
                              OutlinedButton.icon(
                                onPressed: _busy ? null : _reindexExistingPdfs,
                                icon: const Icon(Icons.refresh),
                                label: const Text('Przeindeksuj wczytane PDF'),
                              ),
                          ],
                        ),
                      ),
                      const Divider(height: 20),
                      TextField(
                        controller: _folderIdCtrl,
                        decoration: const InputDecoration(
                          labelText: 'ID folderu roboczego Google Drive',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _photosFolderIdCtrl,
                        decoration: const InputDecoration(
                          labelText: 'ID folderu zdjęć Google Drive',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _baseExcelIdCtrl,
                        decoration: const InputDecoration(
                          labelText: 'ID arkusza Google Sheets (spreadsheetId)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _saveAndSync,
                      icon: const Icon(Icons.cloud_download),
                      label: const Text('ZAPISZ USTAWIENIA I POBIERZ Z GOOGLE SHEETS'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _prefillInventoryModelsInSheet,
                      icon: const Icon(Icons.auto_fix_high),
                      label: const Text('WSTĘPNIE UZUPEŁNIJ MODELE (?) I POJEMNOŚCI ZROBIONYCH'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_statusLog.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.blueGrey.shade50,
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(_statusLog, style: const TextStyle(fontSize: 13)),
            ),
          ],
          if (_lastErrorLog.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              color: Colors.red.shade50,
              child: ExpansionTile(
                initiallyExpanded: true,
                title: Text(
                  'Ostatni błąd i stacktrace (do skopiowania)',
                  style: TextStyle(color: Colors.red.shade900, fontWeight: FontWeight.bold, fontSize: 14),
                ),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: Colors.red.shade200),
                          ),
                          child: SelectableText(
                            _lastErrorLog,
                            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton.icon(
                              onPressed: _copyErrorToClipboard,
                              icon: const Icon(Icons.copy, size: 18),
                              label: const Text('Kopiuj błąd'),
                            ),
                            const SizedBox(width: 8),
                            TextButton.icon(
                              onPressed: _clearErrorLog,
                              icon: const Icon(Icons.delete_outline, size: 18),
                              label: const Text('Wyczyść'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
            const Divider(),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('Wersja aplikacji'),
              subtitle: Text(
                const String.fromEnvironment('BUILD_DATE', defaultValue: '').isNotEmpty
                    ? '${const String.fromEnvironment('APP_VERSION', defaultValue: '1.1.0+local')} (${const String.fromEnvironment('BUILD_SHA', defaultValue: 'dev')}) • ${const String.fromEnvironment('BUILD_DATE', defaultValue: '')}'
                    : '${const String.fromEnvironment('APP_VERSION', defaultValue: '1.1.0+local')} (${const String.fromEnvironment('BUILD_SHA', defaultValue: 'dev')})',
              ),
            ),
        ],
      ),
    );
  }
}

class _DrivePickerDialog extends StatefulWidget {
  final String title;
  final List<DriveItemInfo> items;
  final IconData icon;

  const _DrivePickerDialog({
    required this.title,
    required this.items,
    required this.icon,
  });

  @override
  State<_DrivePickerDialog> createState() => _DrivePickerDialogState();
}

class _DrivePickerDialogState extends State<_DrivePickerDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final filtered = widget.items
        .where((it) => it.name.toLowerCase().contains(_query.trim().toLowerCase()))
        .toList();

    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: double.maxFinite,
        height: 400,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Filtruj po nazwie...',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(child: Text('Brak pasujących pozycji.'))
                  : ListView.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (ctx, i) {
                        final item = filtered[i];
                        return ListTile(
                          dense: true,
                          leading: Icon(widget.icon, color: Colors.blueGrey),
                          title: Text(item.name),
                          subtitle: Text(
                            item.isShared ? 'Udostępniony • ${item.id}' : item.id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11),
                          ),
                          onTap: () => Navigator.of(context).pop(item),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Anuluj'),
        ),
      ],
    );
  }
}
), '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (!byNormKey.containsKey(key)) {
        byNormKey[key] = clean;
      } else if (clean.contains('(2)') && !byNormKey[key]!.contains('(2)')) {
        byNormKey[key] = clean;
      }
    }

    final combined = byNormKey.values.toList()..sort();
    await prefs.setStringList('loaded_pdfs', combined);
    if (mounted) {
      setState(() => _loadedPdfs = combined);
    }
    return combined;
  }

  String _normalizePdfKey(String name) {
    var base = p.basename(name.trim()).toLowerCase();
    if (base.endsWith('.pdf')) {
      base = base.substring(0, base.length - 4);
    }
    base = base.replaceAll(RegExp(r'\s*\(\d+\)\s*$'), '');
    base = base.replaceAll(RegExp(r'\.+'), '.');
    base = base.replaceAll(RegExp(r'\s+'), ' ').trim();
    while (base.endsWith('.')) {
      base = base.substring(0, base.length - 1).trim();
    }
    return base;
  }

  Future<void> _deletePdfFromApp(String pdfName) async {
    final baseName = p.basename(pdfName.trim());
    if (baseName.isEmpty) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Usunąć rzut PDF?'),
        content: Text(
          'Czy usunąć plik „$baseName” z aplikacji oraz wszystkie przypisane do niego piny z lokalnej bazy?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Anuluj'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Usuń PDF'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    setState(() => _busy = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      final docsDir = await getApplicationDocumentsDirectory();
      for (final folder in ['rzuty_pdf', 'pdfs']) {
        final f = File(p.join(docsDir.path, folder, baseName));
        if (f.existsSync()) {
          await f.delete();
        }
      }
      final rootF = File(p.join(docsDir.path, baseName));
      if (rootF.existsSync()) {
        await rootF.delete();
      }
      await LocalDb.instance.deletePinsForPdf(baseName);

      final list = (prefs.getStringList('loaded_pdfs') ?? <String>[])
          .where((n) => p.basename(n.trim()).toLowerCase() != baseName.toLowerCase())
          .toList()
        ..sort();
      await prefs.setStringList('loaded_pdfs', list);
      await _loadPrefs();
      if (!mounted) return;
      setState(() {
        _statusLog = 'Usunięto rzut PDF: $baseName oraz powiązane piny.';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _resolveLocalPdfPath(String pdfNameOrPath) async {
    if (File(pdfNameOrPath).existsSync()) {
      return pdfNameOrPath;
    }
    final baseName = p.basename(pdfNameOrPath).trim();
    final targetPrefix = IdUtils.extractPlanPrefix(baseName).toUpperCase();

    final List<File> allLocalPdfs = [];
    final pdfDir = await _getPdfStorageDir();
    if (pdfDir.existsSync()) {
      for (final entity in pdfDir.listSync()) {
        if (entity is File && entity.path.toLowerCase().endsWith('.pdf')) {
          allLocalPdfs.add(entity);
        }
      }
    }

    for (final f in allLocalPdfs) {
      if (p.basename(f.path).toLowerCase() == baseName.toLowerCase()) {
        return f.path;
      }
    }
    if (targetPrefix.isNotEmpty) {
      for (final f in allLocalPdfs) {
        if (IdUtils.extractPlanPrefix(p.basename(f.path)).toUpperCase() == targetPrefix) {
          return f.path;
        }
      }
    }
    return null;
  }

  Future<List<String>> _collectKnownLampIds() async {
    final Set<String> ids = {};
    final statuses = await LocalDb.instance.getAllStatusesMap();
    for (final st in statuses.values) {
      if (st.baseId.trim().isNotEmpty) ids.add(st.baseId.trim());
      if (st.actualId.trim().isNotEmpty && st.actualId.trim().toLowerCase() != 'brak') {
        ids.add(st.actualId.trim());
      }
    }
    final pins = await LocalDb.instance.getAllPins();
    for (final pin in pins) {
      if (pin.rawId.trim().isNotEmpty) ids.add(pin.rawId.trim());
      if (pin.currentId.trim().isNotEmpty) ids.add(pin.currentId.trim());
    }
    return ids.toList();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final pdfs = await _fetchAndSyncLoadedPdfNames(prefs);
    final errLog = await GoogleSyncService.getLastError();
    if (!mounted) return;
    setState(() {
      _folderIdCtrl.text = prefs.getString('drive_folder_id') ?? '';
      _folderName = prefs.getString('drive_folder_name') ?? '';
      _photosFolderIdCtrl.text = prefs.getString('photos_folder_id') ?? '';
      _photosFolderName = prefs.getString('photos_folder_name') ?? '';
      _baseExcelIdCtrl.text = prefs.getString('base_excel_id') ?? '';
      _baseExcelName = prefs.getString('base_excel_name') ?? '';
      _authorCtrl.text = prefs.getString('author_name') ?? '';
      _diagEnabled = prefs.getBool('diag_coords_enabled') ?? false;
      _ocrModeEnabled = prefs.getBool('use_red_ocr_indexer') ?? false;
      _lampMaskCtrl.text = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;

      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      _offsetXCtrl.text = _formatOffset(ox);
      _offsetYCtrl.text = _formatOffset(oy);

      _loadedPdfs = pdfs;
      _lastErrorLog = errLog;
    });
  }

  String _formatOffset(double val) {
    return val == val.roundToDouble() ? val.toInt().toString() : val.toString();
  }

  double _parseOffset(String raw, double fallback) {
    final parsed = double.tryParse(raw.trim().replaceAll(',', '.'));
    return parsed ?? fallback;
  }

  String _resolvedMaskValue() {
    final m = _lampMaskCtrl.text.trim();
    return m.isEmpty ? IdUtils.defaultLampMask : m;
  }

  Future<void> _saveAdvancedParamsToPrefs(SharedPreferences prefs) async {
    final double ox = _parseOffset(_offsetXCtrl.text, PdfIndexerService.defaultOffsetX);
    final double oy = _parseOffset(_offsetYCtrl.text, PdfIndexerService.defaultOffsetY);
    final maskVal = _resolvedMaskValue();
    _offsetXCtrl.text = _formatOffset(ox);
    _offsetYCtrl.text = _formatOffset(oy);
    _lampMaskCtrl.text = maskVal;
    await prefs.setDouble('pdf_offset_x', ox);
    await prefs.setDouble('pdf_offset_y', oy);
    await prefs.setString('lamp_number_mask', maskVal);
  }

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

  Future<void> _saveAdvancedOnly() async {
    setState(() {
      _busy = true;
      _statusLog = 'Zapisywanie parametrów zaawansowanych...';
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      final maskVal = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
      if (!mounted) return;
      setState(() {
        _statusLog =
            'Zapisano X=${_formatOffset(ox)}, Y=${_formatOffset(oy)}, Maska: "$maskVal".${_loadedPdfs.isNotEmpty ? " Kliknij „Przeindeksuj wczytane PDF”, aby odświeżyć punkty na mapie." : ""}';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) setState(() => _statusLog = 'Błąd zapisu parametrów: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleDiagMode(bool val) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('diag_coords_enabled', val);
    if (!mounted) return;
    setState(() {
      _diagEnabled = val;
      _statusLog = val
          ? 'Włączono diagnostykę współrzędnych AP na mapie (żółty pasek).'
          : 'Wyłączono diagnostykę współrzędnych AP na mapie.';
    });
  }

  Future<void> _recordError(Object error, [StackTrace? st]) async {
    final full = '$error${st != null ? '\n\n--- STACKTRACE ---\n$st' : ''}';
    await GoogleSyncService.saveLastError(full);
    if (mounted) {
      setState(() => _lastErrorLog = full);
    }
  }

  Future<void> _clearErrorLog() async {
    await GoogleSyncService.clearLastError();
    if (mounted) {
      setState(() => _lastErrorLog = '');
    }
  }

  Future<void> _copyErrorToClipboard() async {
    if (_lastErrorLog.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _lastErrorLog));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Skopiowano treść błędu do schowka.')),
      );
    }
  }

  Future<void> _signInGoogle() async {
    setState(() {
      _busy = true;
      _statusLog = 'Logowanie do konta Google...';
    });
    try {
      final acc = await GoogleSyncService.instance.signInInteractive();
      if (acc != null) {
        final prefs = await SharedPreferences.getInstance();
        await _clearErrorLog();
        final savedAuthor = prefs.getString('author_name')?.trim() ?? '';
        if (!mounted) return;
        setState(() {
          if (_authorCtrl.text.trim().isEmpty && savedAuthor.isNotEmpty) {
            _authorCtrl.text = savedAuthor;
          }
          _statusLog = 'Zalogowano jako: ${acc.email}';
        });
      } else {
        if (!mounted) return;
        setState(() => _statusLog = 'Anulowano logowanie (wybór konta zamknięty przez użytkownika).');
      }
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd logowania Google:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickDriveFolder({required bool forPhotos}) async {
    setState(() {
      _busy = true;
      _statusLog = 'Pobieranie listy folderów z Dysku Google...';
    });
    try {
      final folders = await GoogleSyncService.instance.listDriveFolders();
      if (!mounted) return;
      setState(() => _busy = false);

      if (folders.isEmpty) {
        setState(() => _statusLog = 'Nie znaleziono żadnych folderów na Twoim Dysku Google.');
        return;
      }

      final picked = await showDialog<DriveItemInfo>(
        context: context,
        builder: (ctx) => _DrivePickerDialog(
          title: forPhotos ? 'Wybierz folder na zdjęcia' : 'Wybierz folder roboczy na Dysku Google',
          items: folders,
          icon: Icons.folder,
        ),
      );

      if (picked != null) {
        final prefs = await SharedPreferences.getInstance();
        if (forPhotos) {
          _photosFolderIdCtrl.text = picked.id;
          await _persistDriveSelection(prefs, photosFolderName: picked.name);
        } else {
          _folderIdCtrl.text = picked.id;
          await _persistDriveSelection(
            prefs,
            folderName: picked.name,
            photosFolderName: _photosFolderIdCtrl.text.trim().isEmpty ? picked.name : null,
          );
        }
        if (!mounted) return;
        setState(() {
          _statusLog = 'Wybrano i zapisano folder: ${picked.name}';
        });
      }
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) {
        setState(() {
          _busy = false;
          _statusLog = 'Błąd pobierania folderów:\n$e';
        });
      }
    }
  }

  Future<void> _pickBaseExcelFromDrive() async {
    setState(() {
      _busy = true;
      _statusLog = 'Szukanie arkuszy Google Sheets na Dysku Google...';
    });
    try {
      final folderId = _folderIdCtrl.text.trim();
      var files = await GoogleSyncService.instance.listGoogleSpreadsheets(
        insideFolderId: folderId.isNotEmpty ? folderId : null,
      );
      if (files.isEmpty && folderId.isNotEmpty) {
        files = await GoogleSyncService.instance.listGoogleSpreadsheets();
      }
      if (!mounted) return;
      setState(() => _busy = false);

      if (files.isEmpty) {
        setState(() => _statusLog = 'Nie znaleziono arkuszy Google Sheets na Dysku Google.');
        return;
      }

      final picked = await showDialog<DriveItemInfo>(
        context: context,
        builder: (ctx) => _DrivePickerDialog(
          title: 'Wybierz arkusz bazy (Google Sheets)',
          items: files,
          icon: Icons.table_chart,
        ),
      );

      if (picked != null) {
        final prefs = await SharedPreferences.getInstance();
        _baseExcelIdCtrl.text = picked.id;
        await _persistDriveSelection(prefs, baseExcelName: picked.name);
        if (!mounted) return;
        setState(() {
          _statusLog = 'Wybrano i zapisano arkusz Google Sheets: ${picked.name}';
        });
      }
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) {
        setState(() {
          _busy = false;
          _statusLog = 'Błąd pobierania listy arkuszy Google Sheets:\n$e';
        });
      }
    }
  }

  Future<void> _saveAndSync() async {
    setState(() {
      _busy = true;
      _statusLog = 'Zapisywanie ustawień i pobieranie danych z Google Sheets...';
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      await GoogleSyncService.setCustomAuthor(_authorCtrl.text);
      await prefs.setBool('diag_coords_enabled', _diagEnabled);
      await _persistDriveSelection(prefs);

      final msg = await GoogleSyncService.instance.pullSheetStateToLocal();
      await _clearErrorLog();
      if (!mounted) return;
      setState(() {
        _authorCtrl.text = prefs.getString('author_name') ?? _authorCtrl.text;
        _statusLog = msg;
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd synchronizacji:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _prefillInventoryModelsInSheet() async {
    setState(() {
      _busy = true;
      _statusLog = 'Wstępne szacowanie modeli z mapy oraz uzupełnianie pojemności i dat zrobionych opraw...';
    });
    try {
      final msg = await GoogleSyncService.instance.prefillInventoryModelsAndHistoryInSheet();
      final pullMsg = await GoogleSyncService.instance.pullSheetStateToLocal();
      await _clearErrorLog();
      if (!mounted) return;
      setState(() {
        _statusLog = '$msg\n$pullMsg';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd wstępnej inwentaryzacji:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importPdfs() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      allowMultiple: true,
    );
    if (result == null || result.files.isEmpty) return;

    setState(() {
      _busy = true;
      _statusLog = 'Indeksowanie wybranych rzutów PDF...';
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      final maskVal = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
      final knownIds = await _collectKnownLampIds();

      final pdfStoreDir = await _getPdfStorageDir();
      final currentList = (prefs.getStringList('loaded_pdfs') ?? <String>[]).toSet();

      final existingNormKeys = currentList.map(_normalizePdfKey).toSet();
      int totalIndexed = 0;
      int importedFiles = 0;
      int skippedDuplicates = 0;
      for (final f in result.files) {
        final srcPath = f.path;
        if (srcPath == null) continue;
        final pdfName = p.basename(f.name.isNotEmpty ? f.name : srcPath);
        final normKey = _normalizePdfKey(pdfName);
        if (currentList.any((e) => p.basename(e).toLowerCase() == pdfName.toLowerCase()) ||
            existingNormKeys.contains(normKey)) {
          skippedDuplicates++;
          continue;
        }
        final storedFile = File(p.join(pdfStoreDir.path, pdfName));
        if (srcPath != storedFile.path) {
          await File(srcPath).copy(storedFile.path);
        }
        final count = await PdfIndexerService.indexPdfFile(
          storedFile.path,
          pdfName,
          offsetX: ox,
          offsetY: oy,
          lampMask: maskVal,
          knownIds: knownIds,
        );
        currentList.add(pdfName);
        existingNormKeys.add(normKey);
        totalIndexed += count;
        importedFiles++;
      }

      final sortedPdfs = currentList.toList()..sort();
      await prefs.setStringList('loaded_pdfs', sortedPdfs);

      String excelMsg = '';
      if (_baseExcelIdCtrl.text.trim().isNotEmpty) {
        try {
          excelMsg = '\n${await GoogleSyncService.instance.updateDrawingNamesAndModelsInSheet()}';
        } catch (e, st) {
          await _recordError(e, st);
          excelMsg = '\n(Nie zaktualizowano arkusza Google Sheets: $e)';
        }
      }

      await _loadPrefs();
      if (!mounted) return;
      setState(() {
        _statusLog =
            'Zaindeksowano $totalIndexed opraw z $importedFiles plików PDF (X=${_formatOffset(ox)}, Y=${_formatOffset(oy)}, maska: "$maskVal").$excelMsg' + (skippedDuplicates > 0 ? ' (pominięto duplikaty: $skippedDuplicates)' : '');
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd indeksowania PDF:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reindexExistingPdfs() async {
    setState(() {
      _busy = true;
      _statusLog = 'Przeindeksowywanie wczytanych rzutów PDF...';
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveAdvancedParamsToPrefs(prefs);
      final double ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final double oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
      final maskVal = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
      final knownIds = await _collectKnownLampIds();

      final pdfNames = await _fetchAndSyncLoadedPdfNames(prefs);
      int totalIndexed = 0;
      int reindexedCount = 0;
      final List<String> missingFiles = [];

      for (final pdfName in pdfNames) {
        final localPath = await _resolveLocalPdfPath(pdfName);
        if (localPath == null) {
          missingFiles.add(pdfName);
          continue;
        }
        final count = await PdfIndexerService.indexPdfFile(
          localPath,
          p.basename(pdfName),
          offsetX: ox,
          offsetY: oy,
          lampMask: maskVal,
          knownIds: knownIds,
        );
        totalIndexed += count;
        reindexedCount++;
      }

      await _loadPrefs();
      if (!mounted) return;
      final missingNote = missingFiles.isNotEmpty
          ? '\nBrak lokalnego pliku PDF dla: ${missingFiles.join(', ')} (wczytaj je ponownie).'
          : '';
      setState(() {
        _statusLog =
            'Przeindeksowano $totalIndexed opraw z $reindexedCount planów PDF (X=${_formatOffset(ox)}, Y=${_formatOffset(oy)}, maska: "$maskVal").$missingNote';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (!mounted) return;
      setState(() => _statusLog = 'Błąd przeindeksowania PDF:\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runRedOcrCalibration({String? singlePdfName}) async {
    if (_busy || _ocrRunning) return;
    final prefs = await SharedPreferences.getInstance();
    final maskVal = _resolvedMaskValue();
    final knownIds = await _collectKnownLampIds();
    final targetNames = singlePdfName != null
        ? [singlePdfName]
        : await _fetchAndSyncLoadedPdfNames(prefs);

    final List<({String pdfName, String filePath})> plansToScan = [];
    for (final name in targetNames) {
      final resolved = await _resolveLocalPdfPath(name);
      if (resolved != null) {
        plansToScan.add((pdfName: p.basename(name), filePath: resolved));
      }
    }
    if (plansToScan.isEmpty) {
      if (mounted) {
        setState(() => _statusLog = 'Brak lokalnych plików PDF do skanowania OCR.');
      }
      return;
    }

    setState(() {
      _busy = true;
      _ocrRunning = true;
      _ocrCancelRequested = false;
      _ocrProgressValue = 0.0;
      _ocrProgressHeader = 'Przygotowanie skanera OCR…';
      _ocrLiveLogs.clear();
    });

    try {
      final summary = await RedOcrCalibratorService.calibratePlans(
        plans: plansToScan,
        knownIds: knownIds,
        lampMask: maskVal,
        isCancelled: () => _ocrCancelRequested,
        onProgress: (prog) {
          if (!mounted) return;
          setState(() {
            _ocrProgressValue = prog.fraction;
            _ocrProgressHeader =
                'Plan ${prog.currentPlanIndex}/${prog.totalPlans}: ${prog.currentPlanName} '
                '(${(prog.fraction * 100).round()}%)';
            _ocrLiveLogs.add(prog.logLine);
            if (_ocrLiveLogs.length > 60) {
              _ocrLiveLogs.removeAt(0);
            }
          });
        },
      );

      String sheetMsg = '';
      if (!_ocrCancelRequested &&
          _baseExcelIdCtrl.text.trim().isNotEmpty &&
          summary.pinsByPdf.isNotEmpty) {
        if (mounted) {
          setState(() => _ocrProgressHeader = 'Zapisywanie współrzędnych OCR: do Google Sheets…');
        }
        try {
          sheetMsg = '\n${await GoogleSyncService.instance.pushOcrCoordinatesToSheet(summary.pinsByPdf)}';
        } catch (e, st) {
          await _recordError(e, st);
          sheetMsg = '\n(Błąd wysyłki OCR: do arkusza: $e)';
        }
      }

      await _loadPrefs();
      if (!mounted) return;
      setState(() {
        _statusLog = _ocrCancelRequested
            ? 'Przerwano skanowanie OCR przez użytkownika.'
            : 'Skanowanie czerwonych numerów OCR zakończone: wykryto ${summary.totalPinsCreated} opraw na ${summary.plansProcessed} planach.$sheetMsg';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) {
        setState(() => _statusLog = 'Błąd kalibracji OCR:\n$e');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _ocrRunning = false;
        });
      }
    }
  }

  @override
  void dispose() {

    _folderIdCtrl.dispose();
    _photosFolderIdCtrl.dispose();
    _baseExcelIdCtrl.dispose();
    _authorCtrl.dispose();
    _offsetXCtrl.dispose();
    _offsetYCtrl.dispose();
    _lampMaskCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final userEmail = GoogleSyncService.instance.currentUser?.email;

    return Scaffold(
      appBar: AppBar(title: const Text('Ustawienia i Synchronizacja')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('1. Rzuty PDF (offline)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  ElevatedButton.icon(
                    onPressed: _busy ? null : _importPdfs,
                    icon: const Icon(Icons.picture_as_pdf),
                    label: const Text('Wczytaj pliki PDF (E-01, E-02, E-03...)'),
                  ),
                  if (_loadedPdfs.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text('Wczytane rzuty (${_loadedPdfs.length}):', style: const TextStyle(fontWeight: FontWeight.w600)),
                    ..._loadedPdfs.map(
                      (n) => Row(
                        children: [
                          Expanded(
                            child: Text('• ${p.basename(n)}', style: const TextStyle(fontSize: 13)),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline, size: 18, color: Colors.red),
                            tooltip: 'Usuń rzut PDF',
                            visualDensity: VisualDensity.compact,
                            onPressed: _busy ? null : () => _deletePdfFromApp(n),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('2. Konto Google i Dysk Google', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          userEmail != null ? 'Zalogowano: $userEmail' : 'Nie zalogowano do konta Google',
                          style: TextStyle(color: userEmail != null ? Colors.green.shade800 : Colors.red.shade800),
                        ),
                      ),
                      ElevatedButton(
                        onPressed: _busy ? null : _signInGoogle,
                        child: Text(userEmail != null ? 'Zmień konto' : 'Zaloguj przez Google'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _authorCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Imię / inicjały / e-mail technika (kolumna Autor)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text('Folder roboczy na Dysku Google (opcjonalny filtr arkuszy):', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : () => _pickDriveFolder(forPhotos: false),
                          icon: const Icon(Icons.folder_open),
                          label: Text(
                            _folderName.isNotEmpty
                                ? _folderName
                                : (_folderIdCtrl.text.trim().isNotEmpty
                                    ? 'Folder zapisany (${_folderIdCtrl.text.trim()})'
                                    : 'Wybierz folder z Dysku Google'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text('Folder na zdjęcia z Dysku Google:', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : () => _pickDriveFolder(forPhotos: true),
                          icon: const Icon(Icons.photo_library_outlined),
                          label: Text(
                            _photosFolderName.isNotEmpty
                                ? _photosFolderName
                                : (_photosFolderIdCtrl.text.trim().isNotEmpty
                                    ? 'Folder zdjęć zapisany (${_photosFolderIdCtrl.text.trim()})'
                                    : 'Wybierz folder na zdjęcia'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text('Arkusz bazy danych (Google Sheets):', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : _pickBaseExcelFromDrive,
                          icon: const Icon(Icons.table_chart_outlined),
                          label: Text(
                            _baseExcelName.isNotEmpty
                                ? _baseExcelName
                                : (_baseExcelIdCtrl.text.trim().isNotEmpty
                                    ? 'Plik Excel zapisany (${_baseExcelIdCtrl.text.trim()})'
                                    : 'Wybierz plik Excel z Dysku Google'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text('Zaawansowane', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    children: [
                      const SizedBox(height: 6),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Skaner czerwonych numerów (OCR)', style: TextStyle(fontSize: 13)),
                        subtitle: const Text(
                          'Kafelkowy odczyt czerwonych etykiet z PDF (offset=0) i zapis z prefiksem OCR: do arkusza',
                          style: TextStyle(fontSize: 11),
                        ),
                        value: _ocrModeEnabled,
                        onChanged: _busy
                            ? null
                            : (val) async {
                                final prefs = await SharedPreferences.getInstance();
                                await prefs.setBool('use_red_ocr_indexer', val);
                                if (!mounted) return;
                                setState(() {
                                  _ocrModeEnabled = val;
                                  _statusLog = val
                                      ? 'Włączono tryb skanera czerwonych numerów (OCR).'
                                      : 'Wyłączono tryb skanera OCR (przywrócono standardowy indekser PDF).';
                                });
                              },
                      ),
                      if (_ocrModeEnabled && _loadedPdfs.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.icon(
                              onPressed: _busy ? null : () => _runRedOcrCalibration(),
                              icon: const Icon(Icons.document_scanner_outlined, size: 18),
                              label: const Text('Skanuj wszystkie plany (OCR)'),
                            ),
                            if (_ocrRunning)
                              OutlinedButton.icon(
                                onPressed: () => setState(() => _ocrCancelRequested = true),
                                icon: const Icon(Icons.stop, color: Colors.red, size: 18),
                                label: const Text('Przerwij'),
                              ),
                          ],
                        ),
                      ],
                      if (_ocrRunning || _ocrLiveLogs.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.indigo.shade50,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.indigo.shade200),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (_ocrProgressHeader.isNotEmpty)
                                Text(
                                  _ocrProgressHeader,
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                                ),
                              if (_ocrRunning) ...[
                                const SizedBox(height: 6),
                                LinearProgressIndicator(value: _ocrProgressValue > 0 ? _ocrProgressValue : null),
                              ],
                              if (_ocrLiveLogs.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                SizedBox(
                                  height: 110,
                                  child: SingleChildScrollView(
                                    reverse: true,
                                    child: SelectableText(
                                      _ocrLiveLogs.join('\n'),
                                      style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],

                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Diagnostyka współrzędnych AP na mapie', style: TextStyle(fontSize: 13)),
                        subtitle: const Text('Pokazuje żółtą belkę z koordynatami oprawy na mapie', style: TextStyle(fontSize: 11)),
                        value: _diagEnabled,
                        onChanged: _busy ? null : _toggleDiagMode,
                      ),

                      const SizedBox(height: 6),
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () async {
                                final prefs = await SharedPreferences.getInstance();
                                final diag = prefs.getString('last_conflict_diag')?.trim() ?? '';
                                final text = diag.isNotEmpty
                                    ? diag
                                    : (_lastErrorLog.isNotEmpty ? _lastErrorLog : 'Brak zapisanego logu diagnostycznego.');
                                await Clipboard.setData(ClipboardData(text: text));
                                if (!mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('Skopiowano log diagnostyczny do schowka.')),
                                );
                              },
                        icon: const Icon(Icons.copy_all_outlined, size: 18),
                        label: const Text('Kopiuj log diagnostyczny'),
                      ),
                      const Divider(height: 16),
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Maska Numeracji Lamp (fallback gdy brak w arkuszu; x = znak):',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _lampMaskCtrl,
                        textCapitalization: TextCapitalization.characters,
                        decoration: const InputDecoration(
                          labelText: 'Maska Numeracji Lamp',
                          hintText: 'xx-xx-xxxx-xxxx',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Korekta pozycji napisów na mapie PDF (X, Y):',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _offsetXCtrl,
                              keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
                              decoration: const InputDecoration(
                                labelText: 'X =',
                                hintText: '7',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _offsetYCtrl,
                              keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
                              decoration: const InputDecoration(
                                labelText: 'Y =',
                                hintText: '-13',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: _busy ? null : _saveAdvancedOnly,
                              icon: const Icon(Icons.save_outlined),
                              label: const Text('Zapisz X, Y i maskę'),
                            ),
                            if (_loadedPdfs.isNotEmpty)
                              OutlinedButton.icon(
                                onPressed: _busy ? null : _reindexExistingPdfs,
                                icon: const Icon(Icons.refresh),
                                label: const Text('Przeindeksuj wczytane PDF'),
                              ),
                          ],
                        ),
                      ),
                      const Divider(height: 20),
                      TextField(
                        controller: _folderIdCtrl,
                        decoration: const InputDecoration(
                          labelText: 'ID folderu roboczego Google Drive',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _photosFolderIdCtrl,
                        decoration: const InputDecoration(
                          labelText: 'ID folderu zdjęć Google Drive',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _baseExcelIdCtrl,
                        decoration: const InputDecoration(
                          labelText: 'ID arkusza Google Sheets (spreadsheetId)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _saveAndSync,
                      icon: const Icon(Icons.cloud_download),
                      label: const Text('ZAPISZ USTAWIENIA I POBIERZ Z GOOGLE SHEETS'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _prefillInventoryModelsInSheet,
                      icon: const Icon(Icons.auto_fix_high),
                      label: const Text('WSTĘPNIE UZUPEŁNIJ MODELE (?) I POJEMNOŚCI ZROBIONYCH'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_statusLog.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.blueGrey.shade50,
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(_statusLog, style: const TextStyle(fontSize: 13)),
            ),
          ],
          if (_lastErrorLog.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              color: Colors.red.shade50,
              child: ExpansionTile(
                initiallyExpanded: true,
                title: Text(
                  'Ostatni błąd i stacktrace (do skopiowania)',
                  style: TextStyle(color: Colors.red.shade900, fontWeight: FontWeight.bold, fontSize: 14),
                ),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: Colors.red.shade200),
                          ),
                          child: SelectableText(
                            _lastErrorLog,
                            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton.icon(
                              onPressed: _copyErrorToClipboard,
                              icon: const Icon(Icons.copy, size: 18),
                              label: const Text('Kopiuj błąd'),
                            ),
                            const SizedBox(width: 8),
                            TextButton.icon(
                              onPressed: _clearErrorLog,
                              icon: const Icon(Icons.delete_outline, size: 18),
                              label: const Text('Wyczyść'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
            const Divider(),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('Wersja aplikacji'),
              subtitle: Text(
                const String.fromEnvironment('BUILD_DATE', defaultValue: '').isNotEmpty
                    ? '${const String.fromEnvironment('APP_VERSION', defaultValue: '1.1.0+local')} (${const String.fromEnvironment('BUILD_SHA', defaultValue: 'dev')}) • ${const String.fromEnvironment('BUILD_DATE', defaultValue: '')}'
                    : '${const String.fromEnvironment('APP_VERSION', defaultValue: '1.1.0+local')} (${const String.fromEnvironment('BUILD_SHA', defaultValue: 'dev')})',
              ),
            ),
        ],
      ),
    );
  }
}

class _DrivePickerDialog extends StatefulWidget {
  final String title;
  final List<DriveItemInfo> items;
  final IconData icon;

  const _DrivePickerDialog({
    required this.title,
    required this.items,
    required this.icon,
  });

  @override
  State<_DrivePickerDialog> createState() => _DrivePickerDialogState();
}

class _DrivePickerDialogState extends State<_DrivePickerDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final filtered = widget.items
        .where((it) => it.name.toLowerCase().contains(_query.trim().toLowerCase()))
        .toList();

    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: double.maxFinite,
        height: 400,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Filtruj po nazwie...',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(child: Text('Brak pasujących pozycji.'))
                  : ListView.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (ctx, i) {
                        final item = filtered[i];
                        return ListTile(
                          dense: true,
                          leading: Icon(widget.icon, color: Colors.blueGrey),
                          title: Text(item.name),
                          subtitle: Text(
                            item.isShared ? 'Udostępniony • ${item.id}' : item.id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11),
                          ),
                          onTap: () => Navigator.of(context).pop(item),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Anuluj'),
        ),
      ],
    );
  }
}
