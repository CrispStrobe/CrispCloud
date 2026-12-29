/// Letters of Hebrew, Greek, Coptic, Arabic and Syriac without their marks, for
/// a search that finds a word however it is marked.
///
/// Marks on Latin letters are left alone: *schon* and *schön* are two words.
library;

import 'dart:typed_data';

/// Letters with their marks, each with its parts: the letter, then the marks.
/// All that Unicode has for these scripts, and alif wasla as an alif.
final Map<int, List<int>> _parts = {
  for (final entry in _table.split(' '))
    entry.codeUnitAt(0): entry.codeUnits.sublist(1),
};

const _table =
    '\u0374\u02b9 \u037e\u003b \u0385\u00a8\u0301 \u0386\u0391\u0301 '
    '\u0387\u00b7 \u0388\u0395\u0301 \u0389\u0397\u0301 '
    '\u038a\u0399\u0301 \u038c\u039f\u0301 \u038e\u03a5\u0301 '
    '\u038f\u03a9\u0301 \u0390\u03b9\u0308\u0301 \u03aa\u0399\u0308 '
    '\u03ab\u03a5\u0308 \u03ac\u03b1\u0301 \u03ad\u03b5\u0301 '
    '\u03ae\u03b7\u0301 \u03af\u03b9\u0301 \u03b0\u03c5\u0308\u0301 '
    '\u03ca\u03b9\u0308 \u03cb\u03c5\u0308 \u03cc\u03bf\u0301 '
    '\u03cd\u03c5\u0301 \u03ce\u03c9\u0301 \u03d3\u03d2\u0301 '
    '\u03d4\u03d2\u0308 \u1f00\u03b1\u0313 \u1f01\u03b1\u0314 '
    '\u1f02\u03b1\u0313\u0300 \u1f03\u03b1\u0314\u0300 '
    '\u1f04\u03b1\u0313\u0301 \u1f05\u03b1\u0314\u0301 '
    '\u1f06\u03b1\u0313\u0342 \u1f07\u03b1\u0314\u0342 '
    '\u1f08\u0391\u0313 \u1f09\u0391\u0314 \u1f0a\u0391\u0313\u0300 '
    '\u1f0b\u0391\u0314\u0300 \u1f0c\u0391\u0313\u0301 '
    '\u1f0d\u0391\u0314\u0301 \u1f0e\u0391\u0313\u0342 '
    '\u1f0f\u0391\u0314\u0342 \u1f10\u03b5\u0313 \u1f11\u03b5\u0314 '
    '\u1f12\u03b5\u0313\u0300 \u1f13\u03b5\u0314\u0300 '
    '\u1f14\u03b5\u0313\u0301 \u1f15\u03b5\u0314\u0301 '
    '\u1f18\u0395\u0313 \u1f19\u0395\u0314 \u1f1a\u0395\u0313\u0300 '
    '\u1f1b\u0395\u0314\u0300 \u1f1c\u0395\u0313\u0301 '
    '\u1f1d\u0395\u0314\u0301 \u1f20\u03b7\u0313 \u1f21\u03b7\u0314 '
    '\u1f22\u03b7\u0313\u0300 \u1f23\u03b7\u0314\u0300 '
    '\u1f24\u03b7\u0313\u0301 \u1f25\u03b7\u0314\u0301 '
    '\u1f26\u03b7\u0313\u0342 \u1f27\u03b7\u0314\u0342 '
    '\u1f28\u0397\u0313 \u1f29\u0397\u0314 \u1f2a\u0397\u0313\u0300 '
    '\u1f2b\u0397\u0314\u0300 \u1f2c\u0397\u0313\u0301 '
    '\u1f2d\u0397\u0314\u0301 \u1f2e\u0397\u0313\u0342 '
    '\u1f2f\u0397\u0314\u0342 \u1f30\u03b9\u0313 \u1f31\u03b9\u0314 '
    '\u1f32\u03b9\u0313\u0300 \u1f33\u03b9\u0314\u0300 '
    '\u1f34\u03b9\u0313\u0301 \u1f35\u03b9\u0314\u0301 '
    '\u1f36\u03b9\u0313\u0342 \u1f37\u03b9\u0314\u0342 '
    '\u1f38\u0399\u0313 \u1f39\u0399\u0314 \u1f3a\u0399\u0313\u0300 '
    '\u1f3b\u0399\u0314\u0300 \u1f3c\u0399\u0313\u0301 '
    '\u1f3d\u0399\u0314\u0301 \u1f3e\u0399\u0313\u0342 '
    '\u1f3f\u0399\u0314\u0342 \u1f40\u03bf\u0313 \u1f41\u03bf\u0314 '
    '\u1f42\u03bf\u0313\u0300 \u1f43\u03bf\u0314\u0300 '
    '\u1f44\u03bf\u0313\u0301 \u1f45\u03bf\u0314\u0301 '
    '\u1f48\u039f\u0313 \u1f49\u039f\u0314 \u1f4a\u039f\u0313\u0300 '
    '\u1f4b\u039f\u0314\u0300 \u1f4c\u039f\u0313\u0301 '
    '\u1f4d\u039f\u0314\u0301 \u1f50\u03c5\u0313 \u1f51\u03c5\u0314 '
    '\u1f52\u03c5\u0313\u0300 \u1f53\u03c5\u0314\u0300 '
    '\u1f54\u03c5\u0313\u0301 \u1f55\u03c5\u0314\u0301 '
    '\u1f56\u03c5\u0313\u0342 \u1f57\u03c5\u0314\u0342 '
    '\u1f59\u03a5\u0314 \u1f5b\u03a5\u0314\u0300 '
    '\u1f5d\u03a5\u0314\u0301 \u1f5f\u03a5\u0314\u0342 '
    '\u1f60\u03c9\u0313 \u1f61\u03c9\u0314 \u1f62\u03c9\u0313\u0300 '
    '\u1f63\u03c9\u0314\u0300 \u1f64\u03c9\u0313\u0301 '
    '\u1f65\u03c9\u0314\u0301 \u1f66\u03c9\u0313\u0342 '
    '\u1f67\u03c9\u0314\u0342 \u1f68\u03a9\u0313 \u1f69\u03a9\u0314 '
    '\u1f6a\u03a9\u0313\u0300 \u1f6b\u03a9\u0314\u0300 '
    '\u1f6c\u03a9\u0313\u0301 \u1f6d\u03a9\u0314\u0301 '
    '\u1f6e\u03a9\u0313\u0342 \u1f6f\u03a9\u0314\u0342 '
    '\u1f70\u03b1\u0300 \u1f71\u03b1\u0301 \u1f72\u03b5\u0300 '
    '\u1f73\u03b5\u0301 \u1f74\u03b7\u0300 \u1f75\u03b7\u0301 '
    '\u1f76\u03b9\u0300 \u1f77\u03b9\u0301 \u1f78\u03bf\u0300 '
    '\u1f79\u03bf\u0301 \u1f7a\u03c5\u0300 \u1f7b\u03c5\u0301 '
    '\u1f7c\u03c9\u0300 \u1f7d\u03c9\u0301 \u1f80\u03b1\u0313\u0345 '
    '\u1f81\u03b1\u0314\u0345 \u1f82\u03b1\u0313\u0300\u0345 '
    '\u1f83\u03b1\u0314\u0300\u0345 \u1f84\u03b1\u0313\u0301\u0345 '
    '\u1f85\u03b1\u0314\u0301\u0345 \u1f86\u03b1\u0313\u0342\u0345 '
    '\u1f87\u03b1\u0314\u0342\u0345 \u1f88\u0391\u0313\u0345 '
    '\u1f89\u0391\u0314\u0345 \u1f8a\u0391\u0313\u0300\u0345 '
    '\u1f8b\u0391\u0314\u0300\u0345 \u1f8c\u0391\u0313\u0301\u0345 '
    '\u1f8d\u0391\u0314\u0301\u0345 \u1f8e\u0391\u0313\u0342\u0345 '
    '\u1f8f\u0391\u0314\u0342\u0345 \u1f90\u03b7\u0313\u0345 '
    '\u1f91\u03b7\u0314\u0345 \u1f92\u03b7\u0313\u0300\u0345 '
    '\u1f93\u03b7\u0314\u0300\u0345 \u1f94\u03b7\u0313\u0301\u0345 '
    '\u1f95\u03b7\u0314\u0301\u0345 \u1f96\u03b7\u0313\u0342\u0345 '
    '\u1f97\u03b7\u0314\u0342\u0345 \u1f98\u0397\u0313\u0345 '
    '\u1f99\u0397\u0314\u0345 \u1f9a\u0397\u0313\u0300\u0345 '
    '\u1f9b\u0397\u0314\u0300\u0345 \u1f9c\u0397\u0313\u0301\u0345 '
    '\u1f9d\u0397\u0314\u0301\u0345 \u1f9e\u0397\u0313\u0342\u0345 '
    '\u1f9f\u0397\u0314\u0342\u0345 \u1fa0\u03c9\u0313\u0345 '
    '\u1fa1\u03c9\u0314\u0345 \u1fa2\u03c9\u0313\u0300\u0345 '
    '\u1fa3\u03c9\u0314\u0300\u0345 \u1fa4\u03c9\u0313\u0301\u0345 '
    '\u1fa5\u03c9\u0314\u0301\u0345 \u1fa6\u03c9\u0313\u0342\u0345 '
    '\u1fa7\u03c9\u0314\u0342\u0345 \u1fa8\u03a9\u0313\u0345 '
    '\u1fa9\u03a9\u0314\u0345 \u1faa\u03a9\u0313\u0300\u0345 '
    '\u1fab\u03a9\u0314\u0300\u0345 \u1fac\u03a9\u0313\u0301\u0345 '
    '\u1fad\u03a9\u0314\u0301\u0345 \u1fae\u03a9\u0313\u0342\u0345 '
    '\u1faf\u03a9\u0314\u0342\u0345 \u1fb0\u03b1\u0306 '
    '\u1fb1\u03b1\u0304 \u1fb2\u03b1\u0300\u0345 \u1fb3\u03b1\u0345 '
    '\u1fb4\u03b1\u0301\u0345 \u1fb6\u03b1\u0342 '
    '\u1fb7\u03b1\u0342\u0345 \u1fb8\u0391\u0306 \u1fb9\u0391\u0304 '
    '\u1fba\u0391\u0300 \u1fbb\u0391\u0301 \u1fbc\u0391\u0345 '
    '\u1fbe\u03b9 \u1fc1\u00a8\u0342 \u1fc2\u03b7\u0300\u0345 '
    '\u1fc3\u03b7\u0345 \u1fc4\u03b7\u0301\u0345 \u1fc6\u03b7\u0342 '
    '\u1fc7\u03b7\u0342\u0345 \u1fc8\u0395\u0300 \u1fc9\u0395\u0301 '
    '\u1fca\u0397\u0300 \u1fcb\u0397\u0301 \u1fcc\u0397\u0345 '
    '\u1fcd\u1fbf\u0300 \u1fce\u1fbf\u0301 \u1fcf\u1fbf\u0342 '
    '\u1fd0\u03b9\u0306 \u1fd1\u03b9\u0304 \u1fd2\u03b9\u0308\u0300 '
    '\u1fd3\u03b9\u0308\u0301 \u1fd6\u03b9\u0342 '
    '\u1fd7\u03b9\u0308\u0342 \u1fd8\u0399\u0306 \u1fd9\u0399\u0304 '
    '\u1fda\u0399\u0300 \u1fdb\u0399\u0301 \u1fdd\u1ffe\u0300 '
    '\u1fde\u1ffe\u0301 \u1fdf\u1ffe\u0342 \u1fe0\u03c5\u0306 '
    '\u1fe1\u03c5\u0304 \u1fe2\u03c5\u0308\u0300 '
    '\u1fe3\u03c5\u0308\u0301 \u1fe4\u03c1\u0313 \u1fe5\u03c1\u0314 '
    '\u1fe6\u03c5\u0342 \u1fe7\u03c5\u0308\u0342 \u1fe8\u03a5\u0306 '
    '\u1fe9\u03a5\u0304 \u1fea\u03a5\u0300 \u1feb\u03a5\u0301 '
    '\u1fec\u03a1\u0314 \u1fed\u00a8\u0300 \u1fee\u00a8\u0301 '
    '\u1fef\u0060 \u1ff2\u03c9\u0300\u0345 \u1ff3\u03c9\u0345 '
    '\u1ff4\u03c9\u0301\u0345 \u1ff6\u03c9\u0342 '
    '\u1ff7\u03c9\u0342\u0345 \u1ff8\u039f\u0300 \u1ff9\u039f\u0301 '
    '\u1ffa\u03a9\u0300 \u1ffb\u03a9\u0301 \u1ffc\u03a9\u0345 '
    '\u1ffd\u00b4 \ufb1d\u05d9\u05b4 \ufb1f\u05f2\u05b7 '
    '\ufb2a\u05e9\u05c1 \ufb2b\u05e9\u05c2 \ufb2c\u05e9\u05bc\u05c1 '
    '\ufb2d\u05e9\u05bc\u05c2 \ufb2e\u05d0\u05b7 \ufb2f\u05d0\u05b8 '
    '\ufb30\u05d0\u05bc \ufb31\u05d1\u05bc \ufb32\u05d2\u05bc '
    '\ufb33\u05d3\u05bc \ufb34\u05d4\u05bc \ufb35\u05d5\u05bc '
    '\ufb36\u05d6\u05bc \ufb38\u05d8\u05bc \ufb39\u05d9\u05bc '
    '\ufb3a\u05da\u05bc \ufb3b\u05db\u05bc \ufb3c\u05dc\u05bc '
    '\ufb3e\u05de\u05bc \ufb40\u05e0\u05bc \ufb41\u05e1\u05bc '
    '\ufb43\u05e3\u05bc \ufb44\u05e4\u05bc \ufb46\u05e6\u05bc '
    '\ufb47\u05e7\u05bc \ufb48\u05e8\u05bc \ufb49\u05e9\u05bc '
    '\ufb4a\u05ea\u05bc \ufb4b\u05d5\u05b9 \ufb4c\u05d1\u05bf '
    '\ufb4d\u05db\u05bf \ufb4e\u05e4\u05bf \u0622\u0627\u0653 '
    '\u0623\u0627\u0654 \u0624\u0648\u0654 \u0625\u0627\u0655 '
    '\u0626\u064a\u0654 \u06c0\u06d5\u0654 \u06c2\u06c1\u0654 '
    '\u06d3\u06d2\u0654 \u0671\u0627\u0671';

