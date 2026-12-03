import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/lamp_record.dart';
import '../services/id_utils.dart';
import '../services/local_db.dart';
import '../services/photo_service.dart';
import '../screens/scanner_screen.dart';

class LampActionSheet extends StatefulWidget {
  final LampPin pin;
  final LampStatus? existingStatus;
  final String? prefilledScannedId;
  final bool startAsDeleted;

  const LampActionSheet({
    super.key,
    required this.pin,
    this.existingStatus,
    this.prefilledScannedId,
    this.startAsDeleted = false,
  });

  @override
  State<LampActionSheet> createState() => _LampActionSheetState();
}

class _LampActionSheetState extends State<LampActionSheet> {
  late TextEditingController _actualIdCtrl;
  late TextEditingController _capacityCtrl;
  late TextEditingController _batTechCtrl;
  late TextEditingController _moduleSpecCtrl;
  late TextEditingController _commentCtrl;

  bool _doBattery = false;
  bool _doModule = false;
  bool _isDeleted = false;
  String? _rawPhotoPath;
  bool _saving = false;

  List<String> _recentCapacities = ['1500', '2500', '8000', '1600', '1500P', '2500P'];
  List<String> _recentBatTechs = ['Ni-Cd', 'Ni-MH', 'LiFePO4'];
  List<String> _recentModuleSpecs = ['1-5W LED', '3W AT', '5W CB', 'Uniwersalny LED'];
  List<String> _recentComments = [
    'Do wymiany w całości',
    'Brak dostępu',
    'Uszkodzony klosz / obudowa',
    'Lampa zdemontowana',
  ];

  @override
  void initState() {
    super.initState();
    final st = widget.existingStatus;
    final initialActual = widget.prefilledScannedId ??
        (st != null && st.actualId.isNotEmpty && st.actualId.toLowerCase() != 'brak'
            ? st.actualId
            : widget.pin.displayId);

    _actualIdCtrl = TextEditingController(text: initialActual);
    _isDeleted = widget.startAsDeleted || (st?.isDeleted ?? false);
    _doBattery = !_isDeleted && (st?.hasBattery ?? false);
    _doModule = !_isDeleted && (st?.hasModule ?? false);

    _capacityCtrl = TextEditingController(
      text: (st != null && st.batteryCapacity.isNotEmpty) ? st.batteryCapacity : '1500',
    );
    _batTechCtrl = TextEditingController(
      text: (st != null && st.batteryTech.isNotEmpty) ? st.batteryTech : 'Ni-Cd',
    );
    _moduleSpecCtrl = TextEditingController(
      text: (st != null && st.moduleSpec.isNotEmpty) ? st.moduleSpec : '',
    );
    _commentCtrl = TextEditingController(text: st?.comment ?? '');

    if (st != null && st.photoLocalPath.isNotEmpty && File(st.photoLocalPath).existsSync()) {
      _rawPhotoPath = st.photoLocalPath;
    }
    _loadDynamicLists();
  }

  Future<void> _loadDynamicLists() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      final savedCaps = prefs.getStringList('recent_capacities');
      if (savedCaps != null && savedCaps.isNotEmpty) _recentCapacities = savedCaps;

      final savedTechs = prefs.getStringList('recent_bat_techs');
      if (savedTechs != null && savedTechs.isNotEmpty) _recentBatTechs = savedTechs;

      final savedMods = prefs.getStringList('recent_module_specs');
      if (savedMods != null && savedMods.isNotEmpty) _recentModuleSpecs = savedMods;

