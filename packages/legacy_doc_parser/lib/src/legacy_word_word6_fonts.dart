// SPDX-License-Identifier: MPL-2.0

part of 'legacy_word_document.dart';

// Font charsets of Word 6.0/95 8-bit text. Word 6 decodes each run in the
// code page of its font's charset, so the font of every run is resolved from
// the same structures Word uses: the font table (STTBFFFN), the character and
// paragraph property pages (CHPX/PAPX FKPs), the style sheet (STSH) and, in
// fast-saved files, the property modifiers of each piece (PRM). Only the font
// index and an explicit run charset (sprmCChse) are tracked.
//
// Word 6 sprms are one opcode byte followed by a fixed operand or, for
// variable-length sprms, a length byte and that many bytes. A property list
// with an opcode whose length is not known leaves the run unresolved; it is
// never skipped by guessing.

/// Font state of a run: its font index and an explicit charset, if any.
typedef _Word6Font = ({int ftc, int? charset});

/// Character runs, paragraph styles, styles and fonts of a Word 6/95
/// WordDocument stream, read once for [_word6Text].
class _Word6Fonts {
  _Word6Fonts._(
    this._fontCharsets,
    this._styles,
    this._standardFont,
    this._characterRuns,
    this._paragraphRuns,
  );

  final List<int> _fontCharsets;
  final List<_Word6Style?> _styles;
  final int _standardFont;
  final _Word6Runs<Uint8List?> _characterRuns;
  final _Word6Runs<int> _paragraphRuns;
  final _paragraphFonts = <int, _Word6Font?>{};

  /// The font structures of [word], or null when the stream has no font
  /// table, style sheet or property pages, or they are malformed (the text
  /// itself is still read; its charset is then unknown).
  static _Word6Fonts? read(Uint8List word) {
    try {
      return _read(word);
    } on FormatException {
      return null;
    }
  }

  static _Word6Fonts? _read(Uint8List word) {
    final fib = _WordBytes(word);
    (int, int)? table(int pair) {
      final offset = fib.u32(pair);
      final length = fib.u32(pair + 4);
      if (length == 0) return null;
      fib.require(offset, length);
      return (offset, length);
    }

    final fonts = table(0xd0); // fcSttbfffn
    final styles = table(0x60); // fcStshf
    final characters = table(0xb8); // fcPlcfbteChpx
    final paragraphs = table(0xc0); // fcPlcfbtePapx
    if (fonts == null ||
        styles == null ||
        characters == null ||
        paragraphs == null) {
      return null;
    }
    final (styleList, standardFont) = _readStyles(word, fib, styles);
    return _Word6Fonts._(
      _readFontCharsets(word, fib, fonts),
      styleList,
      standardFont,
      _Word6Runs.read(
        word,
        fib,
        characters,
        firstPage: fib.u16(0x18a), // pnChpFirst
        pageCount: fib.u16(0x18e), // cpnBteChp
        entrySize: 1,
        entry: (page, offset) {
          if (offset == 0) return null;
          final length = word[page + offset];
          if (offset + 1 + length > 511) {
            throw const FormatException('Invalid Word 6 character properties.');
          }
          return Uint8List.sublistView(
            word,
            page + offset + 1,
            page + offset + 1 + length,
          );
        },
      ),
      _Word6Runs.read(
        word,
        fib,
        paragraphs,
        firstPage: fib.u16(0x18c), // pnPapFirst
        pageCount: fib.u16(0x190), // cpnBtePap
        entrySize: 7, // BX: offset byte and a 6-byte PHE
        entry: (page, offset) {
          if (offset == 0) return 0;
          final words = word[page + offset];
          if (words == 0 || offset + 1 + words * 2 > 511) {
            throw const FormatException('Invalid Word 6 paragraph properties.');
          }
          return fib.u16(page + offset + 1);
        },
      ),
    );
  }

  /// Charset byte of every FFN in source order (`chs` at offset 4).
  static List<int> _readFontCharsets(
    Uint8List word,
    _WordBytes fib,
    (int, int) table,
  ) {
    final (start, length) = table;
    final size = fib.u16(start);
    if (size < 2 || size > length) {
      throw const FormatException('Invalid Word 6 font table.');
    }
    final charsets = <int>[];
    var position = start + 2;
    while (position < start + size) {
      final next = position + word[position] + 1;
      if (next - position < 6 || next > start + size) {
        throw const FormatException('Invalid Word 6 font definition.');
      }
      charsets.add(word[position + 4]);
      position = next;
    }
    return charsets;
  }

