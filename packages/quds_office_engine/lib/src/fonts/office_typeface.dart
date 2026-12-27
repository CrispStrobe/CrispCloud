import '../word/model/wml_document.dart';
import '../word/properties/wml_properties.dart';

/// Shared typeface names, sizes, and script helpers for Word and PDF.
abstract final class OfficeTypeface {
  /// families API.
  static const List<String> families = <String>[
    'Calibri',
    'Arial',
    'Times New Roman',
    'Noto Naskh Arabic',
    'Noto Sans Arabic',
    'Noto Serif Hebrew',
    'Noto Sans Syriac',
    'Noto Sans Coptic',
    'Tajawal',
    'Cairo',
    'Tahoma',
    'Georgia',
    'Courier New',
    'Liberation Sans',
    'Liberation Serif',
  ];

  /// sizesPt API.
  static const List<int> sizesPt = <int>[
    8,
    9,
    10,
    11,
    12,
    14,
    16,
    18,
    20,
    22,
    24,
    26,
    28,
    36,
    48,
    72,
  ];

  /// arabicTheme API.
  static const String arabicTheme = 'Noto Naskh Arabic';

  /// latinTheme API.
  static const String latinTheme = 'Calibri';

  /// isArabicFamily API.
  static bool isArabicFamily(String family) {
    final String lower = family.toLowerCase();
    return lower.contains('arabic') ||
        lower.contains('naskh') ||
        lower.contains('kufi') ||
        lower.contains('tajawal') ||
        lower.contains('cairo') ||
        lower.contains('amiri') ||
        lower.contains('scheherazade');
  }

  /// Default OOXML faces that Word paints with the document theme instead.
  static bool isThemePlaceholder(String family) {
    final String lower = family.toLowerCase();
    return lower == 'calibri' ||
        lower == 'arial' ||
        lower == 'carlito' ||
        lower.isEmpty;
  }

  /// Serif-like authored families that should substitute with a bundled serif
  /// face, never a generic sans-serif fallback.
  static bool isSerifFamily(String family) {
    final lower = family.trim().toLowerCase();
    return lower.contains('garamond') ||
        lower.contains('times') ||
        lower.contains('georgia') ||
        lower.contains('cambria') ||
        lower.contains('palatino') ||
        lower.contains('book') ||
        lower.contains('minion') ||
        lower.contains('baskerville') ||
        lower.contains('caslon') ||
        lower.contains('didot') ||
        lower.contains('schoolbook') ||
        lower.endsWith('serif');
  }

  /// isRtlText API.
  static bool isRtlText(String text) {
    for (final int cp in text.runes) {
      if (isRtlCodePoint(cp)) {
        return true;
      }
    }
    return false;
  }

  /// isRtlCodePoint API.
  static bool isRtlCodePoint(int cp) {
    return (cp >= 0x0590 && cp <= 0x08FF) ||
        (cp >= 0xFB1D && cp <= 0xFDFF) ||
        (cp >= 0xFE70 && cp <= 0xFEFF);
  }

  /// Hebrew letters, points, accents, and presentation forms.
  static bool isHebrewCodePoint(int cp) =>
      (cp >= 0x0590 && cp <= 0x05FF) || (cp >= 0xFB1D && cp <= 0xFB4F);

  /// Syriac letters and vowel marks, with the letters for Suriyani Malayalam.
  static bool isSyriacCodePoint(int cp) =>
      (cp >= 0x0700 && cp <= 0x074F) || (cp >= 0x0860 && cp <= 0x086F);

  /// Coptic letters, including those in the Greek block.
  static bool isCopticCodePoint(int cp) =>
      (cp >= 0x2C80 && cp <= 0x2CFF) || (cp >= 0x03E2 && cp <= 0x03EF);

  /// The bundled face for the script of [codePoint] when the requested one has
  /// no glyph for it, or null for scripts of the Latin faces.
  static String? scriptFamily(int codePoint, {bool serif = false}) {
    if (isHebrewCodePoint(codePoint)) {
      return serif ? 'Noto Serif Hebrew' : 'Liberation Sans';
    }
    if (isSyriacCodePoint(codePoint)) return 'Noto Sans Syriac';
    if (isCopticCodePoint(codePoint)) return 'Noto Sans Coptic';
    return isRtlCodePoint(codePoint) ? arabicTheme : null;
  }

  /// The first right-to-left character of [text], which decides its face.
  static int? firstRtlCodePoint(String text) {
    for (final int cp in text.runes) {
      if (isRtlCodePoint(cp)) return cp;
    }
    return null;
  }

  /// paintFamily API.
  ///
  /// The Arabic theme face applies to Arabic only. Hebrew keeps a placeholder
  /// such as Arial, whose bundled equivalent has Hebrew letters and points.
  static String paintFamily({
    required String text,
    String? runFamily,
    String? themeFamily,
  }) {
    if (runFamily != null &&
        runFamily.isNotEmpty &&
        !(isRtlText(text) && isThemePlaceholder(runFamily))) {
      return runFamily;
    }
    if (firstRtlCodePoint(text) case final int cp) {
      if (isHebrewCodePoint(cp) || isSyriacCodePoint(cp)) {
        return themeFamily != null && !isArabicFamily(themeFamily)
            ? themeFamily
            : scriptFamily(cp)!;
      }
      return themeFamily ?? arabicTheme;
    }
    if (runFamily != null && runFamily.isNotEmpty) {
      return runFamily;
    }
    return latinTheme;
  }

  /// Explicit complex-script formatting selects its font even for LTR text.
  /// This is font routing only; it does not determine the bidi direction.
  static String familyForRun(WmlRunProps props, int codePoint) {
    return props.complexScript == true || isRtlCodePoint(codePoint)
        ? props.csFont
        : props.asciiFont;
  }

  /// documentHasRtl API.
  static bool documentHasRtl(WmlDocument document) {
    for (final WmlParagraph paragraph in document.paragraphs) {
      if (isRtlText(paragraph.text)) {
        return true;
      }
    }
    return false;
  }

  /// preferredExportFamily API.
  static String preferredExportFamily(
    WmlDocument document, {
    String? themeFamily,
  }) {
    String? chosen;
    var hasRtl = false;
    for (final WmlParagraph paragraph in document.paragraphs) {
      if (isRtlText(paragraph.text)) {
        hasRtl = true;
      }
      for (final WmlInline inline in paragraph.inlines) {
        if (inline is! WmlRun) {
          continue;
        }
        final WmlRunProps props = inline.properties;
        final bool rtl = isRtlText(inline.text);
        if (rtl) hasRtl = true;
        if (props.complexScript == true || rtl) {
          final String face = !isThemePlaceholder(props.csFont)
              ? props.csFont
              : props.asciiFont;
          if (face.isNotEmpty &&
              (isArabicFamily(face) || !isThemePlaceholder(face))) {
            chosen ??= face;
          }
        } else if (!isThemePlaceholder(props.asciiFont)) {
          chosen ??= props.asciiFont;
        }
      }
    }
    if (chosen != null && chosen.isNotEmpty) {
      return chosen;
    }
    return hasRtl ? (themeFamily ?? arabicTheme) : latinTheme;
  }
}
