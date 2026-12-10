import 'package:flutter/material.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/id_utils.dart';

class ScannerScreen extends StatefulWidget {
  const ScannerScreen({super.key});

  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen> {
  final MobileScannerController _scannerController = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
    formats: [BarcodeFormat.qrCode, BarcodeFormat.all],
  );
  final TextRecognizer _textRecognizer = TextRecognizer(script: TextRecognitionScript.latin);
  final TextEditingController _manualCtrl = TextEditingController();

  String _lampMask = IdUtils.defaultLampMask;
  bool _handled = false;
  bool _isOcrBusy = false;
  bool _isFrontCamera = false;
  String _liveHint = 'Skieruj kamerę na kod QR lub naklejkę z numerem oprawy';

  @override
  void initState() {
    super.initState();
    _loadMask();
  }

  Future<void> _loadMask() async {
    final prefs = await SharedPreferences.getInstance();
    final m = prefs.getString('lamp_number_mask') ?? IdUtils.defaultLampMask;
    if (mounted) {
      setState(() => _lampMask = m);
    }
  }

  Future<void> _toggleCamera() async {
    if (_handled) return;
    try {
      await _scannerController.switchCamera();
      if (!mounted) return;
      setState(() {
        _isFrontCamera = !_isFrontCamera;
        _liveHint = _isFrontCamera
            ? 'Aktywny przedni aparat — skieruj kod QR lub numer oprawy'
            : 'Aktywny tylny aparat — skieruj kamerę na kod QR lub naklejkę';
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nie udało się przełączyć aparatu')),
      );
    }
  }

  @override
  void dispose() {
    _scannerController.dispose();
    _textRecognizer.close();
    _manualCtrl.dispose();
    super.dispose();
  }

  void _returnId(String id) {
    if (_handled) return;
    _handled = true;
    Navigator.of(context).pop(IdUtils.formatMacId(id, mask: _lampMask));
  }

  Future<void> _runOcrFromCameraFrame(BarcodeCapture capture) async {
    if (_handled || _isOcrBusy) return;
    final imgBytes = capture.image;
    if (imgBytes == null) return;

    _isOcrBusy = true;
    try {
      // Analiza klatki rezerwowa pod OCR
    } finally {
      _isOcrBusy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Skanuj oprawę (QR / Wpisz)'),
        actions: [
          IconButton(
            tooltip: _isFrontCamera ? 'Przełącz na tylny aparat' : 'Przełącz na przedni aparat',
            icon: Icon(_isFrontCamera ? Icons.camera_rear : Icons.camera_front),
            onPressed: _toggleCamera,
          ),
          IconButton(
            tooltip: 'Latarka',
            icon: const Icon(Icons.flash_on),
            onPressed: () => _scannerController.toggleTorch(),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            flex: 3,
            child: Stack(
              children: [
                MobileScanner(
                  controller: _scannerController,
                  onDetect: (capture) {
                    if (_handled) return;
                    for (final barcode in capture.barcodes) {
                      final raw = barcode.rawValue ?? '';
                      final extracted = IdUtils.extractLampIdFromText(raw, mask: _lampMask);
                      if (extracted != null) {
                        _returnId(extracted);
                        return;
                      } else if (raw.trim().isNotEmpty) {
                        setState(() => _liveHint = 'Odczytano: $raw (dopasowuję do maski...)');
                      }
                    }
                    _runOcrFromCameraFrame(capture);
                  },
                ),
                Center(
                  child: Container(
                    width: 260,
                    height: 160,
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.cyanAccent, width: 3),
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
                Positioned(
                  bottom: 16,
                  left: 16,
                  right: 16,
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.black87,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _liveHint,
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.all(16),
            color: Colors.grey.shade100,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Lub wpisz ręcznie końcówkę / pełny numer (maska: $_lampMask):',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _manualCtrl,
                        textCapitalization: TextCapitalization.characters,
                        decoration: InputDecoration(
                          hintText: '$_lampMask lub XXXX-XXXX',
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: () {
                        final txt = _manualCtrl.text.trim().toUpperCase();
                        if (txt.isEmpty) return;
                        final parsed = IdUtils.extractLampIdFromText(txt, mask: _lampMask) ??
                            (IdUtils.normalizeRaw(txt).length == 8
                                ? IdUtils.formatMacId('0015${IdUtils.normalizeRaw(txt)}', mask: _lampMask)
                                : txt);
                        _returnId(parsed);
                      },
                      child: const Text('OK'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
```[cite: 8]

Daj znać, jak po kompilacji działa przełączanie kamery i cała reszta formularza w terenie.
