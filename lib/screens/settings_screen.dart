import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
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
  final _colBCtrl = TextEditingController(text: 'B');
  final _colCCtrl = TextEditingController(text: 'C');
  final _colDCtrl = TextEditingController(text: 'D');
  final _colBatFromCtrl = TextEditingController(text: 'E');
  final _colBatToCtrl = TextEditingController(text: 'H');
  final _colBatActiveCtrl = TextEditingController(text: 'H');
  final _colPhotoCtrl = TextEditingController(text: 'K');
  final _colOutBaseCtrl = TextEditingController(text: 'M');

  String _serviceAccountJson = '';
  String _jsonFileName = 'Nie wczytano klucza JSON';
  List<String> _loadedPdfs = [];
  bool _busy = false;
  String _statusLog = '';

  @override
  void initState() {
    super.initState();
    _loadPrefs();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _authorCtrl.text = prefs.getString('author_name') ?? '';
      _folderIdCtrl.text = prefs.getString('drive_folder_id') ?? '';
      _photosFolderIdCtrl.text = prefs.getString('photos_folder_id') ?? '';
      _baseExcelIdCtrl.text = prefs.getString('base_excel_id') ?? '';
      _colBCtrl.text = prefs.getString('col_b') ?? 'B';
      _colCCtrl.text = prefs.getString('col_c') ?? 'C';
      _colDCtrl.text = prefs.getString('col_d') ?? 'D';
      _colBatFromCtrl.text = prefs.getString('col_bat_from') ?? 'E';
      _colBatToCtrl.text = prefs.getString('col_bat_to') ?? 'H';
      _colBatActiveCtrl.text = prefs.getString('col_bat_active') ?? 'H';
      _colPhotoCtrl.text = prefs.getString('col_photo') ?? 'K';
      _colOutBaseCtrl.text = prefs.getString('col_out_base') ?? 'M';
      _serviceAccountJson = prefs.getString('service_account_json') ?? '';
      if (_serviceAccountJson.isNotEmpty) {
        try {
          final parsed = json.decode(_serviceAccountJson);
          _jsonFileName = 'Klucz OK: ${parsed['client_email'] ?? 'załączony'}';
        } catch (_) {
          _jsonFileName = 'Klucz zapisany';
        }
      }
      _loadedPdfs = prefs.getStringList('loaded_pdfs') ?? [];
    });
  }

  Future<void> _pickJsonKey() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json']);
    if (res == null || res.files.single.path == null) return;
    final content = await File(res.files.single.path!).readAsString();
    final parsed = json.decode(content);
    setState(() {
      _serviceAccountJson = content;
      _jsonFileName = 'Klucz OK: ${parsed['client_email'] ?? res.files.single.name}';
    });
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
      _statusLog = 'Kopiowanie, indeksowanie i wstępne renderowanie rzutów PDF...';
    });

    try {
      final appDir = await getApplicationDocumentsDirectory();
      final pdfDir = Directory(p.join(appDir.path, 'rzuty_pdf'));
      if (!pdfDir.existsSync()) pdfDir.createSync(recursive: true);

      final List<String> names = List.from(_loadedPdfs);
      int totalPins = 0;

      for (final f in res.files) {
        if (f.path == null) continue;
        setState(() => _statusLog = 'Przetwarzam plik ${f.name} (indeksowanie + obraz tła)...');
        await Future.delayed(const Duration(milliseconds: 50));

        final destPath = p.join(pdfDir.path, f.name);
        await File(f.path!).copy(destPath);

        // 1. Indeksowanie współrzędnych numerów opraw (metoda statyczna klasy PdfIndexerService)
        final int count = await PdfIndexerService.indexPdfFile(destPath, f.name);
        totalPins += count;

        // 2. Jednorazowe wyrenderowanie strony do pliku PNG (aby otwieranie mapy trwało 0.1 s)
        final pdfBytes = await File(destPath).readAsBytes();
        await for (final raster in Printing.raster(pdfBytes, pages: [0], dpi: 72)) {
          final pngBytes = await raster.toPng();
          final pngPath = p.join(pdfDir.path, '${f.name}_p0.png');
          await File(pngPath).writeAsBytes(pngBytes);
          break;
        }

        if (!names.contains(f.name)) names.add(f.name);
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('loaded_pdfs', names);

      setState(() {
        _loadedPdfs = names;
        _statusLog = 'Gotowe! Zaindeksowano $totalPins etykiet opraw i zapisano obrazy map.';
      });
    } catch (e) {
      setState(() => _statusLog = 'Błąd przetwarzania PDF: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _saveAndSync() async {
    setState(() {
      _busy = true;
      _statusLog = 'Zapisywanie ustawień i pobieranie stanu z Excela na Dysku Google...';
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
      await prefs.setString('col_b', _colBCtrl.text.trim().toUpperCase());
      await prefs.setString('col_c', _colCCtrl.text.trim().toUpperCase());
      await prefs.setString('col_d', _colDCtrl.text.trim().toUpperCase());
      await prefs.setString('col_bat_from', _colBatFromCtrl.text.trim().toUpperCase());
      await prefs.setString('col_bat_to', _colBatToCtrl.text.trim().toUpperCase());
      await prefs.setString('col_bat_active', _colBatActiveCtrl.text.trim().toUpperCase());
      await prefs.setString('col_photo', _colPhotoCtrl.text.trim().toUpperCase());
      await prefs.setString('col_out_base', _colOutBaseCtrl.text.trim().toUpperCase());
      if (_serviceAccountJson.isNotEmpty) {
        await prefs.setString('service_account_json', _serviceAccountJson);
      }

      final syncMsg = await GoogleSyncService.instance.pullExcelStateToLocal();
      setState(() => _statusLog = syncMsg);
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
            label: const Text('Dodaj czyste pliki PDF z rzutami'),
          ),
          if (_loadedPdfs.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Wczytane rzuty: ${_loadedPdfs.join(", ")}', style: const TextStyle(color: Colors.green)),
            ),
          const SizedBox(height: 18),

          const Text('3. Google Drive & Konto Usługi (Service Account)', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          OutlinedButton.icon(
            onPressed: _busy ? null : _pickJsonKey,
            icon: const Icon(Icons.key),
            label: Text(_jsonFileName),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _folderIdCtrl,
            decoration: const InputDecoration(
              labelText: 'ID folderu na Dysku Google (na pliki Excel)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _photosFolderIdCtrl,
            decoration: const InputDecoration(
              labelText: 'ID folderu na zdjęcia (opcjonalnie, domyślnie ten sam)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _baseExcelIdCtrl,
            decoration: const InputDecoration(
              labelText: 'ID bazowego pliku Excel (.xlsx)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 18),

          const Text('4. Mapowanie kolumn arkusza Excel', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: TextField(controller: _colBCtrl, decoration: const InputDecoration(labelText: 'Stare ID', border: OutlineInputBorder()))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: _colCCtrl, decoration: const InputDecoration(labelText: 'Nowe ID', border: OutlineInputBorder()))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: _colDCtrl, decoration: const InputDecoration(labelText: 'Moduł', border: OutlineInputBorder()))),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: TextField(controller: _colBatFromCtrl, decoration: const InputDecoration(labelText: 'Baterie OD', border: OutlineInputBorder()))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: _colBatToCtrl, decoration: const InputDecoration(labelText: 'Baterie DO', border: OutlineInputBorder()))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: _colBatActiveCtrl, decoration: const InputDecoration(labelText: 'Bateria DZIŚ', border: OutlineInputBorder()))),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: TextField(controller: _colPhotoCtrl, decoration: const InputDecoration(labelText: 'Link zdjęcia', border: OutlineInputBorder()))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: _colOutBaseCtrl, decoration: const InputDecoration(labelText: 'Spoza bazy', border: OutlineInputBorder()))),
            ],
          ),
          const SizedBox(height: 20),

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
