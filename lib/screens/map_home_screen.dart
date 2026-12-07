import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

class _MapHomeScreenState extends State<MapHomeScreen> {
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
  final TextEditingController _searchCtrl = TextEditingController();

  int? _lastHighlightedPinId;
  String? _lastHighlightedId;
  LampPin? _pendingVerifyPin;
  String? _pendingVerifyScannedId;
  String? _diagInfo;

  String? _pendingRelocateBaseId;
  String? _pendingNewLampIdToPlace;

  final PdfViewerController _pdfController = PdfViewerController();
  double _currentZoom = 1.0;

  @override
  void initState() {
    super.initState();
    _pdfController.addListener(_onPdfCameraChanged);
    _reloadAll();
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
    _pdfController.removeListener(_onPdfCameraChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  String _pinKey(LampPin pin) {
    return '${pin.id ?? -1}|${pin.rawId.toLowerCase()}|${pin.centerX.toStringAsFixed(1)}|${pin.centerY.toStringAsFixed(1)}';
  }

  Map<String, LampStatus> _buildPinStatusCache(List<LampPin> pins, List<LampStatus> allStatuses) {
    final Map<String, LampStatus> cache = {};
    if (pins.isEmpty || allStatuses.isEmpty) return cache;

    final Map<String, List<LampStatus>> byNormId = {};
    for (final st in allStatuses) {
      final b = IdUtils.normalizeRaw(st.baseId).toLowerCase();
      if (b.isNotEmpty) {
        byNormId.putIfAbsent(b, () => []).add(st);
      }
      if (st.actualId.trim().isNotEmpty && st.actualId.trim().toLowerCase() != 'brak') {
        final a = IdUtils.normalizeRaw(st.actualId).toLowerCase();
        if (a.isNotEmpty && a != b) {
          byNormId.putIfAbsent(a, () => []).add(st);
        }
      }
    }

    for (final pin in pins) {
      final normRaw = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
      final normCur = IdUtils.normalizeRaw(pin.currentId).toLowerCase();

      final List<LampStatus> candidates = [
        ...?byNormId[normRaw],
        if (normCur.isNotEmpty && normCur != normRaw) ...?byNormId[normCur],
      ];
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
        if (st.pinX != null && st.pinY != null) {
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
    return _statuses[pin.rawId.toLowerCase()] ??
        (pin.currentId.isNotEmpty ? _statuses[pin.currentId.toLowerCase()] : null);
  }

  String _buildDiagText(LampPin pin) {
    final page = _pdfController.isReady
        ? _pdfController.pages.where((pg) => pg.pageNumber == pin.pageIndex + 1).firstOrNull
        : null;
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

  double _pinBoxArea(LampPin pin) {
    final w = (pin.x1 - pin.x0).abs();
    final h = (pin.y1 - pin.y0).abs();
    return (w > 0 ? w : 1.0) * (h > 0 ? h : 1.0);
  }

  bool _shouldKeepCandidatePin(LampPin candidate, LampPin existing) {
    final candArea = _pinBoxArea(candidate);
    final existArea = _pinBoxArea(existing);
    final bool candOversized = candArea > existArea * 2.5;
    final bool existOversized = existArea > candArea * 2.5;

    if (candOversized && !existOversized) return false;
    if (existOversized && !candOversized) return true;
    if (candidate.isManualPin && !existing.isManualPin) return true;
    if (!candidate.isManualPin && existing.isManualPin) return false;
    return candArea < existArea;
  }

  List<LampPin> _deduplicatePins(List<LampPin> rawPins) {
    final List<LampPin> result = [];

    for (final pin in rawPins) {
      final normId = IdUtils.normalizeRaw(pin.rawId).toLowerCase();
      int? matchedIdx;

      for (int i = 0; i < result.length; i++) {
        final existing = result[i];
        final existingNorm = IdUtils.normalizeRaw(existing.rawId).toLowerCase();
        final dist = sqrt(
          pow(pin.centerX - existing.centerX, 2) + pow(pin.centerY - existing.centerY, 2),
        );

        final bool sameId = normId.isNotEmpty && normId == existingNorm;
        if (sameId && dist < 45.0) {
          matchedIdx = i;
          break;
        }
        if (dist < 10.0 && (sameId || normId.isEmpty || existingNorm.isEmpty)) {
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

    return result;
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
    final prefs = await SharedPreferences.getInstance();
    final diagPref = prefs.getBool('diag_coords_enabled') ?? false;
    final appDir = await getApplicationDocumentsDirectory();
    final combinedSet = <String>{};

    for (final n in prefs.getStringList('loaded_pdfs') ?? const <String>[]) {
      final clean = p.basename(n.trim());
      if (clean.isNotEmpty) combinedSet.add(clean);
    }

    final allPins = await LocalDb.instance.getAllPins();
    for (final pin in allPins) {
      final clean = p.basename(pin.pdfName.trim());
      if (clean.isNotEmpty) combinedSet.add(clean);
    }

    for (final folder in ['rzuty_pdf', 'pdfs']) {
      final dir = Directory(p.join(appDir.path, folder));
      if (dir.existsSync()) {
        for (final entity in dir.listSync()) {
          if (entity is File && entity.path.toLowerCase().endsWith('.pdf')) {
            combinedSet.add(p.basename(entity.path));
          }
        }
      }
    }

    final pdfs = combinedSet.toList()..sort();
    await prefs.setStringList('loaded_pdfs', pdfs);

    final statusesMap = await LocalDb.instance.getAllStatusesMap();
    final uniqueStatuses = <String, LampStatus>{};
    for (final s in statusesMap.values) {
      uniqueStatuses[s.baseId.toLowerCase()] = s;
    }
    final pending = await LocalDb.instance.getPendingCount();

    final selectedPdfNext = pdfs.isEmpty
        ? ''
        : (_selectedPdf.isEmpty || !pdfs.contains(_selectedPdf) ? pdfs.first : _selectedPdf);

    List<LampPin> pagePinsNext = [];
    String? resolvedPathNext;
    if (selectedPdfNext.isNotEmpty) {
      final rawPins = await LocalDb.instance.getPinsForPage(selectedPdfNext, _selectedPage);
      pagePinsNext = _deduplicatePins(rawPins);
      resolvedPathNext = await _findExistingPdfFile(selectedPdfNext);
    }

    final pinCacheNext = _buildPinStatusCache(pagePinsNext, uniqueStatuses.values.toList());

    if (!mounted) return;
    setState(() {
      _diagEnabled = diagPref;
      if (!_diagEnabled) _diagInfo = null;
      _pdfNames = pdfs;
      _selectedPdf = selectedPdfNext;
      _selectedPdfFilePath = resolvedPathNext;
      _pagePins = pagePinsNext;
      _statuses = statusesMap;
      _pinStatusCache = pinCacheNext;
      _pendingSyncCount = pending;
    });
  }

  Future<void> _loadPdfPageData(String pdfName, int pageIndex) async {
    final rawPins = await LocalDb.instance.getPinsForPage(pdfName, pageIndex);
    final pins = _deduplicatePins(rawPins);
    final resolvedPath = await _findExistingPdfFile(pdfName);
    final allStatuses = _statuses.values.toList();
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
    final pageNumber = pin.pageIndex + 1;
    final page = _pdfController.pages.where((pg) => pg.pageNumber == pageNumber).firstOrNull;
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

  Future<void> _locateIdOnMap(String rawQuery, {bool openSheetAfter = false}) async {
    final clean = rawQuery.trim();
    if (clean.isEmpty) return;

    final formattedId = IdUtils.formatMacId(clean);
    LampPin? foundPin = await LocalDb.instance.findPinByAnyId(
      formattedId,
      preferredPdf: _selectedPdf,
      preferredPage: _selectedPage,
    );

    if (foundPin == null) {
      final qLower = clean.toLowerCase().replaceAll('-', '');
      for (final pin in _pagePins) {
        final st = _resolveStatusForPin(pin);
        final rNorm = pin.rawId.toLowerCase().replaceAll('-', '');
        final cNorm = pin.currentId.toLowerCase().replaceAll('-', '');
        final sNorm = (st?.actualId ?? '').toLowerCase().replaceAll('-', '');
        if (rNorm.contains(qLower) || cNorm.contains(qLower) || sNorm.contains(qLower)) {
          foundPin = pin;
          break;
        }
      }
    }

    if (foundPin != null) {
      if (_selectedPdf != foundPin.pdfName || _selectedPage != foundPin.pageIndex) {
        setState(() {
          _selectedPdf = foundPin!.pdfName;
          _selectedPage = foundPin.pageIndex;
        });
        await _loadPdfPageData(foundPin.pdfName, foundPin.pageIndex);
      }

      setState(() {
        _lastHighlightedPinId = foundPin!.id;
        _lastHighlightedId = foundPin.rawId;
        _pendingVerifyPin = openSheetAfter ? null : foundPin;
        _pendingVerifyScannedId = formattedId;
        _diagInfo = _diagEnabled ? _buildDiagText(foundPin) : null;
      });

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _diagEnabled) {
          setState(() => _diagInfo = _buildDiagText(foundPin!));
        }
        _zoomToPin(foundPin!);
      });

      if (openSheetAfter) {
        await _openLampActionSheet(foundPin, prefilledScannedId: formattedId);
      }
    } else if (!openSheetAfter) {
      if (!mounted) return;
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Nie znaleziono na planie: $formattedId'),
          content: const Text(
            'Ten numer nie występuje na żadnym załadowanym rysunku PDF.\n\n'
            '• Wybierz "Dodaj nową oprawę", jeśli to dodatkowa lampa spoza planu.\n'
            '• Wybierz "Przenieś / podmień oprawę", jeśli oprawa zmieniła miejsce lub numer.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop('cancel'), child: const Text('Anuluj')),
            OutlinedButton(
              onPressed: () => Navigator.of(ctx).pop('replace_old'),
              child: const Text('Przenieś / podmień (wskażę na planie)'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop('new_lamp'),
              child: const Text('Dodaj nową oprawę'),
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

  Future<void> _markPinDeletedWithTrace(LampPin pin) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Skreślić lampę z planu?'),
        content: Text(
          'Oprawa ${pin.displayId} zostanie przekreślona na czerwono na planie, '
          'a jej data usunięcia trafi do arkusza.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Anuluj')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Skreśl oprawę'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    final prefs = await SharedPreferences.getInstance();
    final author = prefs.getString('author_name') ?? '';
    final now = DateTime.now();
    final stamp = DateFormat('yyyy-MM-dd HH:mm').format(now);
    final existing = _resolveStatusForPin(pin);
    final bool isRelocated = pin.isManualPin || (existing?.hasRelocatedCoords ?? false);

    final status = LampStatus(
      baseId: IdUtils.formatMacId(pin.rawId),
      actualId: existing?.actualId ?? '',
      hasBattery: existing?.hasBattery ?? false,
      batteryCapacity: existing?.batteryCapacity ?? '',
      batteryTech: existing?.batteryTech ?? '',
      hasModule: existing?.hasModule ?? false,
      moduleSpec: existing?.moduleSpec ?? '',
      isDeleted: true,
      deletedAt: stamp,
      comment: existing?.comment ?? 'Usunięto z planu',
      author: author,
      photoLocalPath: existing?.photoLocalPath ?? '',
      photoDriveUrl: existing?.photoDriveUrl ?? '',
      isOutOfBase: pin.isManualPin || (existing?.isOutOfBase ?? false),
      hasRelocatedCoords: isRelocated,
      pdfName: pin.pdfName,
      pageIndex: pin.pageIndex,
      pinX: pin.centerX,
      pinY: pin.centerY,
      updatedAt: stamp,
    );

    await LocalDb.instance.upsertStatus(status);
    await LocalDb.instance.enqueueAction(
      SyncQueueItem(
        baseId: status.baseId,
        actualId: status.actualId,
        hasBattery: status.hasBattery,
        batteryCapacity: status.batteryCapacity,
        batteryTech: status.batteryTech,
        hasModule: status.hasModule,
        moduleSpec: status.moduleSpec,
        isDeleted: true,
        deletedAt: stamp,
        comment: status.comment,
        author: author,
        photoLocalPath: '',
        photoFileName: '',
        photoTakenAt: stamp,
        isOutOfBase: status.isOutOfBase,
        hasRelocatedCoords: isRelocated,
        pdfName: pin.pdfName,
        pageIndex: pin.pageIndex,
        pinX: pin.centerX,
        pinY: pin.centerY,
        createdAt: now.toIso8601String(),
        synced: 0,
      ),
    );

    setState(() {
      _deleteMode = false;
      _lastHighlightedPinId = pin.id;
      _lastHighlightedId = pin.rawId;
    });
    await _reloadAll();
    GoogleSyncService.instance.flushOfflineQueue().then((_) => _reloadAll()).catchError((_) {});
  }

  Future<void> _handleLongPressOnPage(Offset localPosition, Size overlaySize, PdfPage page) async {
    final scaleX = page.width / overlaySize.width;
    final scaleY = page.height / overlaySize.height;
    final tapX = localPosition.dx * scaleX;
    final tapY = localPosition.dy * scaleY;

    final hitPin = _hitTestPin(tapX, tapY);
    if (hitPin == null) return;

    if (hitPin.isManualPin) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Usunąć ręczny znacznik z mapy?'),
          content: Text('Czy usunąć z rysunku ręcznie dodaną oprawę ${hitPin.displayId}?'),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Anuluj')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Usuń znacznik'),
            ),
          ],
        ),
      );
      if (confirm == true) {
        await LocalDb.instance.deleteManualPin(hitPin.rawId, hitPin.pdfName, hitPin.pageIndex);
        if (_lastHighlightedPinId == hitPin.id) {
          _lastHighlightedPinId = null;
          _lastHighlightedId = null;
        }
        await _reloadAll();
      }
    } else {
      await _markPinDeletedWithTrace(hitPin);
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

    if (_pendingNewLampIdToPlace != null) {
      final newId = IdUtils.formatMacId(_pendingNewLampIdToPlace!);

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
        x0: tapX - halfW,
        y0: tapY - halfH,
        x1: tapX + halfW,
        y1: tapY + halfH,
        pageWidth: page.width,
        pageHeight: page.height,
        isManualPin: true,
      );

      await LocalDb.instance.insertOrUpdateManualPin(newPin);
      final updatedPins = _deduplicatePins(await LocalDb.instance.getPinsForPage(_selectedPdf, _selectedPage));

      if (!mounted) return;
      setState(() {
        _pendingNewLampIdToPlace = null;
        _pagePins = updatedPins;
        _pinStatusCache = _buildPinStatusCache(updatedPins, _statuses.values.toList());
        _lastHighlightedId = newId;
        _diagInfo = _diagEnabled ? _buildDiagText(newPin) : null;
      });

      await _openLampActionSheet(newPin, prefilledScannedId: newId);
      return;
    }

    if (_pendingRelocateBaseId != null) {
      final targetId = IdUtils.formatMacId(_pendingRelocateBaseId!);
      final oldPin = await LocalDb.instance.findPinByAnyId(
        targetId,
        preferredPdf: _selectedPdf,
        preferredPage: _selectedPage,
      );
      final now = DateTime.now();
      final stamp = DateFormat('yyyy-MM-dd HH:mm').format(now);
      final prefs = await SharedPreferences.getInstance();
      final author = prefs.getString('author_name') ?? '';

      if (oldPin != null) {
        final existingOldSt = _resolveStatusForPin(oldPin);
        final oldStatus = LampStatus(
          baseId: IdUtils.formatMacId(oldPin.rawId),
          actualId: existingOldSt?.actualId ?? '',
          hasBattery: false,
          batteryCapacity: '',
          batteryTech: '',
          hasModule: false,
          moduleSpec: '',
          isDeleted: true,
          deletedAt: stamp,
          comment: 'Przeniesiono do (${tapX.toStringAsFixed(1)}, ${tapY.toStringAsFixed(1)})',
          author: author,
          photoLocalPath: '',
          photoDriveUrl: '',
          isOutOfBase: oldPin.isManualPin,
          hasRelocatedCoords: false,
          pdfName: oldPin.pdfName,
          pageIndex: oldPin.pageIndex,
          pinX: oldPin.centerX,
          pinY: oldPin.centerY,
          updatedAt: stamp,
        );
        await LocalDb.instance.upsertStatus(oldStatus);
        await LocalDb.instance.enqueueAction(
          SyncQueueItem(
            baseId: oldStatus.baseId,
            actualId: oldStatus.actualId,
            hasBattery: false,
            batteryCapacity: '',
            batteryTech: '',
            hasModule: false,
            moduleSpec: '',
            isDeleted: true,
            deletedAt: stamp,
            comment: 'Przeniesiono do (${tapX.toStringAsFixed(1)}, ${tapY.toStringAsFixed(1)})',
            author: author,
            photoLocalPath: '',
            photoFileName: '',
            photoTakenAt: stamp,
            isOutOfBase: oldPin.isManualPin,
            hasRelocatedCoords: false,
            pdfName: oldPin.pdfName,
            pageIndex: oldPin.pageIndex,
            pinX: oldPin.centerX,
            pinY: oldPin.centerY,
            createdAt: now.toIso8601String(),
            synced: 0,
          ),
        );
      }

      final newId = oldPin != null ? IdUtils.formatMacId(oldPin.rawId) : targetId;
      final newPin = LampPin(
        pdfName: _selectedPdf,
        pageIndex: _selectedPage,
        rawId: newId,
        currentId: targetId != newId ? targetId : '',
        x0: tapX - 10,
        y0: tapY - 3.5,
        x1: tapX + 10,
        y1: tapY + 3.5,
        pageWidth: page.width,
        pageHeight: page.height,
        isManualPin: true,
      );

      await LocalDb.instance.insertOrUpdateManualPin(newPin);
      final updatedPins = _deduplicatePins(await LocalDb.instance.getPinsForPage(_selectedPdf, _selectedPage));

      if (!mounted) return;
      setState(() {
        _pendingRelocateBaseId = null;
        _pagePins = updatedPins;
        _pinStatusCache = _buildPinStatusCache(updatedPins, _statuses.values.toList());
        _lastHighlightedId = newPin.rawId;
        _diagInfo = _diagEnabled ? _buildDiagText(newPin) : null;
      });

      await _openLampActionSheet(
        newPin,
        prefilledScannedId: targetId,
        initialComment: 'Nowe miejsce po przeniesieniu (poprzednie skreślone)',
      );
      return;
    }

    final closestPin = _hitTestPin(tapX, tapY);
    if (closestPin != null) {
      setState(() {
        _lastHighlightedPinId = closestPin.id;
        _lastHighlightedId = closestPin.rawId;
        _pendingVerifyPin = null;
        _diagInfo = _diagEnabled ? _buildDiagText(closestPin) : null;
      });
      await _openLampActionSheet(closestPin);
    } else if (_diagEnabled) {
      setState(() {
        _diagInfo = 'Punkt mapy (${tapX.toStringAsFixed(1)}, ${tapY.toStringAsFixed(1)}) pt | '
            'strona ${page.width.toStringAsFixed(0)}x${page.height.toStringAsFixed(0)} pt';
      });
    }
  }

  Future<void> _openLampActionSheet(
    LampPin pin, {
    String? prefilledScannedId,
    String? initialComment,
  }) async {
    final existing = _resolveStatusForPin(pin);

    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => LampActionSheet(
        pin: pin,
        existingStatus: existing,
        prefilledScannedId: prefilledScannedId,
        initialComment: initialComment,
      ),
    );

    if (saved == true) {
      setState(() {
        _lastHighlightedPinId = pin.id;
        _lastHighlightedId = pin.rawId;
      });
      await _reloadAll();
      GoogleSyncService.instance.flushOfflineQueue().then((_) => _reloadAll()).catchError((_) {});
    }
  }

  Future<void> _triggerManualSync() async {
    if (_isSyncing) return;
    setState(() => _isSyncing = true);
    try {
      final msg = await GoogleSyncService.instance.flushOfflineQueue();
      await _reloadAll();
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
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final highlightedPin = _pendingVerifyPin ??
        _pagePins.where((p) {
          if (_lastHighlightedPinId != null && p.id == _lastHighlightedPinId) return true;
          return _lastHighlightedId != null &&
              p.rawId.toLowerCase() == _lastHighlightedId!.toLowerCase();
        }).firstOrNull;
    final highlightedStatus =
        highlightedPin != null ? _resolveStatusForPin(highlightedPin) : null;

    return Scaffold(
      appBar: AppBar(
        title: Text('Audyt (${_pagePins.length})'),
        actions: [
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
              await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
              await _reloadAll();
            },
          ),
        ],
      ),
      body: Column(
        children: [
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

          if (_pendingVerifyPin != null)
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
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.amberAccent,
                          side: const BorderSide(color: Colors.amberAccent),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        ),
                        icon: const Icon(Icons.wrong_location, size: 16),
                        label: const Text('Złe miejsce / skreśl stare', style: TextStyle(fontSize: 12)),
                        onPressed: () {
                          final pin = _pendingVerifyPin!;
                          setState(() {
                            _pendingRelocateBaseId = pin.rawId;
                            _pendingVerifyPin = null;
                          });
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
                      'Dotknij nowe miejsce dla oprawy $_pendingRelocateBaseId (stare zostanie skreślone)',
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
                                    pinStatusCache: _pinStatusCache,
                                    statuses: _statuses,
                                    scale: scale,
                                    zoom: _currentZoom,
                                    lastHighlightedPinId: _lastHighlightedPinId,
                                    lastHighlightedId: _lastHighlightedId,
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
        ],
      ),
    );
  }
}

class _PinsOverlayPainter extends CustomPainter {
  final List<LampPin> pins;
  final Map<String, LampStatus> pinStatusCache;
  final LampStatusMap statuses;
  final double scale;
  final double zoom;
  final int? lastHighlightedPinId;
  final String? lastHighlightedId;
  final bool diagEnabled;

  _PinsOverlayPainter({
    required this.pins,
    required this.pinStatusCache,
    required this.statuses,
    required this.scale,
    required this.zoom,
    this.lastHighlightedPinId,
    this.lastHighlightedId,
    this.diagEnabled = false,
  });

  String _statusBadgeText({
    required String displayId,
    required bool hasBattery,
    required bool hasModule,
    required bool hasCommentOnly,
  }) {
    if (hasBattery && hasModule) return '$displayId • BAT+MOD';
    if (hasModule) return '$displayId • MOD';
    if (hasBattery) return '$displayId • BAT';
    if (hasCommentOnly) return '$displayId • UW';
    return displayId;
  }

  void _drawFittedTextInsideBox({
    required Canvas canvas,
    required String text,
    required Rect box,
    required bool isVertical,
    required Color textColor,
  }) {
    if (text.trim().isEmpty || box.width <= 0 || box.height <= 0) return;

    final double alongSpan = isVertical ? box.height : box.width;
    final double acrossSpan = isVertical ? box.width : box.height;
    if (alongSpan < 4.0 || acrossSpan < 3.0) return;

    final int len = text.trim().length;
    final double maxByAcross = acrossSpan * 0.82;
    final double maxByAlong = alongSpan / (len * 0.58);
    final double fontSize = (maxByAcross < maxByAlong ? maxByAcross : maxByAlong).clamp(2.0, 24.0);

    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: textColor,
          fontSize: fontSize,
          fontWeight: FontWeight.w800,
          height: 1.0,
          letterSpacing: -0.15,
        ),
      ),
      textDirection: ui.TextDirection.ltr,
      textAlign: TextAlign.center,
      maxLines: 1,
    )..layout(maxWidth: alongSpan * 1.15);

