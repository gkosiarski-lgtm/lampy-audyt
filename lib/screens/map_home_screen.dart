import 'statistics_screen.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/duplicates.dart';
import '../models/lamp_record.dart';
import '../services/google_sync_service.dart';
import '../services/id_utils.dart';
import '../services/local_db.dart';
import '../widgets/lamp_action_sheet.dart';
import 'scanner_screen.dart';
import 'settings_screen.dart';

class MapHomeScreen extends StatefulWidget {
  const MapHomeScreen({super.key});

  @override
  State<MapHomeScreen> createState() => _MapHomeScreenState();
}

class _MapHomeScreenState extends State<MapHomeScreen> with WidgetsBindingObserver {
  List<String> _pdfNames = [];
  String _selectedPdf = '';
  String? _selectedPdfFilePath;
  int _selectedPage = 0;

  List<LampPin> _pagePins = [];
  LampStatusMap _statuses = {};
  Map<String, LampStatus> _pinStatusCache = {};
  int _pendingSyncCount = 0;
  bool _isSyncing = false;

  bool _deleteMode = false;
  bool _diagEnabled = false;
  double _visualOffsetX = 0.0;
  double _visualOffsetY = 0.0;
  String _lampMask = IdUtils.defaultLampMask;
  final TextEditingController _searchCtrl = TextEditingController();

  int? _lastHighlightedPinId;
  String? _lastHighlightedId;
  List<LampPin> _conflictPins = const [];
  bool _isBatchReviewMode = false;
  String? _conflictQueryId;
  int _conflictIndex = 0;
  int? _conflictSheetCount;
  LampPin? _pendingVerifyPin;
  String? _pendingVerifyScannedId;
  LampPin? _activeSheetPin;
  LampPin? _pendingZoomAfterPdfLoad;
  bool _isSheetOpen = false;
  ({
    double tapX,
    double tapY,
    int pageIndex,
    double pageW,
    double pageH,
    String formattedId,
    String number,
    List<LampStatus> same,
  })? _pendingDuplicateChoice;
  String? _diagInfo;
  String? _pendingRelocateBaseId;
  LampPin? _pendingRelocatePin;
  ({String bannerText, List<LampPin> candidates, LampStatus targetStatus, List<LampStatus> remainingRows, bool isSingleLampMultiView})? _pendingMapPinPick;
  String? _pendingNewLampIdToPlace;
  ({double x, double y, int pageIndex, double pageW, double pageH, String id, bool asNew})? _pendingAddSpot;
  ({double x, double y, int pageIndex, double pageW, double pageH, String id, bool asNew})? _peekAddDraft;
  final TextEditingController _quickAddIdCtrl = TextEditingController();
  bool _quickAddBusy = false;

  List<LampPin> _dupQueue = [];
  int _dupIndex = 0;
  final List<LampPin> _dupGoodPins = [];
  final List<LampPin> _dupBadPins = [];
  bool _dupSummaryOpen = false;
  bool _awaitingNewLocForRejectedDup = false;
  String? _dupOriginalBaseId;
  String? _dupNewActualId;

  final PdfViewerController _pdfController = PdfViewerController();
  double _currentZoom = 1.0;

