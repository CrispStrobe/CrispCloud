// SPDX-License-Identifier: MPL-2.0

import 'dart:convert';
import 'dart:typed_data';

import 'package:legacy_doc_parser/legacy_doc_parser.dart';
import 'package:legacy_doc_parser/src/bounded_cfb_reader.dart';
import 'package:legacy_doc_parser/src/compound/cfbf_writer.dart';
import 'package:test/test.dart';

import 'support/media_word_fixture.dart';
import 'support/metafile_fixture.dart';
import 'support/story_word_fixture.dart';
import 'support/structured_word_fixture.dart';
import 'support/textbox_boundary_fixture.dart';

// Synthetic reproductions of failure classes seen in ordinary office files:
// damage or size in a non-text part must not cost the document's text.

/// Rebuilds [source] with its streams passed through [edit].
Uint8List _rewrite(
  Uint8List source,
  Uint8List Function(String path, Uint8List bytes) edit,
) {
  final reader = BoundedCfbReader(source);
  final writer = CfbfWriter();
  void copy(CfbfDirectoryEntry parent, String prefix) {
    for (final entry in reader.childrenOf(parent)) {
      final path = prefix.isEmpty ? entry.name : '$prefix/${entry.name}';
      if (entry.isStorage) {
        writer.addStorage(path);
        copy(entry, path);
      } else {
        writer.addStream(
          path,
          edit(
            path,
            reader.readEntry(
              entry,
              maxBytes: BoundedCfbReader.maxFileBytesDefault,
            ),
          ),
        );
      }
    }
  }

  copy(reader.root, '');
  return writer.build();
}

Uint8List _wmfPicture(Uint8List wmf) => inlinePictureWordFixture(
  picture: inlinePictureData(blip: metafileBlip(wmf, emf: false)),
);

Uint8List _b(String text) => Uint8List.fromList(latin1.encode(text));

Uint8List _u16(int value) =>
    Uint8List(2)..buffer.asByteData().setUint16(0, value, Endian.little);

Uint8List _u32(int value) =>
    Uint8List(4)..buffer.asByteData().setUint32(0, value, Endian.little);

