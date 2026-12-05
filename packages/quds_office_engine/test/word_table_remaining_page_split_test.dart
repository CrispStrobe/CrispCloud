import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

WmlParagraph _paragraph(String text, {double lineHeight = 18}) => WmlParagraph(
  properties: WmlParagraphProps(
    spacingBefore: 0,
    spacingAfter: 0,
    lineSpacingRule: WmlLineSpacingRule.exact,
    lineSpacing: lineHeight,
  ),
  inlines: [WmlRun(text: text)],
);

WmlTable _table(WmlDocument document) =>
    document.sections.single.blocks.whereType<WmlTable>().single;

WmlParagraph _body(WmlDocument document) =>
    _table(document).rows[2].cells.first.blocks.single as WmlParagraph;

WmlDocument _fixture({
  bool cannotSplit = false,
  bool merge = false,
  bool note = false,
}) {
  final long = _paragraph(_allLines.join(' '));
  if (note) long.inlines.add(WmlRun(text: '1', noteRefId: 1));
  final table = WmlTable(
    grid: [110, 75],
    properties: WmlTableProps(cellMargin: 2),
    rows: [
      WmlTableRow(
        repeatHeader: true,
        height: 26,
        heightIsExact: true,
        cells: [
          WmlTableCell(blocks: [_paragraph('InvoiceHeading')]),
          WmlTableCell(blocks: [_paragraph('Units')]),
        ],
      ),
      WmlTableRow(
        height: 30,
        heightIsExact: true,
        cells: [
          WmlTableCell(blocks: [_paragraph('InvoiceFirst')]),
          WmlTableCell(blocks: [_paragraph('Seven')]),
        ],
      ),
      WmlTableRow(
        cantSplit: cannotSplit,
        cells: [
          WmlTableCell(
            vMerge: merge ? WmlVMerge.restart : WmlVMerge.none,
            fillColor: 'F1DFC0',
            blocks: [long],
          ),
          WmlTableCell(blocks: [_paragraph('Peer')]),
        ],
      ),
      if (merge)
        WmlTableRow(
          height: 26,
          heightIsExact: true,
          cells: [
            WmlTableCell(
              vMerge: WmlVMerge.cont,
              blocks: [_paragraph('CoveredContent')],
            ),
            WmlTableCell(blocks: [_paragraph('After')]),
          ],
        ),
    ],
  );
  return WmlDocument(
    sections: [
      WmlSection(
        pageSize: const WmlPageSize(width: 240, height: 218),
        margins: const WmlPageMargins(left: 24, right: 24, top: 24, bottom: 24),
        blocks: [
          _paragraph('PrefaceOne', lineHeight: 22),
          _paragraph('PrefaceTwo', lineHeight: 22),
          table,
          _paragraph('InvoiceAfter'),
        ],
      ),
    ],
    footnotes: [
      if (note)
        WmlNote(
          id: 1,
          endnote: false,
          addReference: false,
          blocks: [_paragraph('LateFootnote')],
        ),
    ],
  );
}

List<List<String>> _bodyPages(LaidOutDocument layout, WmlParagraph body) => [
  for (final page in layout.pages)
    [
      for (final line in page.lines)
        if (identical(line.sourceParagraph, body)) line.text,
    ],
];

List<String> get _allLines => [
  for (var index = 1; index <= 7; index++) 'BreakLine$index',
];

