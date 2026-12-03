import 'dart:io';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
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

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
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
    } catch (e) {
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
    } catch (e) {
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
          _statusLog = 'Wybrano bazowy plik Excel: ${picked.name}';
        });
        await prefs.setString('base_excel_id', picked.id);
        await prefs.setString('base_excel_name', picked.name);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _statusLog = 'Błąd pobierania plików Excel: $e';
        });
      }
    }
  }

  double _computeSafeDpi(Uint8List pdfBytes) {
    final doc = PdfDocument(inputBytes: pdfBytes);
    if (doc.pages.count == 0) {
      doc.dispose();
      return 110.0;
    }
    final page = doc.pages[0];
    final rect = page.cropBox.width > 0 ? page.cropBox : page.size;
    final double maxPts = math.max(rect.width, rect.height);
    doc.dispose();

    // Celujemy w ~3400 px dłuższego boku: ostrość czerwonych numerów przy 0 ryzyku OutOfMemory/ANR
    final double calculatedDpi = (3400.0 / maxPts) * 72.0;
    return calculatedDpi.clamp(72.0, 150.0);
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
      _statusLog = 'Przygotowywanie plików PDF...';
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

        setState(() => _statusLog = '(${i + 1}/${res.files.length}) Indeksowanie numerów w ${f.name}...');
        await Future.delayed(const Duration(milliseconds: 60));

        final destPath = p.join(pdfDir.path, f.name);
        await File(f.path!).copy(destPath);

        // Parsowanie w osobnym wątku (Isolate) — nie zawiesza ekranu
        final int count = await PdfIndexerService.indexPdfFile(destPath, f.name);
        totalPins += count;

        setState(() => _statusLog = '(${i + 1}/${res.files.length}) Renderowanie ostrego obrazu ${f.name}...');
        await Future.delayed(const Duration(milliseconds: 60));

        final pdfBytes = await File(destPath).readAsBytes();
        final safeDpi = _computeSafeDpi(pdfBytes);

        await for (final raster in Printing.raster(pdfBytes, pages: [0], dpi: safeDpi)) {
          final pngBytes = await raster.toPng();
          final pngPath = p.join(pdfDir.path, '${f.name}_p0.png');
          await File(pngPath).writeAsBytes(pngBytes);
          break;
        }

        if (!names.contains(f.name)) names.add(f.name);
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('loaded_pdfs', names);

      String excelDrawingMsg = '';
      if ((prefs.getString('drive_folder_id') ?? '').isNotEmpty &&
          (prefs.getString('base_excel_id') ?? '').isNotEmpty) {
        setState(() => _statusLog = 'Aktualizuję kolumnę "Nazwa rysunku" w Excelu na Dysku Google...');
        try {
          excelDrawingMsg = '\n${await GoogleSyncService.instance.updateDrawingNamesInExcel()}';
        } catch (_) {
          excelDrawingMsg = '\n(Kolumna "Nazwa rysunku" zaktualizuje się przy kolejnej synchronizacji.)';
        }
      }

      if (!mounted) return;
      setState(() {
        _loadedPdfs = names;
        _statusLog = 'Gotowe! Zaindeksowano $totalPins etykiet opraw i zapisano ostre obrazy map.$excelDrawingMsg';
      });
    } catch (e) {
      if (mounted) setState(() => _statusLog = 'Błąd przetwarzania PDF: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveAndSync() async {
    setState(() {
      _busy = true;
      _statusLog = 'Zapisywanie ustawień i synchronizacja stanu z Excela na Dysku Google...';
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('author_name', _authorCtrl.text.trim());
      await prefs.setString('drive_folder_id', _folderIdCtrl.text.trim());
      await prefs.setString(
        'photos_folder_id',
        _photosFolderIdCtrl.text.trim().isEmpty ? _folderIdCtrl.text.trim() : _photosFolderIdCtrl.text.trim(),
      );
      await prefs.setString('base_excel_id', _baseExcelIdCtrl.text.trim());

      String drawingSyncInfo = '';
      if (_loadedPdfs.isNotEmpty) {
        drawingSyncInfo = '${await GoogleSyncService.instance.updateDrawingNamesInExcel()}\n';
      }

      final syncMsg = await GoogleSyncService.instance.pullExcelStateToLocal();
      setState(() => _statusLog = '$drawingSyncInfo$syncMsg');
    } catch (e) {
      setState(() => _statusLog = 'Błąd połączenia z Google Drive: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Ustawienia i Synchronizacja')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('1. Operator (wpisywany do kolumny Autor w Excelu)', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          TextField(
            controller: _authorCtrl,
            decoration: const InputDecoration(
              labelText: 'Imię / Nazwa operatora (np. Marcin lub Dominik)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 18),

          const Text('2. Czyste pliki PDF z rzutami kondygnacji', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          ElevatedButton.icon(
            onPressed: _busy ? null : _pickPdfPlans,
            icon: const Icon(Icons.picture_as_pdf),
            label: const Text('Dodaj / Przeindeksuj pliki PDF'),
          ),
          if (_loadedPdfs.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Wczytane rzuty: ${_loadedPdfs.join(", ")}', style: const TextStyle(color: Colors.green)),
            ),
          const SizedBox(height: 18),

          const Text('3. Konto Google Drive (Twoja przestrzeń Google One)', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: _googleEmail.isNotEmpty ? Colors.green.shade700 : Colors.blue.shade700,
              foregroundColor: Colors.white,
            ),
            onPressed: _busy ? null : _handleGoogleSignIn,
            icon: const Icon(Icons.account_circle),
            label: Text(_googleEmail.isNotEmpty ? 'Zalogowano: $_googleEmail' : 'Zaloguj przez Google'),
          ),
          const SizedBox(height: 12),

          // Wybór folderu głównego z Dysku Google
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _pickDriveFolder(forPhotos: false),
            icon: const Icon(Icons.folder_open),
            label: Text(
              _folderName.isNotEmpty
                  ? 'Folder Excel: $_folderName'
                  : 'Wybierz folder na pliki Excel z Dysku Google',
            ),
          ),
          const SizedBox(height: 8),

          // Wybór folderu na zdjęcia z Dysku Google
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _pickDriveFolder(forPhotos: true),
            icon: const Icon(Icons.photo_library_outlined),
            label: Text(
              _photosFolderName.isNotEmpty
                  ? 'Folder zdjęć: $_photosFolderName'
                  : 'Wybierz folder na zdjęcia (opcjonalnie)',
            ),
          ),
          const SizedBox(height: 8),

          // Wybór bazowego pliku Excel z Dysku Google
          OutlinedButton.icon(
            onPressed: _busy ? null : _pickBaseExcelFromDrive,
            icon: const Icon(Icons.table_view),
            label: Text(
              _baseExcelName.isNotEmpty
                  ? 'Plik bazowy: $_baseExcelName'
                  : 'Wybierz bazowy plik Excel (.xlsx) z Dysku Google',
            ),
          ),

          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Zaawansowane: podgląd / ręczne ID zasobów Google Drive', style: TextStyle(fontSize: 13)),
            children: [
              const SizedBox(height: 6),
              TextField(
                controller: _folderIdCtrl,
                decoration: const InputDecoration(
                  labelText: 'ID folderu na pliki Excel',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _photosFolderIdCtrl,
                decoration: const InputDecoration(
                  labelText: 'ID folderu na zdjęcia',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _baseExcelIdCtrl,
                decoration: const InputDecoration(
                  labelText: 'ID bazowego pliku Excel (.xlsx)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),

          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.green.shade50,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.green.shade200),
            ),
            child: const Text(
              'Kolumny Excela rozpoznawane są automatycznie po nazwach z 1. wiersza:\n'
              'Nazwa rysunku, Stary numer (czerwony), Aktualny numer, Ost.Wym. Mod., '
              'Moc/technologia modułu, Ost.Wym.Bat., Pojemność baterii, Technologia baterii, '
              'Uwagi, Weryfikacja zdjęciowa, lampy usunięte, Autor.',
              style: TextStyle(fontSize: 12, color: Colors.black87),
            ),
          ),
          const SizedBox(height: 18),

          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
            onPressed: _busy ? null : _saveAndSync,
            icon: _busy
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.sync),
            label: const Text('ZAPISZ USTAWIENIA I POBIERZ STAN Z EXCELA'),
          ),
          if (_statusLog.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: Colors.blueGrey.shade50, borderRadius: BorderRadius.circular(8)),
              child: Text(_statusLog, style: const TextStyle(fontSize: 13)),
            ),
          ],
        ],
      ),
    );
  }
}
