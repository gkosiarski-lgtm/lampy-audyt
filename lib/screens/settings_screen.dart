import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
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
  final _colBCtrl = TextEditingController(text: 'B');
  final _colCCtrl = TextEditingController(text: 'C');
  final _colDCtrl = TextEditingController(text: 'D');
  final _colBatFromCtrl = TextEditingController(text: 'E');
  final _colBatToCtrl = TextEditingController(text: 'H');
  final _colBatActiveCtrl = TextEditingController(text: 'H');
  final _colPhotoCtrl = TextEditingController(text: 'K');
  final _colOutBaseCtrl = TextEditingController(text: 'M');

  List<String> _loadedPdfNames = [];
  bool _hasServiceKey = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadPrefs();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _authorCtrl.text = prefs.getString('author_name') ?? 'Marcin';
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
      _loadedPdfNames = prefs.getStringList('loaded_pdfs') ?? [];
      _hasServiceKey = (prefs.getString('service_account_json') ?? '').isNotEmpty;
    });
  }

  Future<void> _savePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('author_name', _authorCtrl.text.trim());
    await prefs.setString('drive_folder_id', _folderIdCtrl.text.trim());
    await prefs.setString('photos_folder_id', _photosFolderIdCtrl.text.trim());
    await prefs.setString('base_excel_id', _baseExcelIdCtrl.text.trim());
    await prefs.setString('col_b', _colBCtrl.text.trim().toUpperCase());
    await prefs.setString('col_c', _colCCtrl.text.trim().toUpperCase());
    await prefs.setString('col_d', _colDCtrl.text.trim().toUpperCase());
    await prefs.setString('col_bat_from', _colBatFromCtrl.text.trim().toUpperCase());
    await prefs.setString('col_bat_to', _colBatToCtrl.text.trim().toUpperCase());
    await prefs.setString('col_bat_active', _colBatActiveCtrl.text.trim().toUpperCase());
    await prefs.setString('col_photo', _colPhotoCtrl.text.trim().toUpperCase());
    await prefs.setString('col_out_base', _colOutBaseCtrl.text.trim().toUpperCase());

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Zapisano ustawienia!')),
      );
    }
  }

  Future<void> _pickServiceAccountJson() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json']);
    if (res != null && res.files.single.path != null) {
      final content = await File(res.files.single.path!).readAsString();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('service_account_json', content);
      setState(() => _hasServiceKey = true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Wczytano plik klucz.json Google Service Account!')),
        );
      }
    }
  }

  Future<void> _pickAndIndexPdfs() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      allowMultiple: true,
    );
    if (res == null || res.files.isEmpty) return;

    setState(() => _busy = true);
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final pdfDir = Directory(p.join(appDir.path, 'rzuty_pdf'));
      if (!await pdfDir.exists()) await pdfDir.create(recursive: true);

      final prefs = await SharedPreferences.getInstance();
      final names = List<String>.from(prefs.getStringList('loaded_pdfs') ?? []);
      int totalFound = 0;

      for (final f in res.files) {
        if (f.path == null) continue;
        final destFile = File(p.join(pdfDir.path, f.name));
        await File(f.path!).copy(destFile.path);
        final count = await PdfIndexerService.indexPdfFile(destFile.path, f.name);
        totalFound += count;
        if (!names.contains(f.name)) names.add(f.name);
      }

      await prefs.setStringList('loaded_pdfs', names);
      setState(() => _loadedPdfNames = names);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Zaindeksowano $totalFound opraw z ${res.files.length} plików PDF!')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Ustawienia i Plany PDF')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('1. Operator (kolumna Autor i podpis na zdjęciu)', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          TextField(
            controller: _authorCtrl,
            decoration: const InputDecoration(labelText: 'Imię / Autor (np. Marcin lub Dominik)', border: OutlineInputBorder()),
          ),
          const Divider(height: 28),

          const Text('2. Czyste rzuty PDF (do 4 planów)', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          ElevatedButton.icon(
            onPressed: _busy ? null : _pickAndIndexPdfs,
            icon: const Icon(Icons.picture_as_pdf),
            label: Text(_busy ? 'Indeksowanie PDF...' : 'Dodaj czyste pliki PDF z rzutami'),
          ),
          if (_loadedPdfNames.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('Załadowane plany: ${_loadedPdfNames.join(", ")}', style: const TextStyle(color: Colors.green)),
            ),
          const Divider(height: 28),

          const Text('3. Google Drive API (wspólny przyrostowy Excel)', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _pickServiceAccountJson,
            icon: Icon(_hasServiceKey ? Icons.check_circle : Icons.key, color: _hasServiceKey ? Colors.green : null),
            label: Text(_hasServiceKey ? 'Klucz Google (klucz.json) załadowany' : 'Wczytaj klucz.json (Service Account)'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _folderIdCtrl,
            decoration: const InputDecoration(labelText: 'ID folderu na Dysku Google (na pliki Excel)', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _photosFolderIdCtrl,
            decoration: const InputDecoration(labelText: 'ID folderu na zdjęcia (opcjonalnie, domyślnie ten sam)', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _baseExcelIdCtrl,
            decoration: const InputDecoration(labelText: 'ID bazowego pliku Excel (.xlsx) na Google Drive', border: OutlineInputBorder()),
          ),
          const Divider(height: 28),

          const Text('4. Mapowanie kolumn Excela', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: TextField(controller: _colBCtrl, decoration: const InputDecoration(labelText: 'ID Projekt (B)', border: OutlineInputBorder()))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: _colCCtrl, decoration: const InputDecoration(labelText: 'Aktualny (C)', border: OutlineInputBorder()))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: _colDCtrl, decoration: const InputDecoration(labelText: 'Moduły (D)', border: OutlineInputBorder()))),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: TextField(controller: _colBatFromCtrl, decoration: const InputDecoration(labelText: 'Baterie OD (E)', border: OutlineInputBorder()))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: _colBatToCtrl, decoration: const InputDecoration(labelText: 'Baterie DO (H)', border: OutlineInputBorder()))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: _colBatActiveCtrl, decoration: const InputDecoration(labelText: 'Aktywna dziś (H)', border: OutlineInputBorder()))),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: TextField(controller: _colPhotoCtrl, decoration: const InputDecoration(labelText: 'Link foto (K)', border: OutlineInputBorder()))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: _colOutBaseCtrl, decoration: const InputDecoration(labelText: 'Spoza bazy (M)', border: OutlineInputBorder()))),
            ],
          ),
          const SizedBox(height: 16),

          ElevatedButton.icon(
            onPressed: () async {
              await _savePrefs();
              final msg = await GoogleSyncService.instance.pullExcelStateToLocal();
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
              }
            },
            icon: const Icon(Icons.save),
            label: const Text('ZAPISZ USTAWIENIA I POBIERZ STAN Z EXCELA'),
          ),
        ],
      ),
    );
  }
}
