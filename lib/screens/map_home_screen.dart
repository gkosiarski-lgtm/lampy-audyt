import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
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
  int _selectedPage = 0;

  List<List<Uint8List?>> _tileGrid = List.generate(3, (_) => List.filled(4, null));
  int _gridRows = 3;
  int _gridCols = 4;
  Uint8List? _fallbackPngBytes;

  double _pdfPageWidth = 2384.0;
  double _pdfPageHeight = 1684.0;

  List<LampPin> _pagePins = [];
  LampStatusMap _statuses = {};
  int _pendingSyncCount = 0;
  bool _isSyncing = false;

  bool _deleteMode = false;
  final TextEditingController _searchCtrl = TextEditingController();

  String? _lastHighlightedId;
  LampPin? _pendingVerifyPin;
  String? _pendingVerifyScannedId;

  String? _pendingRelocateBaseId;
  String? _pendingNewLampIdToPlace;

  final TransformationController _transformCtrl = TransformationController();
  final GlobalKey _mapStackKey = GlobalKey();
  double _currentZoom = 1.0;

  @override
  void initState() {
    super.initState();
    _transformCtrl.addListener(_onTransformChanged);
    _reloadAll();
  }

  void _onTransformChanged() {
    final z = _transformCtrl.value.getMaxScaleOnAxis();
    if ((z - _currentZoom).abs() > 0.12 && mounted) {
      setState(() => _currentZoom = z);
    }
  }

  @override
  void dispose() {
    _transformCtrl.removeListener(_onTransformChanged);
    _transformCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  List<LampPin> _deduplicatePins(List<LampPin> rawPins) {
    final List<LampPin> unique = [];
    final Set<String> seenKeys = {};

    for (final pin in rawPins) {
      final normId = IdUtils.normalizeRaw(pin.rawId);
      final cx = (pin.x0 + pin.x1) / 2.0;
      final cy = (pin.y0 + pin.y1) / 2.0;
      final bucketX = (cx / 12.0).round();
      final bucketY = (cy / 12.0).round();
      final key = '$normId|$bucketX|$bucketY';

      if (!pin.isManualPin && seenKeys.contains(key)) {
        continue;
      }
      seenKeys.add(key);
      unique.add(pin);
    }
    return unique;
  }

  Future<void> _reloadAll() async {
    final prefs = await SharedPreferences.getInstance();
    final pdfs = prefs.getStringList('loaded_pdfs') ?? [];
    final statuses = await LocalDb.instance.getAllStatusesMap();
    final pending = await LocalDb.instance.getPendingCount();

    setState(() {
      _pdfNames = pdfs;
      if (_selectedPdf.isEmpty && pdfs.isNotEmpty) {
        _selectedPdf = pdfs.first;
      }
      _statuses = statuses;
      _pendingSyncCount = pending;
    });

    if (_selectedPdf.isNotEmpty) {
      await _loadPdfPageVisuals(_selectedPdf, _selectedPage);
    }
  }

  Future<void> _loadPdfPageVisuals(String pdfName, int pageIndex) async {
    final rawPins = await LocalDb.instance.getPinsForPage(pdfName, pageIndex);
    final pins = _deduplicatePins(rawPins);
    final appDir = await getApplicationDocumentsDirectory();
    final pdfDirPath = p.join(appDir.path, 'rzuty_pdf');

    bool found4x3 = false;
    final List<List<Uint8List?>> loaded4x3 = List.generate(3, (_) => List.filled(4, null));
    for (int r = 0; r < 3; r++) {
      for (int c = 0; c < 4; c++) {
        final pngFile = File(p.join(pdfDirPath, '${pdfName}_p${pageIndex}_s4x3_${r}_$c.png'));
        if (pngFile.existsSync()) {
          loaded4x3[r][c] = await pngFile.readAsBytes();
          found4x3 = true;
        }
      }
    }

    bool found3x2 = false;
    final List<List<Uint8List?>> loaded3x2 = List.generate(2, (_) => List.filled(3, null));
    if (!found4x3) {
      for (int r = 0; r < 2; r++) {
        for (int c = 0; c < 3; c++) {
          final pngFile = File(p.join(pdfDirPath, '${pdfName}_p${pageIndex}_s3x2_${r}_$c.png'));
          if (pngFile.existsSync()) {
            loaded3x2[r][c] = await pngFile.readAsBytes();
            found3x2 = true;
          }
        }
      }
    }

    Uint8List? fallbackBytes;
    if (!found4x3 && !found3x2) {
      final legacy2x2 = File(p.join(pdfDirPath, '${pdfName}_p${pageIndex}_q_0_0.png'));
      if (legacy2x2.existsSync()) {
        fallbackBytes = await legacy2x2.readAsBytes();
      } else {
        final singleFile = File(p.join(pdfDirPath, '${pdfName}_p$pageIndex.png'));
        if (singleFile.existsSync()) {
          fallbackBytes = await singleFile.readAsBytes();
        }
      }
    }

    double w = 2384.0;
    double h = 1684.0;
    if (pins.isNotEmpty) {
      w = pins.first.pageWidth;
      h = pins.first.pageHeight;
    }

    if (!mounted) return;
    setState(() {
      _pagePins = pins;
      if (found4x3) {
        _gridRows = 3;
        _gridCols = 4;
        _tileGrid = loaded4x3;
      } else if (found3x2) {
        _gridRows = 2;
        _gridCols = 3;
        _tileGrid = loaded3x2;
      } else {
        _gridRows = 0;
        _gridCols = 0;
        _tileGrid = [];
      }
      _fallbackPngBytes = fallbackBytes;
      _pdfPageWidth = w;
      _pdfPageHeight = h;
    });
  }

  void _zoomToPin(LampPin pin) {
    final renderBox = _mapStackKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return;

    final viewW = renderBox.size.width;
    final viewH = renderBox.size.height;
    final fitScale = (viewW / _pdfPageWidth) < (viewH / _pdfPageHeight)
        ? (viewW / _pdfPageWidth)
        : (viewH / _pdfPageHeight);

    final renderedW = _pdfPageWidth * fitScale;
    final renderedH = _pdfPageHeight * fitScale;
    final offsetX = (viewW - renderedW) / 2;
    final offsetY = (viewH - renderedH) / 2;

    final pinCx = offsetX + ((pin.x0 + pin.x1) / 2) * fitScale;
    final pinCy = offsetY + ((pin.y0 + pin.y1) / 2) * fitScale;

    const double targetZoom = 5.5;
    final dx = (viewW / 2) - (pinCx * targetZoom);
    final dy = (viewH / 2) - (pinCy * targetZoom);

    _transformCtrl.value = Matrix4.identity()
      ..translate(dx, dy)
      ..scale(targetZoom);
  }

  Future<void> _locateIdOnMap(String rawQuery, {bool openSheetAfter = false}) async {
    final clean = rawQuery.trim();
    if (clean.isEmpty) return;

    final formattedId = IdUtils.formatMacId(clean);
    LampPin? foundPin = await LocalDb.instance.findPinByAnyId(formattedId);

    if (foundPin == null) {
      final qLower = clean.toLowerCase().replaceAll('-', '');
      for (final p in _pagePins) {
        final rNorm = p.rawId.toLowerCase().replaceAll('-', '');
        final cNorm = p.currentId.toLowerCase().replaceAll('-', '');
        if (rNorm.contains(qLower) || cNorm.contains(qLower)) {
          foundPin = p;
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
        await _loadPdfPageVisuals(foundPin.pdfName, foundPin.pageIndex);
      }

      setState(() {
        _lastHighlightedId = foundPin!.rawId;
        _pendingVerifyPin = openSheetAfter ? null : foundPin;
        _pendingVerifyScannedId = formattedId;
      });

      WidgetsBinding.instance.addPostFrameCallback((_) => _zoomToPin(foundPin!));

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
    LampPin? closestPin;
    double minDist = 30.0;
    for (final pin in _pagePins) {
      if (manualOnly && !pin.isManualPin) continue;
      final cx = (pin.x0 + pin.x1) / 2;
      final cy = (pin.y0 + pin.y1) / 2;
      final dist = ((cx - tapX) * (cx - tapX) + (cy - tapY) * (cy - tapY));
      if (dist < minDist * minDist) {
        minDist = dist;
        closestPin = pin;
      }
    }
    return closestPin;
  }

  Offset? _globalToPdfCoords(Offset globalPosition) {
    final renderBox = _mapStackKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return null;

    final local = renderBox.globalToLocal(globalPosition);
    final inverted = Matrix4.inverted(_transformCtrl.value);
    final scenePoint = MatrixUtils.transformPoint(inverted, local);

    final viewW = renderBox.size.width;
    final viewH = renderBox.size.height;
    final fitScale = (viewW / _pdfPageWidth) < (viewH / _pdfPageHeight)
        ? (viewW / _pdfPageWidth)
        : (viewH / _pdfPageHeight);

    final renderedW = _pdfPageWidth * fitScale;
    final renderedH = _pdfPageHeight * fitScale;
    final offsetX = (viewW - renderedW) / 2;
    final offsetY = (viewH - renderedH) / 2;

    final tapX = (scenePoint.dx - offsetX) / fitScale;
    final tapY = (scenePoint.dy - offsetY) / fitScale;

    if (tapX < 0 || tapY < 0 || tapX > _pdfPageWidth || tapY > _pdfPageHeight) return null;
    return Offset(tapX, tapY);
  }

  Future<void> _markPinDeletedWithTrace(LampPin pin) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Skreślić lampę z planu?'),
        content: Text(
          'Oprawa ${pin.rawId} zostanie przekreślona na czerwono na planie, '
          'a jej współrzędne PDF i data usunięcia trafią do arkusza.',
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
    final existing = _statuses[pin.rawId.toLowerCase()];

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
      pdfName: pin.pdfName,
      pageIndex: pin.pageIndex,
      pinX: (pin.x0 + pin.x1) / 2,
      pinY: (pin.y0 + pin.y1) / 2,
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
        pdfName: pin.pdfName,
        pageIndex: pin.pageIndex,
        pinX: (pin.x0 + pin.x1) / 2,
        pinY: (pin.y0 + pin.y1) / 2,
        createdAt: now.toIso8601String(),
        synced: 0,
      ),
    );

    setState(() {
      _deleteMode = false;
      _lastHighlightedId = pin.rawId;
    });
    await _reloadAll();
    GoogleSyncService.instance.flushOfflineQueue().then((_) => _reloadAll()).catchError((_) {});
  }

  Future<void> _handleLongPressOnMap(LongPressStartDetails details) async {
    final pdfPt = _globalToPdfCoords(details.globalPosition);
    if (pdfPt == null) return;

    final hitPin = _hitTestPin(pdfPt.dx, pdfPt.dy);
    if (hitPin == null) return;

    if (hitPin.isManualPin) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Usunąć ręczny znacznik z mapy?'),
          content: Text('Czy usunąć z rysunku ręcznie dodaną oprawę ${hitPin.rawId}?'),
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
        if (_lastHighlightedId?.toLowerCase() == hitPin.rawId.toLowerCase()) {
          _lastHighlightedId = null;
        }
        await _reloadAll();
      }
    } else {
      await _markPinDeletedWithTrace(hitPin);
    }
  }

  Future<void> _handleTapOnMap(TapUpDetails details) async {
    final pdfPt = _globalToPdfCoords(details.globalPosition);
    if (pdfPt == null) return;
    final tapX = pdfPt.dx;
    final tapY = pdfPt.dy;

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
        pageWidth: _pdfPageWidth,
        pageHeight: _pdfPageHeight,
        isManualPin: true,
      );

      await LocalDb.instance.insertOrUpdateManualPin(newPin);
      final updatedPins = _deduplicatePins(await LocalDb.instance.getPinsForPage(_selectedPdf, _selectedPage));

      if (!mounted) return;
      setState(() {
        _pendingNewLampIdToPlace = null;
        _pagePins = updatedPins;
        _lastHighlightedId = newId;
      });

      await _openLampActionSheet(newPin, prefilledScannedId: newId);
      return;
    }

    if (_pendingRelocateBaseId != null) {
      final targetId = IdUtils.formatMacId(_pendingRelocateBaseId!);
      final oldPin = await LocalDb.instance.findPinByAnyId(targetId);
      final now = DateTime.now();
      final stamp = DateFormat('yyyy-MM-dd HH:mm').format(now);
      final prefs = await SharedPreferences.getInstance();
      final author = prefs.getString('author_name') ?? '';

      if (oldPin != null) {
        final oldStatus = LampStatus(
          baseId: IdUtils.formatMacId(oldPin.rawId),
          actualId: _statuses[oldPin.rawId.toLowerCase()]?.actualId ?? '',
          hasBattery: false,
          batteryCapacity: '',
          batteryTech: '',
          hasModule: false,
          moduleSpec: '',
          isDeleted: true,
          deletedAt: stamp,
          comment: 'Przeniesiono do ($tapX, $tapY)',
          author: author,
          photoLocalPath: '',
          photoDriveUrl: '',
          isOutOfBase: oldPin.isManualPin,
          pdfName: oldPin.pdfName,
          pageIndex: oldPin.pageIndex,
          pinX: (oldPin.x0 + oldPin.x1) / 2,
          pinY: (oldPin.y0 + oldPin.y1) / 2,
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
            pdfName: oldPin.pdfName,
            pageIndex: oldPin.pageIndex,
            pinX: (oldPin.x0 + oldPin.x1) / 2,
            pinY: (oldPin.y0 + oldPin.y1) / 2,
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
        pageWidth: _pdfPageWidth,
        pageHeight: _pdfPageHeight,
        isManualPin: true,
      );

      await LocalDb.instance.insertOrUpdateManualPin(newPin);
      final updatedPins = _deduplicatePins(await LocalDb.instance.getPinsForPage(_selectedPdf, _selectedPage));

      if (!mounted) return;
      setState(() {
        _pendingRelocateBaseId = null;
        _pagePins = updatedPins;
        _lastHighlightedId = newPin.rawId;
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
        _lastHighlightedId = closestPin.rawId;
        _pendingVerifyPin = null;
      });
      await _openLampActionSheet(closestPin);
    }
  }

  Future<void> _openLampActionSheet(
    LampPin pin, {
    String? prefilledScannedId,
    String? initialComment,
  }) async {
    final existing = _statuses[pin.rawId.toLowerCase()] ??
        (pin.currentId.isNotEmpty ? _statuses[pin.currentId.toLowerCase()] : null);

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
      setState(() => _lastHighlightedId = pin.rawId);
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

  Widget _buildMapBackground(double offsetX, double offsetY, double renderedW, double renderedH) {
    final filter = _currentZoom >= 2.2 ? FilterQuality.none : FilterQuality.medium;

    final List<Widget> bgLayers = [
      Positioned(
        left: offsetX,
        top: offsetY,
        width: renderedW,
        height: renderedH,
        child: Container(color: Colors.white),
      ),
    ];

    if (_gridRows > 0 && _gridCols > 0 && _tileGrid.length == _gridRows) {
      final double qW = renderedW / _gridCols;
      final double qH = renderedH / _gridRows;

      for (int r = 0; r < _gridRows; r++) {
        for (int c = 0; c < _gridCols; c++) {
          final bytes = _tileGrid[r][c];
          if (bytes == null) continue;
          bgLayers.add(
            Positioned(
              left: offsetX + c * qW,
              top: offsetY + r * qH,
              width: qW + 0.5,
              height: qH + 0.5,
              child: Image.memory(
                bytes,
                fit: BoxFit.fill,
                filterQuality: filter,
              ),
            ),
          );
        }
      }
      return Stack(children: bgLayers);
    }

    if (_fallbackPngBytes != null) {
      bgLayers.add(
        Positioned(
          left: offsetX,
          top: offsetY,
          width: renderedW,
          height: renderedH,
          child: Image.memory(
            _fallbackPngBytes!,
            fit: BoxFit.fill,
            filterQuality: filter,
          ),
        ),
      );
      return Stack(children: bgLayers);
    }

    return Stack(children: bgLayers);
  }

  @override
  Widget build(BuildContext context) {
    final highlightedStatus = _lastHighlightedId != null
        ? _statuses[_lastHighlightedId!.toLowerCase()]
        : null;

    return Scaffold(
      appBar: AppBar(
        title: Text('Audyt (${_pagePins.length})'),
        actions: [
          if (_lastHighlightedId != null)
            IconButton(
              tooltip: 'Wycentruj na: $_lastHighlightedId',
              icon: const Icon(Icons.my_location, color: Colors.blue),
              onPressed: () {
                final pin = _pagePins.where((p) => p.rawId == _lastHighlightedId).firstOrNull;
                if (pin != null) _zoomToPin(pin);
              },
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
                  _transformCtrl.value = Matrix4.identity();
                  await _loadPdfPageVisuals(val, 0);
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
                    'Oprawa: ${_pendingVerifyPin!.rawId}'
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
            child: _pdfNames.isEmpty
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
                : GestureDetector(
                    key: _mapStackKey,
                    onTapUp: _handleTapOnMap,
                    onLongPressStart: _handleLongPressOnMap,
                    child: InteractiveViewer(
                      transformationController: _transformCtrl,
                      minScale: 0.8,
                      maxScale: 24.0,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final viewW = constraints.maxWidth;
                          final viewH = constraints.maxHeight;
                          final fitScale = (viewW / _pdfPageWidth) < (viewH / _pdfPageHeight)
                              ? (viewW / _pdfPageWidth)
                              : (viewH / _pdfPageHeight);

                          final renderedW = _pdfPageWidth * fitScale;
                          final renderedH = _pdfPageHeight * fitScale;
                          final offsetX = (viewW - renderedW) / 2;
                          final offsetY = (viewH - renderedH) / 2;

                          return Stack(
                            children: [
                              _buildMapBackground(offsetX, offsetY, renderedW, renderedH),
                              Positioned(
                                left: offsetX,
                                top: offsetY,
                                width: renderedW,
                                height: renderedH,
                                child: CustomPaint(
                                  painter: _PinsOverlayPainter(
                                    pins: _pagePins,
                                    statuses: _statuses,
                                    scale: fitScale,
                                    zoom: _currentZoom,
                                    lastHighlightedId: _lastHighlightedId,
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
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
  final LampStatusMap statuses;
  final double scale;
  final double zoom;
  final String? lastHighlightedId;

  _PinsOverlayPainter({
    required this.pins,
    required this.statuses,
    required this.scale,
    required this.zoom,
    this.lastHighlightedId,
  });

  double _fittedFontSize({
    required String text,
    required double maxTextSpan,
    required double maxHeightSpan,
  }) {
    final int len = text.trim().isEmpty ? 1 : text.trim().length;
    final double byHeight = maxHeightSpan * 0.78;
    final double byWidth = (maxTextSpan / len) * 1.68;
    return (byHeight < byWidth ? byHeight : byWidth).clamp(0.7, 5.5);
  }

  void _drawLabelBadge({
    required Canvas canvas,
    required String text,
    required Offset center,
    required Rect box,
    required bool isVertical,
    required Color textColor,
    required Color borderColor,
    required bool withWhiteBg,
    required double safeZoom,
  }) {
    if (text.trim().isEmpty) return;

    final double baseAlong = isVertical ? box.height.abs() : box.width.abs();
    final double baseAcross = isVertical ? box.width.abs() : box.height.abs();

    final double maxTextSpan = (baseAlong * 1.35).clamp(18.0, 220.0);
    final double maxHeightSpan = (baseAcross * 1.25).clamp(2.5, 16.0);
    final double fontSize = _fittedFontSize(
      text: text,
      maxTextSpan: maxTextSpan,
      maxHeightSpan: maxHeightSpan,
    );

    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: textColor,
          fontSize: fontSize,
          fontWeight: FontWeight.w700,
          height: 1.0,
        ),
      ),
      textDirection: ui.TextDirection.ltr,
      textAlign: TextAlign.center,
      maxLines: 1,
    )..layout(maxWidth: maxTextSpan);

    final double padX = (0.8 / safeZoom).clamp(0.2, 2.0);
    final double padY = (0.4 / safeZoom).clamp(0.15, 1.2);
    final double bgW = tp.width + padX * 2;
    final double bgH = tp.height + padY * 2;

    if (isVertical) {
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(-1.57079632679);
      if (withWhiteBg) {
        final bgRect = Rect.fromCenter(center: Offset.zero, width: bgW, height: bgH);
        canvas.drawRect(bgRect, Paint()..color = Colors.white.withOpacity(0.95));
        canvas.drawRect(
          bgRect,
          Paint()
            ..color = borderColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = (0.7 / safeZoom).clamp(0.15, 1.2),
        );
      }
      tp.paint(canvas, Offset(-tp.width / 2.0, -tp.height / 2.0));
      canvas.restore();
    } else {
      if (withWhiteBg) {
        final bgRect = Rect.fromCenter(center: center, width: bgW, height: bgH);
        canvas.drawRect(bgRect, Paint()..color = Colors.white.withOpacity(0.95));
        canvas.drawRect(
          bgRect,
          Paint()
            ..color = borderColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = (0.7 / safeZoom).clamp(0.15, 1.2),
        );
      }
      tp.paint(canvas, Offset(center.dx - tp.width / 2.0, center.dy - tp.height / 2.0));
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final safeZoom = zoom.clamp(1.0, 24.0);
    final bool showOriginalLabels = safeZoom >= 2.0;
    final bool showWhiteBadgeBg = safeZoom >= 4.0;

    for (final pin in pins) {
      final st = statuses[pin.rawId.toLowerCase()] ??
          (pin.currentId.isNotEmpty ? statuses[pin.currentId.toLowerCase()] : null);

      final double rawW = (pin.x1 - pin.x0).abs() * scale;
      final double rawH = (pin.y1 - pin.y0).abs() * scale;
      final bool isVertical = rawH > (rawW * 1.2);

      final rect = Rect.fromLTRB(
        pin.x0 * scale - 0.5,
        pin.y0 * scale - 0.5,
        pin.x1 * scale + 0.5,
        pin.y1 * scale + 0.5,
      );

      final isLast = lastHighlightedId != null &&
          (pin.rawId.toLowerCase() == lastHighlightedId!.toLowerCase() ||
              pin.currentId.toLowerCase() == lastHighlightedId!.toLowerCase());

      final bool hasCustomId = st != null && st.actualId.isNotEmpty && st.actualId.toLowerCase() != 'brak';
      final displayId = hasCustomId ? st.actualId : pin.rawId;

      if (st != null && st.isDeleted) {
        final delStroke = Paint()
          ..color = Colors.red
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4 / safeZoom;
        canvas.drawRect(rect, delStroke);
        canvas.drawLine(rect.topLeft, rect.bottomRight, delStroke);
        canvas.drawLine(rect.bottomLeft, rect.topRight, delStroke);
        continue;
      }

      // Oba: bateria + moduł -> podwójna ramka (fiolet na zewnątrz, czerwień wewnątrz) bez wypełnienia
      if (st != null && st.hasBattery && st.hasModule) {
        final double inset = (1.3 / safeZoom).clamp(0.4, rect.shortestSide * 0.22);
        final innerRect = rect.deflate(inset);

        canvas.drawRect(
          rect,
          Paint()
            ..color = const Color(0xFF9C27B0)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2 / safeZoom,
        );
        if (!innerRect.isEmpty) {
          canvas.drawRect(
            innerRect,
            Paint()
              ..color = const Color(0xFFD32F2F)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.1 / safeZoom,
          );
        }
        if (isLast) {
          canvas.drawRect(
            rect.inflate(1.4 / safeZoom),
            Paint()
              ..color = Colors.cyan
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.6 / safeZoom,
          );
        }
        if (safeZoom >= 1.6 || isLast) {
          _drawLabelBadge(
            canvas: canvas,
            text: displayId,
            center: rect.center,
            box: rect,
            isVertical: isVertical,
            textColor: const Color(0xFF4A148C),
            borderColor: const Color(0xFF9C27B0),
            withWhiteBg: showWhiteBadgeBg || isLast,
            safeZoom: safeZoom,
          );
        }
        continue;
      }

      final bool onlyComment = st != null &&
          !st.hasBattery &&
          !st.hasModule &&
          st.comment.trim().isNotEmpty;

      final bool hasStatusOrHighlight = isLast ||
          hasCustomId ||
          pin.isManualPin ||
          (st != null && (st.hasBattery || st.hasModule || onlyComment));

      if (!hasStatusOrHighlight) {
        // Nieruszana oprawa: brak obrysu ramki, tekst widoczny od mniejszego przybliżenia,
        // a od dużego przybliżenia na białym tle dopasowanym do tekstu
        if (showOriginalLabels) {
          _drawLabelBadge(
            canvas: canvas,
            text: displayId,
            center: rect.center,
            box: rect,
            isVertical: isVertical,
            textColor: const Color(0xFFB71C1C),
            borderColor: const Color(0xFFB71C1C),
            withWhiteBg: showWhiteBadgeBg,
            safeZoom: safeZoom,
          );
        }
        continue;
      }

      Color borderColor;
      Color textColor;
      if (st != null && st.hasBattery) {
        borderColor = const Color(0xFF9C27B0);
        textColor = const Color(0xFF6A1B9A);
      } else if (st != null && st.hasModule) {
        borderColor = const Color(0xFFD32F2F);
        textColor = const Color(0xFFB71C1C);
      } else if (onlyComment) {
        borderColor = const Color(0xFF2E7D32);
        textColor = const Color(0xFF1B5E20);
      } else {
        borderColor = isLast ? Colors.cyan : const Color(0xFFD32F2F);
        textColor = const Color(0xFFB71C1C);
      }

      canvas.drawRect(
        rect,
        Paint()
          ..color = borderColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1 / safeZoom,
      );

      if (isLast) {
        canvas.drawRect(
          rect.inflate(1.3 / safeZoom),
          Paint()
            ..color = Colors.cyan
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6 / safeZoom,
        );
      }

      if (showOriginalLabels || hasCustomId || pin.isManualPin || isLast) {
        _drawLabelBadge(
          canvas: canvas,
          text: displayId,
          center: rect.center,
          box: rect,
          isVertical: isVertical,
          textColor: textColor,
          borderColor: borderColor,
          withWhiteBg: showWhiteBadgeBg || isLast,
          safeZoom: safeZoom,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PinsOverlayPainter oldDelegate) => true;
}
