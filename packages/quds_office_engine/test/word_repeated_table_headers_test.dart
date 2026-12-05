import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

WmlParagraph _paragraph(String text) => WmlParagraph(
  inlines: [WmlRun(text: text)],
  properties: WmlParagraphProps(spacingAfter: 0),
);

WmlTableRow _row(
  String text, {
  bool header = false,
  double? height = 26,
  WmlVMerge merge = WmlVMerge.none,
}) => WmlTableRow(
  repeatHeader: header,
  cantSplit: true,
  height: height,
  cells: [
    WmlTableCell(vMerge: merge, blocks: [_paragraph(text)]),
  ],
);

WmlDocument _document(List<WmlTableRow> rows, {bool preface = false}) =>
    WmlDocument(
      sections: [
        WmlSection(
          pageSize: const WmlPageSize(width: 240, height: 144),
          margins: const WmlPageMargins(
            top: 12,
            bottom: 12,
            left: 24,
            right: 24,
          ),
          blocks: [
            if (preface) ...[
              for (var i = 0; i < 6; i++) _paragraph('Preface line'),
            ],
            WmlTable(
              grid: [150],
              properties: WmlTableProps(cellMargin: 2),
              rows: rows,
            ),
          ],
        ),
      ],
    );

WmlTable _table(WmlDocument document) =>
    document.sections.single.blocks.whereType<WmlTable>().single;

SfntFont _font() => SfntFont.parse(
  File(
    '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
  ).readAsBytesSync(),
);

void main() {
  test('leading rows round-trip in DOCX, ODT and table clones', () async {
    final original = _document([
      _row('Invoice', header: true),
      _row('Description', header: true),
      _row('Body'),
      _row('Isolated', header: true),
    ]);
    final table = _table(original);
    final docx = WordSerializer().writeBytes(original);
    final restored = _table(WordDeserializer().readBytes(docx));
    expect(restored.rows.map((row) => row.repeatHeader), [
      true,
      true,
      false,
      true,
    ]);
    expect(WordTable.headerRowCount(restored), 2);
    expect((WmlClone.block(table) as WmlTable).rows.last.repeatHeader, isTrue);

    final odt = OdtDocumentWriter.writeEditableZoteroBytes(original);
    final content = OpcPackage.openBytes(
      odt,
    ).getPart('/content.xml')!.readText();
    expect(
      RegExp('<table:table-header-rows>').allMatches(content),
      hasLength(1),
    );
    final reopened = _table(await OdtDocumentReader.readBytes(odt));
    expect(reopened.rows.map((row) => row.repeatHeader), [
      true,
      true,
      false,
      false,
    ]);
    expect(WordTree.paragraphs([reopened]).map((p) => p.text), [
      'Invoice',
      'Description',
      'Body',
      'Isolated',
    ]);
  });

  test(
    'repeats on every continuation and keeps original paragraph identity',
    () {
      final document = _document([
        _row('Invoice', header: true),
        _row('Description', header: true),
        for (var n = 0; n < 9; n++) _row('Item ${n + 1}'),
      ]);
      final table = _table(document);
      final first = table.rows.first.cells.first.blocks.first;
      final font = _font();
      final layout = WordLayoutEngine(font: font).layout(document);
      expect(layout.pages.length, greaterThan(2));
      for (final (index, page) in layout.pages.indexed) {
        expect(page.lines.first.sourceParagraph, same(first));
        expect(page.lines.first.isRepeatedTableHeader, index > 0);
        expect(page.lines.first.pageIndex, page.index);
        expect(page.lines.take(2).map((line) => line.text), [
          'Invoice',
          'Description',
        ]);
        expect(page.frames.first.table, same(table));
        expect(page.frames.first.tableRow, 0);
        expect(page.frames.first.isRepeatedTableHeader, index > 0);
        expect(page.lines.any((line) => line.text.startsWith('Item')), isTrue);
      }
      expect(layout.bodyLinesOf(0), hasLength(1));
      final bytes = OfficePdfExport.word(document, font: font, laidOut: layout);
      final pdf = PdfFile.open(bytes);
      expect(pdf.pageCount, layout.pages.length);
      expect(
        RegExp('Invoice').allMatches(PdfExtract.documentText(pdf)),
        hasLength(pdf.pageCount),
      );
      expect(
        RegExp('Item').allMatches(PdfExtract.documentText(pdf)),
        hasLength(9),
      );

      if (Platform.environment['CRISP_WRITER_HEADER_FIXTURE']
          case final prefix?) {
        File(
          '$prefix.docx',
        ).writeAsBytesSync(WordSerializer().writeBytes(document));
        File('$prefix.odt').writeAsBytesSync(
          OdtDocumentWriter.writeEditableZoteroBytes(document),
        );
        File('$prefix.pdf').writeAsBytesSync(bytes);
      }
    },
  );

  test(
    'keeps a fitting header with the first body row and omits crowded repeats',
    () {
      final document = _document([
        _row('Heading', header: true),
        _row('First item'),
        _row('Full page row', height: 105),
        _row('Last item'),
      ], preface: true);
      final layout = WordLayoutEngine(font: _font()).layout(document);
      expect(
        layout.pages.first.lines.map((line) => line.text),
        isNot(contains('Heading')),
      );
      final full = layout.pages.singleWhere(
        (page) => page.lines.any((line) => line.text == 'Full page row'),
      );
      expect(full.lines.any((line) => line.isRepeatedTableHeader), isFalse);
      expect(layout.pages.last.lines.first.text, 'Heading');
      expect(layout.pages.last.lines.last.text, 'Last item');
    },
  );

  test('repeats on tall-row continuations without duplicating body text', () {
    final document = _document([
      _row('Heading', header: true),
      _row(List.filled(125, 'cell text').join(' '), height: null),
    ]);
    final layout = WordLayoutEngine(font: _font()).layout(document);
    expect(layout.pages.length, greaterThan(2));
    for (final page in layout.pages.skip(1)) {
      expect(page.lines.first.text, 'Heading');
      expect(page.lines.first.isRepeatedTableHeader, isTrue);
      expect(
        page.lines.skip(1).every((line) => line.paragraphIndex == 1),
        isTrue,
      );
    }
    final logical = layout
        .bodyLinesOf(1)
        .map((entry) => entry.line.text)
        .join();
    expect(RegExp('cell').allMatches(logical), hasLength(125));
  });

  test(
    'merges inside headers repeat, and boundary-spanning merges stay intact',
    () {
      for (final crossing in [false, true]) {
        final document = _document([
          _row('Merged header', header: true, merge: WmlVMerge.restart),
          _row('', header: !crossing, merge: WmlVMerge.cont),
          for (var n = 0; n < 7; n++) _row('Body $n'),
        ]);
        final layout = WordLayoutEngine(font: _font()).layout(document);
        final copies = layout.pages[1].frames.where(
          (frame) => frame.isRepeatedTableHeader,
        );
        if (crossing) {
          expect(copies, isEmpty);
        } else {
          final visible = copies.singleWhere((frame) => frame.height > 0);
          expect(visible.height, 52);
          expect(visible.strokeTop, isTrue);
          expect(visible.strokeBottom, isTrue);
          expect(visible.tableRow, 0);
        }
      }
    },
  );
}
