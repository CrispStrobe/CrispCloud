import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _separator = (
  width: 2.0,
  color: 'C00000',
  heightPercent: 50.0,
  alignment: WmlColumnSeparatorAlignment.middle,
  stroke: WmlColumnSeparatorStroke.dashed,
);

WmlParagraph _p(String text, {bool page = false, bool column = false}) =>
    WmlParagraph(
      inlines: [WmlRun(text: text)],
      properties: WmlParagraphProps(
        pageBreakBefore: page,
        columnBreakBefore: column,
        spacingBefore: 0,
        spacingAfter: 0,
        lineSpacingRule: WmlLineSpacingRule.exact,
        lineSpacing: 18,
      ),
    );

WmlDocument _document() => WmlDocument(
  sections: [
    WmlSection(
      columnsFromPageStyle: true,
      columnCount: 2,
      columnSpace: 24,
      columnSep: true,
      columnSeparatorStyle: _separator,
      blocks: [
        _p('LeftOne'),
        _p('RightOne', column: true),
        _p('LeftTwo', page: true),
        _p('RightTwo', column: true),
      ],
    ),
  ],
);

void _expectLayout(WmlDocument document) {
  final section = document.sections.single;
  expect(section.columnsFromPageStyle, isTrue);
  expect(section.columnCount, 2);
  expect(section.columnSpace, closeTo(24, .1));
  final style = section.columnSeparatorStyle!;
  expect(style.stroke, _separator.stroke);
  expect(style.color, _separator.color);
  expect(style.width, closeTo(2, .08));
  expect(style.alignment, _separator.alignment);
  expect(style.heightPercent, 50);
  final pages = WordLayoutEngine(font: null).layout(document).pages;
  expect(pages.map((page) => page.lines.map((l) => l.text).toList()), [
    ['LeftOne', 'RightOne'],
    ['LeftTwo', 'RightTwo'],
  ]);
  for (final page in pages) {
    final rule = page.frames.singleWhere(
      (f) => f.kind == LaidOutBoxKind.columnSep,
    );
    expect(page.lines.first.x, section.columnOriginX(0));
    expect(page.lines.last.x, section.columnOriginX(1));
    expect(
      rule.y,
      closeTo(section.margins.top + section.contentHeight / 4, .01),
    );
    expect(rule.height, closeTo(section.contentHeight / 2, .01));
    expect(
      rule.x + rule.width / 2,
      closeTo(section.columnOriginX(1) - section.columnSpace / 2, .01),
    );
    expect(rule.columnSeparatorDash, _separator.stroke.dash);
  }
}

void main() {
  test('page layout columns and rules stay in the page style', () async {
    final original = _document();
    final bytes = OdtDocumentWriter.writeBytes(original);
    final package = OpcPackage.openBytes(bytes);
    expect(
      package.getPart('/content.xml')!.readText(),
      isNot(contains('<text:section ')),
    );
    expect(
      package.getPart('/styles.xml')!.readText(),
      contains('<style:columns fo:column-count="2" fo:column-gap="24.00pt">'),
    );
    final reopened = await OdtDocumentReader.readBytes(bytes);
    final reexported = await OdtDocumentReader.readBytes(
      OdtDocumentWriter.writeBytes(reopened),
    );
    for (final document in [original, reopened, reexported]) {
      _expectLayout(document);
    }
    final word = WordDeserializer().readBytes(
      WordSerializer().writeBytes(reopened),
    );
    expect(word.sections.single.columnCount, 2);
    expect(word.sections.single.columnSep, isTrue);

    if (Platform.environment['CRISP_WRITER_PAGE_COLUMN_FIXTURE']
        case final prefix?) {
      final font = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      File('$prefix.odt').writeAsBytesSync(bytes);
      File(
        '$prefix-crisp.pdf',
      ).writeAsBytesSync(OfficePdfExport.word(reopened, font: font));
    }
  });

  if (Platform.environment['CRISP_WRITER_PAGE_COLUMN_RESAVED']
      case final path?) {
    test('reopens explicit page columns resaved by LibreOffice', () async {
      final document = await OdtDocumentReader.readBytes(
        File(path).readAsBytesSync(),
      );
      _expectLayout(document);
    });
  }
}
