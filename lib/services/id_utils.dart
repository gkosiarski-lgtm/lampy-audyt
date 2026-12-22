class IdUtils {
  static const String defaultLampMask = 'xx-xx-xxxx-xxxx';

  /// Czyści i normalizuje numer do postaci wielkich liter bez zbędnych znaków
  static final Map<String, String> _normCache = {};
  static String normalizeRaw(String? input) {
    if (_normCache.length > 20000) _normCache.clear();
    return _normCache.putIfAbsent(input ?? '', () => _normalizeRawUncached(input ?? ''));
  }

  static String _normalizeRawUncached(String? input) {
    if (input == null) return '';
    return input.toUpperCase().replaceAll('O', '0').replaceAll(RegExp(r'[^0-9A-Z]'), '');
  }

  /// Formatuje numer zgodnie z maską (domyślnie xx-xx-xxxx-xxxx)
  static String formatWithMask(String rawInput, {String mask = defaultLampMask}) {
    final clean = normalizeRaw(rawInput);
    final activeMask = mask.trim().isEmpty ? defaultLampMask : mask.trim();
    if (clean.isEmpty) return rawInput.trim().toUpperCase();

    final maskChars = activeMask.split('');
    final placeholderCount = maskChars.where((c) => c.toLowerCase() == 'x').length;
    if (placeholderCount == 0 || clean.length != placeholderCount) {
      return rawInput.trim().toUpperCase();
    }

    int cursor = 0;
    final buf = StringBuffer();
    for (final ch in maskChars) {
      if (ch.toLowerCase() == 'x') {
        buf.write(clean[cursor++]);
      } else {
        buf.write(ch);
      }
    }
    return buf.toString();
  }

  /// Formatuje 12 znaków HEX lub dopasowuje do maski
  static String formatMacId(String raw12, {String mask = defaultLampMask}) {
    final clean = normalizeRaw(raw12);
    if (clean.length == 12) {
      return '${clean.substring(0, 2)}-${clean.substring(2, 4)}-${clean.substring(4, 8)}-${clean.substring(8, 12)}';
    }
    return formatWithMask(raw12, mask: mask);
  }

  /// Buduje RegExp na podstawie maski (np. xx-xx-xxxx-xxxx) lub używa bezpośrednio jeśli podano regex
  static RegExp buildMaskRegExp(String? maskInput) {
    final raw = (maskInput ?? '').trim();
    if (raw.isEmpty) {
      return RegExp(r'[0-9A-Z]{2}[-.\s]?[0-9A-Z]{2}[-.\s]?[0-9A-Z]{4}[-.\s]?[0-9A-Z]{4}', caseSensitive: false);
    }

    final looksLikeRegex = raw.contains(r'\') ||
        raw.contains('[') ||
        raw.contains('(') ||
        raw.contains('+') ||
        raw.contains('*') ||
        raw.contains('?');
    if (looksLikeRegex) {
      try {
        return RegExp(raw, caseSensitive: false);
      } catch (_) {}
    }

    final buf = StringBuffer();
    for (int i = 0; i < raw.length; i++) {
      final ch = raw[i];
      if (ch == 'x' || ch == 'X') {
        buf.write('[0-9A-Z]');
      } else if (ch == '-') {
        buf.write(r'[-\s]?');
      } else if (ch == ' ') {
        buf.write(r'\s*');
      } else {
        buf.write(RegExp.escape(ch));
      }
    }
    return RegExp(buf.toString(), caseSensitive: false);
  }

  /// Wyciąga pierwszy numer pasujący do maski lub znany numer z listy priorytetowej
  static String? extractLampIdFromText(
    String rawText, {
    String mask = defaultLampMask,
    Iterable<String> knownIds = const [],
  }) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) return null;

    final upper = trimmed
        .toUpperCase()
        .replaceAll('O', '0')
        .replaceAll('Q', '0')
        .replaceAll('I', '1')
        .replaceAll('L', '1');

    final normUpper = normalizeRaw(upper);
    for (final k in knownIds) {
      final normKnown = normalizeRaw(k);
      if (normKnown.length >= 4 && normUpper.contains(normKnown)) {
        return k.trim().toUpperCase();
      }
    }

    final regex = buildMaskRegExp(mask);
    final match = regex.firstMatch(upper);
    if (match != null) {
      return formatWithMask(match.group(0)!, mask: mask);
    }

    final segMatch = RegExp(r'(?:00[-.\s]?)?15[-.\s]?([0-9A-F]{4})[-.\s]?([0-9A-F]{4})').firstMatch(upper);
    if (segMatch != null) {
      return '00-15-${segMatch.group(1)}-${segMatch.group(2)}';
    }

    final cleanHex = normalizeRaw(upper);
    final joinedMatch = RegExp(r'(?:00)?15([0-9A-F]{8})').firstMatch(cleanHex);
    if (joinedMatch != null) {
      return formatMacId('0015${joinedMatch.group(1)}');
    }

    return null;
  }

  /// Wyciąga krótki wyróżnik planu z nazwy rysunku (np. E-01_... -> E01)
  static String extractPlanPrefix(String pdfName) {
    final clean = pdfName.trim();
    if (clean.isEmpty) return 'PLAN';
    final m = RegExp(r'\b([A-Za-z]{1,4})[-_ ]?(\d{1,3})\b').firstMatch(clean);
    if (m != null) {
      final prefix = m.group(1)!.toUpperCase();
      final numStr = m.group(2)!;
      final padded = numStr.length == 1 ? '0$numStr' : numStr;
      return '$prefix$padded';
    }
    final alnum = clean.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase();
    if (alnum.isEmpty) return 'PLAN';
    return alnum.substring(0, alnum.length >= 3 ? 3 : alnum.length);
  }

  static int colLetterToIndex(String col) {
    final s = col.trim().toUpperCase();
    int res = 0;
    for (int i = 0; i < s.length; i++) {
      final code = s.codeUnitAt(i);
      if (code >= 65 && code <= 90) {
        res = res * 26 + (code - 64);
      }
    }
    return res > 0 ? res - 1 : 0;
  }


  /// Wyciąga opcjonalny sufiks duplikatu/instancji (np. _B, _D, _D1, _D2)
  static String extractInstanceSuffix(String? input) {
    if (input == null) return '';
    final m = RegExp(r'[_-]([BD]\d*)$', caseSensitive: false).firstMatch(input.trim());
    if (m == null) return '';
    return '_${m.group(1)!.toUpperCase()}';
  }

  /// Normalizuje ID z zachowaniem opcjonalnego sufiksu instancji (_B, _D, _D1, ...)
  static String normalizeWithSuffix(String? input) {
    if (input == null) return '';
    final suffix = extractInstanceSuffix(input);
    final basePart = suffix.isEmpty
        ? input
        : input.trim().substring(0, input.trim().length - suffix.length);
    return '${normalizeRaw(basePart)}$suffix';
  }

  /// Formatuje ID z maską/MAC oraz zachowuje sufiks instancji (_B, _D, _D1, ...)
  static String formatWithSuffix(String rawInput, {String mask = defaultLampMask}) {
    final suffix = extractInstanceSuffix(rawInput);
    final basePart = suffix.isEmpty
        ? rawInput
        : rawInput.trim().substring(0, rawInput.trim().length - suffix.length);
    final formatted = formatMacId(basePart, mask: mask);
    return '$formatted$suffix';
  }

  static String indexToColLetter(int idx) {
    int n = idx + 1;
    String col = '';
    while (n > 0) {
      int rem = (n - 1) % 26;
      col = String.fromCharCode(65 + rem) + col;
      n = (n - 1) ~/ 26;
    }
    return col;
  }
}
