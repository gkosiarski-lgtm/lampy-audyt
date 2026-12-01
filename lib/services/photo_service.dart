import 'dart:io';
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class PhotoService {
  /// Przetwarza wykonane zdjęcie i dokleja u dołu czarną stopkę (bez zasłaniania kadru)
  /// z datą, ID oprawy, autorem oraz opcjonalnym komentarzem.
  static Future<File> savePhotoWithBanner({
    required String sourcePath,
    required String lampId,
    required String author,
    required String capacity,
    required String comment,
  }) async {
    final bytes = await File(sourcePath).readAsBytes();
    img.Image? decoded = img.decodeImage(bytes);
    if (decoded == null) {
      return File(sourcePath);
    }

    // Optymalizacja rozdzielczości do max 1600px dłuższego boku (szybka wysyłka LTE, czytelna etykieta)
    if (decoded.width > 1600 || decoded.height > 1600) {
      decoded = decoded.width >= decoded.height
          ? img.copyResize(decoded, width: 1600)
          : img.copyResize(decoded, height: 1600);
    }

    final dateStr = DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now());
    final parts = <String>[
      dateStr,
      'ID: $lampId',
      if (capacity.isNotEmpty) 'Bat: $capacity',
      if (author.isNotEmpty) 'Autor: $author',
      if (comment.trim().isNotEmpty) 'Uwaga: ${comment.trim()}',
    ];
    final footerText = parts.join('  |  ');

    const bannerH = 64;
    final canvas = img.Image(width: decoded.width, height: decoded.height + bannerH);
    img.fill(canvas, color: img.ColorRgb8(18, 18, 18));
    img.compositeImage(canvas, decoded, dstX: 0, dstY: 0);

    img.drawString(
      canvas,
      footerText,
      font: img.arial24,
      x: 16,
      y: decoded.height + 20,
      color: img.ColorRgb8(255, 255, 255),
    );

    final appDir = await getApplicationDocumentsDirectory();
    final photosDir = Directory(p.join(appDir.path, 'zdjecia_audyt'));
    if (!await photosDir.exists()) {
      await photosDir.create(recursive: true);
    }

    final fileDate = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final timeTag = DateFormat('HHmmss').format(DateTime.now());
    final cleanId = lampId.replaceAll(RegExp(r'[^0-9A-Za-z-]'), '');
    final capSuffix = capacity.isNotEmpty ? '_$capacity' : '';
    final outName = '${fileDate}_${cleanId}${capSuffix}_$timeTag.jpg';
    final outFile = File(p.join(photosDir.path, outName));

    final jpgBytes = img.encodeJpg(canvas, quality: 90);
    await outFile.writeAsBytes(jpgBytes);
    return outFile;
  }
}
