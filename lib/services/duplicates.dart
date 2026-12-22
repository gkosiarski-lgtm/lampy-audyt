import 'dart:math';
import '../models/lamp_record.dart';
import 'google_sync_service.dart';
import 'id_utils.dart';

/// Czy pole z PDF jest już zastąpione pinezką z arkusza: jakiś wiersz ma
/// współrzędne w tym miejscu albo wszystkie wiersze tego numeru mają
/// współrzędne (oprawy przeniesione lub rozstrzygnięte).
bool isFieldReplaced(LampPin pin, Iterable<LampStatus> statuses) {
  final normTarget = IdUtils.normalizeRaw(pin.rawId);
  if (normTarget.isEmpty) return false;
  final rows = statuses
      .where((s) => !s.isOutOfBase && IdUtils.normalizeRaw(s.baseId) == normTarget)
      .toList();
  if (rows.isEmpty) return false;
  if (rows.every((s) => s.coordsRaw.trim().isNotEmpty)) return true;
  final prefix = IdUtils.extractPlanPrefix(pin.pdfName);
  return rows.any((s) => GoogleSyncService.parseAllPdfCoords(s.coordsRaw).any((pt) =>
      (pt.planPrefix.isEmpty || pt.planPrefix == prefix) &&
      sqrt(pow(pt.x - pin.centerX, 2) + pow(pt.y - pin.centerY, 2)) < 10.0));
}
