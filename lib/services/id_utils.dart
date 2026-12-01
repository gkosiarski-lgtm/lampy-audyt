class IdUtils {
  /// Czyści i normalizuje 12-znakowy kod HEX (np. 0015184C6120)
  static String normalizeRaw(String? input) {
    if (input == null) return '';
    return input.toUpperCase().replaceAll(RegExp(r'[^0-9A-F]'), '');
  }

  /// Formatuje 12 znaków HEX do postaci 00-15-XXXX-XXXX
  static String formatMacId(String raw12) {
    final clean = normalizeRaw(raw12);
    if (clean.length == 12) {
      return '${clean.substring(0, 2)}-${clean.substring(2, 4)}-${clean.substring(4, 8)}-${clean.substring(8, 12)}';
    }
    return clean;
  }

  /// Wyciąga pierwszy poprawny numer oprawy 00-15-XXXX-XXXX z tekstu QR lub OCR
  static String? extractLampIdFromText(String rawText) {
    if (rawText.trim().isEmpty) return null;
    final upper = rawText
        .toUpperCase()
        .replaceAll('O', '0')
        .replaceAll('Q', '0')
        .replaceAll('I', '1')
        .replaceAll('L', '1');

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

  /// Konwertuje literę kolumny Excela (np. 'A', 'H', 'AA') na indeks 0-based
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

  /// Konwertuje indeks 0-based na literę kolumny Excela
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
