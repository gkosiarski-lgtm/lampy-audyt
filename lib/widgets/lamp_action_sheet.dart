import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/lamp_record.dart';
import '../services/google_sync_service.dart';
import '../services/id_utils.dart';
import '../services/local_db.dart';

class LampActionSheetResult {
  final bool saved;
  final bool triggerScan;
  final String? selectedActualId;
  final bool hasBattery;
  final String batteryCapacity;
  final String batteryTech;
  final bool hasModule;
  final String moduleSpec;
  final bool isDeleted;
  final String comment;
  final String? photoLocalPath;
  final bool isOutOfBase;
  final bool hasRelocatedCoords;
  final String coordsEntry;
  final bool addNewExcelRow;
  final bool appendCoords;
  final List<LampPin> startDuplicateVerificationPins;
  final String? duplicateNewActualId;

  const LampActionSheetResult({
    this.saved = false,
    this.triggerScan = false,
    this.selectedActualId,
    this.hasBattery = false,
    this.batteryCapacity = '',
    this.batteryTech = '',
    this.hasModule = false,
    this.moduleSpec = '',
    this.isDeleted = false,
    this.comment = '',
    this.photoLocalPath,
    this.isOutOfBase = false,
    this.hasRelocatedCoords = false,
    this.coordsEntry = '',
    this.addNewExcelRow = false,
    this.appendCoords = false,
    this.startDuplicateVerificationPins = const [],
    this.duplicateNewActualId,
  });
}

class LampActionSheet extends StatefulWidget {
  final LampPin pin;
  final LampStatus? existingStatus;
  final String? prefilledScannedId;
  final String? initialComment;
  final List<LampPin> pagePins;
  final Map<String, LampStatus> allStatuses;
  final bool forceSaveCoords;
  final bool appendCoordsMode;
  final bool addNewExcelRowMode;

  const LampActionSheet({
    super.key,
    required this.pin,
    this.existingStatus,
    this.prefilledScannedId,
    this.initialComment,
    this.pagePins = const [],
    this.allStatuses = const {},
    this.forceSaveCoords = false,
    this.appendCoordsMode = false,
    this.addNewExcelRowMode = false,
  });

  @override
  State<LampActionSheet> createState() => _LampActionSheetState();
}

class _LampActionSheetState extends State<LampActionSheet> {
  final _picker = ImagePicker();

  static const String _kRecentBatCapKey = 'recent_battery_caps';
  static const String _kRecentBatTechKey = 'recent_battery_techs';
  static const String _kRecentModSpecKey = 'recent_module_specs';

  late TextEditingController _currentIdCtrl;
  late TextEditingController _batCapCtrl;
  late TextEditingController _batTechCtrl;
  late TextEditingController _modSpecCtrl;
  late TextEditingController _commentCtrl;
  late TextEditingController _coordsCtrl;

  late bool _hasBattery;
  late bool _hasModule;
  late bool _isDeleted;
  late bool _isOutOfBase;
  late bool _hasRelocatedCoords;
  late bool _addNewExcelRow;
  late bool _appendCoords;

  List<String> _recentBatCaps = const [];
  List<String> _recentBatTechs = const [];
  List<String> _recentModSpecs = const [];

  String? _photoPath;
  String? _existingPhotoUrl;
  String _photoTimestamp = '';
  Uint8List? _remotePhotoBytes;
  bool _loadingRemotePhoto = false;
  String _savedAuthor = '';
  String _savedUpdatedAt = '';
  bool _saving = false;

  static const List<String> _batteryCapOptions = [
    '',
    '1500mAh',
    '1800mAh',
    '3000mAh',
    '4000mAh',
    '4500mAh',
    '8000mAh',
  ];

  static const List<String> _batteryTechOptions = [
    '',
    'NiMH',
    'LiFePO4',
    'Li-Ion',
    'Pb',
  ];

  static const List<String> _moduleSpecOptions = [
    '',
    '1W',
    '2W',
    '3W',
    '5W',
    'LED',
  ];