  bool _autoPullInFlight = false;
  Timer? _syncTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pdfController.addListener(_onPdfCameraChanged);
    LocalDb.instance.runDailySnapshotIfNeeded().catchError((_) {});
    _reloadAll().then((_) => _autoSyncWhenOnline());
    _startSyncTimer();
  }

  void _startSyncTimer() {
    _syncTimer?.cancel();
    _syncTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted) return;
      _autoSyncWhenOnline();
    });
  }

  void _stopSyncTimer() {
    _syncTimer?.cancel();
    _syncTimer = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && !_isSheetOpen) {
      _startSyncTimer();
      _autoSyncWhenOnline();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _stopSyncTimer();
    }
  }

  Future<void> _autoSyncWhenOnline() async {
    if (_autoPullInFlight || !mounted) return;
    _autoPullInFlight = true;
    try {
      await LocalDb.instance.runDailySnapshotIfNeeded().catchError((_) {});
      final prefs = await SharedPreferences.getInstance();
      final sheetId = prefs.getString('base_excel_id')?.trim() ?? '';
      if (sheetId.isEmpty) return;

      final connList = await Connectivity().checkConnectivity();
      final hasNet = connList.any((c) => c != ConnectivityResult.none);
      if (!hasNet) return;

      final pending = await LocalDb.instance.getPendingCount();
      if (pending > 0) {
        try {
          await GoogleSyncService.instance.flushOfflineQueue();
          if (mounted) await _reloadAll();
        } catch (e, st) {
          await GoogleSyncService.saveLastError('Auto-sync: $e\n$st');
        }
      }

      if (mounted) {
        final pulled = await GoogleSyncService.instance.pullSheetStateToLocal(onlyIfChanged: true);
        if (mounted && pulled.isNotEmpty) {
          await _reloadAll();
        }
      }
      await _askConflicts();
      final waiting = await LocalDb.instance.getPendingCount();
      if (waiting > 0 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Uwaga: $waiting zmian czeka na wysłanie do arkusza.')),
        );
      }
    } catch (_) {
      // Cichy fallback w tle — nie przerywamy pracy w terenie
    } finally {
      _autoPullInFlight = false;
    }
  }


  void _onPdfCameraChanged() {
    if (!_pdfController.isReady) return;
    final z = _pdfController.currentZoom;
    if ((z - _currentZoom).abs() > 0.35 && mounted) {
      setState(() => _currentZoom = z);
    }
  }

  @override
  void dispose() {
    _stopSyncTimer();
    WidgetsBinding.instance.removeObserver(this);
    _pdfController.removeListener(_onPdfCameraChanged);
    _searchCtrl.dispose();
    _quickAddIdCtrl.dispose();
    super.dispose();
  }

  double _manualPinHalfWidth(String idText, {double fallback = 10.0}) {
    final len = idText.trim().length;
    if (len <= 0) return fallback;
    return (len * 2.2).clamp(fallback, 46.0);
  }

  String _pinKey(LampPin pin) {
    return '${pin.id ?? -1}|${pin.rawId.toLowerCase()}|${pin.centerX.toStringAsFixed(1)}|${pin.centerY.toStringAsFixed(1)}';
  }

  bool _isSamePin(LampPin a, LampPin b) {
    if (a.id != null && b.id != null && a.id == b.id) return true;
    return (a.centerX - b.centerX).abs() < 0.5 &&
        (a.centerY - b.centerY).abs() < 0.5 &&
        a.pdfName == b.pdfName &&
        a.pageIndex == b.pageIndex;
  }

  Map<String, LampStatus> _buildPinStatusCache(List<LampPin> pins, List<LampStatus> allStatuses) {
    final Map<String, LampStatus> cache = {};
    if (pins.isEmpty || allStatuses.isEmpty) return cache;

    final Map<String, List<LampStatus>> byBaseId = {};
    final Map<String, List<LampStatus>> byActualId = {};
    for (final st in allStatuses) {
      final b = IdUtils.normalizeRaw(st.baseId).toLowerCase();
      if (b.isNotEmpty) {
        byBaseId.putIfAbsent(b, () => []).add(st);
      }
      if (st.actualId.trim().isNotEmpty && st.actualId.trim().toLowerCase() != 'brak') {
        final a = IdUtils.normalizeRaw(st.actualId).toLowerCase();
        if (a.isNotEmpty) {
          byActualId.putIfAbsent(a, () => []).add(st);
        }
      }
    }

    for (final pin in pins) {
      final normRaw = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
      final normCur = IdUtils.normalizeRaw(pin.currentId).toLowerCase();

      // Pinezka z IDL dostaje wyłącznie status tego IDL.
      if (pin.idl.trim().isNotEmpty) {
        for (final st in allStatuses) {
          if (st.idl.trim() == pin.idl.trim()) {
            cache[_pinKey(pin)] = st;
            break;
          }
        }
        continue;
      }

      final List<LampStatus> baseMatches = [
        ...?byBaseId[normRaw],
        if (normCur.isNotEmpty && normCur != normRaw) ...?byBaseId[normCur],
      ];
      List<LampStatus> candidates = baseMatches;
      if (candidates.isEmpty) {
        final actualMatches = [
          ...?byActualId[normRaw],
          if (normCur.isNotEmpty && normCur != normRaw) ...?byActualId[normCur],
        ];
        candidates = actualMatches.where((st) {
          if (st.pdfName.isNotEmpty && st.pdfName.toLowerCase() != pin.pdfName.toLowerCase()) {
            return false;
          }
          if (st.pinX != null && st.pinY != null) {
            final d = sqrt(pow(st.pinX! - pin.centerX, 2) + pow(st.pinY! - pin.centerY, 2));
            return d < 40.0;
          }
          return true;
        }).toList();
      }
      if (candidates.isEmpty) continue;

      if (candidates.length == 1) {
        cache[_pinKey(pin)] = candidates.first;
        continue;
      }

      LampStatus? best;
      double bestScore = double.infinity;
      for (final st in candidates) {
        double score = 0.0;
        if (st.pdfName.isNotEmpty) {
          score += (st.pdfName.toLowerCase() == pin.pdfName.toLowerCase()) ? 0.0 : 5000.0;
        }
        final pts = GoogleSyncService.parseAllPdfCoords(st.coordsRaw);
        if (pts.isNotEmpty) {
          double minPtDist = double.infinity;
          for (final pt in pts) {
            final d = sqrt(pow(pt.x - pin.centerX, 2) + pow(pt.y - pin.centerY, 2));
            if (d < minPtDist) minPtDist = d;
          }
          score += minPtDist;
        } else if (st.pinX != null && st.pinY != null) {
          score += sqrt(pow(st.pinX! - pin.centerX, 2) + pow(st.pinY! - pin.centerY, 2));
        } else {
          score += 500.0;
        }
        if (score < bestScore) {
          bestScore = score;
          best = st;
        }
      }
      if (best != null) {
        cache[_pinKey(pin)] = best;
      }
    }

    return cache;
  }

  LampStatus? _resolveStatusForPin(LampPin pin) {
    final cached = _pinStatusCache[_pinKey(pin)];
    if (cached != null) return cached;
    if (pin.idl.trim().isNotEmpty) return _statuses['idl:${pin.idl.trim().toLowerCase()}'];
    if (pin.isManualPin && pin.rawId.toLowerCase().startsWith('brak-nowa')) {
      return null;
    }
    return _statuses[pin.rawId.toLowerCase()] ??
        (pin.currentId.isNotEmpty ? _statuses[pin.currentId.toLowerCase()] : null);
  }

  PdfPage? _findControllerPage(int pageIndex) {
    if (!_pdfController.isReady) return null;
    // ignore: deprecated_member_use
    return _pdfController.pages.where((pg) => pg.pageNumber == pageIndex + 1).firstOrNull;
  }

  String _buildDiagText(LampPin pin) {
    final page = _findControllerPage(pin.pageIndex);
    final pdfW = page?.width;
    final pdfH = page?.height;
    final cx = pin.centerX;
    final cy = pin.centerY;
    final ratioW = (pdfW != null && pin.pageWidth > 0) ? (pdfW / pin.pageWidth) : null;
    final ratioH = (pdfH != null && pin.pageHeight > 0) ? (pdfH / pin.pageHeight) : null;

    return 'AP=${pin.rawId}${pin.currentId.isNotEmpty ? " -> ${pin.currentId}" : ""} (man=${pin.isManualPin}) | '
        'środek=(${cx.toStringAsFixed(1)}, ${cy.toStringAsFixed(1)}) | '
        'box=(${pin.x0.toStringAsFixed(1)}, ${pin.y0.toStringAsFixed(1)}, ${pin.x1.toStringAsFixed(1)}, ${pin.y1.toStringAsFixed(1)}) | '
        'db=${pin.pageWidth.toStringAsFixed(0)}x${pin.pageHeight.toStringAsFixed(0)} | '
        'pdf=${pdfW?.toStringAsFixed(0) ?? "?"}x${pdfH?.toStringAsFixed(0) ?? "?"} | '
        'skala=${ratioW?.toStringAsFixed(3) ?? "?"}x${ratioH?.toStringAsFixed(3) ?? "?"}';
  }

  void _stepZoom(double factor) {
    if (!_pdfController.isReady) return;
    final current = _pdfController.currentZoom;
    final target = (current * factor).clamp(0.5, 24.0);
    final actualFactor = target / current;
    if ((actualFactor - 1.0).abs() < 0.001) return;

    final view = _pdfController.viewSize;
    final pivot = Offset(view.width / 2.0, view.height / 2.0);
    final nextMatrix = Matrix4.identity()
      ..translate(pivot.dx, pivot.dy)
      ..scale(actualFactor)
      ..translate(-pivot.dx, -pivot.dy)
      ..multiply(_pdfController.value);

    _pdfController.goTo(nextMatrix);
    setState(() => _currentZoom = target);
  }

  double _pinBoxWidth(LampPin pin) => max((pin.x1 - pin.x0).abs(), 1.0);
  double _pinBoxHeight(LampPin pin) => max((pin.y1 - pin.y0).abs(), 1.0);
  double _pinBoxArea(LampPin pin) => _pinBoxWidth(pin) * _pinBoxHeight(pin);

    bool _isClearlyOversizedNoisePin(LampPin pin, double medianArea, double medianH) {
    if (pin.isManualPin) return false;
    final w = _pinBoxWidth(pin);
    final h = _pinBoxHeight(pin);
    final area = _pinBoxArea(pin);
    final shortSide = min(w, h);
    final longSide = max(w, h);
    if (shortSide > 42.0 || longSide > 165.0) return true;
    if (medianH > 0 && shortSide > medianH * 2.4) return true;
    if (medianArea > 0 && area > medianArea * 6.0) return true;
    return false;
  }

  bool _shouldKeepCandidatePin(LampPin candidate, LampPin existing) {
    final candArea = _pinBoxArea(candidate);
    final existArea = _pinBoxArea(existing);
    final bool candOversized = candArea > existArea * 2.2;
    final bool existOversized = existArea > candArea * 2.2;

    if (candOversized && !existOversized) return false;
    if (existOversized && !candOversized) return true;
    if (candidate.isManualPin && !existing.isManualPin) return true;
    if (!candidate.isManualPin && existing.isManualPin) return false;
    return candArea < existArea;
  }

 List<LampPin> _deduplicatePins(List<LampPin> rawPins, {List<LampStatus>? statuses}) {
    if (rawPins.isEmpty) return const [];

    final statusList = statuses ?? _statuses.values.toList();
    final autoPins = rawPins.where((p) => !p.isManualPin).toList();
    final areas = autoPins.where((p) => _pinBoxArea(p) > 0).map(_pinBoxArea).toList()..sort();
    final heights = autoPins.where((p) => _pinBoxHeight(p) > 0).map(_pinBoxHeight).toList()..sort();

    final double medianArea = areas.isEmpty ? 0.0 : areas[areas.length ~/ 2];
    final double medianH = heights.isEmpty ? 0.0 : heights[heights.length ~/ 2];

    final filtered = rawPins.where((p) {
      if (_isClearlyOversizedNoisePin(p, medianArea, medianH)) return false;
      if (!p.isManualPin && isFieldReplaced(p, statusList)) return false;
      return true;
    }).toList();

    final List<LampPin> result = [];
    for (final pin in filtered) {
      final normId = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
      int? matchedIdx;

      for (int i = 0; i < result.length; i++) {
        final existing = result[i];
        final existingNorm = IdUtils.normalizeRaw(existing.rawId).toLowerCase();
        final dist = pinDistance(pin, existing);

        final bool sameId = normId.isNotEmpty && normId == existingNorm;
        final bool bothDistinctManual = pin.isManualPin &&
            existing.isManualPin &&
            pin.id != null &&
            existing.id != null &&
            pin.id != existing.id;
        final bool otherIdl =
            pin.idl.isNotEmpty && existing.idl.isNotEmpty && pin.idl != existing.idl;
        if (otherIdl) continue;

        final bool samePage = pin.pageIndex == existing.pageIndex;
        if (sameId && samePage && dist < 45.0 && !bothDistinctManual) {
          matchedIdx = i;
          break;
        }
        if (samePage && dist < 10.0 && (sameId || normId.isEmpty || existingNorm.isEmpty)) {
          matchedIdx = i;
          break;
        }
      }

      if (matchedIdx == null) {
        result.add(pin);
      } else {
        final existing = result[matchedIdx];
        if (_shouldKeepCandidatePin(pin, existing)) {
          result[matchedIdx] = pin;
        }
      }
    }

    final byId = <String, LampPin>{};
    final out = <LampPin>[];
    for (final pin in result) {
      final norm = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
      final isBrakNew = norm.startsWith('brak-nowa') || norm == 'brak';
      if (norm.isEmpty || isBrakNew || pin.isManualPin) {
        out.add(pin);
        continue;
      }

      final prev = byId[norm];
      if (prev == null) {
        byId[norm] = pin;
        out.add(pin);
      } else if (prev.isManualPin) {
        out.add(pin);
      } else if (shouldSuppressDuplicateDialog(prev, pin)) {
        // Punkt 2: bliskie trafienia z indeksowania PDF na tym samym planie
        // nie są konfliktem do okna wyboru — zachowujemy oba, aktualizując
        // tylko "lepszy" wpis w byId.
        out.add(pin);
        if (_shouldKeepCandidatePin(pin, prev)) {
          byId[norm] = pin;
        }
      } else {
        // Różne miejsca / plany: nie nadpisuj w miejscu poprzedniego wpisu.
        out.add(pin);
      }
    }
    return out;
  }
  String _normalizePdfKey(String name) {
    var base = p.basename(name.trim()).toLowerCase();
    if (base.endsWith('.pdf')) {
      base = base.substring(0, base.length - 4);
    }
    base = base.replaceAll(RegExp(r'\s*\(\d+\)\s*$'), '');
    base = base.replaceAll(RegExp(r'[\+\-]\s*wszystkie\s+zmiany.*$'), '');
    base = base.replaceAll(RegExp(r'\.+'), '.');
    base = base.replaceAll(RegExp(r'\s+'), ' ').trim();
    while (base.endsWith('.')) {
      base = base.substring(0, base.length - 1).trim();
    }
    return base;
  }

  Future<String?> _findExistingPdfFile(String pdfName) async {
    final cleanName = p.basename(pdfName.trim());
    if (cleanName.isEmpty) return null;
    final appDir = await getApplicationDocumentsDirectory();

    final primary = File(p.join(appDir.path, 'rzuty_pdf', cleanName));
    if (primary.existsSync()) return primary.path;

    final legacyPdfs = File(p.join(appDir.path, 'pdfs', cleanName));
    if (legacyPdfs.existsSync()) {
      final targetDir = Directory(p.join(appDir.path, 'rzuty_pdf'));
      if (!targetDir.existsSync()) {
        targetDir.createSync(recursive: true);
      }
      final migrated = await legacyPdfs.copy(p.join(targetDir.path, cleanName));
      return migrated.path;
    }

    final rootFile = File(p.join(appDir.path, cleanName));
    if (rootFile.existsSync()) return rootFile.path;

    return null;
  }

  Future<void> _reloadAll() async {
    final Matrix4? savedMatrix = _pdfController.isReady ? _pdfController.value.clone() : null;
    await LocalDb.instance.ensurePinsFromStatuses();
    final prefs = await SharedPreferences.getInstance();
    final diagPref = prefs.getBool('diag_coords_enabled') ?? false;
    _visualOffsetX = prefs.getDouble('pdf_offset_x') ?? 0.0;
    _visualOffsetY = prefs.getDouble('pdf_offset_y') ?? 0.0;
    final maskPref = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
    final appDir = await getApplicationDocumentsDirectory();
    final diskFiles = <String, String>{};
    for (final folder in ['rzuty_pdf', 'pdfs']) {
      final dir = Directory(p.join(appDir.path, folder));
      if (dir.existsSync()) {
        for (final entity in dir.listSync()) {
          if (entity is File && entity.path.toLowerCase().endsWith('.pdf')) {
            final clean = p.basename(entity.path);
            final key = _normalizePdfKey(clean);
            diskFiles.putIfAbsent(key, () => clean);
          }
        }
      }
    }

    final pinCountsByName = <String, int>{};
    final allPins = await LocalDb.instance.getAllPins();
    for (final pin in allPins) {
      final clean = p.basename(pin.pdfName.trim());
      if (clean.isNotEmpty) {
        pinCountsByName[clean] = (pinCountsByName[clean] ?? 0) + 1;
      }
    }

    final prefNames = (prefs.getStringList('loaded_pdfs') ?? const <String>[])
        .map((n) => p.basename(n.trim()))
        .where((n) => n.isNotEmpty)
        .toList();

    final chosenByKey = <String, String>{};
    void considerName(String name, {required bool fromDisk}) {
      if (name.isEmpty || !name.toLowerCase().endsWith('.pdf') || name.toLowerCase().contains('wydrukowane')) return;
      final key = _normalizePdfKey(name);
      final current = chosenByKey[key];
      if (current == null) {
        chosenByKey[key] = name;
        return;
      }
      final currentPins = pinCountsByName[current] ?? 0;
      final candidatePins = pinCountsByName[name] ?? 0;
      if (candidatePins > currentPins) {
        chosenByKey[key] = name;
      } else if (candidatePins == currentPins && fromDisk && !current.contains('(')) {
        chosenByKey[key] = name;
      }
    }

    for (final entry in diskFiles.entries) {
      considerName(entry.value, fromDisk: true);
    }
    for (final n in prefNames) {
      final key = _normalizePdfKey(n);
      if (diskFiles.containsKey(key) || (pinCountsByName[n] ?? 0) > 0) {
        considerName(n, fromDisk: false);
      }
    }
    

    final pdfs = chosenByKey.values.toList()..sort();
    await prefs.setStringList('loaded_pdfs', pdfs);

    final statusesMap = await LocalDb.instance.getAllStatusesMap();
    final allStatusesList = statusesMap.values.toList();
    final pending = await LocalDb.instance.getPendingCount();

    final selectedPdfNext = pdfs.isEmpty
        ? ''
        : (_selectedPdf.isEmpty || !pdfs.contains(_selectedPdf) ? pdfs.first : _selectedPdf);

    List<LampPin> pagePinsNext = [];
    String? resolvedPathNext;
    if (selectedPdfNext.isNotEmpty) {
      final rawPins = await LocalDb.instance.getPinsForPage(selectedPdfNext, _selectedPage);
      pagePinsNext = _deduplicatePins(rawPins, statuses: allStatusesList);
      resolvedPathNext = await _findExistingPdfFile(selectedPdfNext);
    }

    final pinCacheNext = _buildPinStatusCache(pagePinsNext, allStatusesList);

    if (!mounted) return;
    setState(() {
      _diagEnabled = diagPref;
      _lampMask = maskPref;
      if (!_diagEnabled) _diagInfo = null;
      _pdfNames = pdfs;
      _selectedPdf = selectedPdfNext;
      _selectedPdfFilePath = resolvedPathNext;
      _pagePins = pagePinsNext;
      _statuses = statusesMap;
      _pinStatusCache = pinCacheNext;
      _pendingSyncCount = pending;
    });
    if (savedMatrix != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pdfController.isReady) {
          _pdfController.value = savedMatrix;
        }
      });
    }
  }

  Future<void> _loadPdfPageData(String pdfName, int pageIndex) async {
    final rawPins = await LocalDb.instance.getPinsForPage(pdfName, pageIndex);
    final allStatuses = _statuses.values.toList();
    final pins = _deduplicatePins(rawPins, statuses: allStatuses);
    final resolvedPath = await _findExistingPdfFile(pdfName);
    final pinCache = _buildPinStatusCache(pins, allStatuses);

    if (!mounted) return;
    setState(() {
      _pagePins = pins;
      _selectedPdfFilePath = resolvedPath;
      _pinStatusCache = pinCache;
    });
  }

  void _zoomToPin(LampPin pin) {
    if (!_pdfController.isReady) return;
    final page = _findControllerPage(pin.pageIndex);
    if (page == null) return;

    const double margin = 60.0;
    final left = (pin.x0 - margin).clamp(0.0, page.width);
    final right = (pin.x1 + margin).clamp(0.0, page.width);
    final top = (pin.y0 - margin).clamp(0.0, page.height);
    final bottom = (pin.y1 + margin).clamp(0.0, page.height);

    final targetRect = Rect.fromLTRB(left, top, right, bottom);
    final matrix = _pdfController.calcMatrixForRect(targetRect);
    _pdfController.goTo(matrix);
  }

  void _zoomToPins(List<LampPin> pins) {
    if (pins.isEmpty) return;
    if (pins.length == 1) {
      _zoomToPin(pins.first);
      return;
    }
    if (!_pdfController.isReady) return;
    final first = pins.first;
    final page = _findControllerPage(first.pageIndex);
    if (page == null) {
      _zoomToPin(first);
      return;
    }

    double minX = min(first.x0, first.x1);
    double maxX = max(first.x0, first.x1);
    double minY = min(first.y0, first.y1);
    double maxY = max(first.y0, first.y1);
    for (final p in pins.skip(1)) {
      minX = min(minX, min(p.x0, p.x1));
      maxX = max(maxX, max(p.x0, p.x1));
      minY = min(minY, min(p.y0, p.y1));
      maxY = max(maxY, max(p.y0, p.y1));
    }

    const double margin = 90.0;
    final rect = Rect.fromLTRB(
      (minX - margin).clamp(0.0, page.width),
      (minY - margin).clamp(0.0, page.height),
      (maxX + margin).clamp(0.0, page.width),
      (maxY + margin).clamp(0.0, page.height),
    );
    _pdfController.goTo(_pdfController.calcMatrixForRect(rect));
  }

  Future<void> _locateIdOnMap(String rawQuery, {bool openSheetAfter = false}) async {
    final clean = rawQuery.trim();
    if (clean.isEmpty) return;

    final formattedId = IdUtils.formatMacId(clean, mask: _lampMask);
    final normClean = IdUtils.normalizeRaw(clean);
    List<LampPin> allMatches = await LocalDb.instance.findAllPinsByPartialId(normClean);

    final queryLabel = normClean.length >= 2 && normClean.length < 12
        ? normClean
        : formattedId;

    allMatches = _dedupPinsForConflict(allMatches);
    if (allMatches.length == 1) {
      final onlyPin = allMatches.first;
      final fullPinId = onlyPin.currentId.trim().isNotEmpty && onlyPin.currentId.trim().toLowerCase() != 'brak'
          ? onlyPin.currentId.trim()
          : onlyPin.rawId.trim();
      if (_selectedPdf != onlyPin.pdfName || _selectedPage != onlyPin.pageIndex) {
        setState(() {
          _selectedPdf = onlyPin.pdfName;
          _selectedPage = onlyPin.pageIndex;
        });
        await _loadPdfPageData(onlyPin.pdfName, onlyPin.pageIndex);
      }
      if (!mounted) return;
      setState(() {
        _lastHighlightedPinId = onlyPin.id;
        _lastHighlightedId = fullPinId;
        _pendingVerifyPin = openSheetAfter ? null : onlyPin;
        _pendingVerifyScannedId = fullPinId;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _zoomToPin(onlyPin);
      });
      if (openSheetAfter) {
        await _openLampActionSheet(onlyPin, prefilledScannedId: fullPinId);
      }
      return;
    }
    if (!openSheetAfter && allMatches.length > 1) {
      final sheetCount = normClean.length >= 10
          ? await GoogleSyncService.getSheetRowCountForId(formattedId)
          : null;
      final first = allMatches.first;
      if (_selectedPdf != first.pdfName || _selectedPage != first.pageIndex) {
        setState(() {
          _selectedPdf = first.pdfName;
          _selectedPage = first.pageIndex;
        });
        await _loadPdfPageData(first.pdfName, first.pageIndex);
      }
      setState(() {
        _conflictPins = allMatches;
        _conflictQueryId = queryLabel;
        unawaited(SharedPreferences.getInstance().then((prefs) {
          final summary = allMatches
              .map((p) => 'id=${p.id} pdf=${p.pdfName} p=${p.pageIndex} raw=${p.rawId} cur=${p.currentId} idl=${p.idl} (${p.centerX.toStringAsFixed(1)},${p.centerY.toStringAsFixed(1)})')
              .join('\n');
          prefs.setString('last_conflict_diag', 'query=$queryLabel sheetCount=$sheetCount\n$summary');
        }));
        _conflictIndex = 0;
        _conflictSheetCount = sheetCount;
        _lastHighlightedPinId = first.id;
        _lastHighlightedId = first.rawId;
        _pendingVerifyPin = null;
        _pendingVerifyScannedId = formattedId;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _zoomToPin(first);
      });
      return;
    }

    final LampPin? targetSeed = _activeSheetPin ?? _pendingVerifyPin;
    final LampPin? foundPin = allMatches.isEmpty
        ? null
        : (targetSeed != null ? _matchExactPin(targetSeed, allMatches) : allMatches.first);

    if (foundPin != null) {
      if (_selectedPdf != foundPin.pdfName || _selectedPage != foundPin.pageIndex) {
        setState(() {
          _selectedPdf = foundPin.pdfName;
          _selectedPage = foundPin.pageIndex;
        });
        await _loadPdfPageData(foundPin.pdfName, foundPin.pageIndex);
      }

      setState(() {
        _conflictPins = const [];
        _conflictQueryId = null;
        _conflictIndex = 0;
        _conflictSheetCount = null;
          _isBatchReviewMode = false;
        _lastHighlightedPinId = foundPin.id;
        _lastHighlightedId = foundPin.rawId;
        _pendingVerifyPin = openSheetAfter ? null : foundPin;
        _pendingVerifyScannedId = formattedId;
        _diagInfo = _diagEnabled ? _buildDiagText(foundPin) : null;
      });

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _diagEnabled) {
          setState(() => _diagInfo = _buildDiagText(foundPin));
        }
        _zoomToPin(foundPin);
      });

      if (openSheetAfter) {
        _activeSheetPin = foundPin;
        try {
          await _openLampActionSheet(foundPin, prefilledScannedId: formattedId);
        } finally {
          _focusExactPinAfterSheet(foundPin);
        }
      }
    } else if (!openSheetAfter) {
      if (!mounted) return;
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Nie znaleziono na planie: $formattedId'),
          content: const Text(
            'Ten numer nie występuje na żadnym załadowanym rysunku PDF.\n\n'
            'Dotknij „Dodaj i wskaż miejsce”, aby umieścić oprawę bezpośrednio na planie.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop('cancel'), child: const Text('Anuluj')),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop('new_lamp'),
              child: const Text('Dodaj i wskaż miejsce'),
            ),
          ],
        ),
      );

      if (choice == 'new_lamp') {
        setState(() {
          _pendingNewLampIdToPlace = formattedId;
          _pendingRelocateBaseId = null;
          _pendingVerifyPin = null;
          _deleteMode = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Dotknij na planie miejsca oprawy $formattedId, a następnie zatwierdź na niebieskim pasku.')),
        );
      } else if (choice == 'replace_old') {
        setState(() {
          _pendingRelocateBaseId = formattedId;
          _pendingNewLampIdToPlace = null;
          _pendingVerifyPin = null;
          _deleteMode = false;
        });
      }
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Nie znaleziono oprawy pasującej do: $clean')),
      );
    }
  }

  Future<void> _startScanFlow({bool openSheetDirect = false}) async {
    final scannedId = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ScannerScreen()),
    );
    if (scannedId == null || scannedId.trim().isEmpty) return;
    _searchCtrl.text = scannedId.trim();
    await _locateIdOnMap(scannedId.trim(), openSheetAfter: openSheetDirect);
  }

  LampPin? _hitTestPin(double tapX, double tapY, {bool manualOnly = false}) {
    final double safeZoom = _currentZoom.clamp(0.5, 24.0);
    final double pad = (16.0 / safeZoom).clamp(4.0, 24.0);
    final double maxRadius = (26.0 / safeZoom).clamp(8.0, 34.0);
    final double maxRadiusSq = maxRadius * maxRadius;

    LampPin? rectHitPin;
    double bestRectDistSq = double.infinity;

    LampPin? nearestPin;
    double bestDistSq = maxRadiusSq;

    for (final pin in _pagePins) {
      if (manualOnly && !pin.isManualPin) continue;

      final left = (pin.x0 < pin.x1 ? pin.x0 : pin.x1) - pad;
      final right = (pin.x0 > pin.x1 ? pin.x0 : pin.x1) + pad;
      final top = (pin.y0 < pin.y1 ? pin.y0 : pin.y1) - pad;
      final bottom = (pin.y0 > pin.y1 ? pin.y0 : pin.y1) + pad;

      final dx = pin.centerX - tapX;
      final dy = pin.centerY - tapY;
      final distSq = dx * dx + dy * dy;

      if (tapX >= left && tapX <= right && tapY >= top && tapY <= bottom) {
        if (distSq < bestRectDistSq) {
          bestRectDistSq = distSq;
          rectHitPin = pin;
        }
      } else if (distSq < bestDistSq) {
        bestDistSq = distSq;
        nearestPin = pin;
      }
    }

    return rectHitPin ?? nearestPin;
  }

  void _startDuplicateVerification(List<LampPin> pins, {String? newActualId}) {
    if (pins.isEmpty) return;
    setState(() {
      _dupQueue = List<LampPin>.from(pins);
      _dupIndex = 0;
      _dupGoodPins.clear();
      _dupBadPins.clear();
      _dupSummaryOpen = false;
      _awaitingNewLocForRejectedDup = false;
      _dupOriginalBaseId = pins.first.rawId;
      _dupNewActualId = newActualId;
      _lastHighlightedPinId = pins.first.id;
      _lastHighlightedId = pins.first.rawId;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _zoomToPin(pins.first));
  }

  void _cancelDuplicateVerification() {
    setState(() {
      _dupQueue = [];
      _dupIndex = 0;
      _dupGoodPins.clear();
      _dupBadPins.clear();
      _dupSummaryOpen = false;
      _awaitingNewLocForRejectedDup = false;
      _dupOriginalBaseId = null;
      _dupNewActualId = null;
    });
  }

  void _recordDupDecision({required bool isGood}) {
    if (_dupIndex >= _dupQueue.length) return;
    final current = _dupQueue[_dupIndex];
    setState(() {
      if (isGood) {
        _dupGoodPins.add(current);
      } else {
        _dupBadPins.add(current);
      }
      if (_dupIndex + 1 < _dupQueue.length) {
        _dupIndex++;
        final nextPin = _dupQueue[_dupIndex];
        _lastHighlightedPinId = nextPin.id;
        _lastHighlightedId = nextPin.rawId;
        WidgetsBinding.instance.addPostFrameCallback((_) => _zoomToPin(nextPin));
      } else {
        _dupSummaryOpen = true;
      }
    });
  }

  Future<void> _confirmDuplicateVerification() async {
    if (_dupGoodPins.isEmpty) {
      setState(() {
        _dupSummaryOpen = false;
        _awaitingNewLocForRejectedDup = true;
      });
      return;
    }

    final prefs = await SharedPreferences.getInstance();
    final author = prefs.getString('author_name') ?? '';
    final now = DateTime.now();
    final stamp = DateFormat('yyyy-MM-dd HH:mm').format(now);
    final baseId = IdUtils.formatMacId(
      _dupOriginalBaseId ?? _dupGoodPins.first.rawId,
      mask: _lampMask,
    );

    for (int i = 0; i < _dupGoodPins.length; i++) {
      final gp = _dupGoodPins[i];
      final existing = _resolveStatusForPin(gp);
      final entry = GoogleSyncService.formatShortCoordEntry(gp.pdfName, gp.centerX, gp.centerY);
      final mergedCoords = GoogleSyncService.mergeCoordEntries(existing?.coordsRaw ?? '', entry);

      final st = LampStatus(
        idl: existing?.idl ?? '',
        baseId: baseId,
        actualId: existing?.actualId ?? '',
        hasBattery: existing?.hasBattery ?? false,
        batteryCapacity: existing?.batteryCapacity ?? '',
        batteryTech: existing?.batteryTech ?? '',
        hasModule: existing?.hasModule ?? false,
        moduleSpec: existing?.moduleSpec ?? '',
        isDeleted: existing?.isDeleted ?? false,
        deletedAt: existing?.deletedAt ?? '',
        comment: existing?.comment ?? '',
        author: author,
        photoLocalPath: existing?.photoLocalPath ?? '',
        photoDriveUrl: existing?.photoDriveUrl ?? '',
        isOutOfBase: existing?.isOutOfBase ?? false,
        hasRelocatedCoords: true,
        coordsRaw: mergedCoords,
        pdfName: gp.pdfName,
        pageIndex: gp.pageIndex,
        pinX: gp.centerX,
        pinY: gp.centerY,
        updatedAt: stamp,
      );
      await LocalDb.instance.upsertStatus(st);

      await LocalDb.instance.enqueueAction(
        SyncQueueItem(
          idl: st.idl,
          baseId: baseId,
          actualId: st.actualId,
          hasBattery: st.hasBattery,
          batteryCapacity: st.batteryCapacity,
          batteryTech: st.batteryTech,
          hasModule: st.hasModule,
          moduleSpec: st.moduleSpec,
          isDeleted: st.isDeleted,
          deletedAt: st.deletedAt,
          comment: st.comment,
          author: author,
          photoLocalPath: '',
          photoFileName: '',
          photoTakenAt: stamp,
          isOutOfBase: st.isOutOfBase,
          hasRelocatedCoords: true,
          coordsEntry: entry,
          appendCoords: i > 0,
          addNewExcelRow: false,
          pdfName: gp.pdfName,
          pageIndex: gp.pageIndex,
          pinX: gp.centerX,
          pinY: gp.centerY,
          createdAt: now.toIso8601String(),
          synced: 0,
        ),
      );
    }

    _cancelDuplicateVerification();
    await _reloadAll();
    GoogleSyncService.instance.flushOfflineQueue().then((_) {
      if (mounted) _reloadAll();
    }).catchError((e, st) {
      GoogleSyncService.saveLastError('Background sync: $e\n$st');
    });
  }

  Future<void> _markPinDeletedWithTrace(LampPin pin) async {
    if (!mounted) return;
    setState(() => _deleteMode = false);
    if (!pin.isManualPin && await _resolveDuplicate(pin)) return;
    final st = _resolveStatusForPin(pin) ??
        LampStatus(idl: pin.idl, baseId: IdUtils.formatMacId(pin.rawId, mask: _lampMask));
    final stamp = DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now());
    await LocalDb.instance.strikeLamp(st, pin.pdfName, stamp);
    await _reloadAll();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Skreślono ${pin.displayId} (cofniesz w szczegółach oprawy).')),
    );
    GoogleSyncService.instance.flushOfflineQueue().then((_) {
      if (mounted) _reloadAll();
    }).catchError((e, st) {
      GoogleSyncService.saveLastError('Skreślenie: $e\n$st');
    });
  }

  Future<void> _handleLongPressOnPage(Offset localPosition, Size overlaySize, PdfPage page) async {
    final scaleX = page.width / overlaySize.width;
    final scaleY = page.height / overlaySize.height;
    final tapX = localPosition.dx * scaleX;
    final tapY = localPosition.dy * scaleY;

    final hitPin = _hitTestPin(tapX, tapY);
    if (hitPin == null) {
      if (!mounted) return;
      await _showEmptySpotAddMenu(tapX, tapY, page);
      return;
    }

    final hitStatus = _resolveStatusForPin(hitPin);
    final hitNorm = IdUtils.normalizeRaw(hitPin.rawId);
    final hitUniquePins = hitNorm.isEmpty
        ? const <LampPin>[]
        : _dedupPinsForConflict((await LocalDb.instance.getAllPins())
            .where((p) => IdUtils.normalizeRaw(p.rawId) == hitNorm || IdUtils.normalizeRaw(p.currentId) == hitNorm)
            .toList());
    final bool hasMultipleViewsOnPlan = hitUniquePins.length > 1 || (hitStatus?.coordsRaw ?? '').contains(';');

    if (!mounted) return;
      final action = await showModalBottomSheet<String>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.close, color: Colors.red),
                title: const Text('Skreśl na czerwono'),
                subtitle: Text('Oznacz ${hitPin.displayId} jako skreśloną na planie'),
                onTap: () => Navigator.of(ctx).pop('strike'),
              ),
              if (hasMultipleViewsOnPlan)
                ListTile(
                  leading: const Icon(Icons.layers_clear, color: Colors.deepOrange),
                  title: const Text('Usuń tylko ten rzut z planu (zachowaj wiersz)'),
                  subtitle: Text('Usuwa wyłącznie ten wskazany rzut ${hitPin.displayId} z mapy i arkusza, pozostawiając drugi rzut i dane w bazie'),
                  onTap: () => Navigator.of(ctx).pop('delete_manual'),
                ),
              ListTile(
                leading: const Icon(Icons.delete_forever, color: Colors.red),
                title: const Text('Usuń z mapy, bazy i wyczyść wiersz (z zachowaniem IDL)'),
                subtitle: Text(
                  'Usuwa piny i wpis ${hitPin.displayId} z lokalnej bazy oraz kolejkuje czyszczenie wiersza w arkuszu (bez kasowania IDL)',
                ),
                onTap: () => Navigator.of(ctx).pop('delete_db'),
              ),
            ],
          ),
        ),
      );
      if (action == 'strike') {
        await _markPinDeletedWithTrace(hitPin);
      } else if (action == 'delete_manual') {
        final baseIdClean = IdUtils.formatMacId(hitPin.rawId, mask: _lampMask);
        final existingSt = _resolveStatusForPin(hitPin);
        final coordEntryToRemove = (existingSt?.coordsRaw.trim().isNotEmpty == true)
            ? existingSt!.coordsRaw.trim()
            : GoogleSyncService.formatShortCoordEntry(
                hitPin.pdfName,
                hitPin.centerX,
                hitPin.centerY,
              );
        await LocalDb.instance.cancelPendingCoordUpdatesForLamp(
          baseIdClean,
          pdfName: hitPin.pdfName,
        );
        await LocalDb.instance.deleteManualPinById(hitPin.id, hitPin.rawId, hitPin.pdfName, hitPin.pageIndex);
        if (existingSt != null) {
          final updatedCoords = GoogleSyncService.removeCoordEntry(
            existingSt.coordsRaw,
            coordEntryToRemove,
            hitPin.pdfName,
            hitPin.centerX,
            hitPin.centerY,
          );
          await LocalDb.instance.upsertStatus(
            LampStatus(
              idl: existingSt.idl,
              baseId: existingSt.baseId,
              actualId: existingSt.actualId,
              lampModel: existingSt.lampModel,
              hasBattery: existingSt.hasBattery,
              batteryCapacity: existingSt.batteryCapacity,
              batteryTech: existingSt.batteryTech,
              hasModule: existingSt.hasModule,
              moduleSpec: existingSt.moduleSpec,
              isDeleted: existingSt.isDeleted,
              deletedAt: existingSt.deletedAt,
              comment: existingSt.comment,
              author: existingSt.author,
              photoLocalPath: existingSt.photoLocalPath,
              photoDriveUrl: existingSt.photoDriveUrl,
              modulePhotoLocalPath: existingSt.modulePhotoLocalPath,
              modulePhotoDriveUrl: existingSt.modulePhotoDriveUrl,
              isOutOfBase: existingSt.isOutOfBase,
              hasRelocatedCoords: GoogleSyncService.parseAllPdfCoords(updatedCoords).isNotEmpty,
              coordsRaw: updatedCoords,
              pdfName: existingSt.pdfName,
              pageIndex: existingSt.pageIndex,
              pinX: existingSt.pinX,
              pinY: existingSt.pinY,
              updatedAt: existingSt.updatedAt,
            ),
          );
        }
        final prefs = await SharedPreferences.getInstance();
        final author = prefs.getString('author_name') ?? '';
        await LocalDb.instance.enqueueAction(
          SyncQueueItem(
            idl: existingSt?.idl ?? '',
            baseId: baseIdClean,
            actualId: existingSt?.actualId ?? '',
            lampModel: existingSt?.lampModel ?? '',
            hasBattery: existingSt?.hasBattery ?? false,
            batteryCapacity: existingSt?.batteryCapacity ?? '',
            batteryTech: existingSt?.batteryTech ?? '',
            hasModule: existingSt?.hasModule ?? false,
            moduleSpec: existingSt?.moduleSpec ?? '',
            isDeleted: existingSt?.isDeleted ?? false,
            deletedAt: existingSt?.deletedAt ?? '',
            comment: '__CLEAR_COORD__:$coordEntryToRemove',
            author: author,
            photoLocalPath: '',
            photoFileName: '',
            photoTakenAt: '',
            existingPhotoDriveUrl: existingSt?.photoDriveUrl ?? '',
            modulePhotoLocalPath: '',
            modulePhotoFileName: '',
            modulePhotoTakenAt: '',
            existingModulePhotoDriveUrl: existingSt?.modulePhotoDriveUrl ?? '',
            isOutOfBase: existingSt?.isOutOfBase ?? false,
            hasRelocatedCoords: false,
            coordsEntry: '',
            appendCoords: false,
            addNewExcelRow: false,
            pdfName: hitPin.pdfName,
            pageIndex: hitPin.pageIndex,
            pinX: hitPin.centerX,
            pinY: hitPin.centerY,
            createdAt: DateTime.now().toIso8601String(),
          ),
        );
        if (_lastHighlightedPinId == hitPin.id) {
          _lastHighlightedPinId = null;
          _lastHighlightedId = null;
        }
        await _reloadAll();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Usunięto ręczny znacznik ${hitPin.displayId} i zakolejkowano czyszczenie koordynatów.')),
          );
        }
      } else if (action == 'delete_db') {
        if (!mounted) return;
        final existingSt = _resolveStatusForPin(hitPin);
        final idlVal = (existingSt?.idl ?? '').trim();
        final idlInfo = idlVal.isNotEmpty
            ? 'IDL: $idlVal'
            : 'brak przypisanego IDL (dopasowanie po numerze/wierszu)';
        final confirm = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Potwierdź trwałe usunięcie'),
            content: Text(
              'Co i skąd zostanie usunięte:\n'
              '• Mapa (${hitPin.pdfName}, str. ${hitPin.pageIndex + 1}): piny dla ${hitPin.displayId}\n'
              '• Lokalna baza (SQLite): wpis i powiązane rekordy\n'
              '• Arkusz (Google Sheets): wyczyszczenie wszystkich wartości wiersza (z zachowaniem IDL; $idlInfo)\n\n'
              'Tej operacji nie da się cofnąć.',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Anuluj')),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('Usuń i wyczyść wiersz'),
              ),
            ],
          ),
        );
        if (confirm == true) {
          final baseIdClean = IdUtils.formatMacId(hitPin.rawId, mask: _lampMask);
          final prefs = await SharedPreferences.getInstance();
          final author = prefs.getString('author_name') ?? '';
          final nowIso = DateTime.now().toIso8601String();

          await LocalDb.instance.cancelPendingCoordUpdatesForLamp(
            baseIdClean,
            pdfName: hitPin.pdfName,
            idl: existingSt?.idl ?? hitPin.idl,
          );
          await LocalDb.instance.deleteLampCompletely(
            baseId: baseIdClean,
            rawId: hitPin.rawId,
            pinId: hitPin.id,
            idl: existingSt?.idl ?? hitPin.idl,
          );
          await LocalDb.instance.enqueueAction(
            SyncQueueItem(
              idl: existingSt?.idl ?? '',
              baseId: baseIdClean,
              actualId: '',
              lampModel: '',
              hasBattery: false,
              batteryCapacity: '',
              batteryTech: '',
              hasModule: false,
              moduleSpec: '',
              isDeleted: false,
              deletedAt: '',
              comment: '__CLEAR_ROW_KEEP_IDL__',
              author: author,
              photoLocalPath: '',
              photoFileName: '',
              photoTakenAt: '',
              existingPhotoDriveUrl: '',
              modulePhotoLocalPath: '',
              modulePhotoFileName: '',
              modulePhotoTakenAt: '',
              existingModulePhotoDriveUrl: '',
              isOutOfBase: false,
              hasRelocatedCoords: false,
              coordsEntry: '',
              appendCoords: false,
              addNewExcelRow: false,
              pdfName: hitPin.pdfName,
              pageIndex: hitPin.pageIndex,
              pinX: hitPin.centerX,
              pinY: hitPin.centerY,
              createdAt: nowIso,
            ),
          );
          if (_lastHighlightedPinId == hitPin.id) {
            _lastHighlightedPinId = null;
            _lastHighlightedId = null;
          }
          await _reloadAll();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Usunięto ${hitPin.displayId} z mapy i lokalnej bazy oraz zakolejkowano czyszczenie wiersza w arkuszu (IDL zachowane).',
                ),
              ),
            );
          }
        }
      }
  }

  Future<void> _handleTapOnPage(Offset localPosition, Size overlaySize, PdfPage page) async {
    final scaleX = page.width / overlaySize.width;
    final scaleY = page.height / overlaySize.height;
    final tapX = localPosition.dx * scaleX;
    final tapY = localPosition.dy * scaleY;

    if (_deleteMode) {
      final targetPin = _hitTestPin(tapX, tapY);
      if (targetPin != null) {
        await _markPinDeletedWithTrace(targetPin);
      }
      return;
    }

    if (_dupQueue.isNotEmpty && !_dupSummaryOpen && !_awaitingNewLocForRejectedDup) {
      final activeDup = _dupQueue[_dupIndex];
      final choice = await showModalBottomSheet<String>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(
                  'Duplikat ${_dupIndex + 1}/${_dupQueue.length}: ${activeDup.rawId}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text('Rysunek: ${activeDup.pdfName}'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.check_circle, color: Colors.green),
                title: const Text('Dobra lokalizacja'),
                subtitle: const Text('Zapisuje koordynaty tego wystąpienia'),
                onTap: () => Navigator.of(ctx).pop('good'),
              ),
              ListTile(
                leading: const Icon(Icons.help_outline, color: Colors.orange),
                title: const Text('Błędna lokalizacja'),
                subtitle: const Text('Nie zapisuje koordynatów ani nie skreśla'),
                onTap: () => Navigator.of(ctx).pop('bad'),
              ),
              ListTile(
                leading: const Icon(Icons.close),
                title: const Text('Anuluj weryfikację'),
                onTap: () => Navigator.of(ctx).pop('cancel'),
              ),
            ],
          ),
        ),
      );
      if (choice == 'good') {
        _recordDupDecision(isGood: true);
      } else if (choice == 'bad') {
        _recordDupDecision(isGood: false);
      } else if (choice == 'cancel') {
        _cancelDuplicateVerification();
      }
      return;
    }

    if (_awaitingNewLocForRejectedDup) {
      final existingUnderTap = _hitTestPin(tapX, tapY);
      if (existingUnderTap != null) {
        if (!mounted) return;
        final editExisting = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Wskazano istniejącą oprawę'),
            content: Text(
              'W tym miejscu znajduje się oprawa ${existingUnderTap.displayId}'
              '${_dupOriginalBaseId != null ? " (pierwotny numer $_dupOriginalBaseId występował jako dubel)" : ""}.\n\n'
              'Czy chcesz edytować wskazaną oprawę?',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Nie, wskażę inne miejsce')),
              ElevatedButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Tak, edytuj')),
            ],
          ),
        );
        if (editExisting == true) {
          final origBase = _dupOriginalBaseId;
          final newAct = _dupNewActualId;
          _cancelDuplicateVerification();
          await _openLampActionSheet(
            existingUnderTap,
            prefilledScannedId: newAct,
            initialComment: origBase != null
                ? 'Dubel pierwotnego numeru $origBase — potwierdzenie nowego numeru'
                : null,
            forceSaveCoords: true,
          );
        }
        return;
      }

      final newId = IdUtils.formatMacId(
        _dupNewActualId ?? _dupOriginalBaseId ?? '',
        mask: _lampMask,
      );
      final newPin = LampPin(
        pdfName: _selectedPdf,
        pageIndex: _selectedPage,
        rawId: _dupOriginalBaseId ?? newId,
        currentId: newId,
        x0: tapX - _manualPinHalfWidth(newId),
        y0: tapY - 3.5,
        x1: tapX + _manualPinHalfWidth(newId),
        y1: tapY + 3.5,
        pageWidth: page.width,
        pageHeight: page.height,
        isManualPin: true,
      );
      await LocalDb.instance.insertOrUpdateManualPin(newPin);
      _provisionalPin = newPin;
      final updatedPins =
          _deduplicatePins(await LocalDb.instance.getPinsForPage(_selectedPdf, _selectedPage));
      _cancelDuplicateVerification();
      if (!mounted) return;
      setState(() {
        _pagePins = updatedPins;
        _pinStatusCache = _buildPinStatusCache(updatedPins, _statuses.values.toList());
        _lastHighlightedId = newPin.rawId;
      });
      await _openLampActionSheet(
        newPin,
        prefilledScannedId: newId,
        forceSaveCoords: true,
        addNewExcelRowMode: true,
      );
      return;
    }

    if (_pendingNewLampIdToPlace != null) {
      final newId = IdUtils.formatMacId(_pendingNewLampIdToPlace!, mask: _lampMask);
      final existingUnderTap = _hitTestPin(tapX, tapY);
      if (existingUnderTap != null) {
        if (!mounted) return;
        final editExisting = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Wskazano istniejącą oprawę'),
            content: Text(
              'W tym miejscu znajduje się już oprawa ${existingUnderTap.displayId}. '
              'Czy chcesz edytować istniejącą oprawę?',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Nie, wskażę inne miejsce')),
              ElevatedButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Tak, edytuj')),
            ],
          ),
        );
        if (editExisting == true) {
          setState(() => _pendingNewLampIdToPlace = null);
          await _openLampActionSheet(
            existingUnderTap,
            prefilledScannedId: newId,
            forceSaveCoords: true,
          );
        }
        return;
      }

      double halfW = 10.0;
      double halfH = 3.5;
      final autoPins = _pagePins.where((p) => !p.isManualPin).toList();
      if (autoPins.isNotEmpty) {
        final avgW = autoPins.map((p) => (p.x1 - p.x0).abs()).reduce((a, b) => a + b) / autoPins.length;
        final avgH = autoPins.map((p) => (p.y1 - p.y0).abs()).reduce((a, b) => a + b) / autoPins.length;
        halfW = (avgW / 2).clamp(6.0, 24.0);
        halfH = (avgH / 2).clamp(2.5, 9.0);
      }

      final newPin = LampPin(
        pdfName: _selectedPdf,
        pageIndex: _selectedPage,
        rawId: newId,
        currentId: newId,
        idl: LocalDb.instance.allocateTempIdl(),
        x0: tapX - _manualPinHalfWidth(newId, fallback: halfW),
        y0: tapY - halfH,
        x1: tapX + _manualPinHalfWidth(newId, fallback: halfW),
        y1: tapY + halfH,
        pageWidth: page.width,
        pageHeight: page.height,
        isManualPin: true,
      );

      await LocalDb.instance.insertOrUpdateManualPin(newPin);
      _provisionalPin = newPin;
      final updatedPins = _deduplicatePins(await LocalDb.instance.getPinsForPage(_selectedPdf, _selectedPage));

      if (!mounted) return;
      setState(() {
        _pendingNewLampIdToPlace = null;
        _pagePins = updatedPins;
        _pinStatusCache = _buildPinStatusCache(updatedPins, _statuses.values.toList());
        _lastHighlightedId = newId;
        _diagInfo = _diagEnabled ? _buildDiagText(newPin) : null;
      });

      await _openLampActionSheet(newPin, prefilledScannedId: newId, forceSaveCoords: true);
      return;
    }

    if (_pendingRelocateBaseId != null) {
      final targetId = IdUtils.formatMacId(_pendingRelocateBaseId!, mask: _lampMask);
      final existingUnderTap = _hitTestPin(tapX, tapY);
      if (existingUnderTap != null) {
        if (!mounted) return;
        setState(() => _pendingRelocateBaseId = null);
        await _openLampActionSheet(
          existingUnderTap,
          prefilledScannedId: targetId,
          initialComment: 'Podmiana / przeniesienie na miejsce ${existingUnderTap.displayId}',
          forceSaveCoords: true,
        );
        return;
      }

      final oldPin = _pendingRelocatePin ??
          await LocalDb.instance.findPinByAnyId(
            targetId,
            preferredPdf: _selectedPdf,
            preferredPage: _selectedPage,
          );

      final existingOldSt = oldPin != null ? _resolveStatusForPin(oldPin) : null;
      final newId = oldPin != null ? IdUtils.formatMacId(oldPin.rawId, mask: _lampMask) : targetId;

      final newPin = LampPin(
        pdfName: _selectedPdf,
        pageIndex: _selectedPage,
        rawId: newId,
        currentId: targetId != newId ? targetId : '',
        idl: existingOldSt?.idl ?? (oldPin?.idl ?? ''),
        x0: tapX - _manualPinHalfWidth(newId),
        y0: tapY - 3.5,
        x1: tapX + _manualPinHalfWidth(newId),
        y1: tapY + 3.5,
        pageWidth: page.width,
        pageHeight: page.height,
        isManualPin: true,
      );

      await LocalDb.instance.insertOrUpdateManualPin(newPin);
      _provisionalPin = newPin;
      final refreshedStatuses = await LocalDb.instance.getAllStatusesMap();
      final updatedPins = _deduplicatePins(
        await LocalDb.instance.getPinsForPage(_selectedPdf, _selectedPage),
        statuses: refreshedStatuses.values.toList(),
      );

      if (!mounted) return;
            setState(() {
        _pendingRelocateBaseId = null;
        _pendingRelocatePin = null;
        _statuses = refreshedStatuses;
        _pagePins = updatedPins;
        _pinStatusCache = _buildPinStatusCache(updatedPins, refreshedStatuses.values.toList());
        _lastHighlightedId = newPin.rawId;
        _diagInfo = _diagEnabled ? _buildDiagText(newPin) : null;
      });

      final newSpotCoord = GoogleSyncService.formatShortCoordEntry(
        _selectedPdf,
        tapX,
        tapY,
      );
      String pickedCoords = newSpotCoord;
      if (existingOldSt != null && existingOldSt.coordsRaw.trim().isNotEmpty && oldPin != null) {
        final oldSpotCoord = GoogleSyncService.formatShortCoordEntry(
          oldPin.pdfName,
          oldPin.centerX,
          oldPin.centerY,
        );
        final withoutMovedSpot = GoogleSyncService.removeCoordEntry(
          existingOldSt.coordsRaw,
          oldSpotCoord,
          oldPin.pdfName,
          oldPin.centerX,
          oldPin.centerY,
        );
        final hasOtherViews = existingOldSt.coordsRaw.contains(';');
        pickedCoords = hasOtherViews ? GoogleSyncService.mergeCoordEntries(withoutMovedSpot, newSpotCoord) : newSpotCoord;
      }
      await _openLampActionSheet(
        newPin,
        prefilledScannedId: targetId,
        prefilledCoords: pickedCoords,
        initialComment: existingOldSt?.comment ?? '',
        forceSaveCoords: true,
      );
      
      return;
    }

    final closestPin = _hitTestPin(tapX, tapY);
    if (_pendingMapPinPick != null && closestPin != null) {
      final pickState = _pendingMapPinPick!;
      final isCandidate = pickState.candidates.any((c) =>
          _isSamePin(c, closestPin) ||
          (c.pdfName.toLowerCase() == closestPin.pdfName.toLowerCase() &&
              c.pageIndex == closestPin.pageIndex &&
              pinDistance(c, closestPin) <= 14.0));
      if (!isCandidate) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Dotknij jedną z podświetlonych ramek duplikatu (użyj strzałek < >).')),
        );
        return;
      }
      String entryStr(LampPin p) => GoogleSyncService.formatShortCoordEntry(p.pdfName, p.centerX, p.centerY);
      if (pickState.isSingleLampMultiView) {
        final ordered = [closestPin, ...pickState.candidates.where((c) =>
            !_isSamePin(c, closestPin) &&
            !(c.pdfName.toLowerCase() == closestPin.pdfName.toLowerCase() &&
                c.pageIndex == closestPin.pageIndex &&
                pinDistance(c, closestPin) <= 14.0))];
        await LocalDb.instance.saveFieldDecision(pickState.targetStatus, ordered, ordered.map(entryStr).join(';'));
        if (!mounted) return;
        setState(() {
          _pendingMapPinPick = null;
          _conflictPins = const [];
        });
        await _reloadAll();
        GoogleSyncService.instance.flushOfflineQueue().then((_) { if (mounted) _reloadAll(); });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Przypisano główny rzut dla IDL ${pickState.targetStatus.idl}.')),
        );
        return;
      } else {
        await LocalDb.instance.saveFieldDecision(pickState.targetStatus, [closestPin], entryStr(closestPin));
        final nextFree = pickState.candidates.where((c) =>
            !_isSamePin(c, closestPin) &&
            !(c.pdfName.toLowerCase() == closestPin.pdfName.toLowerCase() &&
                c.pageIndex == closestPin.pageIndex &&
                pinDistance(c, closestPin) <= 14.0)).toList();
        if (pickState.remainingRows.isNotEmpty && nextFree.isNotEmpty) {
          final nextRow = pickState.remainingRows.first;
          final nextPin = nextFree.first;
          if (_selectedPdf != nextPin.pdfName || _selectedPage != nextPin.pageIndex) {
            setState(() { _selectedPdf = nextPin.pdfName; _selectedPage = nextPin.pageIndex; });
            await _loadPdfPageData(nextPin.pdfName, nextPin.pageIndex);
          }
          if (!mounted) return;
          setState(() {
            _conflictPins = nextFree;
            _conflictIndex = 0;
            _pendingMapPinPick = (
              bannerText: 'Przełączaj strzałkami < > i dotknij na planie oprawę dla IDL ${nextRow.idl}',
              candidates: nextFree,
              targetStatus: nextRow,
              remainingRows: pickState.remainingRows.skip(1).toList(),
              isSingleLampMultiView: false,
            );
          });
          WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _zoomToPin(nextPin); });
          return;
        }
        for (var i = 0; i < nextFree.length; i++) {
          final blank = LampStatus(idl: 'TMP-DUP-${DateTime.now().microsecondsSinceEpoch}-$i', baseId: pickState.targetStatus.baseId);
          await LocalDb.instance.saveFieldDecision(blank, [nextFree[i]], entryStr(nextFree[i]));
        }
        if (!mounted) return;
        setState(() {
          _pendingMapPinPick = null;
          _conflictPins = const [];
        });
        await _reloadAll();
        GoogleSyncService.instance.flushOfflineQueue().then((_) { if (mounted) _reloadAll(); });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Rozdzielono osobne oprawy na planie.')),
        );
        return;
      }
    }
    if (closestPin != null) {
      final idxInConflict = _conflictPins.indexWhere((p) => _isSamePin(p, closestPin));
      setState(() {
        if (idxInConflict >= 0) {
          _conflictIndex = idxInConflict;
        } else {
          _conflictPins = const [];
          _conflictQueryId = null;
          _conflictIndex = 0;
          _conflictSheetCount = null;
          _isBatchReviewMode = false;
        }
        _lastHighlightedPinId = closestPin.id;
        _lastHighlightedId = closestPin.rawId;
        _pendingVerifyPin = null;
        _diagInfo = _diagEnabled ? _buildDiagText(closestPin) : null;
      });
      await _openLampActionSheet(closestPin);
      if (!mounted) return;
      if (_isBatchReviewMode && _conflictPins.isNotEmpty) {
        final updatedSt = _resolveStatusForPin(closestPin);
        final isFixedNow = updatedSt != null &&
            (!StatisticsScreen.analyzeModelBatteryConsistency(_statuses.values)
                .allMismatchIds
                .contains(IdUtils.normalizeRaw(updatedSt.actualId.trim().isNotEmpty && updatedSt.actualId.trim().toLowerCase() != 'brak' ? updatedSt.actualId : updatedSt.baseId)));
        if (isFixedNow) {
          final remainingPins = _conflictPins.where((p) => !_isSamePin(p, closestPin)).toList();
          if (remainingPins.isEmpty) {
            setState(() {
              _conflictPins = const [];
              _conflictQueryId = null;
              _conflictIndex = 0;
              _conflictSheetCount = null;
          _isBatchReviewMode = false;
              _isBatchReviewMode = false;
            });
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Zakończono weryfikację wszystkich opraw z listy!')),
            );
          } else {
            final nextIdx = _conflictIndex.clamp(0, remainingPins.length - 1);
            final nextPin = remainingPins[nextIdx];
            if (_selectedPdf != nextPin.pdfName || _selectedPage != nextPin.pageIndex) {
              setState(() { _selectedPdf = nextPin.pdfName; _selectedPage = nextPin.pageIndex; });
              await _loadPdfPageData(nextPin.pdfName, nextPin.pageIndex);
            }
            if (!mounted) return;
            setState(() {
              _conflictPins = remainingPins;
              _conflictIndex = nextIdx;
              _conflictSheetCount = remainingPins.length;
              _lastHighlightedPinId = nextPin.id;
              _lastHighlightedId = nextPin.rawId;
            });
            Future.delayed(const Duration(milliseconds: 160), () {
              if (mounted) _zoomToPin(nextPin);
            });
          }
        }
      }
    } else if (_diagEnabled) {
      setState(() {
        _diagInfo = 'Punkt mapy (${tapX.toStringAsFixed(1)}, ${tapY.toStringAsFixed(1)}) pt | '
            'strona ${page.width.toStringAsFixed(0)}x${page.height.toStringAsFixed(0)} pt';
      });
    }
  }

       Future<void> _stepConflictPin(int delta) async {
    if (_conflictPins.isEmpty) return;
    final nextIdx = (_conflictIndex + delta).clamp(0, _conflictPins.length - 1);
    final target = _conflictPins[nextIdx];
    final bool pdfChanged = _selectedPdf != target.pdfName;
    final bool pageChanged = pdfChanged || _selectedPage != target.pageIndex;
    if (pageChanged) {
      setState(() {
        _pendingZoomAfterPdfLoad = target;
        _selectedPdf = target.pdfName;
        _selectedPage = target.pageIndex;
      });
      await _loadPdfPageData(target.pdfName, target.pageIndex);
    }
    if (!mounted) return;
    setState(() {
      _conflictIndex = nextIdx;
      _lastHighlightedPinId = target.id;
      _lastHighlightedId = target.rawId;
      if (_diagEnabled) _diagInfo = _buildDiagText(target);
    });
    if (!pdfChanged) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _zoomToPin(target);
      });
    }
  }

    Future<bool> _resolveDuplicateChoice({
    required double tapX,
    required double tapY,
    required int pageIndex,
    required double pageW,
    required double pageH,
    required String formattedId,
    required String number,
    required List<LampStatus> same,
  }) async {
    if (!mounted) return false;
    final choice = await _pick<String>(
      'Numer $formattedId już jest w bazie',
      'Czy to drugi rzut tej samej oprawy, czy osobna oprawa?',
      {
        'Drugi rzut istniejącej oprawy': 'view',
        'Przeglądaj oprawy': 'map',
        'Osobna oprawa (nowy wiersz)': 'new',
        'Anuluj': 'cancel',
      },
    );
    if (!mounted || choice == null || choice == 'cancel') {
      _pendingDuplicateChoice = null;
      return false;
    }

    if (choice == 'map') {
      final found = (await LocalDb.instance.getAllPins())
          .where((p) =>
              IdUtils.normalizeRaw(p.rawId) == number ||
              IdUtils.normalizeRaw(p.currentId) == number)
          .toList();
      if (!mounted || found.isEmpty) return false;

      _pendingDuplicateChoice = (
        tapX: tapX,
        tapY: tapY,
        pageIndex: pageIndex,
        pageW: pageW,
        pageH: pageH,
        formattedId: formattedId,
        number: number,
        same: same,
      );

      final first = found.first;
      if (_selectedPdf != first.pdfName || _selectedPage != first.pageIndex) {
        setState(() {
          _selectedPdf = first.pdfName;
          _selectedPage = first.pageIndex;
        });
        await _loadPdfPageData(first.pdfName, first.pageIndex);
      }

      setState(() {
        _conflictPins = found;
        _conflictQueryId = formattedId;
        _conflictIndex = 0;
        _conflictSheetCount = null;
          _isBatchReviewMode = false;
        _lastHighlightedPinId = first.id;
        _lastHighlightedId = first.rawId;
      });
      _zoomToPin(first);
      return false;
    }

    _pendingDuplicateChoice = null;

    if (choice == 'view') {
      final synced =
          same.where((s) => s.idl.isNotEmpty && !s.idl.startsWith('TMP-')).toList();
      if (synced.isEmpty) {
        await _pick('Najpierw zsynchronizuj', 'Pierwszy wpis nie ma jeszcze IDL.', {'OK': true});
        return false;
      }
      final target = synced.length == 1
          ? synced.first
          : await _pick<LampStatus>('Której oprawy to rzut?', '', {
              for (final s in synced) 'IDL ${s.idl} (${s.coordsRaw})': s,
            });
      if (target == null) return false;

      final pins = await LocalDb.instance.getAllPins();
      var fields = pins.where((p) => p.isManualPin && p.idl == target.idl).toList();
      if (fields.isEmpty) {
        fields = pins
            .where((p) => !p.isManualPin && IdUtils.normalizeRaw(p.rawId) == number)
            .toList();
      }
      final added = LampPin(
        pdfName: _selectedPdf,
        pageIndex: pageIndex,
        rawId: target.baseId,
        currentId: target.actualId,
        idl: target.idl,
        x0: tapX - 18,
        y0: tapY - 10,
        x1: tapX + 18,
        y1: tapY + 10,
        pageWidth: pageW,
        pageHeight: pageH,
        isManualPin: true,
      );
            final existingPts = GoogleSyncService.parseAllPdfCoords(target.coordsRaw);
      var coords = target.coordsRaw.trim();
      for (final f in [if (coords.isEmpty) ...fields, added]) {
        final fPrefix = IdUtils.extractPlanPrefix(f.pdfName).toLowerCase();
        final alreadyHasPoint = existingPts.any((pt) =>
            pt.planPrefix.toLowerCase() == fPrefix &&
            pt.pageIndex == f.pageIndex &&
            (pt.x - f.centerX).abs() <= 12.0 &&
            (pt.y - f.centerY).abs() <= 12.0);
        if (!alreadyHasPoint) {
          final entry = GoogleSyncService.formatShortCoordEntry(f.pdfName, f.centerX, f.centerY);
          coords = GoogleSyncService.mergeCoordEntries(coords, entry);
          existingPts.addAll(GoogleSyncService.parseAllPdfCoords(entry));
        }
      }
      await LocalDb.instance.saveFieldDecision(target, [...fields, added], coords);

      await _reloadAll();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Dopisano drugi rzut do IDL ${target.idl}.')),
        );
      }
      GoogleSyncService.instance.flushOfflineQueue().then((_) {
        if (mounted) _reloadAll();
      }).catchError((e, st) {
        GoogleSyncService.saveLastError('Drugi rzut: $e\n$st');
      });
      return false;
    }

    return true;
  }

  Future<void> _resumePendingDuplicateChoiceIfAny() async {
    final pending = _pendingDuplicateChoice;
    if (pending == null || !mounted) return;
    final shouldCreateNew = await _resolveDuplicateChoice(
      tapX: pending.tapX,
      tapY: pending.tapY,
      pageIndex: pending.pageIndex,
      pageW: pending.pageW,
      pageH: pending.pageH,
      formattedId: pending.formattedId,
      number: pending.number,
      same: pending.same,
    );
    if (!shouldCreateNew || !mounted) return;
    await _continuePendingAddSpot(
      tapX: pending.tapX,
      tapY: pending.tapY,
      pageIndex: pending.pageIndex,
      pageW: pending.pageW,
      pageH: pending.pageH,
      formattedId: pending.formattedId,
      forceNewRow: true,
      initialComment: 'powtórzony numer na planie - duplikat',
    );
  }

  LampPin _matchExactPin(LampPin target, Iterable<LampPin> candidates) {
    if (target.id != null) {
      for (final p in candidates) {
        if (p.id == target.id) return p;
      }
    }
    LampPin? best;
    double bestDistSq = double.infinity;
    for (final p in candidates) {
      if (p.pageIndex != target.pageIndex) continue;
      if (target.idl.isNotEmpty && p.idl.isNotEmpty && p.idl != target.idl) continue;
      final dx = p.centerX - target.centerX;
      final dy = p.centerY - target.centerY;
      final d2 = dx * dx + dy * dy;
      if (d2 < bestDistSq) {
        bestDistSq = d2;
        best = p;
      }
    }
    return best ?? target;
  }
  void _focusExactPinAfterSheet(LampPin? openedPin) {
    if (openedPin == null || !mounted) return;
    final resolved = _matchExactPin(openedPin, _pagePins);
    setState(() {
      _activeSheetPin = null;
      _lastHighlightedPinId = resolved.id;
      _lastHighlightedId = resolved.rawId;
      if (_conflictPins.isNotEmpty) {
        final idx = _conflictPins.indexWhere((p) =>
            (resolved.id != null && p.id == resolved.id) ||
            (p.pageIndex == resolved.pageIndex &&
                (p.centerX - resolved.centerX).abs() < 1.0 &&
                (p.centerY - resolved.centerY).abs() < 1.0));
        if (idx != -1) _conflictIndex = idx;
      }
    });
    _zoomToPin(resolved);
  }
  Future<void> _askConflicts() async {
    final prefs = await SharedPreferences.getInstance();
    final kept = prefs.getStringList('merge_info') ?? const [];
    if (kept.isNotEmpty && mounted) {
      await prefs.remove('merge_info');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('IDL ${kept.join(', ')}: zostawiono nowszą zmianę z arkusza.')),
      );
    }
    final conflicts = prefs.getStringList('row_conflicts') ?? const [];
    for (final idl in conflicts) {
      if (!mounted) return;
      final choice = await _pick<String>(
        'Konflikt: IDL $idl',
        'Ktoś zmienił ten wiersz w arkuszu po Twoim ostatnim pobraniu. Twoja zmiana nie została wysłana.',
        {'Wyślij moją (nadpisze)': 'mine', 'Zostaw z arkusza (odrzuć moją)': 'sheet', 'Później': 'later'},
      );
      if (choice == 'mine') {
        await GoogleSyncService.instance.acceptOverwrite(idl);
        await GoogleSyncService.instance.flushOfflineQueue();
      } else if (choice == 'sheet') {
        await LocalDb.instance.discardQueueForIdl(idl);
        await GoogleSyncService.instance.pullSheetStateToLocal();
        await prefs.setStringList(
            'row_conflicts', (prefs.getStringList('row_conflicts') ?? []).where((c) => c != idl).toList());
      }
      if (mounted) await _reloadAll();
    }
  }

  Future<T?> _pick<T>(String title, String body, Map<String, T> options) {
    return showDialog<T>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(title),
        children: [
          if (body.isNotEmpty)
            Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 8), child: Text(body)),
          for (final o in options.entries)
            SimpleDialogOption(onPressed: () => Navigator.of(ctx).pop(o.value), child: Text(o.key)),
        ],
      ),
    );
  }

  /// Powtórzony czerwony numer: operator decyduje, czy to dwa rzuty jednej
  /// oprawy, czy osobne oprawy. Zwraca true, gdy formularz ma się nie otwierać.
     Future<bool> _resolveDuplicate(LampPin tapped, {bool force = false}) async {
    final effectiveRaw =
        tapped.rawId.toLowerCase().startsWith('brak-nowa') && tapped.currentId.trim().isNotEmpty
            ? tapped.currentId.trim()
            : tapped.rawId.trim();
    final number = IdUtils.normalizeRaw(effectiveRaw);
    if (number.isEmpty) return false;

    final allPins = await LocalDb.instance.getAllPins();
    var fields = allPins
        .where((p) => !p.isManualPin && IdUtils.normalizeRaw(p.rawId) == number)
        .toList();
    if (fields.length < 2) {
      fields = allPins
          .where((p) =>
              IdUtils.normalizeRaw(p.rawId) == number ||
              (p.currentId.trim().isNotEmpty && IdUtils.normalizeRaw(p.currentId) == number))
          .toList();
    }
    final List<LampPin> uniqueSpots = [];
    for (final f in fields) {
      final bool sameSpot = uniqueSpots.any((u) =>
          u.pdfName.toLowerCase() == f.pdfName.toLowerCase() &&
          u.pageIndex == f.pageIndex &&
          pinDistance(u, f) <= 25.0);
      if (!sameSpot) uniqueSpots.add(f);
    }
    fields = uniqueSpots;
    if (fields.length < 2 || !mounted) return false;

    final allStatuses = (await LocalDb.instance.getAllStatusesMap()).values;
    var rows = allStatuses
        .where((s) => !s.isOutOfBase && IdUtils.normalizeRaw(s.baseId) == number)
        .toList();
    if (rows.isEmpty) {
      rows = allStatuses
          .where((s) =>
              IdUtils.normalizeRaw(s.baseId) == number ||
              (s.actualId.trim().isNotEmpty &&
                  s.actualId.trim().toLowerCase() != 'brak' &&
                  IdUtils.normalizeRaw(s.actualId) == number))
          .toList();
    }
    if (!mounted) return true;

       if (!force) {
      // 1. Wszystkie odczyty z PDF leżą na sobie / obok siebie (< 45 px) na tym samym planie
      final bool allOverlappingOnSamePage = fields.every((p) =>
          p.pdfName.toLowerCase() == fields.first.pdfName.toLowerCase() &&
          p.pageIndex == fields.first.pageIndex &&
          pinDistance(p, fields.first) <= 45.0);
      if (allOverlappingOnSamePage) {
        return false;
      }

      // 2. W bazie (arkuszu) istnieje tylko JEDEN wiersz (jeden IDL) dla tego numeru —
      // nie ma więc konfliktu między dwoma osobnymi oprawami, otwieramy od razu szczegóły!
      final distinctIdls = rows
          .map((s) => s.idl.trim())
          .where((id) => id.isNotEmpty && !id.startsWith('TMP-'))
          .toSet();
      if (rows.length == 1 && distinctIdls.length == 1) {
        return false;
      }
    }

    if (rows.isEmpty || rows.any((s) => s.idl.isEmpty || s.idl.startsWith('TMP-'))) {
      await _pick('Najpierw zsynchronizuj', 'Potrzebne są numery IDL z arkusza.', {'OK': true});
      return true;
    }

    String place(LampPin p) =>
        '${p.pdfName}, str. ${p.pageIndex + 1} (${p.centerX.round()}, ${p.centerY.round()})';
    String entry(LampPin p) =>
        GoogleSyncService.formatShortCoordEntry(p.pdfName, p.centerX, p.centerY);
    String info(LampStatus s) =>
        'IDL ${s.idl}${s.hasBattery ? ', bateria' : ''}${s.hasModule ? ', moduł' : ''}'
        '${s.actualId.isNotEmpty ? ', akt. ${s.actualId}' : ''}';

    final choice = await _pick<String>(
      'Duplikat numeru $effectiveRaw',
      '${fields.map((p) => '• ${place(p)}').join('\n')}\n\nWiersze: ${rows.map(info).join('; ')}',
      {
        'Pokaż wszystkie na planie': 'show',
        'Dwa rzuty jednej oprawy': 'views',
        'Osobne oprawy (duplikat numeru)': 'lamps',
        'Anuluj': 'cancel',
      },
    );
    if (!mounted || choice == null || choice == 'cancel') return true;
    if (choice == 'show') {
      setState(() {
        _conflictPins = fields;
        _conflictQueryId = tapped.rawId;
        _conflictIndex = 0;
      });
      _zoomToPins(fields);
      return true;
    }

    if (choice == 'views') {
      var keep = rows.first;
      if (rows.length > 1) {
        final picked = await _pick<LampStatus>(
          'Który wiersz zostaje?',
          'Pozostałe wiersze zostaną WYCZYSZCZONE (IDL zostaje). Tego nie da się cofnąć.',
          {for (final s in rows) info(s): s},
        );
        if (picked == null) return true;
        keep = picked;
        for (final other in rows.where((s) => s.idl != keep.idl)) {
          await LocalDb.instance.queueClearRow(other);
        }
      }
      final firstPin = fields.first;
      if (_selectedPdf != firstPin.pdfName || _selectedPage != firstPin.pageIndex) {
        setState(() { _selectedPdf = firstPin.pdfName; _selectedPage = firstPin.pageIndex; });
        await _loadPdfPageData(firstPin.pdfName, firstPin.pageIndex);
      }
      if (!mounted) return true;
      setState(() {
        _conflictPins = fields;
        _conflictQueryId = effectiveRaw;
        _conflictIndex = 0;
        _conflictSheetCount = rows.length;
        _pendingMapPinPick = (
          bannerText: 'Przełączaj strzałkami < > i dotknij na planie główny rzut dla ${info(keep)}',
          candidates: fields,
          targetStatus: keep,
          remainingRows: const [],
          isSingleLampMultiView: true,
        );
      });
      Future.delayed(const Duration(milliseconds: 150), () {
        if (mounted) _zoomToPin(firstPin);
      });
      return true;
    } else {
      if (rows.length > fields.length) return true;
      final firstRow = rows.first;
      final firstPin = fields.first;
      if (_selectedPdf != firstPin.pdfName || _selectedPage != firstPin.pageIndex) {
        setState(() { _selectedPdf = firstPin.pdfName; _selectedPage = firstPin.pageIndex; });
        await _loadPdfPageData(firstPin.pdfName, firstPin.pageIndex);
      }
      if (!mounted) return true;
      setState(() {
        _conflictPins = fields;
        _conflictQueryId = effectiveRaw;
        _conflictIndex = 0;
        _conflictSheetCount = rows.length;
        _pendingMapPinPick = (
          bannerText: 'Przełączaj strzałkami < > i dotknij na planie oprawę dla ${info(firstRow)}',
          candidates: fields,
          targetStatus: firstRow,
          remainingRows: rows.skip(1).toList(),
          isSingleLampMultiView: false,
        );
      });
      Future.delayed(const Duration(milliseconds: 150), () {
        if (mounted) _zoomToPin(firstPin);
      });
      return true;
    }

    if (mounted) setState(() => _conflictPins = const []);
    await _reloadAll();
    GoogleSyncService.instance.flushOfflineQueue().then((_) {
      if (mounted) _reloadAll();
    }).catchError((e, st) {
      GoogleSyncService.saveLastError('Duplikaty: $e\n$st');
    });
    return true;
  }

  LampPin? _provisionalPin;

  /// Usuwa pinezkę wstawioną przy dotknięciu, jeśli formularz zamknięto bez zapisu.
  Future<void> _dropIfUnsaved(LampPin pin) async {
    final saved = (await LocalDb.instance.getAllStatusesMap()).values.any((s) =>
        GoogleSyncService.parseAllPdfCoords(s.coordsRaw).any((pt) =>
            (pt.x - pin.centerX).abs() < 10 && (pt.y - pin.centerY).abs() < 10));
    if (saved) return;
    for (final p in await LocalDb.instance.getPinsForPage(pin.pdfName, pin.pageIndex)) {
      if (p.id != null &&
          p.isManualPin &&
          (p.centerX - pin.centerX).abs() < 1 &&
          (p.centerY - pin.centerY).abs() < 1) {
        await LocalDb.instance.deletePinById(p.id!);
      }
    }
    if (mounted) await _reloadAll();
  }

  Future<void> _openLampActionSheet(
    LampPin pin, {
    String? prefilledScannedId,
    String? prefilledCoords,
    String? initialComment,
    bool? initialDeleted,
    bool? initialAddAsNewRecord,
    bool forceSaveCoords = false,
    bool appendCoordsMode = false,
    bool addNewExcelRowMode = false,
    bool forceFreshStatus = false,
  }) async {
    final provisional = identical(pin, _provisionalPin);
    _provisionalPin = null;
    await _showLampActionSheet(
      pin,
      prefilledScannedId: prefilledScannedId,
      prefilledCoords: prefilledCoords,
      initialComment: initialComment,
      initialDeleted: initialDeleted,
      initialAddAsNewRecord: initialAddAsNewRecord,
      forceSaveCoords: forceSaveCoords,
      appendCoordsMode: appendCoordsMode,
      addNewExcelRowMode: addNewExcelRowMode,
      forceFreshStatus: forceFreshStatus,
    );
    if (provisional) await _dropIfUnsaved(pin);
  }

  Future<void> _showLampActionSheet(
    LampPin pin, {
    String? prefilledScannedId,
    String? prefilledCoords,
    String? initialComment,
    bool? initialDeleted,
    bool? initialAddAsNewRecord,
    bool forceSaveCoords = false,
    bool appendCoordsMode = false,
    bool addNewExcelRowMode = false,
    bool forceFreshStatus = false,
  }) async {
    LampPin activePin = pin;
    String? activeScannedId = prefilledScannedId;
    String? activePrefilledCoords = prefilledCoords;
    String? activeComment = initialComment;
    bool? activeInitialDeleted = initialDeleted;
    bool activeForceCoords = forceSaveCoords;
    bool activeAppendCoords = appendCoordsMode;
    bool activeAddNewRow = addNewExcelRowMode;
    bool? activeAddAsNewRecord = initialAddAsNewRecord;

    if (!activePin.isManualPin && await _resolveDuplicate(activePin)) return;

    while (mounted) {
      final existing = forceFreshStatus ? null : _resolveStatusForPin(activePin);

      final dupGroup = _conflictPins.any((p) => _isSamePin(p, activePin))
          ? _conflictPins
          : const <LampPin>[];

            final dupNumber = IdUtils.normalizeRaw(
        activePin.rawId.toLowerCase().startsWith('brak-nowa') && activePin.currentId.isNotEmpty
            ? activePin.currentId
            : activePin.rawId,
      );
      final allMatchingPinsCount = dupNumber.isEmpty
          ? 0
          : _dedupPinsForConflict((await LocalDb.instance.getAllPins())
              .where((p) =>
                  IdUtils.normalizeRaw(p.rawId) == dupNumber ||
                  (p.currentId.isNotEmpty && IdUtils.normalizeRaw(p.currentId) == dupNumber))
              .toList()).length;
      final allMatchingRowsCount = dupNumber.isEmpty
          ? 0
          : _statuses.values
              .where((s) =>
                  IdUtils.normalizeRaw(s.baseId) == dupNumber ||
                  (s.actualId.isNotEmpty &&
                      s.actualId.toLowerCase() != 'brak' &&
                      IdUtils.normalizeRaw(s.actualId) == dupNumber))
              .length;
      final bool hasMultiCoords = (existing?.coordsRaw ?? '').contains(';');
      final hasDupFields =
          allMatchingPinsCount > 1 || allMatchingRowsCount > 1 || hasMultiCoords;

      if (!mounted) return;

      LampActionSheetResult? res;
      try {
        res = await showModalBottomSheet<LampActionSheetResult>(
        context: context,
        isScrollControlled: true,
        isDismissible: false,
        enableDrag: false,
        builder: (sheetCtx) => Material(
          color: Theme.of(sheetCtx).colorScheme.surface,
          child: Stack(children: [LampActionSheet(
            onDuplicateDecision: !hasDupFields
                ? null
                : () {
                    Navigator.of(sheetCtx).pop();
                    _resolveDuplicate(activePin, force: true);
                  },
          pin: activePin,
          existingStatus: existing,
          prefilledScannedId: activeScannedId,
          prefilledCoords: activePrefilledCoords,
          initialComment: activeComment,
          initialDeleted: activeInitialDeleted,
          pagePins: _pagePins,
          allStatuses: _statuses,
          forceSaveCoords: activeForceCoords,
          appendCoordsMode: activeAppendCoords,
          addNewExcelRowMode: activeAddNewRow,
          initialAddAsNewRecord: activeAddAsNewRecord,
          duplicateGroupPins: dupGroup,
        ),
          Positioned(
            top: 4,
            right: 4,
            child: IconButton(
              tooltip: 'Zamknij',
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.of(sheetCtx).pop(),
            ),
          ),
        ]),
        ),
      );
      } catch (e, st) {
        debugPrint('Error opening LampActionSheet: $e\n$st');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Błąd otwierania szczegółów: $e')),
          );
        }
        return;
      }

      if (res?.requestRelocateOnMap == true) {
        final Matrix4? relocMatrix = _pdfController.isReady ? _pdfController.value.clone() : null;
        final targetId = IdUtils.formatMacId(activePin.rawId, mask: _lampMask);
        if (!mounted) return;
        setState(() {
          _pendingRelocateBaseId = targetId;
          _pendingRelocatePin = activePin;
          _pendingNewLampIdToPlace = null;
        });

        if (relocMatrix != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _pdfController.isReady) _pdfController.value = relocMatrix;
          });
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Dotknij na planie nowe miejsce dla $targetId')),
        );
        return;
      }

      if (res?.backToMapWithDuplicates == true) {
        final currentPin = activePin;
        setState(() {
          _lastHighlightedPinId = currentPin.id;
          _lastHighlightedId = currentPin.rawId;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _zoomToPin(currentPin);
        });
        break;
      }

      if (res?.navigateToDuplicatePin != null) {
        final nextPin = res!.navigateToDuplicatePin!;
        if (_selectedPdf != nextPin.pdfName || _selectedPage != nextPin.pageIndex) {
          setState(() {
            _selectedPdf = nextPin.pdfName;
            _selectedPage = nextPin.pageIndex;
          });
          await _loadPdfPageData(nextPin.pdfName, nextPin.pageIndex);
        }
        final idxInConflicts = _conflictPins.indexWhere((p) => _isSamePin(p, nextPin));
        if (!mounted) return;
        setState(() {
          if (idxInConflicts >= 0) _conflictIndex = idxInConflicts;
          _lastHighlightedPinId = nextPin.id;
          _lastHighlightedId = nextPin.rawId;
        });
        activePin = nextPin;
        activeScannedId = null;
        activePrefilledCoords = null;
        activeComment = null;
        activeInitialDeleted = null;
        activeForceCoords = false;
        activeAppendCoords = false;
        activeAddNewRow = false;
        activeAddAsNewRecord = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _zoomToPin(nextPin);
        });
        continue;
      }

      if (res?.triggerScan == true) {
        final scanned = await Navigator.of(context).push<String>(
          MaterialPageRoute(builder: (_) => const ScannerScreen()),
        );
        if (!mounted) return;
        if (scanned != null && scanned.trim().isNotEmpty) {
          activeScannedId = scanned.trim();
        }
        continue;
      }



      if (res != null && res.showConflictingPinsOnMap.isNotEmpty) {
        final conflictResult = res;
        final conflicts = List<LampPin>.from(conflictResult.showConflictingPinsOnMap);
        setState(() {
          _conflictPins = conflicts;
          _conflictQueryId = conflictResult.conflictQueryId;
          _lastHighlightedPinId = conflicts.first.id;
          _lastHighlightedId = conflicts.first.rawId;
        });
        Future.delayed(const Duration(milliseconds: 120), () {
          if (mounted) _zoomToPins(conflicts);
        });
        break;
      }

      if (res?.saved == true) {
        setState(() {
          _conflictPins = const [];
          _conflictQueryId = null;
          _lastHighlightedPinId = activePin.id;
          _lastHighlightedId = activePin.rawId;
        });
        await _reloadAll();
        if (res!.startDuplicateVerificationPins.isNotEmpty) {
          _startDuplicateVerification(
            res.startDuplicateVerificationPins,
            newActualId: res.duplicateNewActualId,
          );
        } else {
          GoogleSyncService.instance.flushOfflineQueue().then((_) {
      if (mounted) _reloadAll();
    }).catchError((e, st) {
      GoogleSyncService.saveLastError('Background sync: $e\n$st');
    });
        }
      }
      break;
    }
  }

  Future<void> _triggerManualSync() async {
    if (_isSyncing) return;
    final Matrix4? syncMatrix = _pdfController.isReady ? _pdfController.value.clone() : null;
    setState(() => _isSyncing = true);
    try {
      final msg = await GoogleSyncService.instance.flushOfflineQueue();
      await _reloadAll();
      if (syncMatrix != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _pdfController.isReady) _pdfController.value = syncMatrix;
        });
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (e, st) {
      await GoogleSyncService.saveLastError('$e\n\n--- STACKTRACE ---\n$st');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Błąd synchronizacji: $e (szczegóły w Ustawieniach)'),
            action: SnackBarAction(
              label: 'Ustawienia',
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SettingsScreen()),
              ),
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSyncing = false);
        if (syncMatrix != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _pdfController.isReady) _pdfController.value = syncMatrix;
          });
        }
      }
    }
  }


  List<LampPin> _dedupPinsForConflict(List<LampPin> pins) {
    final out = <LampPin>[];
    for (final pin in pins) {
      final norm = IdUtils.normalizeRaw(pin.rawId).toUpperCase();
      bool merged = false;
      for (int i = 0; i < out.length; i++) {
        final ex = out[i];
        if (ex.id != null && pin.id != null && ex.id != pin.id) {
          continue;
        }
        final exNorm = IdUtils.normalizeRaw(ex.rawId).toUpperCase();
        final samePage = ex.pdfName.toLowerCase() == pin.pdfName.toLowerCase() &&
            ex.pageIndex == pin.pageIndex;
        final dist = sqrt(pow(ex.centerX - pin.centerX, 2) + pow(ex.centerY - pin.centerY, 2));
        if (samePage && norm == exNorm && dist < 6.0) {
          if (pin.isManualPin && !ex.isManualPin) {
            out[i] = pin;
          }
          merged = true;
          break;
        }
      }
      if (!merged) out.add(pin);
    }
    return out;
  }

  Future<void> _showEmptySpotAddMenu(
    double tapX,
    double tapY,
    PdfPage page, {
    String? initialId,
    bool initialAsNew = true,
  }) async {
    _quickAddIdCtrl.text = initialId ?? '';
    setState(() {
      _peekAddDraft = (
        x: tapX,
        y: tapY,
        pageIndex: page.pageNumber - 1,
        pageW: page.width,
        pageH: page.height,
        id: initialId ?? '',
        asNew: initialAsNew,
      );
    });
  }

  Future<void> _scanForQuickAddBar() async {
    final draft = _peekAddDraft;
    if (draft == null || _quickAddBusy) return;
    setState(() => _quickAddBusy = true);
    try {
      final scanned = await Navigator.of(context).push<String>(
        MaterialPageRoute(builder: (_) => const ScannerScreen()),
      );
      if (scanned == null || scanned.trim().isEmpty || !mounted) return;
      final formatted = IdUtils.formatMacId(scanned.trim(), mask: _lampMask);
      _quickAddIdCtrl.text = formatted;
      setState(() {
        _peekAddDraft = (
          x: draft.x,
          y: draft.y,
          pageIndex: draft.pageIndex,
          pageW: draft.pageW,
          pageH: draft.pageH,
          id: formatted,
          asNew: draft.asNew,
        );
      });
    } finally {
      if (mounted) setState(() => _quickAddBusy = false);
    }
  }

  Future<void> _submitQuickAddBar() async {
    final draft = _peekAddDraft;
    if (draft == null || _quickAddBusy) return;
    final rawId = _quickAddIdCtrl.text.trim();
    if (rawId.isEmpty) return;

    setState(() => _quickAddBusy = true);
    try {
      final formattedId = IdUtils.formatMacId(rawId, mask: _lampMask);
      final allDbPins = await LocalDb.instance.getAllPins();
      final matches = _dedupPinsForConflict(
        allDbPins.where((p) =>
            p.rawId.toLowerCase() == formattedId.toLowerCase() ||
            p.currentId.toLowerCase() == formattedId.toLowerCase()).toList(),
      );

            bool forceNewRow = draft.asNew;
      String? initialComment;

      final number = IdUtils.normalizeRaw(formattedId);
      final sameInDb = (await LocalDb.instance.getAllStatusesMap()).values.where((s) =>
          IdUtils.normalizeRaw(s.baseId) == number ||
          (s.actualId.trim().isNotEmpty &&
              s.actualId.trim().toLowerCase() != 'brak' &&
              IdUtils.normalizeRaw(s.actualId) == number)).toList();

      if (sameInDb.isNotEmpty && mounted) {
        final existing = sameInDb.first;
        final linkChoice = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Numer $formattedId jest już w bazie'),
            content: Text(
              'Znaleziono wpis w bazie (IDL: ${existing.idl.isNotEmpty ? existing.idl : "brak"}).\n\n'
              'Czy chcesz powiązać ten punkt na planie z istniejącym rekordem w bazie, czy utworzyć nowy wiersz?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop('new_row'),
                child: const Text('Dalsza analiza'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop('link_existing'),
                child: const Text('Powiąż z istniejącym'),
              ),
            ],
          ),
        );
        if (linkChoice == null || !mounted) return;
        if (linkChoice == 'new_row') {
          forceNewRow = true;
          initialComment = 'powtórzony numer na planie - duplikat';
        } else {
          forceNewRow = false;
        }
      } else if (matches.isNotEmpty && mounted) {

        final mode = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Numer już istnieje'),
            content: Text(
              'Znaleziono ${matches.length} dopas. na mapie dla $formattedId. '
              'Możesz przejść do nich na mapie (nawigacja strzałkami jak w wyszukiwaniu) '
              'albo utworzyć nowy wiersz.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop('show_map'),
                child: const Text('Pokaż na mapie'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop('new_row'),
                child: const Text('Nowy wiersz'),
              ),
            ],
          ),
        );
        if (mode == null || !mounted) return;
        if (mode == 'show_map') {
          setState(() {
            _pendingAddSpot = (
              x: draft.x,
              y: draft.y,
              pageIndex: draft.pageIndex,
              pageW: draft.pageW,
              pageH: draft.pageH,
              id: formattedId,
              asNew: true,
            );
            _peekAddDraft = null;
            _conflictPins = matches;
            _conflictQueryId = formattedId;
            _conflictIndex = 0;
            _conflictSheetCount = null;
          _isBatchReviewMode = false;
            _lastHighlightedPinId = matches.first.id;
            _lastHighlightedId = matches.first.rawId;
          });
          _zoomToPins(matches);
          return;
        }
        forceNewRow = true;
        initialComment = 'powtórzony numer na planie - duplikat';
      }

      if (!mounted) return;
      setState(() => _peekAddDraft = null);
      await _continuePendingAddSpot(
        tapX: draft.x,
        tapY: draft.y,
        pageIndex: draft.pageIndex,
        pageW: draft.pageW,
        pageH: draft.pageH,
        formattedId: formattedId,
        forceNewRow: forceNewRow,
        initialComment: initialComment,
      );
    } finally {
      if (mounted) setState(() => _quickAddBusy = false);
    }
  }

  Future<void> _continuePendingAddSpot({
    required double tapX,
    required double tapY,
    required int pageIndex,
    required double pageW,
    required double pageH,
    required String formattedId,
    required bool forceNewRow,
    String? initialComment,
  }) async {
    if (forceNewRow) {
      final number = IdUtils.normalizeRaw(formattedId);
      bool hasNumber(LampStatus s) =>
          IdUtils.normalizeRaw(s.actualId.isNotEmpty ? s.actualId : s.baseId) == number;
      var same = (await LocalDb.instance.getAllStatusesMap()).values.where(hasNumber).toList();
      if (same.any((s) => s.idl.startsWith('TMP-'))) {
        // Pierwszy wpis musi dostać IDL z arkusza, zanim podepniemy drugi rzut.
        try {
          await GoogleSyncService.instance.flushOfflineQueue();
        } catch (e) {
          await GoogleSyncService.saveLastError('Drugi rzut: $e');
        }
        same = (await LocalDb.instance.getAllStatusesMap()).values.where(hasNumber).toList();
      }
      if (same.isNotEmpty) {
        final shouldCreateNew = await _resolveDuplicateChoice(
          tapX: tapX,
          tapY: tapY,
          pageIndex: pageIndex,
          pageW: pageW,
          pageH: pageH,
          formattedId: formattedId,
          number: number,
          same: same,
        );
        if (!shouldCreateNew) return;
      }
    }
    
    final effectiveRawId = forceNewRow ? 'brak-nowa oprawa' : formattedId;
    final existingStatus = !forceNewRow
        ? (_statuses[formattedId] ??
            _statuses.values.where((s) =>
                s.baseId.toLowerCase() == formattedId.toLowerCase() ||
                s.actualId.toLowerCase() == formattedId.toLowerCase()).firstOrNull)
        : null;
    final resolvedIdl =
        forceNewRow ? LocalDb.instance.allocateTempIdl() : (existingStatus?.idl ?? '');
    final newPin = LampPin(
      pdfName: _selectedPdf,
      pageIndex: pageIndex,
      rawId: effectiveRawId,
      currentId: formattedId,
      idl: resolvedIdl,
      x0: tapX - 18,
      y0: tapY - 10,
      x1: tapX + 18,
      y1: tapY + 10,
      pageWidth: pageW,
      pageHeight: pageH,
      isManualPin: true,
    );

        if (forceNewRow || existingStatus != null) {
      await LocalDb.instance.insertOrUpdateManualPin(newPin);
      _provisionalPin = newPin;
      if (mounted) {
        final updatedPins = _deduplicatePins(
          await LocalDb.instance.getPinsForPage(_selectedPdf, pageIndex),
        );
        setState(() {
          _pagePins = updatedPins;
          _pinStatusCache = _buildPinStatusCache(updatedPins, _statuses.values.toList());
          _lastHighlightedId = newPin.currentId;
        });
      }
    }

    final pickedCoords = GoogleSyncService.formatShortCoordEntry(_selectedPdf, tapX, tapY);
    String resolvedCoords = pickedCoords;
    if (!forceNewRow && existingStatus != null && existingStatus.coordsRaw.trim().isNotEmpty) {
      resolvedCoords = GoogleSyncService.mergeCoordEntries(existingStatus.coordsRaw, pickedCoords);
    }
    await _openLampActionSheet(
      newPin,
      prefilledScannedId: formattedId,
      prefilledCoords: resolvedCoords,
      initialComment: initialComment,
      initialAddAsNewRecord: forceNewRow,
      forceSaveCoords: true,
      appendCoordsMode: !forceNewRow,
      addNewExcelRowMode: forceNewRow,
      forceFreshStatus: forceNewRow,
    );
  }

  String _formatConflictBannerLabel(List<LampPin> pins, int idx, String? queryId, int? sheetCount) {
    final distinctPdfs = pins
        .map((p) => p.pdfName.trim())
        .where((name) => name.isNotEmpty)
        .toSet();
    final isTwoRzutSameLamp = pins.length == 2 && distinctPdfs.length == 2;
    final prefix = isTwoRzutSameLamp
        ? 'Oprawa na dwóch rzutach (${idx + 1}/${pins.length})'
        : 'Duplikat (${idx + 1}/${pins.length})';
    final qPart = (queryId != null && queryId.isNotEmpty) ? ' dla $queryId' : '';
    final sheetPart = sheetCount != null
        ? ' • Arkusz: $sheetCount wiersz${sheetCount == 1 ? '' : 'e'}'
        : '';
    return '$prefix$qPart$sheetPart — strzałki przełączają, dotknięcie otwiera';
  }

  @override
  Widget build(BuildContext context) {
    final activeDupPin =
        (_dupQueue.isNotEmpty && !_dupSummaryOpen && !_awaitingNewLocForRejectedDup)
            ? _dupQueue[_dupIndex]
            : null;

    final highlightedPin = activeDupPin ??
        _pendingVerifyPin ??
        _pagePins.where((p) {
          if (_lastHighlightedPinId != null && p.id == _lastHighlightedPinId) return true;
          return _lastHighlightedId != null &&
              p.rawId.toLowerCase() == _lastHighlightedId!.toLowerCase();
        }).firstOrNull;
    final highlightedStatus =
        highlightedPin != null ? _resolveStatusForPin(highlightedPin) : null;

    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        title: Text('Audyt (${_pagePins.length})'),
        actions: [
          IconButton(
            tooltip: 'Dzienne zestawienie wymiany',
            icon: const Icon(Icons.today_outlined),
            onPressed: () async { final statFilter = await StatisticsScreen.showDailySummaryDialog(context); await _applyStatMapFilter(statFilter); },
          ),
          IconButton(
            tooltip: 'Przybliż',
            icon: const Icon(Icons.zoom_in),
            onPressed: () => _stepZoom(1.5),
          ),
          IconButton(
            tooltip: 'Oddal',
            icon: const Icon(Icons.zoom_out),
            onPressed: () => _stepZoom(1 / 1.5),
          ),
          IconButton(
            tooltip: _deleteMode ? 'Wyłącz tryb skreślania' : 'Skreśl lampę z planu',
            icon: Icon(
              Icons.cancel_presentation,
              color: _deleteMode ? Colors.red : null,
            ),
            onPressed: () {
              setState(() {
                _deleteMode = !_deleteMode;
                _pendingVerifyPin = null;
                _pendingNewLampIdToPlace = null;
                _pendingRelocateBaseId = null;
              });
            },
          ),
          Stack(
            alignment: Alignment.center,
            children: [
              IconButton(
                tooltip: 'Synchronizuj z Google Drive',
                icon: _isSyncing
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.cloud_upload),
                onPressed: _triggerManualSync,
              ),
              if (_pendingSyncCount > 0)
                Positioned(
                  right: 6,
                  top: 6,
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: const BoxDecoration(color: Colors.red, shape: BoxShape.circle),
                    child: Text('$_pendingSyncCount', style: const TextStyle(color: Colors.white, fontSize: 10)),
                  ),
                ),
            ],
          ),
          IconButton(
            tooltip: 'Ustawienia',
            icon: const Icon(Icons.settings),
            onPressed: () async {
              final statFilter = await Navigator.of(context).push<StatMapFilterResult>(MaterialPageRoute(builder: (_) => const SettingsScreen()));
              await _reloadAll();
              await _applyStatMapFilter(statFilter);
            },
          ),
        ],
      ),
      body: Column(
        children: [
          ValueListenableBuilder<String>(
            valueListenable: GoogleSyncService.activity,
            builder: (_, text, __) => text.isEmpty
                ? const SizedBox.shrink()
                : Column(children: [
                    const LinearProgressIndicator(minHeight: 3),
                    FutureBuilder<int>(
                      future: LocalDb.instance.getPendingCount(),
                      builder: (_, n) => Text('$text  (w kolejce: ${n.data ?? '…'})',
                          style: const TextStyle(fontSize: 12)),
                    ),
                  ]),
          ),
          if (_pdfNames.isNotEmpty)
            Container(
              color: Colors.grey.shade200,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: DropdownButton<String>(
                isExpanded: true,
                value: _pdfNames.contains(_selectedPdf) ? _selectedPdf : _pdfNames.first,
                items: _pdfNames.map((n) => DropdownMenuItem(value: n, child: Text(n, overflow: TextOverflow.ellipsis))).toList(),
                onChanged: (val) async {
                  if (val == null) return;
                  setState(() {
                    _selectedPdf = val;
                    _selectedPage = 0;
                    _pendingVerifyPin = null;
                  });
                  await _loadPdfPageData(val, 0);
                },
              ),
            ),

          if (_pdfNames.isNotEmpty)
            Container(
              color: Colors.indigo.shade50,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      decoration: const InputDecoration(
                        hintText: 'Wyszukaj kod oprawy (wpisz ręcznie)...',
                        isDense: true,
                        filled: true,
                        fillColor: Colors.white,
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      ),
                      onSubmitted: (val) => _locateIdOnMap(val, openSheetAfter: false),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton.filled(
                    tooltip: 'Szukaj na planie',
                    onPressed: () => _locateIdOnMap(_searchCtrl.text, openSheetAfter: false),
                    icon: const Icon(Icons.search),
                  ),
                  const SizedBox(width: 4),
                  IconButton.filledTonal(
                    tooltip: 'Skanuj kod z oprawy',
                    onPressed: () => _startScanFlow(openSheetDirect: false),
                    icon: const Icon(Icons.qr_code_scanner),
                  ),
                ],
              ),
            ),


          if (_conflictPins.isNotEmpty)
  Container(
    width: double.infinity,
    color: Colors.amber.shade900,
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    child: Row(
      children: [
        const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 20),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            _formatConflictBannerLabel(_conflictPins, _conflictIndex, _conflictQueryId, _conflictSheetCount),
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
          ),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: 'Poprzedni duplikat',
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: _conflictIndex > 0 ? () => _stepConflictPin(-1) : null,
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: 'Następny duplikat',
          icon: const Icon(Icons.arrow_forward, color: Colors.white),
          onPressed: _conflictIndex < _conflictPins.length - 1 ? () => _stepConflictPin(1) : null,
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: 'Otwórz kartę wybranego duplikatu',
          icon: const Icon(Icons.edit_note, color: Colors.white),
          onPressed: _conflictPins.isNotEmpty
              ? () {
                  final selected = _conflictPins[_conflictIndex.clamp(0, _conflictPins.length - 1)];
                  _activeSheetPin = selected;
                  unawaited(
                    _openLampActionSheet(selected).whenComplete(
                      () => _focusExactPinAfterSheet(selected),
                    ),
                  );
                }
              : null,
        ),
        if (_pendingAddSpot != null)
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Colors.white, padding: EdgeInsets.zero),
            onPressed: () async {
              final pending = _pendingAddSpot!;
              setState(() {
                _pendingAddSpot = null;
                _pendingDuplicateChoice = null;
                _conflictPins = const [];
                _conflictQueryId = null;
                _conflictIndex = 0;
                _conflictSheetCount = null;
          _isBatchReviewMode = false;
              });
              await _continuePendingAddSpot(
                tapX: pending.x,
                tapY: pending.y,
                pageIndex: pending.pageIndex,
                pageW: pending.pageW,
                pageH: pending.pageH,
                formattedId: pending.id,
                forceNewRow: pending.asNew,
                initialComment: pending.asNew ? 'powtórzony numer na planie - duplikat' : null,
              );
            },
            child: const Text('Dodaj', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: _pendingDuplicateChoice != null ? 'Wróć do wyboru duplikatu' : 'Zamknij',
          icon: Icon(
            _pendingDuplicateChoice != null ? Icons.undo : Icons.close,
            color: Colors.white,
          ),
          onPressed: () {
            final shouldResumeDuplicate = _pendingDuplicateChoice != null;
            setState(() {
              _conflictPins = const [];
              _conflictQueryId = null;
              _conflictIndex = 0;
              _conflictSheetCount = null;
          _isBatchReviewMode = false;
            });
            if (shouldResumeDuplicate) {
              unawaited(_resumePendingDuplicateChoiceIfAny());
            }
          },
        ),
      ],
    ),
  ),

          if (activeDupPin != null)
            Container(
              width: double.infinity,
              color: Colors.amber.shade900,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Duplikat ${_dupIndex + 1} z ${_dupQueue.length}: ${activeDupPin.rawId}',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(backgroundColor: Colors.green, foregroundColor: Colors.white),
                        icon: const Icon(Icons.check, size: 16),
                        label: const Text('Dobra lokalizacja', style: TextStyle(fontSize: 12)),
                        onPressed: () => _recordDupDecision(isGood: true),
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white70),
                        ),
                        icon: const Icon(Icons.close, size: 16),
                        label: const Text('Błędna lokalizacja', style: TextStyle(fontSize: 12)),
                        onPressed: () => _recordDupDecision(isGood: false),
                      ),
                      TextButton(
                        onPressed: _cancelDuplicateVerification,
                        child: const Text('Anuluj', style: TextStyle(color: Colors.white70, fontSize: 12)),
                      ),
                    ],
                  ),
                ],
              ),
            ),

          if (_dupSummaryOpen)
            Container(
              width: double.infinity,
              color: Colors.indigo.shade900,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Podsumowanie dubli (${_dupOriginalBaseId ?? ""}): '
                    'dobre=${_dupGoodPins.length}, błędne=${_dupBadPins.length}',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(backgroundColor: Colors.green, foregroundColor: Colors.white),
                        icon: const Icon(Icons.done_all, size: 16),
                        label: Text(
                          _dupGoodPins.isEmpty ? 'Wskaż nową lokalizację' : 'Zatwierdź',
                          style: const TextStyle(fontSize: 12),
                        ),
                        onPressed: _confirmDuplicateVerification,
                      ),
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white70),
                        ),
                        onPressed: () {
                          setState(() {
                            _dupSummaryOpen = false;
                            _dupIndex = 0;
                            _dupGoodPins.clear();
                            _dupBadPins.clear();
                          });
                        },
                        child: const Text('Wróć', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                ],
              ),
            ),

          if (_awaitingNewLocForRejectedDup)
            Container(
              width: double.infinity,
              color: Colors.deepPurple.shade800,
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  const Icon(Icons.add_location_alt, color: Colors.white),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Wszystkie duble odrzucone — wskaż nową lokalizację na planie dla ${_dupNewActualId ?? _dupOriginalBaseId ?? ""}',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: _cancelDuplicateVerification,
                  ),
                ],
              ),
            ),

          if (_diagEnabled && _diagInfo != null)
            Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: Colors.amber.shade100,
                border: Border.all(color: Colors.amber.shade700, width: 1.5),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Row(
                children: [
                  Icon(Icons.gps_fixed, size: 15, color: Colors.amber.shade900),
                  const SizedBox(width: 6),
                  Expanded(
                    child: SelectableText(
                      _diagInfo!,
                      style: const TextStyle(fontSize: 10.5, fontFamily: 'monospace', color: Colors.black87),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Kopiuj dane diagnostyczne',
                    icon: const Icon(Icons.copy, size: 15),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: _diagInfo!));
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Skopiowano dane współrzędnych')),
                      );
                    },
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Ukryj pasek diagnostyczny',
                    icon: const Icon(Icons.close, size: 15),
                    onPressed: () => setState(() => _diagInfo = null),
                  ),
                ],
              ),
            ),

          if (_deleteMode)
            Container(
              width: double.infinity,
              color: Colors.red.shade800,
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  const Icon(Icons.block, color: Colors.white),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Dotknij na planie lampę, którą chcesz skreślić na czerwono',
                      style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () => setState(() => _deleteMode = false),
                  ),
                ],
              ),
            ),

          if (_pendingVerifyPin != null && activeDupPin == null)
            Container(
              width: double.infinity,
              color: Colors.blue.shade900,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Oprawa: ${_pendingVerifyPin!.displayId}'
                    '${highlightedStatus != null && highlightedStatus.hasBattery ? " • Bateria: ${highlightedStatus.batteryCapacity}" : ""}'
                    '${highlightedStatus != null && highlightedStatus.hasModule ? " • Moduł: ${highlightedStatus.moduleSpec.isNotEmpty ? highlightedStatus.moduleSpec : "OK"}" : ""}',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.green,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        ),
                        icon: const Icon(Icons.check, size: 16),
                        label: const Text('Szczegóły / Edytuj', style: TextStyle(fontSize: 12)),
                        onPressed: () async {
                          final pin = _pendingVerifyPin!;
                          final scanned = _pendingVerifyScannedId;
                          setState(() => _pendingVerifyPin = null);
                          await _openLampActionSheet(pin, prefilledScannedId: scanned);
                        },
                      ),
                      TextButton(
                        onPressed: () => setState(() => _pendingVerifyPin = null),
                        child: const Text('Ukryj', style: TextStyle(color: Colors.white70, fontSize: 12)),
                      ),
                    ],
                  ),
                ],
              ),
            ),

          if (_pendingNewLampIdToPlace != null)
            Container(
              width: double.infinity,
              color: Colors.amber.shade800,
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  const Icon(Icons.touch_app, color: Colors.white),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Dotknij na rzucie miejsce nowej oprawy $_pendingNewLampIdToPlace',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () => setState(() => _pendingNewLampIdToPlace = null),
                  ),
                ],
              ),
            ),

          if (_pendingMapPinPick != null)
            Container(
              width: double.infinity,
              color: Colors.indigo.shade800,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: [
                  const Icon(Icons.touch_app, color: Colors.white, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _pendingMapPinPick!.bannerText,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white, size: 18),
                    onPressed: () => setState(() { _pendingMapPinPick = null; _conflictPins = const []; }),
                  ),
                ],
              ),
            ),
          if (_pendingRelocateBaseId != null)
            Container(
              width: double.infinity,
              color: Colors.deepOrange.shade800,
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  const Icon(Icons.edit_location_alt, color: Colors.white),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Dotknij nowe miejsce dla oprawy $_pendingRelocateBaseId (ramka zostanie przesunięta w nowe miejsce)',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () => setState(() => _pendingRelocateBaseId = null),
                  ),
                ],
              ),
            ),

          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: _pdfNames.isEmpty || _selectedPdfFilePath == null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.map_outlined, size: 64, color: Colors.grey),
                          const SizedBox(height: 12),
                          const Text('Brak wczytanych rzutów PDF.\nWejdź w Ustawienia i dodaj pliki PDF.', textAlign: TextAlign.center),
                          const SizedBox(height: 16),
                          ElevatedButton.icon(
                            onPressed: () async {
                              await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
                              await _reloadAll();
                            },
                            icon: const Icon(Icons.settings),
                            label: const Text('Otwórz Ustawienia'),
                          ),
                        ],
                      ),
                    ),
                  )
                : PdfViewer.file(
                    _selectedPdfFilePath!,
                    key: ValueKey(_selectedPdfFilePath),
                    controller: _pdfController,
                    params: PdfViewerParams(
                      panEnabled: true,
                      scaleEnabled: true,
                      backgroundColor: Colors.white,
                      onViewerReady: (document, controller) {
                        final pendingZoom = _pendingZoomAfterPdfLoad;
                        if (pendingZoom != null &&
                            pendingZoom.pdfName == _selectedPdf &&
                            mounted) {
                          _pendingZoomAfterPdfLoad = null;
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted) _zoomToPin(pendingZoom);
                          });
                        }
                      },
                      pageOverlaysBuilder: (context, pageRect, page) {
                        if (page.pageNumber != _selectedPage + 1) {
                          return const [];
                        }
                        final scale = pageRect.width / page.width;
                        return [
                          Positioned.fill(
                            child: IgnorePointer(
                              child: RepaintBoundary(
                                child: CustomPaint(
                                  painter: _PinsOverlayPainter(
                                    pins: _pagePins,
                                    visualOffsetX: _visualOffsetX,
                                    visualOffsetY: _visualOffsetY,
                                    pinStatusCache: _pinStatusCache,
                                    statuses: _statuses,
                                    scale: scale,
                                    zoom: _currentZoom,
                                    lastHighlightedPinId: highlightedPin?.id ?? _lastHighlightedPinId,
                                    lastHighlightedId: highlightedPin?.rawId ?? _lastHighlightedId,
                                    conflictPins: _conflictPins,
                                    dupQueue: _dupQueue,
                                    activeDupPinId: activeDupPin?.id,
                                    diagEnabled: _diagEnabled,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Positioned.fill(
                            child: GestureDetector(
                              behavior: HitTestBehavior.translucent,
                              onTapUp: (details) => _handleTapOnPage(
                                details.localPosition,
                                pageRect.size,
                                page,
                              ),
                              onLongPressStart: (details) => _handleLongPressOnPage(
                                details.localPosition,
                                pageRect.size,
                                page,
                              ),
                            ),
                          ),
                        ];
                      },
                    ),
                  ),
                ),
                if (_peekAddDraft != null)
                  Align(
                    alignment: Alignment.topCenter,
                    child: Material(
                                  color: Colors.indigo.shade900.withOpacity(0.78),
                                  elevation: 4,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Row(
                                          children: [
                                            const Icon(Icons.add_location_alt, color: Colors.white, size: 18),
                                            const SizedBox(width: 6),
                                            Expanded(
                                              child: TextField(
                                                controller: _quickAddIdCtrl,
                                                style: const TextStyle(color: Colors.white, fontSize: 13),
                                                decoration: InputDecoration(
                                                  isDense: true,
                                                  hintText: 'Wpisz numer z planu (mapa działa pod spodem)',
                                                  hintStyle: const TextStyle(color: Colors.white70, fontSize: 12),
                                                  filled: true,
                                                  fillColor: Colors.black.withOpacity(0.28),
                                                  contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                                  border: OutlineInputBorder(
                                                    borderRadius: BorderRadius.circular(6),
                                                    borderSide: BorderSide.none,
                                                  ),
                                                ),
                                                onSubmitted: (_) => _submitQuickAddBar(),
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            IconButton(
                                              visualDensity: VisualDensity.compact,
                                              tooltip: 'Skanuj',
                                              icon: const Icon(Icons.qr_code_scanner, color: Colors.white, size: 20),
                                              onPressed: _quickAddBusy ? null : _scanForQuickAddBar,
                                            ),
                                            FilledButton(
                                              style: FilledButton.styleFrom(
                                                visualDensity: VisualDensity.compact,
                                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                              ),
                                              onPressed: _quickAddBusy ? null : _submitQuickAddBar,
                                              child: const Text('Dalej', style: TextStyle(fontSize: 12)),
                                            ),
                                            IconButton(
                                              visualDensity: VisualDensity.compact,
                                              icon: const Icon(Icons.close, color: Colors.white, size: 20),
                                              onPressed: () => setState(() => _peekAddDraft = null),
                                            ),
                                          ],
                                        ),
                                                                              ],
                                    ),
                                  ),
                                ),
                  ),
              ],
            )),
        ],
      ),
    );
  }

  Future<void> _applyStatMapFilter(StatMapFilterResult? statFilter) async {
    if (statFilter == null || statFilter.normIds.isEmpty || !mounted) return;
    final matchedPins = _dedupPinsForConflict((await LocalDb.instance.getAllPins())
        .where((p) => statFilter.normIds.contains(IdUtils.normalizeRaw(p.rawId)) || (p.currentId.isNotEmpty && statFilter.normIds.contains(IdUtils.normalizeRaw(p.currentId))))
        .toList());
    if (matchedPins.isEmpty || !mounted) return;
    final first = matchedPins.first;
    if (_selectedPdf != first.pdfName || _selectedPage != first.pageIndex) {
      setState(() { _selectedPdf = first.pdfName; _selectedPage = first.pageIndex; });
      await _loadPdfPageData(first.pdfName, first.pageIndex);
    }
    if (!mounted) return;
    setState(() {
      _conflictPins = matchedPins;
      _isBatchReviewMode = true;
      _conflictQueryId = statFilter.title;
      _conflictIndex = 0;
      _conflictSheetCount = matchedPins.length;
      _lastHighlightedPinId = first.id;
      _lastHighlightedId = first.rawId;
    });
    Future.delayed(const Duration(milliseconds: 150), () { if (mounted) _zoomToPin(first); });
  }
}

