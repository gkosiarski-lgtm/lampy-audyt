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

  // Siatka 3x3 kafelków HD (indeks [row][col])
  final List<List<Uint8List?>> _tileGrid = List.generate(3, (_) => List.filled(3, null));
  Uint8List? _legacyFullPngBytes;

  double _pdfPageWidth = 2384.0;
  double _pdfPageHeight = 1684.0;

  List<LampPin> _pagePins = [];
  LampStatusMap _statuses = {};
  int _pendingSyncCount = 0;
  bool _isSyncing = false;

  String? _lastHighlightedId;
  LampPin? _pendingVerifyPin;
  String? _pendingVerifyScannedId;

  String? _pendingRelocateBaseId;
  String? _pendingNewLampIdToPlace;

  final TransformationController _transformCtrl = TransformationController();
  final GlobalKey _mapStackKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _reloadAll();
  }

  @override
  void dispose() {
    _transformCtrl.dispose();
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
    final pdfDirPath = p.join(appDir.path, 'rzuty_pdf');

    bool anyTileFound = false;
    final List<List<Uint8List?>> loadedTiles = List.generate(3, (_) => List.filled(3, null));

    for (int r = 0; r < 3; r++) {
      for (int c = 0; c < 3; c++) {
        final tileFile = File(p.join(pdfDirPath, '${pdfName}_p${pageIndex}_t_${r}_$c.png'));
        if (tileFile.existsSync()) {
          loadedTiles[r][c] = await tileFile.readAsBytes();
          anyTileFound = true;
        }
      }
    }

    Uint8List? legacyBytes;
    if (!anyTileFound) {
      final legacyFile = File(p.join(pdfDirPath, '${pdfName}_p$pageIndex.png'));
      if (legacyFile.existsSync()) {
        legacyBytes = await legacyFile.readAsBytes();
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
      for (int r = 0; r < 3; r++) {
        for (int c = 0; c < 3; c++) {
          _tileGrid[r][c] = loadedTiles[r][c];
        }
      }
      _legacyFullPngBytes = legacyBytes;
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

    const double targetZoom = 7.0;
    final dx = (viewW / 2) - (pinCx * targetZoom);
    final dy = (viewH / 2) - (pinCy * targetZoom);

    _transformCtrl.value = Matrix4.identity()
      ..translate(dx, dy)
      ..scale(targetZoom);
  }

  Future<void> _startScanFlow() async {
    final scannedId = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ScannerScreen()),
    );
    if (scannedId == null || scannedId.trim().isEmpty) return;
    final formattedId = IdUtils.formatMacId(scannedId.trim());

    final foundPin = await LocalDb.instance.findPinByAnyId(formattedId);
    if (foundPin != null) {
      if (_selectedPdf != foundPin.pdfName || _selectedPage != foundPin.pageIndex) {
        setState(() {
          _selectedPdf = foundPin.pdfName;
          _selectedPage = foundPin.pageIndex;
        });
        await _loadPdfPageVisuals(foundPin.pdfName, foundPin.pageIndex);
      }

      setState(() {
        _lastHighlightedId = foundPin.rawId;
        _pendingVerifyPin = foundPin;
        _pendingVerifyScannedId = formattedId;
      });

      WidgetsBinding.instance.addPostFrameCallback((_) => _zoomToPin(foundPin));
    } else {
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
    }
  }

  LampPin? _hitTestPin(double tapX, double tapY, {bool manualOnly = false}) {
    LampPin? closestPin;
    double minDist = 36.0;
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
        content: Text(
          'Czy usunąć z rysunku ręcznie dodaną oprawę ${manualPin.rawId}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Anuluj'),
          ),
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

    // 1. Dodawanie nowej oprawy spoza bazy we wskazanym miejscu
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

    // 2. Relokacja oprawy lub podmiana starej etykiety wskazanym kliknięciem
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

    // 3. Zwykłe kliknięcie na oprawę na mapie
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

  Widget _buildMapBackground(double offsetX, double offsetY, double renderedW, double renderedH) {
    bool hasTiles = false;
    for (int r = 0; r < 3; r++) {
      for (int c = 0; c < 3; c++) {
        if (_tileGrid[r][c] != null) hasTiles = true;
      }
    }

    if (hasTiles) {
      final double tileW = renderedW / 3.0;
      final double tileH = renderedH / 3.0;
      final List<Widget> tileWidgets = [];

      for (int r = 0; r < 3; r++) {
        for (int c = 0; c < 3; c++) {
          final bytes = _tileGrid[r][c];
          if (bytes == null) continue;
          tileWidgets.add(
            Positioned(
              left: offsetX + c * tileW,
              top: offsetY + r * tileH,
              width: tileW + 0.5,
              height: tileH + 0.5,
              child: Image.memory(
                bytes,
                fit: BoxFit.fill,
                filterQuality: FilterQuality.high,
              ),
            ),
          );
        }
      }
      return Stack(children: tileWidgets);
    }

    if (_legacyFullPngBytes != null) {
      return Positioned(
        left: offsetX,
        top: offsetY,
        width: renderedW,
        height: renderedH,
        child: Image.memory(
          _legacyFullPngBytes!,
          fit: BoxFit.fill,
          filterQuality: FilterQuality.high,
        ),
      );
    }

    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Audyt (${_pagePins.length} pkt)'),
        actions: [
          if (_lastHighlightedId != null)
            IconButton(
              tooltip: 'Wróć do ostatniej oprawy: $_lastHighlightedId',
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

          if (_pendingVerifyPin != null)
            Container(
              width: double.infinity,
              color: Colors.blue.shade900,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Zlokalizowano na planie: ${_pendingVerifyPin!.rawId}\n'
                    'Sprawdź, czy fizycznie stoisz pod tą oprawą na rysunku:',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(backgroundColor: Colors.green, foregroundColor: Colors.white),
                        icon: const Icon(Icons.check, size: 18),
                        label: const Text('Potwierdź i edytuj'),
                        onPressed: () async {
                          final pin = _pendingVerifyPin!;
                          final scanned = _pendingVerifyScannedId;
                          setState(() => _pendingVerifyPin = null);
                          await _openLampActionSheet(pin, prefilledScannedId: scanned);
                        },
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(foregroundColor: Colors.amberAccent, side: const BorderSide(color: Colors.amberAccent)),
                        icon: const Icon(Icons.wrong_location, size: 18),
                        label: const Text('Złe miejsce — wskaż na mapie'),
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
                        child: const Text('Anuluj', style: TextStyle(color: Colors.white70)),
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
              padding: const EdgeInsets.all(10),
              child: Row(
                children: [
                  const Icon(Icons.touch_app, color: Colors.white),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Dotknij na rzucie miejsce, w którym wisi nowa oprawa $_pendingNewLampIdToPlace',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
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
              padding: const EdgeInsets.all(10),
              child: Row(
                children: [
                  const Icon(Icons.edit_location_alt, color: Colors.white),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Dotknij na mapie właściwe położenie oprawy $_pendingRelocateBaseId',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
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
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _pdfNames.isEmpty ? null : _startScanFlow,
        icon: const Icon(Icons.qr_code_scanner),
        label: const Text('SKANUJ LAMPĘ'),
      ),
    );
  }
}

class _PinsOverlayPainter extends CustomPainter {
  final List<LampPin> pins;
  final LampStatusMap statuses;
  final double scale;
  final String? lastHighlightedId;

  _PinsOverlayPainter({
    required this.pins,
    required this.statuses,
    required this.scale,
    this.lastHighlightedId,
  });

  @override
  void paint(Canvas canvas, Size size) {
    for (final pin in pins) {
      final st = statuses[pin.rawId.toLowerCase()] ??
          (pin.currentId.isNotEmpty ? statuses[pin.currentId.toLowerCase()] : null);

      final rect = Rect.fromLTRB(
        pin.x0 * scale - 2,
        pin.y0 * scale - 2,
        pin.x1 * scale + 2,
        pin.y1 * scale + 2,
      );

      final isLast = lastHighlightedId != null &&
          (pin.rawId.toLowerCase() == lastHighlightedId!.toLowerCase() ||
              pin.currentId.toLowerCase() == lastHighlightedId!.toLowerCase());

      if (isLast) {
        final glowPaint = Paint()
          ..color = Colors.lightBlueAccent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.2;
        canvas.drawRect(rect.inflate(3.0), glowPaint);
      }

      if (st != null && st.isDeleted) {
        final delFill = Paint()..color = Colors.grey.shade800.withOpacity(0.85);
        final delBorder = Paint()
          ..color = Colors.redAccent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6;
        canvas.drawRect(rect, delFill);
        canvas.drawRect(rect, delBorder);

        canvas.drawLine(rect.topLeft, rect.bottomRight, delBorder);
        canvas.drawLine(rect.bottomLeft, rect.topRight, delBorder);

        final tp = TextPainter(
          text: TextSpan(
            text: pin.rawId,
            style: TextStyle(
              color: Colors.white70,
              fontSize: (rect.height * 0.58).clamp(4.0, 9.0),
              decoration: TextDecoration.lineThrough,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: rect.width + 20);
        tp.paint(canvas, Offset(rect.left + (rect.width - tp.width) / 2, rect.top + (rect.height - tp.height) / 2));
        continue;
      }

      if (st == null || (!st.hasBattery && !st.hasModule && st.comment.isEmpty && !pin.isManualPin)) {
        final neutralPaint = Paint()
          ..color = Colors.blue.withOpacity(0.32)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8;
        canvas.drawRect(rect, neutralPaint);
        continue;
      }

      Color frameColor;
      Color textColor = Colors.white;
      if (st.hasBattery && st.hasModule) {
        frameColor = const Color(0xFF9C27B0);
        textColor = const Color(0xFFFF1744);
      } else if (st.hasBattery) {
        frameColor = const Color(0xFF9C27B0);
      } else if (st.hasModule) {
        frameColor = const Color(0xFFD32F2F);
      } else {
        frameColor = const Color(0xFF2E7D32);
      }

      final fillPaint = Paint()..color = frameColor;
      canvas.drawRect(rect, fillPaint);

      final displayId = (st.actualId.isNotEmpty && st.actualId.toLowerCase() != 'brak')
          ? st.actualId
          : pin.rawId;

      final tp = TextPainter(
        text: TextSpan(
          text: displayId,
          style: TextStyle(
            color: textColor,
            fontSize: (rect.height * 0.65).clamp(4.5, 10.0),
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: rect.width + 24);

      tp.paint(
        canvas,
        Offset(rect.left + (rect.width - tp.width) / 2, rect.top + (rect.height - tp.height) / 2),
      );

      if (st.comment.trim().isNotEmpty) {
        final noteTp = TextPainter(
          text: TextSpan(
            text: st.comment.trim(),
            style: const TextStyle(
              color: Colors.red,
              fontSize: 6.5,
              fontWeight: FontWeight.bold,
              backgroundColor: Colors.white70,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: 160);
        noteTp.paint(canvas, Offset(rect.left, rect.bottom + 1));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PinsOverlayPainter oldDelegate) => true;
}
