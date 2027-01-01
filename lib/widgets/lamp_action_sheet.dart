import '../screens/statistics_screen.dart';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/lamp_record.dart';
import '../services/google_sync_service.dart';
import '../services/awex_model_catalog.dart';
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
  final String? modulePhotoLocalPath;
  final bool isOutOfBase;
  final bool hasRelocatedCoords;
  final String coordsEntry;
  final bool addNewExcelRow;
  final bool appendCoords;
  final bool clearBatteryCols;
  final bool clearModuleCols;
  final bool clearDeletedCol;
  final bool requestRelocateOnMap;
  final List<LampPin> startDuplicateVerificationPins;
  final String? duplicateNewActualId;
  final List<LampPin> showConflictingPinsOnMap;
  final String? conflictQueryId;
  final LampPin? navigateToDuplicatePin;
  final bool backToMapWithDuplicates;
  final bool linkTwinOnMap;
  final String? twinTargetIdl;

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
    this.modulePhotoLocalPath,
    this.isOutOfBase = false,
    this.hasRelocatedCoords = false,
    this.coordsEntry = '',
    this.addNewExcelRow = false,
    this.appendCoords = false,
    this.clearBatteryCols = false,
    this.clearModuleCols = false,
    this.clearDeletedCol = false,
    this.requestRelocateOnMap = false,
    this.startDuplicateVerificationPins = const [],
    this.duplicateNewActualId,
    this.showConflictingPinsOnMap = const [],
    this.conflictQueryId,
    this.navigateToDuplicatePin,
    this.backToMapWithDuplicates = false,
    this.linkTwinOnMap = false,
    this.twinTargetIdl,
  });
}

enum _DuplicateDecision { cancel, showBothOnMap, saveAnyway }

class LampActionSheet extends StatefulWidget {
  final LampPin pin;
  final LampStatus? existingStatus;
  final String? prefilledScannedId;
  final String? prefilledCoords;
  final String? initialComment;
  final bool? initialDeleted;
  final List<LampPin> pagePins;
  final Map<String, LampStatus> allStatuses;
  final bool forceSaveCoords;
  final bool appendCoordsMode;
  final bool addNewExcelRowMode;
  final bool? initialAddAsNewRecord;
  final List<LampPin> duplicateGroupPins;

  final VoidCallback? onDuplicateDecision;

  const LampActionSheet({
    super.key,
    this.onDuplicateDecision,
    required this.pin,
    this.existingStatus,
    this.prefilledScannedId,
    this.prefilledCoords,
    this.initialComment,
    this.initialDeleted,
    this.pagePins = const [],
    this.allStatuses = const {},
    this.forceSaveCoords = false,
    this.appendCoordsMode = false,
    this.addNewExcelRowMode = false,
    this.initialAddAsNewRecord,
    this.duplicateGroupPins = const [],
  });

  @override
  State<LampActionSheet> createState() => _LampActionSheetState();
}

class _LampActionSheetState extends State<LampActionSheet> {
  String? _savedIdl;
  late bool _addAsNewRecord;
  final _picker = ImagePicker();

  static const String _kRecentBatCapKey = 'recent_battery_caps';
  static const String _kRecentBatTechKey = 'recent_battery_techs';
  static const String _kRecentModSpecKey = 'recent_module_specs';
  static const String _kRecentModelKey = 'recent_lamp_models';

  late TextEditingController _currentIdCtrl;
  late TextEditingController _modelCtrl;
  late TextEditingController _batCapCtrl;
  late TextEditingController _batTechCtrl;
  late TextEditingController _modSpecCtrl;
  late TextEditingController _commentCtrl;
  late TextEditingController _coordsCtrl;

  late bool _hasBattery;
  late bool _hasModule;
  late bool _isDeleted;
  bool _clearBatteryCols = false;
  bool _clearModuleCols = false;
  bool _clearDeletedCol = false;
  late bool _isOutOfBase;
  late bool _hasRelocatedCoords;
  late bool _appendCoords;

  List<String> _recentBatCaps = const [];
  List<String> _recentBatTechs = const [];
  List<String> _recentModSpecs = const [];
  List<String> _recentModels = const ['q1', 'q2', 'q5'];
  String _mapSuggestedModel = '';

  String? _photoPath;
  String? _existingPhotoUrl;
  String _photoTimestamp = '';
  int _photoQuarterTurns = 0;
  Uint8List? _remotePhotoBytes;
  bool _loadingRemotePhoto = false;

  String? _modulePhotoPath;
  String? _existingModulePhotoUrl;
  String _modulePhotoTimestamp = '';
  int _modulePhotoQuarterTurns = 0;
  Uint8List? _remoteModulePhotoBytes;
  bool _loadingRemoteModulePhoto = false;
  String _savedAuthor = '';
  String _savedUpdatedAt = '';
  bool _saving = false;
  bool _syncingFromDb = false;
  bool _hasDirtyEdits = false;
  late bool _isSavedInDb;
  bool _isModelUnverified = false;
  String _estimatedModelBattery = '';

  static const List<String> _defaultBatCaps = [
    '1500mAh',
    '1600mAh',
    '2500mAh',
    '3000mAh',
    '8000mAh',
  ];

  static const List<String> _defaultBatTechs = [
    'NiMH',
    'LiFePO4',
    'Li-Ion',
    'Pb',
  ];

  static const List<String> _defaultModSpecs = [
    '1,2W',
    '3W',
    '3,2W',
    '3x1W',
    '6W',
  ];

  List<String> get _allKnownIds {
    final set = <String>{};
    for (final pin in widget.pagePins) {
      if (pin.rawId.trim().isNotEmpty) set.add(pin.rawId.trim());
      if (pin.currentId.trim().isNotEmpty) set.add(pin.currentId.trim());
    }
    for (final st in widget.allStatuses.values) {
      if (st.baseId.trim().isNotEmpty) set.add(st.baseId.trim());
      if (st.actualId.trim().isNotEmpty && st.actualId.trim().toLowerCase() != 'brak') {
        set.add(st.actualId.trim());
      }
    }
    return set.toList()..sort();
  }

  String _normalizeBatteryCapOption(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return '';
    if (RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(s) && !s.contains('(')) return '';
    if (RegExp(r'^[0-9A-Fa-f]{2}-[0-9A-Fa-f]{2}-').hasMatch(s)) return '';

    final parenMatch = RegExp(r'\(([^)]+)\)').firstMatch(s);
    final candidate = parenMatch != null ? parenMatch.group(1)!.trim() : s;

    // Obsługa formatów typu: 8000, 8000p, 8000pmAh, 8000 p mAh, 8Ah -> <liczba>mAh lub <liczba>p mAh
    final numSuffixMatch = RegExp(
      r'^(\d{3,5})(?:\s*([pP]))?(?:\s*(?:m\s*ah|mah|ah))?$',
      caseSensitive: false,
    ).firstMatch(candidate);
    if (numSuffixMatch != null) {
      final numPart = numSuffixMatch.group(1)!;
      final pPart = (numSuffixMatch.group(2) ?? '').toLowerCase();
      final val = int.tryParse(numPart);
      if (val != null && val >= 500 && val <= 20000) {
        return pPart == 'p' ? '${val}p mAh' : '${val}mAh';
      }
    }

    final parsedNum = double.tryParse(candidate.replaceAll(',', '.'));
    if (parsedNum != null && (parsedNum > 20000 || parsedNum < 500 || (candidate.contains('.') && parsedNum > 1000))) {
      return '';
    }

    final ahMatch = RegExp(r'^(\d+(?:[.,]\d+)?)\s*ah$', caseSensitive: false).firstMatch(candidate);
    if (ahMatch != null) {
      final v = double.tryParse(ahMatch.group(1)!.replaceAll(',', '.'));
      if (v != null && v > 0) {
        final mah = (v * 1000).round();
        if (mah >= 500 && mah <= 20000) return '${mah}mAh';
      }
      return '';
    }

    final mahMatch = RegExp(r'(\d{3,5})\s*([pP])?\s*m\s*ah', caseSensitive: false).firstMatch(candidate);
    if (mahMatch != null) {
      final val = int.tryParse(mahMatch.group(1)!);
      final pPart = (mahMatch.group(2) ?? '').toLowerCase();
      if (val != null && val >= 500 && val <= 20000) {
        return pPart == 'p' ? '${val}p mAh' : '${val}mAh';
      }
    }

    return candidate;
  }

  String _inferBatteryCapacityFromModelOrHistory(String rawModel, LampStatus? st) {
    final parsed = AwexModelCatalog.parseModelEntry(rawModel);
    if (parsed.batteryCapacity.trim().isNotEmpty) {
      return AwexModelCatalog.normalizeBatteryToMah(parsed.batteryCapacity);
    }
    final code = parsed.code.isNotEmpty ? parsed.code : (AwexModelCatalog.extractPlanModelCode(rawModel) ?? '');
    if (code.isNotEmpty) {
      final base = AwexModelCatalog.baseCodeFromPlanCode(code);
      final Map<String, int> freq = {};
      for (final item in widget.allStatuses.values) {
        final itemParsed = AwexModelCatalog.parseModelEntry(item.lampModel);
        final itemCode = itemParsed.code.isNotEmpty
            ? itemParsed.code
            : (AwexModelCatalog.extractPlanModelCode(item.lampModel) ?? '');
        if (itemCode.isNotEmpty && AwexModelCatalog.baseCodeFromPlanCode(itemCode) == base) {
          final normCap = _normalizeBatteryCapOption(item.batteryCapacity);
          if (normCap.isNotEmpty) {
            freq[normCap] = (freq[normCap] ?? 0) + 1;
          }
        }
      }
      if (freq.isNotEmpty) {
        String bestCap = '';
        int bestCnt = -1;
        freq.forEach((cap, cnt) {
          if (cnt > bestCnt) {
            bestCnt = cnt;
            bestCap = cap;
          }
        });
        if (bestCap.isNotEmpty) return bestCap;
      }
      final defCap = AwexModelCatalog.defaultBatteryForCode(code);
      if (defCap.isNotEmpty) return AwexModelCatalog.normalizeBatteryToMah(defCap);
    }
    if (st != null && st.batteryCapacity.trim().isNotEmpty) {
      return _normalizeBatteryCapOption(st.batteryCapacity);
    }
    return '';
  }

  String _normalizeModuleSpecOption(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return '';
    final parenMatch = RegExp(r'\(([^)]+)\)').firstMatch(s);
    final candidate = (parenMatch != null ? parenMatch.group(1)! : s).trim();

    // Format wielooprawowy np. 3x1W / 3 x 1w -> 3x1W
    final multiMatch = RegExp(r'^(\d+)\s*[xX*]\s*(\d+(?:[.,]\d+)?)\s*[wW]$').firstMatch(candidate);
    if (multiMatch != null) {
      final count = multiMatch.group(1)!;
      final unitPower = multiMatch.group(2)!.replaceAll('.', ',');
      return '${count}x${unitPower}W';
    }

    // Pojedyncza moc w W (np. 6W, 3.2W, 3,2w, 1.2W) -> ujednolicenie do przecinka i wielkiego W
    final wattMatch = RegExp(r'^(\d+(?:[.,]\d+)?)\s*[wW]$').firstMatch(candidate);
    if (wattMatch != null) {
      final numPart = wattMatch.group(1)!.replaceAll('.', ',');
      return '${numPart}W';
    }

    final lower = candidate.toLowerCase();
    if (lower == 'led') return 'LED';
    // Odrzucanie dat (np. XII 2025, X 2026, iix 2025, 2025-12, 12/2025) z kafelków modułów
    if (RegExp(r'^(?:[ivx]{1,4}|iix|iiix|viiii)\s*\d{4}$', caseSensitive: false).hasMatch(candidate)) {
      return '';
    }
    if (RegExp(r'^\d{1,2}[./-]\d{4}$|^\d{4}[./-]\d{1,2}$').hasMatch(candidate)) {
      return '';
    }
    if (!RegExp(r'(?:w|led)', caseSensitive: false).hasMatch(candidate)) {
      return '';
    }
    return candidate;
  }

