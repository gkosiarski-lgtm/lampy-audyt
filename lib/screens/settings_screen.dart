import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import '../services/google_sync_service.dart';
import '../services/pdf_indexer_service.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _authorCtrl = TextEditingController();
  final _folderIdCtrl = TextEditingController();
  final _photosFolderIdCtrl = TextEditingController();
  final _baseExcelIdCtrl = TextEditingController();

  String _folderName = '';
  String _photosFolderName = '';
  String _baseExcelName = '';

  String _googleEmail = '';
  List<String> _loadedPdfs = [];
  bool _busy = false;
  String _statusLog = '';
  String _lastErrorLog = '';

  @override
  void initState() {
    super.initState();
    _loadPrefs();
  }

  @override
  void dispose() {
    _authorCtrl.dispose();
    _folderIdCtrl.dispose();
    _photosFolderIdCtrl.dispose();
    _baseExcelIdCtrl.dispose();
    super.dispose();
  }

  Future<void> _recordError(Object error, StackTrace stack) async {
    final formatted = '$error\n\n--- STACKTRACE ---\n$stack';
    await GoogleSyncService.saveLastError(formatted);
    if (mounted) {
      setState(() => _lastErrorLog = formatted);
    }
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final savedErr = await GoogleSyncService.getLastError();
    setState(() {
      _authorCtrl.text = prefs.getString('author_name') ?? '';
      _folderIdCtrl.text = prefs.getString('drive_folder_id') ?? '';
      _photosFolderIdCtrl.text = prefs.getString('photos_folder_id') ?? '';
      _baseExcelIdCtrl.text = prefs.getString('base_excel_id') ?? '';
      _folderName = prefs.getString('drive_folder_name') ?? '';
      _photosFolderName = prefs.getString('photos_folder_name') ?? '';
      _baseExcelName = prefs.getString('base_excel_name') ?? '';
      _googleEmail = GoogleSyncService.instance.currentUser?.email ??
          (prefs.getString('google_user_email') ?? '');
      _loadedPdfs = prefs.getStringList('loaded_pdfs') ?? [];
      _lastErrorLog = savedErr;
    });
  }

  Future<void> _handleGoogleSignIn() async {
    setState(() {
      _busy = true;
      _statusLog = 'Otwieranie logowania Google...';
    });
    try {
      final acc = await GoogleSyncService.instance.signInInteractive();
      setState(() {
        if (acc != null) {
          _googleEmail = acc.email;
          _statusLog = 'Połączono z kontem Google: ${acc.email}';
        } else {
          _statusLog = 'Anulowano logowanie Google.';
        }
      });
    } catch (e, st) {
      await _recordError(e, st);
      setState(() => _statusLog = 'Błąd logowania Google: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<DriveItemInfo?> _showDrivePickerDialog({
    required String title,
    required List<DriveItemInfo> items,
    required IconData itemIcon,
  }) async {
    String query = '';
    return showDialog<DriveItemInfo>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final filtered = items
                .where((it) => it.name.toLowerCase().contains(query.toLowerCase()))
                .toList();
            return AlertDialog(
              title: Text(title),
              content: SizedBox(
                width: double.maxFinite,
                height: 380,
                child: Column(
                  children: [
                    TextField(
                      decoration: const InputDecoration(
                        hintText: 'Filtruj po nazwie...',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (v) => setDialogState(() => query = v),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: filtered.isEmpty
                          ? const Center(child: Text('Brak pasujących pozycji na Dysku Google.'))
                          : ListView.separated(
                              itemCount: filtered.length,
                              separatorBuilder: (_, __) => const Divider(height: 1),
                              itemBuilder: (_, idx) {
                                final it = filtered[idx];
                                return ListTile(
                                  dense: true,
                                  leading: Icon(
                                    itemIcon,
                                    color: it.isShared ? Colors.indigo : Colors.blueGrey,
                                  ),
                                  title: Text(it.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                                  subtitle: Text(
                                    it.isShared ? 'Udostępniony dla Ciebie' : 'Mój dysk',
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  onTap: () => Navigator.of(ctx).pop(it),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(null),
                  child: const Text('Anuluj'),
                ),
              ],
            );
          },
        );
      },
    );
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

      final picked = await _showDrivePickerDialog(
        title: forPhotos ? 'Wybierz folder na zdjęcia' : 'Wybierz folder na pliki Excel',
        items: folders,
        itemIcon: Icons.folder,
      );
      if (picked != null && mounted) {
        final prefs = await SharedPreferences.getInstance();
        setState(() {
          if (forPhotos) {
            _photosFolderIdCtrl.text = picked.id;
            _photosFolderName = picked.name;
          } else {
            _folderIdCtrl.text = picked.id;
            _folderName = picked.name;
            if (_photosFolderIdCtrl.text.trim().isEmpty) {
              _photosFolderIdCtrl.text = picked.id;
              _photosFolderName = picked.name;
            }
          }
          _statusLog = 'Wybrano folder: ${picked.name}';
        });
        await prefs.setString('drive_folder_id', _folderIdCtrl.text.trim());
        await prefs.setString('drive_folder_name', _folderName);
        await prefs.setString('photos_folder_id', _photosFolderIdCtrl.text.trim());
        await prefs.setString('photos_folder_name', _photosFolderName);
      }
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) {
        setState(() {
          _busy = false;
          _statusLog = 'Błąd pobierania folderów: $e';
        });
      }
    }
  }

  Future<void> _pickBaseExcelFromDrive() async {
    setState(() {
      _busy = true;
      _statusLog = 'Pobieranie listy plików Excel (.xlsx) z Dysku Google...';
    });
    try {
      final folderId = _folderIdCtrl.text.trim();
      var files = await GoogleSyncService.instance.listExcelFiles(insideFolderId: folderId);
      if (files.isEmpty && folderId.isNotEmpty) {
        files = await GoogleSyncService.instance.listExcelFiles();
      }
      if (!mounted) return;
      setState(() => _busy = false);

      final picked = await _showDrivePickerDialog(
        title: 'Wybierz bazowy plik Excel (.xlsx)',
        items: files,
        itemIcon: Icons.table_chart,
      );
      if (picked != null && mounted) {
        final prefs = await SharedPreferences.getInstance();
        setState(() {
          _baseExcelIdCtrl.text = picked.id;
          _baseExcelName = picked.name;
          _statusLog = 'Wybrano plik Excel: ${picked.name}';
        });
        await prefs.setString('base_excel_id', picked.id);
        await prefs.setString('base_excel_name', picked.name);
      }
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) {
        setState(() {
          _busy = false;
          _statusLog = 'Błąd pobierania plików Excel: $e';
        });
      }
    }
  }

  double _computeHighDetailDpi(Uint8List pdfBytes) {
    try {
      final doc = PdfDocument(inputBytes: pdfBytes);
      if (doc.pages.count == 0) {
        doc.dispose();
        return 130.0;
      }
      final page = doc.pages[0];
      final double maxPts = math.max(page.size.width, page.size.height);
      doc.dispose();

      // Bezpieczny kompromis między ostrością kafelków 4x3 a pamięcią RAM na Androidzie
      final double calculatedDpi = (3400.0 / maxPts) * 72.0;
      return calculatedDpi.clamp(110.0, 150.0);
    } catch (_) {
      return 130.0;
    }
  }

  Future<void> _saveTwelvePngTiles(
    Uint8List? rgbaBytes,
    int fullW,
    int fullH,
    String pdfDirPath,
    String pdfName,
  ) async {
    if (rgbaBytes == null) return;
    img.Image? fullImage = img.Image.fromBytes(
      width: fullW,
      height: fullH,
      bytes: rgbaBytes.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    rgbaBytes = null;

    const int rows = 3;
    const int cols = 4;
    for (int row = 0; row < rows; row++) {
      for (int col = 0; col < cols; col++) {
        final int x = (col * fullW) ~/ cols;
        final int y = (row * fullH) ~/ rows;
        final int w = ((col + 1) * fullW) ~/ cols - x;
        final int h = ((row + 1) * fullH) ~/ rows - y;

        img.Image? tile = img.copyCrop(fullImage!, x: x, y: y, width: w, height: h);

        img.Image? whiteBg = img.Image(width: w, height: h, numChannels: 3);
        img.fill(whiteBg, color: img.ColorRgb8(255, 255, 255));
        img.compositeImage(whiteBg, tile);
        tile = null;

        Uint8List? pngBytes = img.encodePng(whiteBg, level: 1);
        whiteBg = null;

        final tilePath = p.join(pdfDirPath, '${pdfName}_p0_s4x3_${row}_$col.png');
        await File(tilePath).writeAsBytes(pngBytes, flush: true);
        pngBytes = null;
        await Future.delayed(const Duration(milliseconds: 60));
      }
    }
    fullImage = null;
  }

  Future<void> _pickPdfPlans() async {
    final res = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (res == null || res.files.isEmpty) return;

    setState(() {
      _busy = true;
      _statusLog = 'Krok 1/3: Kopiowanie plików PDF...';
    });

    try {
      final appDir = await getApplicationDocumentsDirectory();
      final pdfDir = Directory(p.join(appDir.path, 'rzuty_pdf'));
      if (!pdfDir.existsSync()) pdfDir.createSync(recursive: true);

      final List<String> names = List.from(_loadedPdfs);
      int totalPins = 0;

      for (int i = 0; i < res.files.length; i++) {
        final f = res.files[i];
        if (f.path == null) continue;

        final destPath = p.join(pdfDir.path, f.name);
        await File(f.path!).copy(destPath);

        if (!mounted) return;
        setState(() => _statusLog = 'Krok 2/
