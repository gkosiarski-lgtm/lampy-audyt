import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/lamp_record.dart';
import '../services/google_sync_service.dart';
import '../services/id_utils.dart';
import '../services/local_db.dart';

class LampActionSheet extends StatefulWidget {
  final LampPin pin;
  final LampStatus? existingStatus;
  final String? prefilledScannedId;
  final String? initialComment;

  const LampActionSheet({
    super.key,
    required this.pin,
    this.existingStatus,
    this.prefilledScannedId,
    this.initialComment,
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

  bool _showManualCapField = false;
  bool _showManualTechField = false;
  bool _showManualModField = false;

  String _photoLocalPath = '';
  String _photoFileName = '';
  String _photoTakenAt = '';
  String _historyDateLabel = '';
  Uint8List? _remotePhotoBytes;
  bool _loadingRemotePhoto = false;
  bool _saving = false;

  static const List<String> _batteryCapacities = [
    '1500mAh',
    '1600mAh',
    '2400mAh',
    '3000mAh',
    '4000mAh',
    '4500mAh',
    '8000mAh',
  ];
  static const List<String> _batteryTechs = ['LiFePO4', 'NiMH', 'NiCd'];
  static const List<String> _modulePowers = ['1W', '2W', '3W', '5W'];

  String _normalizeInitCapToMah(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final ahMatch = RegExp(r'^(\d+(?:[.,]\d+)?)\s*ah$', caseSensitive: false).firstMatch(trimmed);
    if (ahMatch != null) {
      final val = double.tryParse(ahMatch.group(1)!.replaceAll(',', '.'));
      if (val != null) return '${(val * 1000).round()}mAh';
    }
    final numOnly = RegExp(r'^(\d+)$').firstMatch(trimmed);
    if (numOnly != null) {
      return '${numOnly.group(1)}mAh';
    }
    final mahMatch = RegExp(r'^(\d+)\s*mah$', caseSensitive: false).firstMatch(trimmed);
    if (mahMatch != null) {
      return '${mahMatch.group(1)}mAh';
    }
    return trimmed;
  }

  String _resolvePhotoDateLabel({
    required String localPath,
    required String fileName,
    required String driveUrl,
    required String fallbackUpdatedAt,
  }) {
    for (final candidate in [fileName, p.basename(localPath), driveUrl]) {
      final extracted = GoogleSyncService.extractHumanDateTimeFromText(candidate);
      if (extracted.isNotEmpty) return extracted;
    }
    return GoogleSyncService.extractHumanDateTimeFromText(fallbackUpdatedAt);
  }

  @override
  void initState() {
    super.initState();
    final st = widget.existingStatus;

    final initialActual = (widget.prefilledScannedId != null && widget.prefilledScannedId!.isNotEmpty)
        ? IdUtils.formatMacId(widget.prefilledScannedId!)
        : (st?.actualId.isNotEmpty == true ? st!.actualId : '');

    final initCap = _normalizeInitCapToMah(st?.batteryCapacity ?? '');
    final initTech = st?.batteryTech ?? '';
    final initMod = st?.moduleSpec ?? '';
    final initComment = (widget.initialComment != null && widget.initialComment!.isNotEmpty)
        ? widget.initialComment!
        : (st?.comment ?? '');

    _actualIdCtrl = TextEditingController(text: initialActual);
    _batteryCapCtrl = TextEditingController(text: initCap);
    _batteryTechCtrl = TextEditingController(text: initTech);
    _moduleSpecCtrl = TextEditingController(text: initMod);
    _commentCtrl = TextEditingController(text: initComment);

    _hasBattery = st?.hasBattery ?? false;
    _hasModule = st?.hasModule ?? false;
    _isDeleted = st?.isDeleted ?? false;
    _photoLocalPath = st?.photoLocalPath ?? '';
    _photoFileName = _photoLocalPath.isNotEmpty ? p.basename(_photoLocalPath) : '';

    final resolvedPhotoDate = _resolvePhotoDateLabel(
      localPath: _photoLocalPath,
      fileName: _photoFileName,
      driveUrl: st?.photoDriveUrl ?? '',
      fallbackUpdatedAt: st?.updatedAt ?? '',
    );
    _photoTakenAt = resolvedPhotoDate;
    _historyDateLabel = resolvedPhotoDate;

    _showManualCapField = initCap.isNotEmpty && !_batteryCapacities.contains(initCap);
    _showManualTechField = initTech.isNotEmpty && !_batteryTechs.contains(initTech);
    _showManualModField = initMod.isNotEmpty && !_modulePowers.contains(initMod);

    if ((_photoLocalPath.isEmpty || !File(_photoLocalPath).existsSync()) &&
        (st?.photoDriveUrl ?? '').isNotEmpty) {
      _tryLoadDrivePhoto(st!.photoDriveUrl);
    }
  }

  Future<void> _tryLoadDrivePhoto(String driveUrl) async {
    if (_loadingRemotePhoto || driveUrl.trim().isEmpty) return;
    setState(() => _loadingRemotePhoto = true);
    try {
      final bytes = await GoogleSyncService.instance.downloadPhotoBytesByUrlOrName(driveUrl);
      if (mounted && bytes != null && bytes.isNotEmpty) {
        setState(() => _remotePhotoBytes = bytes);
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingRemotePhoto = false);
    }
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
      _historyDateLabel = humanDateTime;
      _remotePhotoBytes = null;
    });
  }