void main() {
  test(
    'a splittable row uses the current page and continues without overflow',
    () async {
      final original = _fixture();
      final docx = WordSerializer().writeBytes(original);
      final odt = OdtDocumentWriter.writeBytes(original);
      for (final document in [
        original,
        WordDeserializer().readBytes(docx),
        await OdtDocumentReader.readBytes(odt),
      ]) {
        final layout = WordLayoutEngine(font: null).layout(document);
        final body = _bodyPages(layout, _body(document));
        expect(body.first, ['BreakLine1', 'BreakLine2', 'BreakLine3']);
        expect(body[1], _allLines.skip(3));
        expect(body.expand((page) => page), _allLines);
        expect(layout.pages[1].lines.first.isRepeatedTableHeader, isTrue);
        for (final page in layout.pages) {
          expect(
            page.lines.every((line) => line.y + line.height <= 194.01),
            isTrue,
          );
          expect(
            page.frames
                .where((box) => box.table != null)
                .every((box) => box.y + box.height <= 194.01),
            isTrue,
          );
        }
      }
      if (Platform.environment['CRISP_WRITER_REMAINING_ROW_FIXTURE']
          case final prefix?) {
        final font = SfntFont.parse(
          File(
            '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
          ).readAsBytesSync(),
        );
        File(
          '$prefix-crisp.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(original, font: font));
        File('$prefix.docx').writeAsBytesSync(docx);
        File('$prefix.odt').writeAsBytesSync(odt);
        File('$prefix-kept.docx').writeAsBytesSync(
          WordSerializer().writeBytes(_fixture(cannotSplit: true)),
        );
        File('$prefix-kept.odt').writeAsBytesSync(
          OdtDocumentWriter.writeBytes(_fixture(cannotSplit: true)),
        );
      }
    },
  );

  test('a splittable row respects Keep lines together on its paragraph', () {
    final document = _fixture();
    final paragraph = _body(document)..properties.keepTogether = true;
    final layout = WordLayoutEngine(font: null).layout(document);
    final body = _bodyPages(layout, paragraph);
    expect(body.first, isEmpty);
    expect(body[1], _allLines);
    expect(layout.pages[1].lines.first.isRepeatedTableHeader, isTrue);
  });

  test(
    'continuation starts underneath the active even-page running header',
    () {
      final document = _fixture();
      final section = document.sections.single..differentOddEven = true;
      section.evenHeader.addAll([
        for (var index = 1; index <= 3; index++)
          _paragraph('RunningHeader$index', lineHeight: 18),
      ]);
      final layout = WordLayoutEngine(font: null).layout(document);
      final second = layout.pages[1];
      final headerBottom = second.header.last.y + second.header.last.height;
      final repeated = second.frames.where((box) => box.isRepeatedTableHeader);
      expect(repeated, isNotEmpty);
      expect(repeated.every((box) => box.y >= headerBottom - .01), isTrue);
      expect(
        _bodyPages(layout, _body(document)).expand((page) => page),
        _allLines,
      );
    },
  );

  test(
    'a fitting keep-together row starts intact below the repeated heading',
    () {
      final document = _fixture(cannotSplit: true);
      final layout = WordLayoutEngine(font: null).layout(document);
      final body = _bodyPages(layout, _body(document));
      expect(body.first, isEmpty);
      expect(body[1], _allLines);
      expect(layout.pages[1].lines.first.isRepeatedTableHeader, isTrue);
    },
  );

  test(
    'a split merged row has one owner and a late footnote starts with its anchor',
    () {
      final document = _fixture(merge: true, note: true);
      final table = _table(document);
      final layout = WordLayoutEngine(font: null).layout(document);
      final body = _bodyPages(layout, _body(document));
      expect(body.first, isNotEmpty);
      expect(body[1], isNotEmpty);
      final ownerIndex = document.paragraphs.toList().indexOf(_body(document));
      for (final page in layout.pages.take(2)) {
        final frame = page.frames.singleWhere(
          (box) =>
              identical(box.table, table) &&
              box.tableRow == 2 &&
              box.tableCol == 0 &&
              box.height > 0,
        );
        expect(frame.paragraphIndex, ownerIndex);
        expect(frame.fillColor, 'F1DFC0');
        expect(frame.y + frame.height, lessThanOrEqualTo(194.01));
      }
      final all = layout.pages
          .expand((page) => page.lines)
          .map((line) => line.text)
          .toList();
      expect(all.where((text) => text == 'Peer'), hasLength(1));
      expect(all.where((text) => text == 'After'), hasLength(1));
      expect(all, isNot(contains('CoveredContent')));
      expect(layout.pages.first.notes, isEmpty);
      expect(
        layout.pages[1].notes.map((line) => line.text),
        contains('LateFootnote'),
      );
    },
  );
}
