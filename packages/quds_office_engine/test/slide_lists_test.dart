import 'dart:convert';
import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

PmlTextParagraph _point(
  String text, {
  String? type,
  int startAt = 1,
  int level = 0,
  String? bullet,
  bool rightToLeft = false,
}) => PmlTextParagraph(
  runs: [PmlTextRun(text: text, fontSizePt: 20)],
  level: level,
  bullet: bullet,
  numbering: type == null ? null : PmlNumbering(type, startAt: startAt),
  marginLeftPt: rightToLeft ? 0 : 30,
  marginRightPt: rightToLeft ? 30 : 0,
  indentPt: -30,
  rightToLeft: rightToLeft,
);

/// The letters of a page with their places, as `(x, y, text)`.
List<(double, double, String)> _letters(List<PmlTextParagraph> paragraphs) {
  final shape = PmlShape(
    id: 2,
    name: 'List',
    fillColor: '',
    text: paragraphs.map((p) => p.runs.map((r) => r.text).join()).join('\n'),
    transform: const PmlTransform(
      x: 100 * 12700,
      y: 100 * 12700,
      cx: 300 * 12700,
      cy: 200 * 12700,
    ),
    richText: paragraphs,
  );
  final page = _page(shape);
  return [
    for (final match in RegExp(
      r'1 0 0 -1 (\S+) (\S+) Tm\n\((.*?)\) Tj',
    ).allMatches(page))
      (double.parse(match[1]!), double.parse(match[2]!), match[3]!),
  ];
}

String _page(PmlShape shape) {
  final bytes = OfficePdfExport.presentation(
    PmlPresentation(
      slides: [
        PmlSlide(id: 256, shapes: [shape]),
      ],
    ),
  );
  final text = latin1.decode(bytes);
  expect(text, contains('/BaseFont /Helvetica/Encoding /WinAnsiEncoding'));
  for (final match in RegExp('stream\n').allMatches(text)) {
    if (text.startsWith('end', match.start - 3)) continue;
    final end = text.indexOf('endstream', match.end);
    try {
      final page = latin1.decode(zlib.decode(bytes.sublist(match.end, end)));
      if (page.contains(' Tm')) return page;
    } on FormatException {
      continue;
    }
  }
  return '';
}

