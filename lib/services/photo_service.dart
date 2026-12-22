import 'dart:io';
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class StampedPhotoResult {
  final File file;
  final String takenAt; // YYYY-MM-DD HH:mm

  StampedPhotoResult({
    required this.file,
    required this.takenAt,
  });
}

class PhotoService {
  static String _asciiSafe(String input) {
    const plMap = {
      'ą': 'a', 'ć': 'c', 'ę': 'e', 'ł': 'l', 'ń': 'n', 'ó': 'o', 'ś': 's', 'ź': 'z', 'ż': 'z',
      'Ą': 'A', 'Ć': 'C', 'Ę': 'E', 'Ł': 'L', 'Ń': 'N', 'Ó': 'O', 'Ś': 'S', 'Ź': 'Z', 'Ż': 'Z',
    };
    final sb = StringBuffer();
    for (int i = 0; i < input.length; i++) {
      final ch = input[i];
      sb.write(plMap[ch] ?? ch);
    }
    return sb.toString();
  }

  static String formatPhotoCaptionLine({
    required String lampId,
    String capacity = '',
    String batteryTech = '',
    String moduleSpec = '',
    String timestamp = '',
    bool isDeleted = false,
    bool isModule = false,
  }) {
    final cleanId = lampId.trim();
    final batParts = <String>[
      if (capacity.trim().isNotEmpty) capacity.trim(),
      if (batteryTech.trim().isNotEmpty) batteryTech.trim(),
    ];
    final batVal = batParts.join(' ');
    final modVal = moduleSpec.trim();
    final tsVal = timestamp.trim();

    if (isModule) {
      return [
        if (cleanId.isNotEmpty) 'Oprawa: $cleanId',
        if (modVal.isNotEmpty) 'Mod: $modVal',
        if (tsVal.isNotEmpty) 'Czas $tsVal',
      ].join(' | ');
    }

    return [
      if (cleanId.isNotEmpty) 'Oprawa: $cleanId',
      if (isDeleted) 'STATUS: USUNIETA',
      if (!isDeleted && batVal.isNotEmpty) 'Bat: $batVal',
      if (!isDeleted && modVal.isNotEmpty) 'Mod: $modVal',
      if (tsVal.isNotEmpty) 'Czas $tsVal',
    ].join(' | ');
  }

  static Future<File> createPhotoFileWithCaptionBar({
    required String sourcePath,
    required String captionLine,
  }) async {
    final cleanPath = sourcePath.trim();
    final cleanCaption = _asciiSafe(captionLine.trim());
    if (cleanPath.isEmpty || cleanCaption.isEmpty || !File(cleanPath).existsSync()) {
      return File(cleanPath);
    }

    try {
      final rawBytes = await File(cleanPath).readAsBytes();
      img.Image? decoded = img.decodeImage(rawBytes);
      if (decoded == null) return File(cleanPath);

      decoded = img.bakeOrientation(decoded);

      final barHeight = 56;
      final font = decoded.width >= 1000 ? img.arial24 : img.arial14;
      final textY = decoded.height + ((barHeight - (decoded.width >= 1000 ? 24 : 14)) ~/ 2);

      final canvas = img.Image(width: decoded.width, height: decoded.height + barHeight);
      img.fill(canvas, color: img.ColorRgb8(18, 18, 18));
      img.compositeImage(canvas, decoded, dstX: 0, dstY: 0);

      img.drawString(
        canvas,
        cleanCaption,
        font: font,
        x: 14,
        y: textY < decoded.height + 4 ? decoded.height + 4 : textY,
        color: img.ColorRgb8(255, 255, 255),
      );

      final tempDir = await getTemporaryDirectory();
      final outDir = Directory(p.join(tempDir.path, 'stamped_upload_photos'));
      if (!await outDir.exists()) {
        await outDir.create(recursive: true);
      }
      final baseName = p.basenameWithoutExtension(cleanPath);
      final outFile = File(p.join(outDir.path, '${baseName}_stamped.jpg'));
      await outFile.writeAsBytes(img.encodeJpg(canvas, quality: 90), flush: true);
      return outFile;
    } catch (_) {
      return File(cleanPath);
    }
  }

