import 'dart:convert';
import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _sample = 'Fitted text occupies a single line';

WmlParagraph _paragraph(String text) =>
    WmlParagraph(inlines: [WmlRun(text: text)]);

WmlDocument _document(WmlTableCell cell) => WmlDocument(
  sections: [
    WmlSection(
      pageSize: const WmlPageSize(width: 240, height: 260),
      margins: const WmlPageMargins(left: 24, top: 24, right: 24, bottom: 24),
      blocks: [
        WmlTable(
          grid: [86],
          rows: [
            WmlTableRow(cells: [cell]),
          ],
        ),
      ],
    ),
  ],
);

List<LaidOutLine> _lines(LaidOutDocument document, WmlParagraph paragraph) => [
  for (final page in document.pages)
    for (final line in page.lines)
      if (identical(line.sourceParagraph, paragraph)) line,
];

void main() {
  test(
    'only the first cell paragraph fits, preserving explicit line breaks',
    () {
      final first = _paragraph('$_sample\nShort');
      final second = _paragraph(_sample);
      final cell = WmlTableCell(blocks: [first, second], nativeFitText: 'off');
      final document = _document(cell);
      final engine = WordLayoutEngine(font: null, measure: (_, _, _) => 5);
      final before = engine.layout(document);
      final wrapped = _lines(before, first);
      expect(wrapped.length, greaterThan(2));
      expect(wrapped.map((line) => line.horizontalScale), everyElement(1));

      cell.nativeFitText = 'on';
      final fitted = engine.layout(document);
      final fittedLines = _lines(fitted, first);
      expect(fittedLines.map((line) => line.text), [_sample, 'Short']);
      final [long, short] = fittedLines;
      expect(long.horizontalScale, inExclusiveRange(0, 1));
      expect(long.width, closeTo(long.boxWidth, 0.001));
      expect(
        long.glyphs.first.advance,
        closeTo(5 * long.horizontalScale, 0.001),
      );
      expect(long.glyphs.first.fontSize, wrapped.first.glyphs.first.fontSize);
      expect(long.glyphs.last.logicalEnd, _sample.length);
      expect(
        long.glyphs.last.x + long.glyphs.last.advance,
        closeTo(long.boxX + long.boxWidth, 0.001),
      );
      expect(short.horizontalScale, 1);
      expect(short.text, 'Short');
      expect(_lines(fitted, second), hasLength(_lines(before, second).length));
      expect(
        _lines(fitted, second).map((line) => line.horizontalScale),
        everyElement(1),
      );
      expect(
        fitted.pages.single.frames.single.height,
        closeTo(
          before.pages.single.frames.single.height -
              (wrapped.length - 2) * wrapped.first.height,
          0.001,
        ),
      );

      cell.padding = (left: 40, right: 40, top: null, bottom: null);
      final narrowLine = _lines(engine.layout(document), first).first;
      expect(narrowLine.boxWidth, 6);
      expect(narrowLine.width, closeTo(6, 0.001));
    },
  );

  test('DOCX and PDF preserve fitted text', () {
    final document = _document(
      WmlTableCell(blocks: [_paragraph(_sample)], nativeFitText: 'true'),
    );
    final docx = WordSerializer().writeBytes(document);
    final reopened = WordDeserializer().readBytes(docx);
    final table = reopened.sections.single.blocks.whereType<WmlTable>().single;
    final cell = table.rows.single.cells.single;
    expect(cell.nativeFitText, 'true');
    expect(cell.fitsText, isTrue);
    expect((cell.blocks.single as WmlParagraph).text, _sample);
    final font = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = OfficePdfExport.word(reopened, font: font);
    final file = PdfFile.open(pdf);
    final content = latin1.decode(
      PdfPageIo.pageContent(file.store, file.pageDict(0)),
    );
    final matrices = RegExp(
      r'^([\d.]+) 0 0 -1 [\d.]+ [\d.]+ Tm$',
      multiLine: true,
    ).allMatches(content);
    expect(matrices, isNotEmpty);
    expect(
      matrices.map((matrix) => double.parse(matrix[1]!)),
      everyElement(inExclusiveRange(0, 1)),
    );
    expect(
      PdfExtract.documentText(file).replaceAll(RegExp(r'\s+'), ' ').trim(),
      _sample,
    );
    if (Platform.environment['CRISP_WRITER_FIT_TEXT_FIXTURE_DIR']
        case final directory?) {
      File('$directory/fit.docx').writeAsBytesSync(docx);
      File('$directory/crisp-fit.pdf').writeAsBytesSync(pdf);
    }
  });
}
