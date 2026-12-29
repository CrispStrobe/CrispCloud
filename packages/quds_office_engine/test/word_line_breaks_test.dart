import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

/// The lines of [text] with letters of the width 1, each with its spaces.
List<String> _lines(String text, double width) {
  final lines = LineBreaker.breakLines(
    text: text,
    maxWidth: width,
    widthOf: (_) => 1,
    justify: false,
    balanceLines: false,
  );
  return [
    for (final (i, line) in lines.indexed)
      text
          .substring(
            line.logicalStart,
            i + 1 < lines.length ? lines[i + 1].logicalStart : text.length,
          )
          .trimRight(),
  ];
}

LaidOutDocument _layout(List<WmlInline> inlines) =>
    WordLayoutEngine(font: null, measure: (_, _, _) => 10).layout(
      WmlDocument(
        sections: [
          WmlSection(
            pageSize: const WmlPageSize(width: 240, height: 600),
            margins: const WmlPageMargins(
              left: 20,
              right: 20,
              top: 20,
              bottom: 20,
            ),
            blocks: [WmlParagraph(inlines: inlines)],
          ),
        ],
      ),
    );

WmlRun _picture(double width) => WmlRun(
  text: '\uFFFC',
  inlineVisual: WmlVisual(
    visual: OfficeVisual(
      kind: OfficeVisualKind.picture,
      imageBytes: PngBytes.studioCard(width: 8, height: 8),
      width: width,
      height: 40,
    ),
  ),
);

void main() {
  test('texts without spaces have lines', () {
    expect(_lines('汉字文本没有空格', 3), ['汉字文', '本没有', '空格']);
    // Punctuation neither begins nor ends a line that it should not.
    expect(_lines('汉字文，本没有', 3), ['汉字', '文，本', '没有']);
    expect(_lines('汉字「文本」', 3), ['汉字', '「文', '本」']);
    expect(_lines('カタカナー', 4), ['カタカ', 'ナー']);
    expect(_lines('汉Word字', 5), ['汉Word', '字']);
  });

  test('lines end after dashes between words', () {
    expect(_lines('one—two–three', 5), ['one—', 'two–', 'three']);
    // A dash that begins a speech stays with it, and so does punctuation.
    expect(_lines('ab —cdef', 5), ['ab', '—cdef']);
    expect(_lines('ab–, cde', 4), ['ab–,', 'cde']);
  });

  test('pictures next to each other go on in the next line', () {
    final page = _layout([for (var i = 0; i < 5; i++) _picture(80)]).pages[0];
    final places = [for (final frame in page.frames) (frame.x, frame.y)];
    expect(places.map((place) => place.$1), [20, 100, 20, 100, 20]);
    expect(places.map((place) => place.$2).toSet(), hasLength(3));
  });

  test('a picture stays with the brackets around it', () {
    expect(_lines('abc (\uFFFC) de', 6), ['abc', '(\uFFFC) de']);
    expect(_lines('abcd\uFFFC, de', 5), ['abcd', '\uFFFC, de']);
  });

  test('words wider than a line are split, and others are not', () {
    final lines = _layout([
      WmlRun(text: 'Short ${'x' * 45} end'),
    ]).pages.single.lines;
    expect(lines.map((line) => line.text.trim()), [
      'Short',
      'x' * 20,
      'x' * 20,
      '${'x' * 5} end',
    ]);
  });
}