  Future<void> _openFullPhotoPreview() async {
    final hasLocal = _photoLocalPath.isNotEmpty && File(_photoLocalPath).existsSync();
    final driveUrl = widget.existingStatus?.photoDriveUrl ?? '';

    if (!hasLocal && _remotePhotoBytes == null && driveUrl.isNotEmpty) {
      await _tryLoadDrivePhoto(driveUrl);
    }

    if (!mounted) return;
    if (!hasLocal && _remotePhotoBytes == null && driveUrl.isEmpty) return;

    final previewDate = _resolvePhotoDateLabel(
      localPath: _photoLocalPath,
      fileName: _photoFileName,
      driveUrl: driveUrl,
      fallbackUpdatedAt: _photoTakenAt.isNotEmpty ? _photoTakenAt : _historyDateLabel,
    );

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
                    : (_remotePhotoBytes != null
                        ? Image.memory(_remotePhotoBytes!, fit: BoxFit.contain)
                        : Padding(
                            padding: const EdgeInsets.all(20),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.cloud_done, color: Colors.lightBlueAccent, size: 48),
                                const SizedBox(height: 12),
                                const Text(
                                  'Link do zdjęcia w arkuszu:',
                                  style: TextStyle(color: Colors.white70),
                                ),
                                const SizedBox(height: 6),
                                SelectableText(
                                  driveUrl,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: Colors.lightBlueAccent, fontSize: 12),
                                ),
                                const SizedBox(height: 10),
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(foregroundColor: Colors.white),
                                  icon: const Icon(Icons.copy, size: 16),
                                  label: const Text('Kopiuj link / nazwę'),
                                  onPressed: () async {
                                    await Clipboard.setData(ClipboardData(text: driveUrl));
                                    if (!ctx.mounted) return;
                                    ScaffoldMessenger.of(ctx).showSnackBar(
                                      const SnackBar(content: Text('Skopiowano do schowka')),
                                    );
                                  },
                                ),
                              ],
                            ),
                          )),
              ),
            ),
            if (previewDate.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  'Data i godzina: $previewDate',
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
          : (_historyDateLabel.isNotEmpty
              ? _historyDateLabel
              : DateFormat('yyyy-MM-dd HH:mm').format(now));

      final baseId = IdUtils.formatMacId(widget.pin.rawId);
      final rawActual = _actualIdCtrl.text.trim();
      final actualId = (rawActual.isNotEmpty && rawActual.toLowerCase() != 'brak')
          ? IdUtils.formatMacId(rawActual)
          : '';

      final batCap = _normalizeInitCapToMah(_batteryCapCtrl.text);
      final batTech = _batteryTechCtrl.text.trim();
      final modSpec = _moduleSpecCtrl.text.trim();
      final comment = _commentCtrl.text.trim();
      final deletedAtStr = _isDeleted
          ? (widget.existingStatus?.deletedAt.isNotEmpty == true
              ? widget.existingStatus!.deletedAt
              : dateTimeStr)
          : '';

      final bool isRelocatedOrManual =
          widget.pin.isManualPin || (widget.existingStatus?.hasRelocatedCoords ?? false);
      final bool isOutOfBase =
          widget.pin.isManualPin || (widget.existingStatus?.isOutOfBase ?? false);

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
        photoLocalPath: _photoLocalPath.isNotEmpty
            ? _photoLocalPath
            : (widget.existingStatus?.photoLocalPath ?? ''),
        photoDriveUrl: _photoLocalPath.isNotEmpty
            ? ''
            : (widget.existingStatus?.photoDriveUrl ?? ''),
        isOutOfBase: isOutOfBase,
        hasRelocatedCoords: isRelocatedOrManual,
        pdfName: widget.pin.pdfName,
        pageIndex: widget.pin.pageIndex,
        pinX: widget.pin.centerX,
        pinY: widget.pin.centerY,
        updatedAt: dateTimeStr,
      );

      await LocalDb.instance.upsertStatus(status);

      if (!_isDeleted && actualId.isNotEmpty && actualId != baseId) {
        if (widget.pin.id != null) {
          await LocalDb.instance.updateSpecificPinCurrentId(widget.pin.id!, actualId);
        } else {
          await LocalDb.instance.updatePinCurrentId(baseId, actualId);
        }
      }

      final resolvedFileName = _photoFileName.isNotEmpty
          ? _photoFileName
          : (_photoLocalPath.isNotEmpty ? p.basename(_photoLocalPath) : '');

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
        photoFileName: resolvedFileName,
        photoTakenAt: dateTimeStr,
        isOutOfBase: isOutOfBase,
        hasRelocatedCoords: isRelocatedOrManual,
        pdfName: widget.pin.pdfName,
        pageIndex: widget.pin.pageIndex,
        pinX: widget.pin.centerX,
        pinY: widget.pin.centerY,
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
    final hasRemotePhoto = _remotePhotoBytes != null;
    final hasDriveLink = (st?.photoDriveUrl ?? '').isNotEmpty;
    final hasAnyPhoto = hasLocalPhoto || hasRemotePhoto || hasDriveLink;

    Color badgeBg = const Color(0xFF1565C0);
    Color badgeText = Colors.white;
    if (_isDeleted) {
      badgeBg = Colors.red.shade900;
      badgeText = Colors.white;
    } else if (_hasBattery && _hasModule) {
      badgeBg = const Color(0xFF9C27B0);
      badgeText = const Color(0xFFFF1744);
    } else if (_hasBattery) {
      badgeBg = const Color(0xFF9C27B0);
      badgeText = Colors.white;
    } else if (_hasModule) {
      badgeBg = const Color(0xFFD32F2F);
      badgeText = Colors.white;
    }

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
                  const Text('Oprawa: ', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: badgeBg,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      widget.pin.displayId,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: badgeText,
                      ),
                    ),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('Wróć'),
                  ),
                ],
              ),
              Text(
                'Rysunek: ${widget.pin.pdfName}',
                style: const TextStyle(fontSize: 12, color: Colors.black54),
                overflow: TextOverflow.ellipsis,
              ),
              const Divider(),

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
                            width: 72,
                            height: 72,
                            margin: const EdgeInsets.only(right: 10),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Colors.blueGrey),
                              color: Colors.grey.shade200,
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: hasLocalPhoto
                                ? Image.file(File(_photoLocalPath), fit: BoxFit.cover)
                                : (hasRemotePhoto
                                    ? Image.memory(_remotePhotoBytes!, fit: BoxFit.cover)
                                    : (_loadingRemotePhoto
                                        ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                                        : const Column(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            children: [
                                              Icon(Icons.cloud_done, color: Colors.blue),
                                              Text('Dysk foto', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
                                            ],
                                          ))),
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
                                '• Bateria: ${st.batteryCapacity.isNotEmpty ? st.batteryCapacity : "wymieniona"}'
                                '${st.batteryTech.isNotEmpty ? " (${st.batteryTech})" : ""}',
                                style: const TextStyle(fontSize: 12, color: Color(0xFF6A1B9A), fontWeight: FontWeight.w600),
                              ),
                            if (st.hasModule)
                              Text(
                                '• Moduł: ${st.moduleSpec.isNotEmpty ? st.moduleSpec : "wymieniony"}',
                                style: const TextStyle(fontSize: 12, color: Color(0xFFC62828), fontWeight: FontWeight.w600),
                              ),
                            if (st.isDeleted)
                              Text(
                                '• Usunięta: ${st.deletedAt.isNotEmpty ? GoogleSyncService.extractHumanDateTimeFromText(st.deletedAt) : "tak"}',
                                style: const TextStyle(fontSize: 12, color: Colors.red, fontWeight: FontWeight.bold),
                              ),
                            if (_historyDateLabel.isNotEmpty)
                              Text(
                                '• Data / godzina: $_historyDateLabel',
                                style: const TextStyle(fontSize: 11, color: Colors.black87),
                              ),
                            if (hasAnyPhoto)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: InkWell(
                                  onTap: _openFullPhotoPreview,
                                  child: const Text(
                                    'Dotknij miniaturę, aby otworzyć zdjęcie',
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
                Row(
                  children: [
                    const Text('Pojemność (mAh): ', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final cap in _batteryCapacities)
                            ChoiceChip(
                              label: Text(cap, style: const TextStyle(fontSize: 12)),
                              selected: _batteryCapCtrl.text == cap && !_showManualCapField,
                              onSelected: (_) {
                                setState(() {
                                  _showManualCapField = false;
                                  _batteryCapCtrl.text = cap;
                                });
                              },
                            ),
                          IconButton(
                            tooltip: 'Wpisz ręcznie pojemność w mAh',
                            icon: const Icon(Icons.edit, size: 18),
                            onPressed: () => setState(() => _showManualCapField = !_showManualCapField),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (_showManualCapField) ...[
                  const SizedBox(height: 6),
                  TextField(
                    controller: _batteryCapCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Pojemność baterii w mAh (wpis ręczny, np. 2400mAh)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Text('Technologia: ', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final tech in _batteryTechs)
                            ChoiceChip(
                              label: Text(tech, style: const TextStyle(fontSize: 12)),
                              selected: _batteryTechCtrl.text == tech && !_showManualTechField,
                              onSelected: (_) {
                                setState(() {
                                  _showManualTechField = false;
                                  _batteryTechCtrl.text = tech;
                                });
                              },
                            ),
                          IconButton(
                            tooltip: 'Wpisz ręcznie technologię',
                            icon: const Icon(Icons.edit, size: 18),
                            onPressed: () => setState(() => _showManualTechField = !_showManualTechField),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (_showManualTechField) ...[
                  const SizedBox(height: 6),
                  TextField(
                    controller: _batteryTechCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Technologia baterii (wpis ręczny)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
              ],

              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Wymiana modułu'),
                value: _hasModule,
                onChanged: (v) => setState(() => _hasModule = v ?? false),
              ),
              if (_hasModule) ...[
                Row(
                  children: [
                    const Text('Moc modułu: ', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final pow in _modulePowers)
                            ChoiceChip(
                              label: Text(pow, style: const TextStyle(fontSize: 12)),
                              selected: _moduleSpecCtrl.text == pow && !_showManualModField,
                              onSelected: (_) {
                                setState(() {
                                  _showManualModField = false;
                                  _moduleSpecCtrl.text = pow;
                                });
                              },
                            ),
                          IconButton(
                            tooltip: 'Wpisz ręcznie moc / opis modułu',
                            icon: const Icon(Icons.edit, size: 18),
                            onPressed: () => setState(() => _showManualModField = !_showManualModField),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (_showManualModField) ...[
                  const SizedBox(height: 6),
                  TextField(
                    controller: _moduleSpecCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Moc / opis modułu (wpis ręczny)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
              ],

              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Lampa usunięta z obiektu (skreślenie na planie)'),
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
                  child: Text('Data i godzina: $_photoTakenAt', style: const TextStyle(fontSize: 11, color: Colors.black54)),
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