void main() {
  test('kinds of numbers', () {
    for (final (type, number, label) in [
      ('arabicPeriod', 12, '12.'),
      ('arabicPlain', 3, '3'),
      ('arabicParenBoth', 3, '(3)'),
      ('alphaLcParenR', 28, 'ab)'),
      ('alphaUcPeriod', 26, 'Z.'),
      ('romanUcPeriod', 1994, 'MCMXCIV.'),
      ('romanLcParenBoth', 4, '(iv)'),
      ('arabicDbPlain', 10, '１０'),
      ('circleNumDbPlain', 2, '②'),
      ('circleNumWdBlackPlain', 11, '⓫'),
      ('circleNumDbPlain', 21, '21'),
      ('ea1ChsPeriod', 20, '二十.'),
      ('ea1JpnKorPlain', 11, '十一'),
      ('hebrew2Minus', 11, 'כ-'),
      ('arabic1Minus', 3, 'ت-'),
      ('arabic2Minus', 3, 'ج-'),
      ('thaiNumParenR', 25, '๒๕)'),
      ('hindiNumPeriod', 1, '१.'),
      ('somethingNew', 7, '7'),
      ('romanUcPeriod', 0, '0.'),
    ]) {
      expect(PmlNumbering(type).label(number), label, reason: type);
    }
  });

  test('numbers go on over deeper points, and begin again after others', () {
    expect(
      PmlNumbering.markersOf([
        _point('one', type: 'arabicPeriod'),
        _point('deeper', type: 'alphaLcParenR', level: 1),
        _point('deeper', type: 'alphaLcParenR', level: 1),
        _point('', type: 'arabicPeriod'),
        _point('two', type: 'arabicPeriod'),
        _point('deeper', type: 'alphaLcParenR', level: 1),
        _point('a dash', bullet: '–'),
        _point('one', type: 'arabicPeriod'),
        _point('five', type: 'arabicPeriod', startAt: 5),
        _point('six', type: 'arabicPeriod', startAt: 5),
        _point('nothing'),
      ]),
      ['1.', 'a)', 'b)', null, '2.', 'a)', '–', '1.', '5.', '6.', null],
    );
  });

  test('numbers are read from slides, also those of their layout', () {
    final paragraphs = parseSlideShapes(
      '<p:sld xmlns:p="${OfficeNamespaces.p}" xmlns:a="${OfficeNamespaces.a}">'
      '<p:cSld><p:spTree><p:sp><p:nvSpPr><p:cNvPr id="2" name="List"/>'
      '<p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr/>'
      '<p:txBody><a:bodyPr/><a:lstStyle><a:lvl1pPr><a:buAutoNum '
      'type="romanUcPeriod"/></a:lvl1pPr></a:lstStyle>'
      '<a:p><a:r><a:t>one</a:t></a:r></a:p>'
      '<a:p><a:pPr><a:buAutoNum type="arabicPeriod" startAt="3"/></a:pPr>'
      '<a:r><a:t>two</a:t></a:r></a:p>'
      '<a:p><a:pPr><a:buNone/></a:pPr><a:r><a:t>three</a:t></a:r></a:p>'
      '</p:txBody></p:sp></p:spTree></p:cSld></p:sld>',
    ).single.richText;
    expect(
      [for (final paragraph in paragraphs) paragraph.numbering],
      [
        const PmlNumbering('romanUcPeriod'),
        const PmlNumbering('arabicPeriod', startAt: 3),
        null,
      ],
    );
    expect(paragraphs[1].copy().numbering, paragraphs[1].numbering);
    expect(PmlNumbering.markersOf(paragraphs), ['I.', '3.', null]);
  });

  test('bullets of symbol fonts are letters that all fonts have', () {
    expect(PmlNumbering.symbol('§', 'Wingdings'), '▪');
    expect(PmlNumbering.symbol('\uF0FC', 'Wingdings'), '✓');
    expect(PmlNumbering.symbol('·', 'Symbol'), '•');
    expect(PmlNumbering.symbol('–', 'Arial'), isNull);
    expect(PmlNumbering.symbol('–', null), isNull);
  });

  test('PDF files have bullets and numbers before the text', () {
    final letters = _letters([
      _point('x', bullet: '•'),
      _point('y', type: 'arabicPeriod', startAt: 1000000),
      _point('z'),
    ]);
    // The box begins at 100, its text 7.2 after.
    expect(letters.first.$1, closeTo(107.2, .01));
    expect(letters.first.$3, r'\225');
    expect(letters[1], (letters[1].$1, letters.first.$2, 'x'));
    expect(letters[1].$1, closeTo(137.2, .01));
    final y = letters.indexWhere((letter) => letter.$3 == 'y');
    // A number that is too wide ends before the text.
    expect(letters[2].$3, '1');
    expect(letters[2].$1, lessThan(107));
    expect(letters[y - 1].$1 + 5, lessThan(letters[y].$1));
    // Without a number, the first line goes to where it would be.
    expect(letters.last.$3, 'z');
    expect(letters.last.$1, closeTo(107.2, .01));
  });

  test('from right to left, they are at the right side', () {
    final letters = _letters([
      _point('x', bullet: '•', rightToLeft: true),
      _point('y', rightToLeft: true),
    ]);
    // The text ends at 392.8.
    expect(letters.first.$1, inInclusiveRange(380, 392.8));
    final x = letters.firstWhere((letter) => letter.$3 == 'x');
    expect(x.$1 + 10, closeTo(362.8, .1));
    final y = letters.firstWhere((letter) => letter.$3 == 'y');
    expect(y.$1 + 10, closeTo(392.8, .1));
  });

  test('space between lines is in proportion to them, but not before all', () {
    PmlTextParagraph line(String text) => PmlTextParagraph(
      runs: [PmlTextRun(text: text, fontSizePt: 20)],
      spaceBeforeLineRatio: .5,
    );
    final spaced = _letters([line('x'), line('y')]);
    final dense = _letters([
      line('x')..spaceBeforeLineRatio = 0,
      line('y')..spaceBeforeLineRatio = 0,
    ]);
    expect(spaced.first.$2, dense.first.$2);
    expect(spaced.last.$2 - dense.last.$2, closeTo(12, .01));
  });

  test('lines and raised letters are in PDF files', () {
    PmlShape shape(PmlTextRun second) => PmlShape(
      id: 2,
      name: 'Text',
      fillColor: '',
      text: 'a b c',
      transform: const PmlTransform(cx: 300 * 12700, cy: 100 * 12700),
      richText: [
        PmlTextParagraph(
          runs: [
            PmlTextRun(text: 'a ', fontSizePt: 18),
            second..fontSizePt = 18,
          ],
        ),
      ],
    );
    int lines(String page) => RegExp(r' l\nS').allMatches(page).length;
    expect(lines(_page(shape(PmlTextRun(text: 'b c')))), 0);
    // Under b, the space and c.
    expect(lines(_page(shape(PmlTextRun(text: 'b c', underline: true)))), 3);
    expect(lines(_page(shape(PmlTextRun(text: 'bc', strike: true)))), 1);
    final raised = _page(shape(PmlTextRun(text: 'b', baseline: .3)));
    final places = [
      for (final match in RegExp(r'1 0 0 -1 \S+ (\S+) Tm').allMatches(raised))
        double.parse(match[1]!),
    ];
    expect(places.first - places.last, closeTo(5.4, .01));
    expect(raised, contains('/F2 12 Tf'));
  });
}