  List<String> _extractModelModuleCandidates(String rawModel, LampStatus? st) {
    final out = <String>[];
    final sources = <String>[
      rawModel,
      st?.lampModel ?? '',
      if (rawModel.trim().isNotEmpty) AwexModelCatalog.codeToFullName[rawModel.trim().toUpperCase()] ?? '',
      if ((st?.baseId ?? '').trim().isNotEmpty) AwexModelCatalog.codeToFullName[st!.baseId.trim().toUpperCase()] ?? '',
    ];
    final multiRe = RegExp(r'\b(\d+\s*[xX*]\s*\d+(?:[.,]\d+)?\s*W)\b');
    final singleRe = RegExp(r'\b(\d+(?:[.,]\d+)?\s*W)\b');
    for (final src in sources) {
      if (src.trim().isEmpty) continue;
      for (final m in multiRe.allMatches(src)) {
        final norm = _normalizeModuleSpecOption(m.group(1));
        if (norm.isNotEmpty && !out.contains(norm)) out.add(norm);
      }
      for (final m in singleRe.allMatches(src)) {
        final norm = _normalizeModuleSpecOption(m.group(1));
        if (norm.isNotEmpty && !out.contains(norm)) out.add(norm);
      }
    }
    return out;
  }

  @override
  void initState() {
    super.initState();
    final st = widget.existingStatus;
    _addAsNewRecord = widget.initialAddAsNewRecord ?? false;

    final initialId = (widget.prefilledScannedId ?? '').trim().isNotEmpty
        ? widget.prefilledScannedId!.trim()
        : ((st?.actualId.trim().isNotEmpty == true && st!.actualId.trim().toLowerCase() != 'brak')
            ? st.actualId.trim()
            : widget.pin.rawId.trim());
    _currentIdCtrl = TextEditingController(text: initialId);

    final initialModel = (st?.lampModel.trim().isNotEmpty == true)
        ? st!.lampModel.trim()
        : widget.pin.detectedModel.trim();
    _modelCtrl = TextEditingController(text: initialModel);
    // Model wymaga potwierdzenia, dopóki w bazie ma '?' albo nie jest jeszcze zapisany.
    _isModelUnverified = (st?.lampModel.trim().isNotEmpty == true)
        ? AwexModelCatalog.parseModelEntry(st!.lampModel).isUnverified
        : true;

    _batCapCtrl = TextEditingController(text: st?.batteryCapacity ?? '');
    _batTechCtrl = TextEditingController(text: st?.batteryTech ?? '');
    _modSpecCtrl = TextEditingController(text: st?.moduleSpec ?? '');
    _commentCtrl = TextEditingController(text: widget.initialComment ?? (st?.comment ?? ''));

    final initialCoords = (widget.prefilledCoords ?? '').trim().isNotEmpty
        ? widget.prefilledCoords!.trim()
        : (st?.coordsRaw ?? '');
    _coordsCtrl = TextEditingController(text: initialCoords);

    _hasBattery = st?.hasBattery ?? false;
    _hasModule = st?.hasModule ?? false;
    _isDeleted = widget.initialDeleted ?? (st?.isDeleted ?? false);
    _isOutOfBase = st?.isOutOfBase ?? false;
    _hasRelocatedCoords = false;
    _appendCoords = widget.appendCoordsMode;
    _isSavedInDb = st != null;
    // Wskazane na planie miejsce ma trafić do bazy przy zapisie.
    if ((widget.prefilledCoords ?? '').trim().isNotEmpty ||
        (widget.forceSaveCoords && widget.pin.isManualPin && st == null)) {
      _hasRelocatedCoords = true;
    }
    if (widget.pin.idl.startsWith('TMP-')) {
      _addAsNewRecord = true;
      _isOutOfBase = true;
      _hasRelocatedCoords = true;
    }

    _existingPhotoUrl = st?.photoDriveUrl;
    _existingModulePhotoUrl = st?.modulePhotoDriveUrl;

    _currentIdCtrl.addListener(_onTextChanged);
    _modelCtrl.addListener(_onTextChanged);
    _batCapCtrl.addListener(_onTextChanged);
    _batTechCtrl.addListener(_onTextChanged);
    _modSpecCtrl.addListener(_onTextChanged);
    _commentCtrl.addListener(_onTextChanged);
    _coordsCtrl.addListener(_onTextChanged);

    final statusCaps = <String>[
      for (final item in widget.allStatuses.values)
        if (item.batteryCapacity.trim().isNotEmpty) item.batteryCapacity.trim(),
    ];
    final statusTechs = <String>[
      for (final item in widget.allStatuses.values)
        if (item.batteryTech.trim().isNotEmpty) item.batteryTech.trim(),
    ];
    final statusMods = <String>[
      for (final item in widget.allStatuses.values)
        if (item.moduleSpec.trim().isNotEmpty) item.moduleSpec.trim(),
    ];

    _recentBatCaps = _mergeUniqueOptions(const [], statusCaps, _defaultBatCaps, _normalizeBatteryCapOption);
    _recentBatTechs = _mergeUniqueOptions(const [], statusTechs, _defaultBatTechs, _normalizeBatteryTechOption);
    final modelModCandidates = _extractModelModuleCandidates(_modelCtrl.text, st);
    _recentModSpecs = _mergeUniqueOptions(modelModCandidates, statusMods, _defaultModSpecs, _normalizeModuleSpecOption);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _loadPrefsAndHistory(statusCaps, statusTechs, statusMods);
        _loadSavedPhotos();
      }
    });
  }

  Future<void> _loadPrefsAndHistory(
    List<String> statusCaps,
    List<String> statusTechs,
    List<String> statusMods,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final prefAuthor = prefs.getString('author_name')?.trim() ?? '';
    final caps = prefs.getStringList(_kRecentBatCapKey) ?? const [];
    final techs = prefs.getStringList(_kRecentBatTechKey) ?? const [];
    final mods = prefs.getStringList(_kRecentModSpecKey) ?? const [];
    final savedModels = prefs.getStringList(_kRecentModelKey) ?? const [];

    final collectedModels = <String>[
      if (widget.pin.detectedModel.trim().isNotEmpty)
        AwexModelCatalog.toPrefixedDisplay(widget.pin.detectedModel.trim()),
      ...widget.pagePins
          .map((p) => p.detectedModel.trim())
          .where((m) => m.isNotEmpty)
          .map(AwexModelCatalog.toPrefixedDisplay),
      ...widget.allStatuses.values
          .map((s) => s.lampModel.trim())
          .where((m) => m.isNotEmpty)
          .map(AwexModelCatalog.toPrefixedDisplay),
    ];

    String suggested = _mapSuggestedModel.trim();
    if (suggested.isEmpty && _isModelUnverified && (widget.existingStatus?.lampModel.trim().isNotEmpty ?? false)) {
      suggested = widget.existingStatus!.lampModel.trim();
    }
    if (suggested.isEmpty) {
      suggested = widget.pin.detectedModel.trim();
    }
    if (suggested.isEmpty) {
      double bestD = double.infinity;
      for (final p in widget.pagePins) {
        final m = p.detectedModel.trim();
        if (m.isEmpty) continue;
        final dx = p.centerX - widget.pin.centerX;
        final dy = p.centerY - widget.pin.centerY;
        final dist = (dx * dx + dy * dy);
        if (dist < bestD) {
          bestD = dist;
          suggested = m;
        }
      }
      if (suggested.isNotEmpty && _modelCtrl.text.trim().isEmpty) {
        _isModelUnverified = true;
        _estimatedModelBattery = AwexModelCatalog.defaultBatteryForCode(suggested);
      }
    }
    final resolvedSuggested = suggested.isNotEmpty
        ? AwexModelCatalog.toPrefixedDisplay(suggested)
        : '';

    final allOptions = <String>[
      if (resolvedSuggested.isNotEmpty) resolvedSuggested,
      ...AwexModelCatalog.allPrefixedModelOptions,
      ...savedModels,
      ...collectedModels,
    ];
    final seenLower = <String>{};
    final uniqueModels = <String>[];
    for (final item in allOptions) {
      final norm = _normalizeLampModelOption(item);
      if (norm.isEmpty) continue;
      final k = norm.toLowerCase();
      if (seenLower.add(k)) {
        uniqueModels.add(norm);
      }
    }

    if (!mounted) return;
    setState(() {
      if (prefAuthor.isNotEmpty) {
        _savedAuthor = prefAuthor;
      }
      _mapSuggestedModel = resolvedSuggested;
      _recentBatCaps = _mergeUniqueOptions(
        caps,
        statusCaps,
        statusCaps.isEmpty && caps.isEmpty ? _defaultBatCaps : const <String>[],
        _normalizeBatteryCapOption,
      );
      _recentBatTechs = _mergeUniqueOptions(techs, statusTechs, _defaultBatTechs, _normalizeBatteryTechOption);
      final modelModCandidates = _extractModelModuleCandidates(_modelCtrl.text, widget.existingStatus);
      _recentModSpecs = _mergeUniqueOptions(
        [...modelModCandidates, ...mods],
        statusMods,
        _defaultModSpecs,
        _normalizeModuleSpecOption,
      );
      _recentModels = uniqueModels;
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

  Future<void> _tryLoadRemotePhoto(String url, {required bool isModule}) async {
    setState(() {
      if (isModule) {
        _loadingRemoteModulePhoto = true;
      } else {
        _loadingRemotePhoto = true;
      }
    });
    final bytes = await GoogleSyncService.instance.downloadPhotoBytesByUrlOrName(url);
    if (!mounted) return;
    setState(() {
      if (isModule) {
        _remoteModulePhotoBytes = bytes;
        _loadingRemoteModulePhoto = false;
      } else {
        _remotePhotoBytes = bytes;
        _loadingRemotePhoto = false;
      }
    });
  }

  Future<void> _loadSavedPhotos() async {
    final st = widget.existingStatus;
    if (st == null || widget.initialAddAsNewRecord == true) return;
    for (final isModule in [false, true]) {
      final local = (isModule ? st.modulePhotoLocalPath : st.photoLocalPath).trim();
      final url = (isModule ? st.modulePhotoDriveUrl : st.photoDriveUrl).trim();
      try {
        if (local.isNotEmpty && File(local).existsSync()) {
          final bytes = await File(local).readAsBytes();
          if (!mounted) return;
          setState(() {
            if (isModule) {
              _remoteModulePhotoBytes = bytes;
            } else {
              _remotePhotoBytes = bytes;
            }
          });
          continue;
        }
        if (url.isNotEmpty) {
          await _tryLoadRemotePhoto(url, isModule: isModule);
          if (!mounted) return;
        }
      } catch (e) {
        debugPrint('Nie udało się wczytać zdjęcia: $e');
        if (!mounted) return;
        setState(() {
          _loadingRemotePhoto = false;
          _loadingRemoteModulePhoto = false;
        });
      }
    }
  }

  Future<void> _takePhoto({bool isModule = false}) async {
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
    final suffix = isModule ? '_MOD' : '';
    final fileName = '${fileTs}_$safeId$suffix$ext';

    final dir = await getApplicationDocumentsDirectory();
    final photosDir = Directory(p.join(dir.path, 'audit_photos'));
    if (!photosDir.existsSync()) {
      photosDir.createSync(recursive: true);
    }
    final savedFile = await File(shot.path).copy(p.join(photosDir.path, fileName));

    if (!mounted) return;
    setState(() {
      if (isModule) {
        _modulePhotoPath = savedFile.path;
        _modulePhotoTimestamp = humanTs;
        _modulePhotoQuarterTurns = 0;
        _remoteModulePhotoBytes = null;
      } else {
        _photoPath = savedFile.path;
        _photoTimestamp = humanTs;
        _photoQuarterTurns = 0;
        _remotePhotoBytes = null;
      }
      _hasDirtyEdits = true;
    });
  }

  void _rotatePhoto90({bool isModule = false}) {
    if (isModule) {
      if (_modulePhotoPath == null && _remoteModulePhotoBytes == null) return;
      setState(() {
        _modulePhotoQuarterTurns = (_modulePhotoQuarterTurns + 1) % 4;
        _hasDirtyEdits = true;
      });
    } else {
      if (_photoPath == null && _remotePhotoBytes == null) return;
      setState(() {
        _photoQuarterTurns = (_photoQuarterTurns + 1) % 4;
        _hasDirtyEdits = true;
      });
    }
  }

  Future<String?> _persistRotatedPhotoIfNeeded(
    String activeId,
    DateTime now, {
    required bool isModule,
  }) async {
    final String? currentPath = isModule ? _modulePhotoPath : _photoPath;
    final Uint8List? remoteBytes = isModule ? _remoteModulePhotoBytes : _remotePhotoBytes;
    final int rawTurns = isModule ? _modulePhotoQuarterTurns : _photoQuarterTurns;
    final turns = rawTurns % 4;
    if (turns == 0) return currentPath;

    final bool hasExistingLocalFile = currentPath != null && File(currentPath).existsSync();
    Uint8List? sourceBytes;
    if (hasExistingLocalFile) {
      sourceBytes = await File(currentPath).readAsBytes();
    } else if (remoteBytes != null) {
      sourceBytes = remoteBytes;
    }
    if (sourceBytes == null) return currentPath;

    final codec = await ui.instantiateImageCodec(sourceBytes);
    final frame = await codec.getNextFrame();
    final srcImage = frame.image;

    final bool swapDims = turns.isOdd;
    final int outW = swapDims ? srcImage.height : srcImage.width;
    final int outH = swapDims ? srcImage.width : srcImage.height;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.translate(outW / 2.0, outH / 2.0);
    canvas.rotate(turns * (math.pi / 2.0));
    canvas.drawImage(
      srcImage,
      Offset(-srcImage.width / 2.0, -srcImage.height / 2.0),
      Paint()..filterQuality = FilterQuality.high,
    );

    final picture = recorder.endRecording();
    final rotatedImage = await picture.toImage(outW, outH);
    final byteData = await rotatedImage.toByteData(format: ui.ImageByteFormat.png);
    srcImage.dispose();
    rotatedImage.dispose();
    if (byteData == null) return currentPath;

    final String targetPath;
    if (hasExistingLocalFile) {
      targetPath = currentPath;
    } else {
      final dir = await getApplicationDocumentsDirectory();
      final photosDir = Directory(p.join(dir.path, 'audit_photos'));
      if (!photosDir.existsSync()) {
        photosDir.createSync(recursive: true);
      }
      final fileTs = DateFormat('yyyy-MM-dd_HHmmss').format(now);
      final safeId = activeId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '-');
      final suffix = isModule ? '_MOD' : '';
      targetPath = p.join(photosDir.path, '${fileTs}_$safeId$suffix.png');
    }

    await File(targetPath).writeAsBytes(byteData.buffer.asUint8List(), flush: true);
    return targetPath;
  }

  void _openZoomablePhotoDialog({bool isModule = false}) {
    final String? path = isModule ? _modulePhotoPath : _photoPath;
    final Uint8List? bytes = isModule ? _remoteModulePhotoBytes : _remotePhotoBytes;
    final Widget? rawImage = path != null
        ? Image.file(File(path), fit: BoxFit.contain)
        : (bytes != null ? Image.memory(bytes, fit: BoxFit.contain) : null);
    if (rawImage == null) return;

    int modalTurns = isModule ? _modulePhotoQuarterTurns : _photoQuarterTurns;

    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withOpacity(0.92),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Dialog.fullscreen(
          backgroundColor: Colors.black,
          child: Stack(
            children: [
              Center(
                child: InteractiveViewer(
                  minScale: 1.0,
                  maxScale: 6.0,
                  child: RotatedBox(
                    quarterTurns: modalTurns,
                    child: rawImage,
                  ),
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
                    _photoOverlaySummary(isModule: isModule),
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
              ),
              Positioned(
                top: 16,
                right: 12,
                child: SafeArea(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton.filled(
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black.withOpacity(0.7),
                          foregroundColor: Colors.white,
                        ),
                        tooltip: 'Obróć o 90°',
                        onPressed: () {
                          setModalState(() => modalTurns = (modalTurns + 1) % 4);
                          setState(() {
                            if (isModule) {
                              _modulePhotoQuarterTurns = (_modulePhotoQuarterTurns + 1) % 4;
                            } else {
                              _photoQuarterTurns = (_photoQuarterTurns + 1) % 4;
                            }
                            _hasDirtyEdits = true;
                          });
                        },
                        icon: const Icon(Icons.rotate_right),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black.withOpacity(0.7),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () => Navigator.of(ctx).pop(),
                        icon: const Icon(Icons.close),
                      ),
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

  // ignore: unused_element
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
        _hasDirtyEdits = true;
      });
    }
  }

  List<LampPin> _findConflictingPins(String candidateId, String currentBaseId) {
    final normCandidate = IdUtils.normalizeRaw(candidateId);
    final normCurrentBase = IdUtils.normalizeRaw(currentBaseId);
    if (normCandidate.isEmpty || normCandidate == normCurrentBase) return const [];

    final List<LampPin> matches = [];
    for (final pin in widget.pagePins) {
      final samePin = pin.id != null && widget.pin.id != null && pin.id == widget.pin.id;
      if (samePin) continue;
      final normRaw = IdUtils.normalizeRaw(pin.rawId);
      final normCur = IdUtils.normalizeRaw(pin.currentId);
      if (normRaw == normCandidate || (normCur.isNotEmpty && normCur == normCandidate)) {
        matches.add(pin);
      }
    }
    return matches;
  }

  bool _isDuplicateInOtherStatuses(String candidateId, String currentBaseId) {
    final normCandidate = IdUtils.normalizeRaw(candidateId);
    final normCurrentBase = IdUtils.normalizeRaw(currentBaseId);
    if (normCandidate.isEmpty || normCandidate == normCurrentBase) return false;

    for (final st in widget.allStatuses.values) {
      final normBase = IdUtils.normalizeRaw(st.baseId);
      final normAct = IdUtils.normalizeRaw(st.actualId);
      if (normBase == normCurrentBase) continue;
      if (normBase == normCandidate || (normAct.isNotEmpty && normAct == normCandidate)) {
        return true;
      }
    }
    return false;
  }

  Future<_DuplicateDecision> _askDuplicateAction(
    String idToCheck,
    List<LampPin> conflictingPins,
  ) async {
    final res = await showDialog<_DuplicateDecision>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Numer należy już do innej oprawy'),
        content: Text(
          conflictingPins.isNotEmpty
              ? 'Numer "$idToCheck" występuje już na planie (${conflictingPins.length}x). '
                  'Możesz najpierw pokazać obie oprawy na planie, anulować albo zapisać mimo to.'
              : 'Numer "$idToCheck" występuje już w bazie/innym rzucie. '
                  'Możesz anulować albo zapisać mimo to.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(_DuplicateDecision.cancel),
            child: const Text('Anuluj'),
          ),
          if (conflictingPins.isNotEmpty)
            OutlinedButton.icon(
              icon: const Icon(Icons.visibility, size: 18),
              label: const Text('Pokaż oba na planie'),
              onPressed: () => Navigator.of(ctx).pop(_DuplicateDecision.showBothOnMap),
            ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(_DuplicateDecision.saveAnyway),
            child: const Text('Zapisz mimo to'),
          ),
        ],
      ),
    );
    return res ?? _DuplicateDecision.cancel;
  }

  Future<bool> _confirmUncheckDialog({
    required String title,
    required String message,
  }) async {
    final res = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Nie'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Tak, wyczyść'),
          ),
        ],
      ),
    );
    return res == true;
  }

  bool _hasNonAuditComment(String raw) {
    final cleaned = raw
        .split('|')
        .map((p) => p.trim())
        .where((p) {
          if (p.isEmpty) return false;
          final low = p.toLowerCase();
          if (low.startsWith('[korekta:')) return false;
          if (low.startsWith('korekta:')) return false;
          if (low.startsWith('__clear_')) return false;
          if (low.startsWith('nowe miejsce po przeniesieniu')) return false;
          return true;
        })
        .join(' ')
        .trim();
    return cleaned.isNotEmpty;
  }

  void _appendAuditNote(String note) {
    final cur = _commentCtrl.text.trim();
    if (cur.contains(note)) return;
    _commentCtrl.text = cur.isEmpty ? note : '$cur | $note';
  }

  Future<void> _save() async {
    if (_saving) return;

    final prefs = await SharedPreferences.getInstance();
    final lampMask = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
    final rawBase = widget.pin.rawId.trim();
    final baseId = IdUtils.extractLampIdFromText(rawBase, mask: lampMask) ?? rawBase.toUpperCase();
    final rawAct = _currentIdCtrl.text.trim();
    final actualId = (rawAct.isNotEmpty && rawAct.toLowerCase() != 'brak')
        ? (IdUtils.extractLampIdFromText(rawAct, mask: lampMask) ?? rawAct.toUpperCase())
        : '';

    final bool isExplicitNewRow = _isOutOfBase || widget.addNewExcelRowMode;
    final idToCheck = actualId.isNotEmpty ? actualId : (_isOutOfBase ? baseId : '');
    if (idToCheck.isNotEmpty && !isExplicitNewRow) {
      final conflictingPins = _findConflictingPins(idToCheck, baseId);
      final hasOtherStatusDup = _isDuplicateInOtherStatuses(idToCheck, baseId);
      if (conflictingPins.isNotEmpty || hasOtherStatusDup) {
        final decision = await _askDuplicateAction(idToCheck, conflictingPins);
        if (!mounted) return;
        if (decision == _DuplicateDecision.cancel) {
          return;
        }
        if (decision == _DuplicateDecision.showBothOnMap) {
          Navigator.of(context).pop(
            LampActionSheetResult(
              showConflictingPinsOnMap: [widget.pin, ...conflictingPins],
              conflictQueryId: idToCheck,
            ),
          );
          return;
        }
      }
    }

    if (!_isDeleted) {
      final currentModelTxt = _modelCtrl.text.trim().isNotEmpty
          ? _modelCtrl.text.trim()
          : _mapSuggestedModel.trim();
      if (_isModelUnverified || currentModelTxt.isEmpty) {
        if (!mounted) return;
        final confirmModel = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Potwierdź model oprawy'),
            content: Text(
              currentModelTxt.isNotEmpty
                  ? 'Nie potwierdzono jeszcze rodzaju oprawy:\n\n$currentModelTxt\n\nCzy potwierdzasz ten model?'
                  : 'Nie wybrano rodzaju oprawy. Wróć do karty i wybierz model z listy.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Wróć do karty'),
              ),
              if (currentModelTxt.isNotEmpty)
                FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: const Text('Potwierdź model'),
                ),
            ],
          ),
        );
        if (confirmModel != true || !mounted) return;
        setState(() {
          _modelCtrl.text = currentModelTxt;
          _isModelUnverified = false;
          _applyTypicalBatteryForConfirmedModel(currentModelTxt);
        });
      }

      if (_hasBattery) {
        final chosenCap = AwexModelCatalog.normalizeBatteryToMah(_batCapCtrl.text);
        final confirmedBase = StatisticsScreen.normalizeLegendBaseCode(_modelCtrl.text);
        final hasExceptionNote = _commentCtrl.text.toLowerCase().contains('wyjątek rodzaju baterii');
        if (chosenCap.isNotEmpty && confirmedBase.isNotEmpty && !hasExceptionNote) {
          final analysis = StatisticsScreen.analyzeModelBatteryConsistency(widget.allStatuses.values);
          final expectedCap = analysis.dominantCapByModel[confirmedBase] ?? '';
          if (expectedCap.isNotEmpty && expectedCap != chosenCap) {
            if (!mounted) return;
            final acceptException = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: Colors.red.shade700),
                    const SizedBox(width: 8),
                    const Expanded(child: Text('Niewłaściwa bateria')),
                  ],
                ),
                content: Text(
                  'Dla oprawy $confirmedBase typowa bateria w bazie to $expectedCap, a wybrano $chosenCap.\n\nCo chcesz zrobić?',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(false),
                    child: const Text('Wróć i popraw baterię'),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: Colors.deepOrange.shade700),
                    onPressed: () => Navigator.of(ctx).pop(true),
                    child: const Text('Zaakceptuj wyjątek baterii'),
                  ),
                ],
              ),
            );
            if (acceptException != true || !mounted) return;
            final curCom = _commentCtrl.text.trim();
            _commentCtrl.text = curCom.isEmpty
                ? 'wyjątek rodzaju baterii'
                : '$curCom; wyjątek rodzaju baterii';
          }
        }
      }
    }

    if (!_isDeleted) {
      final currentModelTxt = _modelCtrl.text.trim().isNotEmpty
          ? _modelCtrl.text.trim()
          : _mapSuggestedModel.trim();
      if (_isModelUnverified || currentModelTxt.isEmpty) {
        if (!mounted) return;
        final confirmModel = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Potwierdź model oprawy'),
            content: Text(
              currentModelTxt.isNotEmpty
                  ? 'Nie potwierdzono jeszcze rodzaju oprawy:\n\n$currentModelTxt\n\nCzy potwierdzasz ten model?'
                  : 'Nie wybrano rodzaju oprawy. Wróć do karty i wybierz model z listy.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Wróć do karty'),
              ),
              if (currentModelTxt.isNotEmpty)
                FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: const Text('Potwierdź model'),
                ),
            ],
          ),
        );
        if (confirmModel != true || !mounted) return;
        setState(() {
          _modelCtrl.text = currentModelTxt;
          _isModelUnverified = false;
          _applyTypicalBatteryForConfirmedModel(currentModelTxt);
        });
      }

      if (_hasBattery) {
        final chosenCap = AwexModelCatalog.normalizeBatteryToMah(_batCapCtrl.text);
        final confirmedBase = StatisticsScreen.normalizeLegendBaseCode(_modelCtrl.text);
        final hasExceptionNote = _commentCtrl.text.toLowerCase().contains('wyjątek rodzaju baterii');
        if (chosenCap.isNotEmpty && confirmedBase.isNotEmpty && !hasExceptionNote) {
          final analysis = StatisticsScreen.analyzeModelBatteryConsistency(widget.allStatuses.values);
          final expectedCap = analysis.dominantCapByModel[confirmedBase] ?? '';
          if (expectedCap.isNotEmpty && expectedCap != chosenCap) {
            if (!mounted) return;
            final acceptException = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: Colors.red.shade700),
                    const SizedBox(width: 8),
                    const Expanded(child: Text('Niewłaściwa bateria')),
                  ],
                ),
                content: Text(
                  'Dla oprawy $confirmedBase typowa bateria w bazie to $expectedCap, a wybrano $chosenCap.\n\nCo chcesz zrobić?',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(false),
                    child: const Text('Wróć i popraw baterię'),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: Colors.deepOrange.shade700),
                    onPressed: () => Navigator.of(ctx).pop(true),
                    child: const Text('Zaakceptuj wyjątek baterii'),
                  ),
                ],
              ),
            );
            if (acceptException != true || !mounted) return;
            final curCom = _commentCtrl.text.trim();
            _commentCtrl.text = curCom.isEmpty
                ? 'wyjątek rodzaju baterii'
                : '$curCom; wyjątek rodzaju baterii';
          }
        }
      }
    }

    setState(() => _saving = true);

    try {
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
      final effectiveModTs =
          _modulePhotoTimestamp.trim().isNotEmpty ? _modulePhotoTimestamp.trim() : nowStr;

      final activeId = actualId.isNotEmpty ? actualId : baseId;
      final bool wasRotated = (_photoQuarterTurns % 4) != 0;
      final String? finalPhotoPath =
          await _persistRotatedPhotoIfNeeded(activeId, now, isModule: false);
      if (wasRotated && finalPhotoPath != null) {
        _photoPath = finalPhotoPath;
        _photoQuarterTurns = 0;
      }

      final bool wasModRotated = (_modulePhotoQuarterTurns % 4) != 0;
      final String? finalModPhotoPath =
          await _persistRotatedPhotoIfNeeded(activeId, now, isModule: true);
      if (wasModRotated && finalModPhotoPath != null) {
        _modulePhotoPath = finalModPhotoPath;
        _modulePhotoQuarterTurns = 0;
      }

      final rawBatCap = _batCapCtrl.text.trim();
      final normalizedBatCap = _normalizeBatteryCapOption(rawBatCap);
      final batCap = normalizedBatCap.isNotEmpty ? normalizedBatCap : rawBatCap;
      final rawBatTech = _batTechCtrl.text.trim();
      final batTech = rawBatTech.isNotEmpty
          ? rawBatTech
          : (batCap == '8000mAh' ? 'NiMH' : '');
      final modSpec = _modSpecCtrl.text.trim();
      final rawModelInput = _modelCtrl.text.trim();
      final effectiveModelBat = batCap.isNotEmpty ? batCap : _estimatedModelBattery;
      final modelCode = AwexModelCatalog.parseModelEntry(rawModelInput).code;
      // Zwykły zapis nie jest potwierdzeniem: '?' zostaje.
      final lampModel = rawModelInput.isNotEmpty
          ? (_isModelUnverified && modelCode.isNotEmpty)
              ? AwexModelCatalog.formatEstimatedSheetValue(
                  planCode: modelCode, estimatedBattery: effectiveModelBat)
              : AwexModelCatalog.formatConfirmedSheetValue(
              rawModelInput: rawModelInput,
              batteryCapacity: effectiveModelBat,
            )
          : '';
      if (lampModel.isNotEmpty) {
        await _pushRecent(prefs, _kRecentModelKey, AwexModelCatalog.toPrefixedDisplay(lampModel));
      }
      final comment = _commentCtrl.text.trim();

      if (_hasBattery) {
        if (normalizedBatCap.isNotEmpty) {
          await _pushRecent(prefs, _kRecentBatCapKey, normalizedBatCap);
        }
        final normTech = _normalizeBatteryTechOption(batTech);
        if (normTech.isNotEmpty) {
          await _pushRecent(prefs, _kRecentBatTechKey, normTech);
        }
      }
      if (_hasModule) {
        final normMod = _normalizeModuleSpecOption(modSpec);
        if (normMod.isNotEmpty) {
          await _pushRecent(prefs, _kRecentModSpecKey, normMod);
        }
      }

      double? targetX = widget.pin.centerX;
      double? targetY = widget.pin.centerY;
      final parsedCoords = GoogleSyncService.parseAllPdfCoords(_coordsCtrl.text);
      if (parsedCoords.isNotEmpty) {
        targetX = parsedCoords.last.x;
        targetY = parsedCoords.last.y;
      }
      if (_isOutOfBase && parsedCoords.isEmpty && !widget.pin.isManualPin) {
        setState(() => _saving = false);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Dla nowej oprawy musisz wskazać miejsce na mapie PDF (przycisk „Wskaż”).'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }

      final rawCoordsText = _coordsCtrl.text.trim();
      final coordsEntry = rawCoordsText.isNotEmpty && GoogleSyncService.parseAllPdfCoords(rawCoordsText).isNotEmpty
          ? rawCoordsText
          : GoogleSyncService.formatShortCoordEntry(widget.pin.pdfName, targetX, targetY);

      final bool addNewRow = _isOutOfBase;

      final bool wantsNew = (addNewRow || widget.addNewExcelRowMode) && _addAsNewRecord;
      var idl = _savedIdl ??
          (wantsNew
              ? (widget.pin.idl.startsWith('TMP-') ? widget.pin.idl : LocalDb.instance.allocateTempIdl())
              : (widget.pin.idl.trim().isNotEmpty
                  ? widget.pin.idl.trim()
                  : (widget.existingStatus?.idl ?? '').trim()));
      idl = LocalDb.idlAliases[idl] ?? idl;
      _savedIdl = idl;
      final bool separatePin = wantsNew && widget.pin.idl != idl;

      final status = LampStatus(
        idl: idl,
        baseId: baseId,
        actualId: actualId,
        lampModel: lampModel,
        hasBattery: _hasBattery,
        batteryCapacity: batCap,
        batteryTech: batTech,
        hasModule: _hasModule,
        moduleSpec: modSpec,
        isDeleted: _isDeleted,
        deletedAt: _isDeleted ? effectiveTs : '',
        comment: comment,
        author: author,
        photoLocalPath: finalPhotoPath ?? '',
        photoDriveUrl: wasRotated ? '' : (_existingPhotoUrl ?? ''),
        modulePhotoLocalPath: finalModPhotoPath ?? '',
        modulePhotoDriveUrl: wasModRotated ? '' : (_existingModulePhotoUrl ?? ''),
        isOutOfBase: _isOutOfBase || wantsNew,
        hasRelocatedCoords: _hasRelocatedCoords,
        coordsRaw: _hasRelocatedCoords ? coordsEntry : rawCoordsText,
        pdfName: widget.pin.pdfName,
        pageIndex: widget.pin.pageIndex,
        pinX: targetX,
        pinY: targetY,
        updatedAt: effectiveTs,
      );

      await LocalDb.instance.upsertStatus(status);

      if (!separatePin && widget.pin.id != null && widget.pin.idl.isEmpty && idl.isNotEmpty) {
        await LocalDb.instance.setPinIdl(widget.pin.id!, idl);
      }

      if (!addNewRow && widget.pin.id != null && actualId.isNotEmpty) {
        await LocalDb.instance.updateSpecificPinCurrentId(widget.pin.id!, actualId);
      }

      if (_hasRelocatedCoords) {
        final halfW = (widget.pin.x1 - widget.pin.x0).abs() / 2.0;
        final halfH = (widget.pin.y1 - widget.pin.y0).abs() / 2.0;
        final manualPin = LampPin(
          id: separatePin || _appendCoords ? null : widget.pin.id,
          pdfName: widget.pin.pdfName,
          pageIndex: widget.pin.pageIndex,
          idl: idl,
          rawId: baseId,
          currentId: actualId,
          x0: targetX - halfW,
          y0: targetY - halfH,
          x1: targetX + halfW,
          y1: targetY + halfH,
          pageWidth: widget.pin.pageWidth,
          pageHeight: widget.pin.pageHeight,
          isManualPin: true,
        );
        await LocalDb.instance.insertOrUpdateManualPin(manualPin);
      }

      final effectiveClearBattery = _clearBatteryCols || _isDeleted;
      final effectiveClearModule = _clearModuleCols || _isDeleted;
      final queueComment = [
        comment,
        if (effectiveClearBattery) '__CLEAR_BAT__',
        if (effectiveClearModule) '__CLEAR_MOD__',
        if (_clearDeletedCol) '__CLEAR_DEL__',
      ].where((e) => e.trim().isNotEmpty).join(' ');

      final queueItem = SyncQueueItem(
        idl: idl,
        baseId: baseId,
        actualId: actualId,
        lampModel: lampModel,
        hasBattery: _isDeleted ? false : _hasBattery,
        batteryCapacity: _isDeleted ? '' : batCap,
        batteryTech: _isDeleted ? '' : batTech,
        hasModule: _isDeleted ? false : _hasModule,
        moduleSpec: _isDeleted ? '' : modSpec,
        isDeleted: _isDeleted,
        deletedAt: _isDeleted ? effectiveTs : '',
        comment: queueComment,
        author: author,
        photoLocalPath: _isDeleted ? '' : (finalPhotoPath ?? ''),
        photoFileName: _isDeleted ? '' : (finalPhotoPath != null ? p.basename(finalPhotoPath) : ''),
        photoTakenAt: _isDeleted ? '' : effectiveTs,
        existingPhotoDriveUrl: _isDeleted ? '' : (wasRotated ? '' : (_existingPhotoUrl ?? '')),
        modulePhotoLocalPath: _isDeleted ? '' : (finalModPhotoPath ?? ''),
        modulePhotoFileName: _isDeleted ? '' : (finalModPhotoPath != null ? p.basename(finalModPhotoPath) : ''),
        modulePhotoTakenAt: _isDeleted ? '' : effectiveModTs,
        existingModulePhotoDriveUrl: _isDeleted ? '' : (wasModRotated ? '' : (_existingModulePhotoUrl ?? '')),
        pdfName: widget.pin.pdfName,
        pageIndex: widget.pin.pageIndex,
        pinX: targetX,
        pinY: targetY,
        isOutOfBase: _isOutOfBase,
        hasRelocatedCoords: _hasRelocatedCoords,
        coordsEntry: coordsEntry,
        addNewExcelRow: wantsNew,
        appendCoords: _appendCoords,
        createdAt: now.toIso8601String(),
      );

      if (_hasRelocatedCoords) {
        await LocalDb.instance.cancelPendingCoordUpdatesForLamp(
          baseId,
          pdfName: widget.pin.pdfName,
          idl: idl,
        );
      }
      await LocalDb.instance.enqueueAction(queueItem);

      if (mounted) {
        setState(() {
          _isSavedInDb = true;
          _hasDirtyEdits = false;
          _savedUpdatedAt = effectiveTs;
        });
      }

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
          photoLocalPath: finalPhotoPath,
          modulePhotoLocalPath: finalModPhotoPath,
          isOutOfBase: _isOutOfBase,
          hasRelocatedCoords: _hasRelocatedCoords,
          coordsEntry: coordsEntry,
          addNewExcelRow: wantsNew,
          appendCoords: _appendCoords,
          clearBatteryCols: _clearBatteryCols,
          clearModuleCols: _clearModuleCols,
          clearDeletedCol: _clearDeletedCol,
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _normalizeLampModelOption(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return '';
    return AwexModelCatalog.toPrefixedDisplay(s);
  }

  String _normalizeBatteryTechOption(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return '';
    final lower = s.toLowerCase().replaceAll(RegExp(r'\s+'), '');
    if (lower.contains('lifepo') || lower == 'lfp') return 'LiFePO4';
    if (lower.contains('nimh') || lower == 'ni-mh') return 'NiMH';
    if (lower.contains('li-ion') || lower == 'liion') return 'Li-Ion';
    if (lower == 'pb' || lower.contains('ołowi') || lower.contains('lead')) return 'Pb';
    return s;
  }

  String _inferModulePowerFromModel(String rawModel, [LampStatus? st]) {
    final candidates = _extractModelModuleCandidates(rawModel, st);
    return candidates.isNotEmpty ? candidates.first : '';
  }

  List<String> _mergeUniqueOptions(
    Iterable<String> primary,
    Iterable<String> secondary,
    Iterable<String> fallback,
    String Function(String?) normalizer,
  ) {
    final counts = <String, int>{};
    final order = <String>[];
    void addAll(Iterable<String> items, int weight) {
      for (final raw in items) {
        final norm = normalizer(raw).trim();
        if (norm.isEmpty) continue;
        final key = norm.toLowerCase();
        if (!counts.containsKey(key)) {
          counts[key] = 0;
          order.add(norm);
        }
        counts[key] = counts[key]! + weight;
      }
    }
    addAll(primary, 10);
    addAll(secondary, 3);
    addAll(fallback, 1);

    final byNorm = <String, String>{};
    for (final item in order) {
      final key = item.toLowerCase();
      final prev = byNorm[key];
      if (prev == null || (counts[key] ?? 0) > 1) {
        byNorm[key] = item;
      }
    }
    final list = byNorm.values.toList();
    list.sort((a, b) {
      final ca = counts[a.toLowerCase()] ?? 0;
      final cb = counts[b.toLowerCase()] ?? 0;
      if (cb != ca) return cb.compareTo(ca);
      return a.compareTo(b);
    });
    return list;
  }

  void _markDirty([VoidCallback? action]) {
    if (!mounted) return;
    if (action != null) {
      setState(() {
        action();
        _isSavedInDb = false;
      });
    } else {
      setState(() {
        _isSavedInDb = false;
      });
    }
  }

  void _onTextChanged() {
    _markDirty();
  }

  @override
  void dispose() {
    _batCapCtrl.removeListener(_onTextChanged);
    _batTechCtrl.removeListener(_onTextChanged);
    _modSpecCtrl.removeListener(_onTextChanged);
    _currentIdCtrl.removeListener(_onTextChanged);
    _modelCtrl.removeListener(_onTextChanged);
    _commentCtrl.removeListener(_onTextChanged);
    _coordsCtrl.removeListener(_onTextChanged);
    _currentIdCtrl.dispose();
    _modelCtrl.dispose();
    _batCapCtrl.dispose();
    _batTechCtrl.dispose();
    _modSpecCtrl.dispose();
    _commentCtrl.dispose();
    _coordsCtrl.dispose();
    super.dispose();
  }

  String _extractPhotoExchangeDateTime({required bool isModule}) {
    final directTs = (isModule ? _modulePhotoTimestamp : _photoTimestamp).trim();
    if (directTs.isNotEmpty) return directTs;

    final savedTs = _savedUpdatedAt.trim();
    if (savedTs.isNotEmpty) {
      // Usuwamy sekundy jesli jest pelny format ISO YYYY-MM-DD HH:MM:SS -> YYYY-MM-DD HH:MM
      final isoMatch = RegExp(r'^(\d{4}-\d{2}-\d{2})[T\s](\d{2}:\d{2})').firstMatch(savedTs);
      if (isoMatch != null) return '${isoMatch.group(1)} ${isoMatch.group(2)}';
      return savedTs;
    }

    final url = (isModule ? (_existingModulePhotoUrl ?? '') : (_existingPhotoUrl ?? '')).trim();
    final fnMatch = RegExp(r'(20\d{2})(\d{2})(\d{2})[_-](\d{2})(\d{2})').firstMatch(url);
    if (fnMatch != null) {
      return '${fnMatch.group(1)}-${fnMatch.group(2)}-${fnMatch.group(3)} ${fnMatch.group(4)}:${fnMatch.group(5)}';
    }
    return '';
  }

  String _photoOverlaySummary({bool isModule = false}) {
    final activeId = _currentIdCtrl.text.trim().isNotEmpty
        ? _currentIdCtrl.text.trim()
        : widget.pin.rawId;
    final exchangeTime = _extractPhotoExchangeDateTime(isModule: isModule);
    final timeLine = exchangeTime.isNotEmpty ? 'Wymiana: $exchangeTime' : 'Wymiana: brak daty';

    if (isModule) {
      final modSummary = _modSpecCtrl.text.trim();
      final topLine = [
        'Moduł: $activeId',
        if (modSummary.isNotEmpty) 'Moc: $modSummary',
      ].join(' | ');
      return '$topLine\n$timeLine';
    }
    final batSummary = [
      if (_batCapCtrl.text.trim().isNotEmpty) _batCapCtrl.text.trim(),
      if (_batTechCtrl.text.trim().isNotEmpty) _batTechCtrl.text.trim(),
    ].join(' ');
    final modSummary = _modSpecCtrl.text.trim();
    final specPart = [
      if (batSummary.isNotEmpty) 'Bat: $batSummary',
      if (modSummary.isNotEmpty) 'Mod: $modSummary',
    ].join(' • ');
    final topLine = [
      'Oprawa: $activeId',
      if (specPart.isNotEmpty) specPart,
    ].join(' | ');
    return '$topLine\n$timeLine';
  }

  Future<void> _syncFromDatabase({bool showFeedback = true}) async {
    if (_syncingFromDb || _saving) return;
    if (showFeedback && _hasDirtyEdits) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Nadpisać zmiany danymi z bazy?'),
          content: const Text(
            'W formularzu są niezapisane zmiany. Pobranie aktualnego stanu z lokalnej bazy '
            'nadpisze pola bieżącym rekordem.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Anuluj'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Pobierz z bazy'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
    }

    setState(() => _syncingFromDb = true);
    try {
      final idl = (widget.existingStatus?.idl ?? '').trim();
      LampStatus? fresh;
      if (idl.isNotEmpty) {
        fresh = await LocalDb.instance.getStatusByIdl(idl);
      }
      if (fresh == null) {
        final allMap = await LocalDb.instance.getAllStatusesMap();
        final rawKey = widget.pin.rawId.trim().toLowerCase();
        final curKey = widget.pin.currentId.trim().toLowerCase();
        if (rawKey.isNotEmpty) {
          fresh = allMap[rawKey];
        }
        if (fresh == null && curKey.isNotEmpty) {
          fresh = allMap[curKey];
        }
      }
      if (!mounted) return;
      if (fresh == null) {
        if (showFeedback) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Brak wpisu dla tej oprawy w lokalnej bazie.')),
          );
        }
        return;
      }

      setState(() {
        final nextActual = fresh!.actualId.trim();
        if (nextActual.isNotEmpty && nextActual.toLowerCase() != 'brak') {
          _currentIdCtrl.text = nextActual;
        }
        if (fresh.lampModel.trim().isNotEmpty) {
          _isModelUnverified = AwexModelCatalog.parseModelEntry(fresh.lampModel).isUnverified;
          _modelCtrl.text = AwexModelCatalog.toPrefixedDisplay(fresh.lampModel.trim());
        }
        _hasBattery = fresh.hasBattery;
        _batCapCtrl.text = _normalizeBatteryCapOption(fresh.batteryCapacity);
        _batTechCtrl.text = _normalizeBatteryTechOption(fresh.batteryTech);
        _hasModule = fresh.hasModule;
        _modSpecCtrl.text = _normalizeModuleSpecOption(fresh.moduleSpec);
        _isDeleted = fresh.isDeleted;
        _commentCtrl.text = fresh.comment;
        _coordsCtrl.text = fresh.coordsRaw;
        _isOutOfBase = fresh.isOutOfBase;
        _hasRelocatedCoords = fresh.hasRelocatedCoords;
        _existingPhotoUrl = fresh.photoDriveUrl.trim().isNotEmpty ? fresh.photoDriveUrl.trim() : null;
        _existingModulePhotoUrl =
            fresh.modulePhotoDriveUrl.trim().isNotEmpty ? fresh.modulePhotoDriveUrl.trim() : null;
        _savedAuthor = fresh.author;
        _savedUpdatedAt = fresh.updatedAt;
        _clearBatteryCols = false;
        _clearModuleCols = false;
        _clearDeletedCol = false;
        _hasDirtyEdits = false;
        _isSavedInDb = true;
      });

      if (showFeedback && mounted) {
        final pending = await LocalDb.instance.getPendingQueueCount();
        if (!mounted) return;
        final suffix = pending > 0 ? ' (w kolejce do wysłania: $pending)' : '';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Zsynchronizowano stan oprawy z bazą$suffix.')),
        );
      }
    } finally {
      if (mounted) setState(() => _syncingFromDb = false);
    }
  }

  Widget _buildLampNumberBadge() {
    final savedActual = (widget.existingStatus?.actualId ?? '').trim();
    final String displayBase = (savedActual.isNotEmpty && savedActual.toLowerCase() != 'brak')
        ? savedActual
        : (widget.pin.currentId.trim().isNotEmpty && widget.pin.currentId.trim().toLowerCase() != 'brak'
            ? widget.pin.currentId.trim()
            : widget.pin.rawId);

    if (_isDeleted) {
      return CustomPaint(
        foregroundPainter: _StrikeCrossPainter(color: const Color(0xFFD50000)),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFFD50000), width: 1.8),
          ),
          child: Text(
            displayBase,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: Color(0xFFD50000),
            ),
          ),
        ),
      );
    }

    final bool hasCommentOnly =
        !_hasBattery && !_hasModule && _hasNonAuditComment(_commentCtrl.text);

    final Color bgColor;
    final Color borderColor;
    final Color textColor;
    final String suffix;

    if (_hasBattery) {
      bgColor = const Color(0xFFF3E5F5);
      borderColor = const Color(0xFF7B1FA2);
      textColor = _hasModule ? const Color(0xFFD50000) : const Color(0xFF4A148C);
      suffix = _hasModule ? '_BM' : '_B';
    } else if (_hasModule) {
      bgColor = const Color(0xFFFFCDD2);
      borderColor = const Color(0xFFD32F2F);
      textColor = const Color(0xFFB71C1C);
      suffix = '_M';
    } else if (hasCommentOnly) {
      bgColor = const Color(0xFFE8F5E9);
      borderColor = const Color(0xFF2E7D32);
      textColor = const Color(0xFF1B5E20);
      suffix = '_U';
    } else {
      bgColor = const Color(0xFFE3F2FD);
      borderColor = const Color(0xFF1565C0);
      textColor = const Color(0xFF0D47A1);
      suffix = '';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor, width: 1.8),
      ),
      child: Text(
        '${displayBase.replaceFirst(RegExp(r'_(BM|B|M|U|D\d*)$', caseSensitive: false), '')}$suffix',
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.bold,
          color: textColor,
        ),
      ),
    );
  }

  Widget _buildDbSavedBadge() {
    final bool unsavedChanges = _hasDirtyEdits || !_isSavedInDb;
    final Color bg = unsavedChanges ? Colors.red.shade700 : Colors.green.shade700;
    final Color border = unsavedChanges ? Colors.red.shade900 : Colors.green.shade900;
    const Color fg = Colors.white;
    final IconData icon = unsavedChanges ? Icons.warning_amber_rounded : Icons.check_circle_outline;
    final String label = unsavedChanges ? 'Nie zapisano' : 'Zapisano w bazie';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border, width: 1.2),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: fg),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg),
          ),
        ],
      ),
    );
  }

  Widget _buildRecentChipsRow({
    required String label,
    required List<String> items,
    required TextEditingController targetCtrl,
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
            children: items.map((val) {
              final selected = targetCtrl.text.trim().toLowerCase() == val.toLowerCase();
              return ChoiceChip(
                selected: selected,
                visualDensity: VisualDensity.compact,
                label: Text(val, style: const TextStyle(fontSize: 12)),
                onSelected: (_) {
                  setState(() {
                    targetCtrl.text = val;
                    _hasDirtyEdits = true;
                  });
                },
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  String _formatMultiPinGroupLabel(List<LampPin> pins, int currentIdx, int total) {
    final distinctPdfs = pins
        .map((p) => p.pdfName.trim())
        .where((name) => name.isNotEmpty)
        .toSet();
    final isTwoRzutSameLamp = total == 2 && distinctPdfs.length == 2;
    if (isTwoRzutSameLamp) {
      return 'Oprawa na dwóch rzutach: ${currentIdx + 1} / $total';
    }
    return 'Duplikat na planie: ${currentIdx + 1} / $total';
  }

  Widget _buildPhotoPreviewCard({required bool isModule}) {
    final String? path = isModule ? _modulePhotoPath : _photoPath;
    final Uint8List? bytes = isModule ? _remoteModulePhotoBytes : _remotePhotoBytes;
    final int turns = isModule ? _modulePhotoQuarterTurns : _photoQuarterTurns;
    final double previewH = isModule ? 120.0 : 150.0;

    final Widget? rawImg = path != null
        ? Image.file(
            File(path),
            height: previewH,
            width: double.infinity,
            fit: BoxFit.cover,
          )
        : (bytes != null
            ? Image.memory(
                bytes,
                height: previewH,
                width: double.infinity,
                fit: BoxFit.cover,
              )
            : null);

    if (rawImg == null) return const SizedBox.shrink();

    final rotatedImg = RotatedBox(
      quarterTurns: turns,
      child: rawImg,
    );

    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GestureDetector(
            onTap: () => _openZoomablePhotoDialog(isModule: isModule),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Stack(
                children: [
                  SizedBox(
                    height: previewH,
                    width: double.infinity,
                    child: rotatedImg,
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                      color: Colors.black.withOpacity(0.78),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              _photoOverlaySummary(isModule: isModule),
                              maxLines: 3,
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
          const SizedBox(height: 6),
          Row(
            children: [
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                ),
                onPressed: _saving ? null : () => _rotatePhoto90(isModule: isModule),
                icon: const Icon(Icons.rotate_right, size: 16),
                label: const Text('Obróć 90°', style: TextStyle(fontSize: 12)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Dotknij zdjęcie, aby powiększyć',
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPinnedHeader(double topInset) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(16, topInset > 0 ? topInset + 8 : 16, 16, 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(bottom: BorderSide(color: Colors.grey.shade300)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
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
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _buildLampNumberBadge(),
                        _buildDbSavedBadge(),
                        IconButton(
                          tooltip: 'Synchronizuj stan oprawy z bazą',
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                          onPressed: _syncingFromDb ? null : () => _syncFromDatabase(showFeedback: true),
                          icon: _syncingFromDb
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.sync, size: 20),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 115),
                    child: Text(
                      widget.pin.pdfName,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
                    ),
                  ),
                  const SizedBox(height: 6),
                  _buildHeaderModelBadge(),
                ],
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
          if (widget.duplicateGroupPins.length > 1) ...[
            const SizedBox(height: 8),
            Builder(
              builder: (ctx) {
                final list = widget.duplicateGroupPins;
                int currentIdx = list.indexWhere((p) =>
                    (p.id != null && widget.pin.id != null && p.id == widget.pin.id) ||
                    (p.centerX - widget.pin.centerX).abs() < 0.5 &&
                        (p.centerY - widget.pin.centerY).abs() < 0.5 &&
                        p.pdfName == widget.pin.pdfName);
                if (currentIdx < 0) currentIdx = 0;
                final hasPrev = currentIdx > 0;
                final hasNext = currentIdx < list.length - 1;
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade100,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.amber.shade700),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.copy_all, size: 16, color: Colors.amber.shade900),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _formatMultiPinGroupLabel(list, currentIdx, list.length),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.amber.shade900,
                          ),
                        ),
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          foregroundColor: Colors.amber.shade900,
                          side: BorderSide(color: Colors.amber.shade800),
                        ),
                        onPressed: !_saving
                            ? () => Navigator.of(context).pop(
                                  const LampActionSheetResult(backToMapWithDuplicates: true),
                                )
                            : null,
                        icon: const Icon(Icons.map_outlined, size: 15),
                        label: const Text('Mapa', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                      ),
                      const SizedBox(width: 2),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Poprzedni duplikat',
                        onPressed: !_saving && hasPrev
                            ? () => Navigator.of(context).pop(
                                  LampActionSheetResult(navigateToDuplicatePin: list[currentIdx - 1]),
                                )
                            : null,
                        icon: const Icon(Icons.arrow_back),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Następny duplikat',
                        onPressed: !_saving && hasNext
                            ? () => Navigator.of(context).pop(
                                  LampActionSheetResult(navigateToDuplicatePin: list[currentIdx + 1]),
                                )
                            : null,
                        icon: const Icon(Icons.arrow_forward),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final topInset = mediaQuery.padding.top;
    final bottomInset = mediaQuery.viewInsets.bottom;
    final knownIds = _allKnownIds;

    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPinnedHeader(topInset),
        Flexible(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(16, 10, 16, 16 + bottomInset + mediaQuery.viewPadding.bottom + 64),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.onDuplicateDecision != null)
                  TextButton.icon(
                    onPressed: widget.onDuplicateDecision,
                    icon: const Icon(Icons.copy_all),
                    label: const Text('Duplikat / dwa rzuty: pokaż i zmień'),
                  ),
                _buildPhotoPreviewCard(isModule: false),
                const SizedBox(height: 10),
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
                        onSelected: (selection) {
                          setState(() {
                            _currentIdCtrl.text = selection;
                            _hasDirtyEdits = true;
                          });
                        },
                        fieldViewBuilder: (ctx, ctrl, focusNode, onFieldSubmitted) {
                          return TextField(
                            controller: ctrl,
                            focusNode: focusNode,
                            onChanged: (val) {
                              if (_currentIdCtrl.text != val) {
                                _currentIdCtrl.text = val;
                              }
                            },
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
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  value: _recentModels.any((m) => m.toLowerCase() == _normalizeLampModelOption(_modelCtrl.text).toLowerCase())
                      ? _recentModels.firstWhere((m) => m.toLowerCase() == _normalizeLampModelOption(_modelCtrl.text).toLowerCase())
                      : null,
                  decoration: const InputDecoration(
                    labelText: 'Wybierz model oprawy (Symbol_Pełna nazwa)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: _recentModels
                      .map(
                        (m) => DropdownMenuItem<String>(
                          value: m,
                          child: Text(
                            m,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (val) {
                    if (val != null) {
                      _markDirty(() {
                        _modelCtrl.text = val;
                        _isModelUnverified = false;
                        _applyTypicalBatteryForConfirmedModel(val);
                        _applyTypicalBatteryForConfirmedModel(val);
                        _applyTypicalBatteryForConfirmedModel(val);
                        final parsedVal = AwexModelCatalog.parseModelEntry(val);
                        if (parsedVal.code.isNotEmpty) {
                          _estimatedModelBattery = AwexModelCatalog.defaultBatteryForCode(parsedVal.code);
                        }
                      });
                    }
                  },
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _modelCtrl,
                  maxLines: 3,
                  decoration: InputDecoration(
                    labelText: 'Symbol_Pełna nazwa modelu oprawy',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon: _modelCtrl.text.trim().isNotEmpty
                        ? IconButton(
                            tooltip: 'Wyczyść model',
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () => _markDirty(() {
                              _modelCtrl.clear();
                              _isModelUnverified = false;
                            }),
                          )
                        : null,
                  ),
                ),
                const SizedBox(height: 6),
                _buildBatteryModelMismatchBanner(),
                if (_isModelUnverified && _mapSuggestedModel.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.amber.shade50,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.amber.shade300),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.help_outline, size: 16, color: Colors.amber.shade900),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Do potwierdzenia (${_estimatedModelBattery.isNotEmpty ? "szac. $_estimatedModelBattery" : "z planu"}): $_mapSuggestedModel',
                            style: TextStyle(fontSize: 11, color: Colors.amber.shade900),
                          ),
                        ),
                        const SizedBox(width: 4),
                        FilledButton.tonal(
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                          ),
                          onPressed: _confirmSuggestedModel,
                          child: const Text('Użyj'),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 10),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Wymiana baterii (Ost.Wym.Bat.)'),
                  value: _hasBattery,
                  onChanged: (v) async {
                    final nextVal = v ?? false;
                    if (!nextVal && ((widget.existingStatus?.hasBattery ?? false) || _batCapCtrl.text.trim().isNotEmpty || _batTechCtrl.text.trim().isNotEmpty)) {
                      final ok = await _confirmUncheckDialog(
                        title: 'Wyczyścić dane baterii?',
                        message: 'Odznaczenie usunie z Google Sheets dane o baterii (pojemność, technologia, data wymiany). Czy na pewno wyczyścić te pola?',
                      );
                      if (!ok || !mounted) return;
                      _markDirty(() {
                        _hasBattery = false;
                        _clearBatteryCols = true;
                        _batCapCtrl.clear();
                        _batTechCtrl.clear();
                        _appendAuditNote('[korekta: wyczyszczono dane baterii]');
                      });
                      return;
                    }
                    _markDirty(() {
                      _hasBattery = nextVal;
                      if (nextVal) _clearBatteryCols = false;
                      if (nextVal && _batCapCtrl.text.trim().isEmpty) {
                        final inferredBat = _inferBatteryCapacityFromModelOrHistory(_modelCtrl.text, widget.existingStatus);
                        if (inferredBat.isNotEmpty) {
                          _batCapCtrl.text = inferredBat;
                        }
                      }
                    });
                  },
                ),
                if (_hasBattery) ...[
                  _buildRecentChipsRow(
                    label: 'Ostatnie pojemności baterii:',
                    items: _recentBatCaps,
                    targetCtrl: _batCapCtrl,
                  ),
                  TextField(
                    controller: _batCapCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Pojemność baterii (np. 8000mAh)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  _buildRecentChipsRow(
                    label: 'Ostatnie technologie baterii:',
                    items: _recentBatTechs,
                    targetCtrl: _batTechCtrl,
                  ),
                  TextField(
                    controller: _batTechCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Technologia baterii (np. NiMH)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Wymiana modułu (Ost.Wym. Mod.)'),
                  value: _hasModule,
                  onChanged: (v) async {
                    final nextVal = v ?? false;
                    if (!nextVal && ((widget.existingStatus?.hasModule ?? false) || _modSpecCtrl.text.trim().isNotEmpty)) {
                      final ok = await _confirmUncheckDialog(
                        title: 'Wyczyścić dane modułu?',
                        message: 'Odznaczenie usunie z Google Sheets dane o module (moc/specyfikacja, data wymiany). Czy na pewno wyczyścić te pola?',
                      );
                      if (!ok || !mounted) return;
                      _markDirty(() {
                        _hasModule = false;
                        _clearModuleCols = true;
                        _modSpecCtrl.clear();
                        _appendAuditNote('[korekta: wyczyszczono dane modułu]');
                      });
                      return;
                    }
                    _markDirty(() {
                      _hasModule = nextVal;
                      if (nextVal) _clearModuleCols = false;
                      if (nextVal && _modSpecCtrl.text.trim().isEmpty) {
                        final inferredMod = _inferModulePowerFromModel(_modelCtrl.text);
                        if (inferredMod.isNotEmpty) {
                          _modSpecCtrl.text = inferredMod;
                        }
                      }
                    });
                  },
                ),
                if (_hasModule) ...[
                  _buildRecentChipsRow(
                    label: 'Ostatnie moduły:',
                    items: _recentModSpecs,
                    targetCtrl: _modSpecCtrl,
                  ),
                  TextField(
                    controller: _modSpecCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Moc / specyfikacja modułu (np. 3W)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        onPressed: _saving ? null : () => _takePhoto(isModule: true),
                        icon: const Icon(Icons.camera_alt_outlined, size: 18),
                        label: Text(
                          _modulePhotoPath != null
                              ? 'Nowe zdjęcie modułu'
                              : 'Zdjęcie modułu',
                        ),
                      ),
                      const SizedBox(width: 10),
                      if (_modulePhotoPath != null)
                        Expanded(
                          child: Text(
                            'Zdjęcie modułu: $_modulePhotoTimestamp',
                            style: const TextStyle(fontSize: 12, color: Colors.green),
                          ),
                        )
                      else if (_existingModulePhotoUrl != null)
                        Expanded(
                          child: Text(
                            _loadingRemoteModulePhoto
                                ? 'Ładowanie zdjęcia modułu...'
                                : 'Zdjęcie modułu na Dysku',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                    ],
                  ),
                  _buildPhotoPreviewCard(isModule: true),
                  const SizedBox(height: 8),
                ],
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Lampa usunięta / zdemontowana'),
                  value: _isDeleted,
                  onChanged: (v) async {
                    final nextVal = v ?? false;
                    if (!nextVal && ((widget.existingStatus?.isDeleted ?? false) || (widget.existingStatus?.deletedAt.trim().isNotEmpty ?? false))) {
                      final ok = await _confirmUncheckDialog(
                        title: 'Cofnąć usunięcie lampy?',
                        message: 'Odznaczenie usunie z Google Sheets datę w kolumnie Lampy usunięte i cofnie czerwone skreślenie na planie. Czy na pewno wyczyścić?',
                      );
                      if (!ok || !mounted) return;
                      _markDirty(() {
                        _isDeleted = false;
                        _clearDeletedCol = true;
                        _appendAuditNote('[korekta: cofnięto status lampy usuniętej]');
                      });
                      return;
                    }
                    _markDirty(() {
                      _isDeleted = nextVal;
                      if (nextVal) _clearDeletedCol = false;
                    });
                  },
                ),
                if (_isOutOfBase) ...[
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE3F2FD),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: const Color(0xFF1565C0)),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.info_outline, size: 18, color: Color(0xFF0D47A1)),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Oprawa dodana ręcznie — pierwotnie nieistniejąca w bazie.',
                            style: TextStyle(fontSize: 12, color: Color(0xFF0D47A1), fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Zaktualizuj / przenieś współrzędne PDF'),
                  value: _hasRelocatedCoords,
                  onChanged: (v) => _markDirty(() => _hasRelocatedCoords = v ?? false),
                ),
                if (_hasRelocatedCoords) ...[
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _coordsCtrl,
                          readOnly: false,
                          enableInteractiveSelection: true,
                          onChanged: (_) => _markDirty(() {}),
                          decoration: const InputDecoration(
                            labelText: 'Współrzędne PDF (np. E01:1584,301)',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: _saving
                            ? null
                            : () => Navigator.of(context).pop(
                                  const LampActionSheetResult(requestRelocateOnMap: true),
                                ),
                        icon: const Icon(Icons.my_location, size: 18),
                        label: const Text('Wskaż'),
                      ),
                    ],
                  ),
                                                    ],
                const SizedBox(height: 8),
                TextField(
                  controller: _commentCtrl,
                  maxLines: 3,
                  decoration: InputDecoration(
                    labelText: 'Uwagi',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon: PopupMenuButton<String>(
                      tooltip: 'Wstaw gotową uwagę',
                      icon: const Icon(Icons.playlist_add),
                      onSelected: (val) => _markDirty(() => _appendAuditNote(val)),
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'do wymiany twix', child: Text('do wymiany twix (8000p NiMH)')),
                        PopupMenuItem(value: 'potrzebne LiFePO4 8000 mAh', child: Text('potrzebne LiFePO4 8000 mAh')),
                        PopupMenuItem(value: 'potrzebna bateria LiFePO4 6000 mAh', child: Text('potrzebna bateria LiFePO4 6000 mAh')),
                        PopupMenuItem(value: 'potrzebna bateria LiFePO4 3000 mAh', child: Text('potrzebna bateria LiFePO4 3000 mAh')),
                        PopupMenuItem(value: 'potrzebna bateria LiFePO4 1500 mAh', child: Text('potrzebna bateria LiFePO4 1500 mAh')),
                        PopupMenuItem(value: 'potrzebna bateria LiFePO4 1500 mAh i źródło światła', child: Text('potrzebna bateria LiFePO4 1500 mAh i źródło światła')),
                        PopupMenuItem(value: 'do wymiany 2500 mAh NiMH', child: Text('do wymiany 2500 mAh NiMH')),
                        PopupMenuItem(value: 'do wymiany moduł', child: Text('do wymiany moduł')),
                        PopupMenuItem(value: 'bateria niezmieniona', child: Text('bateria niezmieniona')),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    ElevatedButton.icon(
                      onPressed: _saving ? null : () => _takePhoto(isModule: false),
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
      ],
    ),
    );
  }

  void _confirmSuggestedModel() {
    if (_mapSuggestedModel.trim().isEmpty) return;
    _markDirty(() {
      _modelCtrl.text = _mapSuggestedModel;
      _isModelUnverified = false;
      _applyTypicalBatteryForConfirmedModel(_mapSuggestedModel);
      _applyTypicalBatteryForConfirmedModel(_mapSuggestedModel);
      _applyTypicalBatteryForConfirmedModel(_mapSuggestedModel);
      if (_batCapCtrl.text.trim().isEmpty && _estimatedModelBattery.isNotEmpty) {
        _batCapCtrl.text = _estimatedModelBattery;
        if (_batTechCtrl.text.trim().isEmpty && _estimatedModelBattery == '8000mAh') {
          _batTechCtrl.text = 'NiMH';
        }
      }
    });
  }



  void _applyTypicalBatteryForConfirmedModel(String modelText) {
    final baseCode = StatisticsScreen.normalizeLegendBaseCode(modelText);
    if (baseCode.isEmpty) return;
    final analysis = StatisticsScreen.analyzeModelBatteryConsistency(widget.allStatuses.values);
    final typicalCap = analysis.dominantCapByModel[baseCode] ?? '';
    if (typicalCap.isNotEmpty && _batCapCtrl.text.trim().isEmpty) {
      _batCapCtrl.text = typicalCap;
    }
    if (_batTechCtrl.text.trim().isEmpty) {
      final Map<String, int> techCounts = {};
      for (final s in widget.allStatuses.values) {
        if (s.isDeleted || !s.hasBattery) continue;
        if (StatisticsScreen.normalizeLegendBaseCode(s.lampModel) != baseCode) continue;
        final t = StatisticsScreen.extractBatteryTech(s);
        techCounts[t] = (techCounts[t] ?? 0) + 1;
      }
      if (techCounts.isNotEmpty) {
        final bestTech = techCounts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
        _batTechCtrl.text = bestTech;
      } else {
        _batTechCtrl.text = 'NiMH';
      }
    }
  }

  Widget _buildBatteryModelMismatchBanner() {
    if (!_hasBattery) return const SizedBox.shrink();
    final cap = AwexModelCatalog.normalizeBatteryToMah(_batCapCtrl.text);
    final currentBase = StatisticsScreen.normalizeLegendBaseCode(_modelCtrl.text);
    if (cap.isEmpty || currentBase.isEmpty) return const SizedBox.shrink();
    if (_commentCtrl.text.toLowerCase().contains('wyjątek rodzaju baterii')) {
      return const SizedBox.shrink();
    }

    final analysis = StatisticsScreen.analyzeModelBatteryConsistency(widget.allStatuses.values);
    final matchingCodes = analysis.matchingModelsByCap[cap] ?? const <String>[];
    if (matchingCodes.isEmpty || matchingCodes.contains(currentBase)) {
      return const SizedBox.shrink();
    }

    final bestCode = matchingCodes.first;
    final bestDisplay = AwexModelCatalog.toPrefixedDisplay(bestCode);

    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.red.shade50,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.red.shade400, width: 1.4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.red.shade800, size: 18),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Niezgodność: bateria $cap nie pasuje do modelu $currentBase (w bazie dla $cap: ${matchingCodes.join(", ")}).',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Colors.red.shade900),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            isExpanded: true,
            value: null,
            decoration: const InputDecoration(
              labelText: 'Wybierz model pasujący do tej baterii',
              border: OutlineInputBorder(),
              isDense: true,
              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            ),
            items: matchingCodes
                .map((c) => DropdownMenuItem<String>(
                      value: c,
                      child: Text(
                        AwexModelCatalog.toPrefixedDisplay(c),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ))
                .toList(),
            onChanged: (pickedCode) {
              if (pickedCode == null) return;
              _markDirty(() {
                _modelCtrl.text = AwexModelCatalog.toPrefixedDisplay(pickedCode);
                _isModelUnverified = false;
              });
            },
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.green.shade700,
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () {
                  _markDirty(() {
                    _modelCtrl.text = bestDisplay;
                    _isModelUnverified = false;
                  });
                },
                icon: const Icon(Icons.auto_fix_high, size: 16),
                label: Text('Zamień na $bestCode', style: const TextStyle(fontSize: 12)),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.red.shade900,
                  side: BorderSide(color: Colors.red.shade400),
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () {
                  _markDirty(() {
                    final curCom = _commentCtrl.text.trim();
                    _commentCtrl.text = curCom.isEmpty
                        ? 'wyjątek rodzaju baterii'
                        : '$curCom; wyjątek rodzaju baterii';
                    _isModelUnverified = false;
                  });
                },
                icon: const Icon(Icons.verified_user_outlined, size: 16),
                label: const Text('Zaakceptuj wyjątek', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  ({String baseSymbol, String displayLabel}) _parseLegendSymbol(String rawText) {
    final upper = rawText.trim().toUpperCase();
    if (upper.isEmpty) return (baseSymbol: '', displayLabel: '');
    final symMatch = RegExp(r'(?:^|[_\s\-\(])(Q1|Q2|Q5|Q6|R1|H1|H3|P2|P4|Y2|Y3|Y4)(?=$|[_\s\-\+\)])').firstMatch(upper);
    final base = symMatch?.group(1) ?? '';
    final hasU = RegExp(r'\+U\b').hasMatch(upper);
    final hasHtr = RegExp(r'\+HTR20?\b').hasMatch(upper);
    if (base.isEmpty) {
      if (hasU && hasHtr) return (baseSymbol: '+U', displayLabel: '+U+HTR20');
      if (hasU) return (baseSymbol: '+U', displayLabel: '+U');
      if (hasHtr) return (baseSymbol: '+HTR20', displayLabel: '+HTR20');
      return (baseSymbol: '', displayLabel: '');
    }
    final extras = <String>[if (hasU) '+U', if (hasHtr) '+HTR20'].join();
    return (baseSymbol: base, displayLabel: '$base$extras');
  }

  Widget _buildHeaderModelBadge() {
    final activeText = _modelCtrl.text.trim().isNotEmpty ? _modelCtrl.text.trim() : _mapSuggestedModel.trim();
    final parsed = _parseLegendSymbol(activeText);
    final bool isEmptyModel = parsed.displayLabel.isEmpty;
    final bool showRedBorder = isEmptyModel || _isModelUnverified;
    final bool canTapConfirm = !isEmptyModel && _isModelUnverified && _mapSuggestedModel.trim().isNotEmpty;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: canTapConfirm ? _confirmSuggestedModel : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        constraints: const BoxConstraints(minWidth: 58, minHeight: 50),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: isEmptyModel ? Colors.grey.shade100 : (showRedBorder ? Colors.red.shade50 : Colors.grey.shade100),
          borderRadius: BorderRadius.circular(8),
          border: showRedBorder ? Border.all(color: Colors.red.shade600, width: 1.5) : null,
        ),
        child: isEmptyModel
            ? Column(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.help_outline, size: 22, color: Colors.grey.shade500), const SizedBox(height: 2), Text('?', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Colors.grey.shade600))])
            : Column(mainAxisSize: MainAxisSize.min, children: [SizedBox(width: 38, height: 22, child: CustomPaint(painter: _LegendSymbolPainter(parsed.baseSymbol))), const SizedBox(height: 2), Text(parsed.displayLabel, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Colors.black87))]),
      ),
    );
}

}