final _scripts = RegExp(
  '[\u0370-\u03FF\u1F00-\u1FFF\u2C80-\u2CFF'
  '\u05D0-\u05F2\uFB1D-\uFB4F\u0620-\u064A\u066E-\u06D3\u06D5\u06EE-\u06FF'
  '\u0710-\u072F\u0750-\u077F\u08A0-\u08C9]',
);

/// Whether [text] has a letter of a script with optional marks.
bool hasOptionalMarks(String text) => _scripts.hasMatch(text);

/// [text] with the letters of these scripts alone; the rest stays as it is.
/// The same as [FoldedText.letters], without the places, for long texts.
String withoutOptionalMarks(String text) {
  final first = text.indexOf(_scripts);
  if (first < 0) return text;
  final letters = Uint16List(text.length);
  var length = 0;
  var open = false;
  for (var i = 0; i < text.length; i++) {
    // Surrogates are neither letters of these scripts nor marks.
    final unit = text.codeUnitAt(i);
    if (i < first || unit < 0x300) {
      letters[length++] = unit;
      open = false;
      continue;
    }
    if (open && (_isFiller(unit) || _isMark(unit))) continue;
    open = _isLetter(unit);
    letters[length++] = _sameLetter(_parts[unit]?.first ?? unit);
  }
  return String.fromCharCodes(letters, 0, length);
}

