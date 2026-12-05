import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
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

  Uint8List? _pagePngBytes;
  double _pdfPageWidth = 2384.0;
  double _pdfPageHeight = 1684.0;

  List<LampPin> _pagePins = [];
  LampStatusMap _statuses = {};
  int _pendingSyncCount = 0;
  bool _isSyncing = false;

  // Tryb inwentaryzacji (aktywny klik w ramki na mapie + pasek wyszukiwania ręcznego)
  bool _inventoryMode = false;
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
    if ((z - _currentZoom).abs() > 0.15 && mounted) {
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
    final pins = await LocalDb.instance.getPinsForPage(pdfName, pageIndex);
    final appDir = await getApplicationDocumentsDirectory();
    final pngFile = File(p.join(appDir.path, 'rzuty_pdf', '${pdfName}_p$pageIndex.png'));

    Uint8List? bytes;
    if (pngFile.existsSync()) {
      bytes = await pngFile.readAsBytes();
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
      _pagePngBytes = bytes;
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

    // Wyszukiwanie częściowe (np. końcówka numeru w trybie inwentaryzacji)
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
            '• Wybierz "Wskaż lokalizację nowej oprawy", jeśli to dodatkowa lampa spoza planu.\n'
            '• Wybierz "Podmień starą oprawę", jeśli wymieniono uszkodzoną lampę i zmienił się jej numer.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('cancel'),
              child: const Text('Anuluj'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.of(ctx).pop('replace_old'),
              child: const Text('Podmień starą oprawę (kliknę na mapie)'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop('new_lamp'),
              child: const Text('Wskaż lokalizację nowej oprawy'),
            ),
          ],
        ),
      );

      if (choice == 'new_lamp') {
        setState(() {
          _pendingNewLampIdToPlace = formattedId;
          _pendingRelocateBaseId = null;
          _pendingVerifyPin = null;
        });
      } else if (choice == 'replace_old') {
        setState(() {
          _pendingRelocateBaseId = formattedId;
          _pendingNewLampIdToPlace = null;
          _pendingVerifyPin = null;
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
    double minDist = 28.0;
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

  Future<void> _handleLongPressOnMap(LongPressStartDetails details) async {
    final pdfPt = _globalToPdfCoords(details.globalPosition);
    if (pdfPt == null) return;

    final manualPin = _hitTestPin(pdfPt.dx, pdfPt.dy, manualOnly: true);
    if (manualPin == null) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Usunąć ręczny znacznik z mapy?'),
        content: Text('Czy usunąć z rysunku ręcznie dodaną oprawę ${manualPin.rawId}?'),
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
      await LocalDb.instance.deleteManualPin(manualPin.rawId, manualPin.pdfName, manualPin.pageIndex);
      if (_lastHighlightedId?.toLowerCase() == manualPin.rawId.toLowerCase()) {
        _lastHighlightedId = null;
      }
      await _reloadAll();
    }
  }

  Future<void> _handleTapOnMap(TapUpDetails details) async {
    final pdfPt = _globalToPdfCoords(details.globalPosition);
    if (pdfPt == null) return;
    final tapX = pdfPt.dx;
    final tapY = pdfPt.dy;

    if (_pendingNewLampIdToPlace != null) {
      final newId = IdUtils.formatMacId(_pendingNewLampIdToPlace!);

      double halfW = 10.0;
      double halfH = 3.0;
      final autoPins = _pagePins.where((p) => !p.isManualPin).toList();
      if (autoPins.isNotEmpty) {
        final avgW = autoPins.map((p) => (p.x1 - p.x0).abs()).reduce((a, b) => a + b) / autoPins.length;
        final avgH = autoPins.map((p) => (p.y1 - p.y0).abs()).reduce((a, b) => a + b) / autoPins.length;
        halfW = (avgW / 2).clamp(6.0, 22.0);
        halfH = (avgH / 2).clamp(2.0, 8.0);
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
      final updatedPins = await LocalDb.instance.getPinsForPage(_selectedPdf, _selectedPage);

      if (!mounted) return;
      setState(() {
        _pendingNewLampIdToPlace = null;
        _pagePins = updatedPins;
      });

      await _openLampActionSheet(newPin, prefilledScannedId: newId);
      return;
    }

    if (_pendingRelocateBaseId != null) {
      final targetId = IdUtils.formatMacId(_pendingRelocateBaseId!);
      final tappedPin = _hitTestPin(tapX, tapY);

      if (tappedPin != null) {
        setState(() {
          _pendingRelocateBaseId = null;
          _lastHighlightedId = tappedPin.rawId;
        });
        await _openLampActionSheet(tappedPin, prefilledScannedId: targetId);
        return;
      } else {
        await LocalDb.instance.movePinCoordinates(targetId, _selectedPdf, _selectedPage, tapX, tapY);
        final updatedPins = await LocalDb.instance.getPinsForPage(_selectedPdf, _selectedPage);
        final movedPin = updatedPins.firstWhere(
          (p) => p.rawId.toLowerCase() == targetId.toLowerCase(),
          orElse: () => LampPin(
            pdfName: _selectedPdf,
            pageIndex: _selectedPage,
            rawId: targetId,
            currentId: '',
            x0: tapX - 10,
            y0: tapY - 3,
            x1: tapX + 10,
            y1: tapY + 3,
            pageWidth: _pdfPageWidth,
            pageHeight: _pdfPageHeight,
            isManualPin: true,
          ),
        );

        if (!mounted) return;
        setState(() {
          _pendingRelocateBaseId = null;
          _pagePins = updatedPins;
          _lastHighlightedId = movedPin.rawId;
        });
        await _openLampActionSheet(movedPin, prefilledScannedId: targetId);
        return;
      }
    }

    // Kliknięcie w dowolną oprawę na mapie (aktywne zarówno w trybie inwentaryzacji, jak i po wskazaniu punktu)
    final closestPin = _hitTestPin(tapX, tapY);
    if (closestPin != null) {
      setState(() {
        _lastHighlightedId = closestPin.rawId;
        _pendingVerifyPin = null;
      });
      await _openLampActionSheet(closestPin);
    }
  }

  Future<void> _openLampActionSheet(LampPin pin, {String? prefilledScannedId}) async {
    final existing = _statuses[pin.rawId.toLowerCase()] ??
        (pin.currentId.isNotEmpty ? _statuses[pin.currentId.toLowerCase()] : null);

    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => LampActionSheet(
        pin: pin,
        existingStatus: existing,
        prefilledScannedId: prefilledScannedId,
      ),
    );

    if (saved == true) {
      setState(() => _lastHighlightedId = pin.rawId);
      await _reloadAll();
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
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Błąd synchronizacji: $e')));
      }
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final highlightedStatus = _lastHighlightedId != null
        ? _statuses[_lastHighlightedId!.toLowerCase()]
        : null;

    return Scaffold(
      appBar: AppBar(
        title: Text(_inventoryMode ? 'Inwentaryzacja (${_pagePins.length})' : 'Audyt (${_pagePins.length})'),
        leading: _inventoryMode
            ? IconButton(
                tooltip: 'Powrót do menu głównego',
                icon: const Icon(Icons.arrow_back),
                onPressed: () {
                  setState(() {
                    _inventoryMode = false;
                    _pendingVerifyPin = null;
                  });
                },
              )
            : null,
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

          // Pasek wyszukiwania ręcznego z ikonką skanera w trybie inwentaryzacji
          if (_inventoryMode)
            Container(
              color: Colors.indigo.shade50,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      decoration: const InputDecoration(
                        hintText: 'Wyszukaj kod oprawy (np. 60A5 lub pełny)...',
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

          // Czysty, niezasłaniający mapy pasek potwierdzenia zeskanowanej oprawy
          if (_pendingVerifyPin != null)
            Container(
              width: double.infinity,
              color: Colors.blue.shade900,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Zaznaczono: ${_pendingVerifyPin!.rawId}'
                    '${highlightedStatus != null && highlightedStatus.hasBattery ? " • Bateria: ${highlightedStatus.batteryCapacity}" : ""}'
                    '${highlightedStatus != null && highlightedStatus.hasModule ? " • Moduł: OK" : ""}',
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
                        label: const Text('Złe miejsce', style: TextStyle(fontSize: 12)),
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
                      'Dotknij na mapie właściwe miejsce oprawy $_pendingRelocateBaseId',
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
                              if (_pagePngBytes != null)
                                Positioned(
                                  left: offsetX,
                                  top: offsetY,
                                  width: renderedW,
                                  height: renderedH,
                                  child: Image.memory(
                                    _pagePngBytes!,
                                    fit: BoxFit.fill,
                                    filterQuality: FilterQuality.high,
                                  ),
                                ),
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

          // Dolny pasek z głównymi akcjami na widocznej mapie
          if (_pdfNames.isNotEmpty)
            SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.white,
                  boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.12), blurRadius: 6, offset: const Offset(0, -2))],
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        onPressed: () => _startScanFlow(openSheetDirect: false),
                        icon: const Icon(Icons.qr_code_scanner),
                        label: const Text('SKANUJ LAMPĘ'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          backgroundColor: _inventoryMode ? Colors.indigo.shade700 : Colors.white,
                          foregroundColor: _inventoryMode ? Colors.white : Colors.indigo.shade800,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        onPressed: () {
                          setState(() {
                            _inventoryMode = !_inventoryMode;
                            _pendingVerifyPin = null;
                          });
                        },
                        icon: Icon(_inventoryMode ? Icons.map : Icons.fact_check_outlined),
                        label: Text(_inventoryMode ? 'WIDOK MAPY' : 'INWENTARYZUJ'),
                      ),
                    ),
                  ],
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

  @override
  void paint(Canvas canvas, Size size) {
    final safeZoom = zoom.clamp(1.0, 24.0);

    for (final pin in pins) {
      final st = statuses[pin.rawId.toLowerCase()] ??
          (pin.currentId.isNotEmpty ? statuses[pin.currentId.toLowerCase()] : null);

      final rect = Rect.fromLTRB(
        pin.x0 * scale - 0.8,
        pin.y0 * scale - 0.8,
        pin.x1 * scale + 0.8,
        pin.y1 * scale + 0.8,
      );

      final isLast = lastHighlightedId != null &&
          (pin.rawId.toLowerCase() == lastHighlightedId!.toLowerCase() ||
              pin.currentId.toLowerCase() == lastHighlightedId!.toLowerCase());

      if (st != null && st.isDeleted) {
        final delBorder = Paint()
          ..color = Colors.redAccent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2 / safeZoom;
        canvas.drawRect(rect, delBorder);
        canvas.drawLine(rect.topLeft, rect.bottomRight, delBorder);
        canvas.drawLine(rect.bottomLeft, rect.topRight, delBorder);
        continue;
      }

      Color borderColor = Colors.blue.withOpacity(0.55);
      double strokeW = 0.9 / safeZoom;

      if (st != null && (st.hasBattery || st.hasModule || st.comment.isNotEmpty)) {
        if (st.hasBattery && st.hasModule) {
          borderColor = const Color(0xFFD500F9);
          strokeW = 1.5 / safeZoom;
        } else if (st.hasBattery) {
          borderColor = const Color(0xFF9C27B0);
          strokeW = 1.3 / safeZoom;
        } else if (st.hasModule) {
          borderColor = const Color(0xFFD32F2F);
          strokeW = 1.3 / safeZoom;
        } else {
          borderColor = const Color(0xFF2E7D32);
          strokeW = 1.3 / safeZoom;
        }
      } else if (pin.isManualPin) {
        borderColor = Colors.amber.shade800;
        strokeW = 1.3 / safeZoom;
      }

      // Wyraźne, ale niezasłaniające obramowanie wybranej/zeskanowanej oprawy
      if (isLast) {
        borderColor = Colors.cyanAccent;
        strokeW = 2.2 / safeZoom;
        canvas.drawRect(rect.inflate(2.0 / safeZoom), Paint()
          ..color = Colors.blue.withOpacity(0.28)
          ..style = PaintingStyle.fill);
      }

      final boxPaint = Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW;
      canvas.drawRect(rect, boxPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _PinsOverlayPainter oldDelegate) => true;
}
