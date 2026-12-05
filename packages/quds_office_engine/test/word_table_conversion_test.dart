import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

WmlTable _table() => WmlTable(
  grid: [70, 70],
  rows: [
    WmlTableRow(
      cells: [
        WmlTableCell(
          blocks: [
            WmlParagraph(
              properties: WmlParagraphProps(rightToLeft: true),
              inlines: [
                WmlRun(text: 'Name', properties: WmlRunProps(bold: true)),
              ],
            ),
          ],
        ),
        WordTable.emptyCell(),
      ],
    ),
    WmlTableRow(
      cells: [
        WordTable.emptyCell(),
        WmlTableCell(
          blocks: [
            WmlParagraph(inlines: [WmlRun(text: 'Zürich')]),
          ],
        ),
      ],
    ),
  ],
);

void main() {
  test(
    'text conversion pads ragged rows and keeps formatting across delimiters',
    () {
      final paragraph = WmlParagraph(
        inlines: [
          WmlRun(text: 'A|', properties: WmlRunProps(bold: true)),
          WmlRun(text: 'B||', properties: WmlRunProps(italic: true)),
          WmlRun(text: 'C'),
        ],
      );
      final short = WmlParagraph(inlines: [WmlRun(text: 'D')]);
      final table = WordTable.fromText(
        [paragraph, short],
        width: 400,
        separator: '|',
      )!;
      final contents = table.rows.map(
        (row) => row.cells.map((cell) => cell.blocks.single as WmlParagraph),
      );
      expect(contents.map((row) => row.map((cell) => cell.text)), [
        ['A', 'B', '', 'C'],
        ['D', '', '', ''],
      ]);
      expect(
        (contents.first.first.inlines.single as WmlRun).properties.bold,
        isTrue,
      );
      expect(
        (contents.first.elementAt(1).inlines.single as WmlRun)
            .properties
            .italic,
        isTrue,
      );
      expect(table.grid, [100, 100, 100, 100]);
      expect(paragraph.text, 'A|B||C');
      expect(WordTable.fromText([paragraph, short], width: 400)!.grid, [400]);
    },
  );

  test('table conversion keeps empty cells and rich text in logical order', () {
    final table = _table();
    final rows = WordTable.toText(table, separator: '\t')!;
    expect(rows.map((row) => row.text), ['Name\t', '\tZürich']);
    expect((rows.first.inlines.first as WmlRun).properties.bold, isTrue);
    expect(rows.first.properties.rightToLeft, isTrue);
    (rows.first.inlines.first as WmlRun).text = 'Changed';
    final paragraphs = WordTable.toText(table)!;
    expect(paragraphs.map((row) => row.text), ['Name', '', '', 'Zürich']);
    expect(WordTable.toText(table, separator: '|')!.last.text, '|Zürich');
    expect(WordTable.toText(table, separator: '||'), isNull);
    expect(WordTable.toText(table, separator: '\n'), isNull);
  });

  test('table conversion refuses unsupported geometry and anchors', () {
    final table = _table();
    final cell = table.rows.first.cells.first;
    cell.gridSpan = 2;
    expect(WordTable.toText(table), isNull);
    cell.gridSpan = 1;
    cell.vMerge = WmlVMerge.cont;
    expect(WordTable.toText(table), isNull);
    cell.vMerge = WmlVMerge.none;
    (cell.blocks.single as WmlParagraph).properties.bookmarkName = 'Keep';
    expect(WordTable.toText(table), isNull);
    (cell.blocks.single as WmlParagraph).properties.bookmarkName = null;
    cell.blocks.add(WmlParagraph());
    expect(WordTable.toText(table), isNull);
  });
}
