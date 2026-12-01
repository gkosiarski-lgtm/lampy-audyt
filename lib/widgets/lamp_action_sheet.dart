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

class LampActionSheet extends StatefulWidget {
  final LampPin pin;
  final LampStatus? existingStatus;
  final String? prefilledScannedId; // jeśli zeskanowano inny numer niż na rzucie

  const LampActionSheet({
    super.key,
    required this.pin,
    this.existingStatus,
    this.prefilledScannedId,
  });

  @override
  State<LampActionSheet> createState() => _LampActionSheetState();
}

class _LampActionSheetState extends State<LampActionSheet> {
  late TextEditingController _actualIdCtrl;
  late TextEditingController _commentCtrl;
  bool _doBattery = false;
  String _capacity = '1500';
  bool _doModule = false;
  String? _rawPhotoPath;
  bool _saving = false;

  final List<String> _capacities = ['1500', '1600', '2500', '8000', '1500P', '2500P'];
  final List<String> _quickComments = [
    'Do wymiany w całości',
    'Brak dostępu',
    'Uszkodzony klosz / obudowa',
    'Nie świeci po wymianie',
  ];

  @override
  void initState() {
    super.initState();
    final st = widget.existingStatus;
    final initialActual = widget.prefilledScannedId ??
        (st != null && st.actualId.isNotEmpty ? st.actualId : widget.pin.displayId);
    _actualIdCtrl = TextEditingController(text: initialActual);
    _commentCtrl = TextEditingController(text: st?.comment ?? '');
    _doBattery = st?.hasBattery ?? true;
    if (st != null && st.batteryCapacity.isNotEmpty && _capacities.contains(st.batteryCapacity)) {
      _capacity = st.batteryCapacity;
    }
    _doModule = st?.hasModule ?? false;
    if (st != null && st.photoLocalPath.isNotEmpty && File(st.photoLocalPath).existsSync()) {
      _rawPhotoPath = st.photoLocalPath;
    }
  }

  @override
  void dispose() {
    _actualIdCtrl.dispose();
    _commentCtrl.dispose();
    super.dispose();
  }

  Future<void> _takePhoto() async {
    final picker = ImagePicker();
    final xfile = await picker.pickImage(source: ImageSource.camera, imageQuality: 92);
    if (xfile != null) {
      setState(() => _rawPhotoPath = xfile.path);
    }
  }

  Future<void> _save() async {
    final commentTxt = _commentCtrl.text.trim();
    if (!_doBattery && !_doModule && commentTxt.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Zaznacz baterię, moduł lub wpisz komentarz!')),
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

      String savedPhotoPath = '';
      String savedPhotoName = '';

      if (_rawPhotoPath != null && File(_rawPhotoPath!).existsSync()) {
        final existingLocal = widget.existingStatus?.photoLocalPath ?? '';
        if (_rawPhotoPath == existingLocal) {
          savedPhotoPath = existingLocal;
          savedPhotoName = p.basename(existingLocal);
        } else {
          final stampedFile = await PhotoService.savePhotoWithBanner(
            sourcePath: _rawPhotoPath!,
            lampId: finalActualId,
            author: author,
            capacity: _doBattery ? _capacity : '',
            comment: commentTxt,
          );
          savedPhotoPath = stampedFile.path;
          savedPhotoName = p.basename(stampedFile.path);
        }
      }

      final nowStr = DateFormat('yyyy-MM-dd HH:mm:ss').format(DateTime.now());
      final status = LampStatus(
        baseId: widget.pin.rawId,
        actualId: finalActualId,
        hasBattery: _doBattery,
        batteryCapacity: _doBattery ? _capacity : '',
        hasModule: _doModule,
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
      if (finalActualId != widget.pin.rawId) {
        await LocalDb.instance.updatePinCurrentId(widget.pin.rawId, finalActualId);
      }

      await LocalDb.instance.enqueueAction(
        SyncQueueItem(
          baseId: widget.pin.rawId,
          actualId: finalActualId,
          hasBattery: _doBattery,
          batteryCapacity: _doBattery ? _capacity : '',
          hasModule: _doModule,
          comment: commentTxt,
          author: author,
          photoLocalPath: savedPhotoPath,
          photoFileName: savedPhotoName,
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
    if (_doBattery && _doModule) return const Color(0xFFA61499);
    if (_doBattery) return const Color(0xFFA61499);
    if (_doModule) return const Color(0xFFD90D0D);
    if (_commentCtrl.text.trim().isNotEmpty) return Colors.amber.shade700;
    return Colors.grey;
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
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
                      color: (_doBattery && _doModule) ? Colors.redAccent : Colors.white,
                    ),
                  ),
                ),
                const Spacer(),
                Text(
                  'Projekt (B): ${widget.pin.rawId}',
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _actualIdCtrl,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                labelText: 'Aktualny numer z natury (kolumna C)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 10),

            // 1. Ptaszek: Wymiana baterii
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              activeColor: const Color(0xFFA61499),
              title: const Text('Wymiana baterii (fioletowa ramka)', style: TextStyle(fontWeight: FontWeight.bold)),
              value: _doBattery,
              onChanged: (v) => setState(() => _doBattery = v ?? false),
            ),
            if (_doBattery)
              Wrap(
                spacing: 8,
                children: _capacities.map((cap) {
                  return ChoiceChip(
                    label: Text(cap),
                    selected: _capacity == cap,
                    onSelected: (_) => setState(() => _capacity = cap),
                  );
                }).toList(),
              ),

            // 2. Ptaszek: Wymiana modułu
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              activeColor: const Color(0xFFD90D0D),
              title: const Text('Wymiana modułu (czerwona ramka / napis)', style: TextStyle(fontWeight: FontWeight.bold)),
              value: _doModule,
              onChanged: (v) => setState(() => _doModule = v ?? false),
            ),

            // 3. Akcja: Komentarz / Uwaga
            TextField(
              controller: _commentCtrl,
              decoration: const InputDecoration(
                labelText: 'Komentarz / Uwaga (można zapisać sam komentarz)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: _quickComments.map((qc) {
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

            // Zdjęcie + podgląd
            Row(
              children: [
                ElevatedButton.icon(
                  onPressed: _takePhoto,
                  icon: const Icon(Icons.camera_alt),
                  label: Text(_rawPhotoPath == null ? 'Zrób zdjęcie' : 'Zmień zdjęcie'),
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
                      'Zdjęcie już zapisane w chmurze Google Drive',
                      style: TextStyle(fontSize: 12, color: Colors.green),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),

            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.green.shade700,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: _saving ? null : _save,
              icon: const Icon(Icons.check_circle),
              label: Text(_saving ? 'Zapisywanie...' : 'ZATWIERDŹ I ZAPISZ NA PLANIE'),
            ),
          ],
        ),
      ),
    );
  }
}
