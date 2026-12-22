import 'dart:math';
import '../models/lamp_record.dart';
import 'google_sync_service.dart';
import 'id_utils.dart';

/// Czy pole z PDF jest już zastąpione pinezką z arkusza: jakiś wiersz ma
/// współrzędne w tym miejscu albo wszystkie wiersze tego numeru mają
/// współrzędne (oprawy przeniesione lub rozstrzygnięte).
Iterable<LampStatus>? _indexedFor;
Map<String, List<LampStatus>> _byNumber = {};

bool isFieldReplaced(LampPin pin, Iterable<LampStatus> statuses) {
  if (!identical(statuses, _indexedFor)) {
    _indexedFor = statuses;
    _byNumber = {};
    for (final s in statuses) {
      if (!s.isOutOfBase) _byNumber.putIfAbsent(IdUtils.normalizeRaw(s.baseId), () => []).add(s);
    }
  }
  final rows = _byNumber[IdUtils.normalizeRaw(pin.rawId)];
  if (rows == null) return false;
  if (rows.every((s) => s.coordsRaw.trim().isNotEmpty)) return true;
  final prefix = IdUtils.extractPlanPrefix(pin.pdfName);
  return rows.any((s) => GoogleSyncService.parseAllPdfCoords(s.coordsRaw).any((pt) =>
      (pt.planPrefix.isEmpty || pt.planPrefix == prefix) &&
      sqrt(pow(pt.x - pin.centerX, 2) + pow(pt.y - pin.centerY, 2)) < 10.0));
}