/// [text] with the signs of a plain keyboard: typographic quotation marks and
/// apostrophes, geresh and gershayim, spaces and hyphens that do not break, and
/// maqaf. The length stays the same.
String withPlainSigns(String text) => text.replaceAllMapped(
  _signs,
  (sign) => switch (sign[0]!) {
    '\u00A0' || '\u2007' || '\u202F' => ' ',
    '\u05BE' || '\u2010' || '\u2011' => '-',
    '\u201C' || '\u201D' || '\u201E' || '\u201F' || '\u05F4' => '"',
    _ => "'",
  },
);

final _signs = RegExp(
  '[\u00A0\u2007\u202F\u05BE\u2010\u2011\u201C-\u201F\u05F4'
  '\u2018-\u201B\u02BC\u05F3\u1FBD]',
);

bool _isLetter(int rune) =>
    rune >= 0x370 && rune <= 0x3FF ||
    rune >= 0x1F00 && rune <= 0x1FFF ||
    rune >= 0x2C80 && rune <= 0x2CFF ||
    rune >= 0x5D0 && rune <= 0x5F2 ||
    rune >= 0xFB1D && rune <= 0xFB4F && rune != 0xFB1E ||
    rune >= 0x620 && rune <= 0x64A && rune != _tatweel ||
    rune >= 0x66E && rune <= 0x6D3 && rune != 0x670 ||
    rune == 0x6D5 ||
    rune >= 0x6EE && rune <= 0x6FF ||
    rune == 0x710 ||
    rune >= 0x712 && rune <= 0x72F ||
    rune >= 0x750 && rune <= 0x77F ||
    rune >= 0x8A0 && rune <= 0x8C9;