      final savedComms = prefs.getStringList('recent_comments');
      if (savedComms != null && savedComms.isNotEmpty) _recentComments = savedComms;
    });
  }

  Future<void> _pushToRecentList(SharedPreferences prefs, String key, List<String> currentList, String value) async {
    final clean = value.trim();
    if (clean.isEmpty) return;
    final updated = List<String>.from(currentList);
    updated.removeWhere((e) => e.toLowerCase() == clean.toLowerCase());
    updated.insert(0, clean);
    if (updated.length > 10) {
      updated.removeRange(10, updated.length);
    }
    await prefs.setStringList(key, updated);
  }

  @override
  void dispose() {
    _actualIdCtrl.dispose();
    _capacityCtrl.dispose();
    _batTechCtrl.dispose();
    _moduleSpecCtrl.dispose();
    _commentCtrl.dispose();
    super.dispose();
  }

  Future<void> _takePhoto() async {
    final picker = ImagePicker();
    final xfile = await picker.pickImage(source: ImageSource.camera, imageQuality: 92);
    if (xfile != null && mounted) {
      setState(() => _rawPhotoPath = xfile.path);
    }
  }

  Future<void> _scanNewActualId() async {
    final scanned = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ScannerScreen()),
    );
    if (scanned != null && scanned.isNotEmpty && mounted) {
      setState(() {
        _actualIdCtrl.text = scanned;
      });
    }
  }

  Future<void> _save() async {
    final commentTxt = _commentCtrl.text.trim();
    final capTxt = _capacityCtrl.text.trim();
    final batTechTxt = _batTechCtrl.text.trim();
    final modSpecTxt = _moduleSpecCtrl.text.trim();

    if (!_isDeleted && !_doBattery && !_doModule && commentTxt.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Wybierz wymianę baterii, modułu, usunięcie oprawy lub wpisz uwagę!')),
      );
      return;
    }

    final bool photoRequired = _isDeleted || _doBattery || _doModule;
    final bool hasLocalPhoto = _rawPhotoPath != null && File(_rawPhotoPath!).existsSync();
    final bool hasCloudPhoto = (widget.existingStatus?.photoDriveUrl ?? '').isNotEmpty;

    if (photoRequired && !hasLocalPhoto && !hasCloudPhoto) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          backgroundColor: Colors.red,
          content: Text('ZDJĘCIE WYMAGANE! Zrób zdjęcie oprawy/modułu/miejsca montażu przed zapisem.'),
        ),
      );
      return;
    }

    setState(() => _saving = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      final author = prefs.getString('author_name') ?? 'Autor';
      final finalActualId = IdUtils.formatMacId(_actualIdCtrl.text.trim().isNotEmpty
          ? _actualIdCtrl.text.trim()
          : widget.pin.rawId);

      // Aktualizujemy dynamiczne listy ostatnich wyborów
      if (!_isDeleted && _doBattery) {
        await _pushToRecentList(prefs, 'recent_capacities', _recentCapacities, capTxt);
        await _pushToRecentList(prefs, 'recent_bat_techs', _recentBatTechs, batTechTxt);
      }
      if (!_isDeleted && _doModule) {
        await _pushToRecentList(prefs, 'recent_module_specs', _recentModuleSpecs, modSpecTxt);
      }
      if (commentTxt.isNotEmpty) {
        for (final part in commentTxt.split(';')) {
          await _pushToRecentList(prefs, 'recent_comments', _recentComments, part);
        }
      }

      String savedPhotoPath = '';
      String savedPhotoName = '';
      String photoTakenAt = DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now());

      if (hasLocalPhoto) {
        final existingLocal = widget.existingStatus?.photoLocalPath ?? '';
        if (_rawPhotoPath == existingLocal) {
          savedPhotoPath = existingLocal;
          savedPhotoName = p.basename(existingLocal);
          if ((widget.existingStatus?.deletedAt ?? '').isNotEmpty) {
            photoTakenAt = widget.existingStatus!.deletedAt;
          }
        } else {
          final stamped = await PhotoService.savePhotoWithBanner(
            sourcePath: _rawPhotoPath!,
            lampId: finalActualId,
            author: author,
            capacity: (!_isDeleted && _doBattery) ? capTxt : '',
            batteryTech: (!_isDeleted && _doBattery) ? batTechTxt : '',
            moduleSpec: (!_isDeleted && _doModule) ? modSpecTxt : '',
            isDeleted: _isDeleted,
            comment: commentTxt,
          );
          savedPhotoPath = stamped.file.path;
          savedPhotoName = p.basename(stamped.file.path);
          photoTakenAt = stamped.takenAt;
        }
      }

      final nowStr = DateFormat('yyyy-MM-dd HH:mm:ss').format(DateTime.now());
      final status = LampStatus(
        baseId: widget.pin.rawId,
        actualId: finalActualId,
        hasBattery: !_isDeleted && _doBattery,
        batteryCapacity: (!_isDeleted && _doBattery) ? capTxt : '',
        batteryTech: (!_isDeleted && _doBattery) ? batTechTxt : '',
        hasModule: !_isDeleted && _doModule,
        moduleSpec: (!_isDeleted && _doModule) ? modSpecTxt : '',
        isDeleted: _isDeleted,
        deletedAt: _isDeleted ? photoTakenAt : '',
        comment: commentTxt,
        author: author,
        photoLocalPath: savedPhotoPath,
        photoDriveUrl: widget.existingStatus?.photoDriveUrl ?? '',
        updatedAt: nowStr,
        isOutOfBase: widget.pin.isManualPin,
        pdfName: widget.pin.pdfName,
        pageIndex: widget.pin.pageIndex,
        pinX: (widget.pin.x0 + widget.pin.x1) / 2,
        pinY: (widget.pin.y0 + widget.pin.y1) / 2,
      );

      await LocalDb.instance.upsertStatus(status);
      if (!_isDeleted && finalActualId != widget.pin.rawId) {
        await LocalDb.instance.updatePinCurrentId(widget.pin.rawId, finalActualId);
      }

      await LocalDb.instance.enqueueAction(
        SyncQueueItem(
          baseId: widget.pin.rawId,
          actualId: finalActualId,
          hasBattery: !_isDeleted && _doBattery,
          batteryCapacity: (!_isDeleted && _doBattery) ? capTxt : '',
          batteryTech: (!_isDeleted && _doBattery) ? batTechTxt : '',
          hasModule: !_isDeleted && _doModule,
          moduleSpec: (!_isDeleted && _doModule) ? modSpecTxt : '',
          isDeleted: _isDeleted,
          deletedAt: _isDeleted ? photoTakenAt : '',
          comment: commentTxt,
          author: author,
          photoLocalPath: savedPhotoPath,
          photoFileName: savedPhotoName,
          photoTakenAt: photoTakenAt,
          isOutOfBase: widget.pin.isManualPin,
          pdfName: widget.pin.pdfName,
          pageIndex: widget.pin.pageIndex,
          pinX: (widget.pin.x0 + widget.pin.x1) / 2,
          pinY: (widget.pin.y0 + widget.pin.y1) / 2,
          createdAt: nowStr,
        ),
      );

      if (mounted) {
        Navigator.of(context).pop(status);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Color _previewBadgeColor() {
    if (_isDeleted) return Colors.black87;
    if (_doBattery && _doModule) return const Color(0xFFA61499);
    if (_doBattery) return const Color(0xFFA61499);
    if (_doModule) return const Color(0xFFD90D0D);
    if (_commentCtrl.text.trim().isNotEmpty) return Colors.amber.shade700;
    return Colors.blueGrey;
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final bool photoRequired = _isDeleted || _doBattery || _doModule;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: _previewBadgeColor(),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    _actualIdCtrl.text,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                      decoration: _isDeleted ? TextDecoration.lineThrough : TextDecoration.none,
                      decorationColor: Colors.redAccent,
                      decorationThickness: 2.5,
                      color: (_doBattery && _doModule && !_isDeleted) ? Colors.redAccent : Colors.white,
                    ),
                  ),
                ),
                const Spacer(),
                Flexible(
                  child: Text(
                    widget.pin.isManualPin
                        ? 'Stary nr: brak-nowa oprawa'
                        : 'Stary nr: ${widget.pin.rawId}',
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Aktualny numer z opcją zeskanowania nowego
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _actualIdCtrl,
                    enabled: !_isDeleted,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(
                      labelText: 'Aktualny numer z natury',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: 'Zeskanuj nowy numer z oprawy',
                  onPressed: _isDeleted ? null : _scanNewActualId,
                  icon: const Icon(Icons.qr_code_scanner),
                ),
              ],
            ),
            const SizedBox(height: 10),

            // Opcja usunięcia oprawy z planu
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              activeColor: Colors.red.shade800,
              title: const Text(
                'Oprawa usunięta z obiektu (przekreśl na planie)',
                style: TextStyle(fontWeight: FontWeight.bold, color: Colors.red),
              ),
              subtitle: const Text(
                'Wymaga zdjęcia miejsca pierwotnego montażu. Numer pozostaje wolny do użycia w innym miejscu.',
                style: TextStyle(fontSize: 11),
              ),
              value: _isDeleted,
              onChanged: (v) {
                setState(() {
                  _isDeleted = v;
                  if (v) {
                    _doBattery = false;
                    _doModule = false;
                  }
                });
              },
            ),

            if (!_isDeleted) ...[
              const Divider(),
              // 1. Wymiana baterii (pojemność + technologia)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                activeColor: const Color(0xFFA61499),
                title: const Text('Wymiana baterii (fioletowa ramka)', style: TextStyle(fontWeight: FontWeight.bold)),
                value: _doBattery,
                onChanged: (v) => setState(() => _doBattery = v ?? false),
              ),
              if (_doBattery) ...[
                TextField(
                  controller: _capacityCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Pojemność baterii (wybierz z listy lub wpisz)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: _recentCapacities.map((cap) {
                    return ChoiceChip(
                      label: Text(cap, style: const TextStyle(fontSize: 12)),
                      selected: _capacityCtrl.text.trim() == cap,
                      onSelected: (_) => setState(() => _capacityCtrl.text = cap),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _batTechCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Technologia baterii (wybierz z listy lub wpisz)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: _recentBatTechs.map((tech) {
                    return ChoiceChip(
                      label: Text(tech, style: const TextStyle(fontSize: 12)),
                      selected: _batTechCtrl.text.trim() == tech,
                      onSelected: (_) => setState(() => _batTechCtrl.text = tech),
                    );
                  }).toList(),
                ),
              ],

              const Divider(),
              // 2. Wymiana modułu (moc/technologia modułu)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                activeColor: const Color(0xFFD90D0D),
                title: const Text('Wymiana modułu (czerwona ramka / napis)', style: TextStyle(fontWeight: FontWeight.bold)),
                value: _doModule,
                onChanged: (v) => setState(() => _doModule = v ?? false),
              ),
              if (_doModule) ...[
                TextField(
                  controller: _moduleSpecCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Moc / technologia modułu (wybierz lub wpisz)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: _recentModuleSpecs.map((spec) {
                    return ChoiceChip(
                      label: Text(spec, style: const TextStyle(fontSize: 12)),
                      selected: _moduleSpecCtrl.text.trim() == spec,
                      onSelected: (_) => setState(() => _moduleSpecCtrl.text = spec),
                    );
                  }).toList(),
                ),
              ],
            ],

            const Divider(),
            // 3. Uwagi (dynamiczna lista ostatnich)
            TextField(
              controller: _commentCtrl,
              decoration: const InputDecoration(
                labelText: 'Uwagi (opcjonalne przy wymianie/usunięciu)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: _recentComments.map((qc) {
                return ActionChip(
                  label: Text(qc, style: const TextStyle(fontSize: 11)),
                  onPressed: () {
                    setState(() {
                      final cur = _commentCtrl.text.trim();
                      _commentCtrl.text = cur.isEmpty ? qc : '$cur; $qc';
                    });
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 12),

            // Zdjęcie (obowiązkowe przy baterii, module i usunięciu)
            Row(
              children: [
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: (photoRequired && _rawPhotoPath == null)
                        ? Colors.orange.shade800
                        : null,
                    foregroundColor: (photoRequired && _rawPhotoPath == null)
                        ? Colors.white
                        : null,
                  ),
                  onPressed: _takePhoto,
                  icon: const Icon(Icons.camera_alt),
                  label: Text(_rawPhotoPath == null
                      ? (photoRequired ? 'Zrób zdjęcie (WYMAGANE)' : 'Zrób zdjęcie (opcjonalne)')
                      : 'Zmień zdjęcie'),
                ),
                const SizedBox(width: 12),
                if (_rawPhotoPath != null && File(_rawPhotoPath!).existsSync())
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: Image.file(
                      File(_rawPhotoPath!),
                      width: 64,
                      height: 64,
                      fit: BoxFit.cover,
                    ),
                  )
                else if (widget.existingStatus != null && widget.existingStatus!.photoDriveUrl.isNotEmpty)
                  const Expanded(
                    child: Text(
                      'Zdjęcie zapisane na Google Drive',
                      style: TextStyle(fontSize: 12, color: Colors.green),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),

            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: _isDeleted ? Colors.red.shade800 : Colors.green.shade700,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: _saving ? null : _save,
              icon: Icon(_isDeleted ? Icons.delete_forever : Icons.check_circle),
              label: Text(_saving
                  ? 'Zapisywanie...'
                  : (_isDeleted ? 'POTWIERDŹ USUNIĘCIE OPRAWY Z PLANU' : 'ZATWIERDŹ I ZAPISZ NA PLANIE')),
            ),
          ],
        ),
      ),
    );
  }
}