class _StrikeCrossPainter extends CustomPainter {
  final Color color;

  const _StrikeCrossPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;

    const double pad = 3.0;
    canvas.drawLine(
      const Offset(pad, pad),
      Offset(size.width - pad, size.height - pad),
      paint,
    );
    canvas.drawLine(
      Offset(pad, size.height - pad),
      Offset(size.width - pad, pad),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _StrikeCrossPainter oldDelegate) => oldDelegate.color != color;


}

class _LegendSymbolPainter extends CustomPainter {
  final String symbol;
  const _LegendSymbolPainter(this.symbol);
  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2; final cy = size.height / 2;
    const magenta = Color(0xFFD900D9); const green = Color(0xFF10D850);
    final fillMagenta = Paint()..color = magenta..style = PaintingStyle.fill;
    final strokeMagenta = Paint()..color = magenta..style = PaintingStyle.stroke..strokeWidth = 1.6;
    final arrowPaint = Paint()..color = Colors.black87..style = PaintingStyle.stroke..strokeWidth = 1.3..strokeCap = StrokeCap.round;
    void drawArrowHead(Offset tip, Offset dir) { const len = 3.2; final perp = Offset(-dir.dy, dir.dx); canvas.drawLine(tip, tip - dir * len + perp * (len * 0.65), arrowPaint); canvas.drawLine(tip, tip - dir * len - perp * (len * 0.65), arrowPaint); }
    switch (symbol) {
      case 'Q1': case 'Q5': canvas.drawCircle(Offset(cx, cy), 6.2, fillMagenta); break;
      case 'Q2': canvas.drawLine(Offset(cx - 15, cy), Offset(cx + 15, cy), arrowPaint); drawArrowHead(Offset(cx - 15, cy), const Offset(-1, 0)); drawArrowHead(Offset(cx + 15, cy), const Offset(1, 0)); canvas.drawCircle(Offset(cx, cy), 5.6, fillMagenta); break;
      case 'Q6': canvas.drawLine(Offset(cx - 14, cy), Offset(cx + 14, cy), arrowPaint); canvas.drawLine(Offset(cx, cy - 10), Offset(cx, cy + 10), arrowPaint); drawArrowHead(Offset(cx - 14, cy), const Offset(-1, 0)); drawArrowHead(Offset(cx + 14, cy), const Offset(1, 0)); drawArrowHead(Offset(cx, cy - 10), const Offset(0, -1)); drawArrowHead(Offset(cx, cy + 10), const Offset(0, 1)); canvas.drawCircle(Offset(cx, cy), 5.2, fillMagenta); break;
      case 'R1': canvas.drawArc(Rect.fromCircle(center: Offset(cx, cy), radius: 6.2), 0.55, 5.18, true, fillMagenta); break;
      case 'H1': canvas.drawRect(Rect.fromCenter(center: Offset(cx, cy), width: 20, height: 11), strokeMagenta); canvas.drawLine(Offset(cx - 6.5, cy), Offset(cx + 6.5, cy), strokeMagenta); break;
      case 'H3': canvas.drawRect(Rect.fromCenter(center: Offset(cx, cy), width: 20, height: 11), strokeMagenta); canvas.drawCircle(Offset(cx - 5, cy), 1.3, fillMagenta); canvas.drawCircle(Offset(cx, cy), 1.3, fillMagenta); canvas.drawCircle(Offset(cx + 5, cy), 1.3, fillMagenta); break;
      case 'P2': canvas.drawRect(Rect.fromCenter(center: Offset(cx, cy), width: 20, height: 11), strokeMagenta); canvas.drawLine(Offset(cx - 10, cy), Offset(cx + 10, cy), strokeMagenta); break;
      case 'P4': final path = Path()..moveTo(cx - 6.5, cy - 6)..lineTo(cx + 6.5, cy - 6)..lineTo(cx + 8.5, cy + 6)..lineTo(cx - 8.5, cy + 6)..close(); canvas.drawPath(path, strokeMagenta); canvas.drawLine(Offset(cx - 3, cy - 6), Offset(cx - 3.8, cy + 6), strokeMagenta); canvas.drawLine(Offset(cx, cy - 6), Offset(cx, cy + 6), strokeMagenta); canvas.drawLine(Offset(cx + 3, cy - 6), Offset(cx + 3.8, cy + 6), strokeMagenta); break;
      case 'Y2': case 'Y3': case 'Y4': final fillGreen = Paint()..color = green..style = PaintingStyle.fill; final whitePaint = Paint()..color = Colors.white..style = PaintingStyle.fill; canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(cx, cy), width: 22, height: 13), const Radius.circular(1.5)), fillGreen); canvas.drawRect(Rect.fromLTWH(cx - 4, cy - 4.5, 8, 9), whitePaint); if (symbol == 'Y2' || symbol == 'Y4') { canvas.drawLine(Offset(cx - 15, cy), Offset(cx - 11.5, cy), arrowPaint); drawArrowHead(Offset(cx - 15, cy), const Offset(-1, 0)); } if (symbol == 'Y3' || symbol == 'Y4') { canvas.drawLine(Offset(cx + 11.5, cy), Offset(cx + 15, cy), arrowPaint); drawArrowHead(Offset(cx + 15, cy), const Offset(1, 0)); } break;
      default: canvas.drawLine(Offset(cx - 5, cy), Offset(cx + 5, cy), strokeMagenta); canvas.drawLine(Offset(cx, cy - 5), Offset(cx, cy + 5), strokeMagenta); break;
    }
  }
  @override
  bool shouldRepaint(covariant _LegendSymbolPainter oldDelegate) => oldDelegate.symbol != symbol;
}