class _PinsOverlayPainter extends CustomPainter {
  final List<LampPin> pins;
  final double visualOffsetX;
  final double visualOffsetY;
  final Map<String, LampStatus> pinStatusCache;
  final LampStatusMap statuses;
  final double scale;
  final double zoom;
  final int? lastHighlightedPinId;
  final String? lastHighlightedId;
  final List<LampPin> conflictPins;
  final List<LampPin> dupQueue;
  final int? activeDupPinId;
  final bool diagEnabled;

  final Paint highlightPaintCache = Paint()..style = PaintingStyle.stroke;
  final Paint highlightFillCache = Paint()..style = PaintingStyle.fill;

  _PinsOverlayPainter({
    required this.pins,
    this.visualOffsetX = 0.0,
    this.visualOffsetY = 0.0,
    required this.pinStatusCache,
    required this.statuses,
    required this.scale,
    required this.zoom,
    this.lastHighlightedPinId,
    this.lastHighlightedId,
    this.conflictPins = const [],
    this.dupQueue = const [],
    this.activeDupPinId,
    this.diagEnabled = false,
  });

  bool _isInDupQueue(LampPin pin) {
    if (dupQueue.isEmpty) return false;
    return dupQueue.any((d) {
      if (pin.id != null && d.id != null && pin.id == d.id) return true;
      return d.rawId.toLowerCase() == pin.rawId.toLowerCase() &&
          (d.centerX - pin.centerX).abs() < 2.0 &&
          (d.centerY - pin.centerY).abs() < 2.0;
    });
  }

