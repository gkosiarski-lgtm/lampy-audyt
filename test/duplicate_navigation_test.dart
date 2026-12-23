import 'package:flutter_test/flutter_test.dart';
import 'package:lampy_audyt/models/lamp_record.dart';

LampPin _selectExactPin(LampPin target, List<LampPin> candidates) {
  if (target.id != null) {
    for (final p in candidates) {
      if (p.id == target.id) return p;
    }
  }
  LampPin? best;
  double bestDistSq = double.infinity;
  for (final p in candidates) {
    if (p.pageIndex != target.pageIndex) continue;
    if (target.idl.isNotEmpty && p.idl.isNotEmpty && p.idl != target.idl) continue;
    final dx = p.centerX - target.centerX;
    final dy = p.centerY - target.centerY;
    final d2 = dx * dx + dy * dy;
    if (d2 < bestDistSq) {
      bestDistSq = d2;
      best = p;
    }
  }
  return best ?? target;
}

void main() {
  test('wybiera dokładnie ten pin z dwóch rzutów, który odpowiada koordynatom i IDL', () {
    final shot1 = LampPin(
      id: 10,
      pdfName: 'E-01.pdf',
      pageIndex: 0,
      rawId: 'E-01/04',
      currentId: 'E-01/04',
      idl: 'IDL-1',
      x0: 90,
      y0: 90,
      x1: 110,
      y1: 110,
      pageWidth: 1000.0,
      pageHeight: 1000.0,
      isManualPin: true,
    );
    final shot2 = LampPin(
      id: 11,
      pdfName: 'E-01.pdf',
      pageIndex: 0,
      rawId: 'E-01/04',
      currentId: 'E-01/04',
      idl: 'IDL-1',
      x0: 490,
      y0: 690,
      x1: 510,
      y1: 710,
      pageWidth: 1000.0,
      pageHeight: 1000.0,
      isManualPin: true,
    );

    final openedCopy = LampPin(
      id: 11,
      pdfName: 'E-01.pdf',
      pageIndex: 0,
      rawId: 'E-01/04',
      currentId: 'E-01/04',
      idl: 'IDL-1',
      x0: 490,
      y0: 690,
      x1: 510,
      y1: 710,
      pageWidth: 1000.0,
      pageHeight: 1000.0,
      isManualPin: true,
    );

    final selected = _selectExactPin(openedCopy, [shot1, shot2]);
    expect(selected.id, equals(shot2.id));
    expect(selected.centerX, closeTo(500, 0.001));
    expect(selected.centerY, closeTo(700, 0.001));
  });
}