  List<String> get _allKnownIds {
    final set = <String>{};
    for (final p in widget.pagePins) {
      if (p.rawId.trim().isNotEmpty) set.add(p.rawId.trim());
      if (p.currentId.trim().isNotEmpty) set.add(p.currentId.trim());
    }
    for (final st in widget.allStatuses.values) {
      if (st.baseId.trim().isNotEmpty) set.add(st.baseId.trim());
      if (st.actualId.trim().isNotEmpty && st.actualId.trim().toLowerCase() != 'brak') {
        set.add(st.actualId.trim());
      }
    }
    return set.toList()..sort();
  }

  String _cleanInitialBatteryCap(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return '';
    final colonMatch = RegExp(r'^[A-Za-z0-9\s]+\:\s*(.+)$').firstMatch(s);
    return colonMatch != null ? colonMatch.group(1)!.trim() : s;
  }

  @override
  void initState() {
    super.initState();
    final st = widget.existingStatus;
    final scanned = widget.prefilledScannedId?.trim() ?? '';
    final initialCurrent = scanned.isNotEmpty
        ? scanned
        : ((st?.actualId.isNotEmpty == true)
            ? st!.actualId
            : (widget.pin.currentId.isNotEmpty ? widget.pin.currentId : ''));

    _currentIdCtrl = TextEditingController(text: initialCurrent);
    _batCapCtrl = TextEditingController(text: _cleanInitialBatteryCap(st?.batteryCapacity));
    _batTechCtrl = TextEditingController(text: st?.batteryTech ?? '');
    _modSpecCtrl = TextEditingController(text: st?.moduleSpec ?? '');
    _commentCtrl = TextEditingController(
      text: (widget.initialComment?.trim().isNotEmpty == true)
          ? widget.initialComment!.trim()
          : (st?.comment ?? ''),
    );
    _coordsCtrl = TextEditingController(
      text: (st?.coordsRaw.isNotEmpty == true)
          ? st!.coordsRaw
          : GoogleSyncService.formatShortCoordEntry(
              widget.pin.pdfName,
              widget.pin.centerX,
              widget.pin.centerY,
            ),
    );

    _hasBattery = st?.hasBattery ?? false;
    _hasModule = st?.hasModule ?? false;
    _isDeleted = st?.isDeleted ?? false;
    _isOutOfBase = st?.isOutOfBase ?? false;
    _hasRelocatedCoords = (st?.hasRelocatedCoords ?? false) || widget.forceSaveCoords;
    _addNewExcelRow = widget.addNewExcelRowMode;
    _appendCoords = widget.appendCoordsMode;

    _existingPhotoUrl = (st?.photoDriveUrl.isNotEmpty == true) ? st!.photoDriveUrl : null;
    _savedAuthor = st?.author ?? '';
    _savedUpdatedAt = st?.updatedAt ?? '';
    _photoTimestamp = GoogleSyncService.extractHumanDateTimeFromText(st?.updatedAt);

    _batCapCtrl.addListener(_refreshOverlay);
    _batTechCtrl.addListener(_refreshOverlay);
    _modSpecCtrl.addListener(_refreshOverlay);
    _currentIdCtrl.addListener(_refreshOverlay);

    _loadPrefsAndHistory();

    if (_existingPhotoUrl != null) {
      _tryLoadRemotePhoto(_existingPhotoUrl!);
    }
  }

  void _refreshOverlay() {
    if (mounted) setState(() {});
  }