    canvas.save();
    canvas.clipRect(box);
    if (isVertical) {
      canvas.translate(box.center.dx, box.center.dy);
      canvas.rotate(-1.57079632679);
      tp.paint(canvas, Offset(-tp.width / 2.0, -tp.height / 2.0));
    } else {
      tp.paint(
        canvas,
        Offset(
          box.center.dx - tp.width / 2.0,
          box.center.dy - tp.height / 2.0,
        ),
      );
    }
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final safeZoom = zoom.clamp(1.0, 24.0);
    final Paint fillPaint = Paint();
    final Paint strokePaint = Paint()..style = PaintingStyle.stroke;
    final Paint highlightPaint = Paint()..style = PaintingStyle.stroke;
    final Paint delStroke = Paint()..style = PaintingStyle.stroke;

    for (final pin in pins) {
      final key = '${pin.id ?? -1}|${pin.rawId.toLowerCase()}|${pin.centerX.toStringAsFixed(1)}|${pin.centerY.toStringAsFixed(1)}';
      final st = pinStatusCache[key] ??
          statuses[pin.rawId.toLowerCase()] ??
          (pin.currentId.isNotEmpty ? statuses[pin.currentId.toLowerCase()] : null);

      final double left = (pin.x0 < pin.x1 ? pin.x0 : pin.x1) * scale;
      final double right = (pin.x0 > pin.x1 ? pin.x0 : pin.x1) * scale;
      final double top = (pin.y0 < pin.y1 ? pin.y0 : pin.y1) * scale;
      final double bottom = (pin.y0 > pin.y1 ? pin.y0 : pin.y1) * scale;

      final rect = Rect.fromLTRB(left, top, right, bottom);
      if (rect.width <= 0 || rect.height <= 0) continue;

      final bool isVertical = rect.height > (rect.width * 1.2);
      final bool isLast = (lastHighlightedPinId != null && pin.id == lastHighlightedPinId) ||
          (lastHighlightedPinId == null &&
              lastHighlightedId != null &&
              (pin.rawId.toLowerCase() == lastHighlightedId!.toLowerCase() ||
                  pin.currentId.toLowerCase() == lastHighlightedId!.toLowerCase()));

      String resolvedActualId = '';
      if (st != null &&
          st.actualId.trim().isNotEmpty &&
          st.actualId.trim().toLowerCase() != 'brak' &&
          !st.actualId.trim().toLowerCase().startsWith('brak-nowa')) {
        resolvedActualId = st.actualId.trim();
      } else if (pin.currentId.trim().isNotEmpty &&
          pin.currentId.trim().toLowerCase() != 'brak' &&
          !pin.currentId.trim().toLowerCase().startsWith('brak-nowa')) {
        resolvedActualId = pin.currentId.trim();
      }

      final bool hasCustomId = resolvedActualId.isNotEmpty &&
          IdUtils.normalizeRaw(resolvedActualId) != IdUtils.normalizeRaw(pin.rawId);
      final String displayId = hasCustomId ? resolvedActualId : pin.rawId;

      final bool hasBattery = st?.hasBattery ?? false;
      final bool hasModule = st?.hasModule ?? false;
      final bool hasCommentOnly =
          st != null && !hasBattery && !hasModule && st.comment.trim().isNotEmpty;
      final bool hasAnyAction =
          (st != null && st.isDeleted) || hasBattery || hasModule || hasCommentOnly || hasCustomId || pin.isManualPin;

      // Pomijamy duże napisy na planie (np. pomarańczowe / inne opisy), jeśli nie mają akcji ani podświetlenia
      final double rawWidthPt = (pin.x1 - pin.x0).abs();
      final double rawHeightPt = (pin.y1 - pin.y0).abs();
      final bool looksLikeLargeOrangeOrOtherText =
          !hasAnyAction && !isLast && (rawWidthPt > 75.0 || rawHeightPt > 75.0);
      if (looksLikeLargeOrangeOrOtherText) {
        continue;
      }

      if (st != null && st.isDeleted) {
        delStroke
          ..color = const Color(0xFFD50000)
          ..strokeWidth = (2.0 / safeZoom).clamp(0.7, 3.0);
        fillPaint.color = const Color(0xFFFFEBEE);
        canvas.drawRect(rect, fillPaint);
        canvas.drawRect(rect, delStroke);
        canvas.drawLine(rect.topLeft, rect.bottomRight, delStroke);
        canvas.drawLine(rect.bottomLeft, rect.topRight, delStroke);
        continue;
      }

      final bool untouched = !hasAnyAction;

      Color borderColor;
      Color textColor;
      Color fillTintColor;

      if (untouched) {
        borderColor = const Color(0xFF0D47A1);
        textColor = const Color(0xFF0A2E6E);
        fillTintColor = const Color(0xFFE3F2FD);
      } else if (hasBattery && hasModule) {
        borderColor = const Color(0xFF8E24AA);
        textColor = const Color(0xFF4A148C);
        fillTintColor = const Color(0xFFF3E5F5);
      } else if (hasModule) {
        borderColor = const Color(0xFFAD1457);
        textColor = const Color(0xFF880E4F);
        fillTintColor = const Color(0xFFFCE4EC);
      } else if (hasBattery) {
        borderColor = const Color(0xFF6A1B9A);
        textColor = const Color(0xFF38006B);
        fillTintColor = const Color(0xFFEDE7F6);
      } else if (hasCommentOnly) {
        borderColor = const Color(0xFF1B5E20);
        textColor = const Color(0xFF0D3B12);
        fillTintColor = const Color(0xFFE8F5E9);
      } else if (hasCustomId) {
        borderColor = const Color(0xFF00695C);
        textColor = const Color(0xFF004D40);
        fillTintColor = const Color(0xFFE0F2F1);
      } else {
        borderColor = const Color(0xFF0D47A1);
        textColor = const Color(0xFF0A2E6E);
        fillTintColor = const Color(0xFFE3F2FD);
      }

      final double strokeW = ((untouched ? 1.6 : 2.2) / safeZoom).clamp(0.6, 3.0);

      fillPaint.color = fillTintColor;
      strokePaint
        ..color = borderColor
        ..strokeWidth = strokeW;

      canvas.drawRect(rect, fillPaint);
      canvas.drawRect(rect, strokePaint);

      if (isLast) {
        highlightPaint
          ..color = diagEnabled ? const Color(0xFFFFB300) : const Color(0xFF00B8D4)
          ..strokeWidth = (2.6 / safeZoom).clamp(1.0, 3.8);
        canvas.drawRect(rect, highlightPaint);
      }

      final labelText = _statusBadgeText(
        displayId: displayId,
        hasBattery: hasBattery,
        hasModule: hasModule,
        hasCommentOnly: hasCommentOnly,
      );

      _drawFittedTextInsideBox(
        canvas: canvas,
        text: labelText,
        box: rect,
        isVertical: isVertical,
        textColor: textColor,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PinsOverlayPainter oldDelegate) {
    return oldDelegate.pins != pins ||
        oldDelegate.pinStatusCache != pinStatusCache ||
        oldDelegate.scale != scale ||
        oldDelegate.zoom != zoom ||
        oldDelegate.lastHighlightedPinId != lastHighlightedPinId ||
        oldDelegate.lastHighlightedId != lastHighlightedId ||
        oldDelegate.diagEnabled != diagEnabled;
  }
}
