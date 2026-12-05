import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

WmlTableCell _cell(String text, {int span = 1}) => WmlTableCell(
  gridSpan: span,
  blocks: [
    WmlParagraph(inlines: [WmlRun(text: text)]),
  ],
);

WmlTable _table(List<List<String>> rows) => WmlTable(
  grid: List.filled(rows.first.length, 96),
  rows: [
    for (final row in rows)
      WmlTableRow(cells: row.map((v) => _cell(v)).toList()),
  ],
);

List<WmlTableRow> _sort(
  WmlTable table,
  List<WordTableSortKey> keys, {
  int head = 0,
  String locale = 'en',
  bool matchCase = false,
}) => WordTable.sortedRowGroups(
  table,
  keys,
  headerRows: head,
  locale: locale,
  caseSensitive: matchCase,
)!.expand((rows) => rows).toList();

void main() {
  const number = (column: 0, kind: WordTableSortKind.number, descending: false);
  const text = (column: 0, kind: WordTableSortKind.text, descending: false);

  test(
    'stable keys preserve ties and keep blanks last in either direction',
    () {
      final table = _table([
        ['Header', 'Quantity', 'Batch'],
        ['beige', '2', 'a'],
        ['Amber', '2', 'b'],
        ['amber', '10', 'a'],
        ['Amber', '2', 'a'],
        ['', '4', 'a'],
      ]);
      final rows = table.rows;
      final byQuantity = (
        column: 1,
        kind: WordTableSortKind.number,
        descending: true,
      );
      expect(_sort(table, [text, byQuantity], head: 1), [
        rows[3],
        rows[2],
        rows[4],
        rows[1],
        rows[5],
      ]);
      const byBatch = (
        column: 2,
        kind: WordTableSortKind.text,
        descending: false,
      );
      expect(_sort(table, [text, byQuantity, byBatch], head: 1), [
        rows[3],
        rows[4],
        rows[2],
        rows[1],
        rows[5],
      ]);
      const reverse = (
        column: 0,
        kind: WordTableSortKind.text,
        descending: true,
      );
      expect(_sort(table, [reverse], head: 1), [
        rows[1],
        rows[2],
        rows[3],
        rows[4],
        rows[5],
      ]);
      expect(_sort(table, [text], head: 1, matchCase: true), [
        rows[2],
        rows[4],
        rows[3],
        rows[1],
        rows[5],
      ]);
      expect(rows.first.cells.first.blocks.single, isA<WmlParagraph>());
    },
  );

  test(
    'locale numbers are exact and malformed and empty keys follow numbers',
    () {
      final table = _table([
        ['NaN'],
        ['1.000,25'],
        ['−2,5'],
        ['9007199254740993,01'],
        [''],
        ['9007199254740993'],
        ['10.0,1'],
        [',5'],
        ['-0'],
        ['0,00'],
      ]);
      final rows = table.rows;
      expect(_sort(table, [number], locale: 'de'), [
        rows[2],
        rows[8],
        rows[9],
        rows[7],
        rows[1],
        rows[5],
        rows[3],
        rows[0],
        rows[6],
        rows[4],
      ]);
      final arabic = _table([
        ['١٢٫٥'],
        ['١٢'],
        ['٣'],
      ]);
      expect(_sort(arabic, [number], locale: 'ar_EG'), [
        arabic.rows[2],
        arabic.rows[1],
        arabic.rows[0],
      ]);
    },
  );

  test(
    'sort resolves logical columns under spans and moves merged rows together',
    () {
      final table = _table([
        ['Code', 'Price'],
        ['Z', '10'],
        ['Z2', ''],
        ['A', '2'],
      ]);
      final rows = table.rows;
      rows[0].repeatHeader = true;
      rows[1].cells = [_cell('10', span: 2)..vMerge = WmlVMerge.restart];
      rows[2].cells = [_cell('', span: 2)..vMerge = WmlVMerge.cont];
      const price = (
        column: 1,
        kind: WordTableSortKind.number,
        descending: false,
      );
      expect(_sort(table, [price], head: 1), [rows[3], rows[1], rows[2]]);
      expect(WordTable.sortedRowGroups(table, [price], headerRows: 0), isNull);
      expect(WordTable.sortedRowGroups(table, [price], headerRows: 2), isNull);
      expect(WordTable.sortedRowGroups(table, [price], headerRows: 4), isNull);
      expect(rows[1].cells.single.vMerge, WmlVMerge.restart);
    },
  );
}
