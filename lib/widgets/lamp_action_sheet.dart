import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/lamp_record.dart';
import '../services/id_utils.dart';
import '../services/local_db.dart';

class LampActionSheet extends StatefulWidget {
  final LampPin pin;
  final LampStatus? existingStatus;
  final String? prefilledScannedId;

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
  late TextEditingController _batteryCapCtrl;
  late TextEditingController _batteryTechCtrl;
  late TextEditingController _moduleSpecCtrl;
  late TextEditingController _commentCtrl;

  bool _hasBattery = false;
  bool _hasModule = false;
  bool _isDeleted = false;

  String _photoLocalPath = '';
  String _photoFileName = '';
  String _photoTakenAt = '';
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final st = widget.existingStatus;

    final initialActual = (widget.prefilledScannedId != null && widget.prefilledScannedId!.isNotEmpty)
        ? IdUtils.formatMacId(widget.prefilledScannedId!)
        : (st?.actualId.isNotEmpty == true ? st!.actualId : '');

    _actualIdCtrl = TextEditingController(text: initialActual);
    _batteryCapCtrl = TextEditingController(text: st?.batteryCapacity ?? '');
    _batteryTechCtrl = TextEditingController(text: st?.batteryTech ?? '');
    _moduleSpecCtrl = TextEditingController(text: st?.moduleSpec ?? '');
    _commentCtrl = TextEditingController(text: st?.comment ?? '');

