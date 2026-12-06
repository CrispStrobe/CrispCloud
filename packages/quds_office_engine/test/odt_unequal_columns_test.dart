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
