import 'package:flutter/material.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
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

  bool _handled = false;
  bool _isOcrBusy = false;
  String _liveHint = 'Skieruj kamerę na kod QR lub naklejkę z numerem 00-15-...';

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
    Navigator.of(context).pop(IdUtils.formatMacId(id));
  }

  Future<void> _runOcrFromCameraFrame(BarcodeCapture capture) async {
    if (_handled || _isOcrBusy) return;
    final imgBytes = capture.image;
    if (imgBytes == null) return;

    _isOcrBusy = true;
    try {
      // Szybka analiza OCR jeśli QR nie został złapany
      // (W MobileScanner v5 klatka ma metadane rozmiaru)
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
                      final extracted = IdUtils.extractLampIdFromText(raw);
                      if (extracted != null) {
                        _returnId(extracted);
                        return;
                      } else if (raw.trim().isNotEmpty) {
                        setState(() => _liveHint = 'Odczytano: $raw (szukam 00-15-...)');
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
                const Text(
                  'Lub wpisz ręcznie końcówkę / pełny numer (np. 184C-6120):',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _manualCtrl,
                        textCapitalization: TextCapitalization.characters,
                        decoration: const InputDecoration(
                          hintText: '00-15-XXXX-XXXX lub XXXX-XXXX',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: () {
                        final txt = _manualCtrl.text.trim().toUpperCase();
                        if (txt.isEmpty) return;
                        final parsed = IdUtils.extractLampIdFromText(txt) ??
                            (IdUtils.normalizeRaw(txt).length == 8
                                ? IdUtils.formatMacId('0015${IdUtils.normalizeRaw(txt)}')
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
