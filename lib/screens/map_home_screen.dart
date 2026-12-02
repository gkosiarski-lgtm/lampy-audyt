import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/lamp_record.dart';
import '../services/google_sync_service.dart';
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
  final TransformationController _transformCtrl = TransformationController();

  List<String> _pdfNames = [];
  String _selectedPdf = '';
  int _selectedPage = 0;

  Uint8List? _renderedPageBytes;
  double _pdfPageWidth = 1000;
  double _pdfPageHeight = 1000;

  List<LampPin> _pagePins = [];
  Map<String, LampStatus> _statusesMap = {};
  LampPin? _lastDonePin;

  String? _pendingNewLampIdToPlace;
  int _pendingSyncCount = 0;
  bool _syncing = false;
  bool _loadingMap = false;

  @override
  void initState() {
    super.initState();
    _initWorkspace();
  }

  @override
  void dispose() {
    _transformCtrl.dispose();
    super.dispose();
  }

  Future<void> _initWorkspace() async {
    final prefs = await SharedPreferences.getInstance();
    final pdfs = prefs.getStringList('loaded_pdfs') ?? [];
    final statuses = await LocalDb.instance.getAllStatusesMap();
    final qCount = await LocalDb.instance.getPendingCount();

    if (!mounted) return;
    setState(() {
      _pdfNames = pdfs;
      _statusesMap = statuses;
      _pendingSyncCount = qCount;
      if (_pdfNames.isNotEmpty && (_selectedPdf.isEmpty || !_pdfNames.contains(_selectedPdf))) {
        _selectedPdf = _pdfNames.first;
      }
    });

    if (_selectedPdf.isNotEmpty) {
      await _loadPdfPage(_selectedPdf, _selectedPage);
    }
  }

  Future<void> _loadPdfPage(String pdfName, int pageIndex) async {
    if (_loadingMap) return;
    setState(() {
      _loadingMap = true;
      _selectedPdf = pdfName;
      _selectedPage = pageIndex;
    });

    try {
      final pins = await LocalDb.instance.getPinsForPage(pdfName, pageIndex);
      final statuses = await LocalDb.instance.getAllStatusesMap();

      double pageW = _pdfPageWidth;
      double pageH = _pdfPageHeight;
      if (pins.isNotEmpty) {
        pageW = pins.first.pageWidth;
        pageH = pins.first.pageHeight;
      }

      final appDir = await getApplicationDocumentsDirectory();
      final pdfDir = p.join(appDir.path, 'rzuty_pdf');
      final pngFile = File(p.join(pdfDir, '${pdfName}_p$pageIndex.png'));

      Uint8List? renderedPng;
      if (pngFile.existsSync()) {
        // Błyskawiczny odczyt gotowego obrazu PNG (0 ms parsowania CAD)
        renderedPng = await pngFile.readAsBytes();
      } else {
        final pdfFile = File(p.join(pdfDir, pdfName));
        if (!pdfFile.existsSync()) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Brak pliku $pdfName — wczytaj go ponownie w Ustawieniach.')),
            );
          }
          return;
        }
        final pdfBytes = await pdfFile.readAsBytes();
        await for (final raster in Printing.raster(pdfBytes, pages: [pageIndex], dpi: 72)) {
          renderedPng = await raster.toPng();
          await pngFile.writeAsBytes(renderedPng);
          break;
        }
      }

      if (!mounted) return;
      setState(() {
        _pdfPageWidth = pageW;
        _pdfPageHeight = pageH;
        _renderedPageBytes = renderedPng;
        _pagePins = pins;
        _statusesMap = statuses;
        _transformCtrl.value = Matrix4.identity();
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Błąd ładowania planu $pdfName: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _loadingMap = false);
      }
    }
  }

  void _focusOnPin(LampPin pin) {
    if (!mounted) return;
    final screenW = MediaQuery.of(context).size.width;
    final screenH = MediaQuery.of(context).size.height - 180;
    const double targetScale = 2.2;

    final cx = (pin.x0 + pin.x1) / 2;
    final cy = (pin.y0 + pin.y1) / 2;

    final dx = (screenW / 2) - cx * targetScale;
    final dy = (screenH / 2) - cy * targetScale;

    _transformCtrl.value = Matrix4.identity()
      ..translate(dx, dy)
      ..scale(targetScale);
  }

  Future<void> _openScanner() async {
    final scannedId = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ScannerScreen()),
    );
    if (scannedId == null || scannedId.isEmpty || !mounted) return;

    await Future.delayed(const Duration(milliseconds: 250));
    if (!mounted) return;

    LampPin? pin;
    final normQuery = scannedId.trim().toLowerCase();
    for (final pItem in _pagePins) {
      if (pItem.rawId.toLowerCase() == normQuery || pItem.currentId.toLowerCase() == normQuery) {
        pin = pItem;
        break;
      }
    }
    pin ??= await LocalDb.instance.findPinByAnyId(scannedId);

    if (!mounted) return;
    if (pin != null) {
      if (pin.pdfName != _selectedPdf || pin.pageIndex != _selectedPage) {
        await _loadPdfPage(pin.pdfName, pin.pageIndex);
      }
      _focusOnPin(pin);
      await _openLampActionSheet(pin, prefilledScannedId: scannedId);
    } else {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Nie znaleziono $scannedId na mapie'),
          content: const Text(
            'Co chcesz zrobić?\n'
            '1. Wskaż palcem nowe miejsce na planie i dodaj oprawę.\n'
            '2. Lub kliknij istniejącą lampę na planie, aby podmienić jej numer.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Kliknę istniejącą na mapie'),
            ),
            ElevatedButton(
              onPressed: () {
                Navigator.pop(ctx);
                setState(() => _pendingNewLampIdToPlace = scannedId);
              },
              child: const Text('Wskaż nowe miejsce na planie'),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _openLampActionSheet(LampPin pin, {String? prefilledScannedId}) async {
    if (!mounted) return;
    final existingStatus = _statusesMap[pin.rawId.toLowerCase()] ?? _statusesMap[pin.displayId.toLowerCase()];
    final result = await showModalBottomSheet<LampStatus>(
      context: context,
      isScrollControlled: true,
      builder: (_) => LampActionSheet(
        pin: pin,
        existingStatus: existingStatus,
        prefilledScannedId: prefilledScannedId,
      ),
    );

    if (result != null && mounted) {
      final updatedPins = await LocalDb.instance.getPinsForPage(_selectedPdf, _selectedPage);
      final updatedStatuses = await LocalDb.instance.getAllStatusesMap();
      final qCount = await LocalDb.instance.getPendingCount();

      setState(() {
        _pagePins = updatedPins;
        _statusesMap = updatedStatuses;
        _pendingSyncCount = qCount;
        _lastDonePin = pin;
      });

      _syncNow(silent: true);
    }
  }

  Future<void> _handleTapOnMap(TapUpDetails details) async {
    final tapX = details.localPosition.dx;
    final tapY = details.localPosition.dy;

    if (_pendingNewLampIdToPlace != null) {
      final newId = _pendingNewLampIdToPlace!;
      final newPin = LampPin(
        pdfName: _selectedPdf,
        pageIndex: _selectedPage,
        rawId: newId,
        currentId: newId,
        x0: tapX - 22,
        y0: tapY - 7,
        x1: tapX + 22,
        y1: tapY + 7,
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

    LampPin? hitPin;
    double bestDist = double.infinity;
    for (final pin in _pagePins) {
      if (tapX >= pin.x0 - 12 && tapX <= pin.x1 + 12 && tapY >= pin.y0 - 12 && tapY <= pin.y1 + 12) {
        final cx = (pin.x0 + pin.x1) / 2;
        final cy = (pin.y0 + pin.y1) / 2;
        final dist = (tapX - cx) * (tapX - cx) + (tapY - cy) * (tapY - cy);
        if (dist < bestDist) {
          bestDist = dist;
          hitPin = pin;
        }
      }
    }

    if (hitPin != null) {
      await _openLampActionSheet(hitPin);
    }
  }

  Future<void> _syncNow({bool silent = false}) async {
    if (_syncing) return;
    setState(() => _syncing = true);
    try {
      final msg = await GoogleSyncService.instance.flushOfflineQueue();
      final statuses = await LocalDb.instance.getAllStatusesMap();
      final qCount = await LocalDb.instance.getPendingCount();
      final pins = _selectedPdf.isNotEmpty
          ? await LocalDb.instance.getPinsForPage(_selectedPdf, _selectedPage)
          : <LampPin>[];

      if (!mounted) return;
      setState(() {
        _statusesMap = statuses;
        _pendingSyncCount = qCount;
        _pagePins = pins;
      });

      if (!silent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (e) {
      if (!silent && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Błąd synchronizacji: $e')));
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Audyt (${_pagePins.length} pkt)'),
        actions: [
          if (_lastDonePin != null)
            IconButton(
              tooltip: 'Pokaż ostatnią zrobioną oprawę',
              icon: const Icon(Icons.my_location, color: Colors.cyan),
              onPressed: () async {
                if (_lastDonePin!.pdfName != _selectedPdf || _lastDonePin!.pageIndex != _selectedPage) {
                  await _loadPdfPage(_lastDonePin!.pdfName, _lastDonePin!.pageIndex);
                }
                _focusOnPin(_lastDonePin!);
              },
            ),
          Stack(
            alignment: Alignment.center,
            children: [
              IconButton(
                tooltip: 'Synchronizuj z Google Drive / Excel',
                icon: _syncing
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.cloud_sync),
                onPressed: _syncing ? null : () => _syncNow(silent: false),
              ),
              if (_pendingSyncCount > 0)
                Positioned(
                  right: 6,
                  top: 6,
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: const BoxDecoration(color: Colors.red, shape: BoxShape.circle),
                    child: Text(
                      '$_pendingSyncCount',
                      style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: () async {
              await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
              await _initWorkspace();
            },
          ),
        ],
      ),
      body: _pdfNames.isEmpty
          ? Center(
              child: ElevatedButton.icon(
                icon: const Icon(Icons.settings),
                label: const Text('Wczytaj czyste pliki PDF w Ustawieniach'),
                onPressed: () async {
                  await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
                  await _initWorkspace();
                },
              ),
            )
          : Column(
              children: [
                Container(
                  color: Colors.grey.shade200,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: DropdownButton<String>(
                          isExpanded: true,
                          value: _selectedPdf,
                          items: _pdfNames
                              .map((n) => DropdownMenuItem(value: n, child: Text(n, overflow: TextOverflow.ellipsis)))
                              .toList(),
                          onChanged: _loadingMap
                              ? null
                              : (v) {
                                  if (v != null && v != _selectedPdf) {
                                    _loadPdfPage(v, 0);
                                  }
                                },
                        ),
                      ),
                      if (_loadingMap)
                        const Padding(
                          padding: EdgeInsets.only(left: 8),
                          child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                        ),
                    ],
                  ),
                ),

                if (_pendingNewLampIdToPlace != null)
                  Container(
                    width: double.infinity,
                    color: Colors.orange.shade800,
                    padding: const EdgeInsets.all(10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Dotknij palcem na planie miejsca dla nowej lampy: $_pendingNewLampIdToPlace',
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                          ),
                        ),
                        TextButton(
                          onPressed: () => setState(() => _pendingNewLampIdToPlace = null),
                          child: const Text('ANULUJ', style: TextStyle(color: Colors.white)),
                        ),
                      ],
                    ),
                  ),

                Expanded(
                  child: _renderedPageBytes == null
                      ? const Center(child: CircularProgressIndicator())
                      : InteractiveViewer(
                          transformationController: _transformCtrl,
                          minScale: 0.3,
                          maxScale: 10.0,
                          boundaryMargin: const EdgeInsets.all(200),
                          child: GestureDetector(
                            onTapUp: _handleTapOnMap,
                            child: SizedBox(
                              width: _pdfPageWidth,
                              height: _pdfPageHeight,
                              child: Stack(
                                children: [
                                  Image.memory(
                                    _renderedPageBytes!,
                                    width: _pdfPageWidth,
                                    height: _pdfPageHeight,
                                    fit: BoxFit.fill,
                                    gaplessPlayback: true,
                                    cacheWidth: _pdfPageWidth.round().clamp(400, 2400),
                                  ),
                                  CustomPaint(
                                    size: Size(_pdfPageWidth, _pdfPageHeight),
                                    painter: _PinsCanvasPainter(
                                      pins: _pagePins,
                                      statusesMap: _statusesMap,
                                      lastDonePin: _lastDonePin,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                ),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _openScanner,
        icon: const Icon(Icons.qr_code_scanner),
        label: const Text('SKANUJ LAMPĘ'),
      ),
    );
  }
}

class _PinsCanvasPainter extends CustomPainter {
  final List<LampPin> pins;
  final Map<String, LampStatus> statusesMap;
  final LampPin? lastDonePin;

  _PinsCanvasPainter({
    required this.pins,
    required this.statusesMap,
    required this.lastDonePin,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final fillPaint = Paint()..style = PaintingStyle.fill;
    final strokePaint = Paint()..style = PaintingStyle.stroke;

    for (final pin in pins) {
      final st = statusesMap[pin.rawId.toLowerCase()] ?? statusesMap[pin.displayId.toLowerCase()];
      final vType = st?.visualType ?? 'NONE';
      final isLastDone = lastDonePin != null &&
          lastDonePin!.rawId.toLowerCase() == pin.rawId.toLowerCase() &&
          lastDonePin!.pdfName == pin.pdfName;

      final rect = Rect.fromLTRB(pin.x0 - 3, pin.y0 - 2, pin.x1 + 3, pin.y1 + 2);

      if (vType == 'NONE') {
        fillPaint.color = const Color(0x1E2196F3);
        canvas.drawRect(rect, fillPaint);
        strokePaint
          ..color = const Color(0x662196F3)
          ..strokeWidth = 0.7;
        canvas.drawRect(rect, strokePaint);
      } else {
        if (vType == 'BAT' || vType == 'BOTH') {
          fillPaint.color = const Color(0xFFA61499);
        } else if (vType == 'MOD') {
          fillPaint.color = const Color(0xFFD90D0D);
        } else {
          fillPaint.color = const Color(0xFFFFB300);
        }
        canvas.drawRect(rect, fillPaint);

        final textColor = (vType == 'BOTH')
            ? const Color(0xFFFF4444)
            : (vType == 'COMMENT_ONLY' ? Colors.black : Colors.white);

        final tp = TextPainter(
          text: TextSpan(
            text: pin.displayId,
            style: TextStyle(
              color: textColor,
              fontSize: 7.5,
              fontWeight: FontWeight.bold,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();

        final isVertical = rect.height > (rect.width * 1.2);
        canvas.save();
        canvas.translate(rect.center.dx, rect.center.dy);
        if (isVertical) {
          canvas.rotate(-1.5707963);
        }
        tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
        canvas.restore();
      }

      if (isLastDone) {
        strokePaint
          ..color = Colors.cyanAccent
          ..strokeWidth = 3.5;
        canvas.drawRect(rect.inflate(3), strokePaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PinsCanvasPainter oldDelegate) {
    return oldDelegate.pins != pins ||
        oldDelegate.statusesMap != statusesMap ||
        oldDelegate.lastDonePin != lastDonePin;
  }
}
