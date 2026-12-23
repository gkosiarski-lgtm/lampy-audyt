import 'dart:math';
import '../models/lamp_record.dart';
import 'google_sync_service.dart';
import 'id_utils.dart';

const double kDefaultPdfIndexingCollisionDistance = 15.0;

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

bool _isAutoPdfPin(LampPin pin) =>
    !pin.isManualPin && pin.pdfName.trim().isNotEmpty;

bool _isSamePlan(LampPin a, LampPin b) {
  if (a.pageIndex != b.pageIndex) return false;
  final prefixA = IdUtils.extractPlanPrefix(a.pdfName);
  final prefixB = IdUtils.extractPlanPrefix(b.pdfName);
  if (prefixA.isNotEmpty && prefixB.isNotEmpty) {
    return prefixA == prefixB;
  }
  return a.pdfName.trim().toLowerCase() == b.pdfName.trim().toLowerCase();
}

double pinDistance(LampPin a, LampPin b) =>
    sqrt(pow(a.centerX - b.centerX, 2) + pow(a.centerY - b.centerY, 2));

/// Punkt 2: dwa piny z indeksowania PDF o tym samym numerze (po normalizacji),
/// leżące blisko siebie na tym samym planie, nie są duplikatem wymagającym
/// okna wyboru („drugi rzut” vs „błąd na planie”).
bool isSamePdfIndexingCollision(
  LampPin a,
  LampPin b, {
  double maxDistance = kDefaultPdfIndexingCollisionDistance,
}) {
  if (identical(a, b)) return false;
  if (!_isAutoPdfPin(a) || !_isAutoPdfPin(b)) return false;

  final idA = IdUtils.normalizeRaw(a.rawId).toLowerCase();
  final idB = IdUtils.normalizeRaw(b.rawId).toLowerCase();
  if (idA.isEmpty || idA != idB) return false;

  if (!_isSamePlan(a, b)) return false;
  return pinDistance(a, b) <= maxDistance;
}

/// Zwraca true, jeśli okno wyboru duplikatu powinno zostać pominięte.
bool shouldSuppressDuplicateDialog(
  LampPin existing,
  LampPin candidate, {
  double maxDistance = kDefaultPdfIndexingCollisionDistance,
}) {
  return isSamePdfIndexingCollision(existing, candidate, maxDistance: maxDistance);
}