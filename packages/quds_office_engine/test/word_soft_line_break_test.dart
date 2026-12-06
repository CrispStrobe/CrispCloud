import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

WmlParagraph _paragraph() => WmlParagraph(
  inlines: [
    WmlBreak(WmlBreakType.textWrapping),
    WmlRun(text: 'FirstLine'),
    WmlBreak(WmlBreakType.textWrapping),
    WmlBreak(WmlBreakType.textWrapping),
    WmlRun(text: 'SecondLine'),
    WmlBreak(WmlBreakType.textWrapping),
  ],
);

void _expectLines(WmlDocument document) {
  final layout = WordLayoutEngine(font: null).layout(document);
  for (var index = 0; index < 2; index++) {
    final paragraph = document.paragraphs.elementAt(index);
    expect(paragraph.text, '\nFirstLine\n\nSecondLine\n');
    final lines = layout.bodyLinesOf(index).map((location) => location.line);
    expect(
      lines.map(
        (line) => String.fromCharCodes(
          line.glyphs.map((cluster) => cluster.glyph.codePoint),
        ),
      ),
      ['', 'FirstLine', '', 'SecondLine', ''],
    );
    expect(lines.map((line) => line.emptyCaretOffset), [0, null, 11, null, 23]);
    expect(lines.map((line) => line.isParagraphStart), [
      true,
      false,
      false,
      false,
      false,
    ]);
    expect(
      lines.every((line) => identical(line.sourceParagraph, paragraph)),
      isTrue,
    );
  }
}

void main() {
  test(
    'manual line breaks in body and table cells survive native round trips',
    () async {
      final source = WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              _paragraph(),
              WmlTable(
                grid: [250],
                rows: [
                  WmlTableRow(
                    cells: [
                      WmlTableCell(blocks: [_paragraph()]),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      expect(source.paragraphs, hasLength(2));
      _expectLines(source);
      final docx = WordSerializer().writeBytes(source);
      final odt = OdtDocumentWriter.writeBytes(source);
      _expectLines(WordDeserializer().readBytes(docx));
      _expectLines(await OdtDocumentReader.readBytes(odt));

      final fixtureDirectory =
          Platform.environment['CRISP_WRITER_SOFT_BREAK_FIXTURE'];
      if (fixtureDirectory != null) {
        final font = SfntFont.parse(
          File(
            '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
          ).readAsBytesSync(),
        );
        File('$fixtureDirectory/soft-break.docx').writeAsBytesSync(docx);
        File('$fixtureDirectory/soft-break.odt').writeAsBytesSync(odt);
        File(
          '$fixtureDirectory/crisp.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(source, font: font));
      }
    },
  );

  test(
    'DOCX run breaks retain formatting and legacy paragraph breaks have offsets',
    () {
      final package = OpcPackage.create(OpcPackageKind.word);
      package
          .getPart('/word/document.xml')!
          .writeText(
            '<w:document xmlns:w="${OfficeNamespaces.w}"><w:body>'
            '<w:p><w:r><w:rPr><w:b/></w:rPr><w:t>A</w:t><w:br/>'
            '<w:t>B</w:t><w:cr/><w:t>C</w:t></w:r><w:br/>'
            '<w:r><w:t>D</w:t></w:r><w:cr/><w:r><w:t>E</w:t></w:r></w:p>'
            '<w:sectPr/></w:body></w:document>',
          );
      var document = WordDeserializer().read(package);
      for (var i = 0; i < 2; i++) {
        final paragraph = document.paragraphs.single;
        expect(paragraph.text, 'A\nB\nC\nD\nE');
        expect(
          paragraph.inlines.whereType<WmlRun>().first.properties.bold,
          isTrue,
        );
        document = WordDeserializer().readBytes(
          WordSerializer().writeBytes(document),
        );
      }
    },
  );
}