  bool _isConflictPin(LampPin pin) {
    if (conflictPins.isEmpty) return false;
    return conflictPins.any((c) {
      if (pin.id != null && c.id != null && pin.id == c.id) return true;
      return c.rawId.toLowerCase() == pin.rawId.toLowerCase() &&
          (c.centerX - pin.centerX).abs() < 2.0 &&
          (c.centerY - pin.centerY).abs() < 2.0;
    });
  }

  void _drawHighlightHalo(Canvas canvas, Rect rect, double safeZoom, bool isActiveDup, bool isDupMember) {
    final double pad = (4.5 / safeZoom).clamp(2.0, 6.0);
    final haloRect = rect.inflate(pad);

    if (isActiveDup) {
      highlightFillCache.color = const Color(0xFFFF6D00).withOpacity(0.35);
      canvas.drawRect(haloRect, highlightFillCache);
      highlightPaintCache
        ..color = const Color(0xFFFF6D00)
        ..strokeWidth = (3.6 / safeZoom).clamp(1.6, 4.4);
      canvas.drawRect(haloRect, highlightPaintCache);
    } else if (isDupMember) {
      highlightFillCache.color = const Color(0xFFFFEE58).withOpacity(0.42);
      canvas.drawRect(haloRect, highlightFillCache);
      highlightPaintCache
        ..color = const Color(0xFFF57F17)
        ..strokeWidth = (3.0 / safeZoom).clamp(1.4, 3.8);
      canvas.drawRect(haloRect, highlightPaintCache);
    } else {
      highlightFillCache.color = const Color(0xFFFFEE58).withOpacity(0.48);
      canvas.drawRect(haloRect, highlightFillCache);
      highlightPaintCache
        ..color = const Color(0xFFF57F17)
        ..strokeWidth = (3.2 / safeZoom).clamp(1.5, 4.0);
      canvas.drawRect(haloRect, highlightPaintCache);
    }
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

  @override
  void paint(Canvas canvas, Size size) {
    final safeZoom = zoom.clamp(1.0, 24.0);
    final Paint strokePaint = Paint()..style = PaintingStyle.stroke;
    final Paint fillPaint = Paint()..style = PaintingStyle.fill;
    final Paint delStroke = Paint()..style = PaintingStyle.stroke;

    for (final pin in pins) {
      final key =
          '${pin.id ?? -1}|${pin.rawId.toLowerCase()}|${pin.centerX.toStringAsFixed(1)}|${pin.centerY.toStringAsFixed(1)}';
      final st = pinStatusCache[key] ??
          (pin.idl.trim().isNotEmpty ||
                  (pin.isManualPin && pin.rawId.toLowerCase().startsWith('brak-nowa'))
              ? null
              : (statuses[pin.rawId.toLowerCase()] ??
                  (pin.currentId.isNotEmpty ? statuses[pin.currentId.toLowerCase()] : null)));

      double left = ((pin.x0 < pin.x1 ? pin.x0 : pin.x1) + visualOffsetX) * scale;
      double right = ((pin.x0 > pin.x1 ? pin.x0 : pin.x1) + visualOffsetX) * scale;
      double top = ((pin.y0 < pin.y1 ? pin.y0 : pin.y1) + visualOffsetY) * scale;
      double bottom = ((pin.y0 > pin.y1 ? pin.y0 : pin.y1) + visualOffsetY) * scale;

      if (right <= left || bottom <= top) continue;

      final bool isDupMember = _isInDupQueue(pin);
      final bool isActiveDup = activeDupPinId != null && pin.id == activeDupPinId;
      final bool isConflictPin = _isConflictPin(pin);

      final bool isSelected = isConflictPin ||
          isDupMember ||
          (lastHighlightedPinId != null && pin.id == lastHighlightedPinId) ||
          (lastHighlightedPinId == null &&
              lastHighlightedId != null &&
              (pin.rawId.toLowerCase() == lastHighlightedId!.toLowerCase() ||
                  pin.currentId.toLowerCase() == lastHighlightedId!.toLowerCase()));

      final bool isDeleted = st?.isDeleted ?? false;
      final bool hasBattery = !isDeleted && (st?.hasBattery ?? false);
      final bool hasModule = !isDeleted && (st?.hasModule ?? false);
      final bool hasCommentOnly = !isDeleted &&
          !hasBattery &&
          !hasModule &&
          st != null &&
          _hasNonAuditComment(st.comment);

      if (isDeleted) {
        final rect = Rect.fromLTRB(left, top, right, bottom);
        delStroke
          ..color = const Color(0xFFD50000)
          ..strokeWidth = (2.0 / safeZoom).clamp(0.8, 2.8);
        canvas.drawRect(rect, delStroke);
        canvas.drawLine(rect.topLeft, rect.bottomRight, delStroke);
        canvas.drawLine(rect.bottomLeft, rect.topRight, delStroke);
        if (pin.isManualPin) {
          final double shortDim = min(rect.width, rect.height);
          final double fs = (shortDim * 0.55).clamp(5.5, 10.0);
          final tp = TextPainter(
            text: TextSpan(
              text: pin.displayId,
              style: TextStyle(
                color: const Color(0xFFD50000),
                fontSize: fs,
                fontWeight: FontWeight.bold,
              ),
            ),
            textDirection: ui.TextDirection.ltr,
            ellipsis: '…',
            maxLines: 1,
          )..layout(maxWidth: rect.width * 1.6);
          tp.paint(
            canvas,
            Offset(
              rect.center.dx - tp.width / 2.0,
              rect.center.dy - tp.height / 2.0,
            ),
          );
        }
        if (isSelected) {
          _drawHighlightHalo(canvas, rect, safeZoom, isActiveDup, isDupMember);
        }
        continue;
      }

      final double cx = (left + right) / 2.0;
      final double cy = (top + bottom) / 2.0;
      final double origW = right - left;
      final double origH = bottom - top;
      final bool isVerticalBox = origH > (origW * 1.2);

      if (!hasBattery && !hasModule && !hasCommentOnly) {
        final Color blueBorder = isActiveDup
            ? const Color(0xFFFF6D00)
            : (isDupMember ? const Color(0xFFF9A825) : const Color(0xFF1565C0));

        if (pin.isManualPin) {
          final String displayNum = (st != null &&
                  st.actualId.trim().isNotEmpty &&
                  st.actualId.trim().toLowerCase() != 'brak')
              ? st.actualId.trim()
              : (pin.currentId.trim().isNotEmpty ? pin.currentId.trim() : pin.rawId.trim());
          final double shortDim = isVerticalBox ? origW : origH;
          final double longDim = isVerticalBox ? origH : origW;
          final double fontSize = (shortDim * 0.65).clamp(6.5, 10.5);

          final textPainter = TextPainter(
            text: TextSpan(
              text: displayNum,
              style: TextStyle(
                color: const Color(0xFF0D47A1),
                fontSize: fontSize,
                fontWeight: FontWeight.bold,
              ),
            ),
            textDirection: ui.TextDirection.ltr,
            ellipsis: '…',
            maxLines: 1,
          )..layout();

          final double maxLabelLong = max(longDim * 1.85, 138.0);
          final double desiredLong =
              (textPainter.width + (8.0 * scale).clamp(4.0, 12.0)).clamp(longDim, maxLabelLong);
          final double desiredShort = shortDim.clamp(6.0, 15.0);

          final rect = Rect.fromCenter(
            center: isVerticalBox
                ? Offset(cx - (0.8 * scale).clamp(0.0, 1.5), cy)
                : Offset(cx, cy - (0.8 * scale).clamp(0.0, 1.5)),
            width: isVerticalBox ? desiredShort : desiredLong,
            height: isVerticalBox ? desiredLong : desiredShort,
          );

          fillPaint.color = const Color(0xFFE3F2FD).withOpacity(0.92);
          canvas.drawRect(rect, fillPaint);

          strokePaint
            ..color = blueBorder
            ..strokeWidth = (1.8 / safeZoom).clamp(0.8, 2.8);
          canvas.drawRect(rect, strokePaint);

          if (isVerticalBox) {
            textPainter.layout(maxWidth: max(0.0, rect.height - 4.0));
            canvas.save();
            canvas.translate(rect.center.dx, rect.center.dy);
            canvas.rotate(-pi / 2);
            textPainter.paint(
              canvas,
              Offset(-textPainter.width / 2.0, -textPainter.height / 2.0),
            );
            canvas.restore();
          } else {
            textPainter.layout(maxWidth: max(0.0, rect.width - 4.0));
            final double tx = rect.left + ((rect.width - textPainter.width) / 2.0).clamp(0.0, double.infinity);
            final double ty = rect.top + ((rect.height - textPainter.height) / 2.0).clamp(0.0, double.infinity);
            textPainter.paint(canvas, Offset(tx, ty));
          }

          if (isSelected) {
            _drawHighlightHalo(canvas, rect, safeZoom, isActiveDup, isDupMember);
          }
          continue;
        }

        final double compactW = isVerticalBox ? origW.clamp(5.0, 11.0) : origW.clamp(12.0, 88.0);
        final double compactH = isVerticalBox ? origH.clamp(12.0, 88.0) : origH.clamp(5.0, 11.0);
        final rect = Rect.fromCenter(
          center: isVerticalBox
              ? Offset(cx - (1.2 * scale).clamp(0.5, 2.0), cy)
              : Offset(cx, cy - (1.2 * scale).clamp(0.5, 2.0)),
          width: compactW,
          height: compactH,
        );

        strokePaint
          ..color = blueBorder
          ..strokeWidth = (1.8 / safeZoom).clamp(0.8, 2.6);
        canvas.drawRect(rect, strokePaint);

        if (isSelected) {
          _drawHighlightHalo(canvas, rect, safeZoom, isActiveDup, isDupMember);
        }
        continue;
      }

      Color pastelFill;
      Color borderColor;
      String suffix;
      Color textColor = Colors.black;

      if (hasBattery) {
        pastelFill = const Color(0xFFF3E5F5).withOpacity(0.92);
        borderColor = isActiveDup
            ? const Color(0xFFFF6D00)
            : (isDupMember ? const Color(0xFFF9A825) : const Color(0xFF7B1FA2));
        suffix = (st != null && st.hasModule) ? '_BM' : '_B';
        textColor = hasModule ? const Color(0xFFD50000) : Colors.black;
      } else if (hasModule) {
        pastelFill = const Color(0xFFFFCDD2).withOpacity(0.96);
        borderColor = isActiveDup
            ? const Color(0xFFFF6D00)
            : (isDupMember ? const Color(0xFFF9A825) : const Color(0xFFD32F2F));
        suffix = '_M';
        textColor = Colors.black;
      } else {
        pastelFill = const Color(0xFFE8F5E9).withOpacity(0.92);
        borderColor = isActiveDup
            ? const Color(0xFFFF6D00)
            : (isDupMember ? const Color(0xFFF9A825) : const Color(0xFF2E7D32));
        suffix = (st != null && _hasNonAuditComment(st.comment)) ? '_U' : '';
        textColor = Colors.black;
      }

      final String displayNum = (st != null &&
              st.actualId.trim().isNotEmpty &&
              st.actualId.trim().toLowerCase() != 'brak')
          ? st.actualId.trim()
          : (pin.currentId.trim().isNotEmpty ? pin.currentId.trim() : pin.rawId.trim());

      final double shortDim = isVerticalBox ? origW : origH;
      final double longDim = isVerticalBox ? origH : origW;
      final double fontSize = (shortDim * 0.65).clamp(6.5, 10.5);
      // Stary sufiks zapisany w numerze nie może się dublować z nowym.
      final String cleanNum =
          displayNum.replaceFirst(RegExp(r'_(BM|B|M|U|D\d*)$', caseSensitive: false), '');
      final String fullLabel = '$cleanNum$suffix';

      final textPainter = TextPainter(
        text: TextSpan(
          text: fullLabel,
          style: TextStyle(
            color: textColor,
            fontSize: fontSize,
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: ui.TextDirection.ltr,
        ellipsis: '…',
        maxLines: 1,
      )..layout();

      final double maxLabelLong = max(longDim * 1.85, 138.0);
      final double desiredLong =
          (textPainter.width + (8.0 * scale).clamp(4.0, 12.0)).clamp(longDim, maxLabelLong);
      final double desiredShort = shortDim.clamp(6.0, 15.0);

      final rect = Rect.fromCenter(
        center: isVerticalBox
            ? Offset(cx - (0.8 * scale).clamp(0.0, 1.5), cy)
            : Offset(cx, cy - (0.8 * scale).clamp(0.0, 1.5)),
        width: isVerticalBox ? desiredShort : desiredLong,
        height: isVerticalBox ? desiredLong : desiredShort,
      );

      fillPaint.color = pastelFill;
      canvas.drawRect(rect, fillPaint);

      strokePaint
        ..color = borderColor
        ..strokeWidth = (1.8 / safeZoom).clamp(0.8, 2.8);
      canvas.drawRect(rect, strokePaint);

      if (isVerticalBox) {
        textPainter.layout(maxWidth: max(0.0, rect.height - 4.0));
        canvas.save();
        canvas.translate(rect.center.dx, rect.center.dy);
        canvas.rotate(-pi / 2);
        textPainter.paint(
          canvas,
          Offset(-textPainter.width / 2.0, -textPainter.height / 2.0),
        );
        canvas.restore();
      } else {
        textPainter.layout(maxWidth: max(0.0, rect.width - 4.0));
        final double tx = rect.left + ((rect.width - textPainter.width) / 2.0).clamp(0.0, double.infinity);
        final double ty = rect.top + ((rect.height - textPainter.height) / 2.0).clamp(0.0, double.infinity);
        textPainter.paint(canvas, Offset(tx, ty));
      }

      if (isSelected) {
        _drawHighlightHalo(canvas, rect, safeZoom, isActiveDup, isDupMember);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PinsOverlayPainter oldDelegate) {
    return oldDelegate.pins != pins ||
        oldDelegate.visualOffsetX != visualOffsetX ||
        oldDelegate.visualOffsetY != visualOffsetY ||
        oldDelegate.pinStatusCache != pinStatusCache ||
        oldDelegate.scale != scale ||
        oldDelegate.zoom != zoom ||
        oldDelegate.lastHighlightedPinId != lastHighlightedPinId ||
        oldDelegate.lastHighlightedId != lastHighlightedId ||
        oldDelegate.conflictPins != conflictPins ||
        oldDelegate.dupQueue != dupQueue ||
        oldDelegate.activeDupPinId != activeDupPinId ||
        oldDelegate.diagEnabled != diagEnabled;
  }
}
