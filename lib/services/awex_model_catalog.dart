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

  /// Rozwija kod z planu (np. "H1+U", "H1", "q5") lub pełną nazwę do docelowej pełnej nazwy modelu
  static String resolveFullModelName(String rawOrCode) {
    final s = rawOrCode.trim();
    if (s.isEmpty) return '';

    // Jeśli już podano pełny opis z katalogu (lub bardzo bliski), zwróć go
    for (final full in allFullNames) {
      if (full.toLowerCase() == s.toLowerCase()) return full;
    }

    final normalizedCode = s.toUpperCase().replaceAll(' ', '');
    final baseCode = normalizedCode.endsWith('+U')
        ? normalizedCode.substring(0, normalizedCode.length - 2)
        : normalizedCode;

    final fullName = codeToFullName[baseCode];
    if (fullName != null) {
      if (normalizedCode.endsWith('+U')) {
        return '$fullName (+U)';
      }
      return fullName;
    }

    return s;
  }
}
