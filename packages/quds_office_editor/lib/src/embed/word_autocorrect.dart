/// Locale-aware Word-style typing substitutions.
///
/// This is deliberately limited to the character the user just typed. It never
/// rewrites pasted text or an unfinished IME composition.
library;

final class WordAutocorrectResult {
  const WordAutocorrectResult(this.text, this.caretDelta);

  final String text;

  /// Difference between the corrected text length and the input text length.
  final int caretDelta;
}

/// Applies Word-style smart quotes and spaced dash substitution.
///
/// [offset] is the index of the single inserted character in [text]. The
/// caller adjusts the caret by [WordAutocorrectResult.caretDelta]. A sign that
/// the next one shows to be something else is corrected then: the apostrophe of
/// *geht's*, and the gershayim of a Hebrew abbreviation.
WordAutocorrectResult wordAutocorrectInsertion({
  required String text,
  required int offset,
  required String inserted,
  required String language,
}) {
  if (inserted.length != 1 || offset < 0 || offset >= text.length) {
    return WordAutocorrectResult(text, 0);
  }
  final before = offset == 0 ? '' : text.substring(offset - 1, offset);
  final hebrew = _hebrewWordEnd.hasMatch(text.substring(0, offset));
  final quotes = _quotesOf(hebrew ? 'he' : language);
  final word = _wordCharacter(inserted);

  if (word) {
    final (open, close) = quotes.single;
    if (before == close &&
        close != _apostrophe &&
        close != open &&
        offset >= 2 &&
        _wordCharacter(text[offset - 2])) {
      return WordAutocorrectResult(
        text.replaceRange(offset - 1, offset, _apostrophe),
        0,
      );
    }
    return WordAutocorrectResult(text, 0);
  }

  // An abbreviation has its sign before the last letter.
  final abbreviation = _abbreviation.firstMatch(text.substring(0, offset));
  if (abbreviation != null) {
    final sign = abbreviation.start + abbreviation[1]!.length;
    text = text.replaceRange(sign, sign + 1, '״');
  }

  if (inserted == '"' || inserted == "'") {
    final double = inserted == '"';
    final (open, close) = double ? quotes.double : quotes.single;
    final after = offset + 1 < text.length ? text[offset + 1] : '';
    final String replacement;
    if (_opensQuote(before)) {
      replacement = open;
    } else if (double) {
      replacement = close;
    } else if (_wordCharacter(before) &&
        (_wordCharacter(after) || !_isOpen(text, offset, open, close))) {
      replacement = hebrew ? '׳' : _apostrophe;
    } else {
      replacement = close;
    }
    return WordAutocorrectResult(
      text.replaceRange(offset, offset + 1, replacement),
      replacement.length - 1,
    );
  }
  if (inserted == ' ' && offset >= 2) {
    var firstHyphen = offset - 1;
    while (firstHyphen >= 0 && text[firstHyphen] == '-') {
      firstHyphen--;
    }
    final count = offset - 1 - firstHyphen;
    if (count > 0) {
      final beforeHyphens = firstHyphen < 0 ? '' : text[firstHyphen];
      if (beforeHyphens.isEmpty || _space(beforeHyphens)) {
        final replacement = count >= 3 ? '—' : '–';
        // Replace only the hyphens; the just-typed space stays in place.
        final corrected = text.replaceRange(
          firstHyphen + 1,
          offset,
          replacement,
        );
        return WordAutocorrectResult(corrected, corrected.length - text.length);
      }
    }
  }
  return WordAutocorrectResult(text, 0);
}

const _apostrophe = '’';

final _hebrewWordEnd = RegExp('[\u05D0-\u05EA][\u0591-\u05C7]*\$');
final _abbreviation = RegExp(
  '([\u05D0-\u05EA][\u0591-\u05C7]*)["“”„][\u05D0-\u05EA][\u0591-\u05C7]*\$',
);

/// Whether a quotation begins before [offset] and has not ended.
bool _isOpen(String text, int offset, String open, String close) {
  if (offset == 0) return false;
  final begin = text.lastIndexOf(open, offset - 1);
  return begin >= 0 &&
      (open == close || text.lastIndexOf(close, offset - 1) < begin);
}

typedef _Quotes = ({(String, String) double, (String, String) single});

/// The quotation marks of a language, from the Unicode CLDR.
_Quotes _quotesOf(String language) {
  final tags = language.toLowerCase().split(RegExp('[-_]'));
  final swiss = tags.contains('ch') || tags.contains('li');
  return switch (tags.first) {
    'de' || 'fr' || 'it' when swiss => (double: ('«', '»'), single: ('‹', '›')),
    'de' ||
    'cs' ||
    'sk' ||
    'sl' ||
    'is' ||
    'lt' ||
    'et' ||
    'bg' => (double: ('„', '“'), single: ('‚', '‘')),
    'fr' => (double: ('«\u00A0', '\u00A0»'), single: ('‹\u00A0', '\u00A0›')),
    'pl' ||
    'ro' ||
    'hu' ||
    'hr' ||
    'bs' => (double: ('„', '”'), single: ('‚', '’')),
    'ru' || 'uk' || 'be' => (double: ('«', '»'), single: ('„', '“')),
    'el' || 'grc' || 'hy' => (double: ('«', '»'), single: ('‘', '’')),
    'fa' ||
    'ps' ||
    'nb' ||
    'nn' ||
    'no' => (double: ('«', '»'), single: ('‹', '›')),
    'sv' || 'fi' || 'he' => (double: ('”', '”'), single: ('’', '’')),
    _ => (double: ('“', '”'), single: ('‘', '’')),
  };
}

bool _opensQuote(String before) =>
    before.isEmpty || _space(before) || '([{<„“‚‘«‹—\'"'.contains(before);

bool _space(String value) => RegExp(r'\s').hasMatch(value);

bool _wordCharacter(String value) =>
    value.isNotEmpty &&
    RegExp(r'[\p{L}\p{N}\p{M}]', unicode: true).hasMatch(value);