  /// Styles by index and the font of the standard character properties.
  static (List<_Word6Style?>, int) _readStyles(
    Uint8List word,
    _WordBytes fib,
    (int, int) table,
  ) {
    final (start, length) = table;
    final end = start + length;
    final headerSize = fib.u16(start);
    // STSHI: cstd, cbSTDBaseInFile, flags, stiMaxWhenSaved,
    // istdMaxFixedWhenSaved, nVerBuiltInNamesWhenSaved, ftcStandardChpStsh.
    if (headerSize < 14 || start + 2 + headerSize > end) {
      throw const FormatException('Invalid Word 6 style sheet.');
    }
    final count = fib.u16(start + 2);
    final baseSize = fib.u16(start + 4);
    final standardFont = fib.u16(start + 14);
    if (count > 0xffe || baseSize < 8) {
      throw const FormatException('Invalid Word 6 style sheet.');
    }
    final styles = <_Word6Style?>[];
    var position = start + 2 + headerSize;
    for (var index = 0; index < count; index++) {
      if (position + 2 > end) {
        throw const FormatException('Truncated Word 6 style sheet.');
      }
      final size = fib.u16(position);
      final std = position + 2;
      final stdEnd = std + size;
      if (stdEnd > end) {
        throw const FormatException('Truncated Word 6 style definition.');
      }
      position = stdEnd;
      if (size == 0) {
        styles.add(null);
        continue;
      }
      if (size < baseSize + 1) {
        throw const FormatException('Invalid Word 6 style definition.');
      }
      final kind = fib.u16(std + 2) & 0xf; // sgc
      final base = fib.u16(std + 2) >> 4; // istdBase
      final exceptions = fib.u16(std + 4) & 0xf; // cupx
      // Name: length byte, 8-bit characters and a terminating zero; the
      // property exceptions (UPX) follow at even offsets within the STD.
      var upx = std + baseSize + word[std + baseSize] + 2;
      Uint8List? characterProperties;
      for (var exception = 0; exception < exceptions; exception++) {
        upx += (upx - std) & 1;
        if (upx + 2 > stdEnd) {
          throw const FormatException('Truncated Word 6 style properties.');
        }
        final upxSize = fib.u16(upx);
        if (upx + 2 + upxSize > stdEnd) {
          throw const FormatException('Truncated Word 6 style properties.');
        }
        // Paragraph styles (sgc 1) store paragraph properties, then
        // character properties; character styles (sgc 2) only the latter.
        if ((kind == 1 && exception == 1) || (kind == 2 && exception == 0)) {
          characterProperties = Uint8List.sublistView(
            word,
            upx + 2,
            upx + 2 + upxSize,
          );
        }
        upx += 2 + upxSize;
      }
      styles.add((kind: kind, base: base, characters: characterProperties));
    }
    return (styles, standardFont);
  }

  /// Charset byte of the 8-bit text at [fc] and the stream offset up to which
  /// it stays the same (at most [limit]). The charset is null when the run's
  /// font cannot be resolved. [piece] holds the property modifier of a
  /// fast-saved piece, applied after the run's own properties.
  (int?, int) charsetAt(int fc, int limit, Uint8List? piece) {
    final (characters, characterEnd) = _characterRuns.at(fc);
    final (paragraph, paragraphEnd) = _paragraphRuns.at(fc);
    final end = [
      limit,
      characterEnd,
      paragraphEnd,
    ].reduce((a, b) => a < b ? a : b);
    if (paragraph == null) return (null, end);
    final base = _paragraphFont(paragraph);
    if (base == null) return (null, end);
    var font = characters == null ? base : _apply(characters, base, base);
    if (font != null && piece != null) font = _apply(piece, font, base);
    if (font == null) return (null, end);
    if (font.charset case final charset?) return (charset, end);
    return (
      font.ftc < _fontCharsets.length ? _fontCharsets[font.ftc] : null,
      end,
    );
  }

  _Word6Font? _paragraphFont(int istd) => _paragraphFonts.putIfAbsent(
    istd,
    () => _styleFont(istd, (ftc: _standardFont, charset: null), 1),
  );

  /// [font] with the character properties of style [istd] and its bases
  /// applied, root first; null when a style is missing or of another kind.
  _Word6Font? _styleFont(int istd, _Word6Font font, int kind) {
    final chain = <_Word6Style>[];
    for (var index = istd; index != 0xfff; index = chain.last.base) {
      if (index >= _styles.length || chain.length >= _styles.length) {
        return null;
      }
      final style = _styles[index];
      if (style == null || style.kind != kind) return null;
      chain.add(style);
    }
    _Word6Font? result = font;
    for (final style in chain.reversed) {
      if (style.characters case final properties?) {
        result = _apply(properties, result!, null);
        if (result == null) return null;
      }
    }
    return result;
  }

