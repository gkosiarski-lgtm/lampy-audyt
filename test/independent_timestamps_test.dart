import 'package:flutter_test/flutter_test.dart';

({String batDate, String modDate}) _computeUpdatedDates({
  required String existingBatDate,
  required String existingBatCap,
  required String existingBatTech,
  required bool hasBattery,
  required String newBatCap,
  required String newBatTech,
  required bool hasNewBatPhoto,
  required String existingModDate,
  required String existingModSpec,
  required bool hasModule,
  required String newModSpec,
  required bool hasNewModPhoto,
  required String phoneTimestamp,
}) {
  String outBatDate = existingBatDate;
  if (hasBattery) {
    final bool batteryModified = existingBatDate.isEmpty ||
        hasNewBatPhoto ||
        (newBatCap.isNotEmpty && newBatCap != existingBatCap) ||
        (newBatTech.isNotEmpty && newBatTech != existingBatTech);
    if (batteryModified) {
      outBatDate = phoneTimestamp;
    }
  }

  String outModDate = existingModDate;
  if (hasModule) {
    final bool moduleModified = existingModDate.isEmpty ||
        hasNewModPhoto ||
        (newModSpec.isNotEmpty && newModSpec != existingModSpec);
    if (moduleModified) {
      outModDate = phoneTimestamp;
    }
  }

  return (batDate: outBatDate, modDate: outModDate);
}

void main() {
  test('dodanie wymiany modułu do wcześniej wymienionej baterii nie nadpisuje daty baterii', () {
    final res = _computeUpdatedDates(
      existingBatDate: '2026-12-20 10:15',
      existingBatCap: '2000mAh',
      existingBatTech: 'LiFePO4',
      hasBattery: true,
      newBatCap: '2000mAh',
      newBatTech: 'LiFePO4',
      hasNewBatPhoto: false,
      existingModDate: '',
      existingModSpec: '',
      hasModule: true,
      newModSpec: 'MOD-AWEX',
      hasNewModPhoto: false,
      phoneTimestamp: '2026-12-26 01:05',
    );

    expect(res.batDate, equals('2026-12-20 10:15'));
    expect(res.modDate, equals('2026-12-26 01:05'));
  });

  test('dodanie wymiany baterii do wcześniej wymienionego modułu nie nadpisuje daty modułu', () {
    final res = _computeUpdatedDates(
      existingBatDate: '',
      existingBatCap: '',
      existingBatTech: '',
      hasBattery: true,
      newBatCap: '4000mAh',
      newBatTech: 'NiMH',
      hasNewBatPhoto: false,
      existingModDate: '2026-12-18 14:30',
      existingModSpec: 'MOD-2W',
      hasModule: true,
      newModSpec: 'MOD-2W',
      hasNewModPhoto: false,
      phoneTimestamp: '2026-12-26 01:10',
    );

    expect(res.batDate, equals('2026-12-26 01:10'));
    expect(res.modDate, equals('2026-12-18 14:30'));
  });

  test('zapis nowej baterii i nowego modułu bez zdjęcia zapisuje bieżący czas z telefonu dla obu', () {
    final res = _computeUpdatedDates(
      existingBatDate: '',
      existingBatCap: '',
      existingBatTech: '',
      hasBattery: true,
      newBatCap: '2500mAh',
      newBatTech: 'LiFePO4',
      hasNewBatPhoto: false,
      existingModDate: '',
      existingModSpec: '',
      hasModule: true,
      newModSpec: 'MOD-1W',
      hasNewModPhoto: false,
      phoneTimestamp: '2026-12-26 01:15',
    );

    expect(res.batDate, equals('2026-12-26 01:15'));
    expect(res.modDate, equals('2026-12-26 01:15'));
  });

  test('ponowne zdjęcie lub zmiana pojemności baterii aktualizuje datę baterii z telefonu', () {
    final res = _computeUpdatedDates(
      existingBatDate: '2026-12-20 10:15',
      existingBatCap: '2000mAh',
      existingBatTech: 'LiFePO4',
      hasBattery: true,
      newBatCap: '4000mAh',
      newBatTech: 'LiFePO4',
      hasNewBatPhoto: false,
      existingModDate: '2026-12-22 11:00',
      existingModSpec: 'MOD-1W',
      hasModule: true,
      newModSpec: 'MOD-1W',
      hasNewModPhoto: false,
      phoneTimestamp: '2026-12-26 01:20',
    );

    expect(res.batDate, equals('2026-12-26 01:20'));
    expect(res.modDate, equals('2026-12-22 11:00'));
  });
}