  Future<void> _loadPrefsAndHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final prefAuthor = prefs.getString('author_name')?.trim() ?? '';
    final caps = prefs.getStringList(_kRecentBatCapKey) ?? const [];
    final techs = prefs.getStringList(_kRecentBatTechKey) ?? const [];
    final mods = prefs.getStringList(_kRecentModSpecKey) ?? const [];
    if (!mounted) return;
    setState(() {
      if (prefAuthor.isNotEmpty) {
        _savedAuthor = prefAuthor;
      }
      _recentBatCaps = caps;
      _recentBatTechs = techs;
      _recentModSpecs = mods;
    });
  }

  Future<void> _pushRecent(SharedPreferences prefs, String key, String value) async {
    final clean = value.trim();
    if (clean.isEmpty) return;
    final current = List<String>.from(prefs.getStringList(key) ?? const []);
    current.removeWhere((e) => e.toLowerCase() == clean.toLowerCase());
    current.insert(0, clean);
    if (current.length > 6) {
      current.removeRange(6, current.length);
    }
    await prefs.setStringList(key, current);
  }

  Future<void> _tryLoadRemotePhoto(String url) async {
    setState(() => _loadingRemotePhoto = true);
    final bytes = await GoogleSyncService.instance.downloadPhotoBytesByUrlOrName(url);
    if (!mounted) return;
    setState(() {
      _remotePhotoBytes = bytes;
      _loadingRemotePhoto = false;
    });
  }

  Future<void> _takePhoto() async {
    final XFile? shot = await _picker.pickImage(
      source: ImageSource.camera,
      imageQuality: 82,
      maxWidth: 1600,
    );
    if (shot == null) return;

    final now = DateTime.now();
    final humanTs = DateFormat('yyyy-MM-dd HH:mm').format(now);
    final fileTs = DateFormat('yyyy-MM-dd_HHmmss').format(now);
    final activeId = _currentIdCtrl.text.trim().isNotEmpty
        ? _currentIdCtrl.text.trim()
        : widget.pin.rawId;
    final safeId = activeId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '-');
    final ext = p.extension(shot.path).isNotEmpty ? p.extension(shot.path) : '.jpg';
    final fileName = '${fileTs}_$safeId$ext';

    final dir = await getApplicationDocumentsDirectory();
    final photosDir = Directory(p.join(dir.path, 'audit_photos'));
    if (!photosDir.existsSync()) {
      photosDir.createSync(recursive: true);
    }
    final savedFile = await File(shot.path).copy(p.join(photosDir.path, fileName));

    if (!mounted) return;
    setState(() {
      _photoPath = savedFile.path;
      _photoTimestamp = humanTs;
      _remotePhotoBytes = null;
    });
  }

  void _openZoomablePhotoDialog() {
    final Widget? imageWidget = _photoPath != null
        ? Image.file(File(_photoPath!), fit: BoxFit.contain)
        : (_remotePhotoBytes != null
            ? Image.memory(_remotePhotoBytes!, fit: BoxFit.contain)
            : null);
    if (imageWidget == null) return;

    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withOpacity(0.92),
      builder: (ctx) => Dialog.fullscreen(
        backgroundColor: Colors.black,
        child: Stack(
          children: [
            Center(
              child: InteractiveViewer(
                minScale: 1.0,
                maxScale: 6.0,
                child: imageWidget,
              ),
            ),
            Positioned(
              left: 12,
              right: 12,
              bottom: 24,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.78),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.white24),
                ),
                child: Text(
                  _photoOverlaySummary(),
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
            ),
            Positioned(
              top: 16,
              right: 12,
              child: SafeArea(
                child: IconButton.filled(
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black.withOpacity(0.7),
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () => Navigator.of(ctx).pop(),
                  icon: const Icon(Icons.close),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickManualPinTarget() async {
    final candidates = widget.pagePins
        .where((other) => other.id != widget.pin.id)
        .toList();

    if (candidates.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Brak innych punktów na tym rzucie PDF.')),
      );
      return;
    }

    final picked = await showDialog<LampPin>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Wskaż oprawę na rzucie PDF'),
        children: candidates.map((c) {
          final label = c.currentId.isNotEmpty ? '${c.rawId} -> ${c.currentId}' : c.rawId;
          return SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop(c),
            child: Text('$label (${c.centerX.round()}, ${c.centerY.round()})'),
          );
        }).toList(),
      ),
    );

    if (picked != null && mounted) {
      setState(() {
        _hasRelocatedCoords = true;
        _coordsCtrl.text = GoogleSyncService.formatShortCoordEntry(
          picked.pdfName,
          picked.centerX,
          picked.centerY,
        );
      });
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);

    try {
      final prefs = await SharedPreferences.getInstance();
      final lampMask = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
      final isCustomAuthor = prefs.getBool('author_custom_override') ?? false;
      final prefAuthor = prefs.getString('author_name')?.trim() ?? '';
      final googleEmail = prefs.getString('google_user_email')?.trim() ?? '';
      final author = isCustomAuthor
          ? (prefAuthor.isNotEmpty ? prefAuthor : _savedAuthor.trim())
          : (prefAuthor.isNotEmpty
              ? prefAuthor
              : (_savedAuthor.trim().isNotEmpty ? _savedAuthor.trim() : googleEmail));

      final now = DateTime.now();
      final nowStr = DateFormat('yyyy-MM-dd HH:mm').format(now);
      final effectiveTs = _photoTimestamp.trim().isNotEmpty ? _photoTimestamp.trim() : nowStr;

      final rawBase = widget.pin.rawId.trim();
      final baseId = IdUtils.extractLampIdFromText(rawBase, mask: lampMask) ?? rawBase.toUpperCase();
      final rawAct = _currentIdCtrl.text.trim();
      final actualId = (rawAct.isNotEmpty && rawAct.toLowerCase() != 'brak')
          ? (IdUtils.extractLampIdFromText(rawAct, mask: lampMask) ?? rawAct.toUpperCase())
          : '';

      final batCap = _batCapCtrl.text.trim();
      final batTech = _batTechCtrl.text.trim();
      final modSpec = _modSpecCtrl.text.trim();
      final comment = _commentCtrl.text.trim();

      if (_hasBattery) {
        await _pushRecent(prefs, _kRecentBatCapKey, batCap);
        await _pushRecent(prefs, _kRecentBatTechKey, batTech);
      }
      if (_hasModule) {
        await _pushRecent(prefs, _kRecentModSpecKey, modSpec);
      }

      double? targetX = widget.pin.centerX;
      double? targetY = widget.pin.centerY;
      final parsedCoords = GoogleSyncService.parseAllPdfCoords(_coordsCtrl.text);
      if (parsedCoords.isNotEmpty) {
        targetX = parsedCoords.last.x;
        targetY = parsedCoords.last.y;
      }

      final coordsEntry = _coordsCtrl.text.trim().isNotEmpty
          ? _coordsCtrl.text.trim()
          : GoogleSyncService.formatShortCoordEntry(widget.pin.pdfName, targetX, targetY);

      final status = LampStatus(
        baseId: baseId,
        actualId: actualId,
        hasBattery: _hasBattery,
        batteryCapacity: batCap,
        batteryTech: batTech,
        hasModule: _hasModule,
        moduleSpec: modSpec,
        isDeleted: _isDeleted,
        deletedAt: _isDeleted ? effectiveTs : '',
        comment: comment,
        author: author,
        photoDriveUrl: _existingPhotoUrl ?? '',
        isOutOfBase: _isOutOfBase,
        hasRelocatedCoords: _hasRelocatedCoords,
        coordsRaw: coordsEntry,
        pdfName: widget.pin.pdfName,
        pageIndex: widget.pin.pageIndex,
        pinX: targetX,
        pinY: targetY,
        updatedAt: effectiveTs,
      );

      await LocalDb.instance.upsertStatus(status);

      if (widget.pin.id != null && actualId.isNotEmpty) {
        await LocalDb.instance.updateSpecificPinCurrentId(widget.pin.id!, actualId);
      }

      if (_hasRelocatedCoords && widget.pin.id != null) {
        final halfW = (widget.pin.x1 - widget.pin.x0).abs() / 2.0;
        final halfH = (widget.pin.y1 - widget.pin.y0).abs() / 2.0;
        await LocalDb.instance.insertOrUpdateManualPin(
          LampPin(
            id: widget.pin.id,
            pdfName: widget.pin.pdfName,
            pageIndex: widget.pin.pageIndex,
            rawId: baseId,
            currentId: actualId,
            x0: targetX - halfW,
            y0: targetY - halfH,
            x1: targetX + halfW,
            y1: targetY + halfH,
            pageWidth: widget.pin.pageWidth,
            pageHeight: widget.pin.pageHeight,
            isManualPin: true,
          ),
        );
      }

      final queueItem = SyncQueueItem(
        baseId: baseId,
        actualId: actualId,
        hasBattery: _hasBattery,
        batteryCapacity: batCap,
        batteryTech: batTech,
        hasModule: _hasModule,
        moduleSpec: modSpec,
        isDeleted: _isDeleted,
        deletedAt: _isDeleted ? effectiveTs : '',
        comment: comment,
        author: author,
        photoLocalPath: _photoPath ?? '',
        photoFileName: _photoPath != null ? p.basename(_photoPath!) : '',
        photoTakenAt: effectiveTs,
        pdfName: widget.pin.pdfName,
        pageIndex: widget.pin.pageIndex,
        pinX: targetX,
        pinY: targetY,
        isOutOfBase: _isOutOfBase,
        hasRelocatedCoords: _hasRelocatedCoords,
        coordsEntry: coordsEntry,
        addNewExcelRow: _addNewExcelRow,
        appendCoords: _appendCoords,
        createdAt: now.toIso8601String(),
      );

      await LocalDb.instance.enqueueAction(queueItem);

      if (!mounted) return;
      Navigator.of(context).pop(
        LampActionSheetResult(
          saved: true,
          selectedActualId: actualId.isNotEmpty ? actualId : null,
          hasBattery: _hasBattery,
          batteryCapacity: batCap,
          batteryTech: batTech,
          hasModule: _hasModule,
          moduleSpec: modSpec,
          isDeleted: _isDeleted,
          comment: comment,
          photoLocalPath: _photoPath,
          isOutOfBase: _isOutOfBase,
          hasRelocatedCoords: _hasRelocatedCoords,
          coordsEntry: coordsEntry,
          addNewExcelRow: _addNewExcelRow,
          appendCoords: _appendCoords,
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _batCapCtrl.removeListener(_refreshOverlay);
    _batTechCtrl.removeListener(_refreshOverlay);
    _modSpecCtrl.removeListener(_refreshOverlay);
    _currentIdCtrl.removeListener(_refreshOverlay);
    _currentIdCtrl.dispose();
    _batCapCtrl.dispose();
    _batTechCtrl.dispose();
    _modSpecCtrl.dispose();
    _commentCtrl.dispose();
    _coordsCtrl.dispose();
    super.dispose();
  }

  String _photoOverlaySummary() {
    final activeId = _currentIdCtrl.text.trim().isNotEmpty
        ? _currentIdCtrl.text.trim()
        : widget.pin.rawId;
    final batSummary = [
      if (_batCapCtrl.text.trim().isNotEmpty) _batCapCtrl.text.trim(),
      if (_batTechCtrl.text.trim().isNotEmpty) _batTechCtrl.text.trim(),
    ].join(' ');
    final modSummary = _modSpecCtrl.text.trim();
    final specPart = [
      if (batSummary.isNotEmpty) 'Bat: $batSummary',
      if (modSummary.isNotEmpty) 'Mod: $modSummary',
    ].join(' • ');
    final timePart = _photoTimestamp.trim().isNotEmpty
        ? _photoTimestamp.trim()
        : (_savedUpdatedAt.trim().isNotEmpty ? _savedUpdatedAt.trim() : '');

    return [
      'Oprawa: $activeId',
      if (specPart.isNotEmpty) specPart,
      if (timePart.isNotEmpty) 'Czas: $timePart',
    ].join(' | ');
  }

  Widget _buildLampNumberBadge() {
    final bgColor = _isDeleted
        ? Colors.red.shade100
        : (_isOutOfBase
            ? Colors.amber.shade100
            : ((_hasBattery || _hasModule) ? Colors.teal.shade100 : Colors.indigo.shade100));
    final borderColor = _isDeleted
        ? Colors.red.shade400
        : (_isOutOfBase
            ? Colors.amber.shade600
            : ((_hasBattery || _hasModule) ? Colors.teal.shade500 : Colors.indigo.shade400));
    final textColor = _isDeleted
        ? Colors.red.shade900
        : (_isOutOfBase
            ? Colors.amber.shade900
            : ((_hasBattery || _hasModule) ? Colors.teal.shade900 : Colors.indigo.shade900));

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor, width: 1.5),
      ),
      child: Text(
        widget.pin.rawId,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.bold,
          color: textColor,
        ),
      ),
    );
  }

  Widget _buildRecentChipsRow({
    required String label,
    required List<String> items,
    required ValueChanged<String> onSelect,
  }) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(fontSize: 11, color: Colors.grey.shade700, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: items
                .map(
                  (val) => ActionChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(val, style: const TextStyle(fontSize: 12)),
                    onPressed: () => onSelect(val),
                  ),
                )
                .toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildTopThumbnail() {
    final Widget? img = _photoPath != null
        ? Image.file(
            File(_photoPath!),
            height: 150,
            width: double.infinity,
            fit: BoxFit.cover,
          )
        : (_remotePhotoBytes != null
            ? Image.memory(
                _remotePhotoBytes!,
                height: 150,
                width: double.infinity,
                fit: BoxFit.cover,
              )
            : null);

    if (img == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: GestureDetector(
        onTap: _openZoomablePhotoDialog,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Stack(
            children: [
              img,
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  color: Colors.black.withOpacity(0.78),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _photoOverlaySummary(),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Icon(Icons.zoom_in, color: Colors.white70, size: 18),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final topInset = mediaQuery.padding.top;
    final bottomInset = mediaQuery.viewInsets.bottom;
    final knownIds = _allKnownIds;

    return SafeArea(
      top: true,
      bottom: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, topInset > 0 ? 8 : 16, 16, 16 + bottomInset),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Oprawa:',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 4),
                        _buildLampNumberBadge(),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 120),
                    child: Text(
                      widget.pin.pdfName,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
                    ),
                  ),
                ],
              ),
              if (_savedAuthor.isNotEmpty || _savedUpdatedAt.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  [
                    if (_savedAuthor.isNotEmpty) 'Autor: $_savedAuthor',
                    if (_savedUpdatedAt.isNotEmpty) 'Wpis: $_savedUpdatedAt',
                  ].join(' • '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: Colors.blueGrey.shade700),
                ),
              ],
              _buildTopThumbnail(),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Autocomplete<String>(
                      initialValue: TextEditingValue(text: _currentIdCtrl.text),
                      optionsBuilder: (textEditingValue) {
                        final q = textEditingValue.text.trim().toLowerCase();
                        if (q.isEmpty) return knownIds.take(15);
                        return knownIds
                            .where((id) => id.toLowerCase().contains(q))
                            .take(15);
                      },
                      onSelected: (selection) => _currentIdCtrl.text = selection,
                      fieldViewBuilder: (ctx, ctrl, focusNode, onFieldSubmitted) {
                        ctrl.addListener(() {
                          if (_currentIdCtrl.text != ctrl.text) {
                            _currentIdCtrl.text = ctrl.text;
                          }
                        });
                        return TextField(
                          controller: ctrl,
                          focusNode: focusNode,
                          decoration: const InputDecoration(
                            labelText: 'Aktualny numer oprawy (np. po wymianie)',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: 'Skanuj kod kreskowy / QR',
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(
                              const LampActionSheetResult(triggerScan: true),
                            ),
                    icon: const Icon(Icons.qr_code_scanner),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Wymiana baterii (Ost.Wym.Bat.)'),
                value: _hasBattery,
                onChanged: (v) => setState(() => _hasBattery = v ?? false),
              ),
              if (_hasBattery) ...[
                _buildRecentChipsRow(
                  label: 'Ostatnie pojemności baterii:',
                  items: _recentBatCaps,
                  onSelect: (v) => setState(() => _batCapCtrl.text = v),
                ),
                _buildRecentChipsRow(
                  label: 'Ostatnie technologie baterii:',
                  items: _recentBatTechs,
                  onSelect: (v) => setState(() => _batTechCtrl.text = v),
                ),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: _batteryCapOptions.contains(_batCapCtrl.text) ? _batCapCtrl.text : '',
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Pojemność',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: _batteryCapOptions
                            .map((opt) => DropdownMenuItem(
                                  value: opt,
                                  child: Text(opt.isEmpty ? 'Własna...' : opt),
                                ))
                            .toList(),
                        onChanged: (val) {
                          if (val != null && val.isNotEmpty) {
                            setState(() => _batCapCtrl.text = val);
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: _batteryTechOptions.contains(_batTechCtrl.text) ? _batTechCtrl.text : '',
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Technologia',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: _batteryTechOptions
                            .map((opt) => DropdownMenuItem(
                                  value: opt,
                                  child: Text(opt.isEmpty ? 'Własna...' : opt),
                                ))
                            .toList(),
                        onChanged: (val) {
                          if (val != null && val.isNotEmpty) {
                            setState(() => _batTechCtrl.text = val);
                          }
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _batCapCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Pojemność (np. 8000mAh)',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _batTechCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Technologia (np. NiMH)',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Wymiana modułu (Ost.Wym. Mod.)'),
                value: _hasModule,
                onChanged: (v) => setState(() => _hasModule = v ?? false),
              ),
              if (_hasModule) ...[
                _buildRecentChipsRow(
                  label: 'Ostatnie moduły:',
                  items: _recentModSpecs,
                  onSelect: (v) => setState(() => _modSpecCtrl.text = v),
                ),
                DropdownButtonFormField<String>(
                  value: _moduleSpecOptions.contains(_modSpecCtrl.text) ? _modSpecCtrl.text : '',
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Wybierz moc / typ modułu',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: _moduleSpecOptions
                      .map((opt) => DropdownMenuItem(
                            value: opt,
                            child: Text(opt.isEmpty ? 'Własna...' : opt),
                          ))
                      .toList(),
                  onChanged: (val) {
                    if (val != null && val.isNotEmpty) {
                      setState(() => _modSpecCtrl.text = val);
                    }
                  },
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _modSpecCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Specyfikacja modułu (np. 3W)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Lampa usunięta / zdemontowana'),
                value: _isDeleted,
                onChanged: (v) => setState(() => _isDeleted = v ?? false),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Nowa oprawa poza bazą'),
                value: _isOutOfBase,
                onChanged: (v) => setState(() => _isOutOfBase = v ?? false),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Zaktualizuj / przenieś współrzędne PDF'),
                value: _hasRelocatedCoords,
                onChanged: (v) => setState(() => _hasRelocatedCoords = v ?? false),
              ),
              if (_hasRelocatedCoords) ...[
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _coordsCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Współrzędne PDF',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: _pickManualPinTarget,
                      child: const Text('Wskaż'),
                    ),
                  ],
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Dopisz do istniejących współrzędnych (;)'),
                  value: _appendCoords,
                  onChanged: (v) => setState(() => _appendCoords = v ?? false),
                ),
              ],
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Dodaj jako nowy wiersz w Excelu'),
                value: _addNewExcelRow,
                onChanged: (v) => setState(() => _addNewExcelRow = v ?? false),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _commentCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Uwagi',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  ElevatedButton.icon(
                    onPressed: _saving ? null : _takePhoto,
                    icon: const Icon(Icons.camera_alt),
                    label: Text(_photoPath != null ? 'Zrób nowe zdjęcie' : 'Zrób zdjęcie'),
                  ),
                  const SizedBox(width: 12),
                  if (_photoPath != null)
                    Expanded(
                      child: Text(
                        'Nowe zdjęcie: $_photoTimestamp',
                        style: const TextStyle(fontSize: 12, color: Colors.green),
                      ),
                    )
                  else if (_existingPhotoUrl != null)
                    Expanded(
                      child: Text(
                        _loadingRemotePhoto ? 'Ładowanie zdjęcia...' : 'Zdjęcie na Dysku zapisane',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.save),
                label: Text(_saving ? 'Zapisywanie...' : 'ZAPISZ DO KOLEJKI / SYNC'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
