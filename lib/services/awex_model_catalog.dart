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

  /// Wyciąga z tekstu z PDF/planu kod z dopiskiem +U jeśli występuje (np. "H1+U", "Y4+U", "Q6")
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

  /// Sparsowany zapis z kolumny Model Oprawy (np. "Q6_?_4000mAh_Oprawa typu..." lub "Q6_4000mAh_Oprawa typu..." lub "Q6_Oprawa typu...")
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

    // Wzorzec: <SYMBOL>_?_[<BATERIA>_]<PEŁNA NAZWA>
    final unverifiedMatch = RegExp(
      r'^([A-Za-z0-9+\-]+)_\?_(?:(\d{3,5}\s*mAh)_)?(.+)$',
      caseSensitive: false,
    ).firstMatch(s);
    if (unverifiedMatch != null) {
      final code = unverifiedMatch.group(1)!.toUpperCase();
      final bat = (unverifiedMatch.group(2) ?? '').trim();
      final rest = unverifiedMatch.group(3)!.trim();
      return ParsedModelEntry(
        code: code,
        isUnverified: true,
        batteryCapacity: bat,
        fullName: _resolvePureFullName(code, rest),
      );
    }

    // Wzorzec zweryfikowany z baterią: <SYMBOL>_<BATERIA>_<PEŁNA NAZWA>
    final verifiedWithBatMatch = RegExp(
      r'^([A-Za-z0-9+\-]+)_(\d{3,5}\s*mAh)_(.+)$',
      caseSensitive: false,
    ).firstMatch(s);
    if (verifiedWithBatMatch != null) {
      final code = verifiedWithBatMatch.group(1)!.toUpperCase();
      final bat = verifiedWithBatMatch.group(2)!.trim();
      final rest = verifiedWithBatMatch.group(3)!.trim();
      return ParsedModelEntry(
        code: code,
        isUnverified: false,
        batteryCapacity: bat,
        fullName: _resolvePureFullName(code, rest),
      );
    }

    // Wzorzec: <SYMBOL>_<PEŁNA NAZWA> (bez baterii i bez ?)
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

    // Sam kod z planu (np. "H1+U", "Q6")
    final codeOnly = extractPlanModelCode(s);
    if (codeOnly != null && s.length <= 14) {
      return ParsedModelEntry(
        code: codeOnly,
        isUnverified: true,
        batteryCapacity: '',
        fullName: _resolvePureFullName(codeOnly, ''),
      );
    }

    // Sama pełna nazwa z katalogu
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

  /// Format wpisu szacunkowego (niepotwierdzonego): "<SYMBOL>_?_<BATERIA>_<PEŁNA NAZWA>"
  static String formatEstimatedSheetValue({
    required String planCode,
    required String estimatedBattery,
  }) {
    final normCode = planCode.trim().toUpperCase().replaceAll(' ', '');
    final fullName = _resolvePureFullName(normCode, '');
    final bat = estimatedBattery.trim().isNotEmpty
        ? estimatedBattery.trim()
        : defaultBatteryForCode(normCode);
    if (normCode.isEmpty) return fullName;
    return '${normCode}_?_${bat}_$fullName';
  }

  /// Format wpisu po potwierdzeniu przez operatora: "<SYMBOL>_<BATERIA>_<PEŁNA NAZWA>" (lub "<SYMBOL>_<PEŁNA NAZWA>" jeśli brak baterii)
  static String formatConfirmedSheetValue({
    required String rawModelInput,
    String? batteryCapacity,
  }) {
    final parsed = parseModelEntry(rawModelInput);
    final code = parsed.code;
    final fullName = parsed.fullName.isNotEmpty ? parsed.fullName : rawModelInput.trim();
    if (fullName.isEmpty) return '';

    final bat = (batteryCapacity ?? '').trim().isNotEmpty
        ? batteryCapacity!.trim()
        : parsed.batteryCapacity;

    if (code.isNotEmpty && bat.isNotEmpty) {
      return '${code}_${bat}_$fullName';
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