const _tatweel = 0x640;

bool _isMark(int rune) =>
    rune >= 0x300 && rune <= 0x36F ||
    rune >= 0x591 && rune <= 0x5BD ||
    const {0x5BF, 0x5C1, 0x5C2, 0x5C4, 0x5C5, 0x5C7}.contains(rune) ||
    rune >= 0x610 && rune <= 0x61A ||
    rune >= 0x64B && rune <= 0x65F ||
    rune == 0x670 ||
    // Those of the Quran, with its small letters
    rune >= 0x6D6 &&
        rune <= 0x6ED &&
        rune != 0x6DD &&
        rune != 0x6DE &&
        rune != 0x6E9 ||
    rune == 0x711 ||
    rune >= 0x730 && rune <= 0x74A ||
    rune >= 0x8CA && rune <= 0x8FF && rune != 0x8E2 ||
    rune >= 0xFE20 && rune <= 0xFE2F ||
    rune == 0xFB1E;

/// Whether [unit] is a mark, or a sign that only stretches or joins letters.
bool isOptionalMark(int unit) => _isMark(unit) || _isFiller(unit);

/// Signs that stretch or join letters and do not count.
bool _isFiller(int rune) =>
    rune == _tatweel || rune == 0x34F || rune >= 0x200C && rune <= 0x200F;