  /// [font] after the sprms of [properties]; [paragraph] is the font of the
  /// paragraph style for run properties (null inside a style). Returns null
  /// for a property list this reader cannot walk or apply.
  _Word6Font? _apply(
    Uint8List properties,
    _Word6Font font,
    _Word6Font? paragraph,
  ) {
    var result = font;
    var position = 0;
    while (position < properties.length) {
      final sprm = properties[position];
      final size = sprm < _word6SprmSizes.length ? _word6SprmSizes[sprm] : '.';
      final variable = size == 'v';
      final operand = position + (variable ? 2 : 1);
      if (size == '.' || operand > properties.length) return null;
      final length = variable ? properties[operand - 1] : int.parse(size);
      // sprmPChgTabs marks a size it does not store with 255.
      if (sprm == 23 && length == 255) return null;
      final next = operand + length;
      if (next > properties.length) return null;
      switch (sprm) {
        case 73: // sprmCChse: fChsDiff, chs
          result = (
            ftc: result.ftc,
            charset: properties[operand] == 0 ? null : properties[operand + 1],
          );
        case 93: // sprmCFtc
          result = (
            ftc: properties[operand] | properties[operand + 1] << 8,
            charset: result.charset,
          );
        case 80: // sprmCIstd
          if (paragraph == null) return null;
          final style = _styleFont(
            properties[operand] | properties[operand + 1] << 8,
            paragraph,
            2,
          );
          if (style == null) return null;
          result = style;
        case 83: // sprmCPlain: the paragraph style's character properties
          if (paragraph == null) return null;
          result = paragraph;
        case 82: // sprmCDefault
          return null;
      }
      position = next;
    }
    return result;
  }
}

/// A Word 6 style: its kind (`sgc`, 1 paragraph, 2 character), base style
/// index (0xFFF for none) and character property exceptions.
typedef _Word6Style = ({int kind, int base, Uint8List? characters});

/// Sorted, non-overlapping stream ranges of formatted-disk-page entries.
class _Word6Runs<T> {
  _Word6Runs._(this._starts, this._ends, this._values);

  final List<int> _starts;
  final List<int> _ends;
  final List<T> _values;

  /// Reads the FKPs of a bin table. An incomplete bin table, as Word 6 writes
  /// when it is short of memory, lists fewer pages than the FIB's `cpnBte`;
  /// its pages are then consecutive from `pnFirst`.
  static _Word6Runs<T> read<T>(
    Uint8List word,
    _WordBytes fib,
    (int, int) table, {
    required int firstPage,
    required int pageCount,
    required int entrySize,
    required T Function(int page, int offset) entry,
  }) {
    final (start, length) = table;
    if (length < 4 || (length - 4) % 6 != 0) {
      throw const FormatException('Invalid Word 6 property bin table.');
    }
    final listed = (length - 4) ~/ 6;
    final pages = listed >= pageCount
        ? [
            for (var i = 0; i < listed; i++)
              fib.u16(start + (listed + 1) * 4 + i * 2),
          ]
        : [for (var i = 0; i < pageCount; i++) firstPage + i];
    if (pages.length > word.length ~/ 512) {
      throw const FormatException('Invalid Word 6 property page count.');
    }
    final starts = <int>[], ends = <int>[];
    final values = <T>[];
    for (final number in pages) {
      final page = number * 512;
      fib.require(page, 512);
      final count = word[page + 511];
      if (count == 0 || (count + 1) * 4 + count * entrySize > 511) {
        throw const FormatException('Invalid Word 6 property page.');
      }
      for (var index = 0; index < count; index++) {
        final from = fib.u32(page + index * 4);
        final to = fib.u32(page + (index + 1) * 4);
        if (to < from || (starts.isNotEmpty && from < ends.last)) {
          throw const FormatException('Word 6 property runs are not ordered.');
        }
        if (to == from) continue;
        starts.add(from);
        ends.add(to);
        values.add(
          entry(page, word[page + (count + 1) * 4 + index * entrySize] * 2),
        );
      }
    }
    return _Word6Runs._(starts, ends, values);
  }

  /// The entry covering [fc] (null when none does) and the offset where that
  /// answer ends.
  (T?, int) at(int fc) {
    var low = 0, high = _starts.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (_starts[middle] <= fc) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    // _starts[low - 1] <= fc < _starts[low]
    if (low > 0 && fc < _ends[low - 1]) {
      return (_values[low - 1], _ends[low - 1]);
    }
    return (null, low < _starts.length ? _starts[low] : 0x7fffffff);
  }
}

/// Operand size of the Word 6 sprms 0–119, one character per opcode: a digit
/// for a fixed size, `v` for a length byte and that many bytes, `.` for an
/// opcode with no known size. From the Word 6/7 sprm table of LibreOffice's
/// `wwSprmParser::GetWW6SprmSearcher` (paragraph sprms 2–52, character sprms
/// 65–118, sprmPicBrcl 119).
const _word6SprmSizes =
    '0.2v111111' // 0
    '11v11v2222' // 10
    '422v112221' // 20
    '2222222122' // 30
    '2222122222' // 40
    '110.......' // 50
    '....v111v2' // 60
    '4123v1.v.v' // 70
    '2vv0.11111' // 80
    '1112132212' // 90
    '121v1vv2v2' // 100
    '2vvvvvv111'; // 110