void main() {
  group('WMF pictures', () {
    test('one pad byte after the declared WMF size is accepted', () {
      final padded = Uint8List.fromList([...wmfFixture(), 0]);
      final info = parseLegacyWordMetafile(
        padded,
        format: LegacyWordImageFormat.wmf,
      );
      expect(info.bounds.width, greaterThan(0));
      final document = parseLegacyWordDocument(_wmfPicture(padded));
      expect(document.plainText, contains('A'));
      expect(document.media.assets.single.format, LegacyWordImageFormat.wmf);
    });

    test('other size disagreements stay rejected in strict mode', () {
      for (final bad in [
        Uint8List.fromList([...wmfFixture(), 0, 0]),
        Uint8List.fromList([...wmfFixture(), 0, 0, 0]),
      ]) {
        expect(
          () => parseLegacyWordMetafile(bad, format: LegacyWordImageFormat.wmf),
          throwsFormatException,
        );
        expect(
          () => parseLegacyWordDocument(_wmfPicture(bad)),
          throwsFormatException,
        );
      }
    });

    test('recover mode keeps an invalid metafile as an opaque image', () {
      final bad = Uint8List.fromList([...wmfFixture(), 0, 0]);
      final document = parseLegacyWordDocument(_wmfPicture(bad), recover: true);
      expect(document.plainText, 'AB');
      final asset = document.media.assets.single;
      expect(asset.format, LegacyWordImageFormat.unknown);
      expect(asset.metafile, isNull);
      expect(
        document.media.notices.map((notice) => notice.issue),
        contains(LegacyWordMediaIssue.unsupportedImage),
      );
    });
  });

  test('recover mode omits unreadable media, not the text', () {
    // A picture header with an undefined mapping mode is not recovered per
    // picture; the media catalog is omitted as a whole.
    final picture = inlinePictureData();
    ByteData.sublistView(picture).setUint16(6, 0x63, Endian.little);
    final bytes = inlinePictureWordFixture(picture: picture);
    expect(() => parseLegacyWordDocument(bytes), throwsFormatException);
    final document = parseLegacyWordDocument(bytes, recover: true);
    expect(document.plainText, 'AB');
    expect(document.media.pictures, isEmpty);
    expect(
      document.warnings,
      containsAll([
        LegacyWordWarning.imagesOmitted,
        LegacyWordWarning.floatingObjectsOmitted,
      ]),
    );
  });

  group('out-of-range property values', () {
    for (final (name, sprm) in [
      ('font size 0', wordSprm(0x4a43, wordU16(0))),
      ('underline kind', wordSprm(0x2a3e, [0x7f])),
      ('vertical position', wordSprm(0x2a48, [9])),
    ]) {
      test('$name costs the property in recover mode', () {
        final bytes = StructuredWordFixture(
          pieces: const [WordFixturePiece('Plain bold\r')],
          characterRuns: [
            WordFixtureFkpRun(
              8192,
              8203,
              properties: [
                ...sprm,
                ...wordSprm(0x0835, [1]),
              ],
            ),
          ],
        ).build();
        expect(() => parseLegacyWordDocument(bytes), throwsFormatException);
        final document = parseLegacyWordDocument(bytes, recover: true);
        expect(document.plainText, 'Plain bold');
        expect(
          document.warnings,
          contains(LegacyWordWarning.recoveredNonconformingProperties),
        );
        // Later valid properties of the same run still apply.
        final run = (document.blocks.single as LegacyWordParagraph).runs.first;
        expect(run.style.bold, isTrue);
      });
    }

    test('a paragraph alignment out of range costs only that property', () {
      final bytes = StructuredWordFixture(
        pieces: const [WordFixturePiece('Text\r')],
        paragraphRuns: [
          WordFixtureFkpRun(8192, 8197, properties: wordSprm(0x2403, [12])),
        ],
      ).build();
      expect(() => parseLegacyWordDocument(bytes), throwsFormatException);
      final document = parseLegacyWordDocument(bytes, recover: true);
      expect(document.plainText, 'Text');
      expect(
        document.warnings,
        contains(LegacyWordWarning.recoveredNonconformingProperties),
      );
    });
  });

  test('a WordDocument stream larger than 32 MiB is read', () {
    const size = 32 * 1024 * 1024 + 4096;
    final small = StructuredWordFixture(
      pieces: const [WordFixturePiece('Large container\r')],
    ).build();
    // Picture data kept in the WordDocument stream after the declared
    // extent (cbMac) makes the stream large; the text stays small.
    final large = _rewrite(small, (path, bytes) {
      if (path != 'WordDocument') return bytes;
      return Uint8List(size)..setRange(0, bytes.length, bytes);
    });
    expect(parseLegacyWordDocument(large).plainText, 'Large container');
    expect(extractLegacyWordText(large), 'Large container');
    expect(extractLegacyWordDocumentText(large).text, 'Large container');
  });

  test('header text boxes accept the global final-range sentinel', () {
    final source = textboxBoundaryFixture(['ALPHA\r\r'], header: true);
    final sentinel = _rewrite(source, (path, bytes) {
      if (path != '1Table') return bytes;
      final reader = BoundedCfbReader(source);
      final word = ByteData.sublistView(reader.readPath('WordDocument')!);
      final offset = word.getUint32(154 + 58 * 8, Endian.little);
      final length = word.getUint32(158 + 58 * 8, Endian.little);
      final count = (length - 4) ~/ 26;
      var total = word.getUint32(76, Endian.little);
      for (final index in [4, 5, 7, 8, 9, 10]) {
        total += word.getUint32(64 + index * 4, Endian.little);
      }
      final table = Uint8List.fromList(bytes);
      ByteData.sublistView(
        table,
      ).setUint32(offset + count * 4, total + 1, Endian.little);
      return table;
    });
    final document = parseLegacyWordDocument(sentinel);
    expect(
      document.warnings,
      contains(LegacyWordWarning.recoveredGlobalTextboxSentinel),
    );
    final story = document.stories.singleWhere(
      (story) => story.kind == LegacyWordStoryKind.headerTextbox,
    );
    expect(story.plainText, 'ALPHA');
  });

  group('extractLegacyWordDocumentText', () {
    test('reads every story, hidden text and no optional hyphens', () {
      const main = 'Main\x02 hid\x1fden\rSecret\r', note = '\x02Note\r';
      final bytes = storyWordFixture(
        main: main,
        footnotes: '$note\r',
        tablePairs: {
          2: storyPlc([main.indexOf('\x02'), 0xffffffff], wordU16(1)),
          3: storyPlc([0, note.length, 0xffffffff]),
        },
        characterRuns: [
          const WordFixtureFkpRun(8192, 16384 + 14 * 2),
          WordFixtureFkpRun(
            16384 + 14 * 2,
            16384 + main.length * 2,
            properties: wordSprm(0x083c, [1]),
          ),
          const WordFixtureFkpRun(16384 + main.length * 2, 28672),
        ],
      );
      final document = parseLegacyWordDocument(bytes);
      expect(document.plainText, startsWith('Main hid­den'));
      expect(document.plainText, isNot(contains('Secret')));
      final all = extractLegacyWordDocumentText(bytes);
      expect(all.source, LegacyWordTextSource.structured);
      expect(all.kind, LegacyWordFileKind.compound);
      expect(all.text, contains('Main hidden\nSecret'));
      expect(all.text, contains('Note'));
      final visible = extractLegacyWordDocumentText(
        bytes,
        includeHiddenText: false,
      );
      expect(visible.text, isNot(contains('Secret')));
      expect(visible.text, contains('Main hidden'));
      expect(legacyWordDocumentText(document), all.text);
    });

    test('falls back to the piece table when the model is refused', () {
      // An impossible section break kind refuses the structured model even
      // in recover mode; the piece table still holds every story.
      final bytes = StructuredWordFixture(
        pieces: const [WordFixturePiece('Fallback\r')],
        sections: [
          WordFixtureSection(9, wordSprm(0x3009, [9])),
        ],
      ).build();
      expect(
        () => parseLegacyWordDocument(bytes, recover: true),
        throwsFormatException,
      );
      final result = extractLegacyWordDocumentText(bytes);
      expect(result.source, LegacyWordTextSource.pieceTable);
      expect(result.text, 'Fallback');
      expect(
        result.limitations,
        contains(LegacyWordTextLimitation.structureNotRecovered),
      );
    });

    test('encrypted Word documents are reported as encrypted', () {
      final bytes = StructuredWordFixture(
        pieces: const [WordFixturePiece('Secret\r')],
        flags: 0x0300,
      ).build();
      expect(
        () => parseLegacyWordDocument(bytes, recover: true),
        throwsA(isA<LegacyWordEncryptedException>()),
      );
      expect(
        () => extractLegacyWordText(bytes),
        throwsA(isA<LegacyWordEncryptedException>()),
      );
      expect(
        () => extractLegacyWordDocumentText(bytes),
        throwsA(isA<LegacyWordEncryptedException>()),
      );
    });

    test('other formats are routed, not guessed', () {
      expect(
        () => extractLegacyWordDocumentText(_b('{\\rtf1 Hello}')),
        throwsA(
          isA<LegacyWordNotCompoundException>().having(
            (error) => error.kind,
            'kind',
            LegacyWordFileKind.rtf,
          ),
        ),
      );
    });
  });

  group('Word for Windows 1.x/2.x', () {
    Uint8List word2(String text, {int flags = 0, int? count}) {
      final body = _b(text);
      final header = Uint8List(0x180);
      final data = ByteData.sublistView(header);
      data.setUint16(0, 0xa5db, Endian.little);
      data.setUint16(2, 0x2d, Endian.little);
      data.setUint16(10, flags, Endian.little);
      data.setUint32(0x18, 0x180, Endian.little);
      data.setUint32(0x1c, 0x180 + body.length, Endian.little);
      data.setUint32(0x34, count ?? body.length, Endian.little);
      // Formatting pages follow the text; their bytes are not text.
      return Uint8List.fromList([...header, ...body, ...List.filled(128, 7)]);
    }

    test('reads Windows-1252 text and drops picture characters', () {
      final result = extractLegacyWordDocumentText(
        word2('Gr\xfc\xdfe \x93Text\x94\r\n\x01\r\nZweite\x1fZeile\r\n'),
      );
      expect(result.kind, LegacyWordFileKind.wordForDos);
      expect(result.source, LegacyWordTextSource.earlyWord);
      expect(result.text, 'Grüße “Text”\n\nZweiteZeile');
      expect(
        result.limitations,
        contains(LegacyWordTextLimitation.objectsOmitted),
      );
    });

    test('field instructions are hidden, results kept', () {
      final result = extractLegacyWordDocumentText(
        word2('Seite \x13 PAGE \x143\x15\r\n'),
      );
      expect(result.text, 'Seite 3');
    });

    test('fast-saved and encrypted files are refused with a type', () {
      expect(
        () => extractLegacyWordDocumentText(word2('x\r\n', flags: 4)),
        throwsA(isA<LegacyWordUnsupportedFormatException>()),
      );
      expect(
        () => extractLegacyWordDocumentText(word2('x\r\n', flags: 0x100)),
        throwsA(isA<LegacyWordEncryptedException>()),
      );
      expect(
        () => extractLegacyWordDocumentText(word2('x\r\n', count: 99)),
        throwsFormatException,
      );
    });
  });

  group('Word for DOS and Windows Write', () {
    Uint8List dos(List<int> text, {int ident = 0xbe31}) {
      final header = Uint8List(128);
      final data = ByteData.sublistView(header);
      data.setUint16(0, ident, Endian.little);
      data.setUint16(4, 0xab00, Endian.little);
      data.setUint32(0x0e, 128 + text.length, Endian.little);
      final padding = (128 - text.length % 128) % 128;
      return Uint8List.fromList([
        ...header,
        ...text,
        ...List.filled(padding, 0),
        ...List.filled(128, 0x55),
      ]);
    }

    test('OEM text from Word for DOS', () {
      final result = extractLegacyWordDocumentText(
        dos([...latin1.encode('Gr'), 0x81, 0xe1, 0x65, 13, 10, 0x8e, 0x70]),
      );
      expect(result.text, 'Grüße\nÄp');
      expect(result.source, LegacyWordTextSource.earlyWord);
    });

    test('ANSI text from Windows Write; picture paragraphs skipped', () {
      final result = extractLegacyWordDocumentText(
        dos([
          ...latin1.encode('Gr\xfc\xdfe'),
          13,
          10,
          ...[0xe3, 0, 0, 0, 1, 2, 0, 0, 0x88],
          13,
          10,
          ...latin1.encode('Ende'),
        ], ident: 0xbe32),
      );
      expect(result.text, 'Grüße\n\nEnde');
      expect(
        result.limitations,
        contains(LegacyWordTextLimitation.objectsOmitted),
      );
    });

    test('an extent past the file is refused', () {
      final bytes = dos(latin1.encode('x'));
      ByteData.sublistView(bytes).setUint32(0x0e, 1 << 20, Endian.little);
      expect(() => extractLegacyWordDocumentText(bytes), throwsFormatException);
    });
  });

  group('WordPerfect 5.x', () {
    // A variable-length group: code, subcode, length, data, length,
    // subcode, code.
    List<int> group(int code, int subcode, List<int> data) {
      final length = data.length + 4;
      return [
        code,
        subcode,
        ..._u16(length),
        ...data,
        ..._u16(length),
        subcode,
        code,
      ];
    }

    Uint8List wp(List<int> document, {int key = 0, int major = 0}) {
      final prefix = [
        0xff, 0x57, 0x50, 0x43, //
        ..._u32(32),
        1, 0x0a, major, 1, //
        ..._u16(key),
        0, 0,
        ...List.filled(16, 0), // packet area
      ];
      return Uint8List.fromList([...prefix, ...document]);
    }

    List<int> ext(int set, int character) => [0xc0, character, set, 0xc0];

    test('text, extended characters, tabs and header text', () {
      final result = extractLegacyWordDocumentText(
        wp([
          ...group(0xd0, 0x0b, List.filled(6, 0x20)),
          ...latin1.encode('Gr'),
          ...ext(1, 71),
          ...latin1.encode('n'),
          ...[0xc1, 0, 0, 0, 0, 0, 0, 0, 0xc1],
          ...latin1.encode('Stra'),
          ...ext(1, 23),
          ...latin1.encode('e'),
          0x0a,
          ...latin1.encode('soft'),
          0x0d,
          ...latin1.encode('wrap'),
          0xa9,
          ...latin1.encode('x'),
          ...group(0xd5, 1, [
            ...List.filled(18, 0),
            ...latin1.encode('Kopf '),
            ...ext(1, 62),
          ]),
          0x0a,
        ]),
      );
      expect(result.kind, LegacyWordFileKind.wordPerfect);
      expect(result.source, LegacyWordTextSource.wordPerfect);
      expect(result.text, 'Grün\tStraße\nsoft wrap-x\n\nKopf Ö');
      expect(result.limitations, isEmpty);
    });

    test('unknown characters are reported, damaged groups stop reading', () {
      final result = extractLegacyWordDocumentText(
        wp([
          ...latin1.encode('A'),
          ...ext(6, 1),
          ...latin1.encode('B'),
          0xd0,
          0,
          0xff,
          0x7f,
        ]),
      );
      expect(result.text, 'AB');
      expect(
        result.limitations,
        containsAll([
          LegacyWordTextLimitation.unmappedCharacters,
          LegacyWordTextLimitation.embeddedStoriesOmitted,
        ]),
      );
    });

    test('protected and later versions are refused with a type', () {
      expect(
        () => extractLegacyWordDocumentText(wp([0x41], key: 0x1234)),
        throwsA(isA<LegacyWordEncryptedException>()),
      );
      expect(
        () => extractLegacyWordDocumentText(wp([0x41], major: 2)),
        throwsA(
          isA<LegacyWordUnsupportedFormatException>().having(
            (error) => error.kind,
            'kind',
            LegacyWordFileKind.wordPerfect,
          ),
        ),
      );
    });
  });
}
