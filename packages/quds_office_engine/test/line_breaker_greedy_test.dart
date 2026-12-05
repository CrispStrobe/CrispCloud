import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

String textOf(BrokenLine line) =>
    String.fromCharCodes(line.glyphs.map((g) => g.codePoint));

void main() {
  test(
    'Word-style greedy wrapping consumes the longest fitting word prefix',
    () {
      final lines = LineBreaker.breakLines(
        text: 'aaaa bbb c dd eeee',
        maxWidth: 10,
        widthOf: (_) => 1,
        justify: false,
        balanceLines: false,
      );
      expect(lines.map(textOf), ['aaaa bbb c', 'dd eeee']);
    },
  );

  test('greedy fit can reserve a trailing separator at a soft break', () {
    final lines = LineBreaker.breakLines(
      text: 'abc def gh\nabc def  ',
      maxWidth: 7,
      widthOf: (_) => 1,
      justify: false,
      breakLongWords: true,
      fitTrailingSpaces: true,
    );
    expect(lines.map(textOf), ['abc', 'def gh', 'abc def']);
    expect(lines.map((line) => line.width), [3, 6, 7]);
  });

  test(
    'prepared and static greedy layout preserve hard breaks and space ownership',
    () {
      const source = 'ab- cd ef gh\nlast words here';
      final staticLines = LineBreaker.breakLines(
        text: source,
        maxWidth: 6,
        widthOf: (_) => 1,
        justify: false,
        balanceLines: false,
      );
      final prepared = LineBreaker.prepare(
        text: source,
        widthOf: (_) => 1,
        justify: false,
        balanceLines: false,
      );
      final actual = <BrokenLine>[];
      var offset = 0;
      while (offset < source.length) {
        final next = prepared.breakNext(start: offset, maxWidth: 6);
        expect(next.nextOffset, greaterThan(offset));
        actual.add(next.line);
        offset = next.nextOffset;
      }
      expect(actual.map(textOf), staticLines.map(textOf));
      expect(actual.every((line) => !textOf(line).startsWith(' ')), isTrue);
      expect(
        actual.map((line) => line.logicalStart),
        staticLines.map((line) => line.logicalStart),
      );
    },
  );

  test(
    'an oversized word stays intact unless grapheme breaking is requested',
    () {
      final intact = LineBreaker.breakLines(
        text: 'abcdefghij',
        maxWidth: 4,
        widthOf: (_) => 1,
        justify: false,
        balanceLines: false,
      );
      expect(intact, hasLength(1));
      expect(textOf(intact.single), 'abcdefghij');
      final split = LineBreaker.breakLines(
        text: 'abcdefghij',
        maxWidth: 4,
        widthOf: (_) => 1,
        justify: false,
        balanceLines: false,
        breakLongWords: true,
      );
      expect(split.map(textOf), ['abcd', 'efgh', 'ij']);
    },
  );

  test('the end of a split word shares a line with fitting text', () {
    const source = 'abcde / last';
    final lines = LineBreaker.breakLines(
      text: source,
      maxWidth: 4,
      widthOf: (_) => 1,
      justify: false,
      balanceLines: false,
      breakLongWords: true,
    );
    expect(lines.map(textOf), ['abcd', 'e /', 'last']);

    final prepared = LineBreaker.prepare(
      text: source,
      widthOf: (_) => 1,
      justify: false,
      balanceLines: false,
      breakLongWords: true,
    );
    final first = prepared.breakNext(start: 0, maxWidth: 4);
    final second = prepared.breakNext(start: first.nextOffset, maxWidth: 4);
    expect(textOf(second.line), 'e /');
    expect(second.nextOffset, source.indexOf('last'));
  });

  test('visible hyphens can use the wrap inset at a soft break', () {
    for (final measure in [null, (List<ShapedGlyph> glyphs) => glyphs]) {
      for (final separator in ['', ' ', '  ']) {
        final lines = LineBreaker.breakLines(
          text: 'aa bbb-${separator}cde\naa bbcc xyz',
          maxWidth: 6,
          widthOf: (_) => 1,
          justify: false,
          breakLongWords: true,
          hardHyphenOverhang: 1,
          measureLine: measure,
        );
        expect(lines.map(textOf), ['aa bbb-', 'cde', 'aa', 'bbcc', 'xyz']);
        expect(lines.first.width, 7);
        expect(lines.first.glyphs.last.isDiscretionaryHyphen, isFalse);
      }
    }
  });

  test('discretionary breaks retain hyphen ownership and width', () {
    final lines = LineBreaker.breakLines(
      text: 'ab\u00adcdef',
      maxWidth: 3,
      widthOf: (_) => 1,
      justify: false,
      balanceLines: false,
    );
    expect(textOf(lines.first), 'ab-');
    expect(lines.first.glyphs.last.isDiscretionaryHyphen, isTrue);
    expect(lines.first.glyphs.last.sourceLength, 1);
    expect(textOf(lines.last), 'cdef');
  });
}
