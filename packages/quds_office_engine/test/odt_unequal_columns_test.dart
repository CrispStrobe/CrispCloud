import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _columns = [
  (relativeWidth: 210, startIndent: 0.0, endIndent: 10.0),
  (relativeWidth: 130, startIndent: 8.0, endIndent: 10.0),
  (relativeWidth: 80, startIndent: 5.0, endIndent: 0.0),
];
const _origins = [30.0, 248.0, 375.0];
const _widths = [200.0, 112.0, 75.0];

WmlParagraph _p(String text, {bool newColumn = false}) => WmlParagraph(
  properties: WmlParagraphProps(
    columnBreakBefore: newColumn,
    lineSpacingRule: WmlLineSpacingRule.exact,
    lineSpacing: 18,
    spacingAfter: 0,
    spacingBefore: 0,
  ),
  inlines: [WmlRun(text: text)],
);

WmlDocument _document(List<WmlBlock> blocks, {bool pageStyle = false}) =>
    WmlDocument(
      sections: [
        WmlSection(
          pageSize: const WmlPageSize(width: 480, height: 156),
          margins: const WmlPageMargins(
            left: 30,
            right: 30,
            top: 24,
            bottom: 24,
          ),
          columnCount: 3,
          columnSpace: 16.5,
          textColumns: _columns,
          columnSep: true,
          columnsFromPageStyle: pageStyle,
          blocks: blocks,
        ),
      ],
    );

void _expectGeometry(WmlSection section) {
  expect(section.columnCount, 3);
  for (var index = 0; index < 3; index++) {
    expect(section.columnOriginX(index), closeTo(_origins[index], .1));
    expect(section.columnWidthAt(index), closeTo(_widths[index], .1));
  }
  expect(section.columnGapBefore(1), closeTo(18, .1));
  expect(section.columnGapBefore(2), closeTo(15, .1));
}

