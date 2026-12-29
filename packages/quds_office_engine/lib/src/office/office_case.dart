/// Small and capital letters, by the rules of Greek and German, too.
library;

import 'office_mark_folding.dart';

/// The ways to write the letters of a text.
enum OfficeTextCase {
  /// Small letters, with a capital at the beginning of a sentence.
  sentence,

  /// Small letters only.
  lower,

  /// Capital letters only.
  upper,

  /// Small letters, with a capital at the beginning of a word.
  words,
}

/// [text] from [start] to [end] in small or capital letters.
///
/// Every letter keeps its place and its length, so that comments, links and
/// formats stay where they are; one that would become two stays as it is. The
/// text around the range says where words and sentences begin.
///
/// Greek capitals have no accents and breathings, as in print, and the sigma at
/// the end of a word is ς. The capital of ß is ẞ.
String officeTextCase(
  String text,
  OfficeTextCase to, {
  int start = 0,
  int? end,
}) {
  final last = end ?? text.length;
  RangeError.checkValidRange(start, last, text.length);
  final result = StringBuffer();
  var begins = true;
  // Whether the sentence is over once a blank follows.
  var over = false;
  var at = 0;
  while (at < last) {
    final unit = text.codeUnitAt(at);
    final pair =
        unit & 0xFC00 == 0xD800 &&
        at + 1 < text.length &&
        text.codeUnitAt(at + 1) & 0xFC00 == 0xDC00;
    final next = at + (pair ? 2 : 1);
    final sign = text.substring(at, next);
    final letter = _letter.hasMatch(sign);
    if (at >= start) {
      final changed = switch (to) {
        OfficeTextCase.upper => _upper(text, at, sign),
        OfficeTextCase.lower => _lower(text, at, sign),
        _ when begins && letter => _initial(sign),
        _ => _lower(text, at, sign),
      };
      result.write(changed.length == sign.length ? changed : sign);
    }
    if (letter || _digit.hasMatch(sign)) {
      begins = false;
      over = false;
    } else if (to == OfficeTextCase.words) {
      begins = begins || !_inWord.hasMatch(sign);
    } else if (_sentenceEnd.contains(sign)) {
      over = true;
    } else if (sign.trim().isEmpty) {
      begins = begins || over;
    }
    at = next;
  }
  return result.toString();
}

final _letter = RegExp(r'\p{L}', unicode: true);
final _digit = RegExp(r'\p{N}', unicode: true);

/// Marks, and the signs that do not begin a new word: *don't*, *z.b.*
final _inWord = RegExp("[\\p{M}'’ʼ.\u00AD\u200C\u200D]", unicode: true);
const _sentenceEnd = {'.', '!', '?', '…', ';', '\u037E'};

bool _isGreek(int unit) =>
    unit >= 0x370 && unit <= 0x3FF || unit >= 0x1F00 && unit <= 0x1FFF;

bool _isLetterAt(String text, int at) =>
    at >= 0 && at < text.length && _letter.hasMatch(text[at]);

String _lower(String text, int at, String sign) {
  if (sign != 'Σ') return sign.toLowerCase();
  var before = at - 1;
  while (before >= 0 && _combining(text.codeUnitAt(before))) {
    before--;
  }
  return _isLetterAt(text, before) && !_isLetterAt(text, at + 1) ? 'ς' : 'σ';
}

bool _combining(int unit) => unit >= 0x300 && unit <= 0x36F;

/// The capital that begins a word. Accents and breathings stay.
String _initial(String sign) {
  final unit = sign.codeUnitAt(0);
  // Those with an iota below have a capital of their own, not two letters.
  if (unit >= 0x1F80 && unit <= 0x1FAF) return String.fromCharCode(unit | 8);
  return _withIota[sign] ?? sign.toUpperCase();
}

const _withIota = {'ᾳ': 'ᾼ', 'ῃ': 'ῌ', 'ῳ': 'ῼ'};

String _upper(String text, int at, String sign) {
  if (sign == 'ß') return 'ẞ';
  final unit = sign.codeUnitAt(0);
  if (!_isGreek(unit)) return sign.toUpperCase();
  if (_or.contains(sign) &&
      !_isLetterAt(text, at - 1) &&
      !_isLetterAt(text, at + 1)) {
    // The word for *or* is told from the article by its accent.
    return 'Ή';
  }
  if ('\u03CA\u0390\u1FD2\u1FD3\u1FD7\u03AA'.contains(sign)) return '\u03AA';
  if ('\u03CB\u03B0\u1FE2\u1FE3\u1FE7\u03AB'.contains(sign)) return '\u03AB';
  final base = withoutOptionalMarks(sign).toUpperCase();
  if (unit >= 0x1F80 && unit <= 0x1FAF || _iotaBelow.contains(sign)) {
    return const {'Α': 'ᾼ', 'Η': 'ῌ', 'Ω': 'ῼ'}[base] ?? base;
  }
  // The accent on the first of two vowels said that they are not one sound.
  if (at > 0 && _accented.contains(text[at - 1])) {
    if (sign == 'ι') return 'Ϊ';
    if (sign == 'υ' && !'\u03CD\u1F7B'.contains(text[at - 1])) return 'Ϋ';
  }
  return base;
}

const _or = '\u03AE\u1F75\u1F24';
const _iotaBelow = 'ᾲᾳᾴᾷᾼῂῃῄῇῌῲῳῴῷῼ';
const _accented =
    '\u03AC\u1F71\u03AD\u1F73\u03AE\u1F75\u03CC\u1F79\u03CD\u1F7B';
