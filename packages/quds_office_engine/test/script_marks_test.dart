import 'dart:convert';
import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const String _fonts = '../quds_office_editor/fonts';

SfntFont _font(String name) =>
    SfntFont.parse(File('$_fonts/$name.ttf').readAsBytesSync());

BrokenLine _line(String text, SfntFont font, {double size = 10}) =>
    LineBreaker.breakLines(
      text: text,
      maxWidth: 1e6,
      widthOf: FontMetrics(font: font, fontSizePoints: size).characterWidth,
      glyphIdOf: font.glyphIdFor,
      markAttachOf: GposMarkToBase.fnFor(font, size),
      glyphFormOf: GsubForms.fnFor(faceOf: (_) => font, sizeOf: (_) => size),
      justify: false,
    ).single;

/// Pen position at which each mark is painted, from the origin of its letter.
Map<int, double> _marks(BrokenLine line) {
  final out = <int, double>{};
  var pen = 0.0;
  var origin = 0.0;
  for (final glyph in line.glyphs) {
    if (LineBreaker.isCombiningMark(glyph.codePoint)) {
      out[glyph.codePoint] = pen + glyph.paintDx - origin;
    } else if (glyph.codePoint != 0) {
      origin = pen;
    }
    pen += glyph.advance;
  }
  return out;
}

