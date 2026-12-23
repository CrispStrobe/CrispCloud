// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:legacy_doc_parser/legacy_doc_parser.dart';
import 'package:legacy_doc_parser/src/compound/cfbf_writer.dart';
import 'package:test/test.dart';

// Word 6.0/95 decodes 8-bit text in the code page of each run's font charset
// (FFN `chs`), not in the FIB language: 52117.doc says US English but its
// Cyrillic runs use "Times New Roman Cyr" with RUSSIAN_CHARSET (204). The
// text was read as Windows-1252 ("Óñòàíîâêà" for "Установка").

/// A text run and its character property sprms (null: no CHPX).
typedef _Run = (List<int> text, List<int>? properties);

/// A Word 6 style: kind (1 paragraph, 2 character), base and character sprms.
typedef _Style = (int kind, int base, List<int> characters);

List<int> _u16(int value) => [value & 0xff, value >> 8 & 0xff];
List<int> _u32(int value) => [..._u16(value & 0xffff), ..._u16(value >> 16)];
List<int> _font(int index) => [0x5d, ..._u16(index)]; // sprmCFtc
List<int> _characterStyle(int istd) => [0x50, ..._u16(istd)]; // sprmCIstd

/// A Word 6 file whose 8-bit text is [runs], with fonts of [fontCharsets],
/// styles [styles] (paragraph style 0 is Normal) and one paragraph in style
/// [paragraphStyle]. [formatted] false omits every formatting table.
/// [pieceProperties] makes the file fast-saved, with one piece whose PRM
/// selects that property list.
Uint8List _word6(
  List<_Run> runs, {
  List<int> fontCharsets = const [0],
  List<_Style?> styles = const [(1, 0xfff, <int>[])],
  int standardFont = 0,
  int paragraphStyle = 0,
  int lid = 0x0409,
  bool formatted = true,
  List<int>? pieceProperties,
}) {
  const textAt = 0x300;
  final text = [for (final run in runs) ...run.$1];
  final characterPage = (textAt + text.length + 511) ~/ 512;
  final paragraphPage = characterPage + 1;
  final tablesAt = (paragraphPage + 1) * 512;
  final word = <int>[...List.filled(tablesAt, 0)];
  void put(int offset, List<int> bytes) =>
      word.setRange(offset, offset + bytes.length, bytes);
  int append(List<int> bytes) {
    final offset = word.length;
    word.addAll(bytes);
    return offset;
  }

  put(0, [..._u16(0xa5dc), ..._u16(101), ..._u16(0), ..._u16(lid)]);
  if (pieceProperties != null) {
    put(10, _u16(0x0004)); // fComplex
    final clx = [
      1, ..._u16(pieceProperties.length), ...pieceProperties, // Prc
      2, ..._u32(16), ..._u32(0), ..._u32(text.length), // PlcPcd
      ..._u16(0), ..._u32(textAt), ..._u16(1), // PCD, PRM fComplex index 0
    ];
    put(0x160, [..._u32(append(clx)), ..._u32(clx.length)]); // fcClx
  }
  put(0x18, [..._u32(textAt), ..._u32(textAt + text.length)]);
  put(0x34, _u32(text.length));
  put(textAt, text);
  if (formatted) {
    // Character FKP: one entry per run, CHPX stored from the page end.
    final characters = List.filled(512, 0);
    var fc = textAt, cursor = 511;
    for (var index = 0; index < runs.length; index++) {
      characters.setRange(index * 4, index * 4 + 4, _u32(fc));
      fc += runs[index].$1.length;
      if (runs[index].$2 case final properties?) {
        cursor = (cursor - properties.length - 1) & ~1;
        characters[cursor] = properties.length;
        characters.setRange(cursor + 1, cursor + 1 + properties.length, [
          ...properties,
        ]);
        characters[(runs.length + 1) * 4 + index] = cursor ~/ 2;
      }
    }
    characters.setRange(runs.length * 4, runs.length * 4 + 4, _u32(fc));
    characters[511] = runs.length;
    put(characterPage * 512, characters);
    // Paragraph FKP: one paragraph; PAPX is cw=1 and the style index.
    final paragraphs = List.filled(512, 0);
    paragraphs.setRange(0, 8, [..._u32(textAt), ..._u32(fc)]);
    paragraphs.setRange(500, 503, [1, ..._u16(paragraphStyle)]);
    paragraphs[8] = 250;
    paragraphs[511] = 1;
    put(paragraphPage * 512, paragraphs);
    put(0x18a, [
      ..._u16(characterPage),
      ..._u16(paragraphPage),
      ..._u16(1),
      ..._u16(1),
    ]);
    // FFN: cbFfnM1, flags, wWeight, chs, ixchSzAlt, name "F" and its zero.
    final table = [
      for (final charset in fontCharsets) ...[
        7,
        0x16,
        0x90,
        1,
        charset,
        0,
        0x46,
        0,
      ],
    ];
    final stsh = <int>[
      ..._u16(14),
      ..._u16(styles.length),
      ..._u16(8),
      ...List.filled(8, 0),
      ..._u16(standardFont),
    ];
    for (final style in styles) {
      if (style == null) {
        stsh.addAll(_u16(0));
        continue;
      }
      final (kind, base, properties) = style;
      final std = <int>[
        ..._u16(0),
        ..._u16(kind | base << 4),
        ..._u16(kind == 1 ? 2 : 1), // cupx, istdNext 0
        ..._u16(0),
        1, 0x53, 0, // name "S"
      ];
      void upx(List<int> data) {
        if (std.length.isOdd) std.add(0);
        std.addAll([..._u16(data.length), ...data]);
      }

      if (kind == 1) upx(_u16(0));
      upx(properties);
      if (std.length.isOdd) std.add(0);
      stsh.addAll([..._u16(std.length), ...std]);
    }
    void pair(int fib, List<int> bytes) =>
        put(fib, [..._u32(append(bytes)), ..._u32(bytes.length)]);
    pair(0x60, stsh);
    pair(0xb8, [..._u32(textAt), ..._u32(fc), ..._u16(characterPage)]);
    pair(0xc0, [..._u32(textAt), ..._u32(fc), ..._u16(paragraphPage)]);
    pair(0xd0, [..._u16(table.length + 2), ...table]);
  }
  return (CfbfWriter()..addStream('WordDocument', word)).build();
}

