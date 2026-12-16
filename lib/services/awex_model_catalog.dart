class AwexModelCatalog {
  AwexModelCatalog._();

  static const Map<String, String> codeToFullName = {
    'Q1': 'Oprawa typu AXPO 6W/SE IP65 min. 590lm t=2h nr kat. AXPO/6W/B/2/SE/RU/WH firmy Awex',
    'Q1+HTR20': 'Oprawa typu AXPO 6W/SE IP65 min. 590lm t=2h + termostat HTR i grzałka nr kat. AXPO/6W/B/2/SE/RU/WH firmy Awex',
    'Q2': 'Oprawa typu AXPC 6W/SE IP65 min. 590lm t=2h nr kat. AXPC/6W/B/2/SE/RU/WH firmy Awex',
    'Q5': 'Oprawa typu AXNO 6W/SE IP65 min. 590lm t=2h nr kat. AXNO/6W/B/2/SE/RU/WH firmy Awex',
    'Q5-AT': 'Oprawa typu AXNO 6W/SE/AT IP65 min. 590lm t=2h nr kat. AXNO/6W/B/2/SE/RU/WH firmy Awex',
    'Q6': 'Oprawa typu AXNC 6W/SE IP65 min. 590lm t=2h nr kat. AXNC/6W/B/2/SE/RU/WH firmy Awex',
    'R1': 'Oprawa typu AXNA 6W/SE IP65 min. 590lm t=2h nr kat. AXNA/6W/B/2/SE/RU/WH firmy Awex',
    'H1': 'Oprawa typu Helios LED 3,2W/SE IP65 min. 250lm t=2h nr kat. HWM/3,2W/B/2/SE/RU/TR firmy Awex',
    'H3': 'Oprawa typu Helios LED HWD 3x1W/SE IP65 t=2h z soczewkami do wysokości 12m nr kat. HWD/3x1W/B/2/SE/RU/TR firmy Awex',
    'P2': 'Oprawa typu Tiger LED 3,2W/SE IP65 min. 250lm t=2h nr kat. TL/3,2W/B/2/SE/RU/TR firmy Awex',
    'P4': 'Oprawa typu Outdoor LED 3W/SE IP65 min. 250lm t=2h + termostat HTR i grzałka nr kat. ODB/3x1W/B/2/SE/RU/WH firmy Awex',
    'P4-AT': 'Oprawa typu Outdoor LED 3W/SE/AT IP65 min. 250lm t=2h + termostat HTR i grzałka nr kat. ODB/3x1W/B/2/SE/RU/WH firmy Awex',
    'Y2': 'Oprawa typu Infinity AS 3,2W/SE IP44 t=2h + piktogram nr kat. IFAS/1,2W/B/2/SA/RU/GR firmy Awex',
    'Y3': 'Oprawa typu Helios LED 1,2W/SE IP65 t=2h + piktogram nr kat. HL/1,2W/B/2/SA/RU/OP firmy Awex',
    'Y3-AT': 'Oprawa typu Helios LED 1,2W/SE/AT IP65 t=2h + piktogram nr kat. HL/1,2W/B/2/SA/RU/OP firmy Awex',
    'Y4': 'Oprawa typu Helios DS LED 1,2W/SE IP65 t=2h + piktogram nr kat. HDL/1,2W/B/2/SA/RU/OP firmy Awex',
  };

  /// Domyślne pojemności baterii dla kodów (fallback gdy brak danych w arkuszu)
  static const Map<String, String> defaultBatteryCapacityByCode = {
    'Q1': '4000mAh',
    'Q1+HTR20': '4000mAh',
    'Q2': '4000mAh',
    'Q5': '4000mAh',
    'Q5-AT': '4000mAh',
    'Q6': '4000mAh',
    'R1': '4000mAh',
    'H1': '2500mAh',
    'H3': '2500mAh',
    'P2': '2500mAh',
    'P4': '2500mAh',
    'P4-AT': '2500mAh',
    'Y2': '1500mAh',
    'Y3': '1500mAh',
    'Y3-AT': '1500mAh',
    'Y4': '1500mAh',
  };

  /// Lista opcji do dropdowna w formacie: "<SYMBOL>_<PEŁNA NAZWA>"
  static final List<String> allPrefixedModelOptions = codeToFullName.entries
      .map((e) => '${e.key}_${e.value}')
      .toList(growable: false);

  static final List<String> allFullNames = codeToFullName.values.toList(growable: false);

  static final RegExp _tokenRegex = RegExp(
    r'(?:^|[^A-Za-z0-9])(Q1\+HTR20|Q5-AT|P4-AT|Y3-AT|Q1|Q2|Q5|Q6|R1|H1|H3|P2|P4|Y2|Y3|Y4)(?:\s*\+\s*U)?(?:[^A-Za-z0-9]|$)',
    caseSensitive: false,
  );

  /// Normalizuje pojemność baterii do mAh (obsługuje też "8000p" -> "8000mAh" oraz Ah -> mAh)
  static String normalizeBatteryToMah(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return '';
    final ahMatch = RegExp(r'^(\d+(?:[.,]\d+)?)\s*ah$', caseSensitive: false).firstMatch(s);
    if (ahMatch != null) {
      final v = double.tryParse(ahMatch.group(1)!.replaceAll(',', '.'));
      if (v != null && v > 0) return '${(v * 1000).round()}mAh';
    }
    final numMatch = RegExp(r'^(\d{3,5})\s*(?:mah|p)?$', caseSensitive: false).firstMatch(s);
    if (numMatch != null) {
      return '${numMatch.group(1)}mAh';
    }
    return s;
  }

  /// Wyciąga z tekstu z PDF/planu kod z dopiskiem +U jeśli występuje (np. "H1+U", "Y4+U", "Q5")
  static String? extractPlanModelCode(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final m = _tokenRegex.firstMatch(trimmed);
    if (m == null) return null;
    final baseCode = m.group(1)!.toUpperCase();
    final hasPlusU = RegExp(
      r'(?:^|[^A-Za-z0-9])' + RegExp.escape(m.group(1)!) + r'\s*\+\s*U(?:[^A-Za-z0-9]|$)',
      caseSensitive: false,
    ).hasMatch(trimmed);
    return hasPlusU ? '$baseCode+U' : baseCode;
  }

  static String baseCodeFromPlanCode(String planCode) {
    final norm = planCode.trim().toUpperCase().replaceAll(' ', '');
    return norm.endsWith('+U') ? norm.substring(0, norm.length - 2) : norm;
  }

  static String defaultBatteryForCode(String planCode) {
    final base = baseCodeFromPlanCode(planCode);
    return defaultBatteryCapacityByCode[base] ?? '2500mAh';
  }

  /// Sparsowany zapis z kolumny Model Oprawy, np.:
  /// - Nowy format szacunkowy: "8000mAh_Q5_?_Oprawa typu AXNO..."
  /// - Nowy format potwierdzony: "8000mAh_Q5_Oprawa typu AXNO..."
  /// - Stary format szacunkowy: "Q5_?_8000mAh_Oprawa typu AXNO..."
  /// - Stary format potwierdzony: "Q5_8000mAh_Oprawa typu AXNO..." lub "Q5_Oprawa typu AXNO..."
  static ParsedModelEntry parseModelEntry(String raw) {
    final s = raw.trim();
    if (s.isEmpty) {
      return const ParsedModelEntry(
        code: '',
        isUnverified: false,
        batteryCapacity: '',
        fullName: '',
      );
    }

    // 1. Nowy wzorzec z pojemnością na początku i '?':
    //    <BATERIA>_<SYMBOL>_?_<PEŁNA NAZWA>
    final newUnverifiedMatch = RegExp(
      r'^(\d{3,5}\s*(?:mAh|p)?)_([A-Za-z0-9+\-]+)_\?_(.+)$',
      caseSensitive: false,
    ).firstMatch(s);
    if (newUnverifiedMatch != null) {
      final bat = normalizeBatteryToMah(newUnverifiedMatch.group(1)!);
      final code = newUnverifiedMatch.group(2)!.toUpperCase();
      final rest = newUnverifiedMatch.group(3)!.trim();
      return ParsedModelEntry(
        code: code,
        isUnverified: true,
        batteryCapacity: bat,
        fullName: _resolvePureFullName(code, rest),
      );
    }

    // 2. Nowy wzorzec potwierdzony z pojemnością na początku:
    //    <BATERIA>_<SYMBOL>_<PEŁNA NAZWA>
    final newVerifiedWithBatMatch = RegExp(
      r'^(\d{3,5}\s*(?:mAh|p)?)_([A-Za-z0-9+\-]+)_(.+)$',
      caseSensitive: false,
    ).firstMatch(s);
    if (newVerifiedWithBatMatch != null) {
      final bat = normalizeBatteryToMah(newVerifiedWithBatMatch.group(1)!);
      final code = newVerifiedWithBatMatch.group(2)!.toUpperCase();
      final rest = newVerifiedWithBatMatch.group(3)!.trim();
      return ParsedModelEntry(
        code: code,
        isUnverified: false,
        batteryCapacity: bat,
        fullName: _resolvePureFullName(code, rest),
      );
    }

    // 3. Wstecznie kompatybilny wzorzec: <SYMBOL>_?_[<BATERIA>_]<PEŁNA NAZWA>
    final legacyUnverifiedMatch = RegExp(
      r'^([A-Za-z0-9+\-]+)_\?_(?:(\d{3,5}\s*(?:mAh|p)?)_)?(.+)$',
      caseSensitive: false,
    ).firstMatch(s);
    if (legacyUnverifiedMatch != null) {
      final code = legacyUnverifiedMatch.group(1)!.toUpperCase();
      final bat = normalizeBatteryToMah(legacyUnverifiedMatch.group(2) ?? '');
      final rest = legacyUnverifiedMatch.group(3)!.trim();
      return ParsedModelEntry(
        code: code,
        isUnverified: true,
        batteryCapacity: bat,
        fullName: _resolvePureFullName(code, rest),
      );
    }

    // 4. Wstecznie kompatybilny wzorzec: <SYMBOL>_<BATERIA>_<PEŁNA NAZWA>
    final legacyVerifiedWithBatMatch = RegExp(
      r'^([A-Za-z0-9+\-]+)_(\d{3,5}\s*(?:mAh|p)?)_(.+)$',
      caseSensitive: false,
    ).firstMatch(s);
    if (legacyVerifiedWithBatMatch != null) {
      final code = legacyVerifiedWithBatMatch.group(1)!.toUpperCase();
      final bat = normalizeBatteryToMah(legacyVerifiedWithBatMatch.group(2)!);
      final rest = legacyVerifiedWithBatMatch.group(3)!.trim();
      return ParsedModelEntry(
        code: code,
        isUnverified: false,
        batteryCapacity: bat,
        fullName: _resolvePureFullName(code, rest),
      );
    }

    // 5. Wzorzec: <SYMBOL>_<PEŁNA NAZWA> (bez baterii i bez ?)
    final prefixedMatch = RegExp(r'^([A-Za-z0-9+\-]+)_(.+)$').firstMatch(s);
    if (prefixedMatch != null) {
      final candidateCode = prefixedMatch.group(1)!.toUpperCase();
      final base = baseCodeFromPlanCode(candidateCode);
      if (codeToFullName.containsKey(base)) {
        final rest = prefixedMatch.group(2)!.trim();
        return ParsedModelEntry(
          code: candidateCode,
          isUnverified: false,
          batteryCapacity: '',
          fullName: _resolvePureFullName(candidateCode, rest),
        );
      }
    }

    // 6. Sam kod z planu (np. "H1+U", "Q5")
    final codeOnly = extractPlanModelCode(s);
    if (codeOnly != null && s.length <= 14) {
      return ParsedModelEntry(
        code: codeOnly,
        isUnverified: true,
        batteryCapacity: '',
        fullName: _resolvePureFullName(codeOnly, ''),
      );
    }

    // 7. Sama pełna nazwa z katalogu
    for (final entry in codeToFullName.entries) {
      if (entry.value.toLowerCase() == s.toLowerCase()) {
        return ParsedModelEntry(
          code: entry.key,
          isUnverified: false,
          batteryCapacity: '',
          fullName: entry.value,
        );
      }
    }

    return ParsedModelEntry(
      code: codeOnly ?? '',
      isUnverified: s.contains('_?_'),
      batteryCapacity: '',
      fullName: s,
    );
  }

  static String _resolvePureFullName(String planCode, String fallbackName) {
    final norm = planCode.trim().toUpperCase().replaceAll(' ', '');
    final base = baseCodeFromPlanCode(norm);
    final catalogName = codeToFullName[base];
    if (catalogName != null) {
      if (norm.endsWith('+U')) {
        return '$catalogName (+U)';
      }
      return catalogName;
    }
    return fallbackName.trim();
  }

  /// Format do dropdowna / pola roboczego w UI: "<SYMBOL>_<PEŁNA NAZWA>"
  static String toPrefixedDisplay(String raw) {
    final parsed = parseModelEntry(raw);
    if (parsed.fullName.isEmpty) return raw.trim();
    if (parsed.code.isNotEmpty) {
      return '${parsed.code}_${parsed.fullName}';
    }
    return parsed.fullName;
  }

  /// Format wpisu szacunkowego (niepotwierdzonego):
  /// "<BATERIA>_<SYMBOL>_?_<PEŁNA NAZWA>"
  /// np. "8000mAh_Q5_?_Oprawa typu AXNO 6W/SE IP65 min. 590lm t=2h nr kat. AXNO/6W/B/2/SE/RU/WH firmy Awex"
  static String formatEstimatedSheetValue({
    required String planCode,
    required String estimatedBattery,
  }) {
    final normCode = planCode.trim().toUpperCase().replaceAll(' ', '');
    final fullName = _resolvePureFullName(normCode, '');
    final normBat = normalizeBatteryToMah(estimatedBattery);
    final bat = normBat.isNotEmpty ? normBat : defaultBatteryForCode(normCode);
    if (normCode.isEmpty) return fullName;
    return '${bat}_${normCode}_?_$fullName';
  }

  /// Format wpisu po potwierdzeniu przez operatora:
  /// "<BATERIA>_<SYMBOL>_<PEŁNA NAZWA>" (lub "<SYMBOL>_<PEŁNA NAZWA>" jeśli brak baterii)
  static String formatConfirmedSheetValue({
    required String rawModelInput,
    String? batteryCapacity,
  }) {
    final parsed = parseModelEntry(rawModelInput);
    final code = parsed.code;
    final fullName = parsed.fullName.isNotEmpty ? parsed.fullName : rawModelInput.trim();
    if (fullName.isEmpty) return '';

    final normInputBat = normalizeBatteryToMah((batteryCapacity ?? '').trim());
    final bat = normInputBat.isNotEmpty ? normInputBat : parsed.batteryCapacity;

    if (code.isNotEmpty && bat.isNotEmpty) {
      return '${bat}_${code}_$fullName';
    }
    if (code.isNotEmpty) {
      return '${code}_$fullName';
    }
    return fullName;
  }

  /// Kompatybilność wsteczna: zwraca format "<SYMBOL>_<PEŁNA NAZWA>"
  static String resolveFullModelName(String rawOrCode) {
    return toPrefixedDisplay(rawOrCode);
  }
}

class ParsedModelEntry {
  final String code;
  final bool isUnverified;
  final String batteryCapacity;
  final String fullName;

  const ParsedModelEntry({
    required this.code,
    required this.isUnverified,
    required this.batteryCapacity,
    required this.fullName,
  });
}
