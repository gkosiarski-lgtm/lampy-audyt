import 'package:flutter_test/flutter_test.dart';
import 'package:lampy_audyt/services/id_utils.dart';
import 'package:lampy_audyt/services/red_ocr_calibrator_service.dart';
void main() {
test('matchOcrTextToLampId poprawia pomylki OCR (O->0, I->1) na podstawie bazy', () {
final known = ['00-15-1808-0247', '00-15-1EC2-0011'];
final normToCanonical = {
for (final k in known) IdUtils.normalizeRaw(k): k,
};
final maskRegex = IdUtils.buildMaskRegExp(IdUtils.defaultLampMask);
expect(
RedOcrCalibratorService.matchOcrTextToLampId(
'OO-15-18O8-O247',
normToCanonical: normToCanonical,
maskRegex: maskRegex,
lampMask: IdUtils.defaultLampMask,
),
equals('00-15-1808-0247'),
);
expect(
RedOcrCalibratorService.matchOcrTextToLampId(
'00-15-1EC2-00II',
normToCanonical: normToCanonical,
maskRegex: maskRegex,
lampMask: IdUtils.defaultLampMask,
),
equals('00-15-1EC2-0011'),
);
});
}
