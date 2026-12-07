import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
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
  final _offsetXCtrl = TextEditingController();
  final _offsetYCtrl = TextEditingController();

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
    _offsetXCtrl.dispose();
    _offsetYCtrl.dispose();
    super.dispose();
  }

  double _parseOffset(String raw, double fallback) {
    final normalized = raw.trim().replaceAll(',', '.');
    return double.tryParse(normalized) ?? fallback;
  }

  String _formatOffset(double value) {
    return value.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '');
  }

  Future<void> _saveOffsetsToPrefs(SharedPreferences prefs) async {
    final ox = _parseOffset(_offsetXCtrl.text, PdfIndexerService.defaultOffsetX);
    final oy = _parseOffset(_offsetYCtrl.text, PdfIndexerService.defaultOffsetY);
    _offsetXCtrl.text = _formatOffset(ox);
    _offsetYCtrl.text = _formatOffset(oy);
    await prefs.setDouble('pdf_offset_x', ox);
    await prefs.setDouble('pdf_offset_y', oy);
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
    final ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
    final oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;
    setState(() {
      _authorCtrl.text = prefs.getString('author_name') ?? '';
      _folderIdCtrl.text = prefs.getString('drive_folder_id') ?? '';
      _photosFolderIdCtrl.text = prefs.getString('photos_folder_id') ?? '';
      _baseExcelIdCtrl.text = prefs.getString('base_excel_id') ?? '';
      _offsetXCtrl.text = _formatOffset(ox);
      _offsetYCtrl.text = _formatOffset(oy);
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

  Future<void> _cleanupLegacyTiles(String pdfDirPath, String pdfName) async {
    for (int r = 0; r < 3; r++) {
      for (int c = 0; c < 4; c++) {
        final stale4x3 = File(p.join(pdfDirPath, '${pdfName}_p0_s4x3_${r}_$c.png'));
        if (stale4x3.existsSync()) await stale4x3.delete();
      }
    }
    for (int r = 0; r < 2; r++) {
      for (int c = 0; c < 3; c++) {
        final stale3x2Png = File(p.join(pdfDirPath, '${pdfName}_p0_s3x2_${r}_$c.png'));
        if (stale3x2Png.existsSync()) await stale3x2Png.delete();
        final staleJpg = File(p.join(pdfDirPath, '${pdfName}_p0_s3x2_${r}_$c.jpg'));
        if (staleJpg.existsSync()) await staleJpg.delete();
      }
    }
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
      _statusLog = 'Krok 1/2: Kopiowanie plików PDF...';
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveOffsetsToPrefs(prefs);
      final ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;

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
        await _cleanupLegacyTiles(pdfDir.path, f.name);

        if (!mounted) return;
        setState(() => _statusLog = 'Krok 2/2 (${i + 1}/${res.files.length}): Indeksowanie numerów w ${f.name} (X=$ox, Y=$oy)...');
        await Future.delayed(const Duration(milliseconds: 30));

        final int count = await PdfIndexerService.indexPdfFile(
          destPath,
          f.name,
          offsetX: ox,
          offsetY: oy,
        );
        totalPins += count;

        if (!names.contains(f.name)) names.add(f.name);
      }

      await prefs.setStringList('loaded_pdfs', names);

      if (!mounted) return;
      setState(() {
        _loadedPdfs = names;
        _statusLog = 'Gotowe! Zaindeksowano $totalPins etykiet opraw (X=$ox, Y=$oy).';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) setState(() => _statusLog = 'Błąd przetwarzania PDF: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reindexSavedPdfPlans() async {
    if (_loadedPdfs.isEmpty) return;

    setState(() {
      _busy = true;
      _statusLog = 'Ponowne indeksowanie zapisanych plików PDF...';
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveOffsetsToPrefs(prefs);
      final ox = prefs.getDouble('pdf_offset_x') ?? PdfIndexerService.defaultOffsetX;
      final oy = prefs.getDouble('pdf_offset_y') ?? PdfIndexerService.defaultOffsetY;

      final appDir = await getApplicationDocumentsDirectory();
      final pdfDir = Directory(p.join(appDir.path, 'rzuty_pdf'));
      int totalPins = 0;
      int reindexedFiles = 0;

      for (int i = 0; i < _loadedPdfs.length; i++) {
        final name = _loadedPdfs[i];
        final file = File(p.join(pdfDir.path, name));
        if (!file.existsSync()) continue;

        if (!mounted) return;
        setState(() => _statusLog = 'Indeksowanie (${i + 1}/${_loadedPdfs.length}): $name (X=$ox, Y=$oy)...');
        await Future.delayed(const Duration(milliseconds: 20));

        final int count = await PdfIndexerService.indexPdfFile(
          file.path,
          name,
          offsetX: ox,
          offsetY: oy,
        );
        totalPins += count;
        reindexedFiles++;
      }

      if (!mounted) return;
      setState(() {
        _statusLog = reindexedFiles > 0
            ? 'Przeindeksowano $reindexedFiles plików ($totalPins etykiet) z X=$ox, Y=$oy.'
            : 'Nie znaleziono zapisanych plików PDF — użyj "Dodaj / Przeindeksuj pliki PDF".';
      });
    } catch (e, st) {
      await _recordError(e, st);
      if (mounted) setState(() => _statusLog = 'Błąd ponownego indeksowania PDF: $e');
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
      await _saveOffsetsToPrefs(prefs);
      await prefs.setString('author_name', _authorCtrl.text.trim());
      await prefs.setString('drive_folder_id', _folderIdCtrl.text.trim());
      await prefs.setString(
        'photos_folder_id',
        _photosFolderIdCtrl.text.trim().isEmpty ? _folderIdCtrl.text.trim() : _photosFolderIdCtrl.text.trim(),
      );
      await prefs.setString('base_excel_id', _baseExcelIdCtrl.text.trim());

      String drawingSyncInfo = '';
      if (_loadedPdfs.isNotEmpty) {
        try {
          drawingSyncInfo = '${await GoogleSyncService.instance.updateDrawingNamesInExcel()}\n';
        } catch (_) {}
      }

      final syncMsg = await GoogleSyncService.instance.pullExcelStateToLocal();
      setState(() => _statusLog = '$drawingSyncInfo$syncMsg');
    } catch (e, st) {
      await _recordError(e, st);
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
          if (_loadedPdfs.isNotEmpty) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _busy ? null : _reindexSavedPdfPlans,
              icon: const Icon(Icons.refresh),
              label: const Text('Przeindeksuj wczytane PDF po zmianie X / Y'),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Wczytane rzuty: ${_loadedPdfs.join(", ")}', style: const TextStyle(color: Colors.green)),
            ),
          ],
          const SizedBox(height: 14),

          const Text('Korekta położenia ramek na PDF (w punktach)', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _offsetXCtrl,
                  keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'X =',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _offsetYCtrl,
                  keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Y =',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                tooltip: 'Przywróć domyślne (X=2.5, Y=-16)',
                onPressed: _busy
                    ? null
                    : () {
                        setState(() {
                          _offsetXCtrl.text = _formatOffset(PdfIndexerService.defaultOffsetX);
                          _offsetYCtrl.text = _formatOffset(PdfIndexerService.defaultOffsetY);
                        });
                      },
                icon: const Icon(Icons.restore),
              ),
            ],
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

          OutlinedButton.icon(
            onPressed: _busy ? null : _pickBaseExcelFromDrive,
            icon: const Icon(Icons.table_view),
            label: Text(
              _baseExcelName.isNotEmpty
                  ? 'Plik Excel: $_baseExcelName'
                  : 'Wybierz plik Excel (.xlsx) z Dysku Google',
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
                  labelText: 'ID pliku Excel (.xlsx)',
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
              'Pliki dzienne tworzone są łańcuchowo według maski Baza_YYYY-MM-DD.xlsx '
              '(w ramach jednego dnia nadpisujemy ten sam plik, a kolejnego dnia powstaje nowy na bazie poprzedniego).',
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

          const SizedBox(height: 18),
          ExpansionTile(
            initiallyExpanded: _lastErrorLog.isNotEmpty,
            tilePadding: EdgeInsets.zero,
            title: const Text(
              'Ostatni błąd i stacktrace (do skopiowania)',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.red),
            ),
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.red.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SelectableText(
                      _lastErrorLog.isNotEmpty ? _lastErrorLog : 'Brak zapisanych błędów.',
                      style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton.icon(
                          onPressed: _lastErrorLog.isEmpty
                              ? null
                              : () async {
                                  await Clipboard.setData(ClipboardData(text: _lastErrorLog));
                                  if (!mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('Skopiowano log błędu do schowka.')),
                                  );
                                },
                          icon: const Icon(Icons.copy, size: 16),
                          label: const Text('Kopiuj błąd'),
                        ),
                        TextButton.icon(
                          onPressed: _lastErrorLog.isEmpty
                              ? null
                              : () async {
                                  await GoogleSyncService.clearLastError();
                                  if (mounted) setState(() => _lastErrorLog = '');
                                },
                          icon: const Icon(Icons.delete_outline, size: 16),
                          label: const Text('Wyczyść'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