void main() {
  test(
    'a long paragraph rebreaks across narrower columns without losing text',
    () async {
      final words = [
        for (var index = 0; index < 100; index++)
          'Word${index.toString().padLeft(3, '0')}',
      ];
      final original = _document([_p(words.join(' '))]);
      final odt = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(original),
      );
      final word = WordDeserializer().readBytes(
        WordSerializer().writeBytes(odt),
      );
      for (final document in [original, odt, word]) {
        _expectGeometry(document.sections.single);
        final pages = WordLayoutEngine(font: null).layout(document).pages;
        final lines = pages.expand((page) => page.lines);
        expect(
          lines.expand((line) => line.text.trim().split(RegExp(r'\s+'))),
          words,
        );
        for (final line in lines) {
          final index = _origins.indexWhere(
            (origin) => (line.x - origin).abs() < .1,
          );
          expect(index, isNonNegative);
          expect(line.boxWidth, closeTo(_widths[index], .1));
          expect(line.width, lessThanOrEqualTo(_widths[index] + .1));
        }
        final first = pages.first.lines;
        expect(
          first.where((l) => l.x < 100).first.text.trim().split(' '),
          hasLength(greaterThan(2)),
        );
        expect(
          first.where((l) => l.x > 370).first.text.trim().split(' '),
          hasLength(1),
        );
      }
    },
  );

  test('keep lines together measures the next column at its own width', () {
    final paragraph = _p(
      'Together01 Together02 Together03 Together04 Together05 Together06',
    );
    paragraph.properties.keepTogether = true;
    final document = _document([
      for (var index = 0; index < 5; index++) _p('Intro'),
      paragraph,
    ]);
    final page = WordLayoutEngine(font: null).layout(document).pages.single;
    final lines = page.lines.where((line) => line.text.contains('Together'));
    expect(lines.length, greaterThan(1));
    expect(lines.map((line) => line.x), everyElement(_origins[1]));
  });

  test('widow control moves the opening line off the previous column', () {
    for (final enabled in [true, false]) {
      final paragraph = _p('Opening1\nOpening2\nOpening3\nOpening4');
      paragraph.properties.widowControl = enabled;
      final doc = _document([
        for (var index = 0; index < 5; index++) _p('Intro'),
        paragraph,
      ]);
      final lines = WordLayoutEngine(font: null)
          .layout(doc)
          .pages
          .single
          .lines
          .where((line) => identical(line.sourceParagraph, paragraph));
      expect(lines.map((line) => line.x), [
        if (!enabled) _origins[0],
        for (var i = 0; i < (enabled ? 4 : 3); i++) _origins[1],
      ]);
    }
  });

  test('opening and closing groups survive ODT and DOCX round trips', () async {
    for (final enabled in [true, false]) {
      final paragraph = _p('Closing1\nClosing2\nClosing3\nClosing4\nClosing5');
      paragraph.properties.widowControl = enabled;
      final doc = _document([
        _p('Intro1'),
        _p('Intro2'),
        paragraph,
      ], pageStyle: true);
      final odt = OdtDocumentWriter.writeBytes(doc);
      final docx = WordSerializer().writeBytes(doc);
      for (final document in [
        doc,
        await OdtDocumentReader.readBytes(odt),
        WordDeserializer().readBytes(docx),
      ]) {
        expect(document.paragraphs.last.properties.widowControl, enabled);
        final pages = WordLayoutEngine(font: null).layout(document).pages;
        final lines = pages.single.lines.where(
          (line) => line.text.startsWith('Closing'),
        );
        expect(lines.map((line) => line.text), [
          for (var index = 1; index <= 5; index++) 'Closing$index',
        ]);
        expect(lines.map((line) => line.x), [
          for (var index = 0; index < (enabled ? 3 : 4); index++) _origins[0],
          for (var index = 0; index < (enabled ? 2 : 1); index++) _origins[1],
        ]);
      }
      if (Platform.environment['CRISP_WRITER_COLUMN_WIDOW_FIXTURE']
          case final prefix?) {
        final stem = '$prefix-${enabled ? 'on' : 'off'}';
        final font = SfntFont.parse(
          File(
            '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
          ).readAsBytesSync(),
        );
        File('$stem.odt').writeAsBytesSync(odt);
        File('$stem.docx').writeAsBytesSync(docx);
        File(
          '$stem-crisp.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(doc, font: font));
      }
    }
  });

  test('a wider destination may need more than one line moved', () {
    final words = [for (var index = 1; index <= 8; index++) 'Word00$index'];
    final paragraph = _p(words.join(' '));
    final doc = _document([paragraph]);
    doc.sections.single.textColumns = const [
      (relativeWidth: 85, startIndent: 0.0, endIndent: 10.0),
      (relativeWidth: 200, startIndent: 0.0, endIndent: 0.0),
      (relativeWidth: 135, startIndent: 0.0, endIndent: 0.0),
    ];
    List<LaidOutLine> layout(bool enabled) {
      paragraph.properties.widowControl = enabled;
      return WordLayoutEngine(font: null).layout(doc).pages.single.lines;
    }

    final uncontrolled = layout(false);
    expect(uncontrolled.where((line) => line.x == 30), hasLength(6));
    expect(uncontrolled.where((line) => line.x == 115), hasLength(1));

    final controlled = layout(true);
    expect(
      controlled.where((line) => line.x == 30),
      hasLength(allOf(greaterThanOrEqualTo(2), lessThan(5))),
    );
    expect(controlled.where((line) => line.x == 115), hasLength(2));
    expect(
      controlled.expand((line) => line.text.trim().split(RegExp(r'\s+'))),
      words,
    );
  });

  test('a CRLF and final blank line stay with the next page fragment', () {
    final paragraph = _p('Closing1\r\nClosing2\r\nClosing3\r\nClosing4\r\n');
    paragraph.properties
      ..widowControl = true
      ..shadingFill = 'FFFF00';
    final doc = _document([
      _p('Start'),
      _p('Middle', newColumn: true),
      _p('Intro1', newColumn: true),
      _p('Intro2'),
      paragraph,
    ]);
    final pages = WordLayoutEngine(font: null).layout(doc).pages;
    expect(pages, hasLength(2));
    final lines = [
      for (final page in pages)
        page.lines.where((line) => identical(line.sourceParagraph, paragraph)),
    ];
    expect(lines[0].map((line) => line.text), [
      'Closing1',
      'Closing2',
      'Closing3',
    ]);
    expect(lines[1].map((line) => line.text), ['Closing4', '']);
    expect(lines[1].map((line) => line.x), everyElement(_origins[0]));
    expect(lines[1].last.emptyCaretOffset, paragraph.text.length);
    for (final (index, page) in pages.indexed) {
      final fragment = page.frames.singleWhere(
        (frame) => frame.kind == LaidOutBoxKind.paragraphShade,
      );
      expect(fragment.width, index == 0 ? 75 : 200);
      expect(fragment.height, index == 0 ? 54 : 36);
    }
  });

  test(
    'a continued table fits the narrowest column and repeats headings',
    () async {
      final words = [for (var index = 0; index < 14; index++) 'Row$index'];
      final table = WmlTable(
        grid: [150],
        rows: [
          WmlTableRow(
            repeatHeader: true,
            cells: [
              WmlTableCell(blocks: [_p('Header')]),
            ],
          ),
          WmlTableRow(
            cells: [
              WmlTableCell(blocks: [_p(words.join('\n'))]),
            ],
          ),
        ],
      );
      final source = _document([table]);
      final bytes = OdtDocumentWriter.writeBytes(source);
      final document = await OdtDocumentReader.readBytes(bytes);
      final pages = WordLayoutEngine(font: null).layout(document).pages;
      expect(
        pages
            .expand((p) => p.lines)
            .where((l) => l.text.startsWith('Row'))
            .map((l) => l.text),
        words,
      );
      expect(
        pages.first.lines
            .where((l) => l.isRepeatedTableHeader)
            .map((l) => l.text),
        ['Header', 'Header'],
      );
      expect(
        pages
            .expand((p) => p.frames)
            .where((f) => f.table != null)
            .every((f) => f.width <= 75.1),
        isTrue,
      );
    },
  );

  test(
    'ODT page and section scopes retain native geometry and rule positions',
    () async {
      for (final pageStyle in [false, true]) {
        final original = _document([
          _p('Wide'),
          _p('Middle', newColumn: true),
          _p('Narrow', newColumn: true),
        ], pageStyle: pageStyle);
        final bytes = OdtDocumentWriter.writeBytes(original);
        final reopened = await OdtDocumentReader.readBytes(bytes);
        final doc = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(reopened),
        );
        _expectGeometry(doc.sections.single);
        expect(doc.sections.single.columnsFromPageStyle, pageStyle);
        final page = WordLayoutEngine(font: null).layout(doc).pages.single;
        expect(page.lines.map((l) => l.x), _origins);
        final bars = page.frames.where(
          (f) => f.kind == LaidOutBoxKind.columnSep,
        );
        expect(bars.map((f) => f.x + f.width / 2), [239, 367.5]);
        final prefix =
            Platform.environment['CRISP_WRITER_UNEQUAL_COLUMN_FIXTURE'];
        if (pageStyle && prefix != null) {
          final font = SfntFont.parse(
            File(
              '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
            ).readAsBytesSync(),
          );
          File('$prefix.odt').writeAsBytesSync(bytes);
          File(
            '$prefix.docx',
          ).writeAsBytesSync(WordSerializer().writeBytes(doc));
          File(
            '$prefix-crisp.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(doc, font: font));
        }
      }
    },
  );

  if (Platform.environment['CRISP_WRITER_UNEQUAL_COLUMN_RESAVED']
      case final input?) {
    test('reopens unequal page columns from LibreOffice', () async {
      final doc = await OdtDocumentReader.readBytes(
        File(input).readAsBytesSync(),
      );
      _expectGeometry(doc.sections.single);
      final page = WordLayoutEngine(font: null).layout(doc).pages.single;
      expect(page.lines.map((l) => l.text), ['Wide', 'Middle', 'Narrow']);
    });
  }
}