/// The marks that differ only in where or how they are written.
int _sameMark(int mark) => switch (mark) {
  // The grave stands for an acute before another word.
  0x300 => 0x301,
  // Holam for vav, and qamats that is read o
  0x5BA => 0x5B9,
  0x5C7 => 0x5B8,
  _ => mark,
};

/// The Persian forms of letters that a keyboard for Arabic lacks.
int _sameLetter(int letter) => switch (letter) {
  0x6CC => 0x64A,
  0x6A9 => 0x643,
  _ => letter,
};

/// A text with its letters alone, and where they came from.
final class FoldedText {
  FoldedText._(this.letters, this._starts, this._marks);

  /// [ignoreCase] also takes the final sigma for any other.
  factory FoldedText(String text, {required bool ignoreCase}) {
    final letters = StringBuffer();
    final starts = <int>[];
    final marks = <Set<int>>[];
    var at = 0;
    // Whether marks belong to a letter of these scripts.
    var open = false;
    void add(int rune, int start) {
      var unit = String.fromCharCode(rune);
      if (ignoreCase) {
        final lower = unit.toLowerCase();
        if (lower.length == unit.length) unit = lower;
        if (unit == 'ς') unit = 'σ';
      }
      letters.write(unit);
      for (var i = 0; i < unit.length; i++) {
        starts.add(start + i);
        marks.add(const {});
      }
    }

    for (final rune in text.runes) {
      final start = at;
      at += rune > 0xFFFF ? 2 : 1;
      if (open && _isFiller(rune)) continue;
      if (open && _isMark(rune)) {
        if (marks.last.isEmpty) marks.last = {};
        marks.last.add(_sameMark(rune));
        continue;
      }
      open = _isLetter(rune);
      final parts = _parts[rune];
      if (parts == null) {
        add(_sameLetter(rune), start);
        continue;
      }
      add(_sameLetter(parts.first), start);
      if (parts.length > 1) {
        marks.last = {for (final mark in parts.skip(1)) _sameMark(mark)};
      }
    }
    starts.add(text.length);
    return FoldedText._('$letters', starts, marks);
  }

  final String letters;
  final List<int> _starts;
  final List<Set<int>> _marks;

  bool get hasMarks => _marks.any((marks) => marks.isNotEmpty);

  /// The place in the text of the letter with the number [at], or the end. The
  /// marks of a letter are part of it.
  int placeOf(int at) => _starts[at];

  /// Whether the letters from [at] on have all marks of those of [query].
  bool hasMarksOf(FoldedText query, int at) {
    for (final (i, marks) in query._marks.indexed) {
      if (marks.isNotEmpty && !_marks[at + i].containsAll(marks)) return false;
    }
    return true;
  }
}
