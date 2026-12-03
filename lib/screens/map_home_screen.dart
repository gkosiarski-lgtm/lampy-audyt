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

  // Trwale pamiętane ID ostatniej aktywnej/wybranej oprawy (nie znika przy ruchu mapy)
  String _lastHighlightedId = '';
  String _lastHighlightedPdf = '';
  int _lastHighlightedPage = 0;

  // Stan weryfikacji lokalizacji po zeskanowaniu
  LampPin? _pinPendingVerification;
  String? _scannedIdPendingVerification;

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

    final savedLastId = prefs.getString('last_highlighted_id') ?? '';
    final savedLastPdf = prefs.getString('last_highlighted_pdf') ?? '';
    final savedLastPage = prefs.getInt('last_highlighted_page') ?? 0;

    if (!mounted) return;
    setState(() {
      _pdfNames = pdfs;
      _statusesMap = statuses;
      _pendingSyncCount = qCount;
      _lastHighlightedId = savedLastId;
      _lastHighlightedPdf = savedLastPdf;
      _lastHighlightedPage = savedLastPage;
      if (_pdfNames.isNotEmpty && (_selectedPdf.isEmpty || !_pdfNames.contains(_selectedPdf))) {
        _selectedPdf = _pdfNames.first;
      }
    });

    if (_selectedPdf.isNotEmpty) {
      await _loadPdfPage(_selectedPdf, _selectedPage);
    }
  }

  Future<void> _setLastHighlightedPin(LampPin pin) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('last_highlighted_id', pin.rawId);
    await prefs.setString('last_highlighted_pdf', pin.pdfName);
    await prefs.setInt('last_highlighted_page', pin.pageIndex);
    if (!mounted) return;
    setState(() {
      _lastHighlightedId = pin.rawId;
      _lastHighlightedPdf = pin.pdfName;
      _lastHighlightedPage = pin.pageIndex;
    });
  }

  Future<void> _loadPdfPage(String pdfName, int pageIndex, {bool resetTransform = true}) async {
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
        await for (final raster in Printing.raster(pdfBytes, pages: [pageIndex], dpi: 150)) {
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
        if (resetTransform) {
          _transformCtrl.value = Matrix4.identity();
        }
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
    final screenH = MediaQuery.of(context).size.height - 220;
    const double targetScale = 2.8;

    final cx = (pin.x0 + pin.x1) / 2;
    final cy = (pin.y0 + pin.y1) / 2;

    final dx = (screenW / 2) - cx * targetScale;
    final dy = (screenH / 2) - cy * targetScale;

    setState(() {
      _transformCtrl.value = Matrix4.identity()
        ..translate(dx, dy)
        ..scale(targetScale);
    });
  }

  Future<void> _openScanner() async {
    final scannedId = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ScannerScreen()),
    );
    if (scannedId == null || scannedId.isEmpty || !mounted) return;

    await Future.delayed(const Duration(milliseconds: 200));
    if (!mounted) return;

    LampPin? pin;
    final normQuery = scannedId.trim().toLowerCase();
    final statuses = await LocalDb.instance.getAllStatusesMap();

    // Szukamy najpierw wśród nieusuniętych lamp na bieżącej stronie
    for (final pItem in _pagePins) {
      final st = statuses[pItem.rawId.toLowerCase()];
      if (st != null && st.isDeleted) continue;
      if (pItem.rawId.toLowerCase() == normQuery || pItem.currentId.toLowerCase() == normQuery) {
        pin = pItem;
        break;
      }
    }
    pin ??= await LocalDb.instance.findPinByAnyId(scannedId);

    if (!mounted) return;
    if (pin != null) {
      if (pin.pdfName != _selectedPdf || pin.pageIndex != _selectedPage) {
        await _loadPdfPage(pin.pdfName, pin.pageIndex, resetTransform: false);
      }
      await _setLastHighlightedPin(pin);
      _focusOnPin(pin);

      // Najpierw pokazujemy lampę na planie i prosimy o potwierdzenie lokalizacji
      setState(() {
        _pinPendingVerification = pin;
        _scannedIdPendingVerification = scannedId;
        _pendingNewLampIdToPlace = null;
      });
    } else {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Nie znaleziono $scannedId na mapie'),
          content: const Text(
            'Co chcesz zrobić?\n'
            '1. Wskaż palcem miejsce na planie i dodaj jako nową oprawę (brak-nowa oprawa).\n'
            '2. Lub dotknij istniejącą lampę na planie, aby podmienić jej numer.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Wskażę istniejącą lampę'),
            ),
            ElevatedButton(
              onPressed: () {
                Navigator.pop(ctx);
                setState(() {
                  _pendingNewLampIdToPlace = scannedId;
                  _pinPendingVerification = null;
                });
              },
              child: const Text('Wskaż nowe miejsce na planie'),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _openLampActionSheet(
    LampPin pin, {
    String? prefilledScannedId,
    bool startAsDeleted = false,
  }) async {
    if (!mounted) return;
    await _setLastHighlightedPin(pin);
    final existingStatus = _statusesMap[pin.rawId.toLowerCase()] ??
        (_statusesMap[pin.displayId.toLowerCase()]?.isDeleted == false
            ? _statusesMap[pin.displayId.toLowerCase()]
            : null);

    final result = await showModalBottomSheet<LampStatus>(
      context: context,
      isScrollControlled: true,
      builder: (_) => LampActionSheet(
        pin: pin,
        existingStatus: existingStatus,
        prefilledScannedId: prefilledScannedId,
        startAsDeleted: startAsDeleted,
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
        _pinPendingVerification = null;
        _scannedIdPendingVerification = null;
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
        x0: tapX - 30,
        y0: tapY - 9,
        x1: tapX + 30,
        y1: tapY + 9,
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
      if (tapX >= pin.x0 - 16 && tapX <= pin.x1 + 16 && tapY >= pin.y0 - 16 && tapY <= pin.y1 + 16) {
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
      setState(() {
        _pinPendingVerification = null;
        _scannedIdPendingVerification = null;
      });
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
          if (_lastHighlightedId.isNotEmpty)
            IconButton(
              tooltip: 'Pokaż ostatnią wybraną oprawę',
              icon: const Icon(Icons.my_location, color: Colors.blue),
              onPressed: () async {
                if (_lastHighlightedPdf.isNotEmpty &&
                    (_lastHighlightedPdf != _selectedPdf || _lastHighlightedPage != _selectedPage)) {
                  await _loadPdfPage(_lastHighlightedPdf, _lastHighlightedPage, resetTransform: false);
                }
                final target = _pagePins.where((p) => p.rawId.toLowerCase() == _lastHighlightedId.toLowerCase());
                if (target.isNotEmpty) {
                  _focusOnPin(target.first);
                }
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
                            'Dotknij palcem na planie miejsca dla oprawy: $_pendingNewLampIdToPlace',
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

                // Pasek weryfikacji lokalizacji po zeskanowaniu
                if (_pinPendingVerification != null)
                  Container(
                    width: double.infinity,
                    color: Colors.blue.shade900,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          'Zlokalizowano na planie: ${_scannedIdPendingVerification ?? _pinPendingVerification!.displayId}\n'
                          'Sprawdź, czy fizycznie stoisz pod tą oprawą na rysunku:',
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.green.shade600,
                                foregroundColor: Colors.white,
                              ),
                              onPressed: () {
                                final pConfirm = _pinPendingVerification!;
                                final sId = _scannedIdPendingVerification;
                                setState(() {
                                  _pinPendingVerification = null;
                                  _scannedIdPendingVerification = null;
                                });
                                _openLampActionSheet(pConfirm, prefilledScannedId: sId);
                              },
                              icon: const Icon(Icons.check, size: 18),
                              label: const Text('Potwierdź i edytuj'),
                            ),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.amberAccent,
                                side: const BorderSide(color: Colors.amberAccent),
                              ),
                              onPressed: () {
                                final sId = _scannedIdPendingVerification ?? _pinPendingVerification!.displayId;
                                setState(() {
                                  _pinPendingVerification = null;
                                  _scannedIdPendingVerification = null;
                                  _pendingNewLampIdToPlace = sId;
                                });
                              },
                              icon: const Icon(Icons.wrong_location, size: 18),
                              label: const Text('Złe miejsce — wskaż na mapie'),
                            ),
                            TextButton(
                              onPressed: () => setState(() {
                                _pinPendingVerification = null;
                                _scannedIdPendingVerification = null;
                              }),
                              child: const Text('Anuluj', style: TextStyle(color: Colors.white70)),
                            ),
                          ],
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
                          maxScale: 12.0,
                          boundaryMargin: const EdgeInsets.all(250),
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
                                    cacheWidth: (_pdfPageWidth * 2.1).round().clamp(800, 4096),
                                  ),
                                  CustomPaint(
                                    size: Size(_pdfPageWidth, _pdfPageHeight),
                                    painter: _PinsCanvasPainter(
                                      pins: _pagePins,
                                      statusesMap: _statusesMap,
                                      lastHighlightedId: _lastHighlightedId,
                                      lastHighlightedPdf: _lastHighlightedPdf,
                                      lastHighlightedPage: _lastHighlightedPage,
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
  final String lastHighlightedId;
  final String lastHighlightedPdf;
  final int lastHighlightedPage;

  _PinsCanvasPainter({
    required this.pins,
    required this.statusesMap,
    required this.lastHighlightedId,
    required this.lastHighlightedPdf,
    required this.lastHighlightedPage,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final fillPaint = Paint()..style = PaintingStyle.fill;
    final strokePaint = Paint()..style = PaintingStyle.stroke;

    for (final pin in pins) {
      final st = statusesMap[pin.rawId.toLowerCase()] ??
          (statusesMap[pin.displayId.toLowerCase()]?.isDeleted == false
              ? statusesMap[pin.displayId.toLowerCase()]
              : null);
      final vType = st?.visualType ?? 'NONE';

      final isLastSelected = lastHighlightedId.isNotEmpty &&
          lastHighlightedId.toLowerCase() == pin.rawId.toLowerCase() &&
          lastHighlightedPdf == pin.pdfName &&
          lastHighlightedPage == pin.pageIndex;

      // Większy margines ramki, żeby w pełni przykrywała oryginalny napis i mieściła 8-znakowy HEX
      final rect = Rect.fromLTRB(pin.x0 - 6, pin.y0 - 3, pin.x1 + 6, pin.y1 + 3);
      final isVertical = rect.height > (rect.width * 1.2);

      if (vType == 'NONE') {
        fillPaint.color = const Color(0x182196F3);
        canvas.drawRect(rect, fillPaint);
        strokePaint
          ..color = const Color(0x882196F3)
          ..strokeWidth = 0.9;
        canvas.drawRect(rect, strokePaint);
      } else if (vType == 'DELETED') {
        // Oprawa usunięta z planu -> przyciemnione tło + wyraźne czerwone przekreślenie
        fillPaint.color = const Color(0xCC263238);
        canvas.drawRect(rect, fillPaint);

        _drawFittedLabel(
          canvas: canvas,
          rect: rect,
          text: pin.rawId,
          color: Colors.white70,
          isVertical: isVertical,
          strikeThrough: true,
        );

        strokePaint
          ..color = Colors.redAccent
          ..strokeWidth = 2.0;
        canvas.drawRect(rect, strokePaint);
        canvas.drawLine(rect.topLeft, rect.bottomRight, strokePaint);
        canvas.drawLine(rect.bottomLeft, rect.topRight, strokePaint);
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
            ? const Color(0xFFFF5252)
            : (vType == 'COMMENT_ONLY' ? Colors.black : Colors.white);

        _drawFittedLabel(
          canvas: canvas,
          rect: rect,
          text: pin.displayId,
          color: textColor,
          isVertical: isVertical,
          strikeThrough: false,
        );
      }

      if (isLastSelected) {
        strokePaint
          ..color = const Color(0xFF00B0FF)
          ..strokeWidth = 3.5;
        canvas.drawRect(rect.inflate(3.5), strokePaint);
      }
    }
  }

  void _drawFittedLabel({
    required Canvas canvas,
    required Rect rect,
    required String text,
    required Color color,
    required bool isVertical,
    required bool strikeThrough,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: 9.0,
          fontWeight: FontWeight.bold,
          decoration: strikeThrough ? TextDecoration.lineThrough : TextDecoration.none,
          decorationColor: Colors.redAccent,
          decorationThickness: 2.0,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();

    final double availW = (isVertical ? rect.height : rect.width) - 4.0;
    final double availH = (isVertical ? rect.width : rect.height) - 2.0;
    double scale = 1.0;
    if (tp.width > availW && tp.width > 0) {
      scale = availW / tp.width;
    }
    if (tp.height * scale > availH && tp.height > 0) {
      final hScale = availH / tp.height;
      if (hScale < scale) scale = hScale;
    }

    canvas.save();
    canvas.translate(rect.center.dx, rect.center.dy);
    if (isVertical) {
      canvas.rotate(-1.5707963);
    }
    canvas.scale(scale);
    tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PinsCanvasPainter oldDelegate) {
    return oldDelegate.pins != pins ||
        oldDelegate.statusesMap != statusesMap ||
        oldDelegate.lastHighlightedId != lastHighlightedId ||
        oldDelegate.lastHighlightedPdf != lastHighlightedPdf ||
        oldDelegate.lastHighlightedPage != lastHighlightedPage;
  }
}