  /// Przetwarza wykonane zdjęcie i dokleja u dołu czarną stopkę:
  /// Linia 1: Numer lampy/modułu | Autor | Data i godzina | Parametry (Bateria/Moduł/Usunięta)
  /// Linia 2 (opcjonalnie): Uwagi
  static Future<StampedPhotoResult> savePhotoWithBanner({
    required String sourcePath,
    required String lampId,
    required String author,
    String capacity = '',
    String batteryTech = '',
    String moduleSpec = '',
    bool isDeleted = false,
    String comment = '',
  }) async {
    final now = DateTime.now();
    final dateStr = DateFormat('yyyy-MM-dd HH:mm').format(now);

    final bytes = await File(sourcePath).readAsBytes();
    img.Image? decoded = img.decodeImage(bytes);
    if (decoded == null) {
      return StampedPhotoResult(file: File(sourcePath), takenAt: dateStr);
    }
    decoded = img.bakeOrientation(decoded);

    if (decoded.width > 1600 || decoded.height > 1600) {
      decoded = decoded.width >= decoded.height
          ? img.copyResize(decoded, width: 1600)
          : img.copyResize(decoded, height: 1600);
    }

    final line1Parts = <String>[
      'ID: $lampId',
      if (author.trim().isNotEmpty) 'Autor: ${_asciiSafe(author.trim())}',
      dateStr,
      if (isDeleted) 'STATUS: LAMPA USUNIETA',
      if (!isDeleted && capacity.isNotEmpty)
        'Bat: $capacity${batteryTech.isNotEmpty ? " ($batteryTech)" : ""}',
      if (!isDeleted && moduleSpec.isNotEmpty) 'Mod: ${_asciiSafe(moduleSpec)}',
    ];
    final line1 = line1Parts.join('  |  ');

    final cleanComment = _asciiSafe(comment.trim());
    final hasLine2 = cleanComment.isNotEmpty;
    final bannerH = hasLine2 ? 96 : 64;

    final canvas = img.Image(width: decoded.width, height: decoded.height + bannerH);
    img.fill(canvas, color: img.ColorRgb8(18, 18, 18));
    img.compositeImage(canvas, decoded, dstX: 0, dstY: 0);

    img.drawString(
      canvas,
      line1,
      font: img.arial24,
      x: 16,
      y: decoded.height + 18,
      color: img.ColorRgb8(255, 255, 255),
    );

    if (hasLine2) {
      img.drawString(
        canvas,
        'Uwagi: $cleanComment',
        font: img.arial24,
        x: 16,
        y: decoded.height + 54,
        color: img.ColorRgb8(255, 224, 130),
      );
    }

    final appDir = await getApplicationDocumentsDirectory();
    final photosDir = Directory(p.join(appDir.path, 'zdjecia_audyt'));
    if (!await photosDir.exists()) {
      await photosDir.create(recursive: true);
    }

    final fileDate = DateFormat('yyyy-MM-dd').format(now);
    final timeTag = DateFormat('HHmmss').format(now);
    final cleanId = lampId.replaceAll(RegExp(r'[^0-9A-Za-z-]'), '');
    final tagSuffix = isDeleted ? '_USUNIETA' : (capacity.isNotEmpty ? '_$capacity' : '');
    final outName = '${fileDate}_${cleanId}${tagSuffix}_$timeTag.jpg';
    final outFile = File(p.join(photosDir.path, outName));

    final jpgBytes = img.encodeJpg(canvas, quality: 90);
    await outFile.writeAsBytes(jpgBytes);
    return StampedPhotoResult(file: outFile, takenAt: dateStr);
  }
}