final _reference =
    jsonDecode(
          File('test/fixtures/code_pages/windows-ansi.json').readAsStringSync(),
        )
        as Map<String, Object?>;

/// Text Windows decodes from the bytes 0x80–0xFF in [codePage], with the
/// bytes it refuses dropped.
String _windows(int codePage) => String.fromCharCodes(
  ((_reference['codePages'] as Map)['$codePage'] as List).whereType<int>(),
);

final _highBytes = [for (var byte = 0x80; byte < 0x100; byte++) byte];
const _end = [0x78, 0x0d]; // "x" and a paragraph mark

String _text(Uint8List bytes) => extractLegacyWordText(bytes);

void main() {
  group('52117.doc (US-English FIB, Cyrillic fonts)', () {
    final bytes = File(
      'test/fixtures/external/poi-20261114/poi/doc/52117.doc',
    ).readAsBytesSync();

    test('decodes the RUSSIAN_CHARSET runs as Windows-1251', () {
      final result = extractLegacyWordDocumentText(bytes);
      expect(result.source, LegacyWordTextSource.pieceTable);
      expect(
        result.text,
        startsWith(
          '[Params]\n\tWndTitle   = Установка Microsoft Word 6.0\n'
          '\tWndMess    = Запуск программы установки Word...\n',
        ),
      );
      expect(result.text, contains('Данному приложению требуется новая'));
      expect(result.text, isNot(contains('Ó')));
      expect(
        result.limitations,
        isNot(contains(LegacyWordTextLimitation.characterSetAssumed)),
      );
      expect(_text(bytes), contains('Установка'));
    });

    test('recovered DOCX conversion carries the same text', () {
      final conversion = convertLegacyWord(bytes, recover: true);
      expect(conversion.recoveredTextOnly, isTrue);
      final xml = utf8.decode(
        ZipDecoder()
                .decodeBytes(conversion.bytes)
                .findFile('word/document.xml')!
                .content
            as List<int>,
      );
      expect(xml, contains('Установка Microsoft Word 6.0'));
    });
  });

  group('font charset code pages match Windows', () {
    for (final (charset, codePage) in [
      (0, 1252),
      (161, 1253),
      (162, 1254),
      (163, 1258),
      (177, 1255),
      (178, 1256),
      (186, 1257),
      (204, 1251),
      (222, 874),
      (238, 1250),
    ]) {
      test('charset $charset is code page $codePage', () {
        final bytes = _word6(
          [(_highBytes, _font(1)), (_end, null)],
          fontCharsets: [0, charset],
        );
        final expected = _windows(codePage);
        expect(_text(bytes), '${expected}x');
        final result = extractLegacyWordDocumentText(bytes);
        expect(
          result.limitations,
          isNot(contains(LegacyWordTextLimitation.characterSetAssumed)),
        );
        // Bytes Windows refuses are dropped and reported.
        expect(
          result.limitations.contains(
            LegacyWordTextLimitation.unmappedCharacters,
          ),
          expected.length < 128,
        );
      });
    }

    test('symbol and Mac charsets keep their previous projections', () {
      expect(
        _text(
          _word6(
            [
              ([0xc8], _font(1)),
              ([0x8a], _font(2)),
              (_end, null),
            ],
            fontCharsets: [0, 2, 77],
          ),
        ),
        'Èäx',
      );
    });
  });

  group('the run font is resolved like Word resolves it', () {
    // Byte 0xC8 is È in 1252, И in 1251, Č in 1250 and Θ in 1253.
    const charsets = [0, 204, 238, 161];

    test('direct fonts switch the code page per run', () {
      final bytes = _word6([
        ([0xc8], _font(0)),
        ([0xc8], _font(1)),
        ([0xc8], _font(2)),
        ([0xc8], _font(3)),
        (_end, null),
      ], fontCharsets: charsets);
      expect(_text(bytes), 'ÈИČΘx');
    });

    test('runs without a font use their paragraph style and its bases', () {
      final styles = <_Style?>[
        (1, 0xfff, _font(1)),
        null,
        (1, 0, <int>[]), // based on Normal
        (1, 0, _font(3)),
      ];
      expect(
        _text(
          _word6(
            [
              ([0xc8], null),
              (_end, null),
            ],
            fontCharsets: charsets,
            styles: styles,
          ),
        ),
        'Иx',
      );
      expect(
        _text(
          _word6(
            [
              ([0xc8], null),
              (_end, null),
            ],
            fontCharsets: charsets,
            styles: styles,
            paragraphStyle: 2,
          ),
        ),
        'Иx',
      );
      expect(
        _text(
          _word6(
            [
              ([0xc8], [0x55, 1]),
              (_end, null),
            ], // sprmCFBold only
            fontCharsets: charsets,
            styles: styles,
            paragraphStyle: 3,
          ),
        ),
        'Θx',
      );
    });

    test('a style without a font uses the style sheet standard font', () {
      expect(
        _text(
          _word6(
            [
              ([0xc8], null),
              (_end, null),
            ],
            fontCharsets: charsets,
            standardFont: 1,
          ),
        ),
        'Иx',
      );
    });

    test('character styles, sprmCPlain and sprmCChse apply in order', () {
      final styles = <_Style?>[(1, 0xfff, _font(1)), (2, 0xfff, _font(3))];
      String decode(List<int> properties) => _text(
        _word6(
          [
            ([0xc8], properties),
            (_end, null),
          ],
          fontCharsets: charsets,
          styles: styles,
        ),
      );
      expect(decode(_characterStyle(1)), 'Θx');
      expect(decode([..._characterStyle(1), ..._font(2)]), 'Čx');
      expect(decode([..._font(2), 0x53]), 'Иx'); // sprmCPlain
      expect(decode([0x49, 1, 238, 0]), 'Čx'); // sprmCChse 238
      expect(decode([0x49, 0, 238, 0]), 'Иx'); // fChsDiff off
    });
  });

  test('a fast-saved piece PRM applies after the run properties', () {
    String decode(List<int> piece) => _text(
      _word6(
        [
          ([0xc8], _font(1)),
          (_end, null),
        ],
        fontCharsets: const [0, 204, 238],
        pieceProperties: piece,
      ),
    );
    expect(decode([0x55, 1]), 'Иx'); // sprmCFBold keeps the run font
    expect(decode([0x55, 1, ..._font(2)]), 'Čx');
  });

  group('fast-saved Word 6 files read through fcClx (0x160)', () {
    // The piece table offset was read from 0x1A2, the Word 97 fcClx, so
    // every fast-saved Word 6/95 file was refused.
    String read(String name) => extractLegacyWordDocumentText(
      File(
        'test/fixtures/external/poi-20261114/poi/doc/$name',
      ).readAsBytesSync(),
    ).text;

    test('Bug60942.doc (French, Word 6.0)', () {
      final text = read('Bug60942.doc');
      expect(text, startsWith('KATALYSE\n'));
      expect(text, contains('Company\tSociété APPLICOLOR'));
      expect(
        text,
        contains('Suite à notre récent contact téléphonique, j\'ai le plaisir'),
      );
      expect(text, endsWith('\tGUY LECOLE'));
    });

    test('website-orthodox-april.doc', () {
      final text = read('website-orthodox-april.doc');
      expect(text, contains('30  APRIL  (V - 13)'));
      expect(text, contains('Apostle James, Son of Zebedee (+ 44).'));
    });
  });

  group('charsets the font does not settle', () {
    test('an unrecognised charset keeps Windows-1252 and is reported', () {
      final result = extractLegacyWordDocumentText(
        _word6(
          [
            ([0xc8], _font(1)),
            (_end, null),
          ],
          fontCharsets: [0, 128],
        ),
      );
      expect(result.text, 'Èx');
      expect(
        result.limitations,
        contains(LegacyWordTextLimitation.characterSetAssumed),
      );
    });

    test('DEFAULT_CHARSET falls back to the document language', () {
      for (final (lid, expected) in [(0x0419, 'Иx'), (0x0409, 'Èx')]) {
        final result = extractLegacyWordDocumentText(
          _word6(
            [
              ([0xc8], _font(1)),
              (_end, null),
            ],
            fontCharsets: [0, 1],
            lid: lid,
          ),
        );
        expect(result.text, expected);
        expect(
          result.limitations,
          contains(LegacyWordTextLimitation.characterSetAssumed),
        );
      }
    });

    test('an unknown style or sprm leaves the run to the fallback', () {
      for (final properties in [
        _characterStyle(5),
        [0x01, ..._font(1)],
        [0x52, 0], // sprmCDefault
      ]) {
        final result = extractLegacyWordDocumentText(
          _word6(
            [
              ([0xc8], properties),
              (_end, null),
            ],
            fontCharsets: [204, 204],
            lid: 0x0407,
          ),
        );
        expect(result.text, 'Èx', reason: '$properties');
        expect(
          result.limitations,
          contains(LegacyWordTextLimitation.characterSetAssumed),
        );
      }
    });

    test('ASCII text needs no charset', () {
      final result = extractLegacyWordDocumentText(
        _word6([('Plain'.codeUnits, null), (_end, null)], formatted: false),
      );
      expect(result.text, 'Plainx');
      expect(
        result.limitations,
        isNot(contains(LegacyWordTextLimitation.characterSetAssumed)),
      );
    });
  });

  test('without font tables the lid selects the Windows ANSI code page', () {
    final locales = (_reference['localeAnsiCodePages'] as Map).map(
      (lid, codePage) => MapEntry(int.parse(lid as String), codePage as int),
    );
    final decoded = <int>{};
    for (final MapEntry(key: lid, value: codePage) in locales.entries) {
      final bytes = _word6(
        [(_highBytes, null), (_end, null)],
        formatted: false,
        lid: lid,
      );
      final String text;
      try {
        text = _text(bytes);
      } on FormatException {
        // Languages outside the Word 6/95-era list are refused too.
        continue;
      }
      decoded.add(lid);
      expect(
        const [932, 936, 949, 950],
        isNot(contains(codePage)),
        reason: 'lid 0x${lid.toRadixString(16)} has a double-byte code page',
      );
      // Windows has no ANSI code page for some later locales; any accepted
      // one comes from its primary language.
      if (codePage == 0) continue;
      expect(
        text,
        '${_windows(codePage)}x',
        reason: 'lid 0x${lid.toRadixString(16)} → $codePage',
      );
    }
    expect(
      decoded,
      containsAll([
        0x0401, 0x0405, 0x0407, 0x0408, 0x0409, 0x040c, 0x040d, 0x0415, //
        0x0419, 0x041a, 0x0c1a, 0x041e, 0x041f, 0x0425, 0x042a,
      ]),
    );
    expect(decoded, isNot(contains(0x0411)));
    expect(decoded, hasLength(greaterThan(100)));
  });
}