void main() {
  // Positions computed by HarfBuzz for the same fonts. The Hebrew samples are
  // letters with points and accents as they occur in the Bible.
  final positions =
      jsonDecode(File('test/fixtures/mark_positions.json').readAsStringSync())
          as Map<String, Object?>;
  for (final MapEntry(key: name, value: rows) in positions.entries) {
    test('$name places marks where HarfBuzz does', () {
      final marks = GposMarkCluster.of(_font(name));
      for (final row in (rows! as List<Object?>).cast<String>()) {
        final parts = row.split('|');
        final glyphs = [
          for (final entry in parts[1].split(' '))
            entry.split(RegExp('[:,]')).map(int.parse).toList(),
        ];
        final placed = marks.place(glyphs.first[0], [
          for (final glyph in glyphs.skip(1)) glyph[0],
        ], codePoints: parts[0].runes.skip(1).toList());
        for (final (index, offset) in placed.indexed) {
          final expected = glyphs[index + 1];
          if (offset == null) {
            // HarfBuzz leaves such a mark at the pen, after a letter that
            // runs left to right.
            expect(expected[2], 0, reason: row);
            if (parts.length < 3) expect(expected[1], 0, reason: row);
          } else {
            expect([offset.x, offset.y], expected.sublist(1), reason: row);
          }
        }
      }
    });
  }

  test('marks are ordered by class whatever order they are typed in', () {
    // Sheva, dagesh and shin dot: dot, dagesh, vowel.
    expect(GposMarkCluster.markOrder([0x05b0, 0x05bc, 0x05c1]), [2, 1, 0]);
    // Fatha before shadda.
    expect(GposMarkCluster.markOrder([0x064e, 0x0651]), [1, 0]);
    // Patah, hiriq, tipeha: the accent belongs to the first vowel.
    expect(GposMarkCluster.markOrder([0x05b7, 0x05b4, 0x0596]), [0, 2, 1]);
  });

  test(
    'dagesh and the dots of shin sit where the composed letter has them',
    () {
      for (final name in [
        'LiberationSans-Regular',
        'LiberationSerif-Regular',
      ]) {
        final font = _font(name);
        final shin = _marks(_line('שׁ', font))[0x05c1]!;
        final sin = _marks(_line('שׂ', font))[0x05c2]!;
        final width = font.unitsToPoints(
          font.advanceWidth(font.glyphIdFor(0x5e9)),
          10,
        );
        expect(shin, greaterThan(width * 0.8), reason: name);
        expect(sin, lessThan(width * 0.3), reason: name);
        final dagesh = _marks(_line('בּ', font))[0x05bc]!;
        expect(dagesh, inInclusiveRange(1.9, 3.5), reason: name);
      }
    },
  );

  test('Hebrew points take no room and stay on their letter', () {
    final font = _font('LiberationSans-Regular');
    final plain = _line('בראשית', font);
    final pointed = _line('בְּרֵאשִׁ֖ית', font);
    expect(pointed.width, closeTo(plain.width, 1e-6));
    expect(
      pointed.glyphs
          .where((glyph) => !LineBreaker.isCombiningMark(glyph.codePoint))
          .map((glyph) => glyph.codePoint),
      'תישארב'.runes,
    );
  });

  test('a mark after lam-alef belongs to the alef part of the ligature', () {
    final font = _font('NotoNaskhArabic-Regular');
    final onLam = _marks(_line('لَا', font))[0x064e]!;
    final onAlef = _marks(_line('لاَ', font))[0x064e]!;
    expect(onAlef, lessThan(onLam));
  });

  group('joining', () {
    List<ArabicJoinForm> forms(String text) => [
      for (final char in ArabicShaper.shape(text)) char.form,
    ];

    test('Persian letters use their presentation forms', () {
      expect(ArabicShaper.shape('پژوهش').map((char) => char.codePoint), [
        0xfb58,
        0xfb8b,
        0xfeed,
        0xfeeb,
        0xfeb6,
      ]);
      expect(ArabicShaper.shape('گفتگو').map((char) => char.codePoint), [
        0xfb94,
        0xfed4,
        0xfe98,
        0xfb95,
        0xfeee,
      ]);
      expect(ArabicShaper.foldPresentation('\ufbfe\ufb92'), 'یگ');
    });

    test('hamza joins to neither side', () {
      expect(forms('شيء').last, ArabicJoinForm.isolated);
      expect(ArabicShaper.shape('شيء')[1].codePoint, 0xfef2);
    });

    test('tatweel keeps its width', () {
      expect(ArabicShaper.shape('بـب')[1].advanceFactor, 1);
    });

    test('Syriac letters join, and Syriac marks do not interrupt', () {
      expect(forms('ܡܠܬܐ'), [
        ArabicJoinForm.initial,
        ArabicJoinForm.medial,
        ArabicJoinForm.finalForm,
        ArabicJoinForm.isolated,
      ]);
      expect(forms('ܡܰܠ').last, ArabicJoinForm.finalForm);
    });

    test('Syriac shapes come from the font', () {
      final font = _font('NotoSansSyriac-Regular');
      final joined = _line('ܡܠܬܐ', font);
      final glyphs = joined.glyphs.reversed.map((glyph) => glyph.glyphId);
      // HarfBuzz: mim.init, lamadh.medi, taw.fina, alaph (before fin2).
      final forms = GsubForms.of(font);
      expect(glyphs, [
        forms.glyph(font.glyphIdFor(0x721), ArabicJoinForm.initial),
        forms.glyph(font.glyphIdFor(0x720), ArabicJoinForm.medial),
        forms.glyph(font.glyphIdFor(0x72c), ArabicJoinForm.finalForm),
        font.glyphIdFor(0x710),
      ]);
      expect(joined.width, closeTo(28.78, 0.01));
    });
  });

  group('direction', () {
    test('Greek and Coptic run left to right inside Hebrew', () {
      expect(Uax9Bidi.embeddingLevels('אמר λόγος ב'.runes.toList()), [
        1, 1, 1, 1, 2, 2, 2, 2, 2, 1, 1, //
      ]);
      expect(Uax9Bidi.paragraphLevel('ⲡϣⲁϫⲉ א'), 0);
    });

    test('Syriac and presentation forms run right to left', () {
      expect(Uax9Bidi.paragraphLevel('ܡܠܬܐ a'), 1);
      expect(Uax9Bidi.paragraphLevel('\ufb2a a'), 1);
      expect(Uax9Bidi.embeddingLevels('a ܡܰܠ b'.runes.toList()), [
        0, 0, 1, 1, 1, 0, 0, //
      ]);
    });

    test('a pair of brackets takes one direction', () {
      // Unicode BidiCharacterTest.txt, bracket cases.
      expect(
        Uax9Bidi.embeddingLevels('אב(גד[&ef].)gh'.runes.toList(), baseLevel: 0),
        [
          1, 1, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, //
        ],
      );
      expect(
        Uax9Bidi.embeddingLevels('אב(גד[&ef].)gh'.runes.toList(), baseLevel: 1),
        [1, 1, 1, 1, 1, 1, 1, 2, 2, 1, 1, 1, 2, 2],
      );
      expect(
        Uax9Bidi.embeddingLevels('א(b)\u0331'.runes.toList(), baseLevel: 0),
        [
          1, 0, 0, 0, 0, //
        ],
      );
    });
  });

  test('Word PDF embeds joined Syriac and pointed Hebrew as real text', () {
    const syriac = 'ܡܠܬܐ';
    const hebrew = 'שָׁלוֹם';
    final diagnostics = OfficeFontDiagnostics();
    final pdf = OfficePdfExport.word(
      WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              for (final text in [syriac, hebrew])
                WmlParagraph(
                  properties: WmlParagraphProps(rightToLeft: true),
                  inlines: [WmlRun(text: text)],
                ),
            ],
          ),
        ],
      ),
      fonts: OfficeFontSet(
        primary: _font('LiberationSans-Regular'),
        fallbacks: [_font('NotoSansSyriac-Regular')],
        diagnostics: diagnostics,
      ),
      title: 'Scripts',
    );
    expect(diagnostics.missingCodePoints, isEmpty);
    final text = PdfExtract.pageText(PdfFile.open(pdf), 0);
    for (final letter in '$syriac$hebrew'.runes) {
      expect(text.runes, contains(letter));
    }
  });
}