    _hasBattery = st?.hasBattery ?? false;
    _hasModule = st?.hasModule ?? false;
    _isDeleted = st?.isDeleted ?? false;
    _photoLocalPath = st?.photoLocalPath ?? '';
    _photoTakenAt = st?.updatedAt ?? '';
  }

  @override
  void dispose() {
    _actualIdCtrl.dispose();
    _batteryCapCtrl.dispose();
    _batteryTechCtrl.dispose();
    _moduleSpecCtrl.dispose();
    _commentCtrl.dispose();
    super.dispose();
  }

  Future<void> _takePhoto() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(source: ImageSource.camera, imageQuality: 85);
    if (picked == null) return;

    final now = DateTime.now();
    final tsStamp = DateFormat('yyyy-MM-dd_HHmmss').format(now);
    final humanDateTime = DateFormat('yyyy-MM-dd HH:mm').format(now);

    final rawActual = _actualIdCtrl.text.trim();
    final idPart = (rawActual.isNotEmpty && rawActual.toLowerCase() != 'brak')
        ? IdUtils.formatMacId(rawActual).replaceAll(':', '-')
        : widget.pin.rawId.replaceAll(':', '-');

    final ext = p.extension(picked.path).isNotEmpty ? p.extension(picked.path) : '.jpg';
    final fileName = '${tsStamp}_$idPart$ext';

    final appDir = await getApplicationDocumentsDirectory();
    final photosDir = Directory(p.join(appDir.path, 'zdjecia_audyt'));
    if (!photosDir.existsSync()) photosDir.createSync(recursive: true);

    final savedPath = p.join(photosDir.path, fileName);
    await File(picked.path).copy(savedPath);

    if (!mounted) return;
    setState(() {
      _photoLocalPath = savedPath;
      _photoFileName = fileName;
      _photoTakenAt = humanDateTime;
    });
  }

  void _openFullPhotoPreview() {
    final hasLocal = _photoLocalPath.isNotEmpty && File(_photoLocalPath).existsSync();
    final driveUrl = widget.existingStatus?.photoDriveUrl ?? '';

    if (!hasLocal && driveUrl.isEmpty) return;

    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppBar(
              backgroundColor: Colors.black87,
              foregroundColor: Colors.white,
              automaticallyImplyLeading: false,
              title: Text(
                'Zdjęcie: ${widget.pin.rawId}',
                style: const TextStyle(fontSize: 14),
              ),
              actions: [
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(ctx).pop(),
                ),
              ],
            ),
            Flexible(
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 5.0,
                child: hasLocal
                    ? Image.file(File(_photoLocalPath), fit: BoxFit.contain)
                    : Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.cloud_done, color: Colors.lightBlueAccent, size: 48),
                            const SizedBox(height: 12),
                            const Text(
                              'Zdjęcie zapisane na Dysku Google:',
                              style: TextStyle(color: Colors.white70),
                            ),
                            const SizedBox(height: 6),
                            SelectableText(
                              driveUrl,
                              style: const TextStyle(color: Colors.lightBlueAccent, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
            if (_photoTakenAt.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  'Data i godzina: $_photoTakenAt',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);

    try {
      final prefs = await SharedPreferences.getInstance();
      final author = prefs.getString('author_name') ?? '';
      final now = DateTime.now();
      final isoNow = now.toIso8601String();
      final dateTimeStr = _photoTakenAt.isNotEmpty
          ? _photoTakenAt
          : DateFormat('yyyy-MM-dd HH:mm').format(now);

      final baseId = IdUtils.formatMacId(widget.pin.rawId);
      final rawActual = _actualIdCtrl.text.trim();
      final actualId = (rawActual.isNotEmpty && rawActual.toLowerCase() != 'brak')
          ? IdUtils.formatMacId(rawActual)
          : '';

      final batCap = _batteryCapCtrl.text.trim();
      final batTech = _batteryTechCtrl.text.trim();
      final modSpec = _moduleSpecCtrl.text.trim();
      final comment = _commentCtrl.text.trim();
      final deletedAtStr = _isDeleted
          ? (widget.existingStatus?.deletedAt.isNotEmpty == true
              ? widget.existingStatus!.deletedAt
              : dateTimeStr)
          : '';

      final status = LampStatus(
        baseId: baseId,
        actualId: actualId,
        hasBattery: _hasBattery,
        batteryCapacity: _hasBattery ? batCap : '',
        batteryTech: _hasBattery ? batTech : '',
        hasModule: _hasModule,
        moduleSpec: _hasModule ? modSpec : '',
        isDeleted: _isDeleted,
        deletedAt: deletedAtStr,
        comment: comment,
        author: author,
        photoLocalPath: _photoLocalPath.isNotEmpty ? _photoLocalPath : (widget.existingStatus?.photoLocalPath ?? ''),
        photoDriveUrl: widget.existingStatus?.photoDriveUrl ?? '',
        isOutOfBase: widget.pin.isManualPin || (widget.existingStatus?.isOutOfBase ?? false),
        pdfName: widget.pin.pdfName,
        pageIndex: widget.pin.pageIndex,
        pinX: (widget.pin.x0 + widget.pin.x1) / 2,
        pinY: (widget.pin.y0 + widget.pin.y1) / 2,
        updatedAt: dateTimeStr,
      );

      await LocalDb.instance.upsertStatus(status);

      if (!_isDeleted && actualId.isNotEmpty && actualId != baseId) {
        await LocalDb.instance.updatePinCurrentId(baseId, actualId);
      }

      final queueItem = SyncQueueItem(
        baseId: baseId,
        actualId: actualId,
        hasBattery: _hasBattery,
        batteryCapacity: _hasBattery ? batCap : '',
        batteryTech: _hasBattery ? batTech : '',
        hasModule: _hasModule,
        moduleSpec: _hasModule ? modSpec : '',
        isDeleted: _isDeleted,
        deletedAt: deletedAtStr,
        comment: comment,
        author: author,
        photoLocalPath: _photoLocalPath,
        photoFileName: _photoFileName,
        photoTakenAt: dateTimeStr,
        isOutOfBase: widget.pin.isManualPin || (widget.existingStatus?.isOutOfBase ?? false),
        pdfName: widget.pin.pdfName,
        pageIndex: widget.pin.pageIndex,
        pinX: (widget.pin.x0 + widget.pin.x1) / 2,
        pinY: (widget.pin.y0 + widget.pin.y1) / 2,
        createdAt: isoNow,
        synced: 0,
      );

      await LocalDb.instance.enqueueAction(queueItem);

      if (!mounted) return;
      Navigator.of(context).pop(true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.existingStatus;
    final hasLocalPhoto = _photoLocalPath.isNotEmpty && File(_photoLocalPath).existsSync();
    final hasDrivePhoto = (st?.photoDriveUrl ?? '').isNotEmpty;
    final hasAnyPhoto = hasLocalPhoto || hasDrivePhoto;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 14,
          bottom: MediaQuery.of(context).viewInsets.bottom + 14,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  IconButton(
                    tooltip: 'Powrót do mapy',
                    icon: const Icon(Icons.arrow_back),
                    onPressed: () => Navigator.of(context).pop(false),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Oprawa: ${widget.pin.rawId}',
                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                        ),
                        Text(
                          'Rysunek: ${widget.pin.pdfName}',
                          style: const TextStyle(fontSize: 12, color: Colors.black54),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('Wróć'),
                  ),
                ],
              ),
              const Divider(),

              // Blok historii z arkusza / wcześniejszego wpisu
              if (st != null && (st.hasBattery || st.hasModule || st.isDeleted || st.comment.isNotEmpty || hasAnyPhoto))
                Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.amber.shade400),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (hasAnyPhoto)
                        GestureDetector(
                          onTap: _openFullPhotoPreview,
                          child: Container(
                            width: 68,
                            height: 68,
                            margin: const EdgeInsets.only(right: 10),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Colors.blueGrey),
                              color: Colors.grey.shade200,
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: hasLocalPhoto
                                ? Image.file(File(_photoLocalPath), fit: BoxFit.cover)
                                : const Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(Icons.image, color: Colors.blue),
                                      Text('Foto', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
                                    ],
                                  ),
                          ),
                        ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Historia oprawy:',
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                            if (st.hasBattery)
                              Text(
                                '• Bateria wymieniona: ${st.batteryCapacity.isNotEmpty ? st.batteryCapacity : "tak"}',
                                style: const TextStyle(fontSize: 12, color: Color(0xFF6A1B9A), fontWeight: FontWeight.w600),
                              ),
                            if (st.hasModule)
                              Text(
                                '• Moduł wymieniony: ${st.moduleSpec.isNotEmpty ? st.moduleSpec : "tak"}',
                                style: const TextStyle(fontSize: 12, color: Color(0xFFC62828), fontWeight: FontWeight.w600),
                              ),
                            if (st.isDeleted)
                              Text(
                                '• Lampa usunięta: ${st.deletedAt.isNotEmpty ? st.deletedAt : "tak"}',
                                style: const TextStyle(fontSize: 12, color: Colors.red, fontWeight: FontWeight.bold),
                              ),
                            if (st.updatedAt.isNotEmpty)
                              Text(
                                '• Data / godzina wpisu: ${st.updatedAt}',
                                style: const TextStyle(fontSize: 11, color: Colors.black87),
                              ),
                            if (hasAnyPhoto)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: InkWell(
                                  onTap: _openFullPhotoPreview,
                                  child: const Text(
                                    'Dotknij miniaturę, aby powiększyć zdjęcie',
                                    style: TextStyle(fontSize: 11, color: Colors.blue, decoration: TextDecoration.underline),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

              TextField(
                controller: _actualIdCtrl,
                decoration: const InputDecoration(
                  labelText: 'Aktualny numer oprawy (opcjonalnie po wymianie)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),

              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Wymiana baterii'),
                value: _hasBattery,
                onChanged: (v) => setState(() => _hasBattery = v ?? false),
              ),
              if (_hasBattery) ...[
                TextField(
                  controller: _batteryCapCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Pojemność / wpis baterii (np. 3Ah)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: _batteryTechCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Technologia / opis (np. LiFePO4)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
              ],

              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Wymiana modułu'),
                value: _hasModule,
                onChanged: (v) => setState(() => _hasModule = v ?? false),
              ),
              if (_hasModule) ...[
                TextField(
                  controller: _moduleSpecCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Typ / opis modułu (opcjonalnie)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
              ],

              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Lampa usunięta z obiektu'),
                value: _isDeleted,
                onChanged: (v) => setState(() => _isDeleted = v ?? false),
              ),
              const SizedBox(height: 6),

              TextField(
                controller: _commentCtrl,
                decoration: const InputDecoration(
                  labelText: 'Uwagi / komentarz',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),

              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _takePhoto,
                      icon: const Icon(Icons.camera_alt),
                      label: Text(hasAnyPhoto ? 'Zrób nowe zdjęcie' : 'Zrób zdjęcie'),
                    ),
                  ),
                  if (hasAnyPhoto) ...[
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _openFullPhotoPreview,
                      icon: const Icon(Icons.zoom_in),
                      label: const Text('Podgląd'),
                    ),
                  ],
                ],
              ),
              if (_photoTakenAt.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Czas rejestracji: $_photoTakenAt', style: const TextStyle(fontSize: 11, color: Colors.black54)),
                ),

              const SizedBox(height: 14),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 13)),
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.save),
                label: const Text('ZAPISZ I WRÓĆ DO MAPY'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
