import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

SmlWorksheet _sheet(List<List<Object?>> rows) {
  final sheet = SmlWorkbook().firstSheet;
  for (final (r, row) in rows.indexed) {
    for (final (c, value) in row.indexed) {
      if (value == null) continue;
      final cell = sheet.cell(SmlCellRef(c, r));
      if (value is String && value.startsWith('=')) {
        cell.formula = value.substring(1);
      } else {
        cell.value = value;
      }
    }
  }
  return sheet;
}

List<String> _column(SmlWorksheet sheet, int col, int rows) => [
  for (var r = 0; r < rows; r++)
    sheet.cellOrNull(SmlCellRef(col, r))?.asString ?? '',
];

void main() {
  test('the first of equal rows stays and the others move up', () {
    final sheet = _sheet([
      ['Name', 'Ort'],
      ['Öl', 'Köln'],
      ['Ol', 'Köln'],
      ['ÖL', 'KÖLN'],
      [null, null],
      ['Rot', 'Bonn'],
      [null, null],
      ['Rot', 'Bonn'],
      ['Blau', 'Bonn'],
    ]);
    final range = SmlRange.parse('A1:B9');
    expect(SmlAnalysis.duplicateRows(sheet, range), [3, 7]);
    expect(SmlAnalysis.removeDuplicates(sheet, range), 2);
    expect(_column(sheet, 0, 9), [
      'Name', 'Öl', 'Ol', '', 'Rot', '', 'Blau', '', '', //
    ]);
    expect(SmlAnalysis.removeDuplicates(sheet, range), 0);
  });

  test('formulas go along with their rows', () {
    final sheet = _sheet([
      ['n', 'twice', 'fixed'],
      [3, '=A2*2', r'=$A$2'],
      [1, '=A3*2', r'=$A$2'],
      [2, '=A4*2', r'=$A$2'],
    ]);
    SmlAnalysis.sort(sheet, SmlRange.parse('A1:C4'), const [
      SmlSortKey(column: 0),
    ]);
    expect(
      [
        for (final ref in ['B2', 'B3', 'B4']) sheet.cellA1(ref).formula,
      ],
      ['A2*2', 'A3*2', 'A4*2'],
    );
    expect(sheet.cellA1('C4').formula, r'$A$2');
  });

  test('the values of a filter are in order', () {
    final sheet = _sheet([
      ['x'],
      for (final value in [10, 'Zebra', 2, 'Österreich', 'Ostern', null])
        [value],
    ]);
    expect(
      SmlAutoFilter(range: SmlRange.parse('A1:A7')).uniqueValues(sheet, 0),
      ['2', '10', 'Ostern', 'Österreich', 'Zebra'],
    );
  });

  test('the block around a cell', () {
    final sheet = _sheet([
      [null, null, null, null, null],
      [null, 'a', 'b', null, 'other'],
      [null, 1, null, null, null],
      [null, null, 3, null, null],
      [null, null, null, null, null],
      [null, 'below'],
    ]);
    final range = SmlAnalysis.region(sheet, SmlCellRef.parse('C3'));
    expect((range.start.a1, range.end.a1), ('B2', 'C4'));
    final empty = SmlAnalysis.region(sheet, SmlCellRef.parse('H9'));
    expect((empty.start.a1, empty.end.a1), ('H9', 'H9'));
  });

  test('a filter from a file can be changed', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    for (final (r, value) in ['x', 'One', 'Two', 'Three', 'Two'].indexed) {
      sheet.cell(SmlCellRef(0, r)).value = value;
    }
    sheet.autoFilter = SmlAutoFilter(range: SmlRange.parse('A1:A5'))
      ..hiddenValues[0] = {'Two'};
    final read = SheetDeserializer()
        .read(SheetSerializer().write(book))
        .firstSheet;
    final filter = read.autoFilter!;
    expect(filter.filters(0), isTrue);
    expect(filter.hiddenIn(read, 0), {'Two', ''}..remove(''));
    expect(read.rowHeightAt(2), 0);
    filter.hideValues(read, 0, {'One'});
    expect(
      [for (var r = 1; r < 5; r++) read.rowHeightAt(r) == 0],
      [true, false, false, false],
    );
    expect(filter.hiddenIn(read, 0), {'One'});
  });

  test('Backspace takes the last mark, or a whole character', () {
    String back(String text) =>
        text.substring(0, GraphemeClusters.backspace(text, text.length));
    expect(back('שָּׁ'), hasLength('שָּׁ'.length - 1));
    expect(back('كِّ'), hasLength(2));
    expect(back('α\u0304\u0313'), 'α\u0304');
    expect(back('می\u200C'), 'می');
    expect(back('ᾅ'), '');
    for (final sign in [
      '😀',
      '👨‍👩‍👧',
      '🇩🇪',
      '👍🏽',
      '1️⃣',
      '❤️',
      'ä',
      '\r\n',
    ]) {
      expect(back('x$sign'), 'x', reason: sign);
      expect(GraphemeClusters.after('x$sign', 1), 1 + sign.length);
      expect(GraphemeClusters.before('x$sign', 1 + sign.length), 1);
    }
    expect(GraphemeClusters.before('', 0), 0);
    expect(GraphemeClusters.after('a', 1), 1);
  });

  test('hidden and filtered rows take no room', () {
    final sheet = _sheet([
      ['x'],
      ['a'],
      ['b'],
      ['two\nlines'],
      ['c'],
    ]);
    final normal = sheet.rowTop(1);
    final lines = sheet.rowHeightAt(3);
    expect(lines, greaterThan(normal));
    expect(sheet.rowTop(5), 4 * normal + lines);
    sheet.hiddenRows.add(1);
    sheet.autoFilter = SmlAutoFilter(range: SmlRange.parse('A1:A5'))
      ..hiddenValues[0] = {'b'};
    expect(
      [for (var r = 0; r < 6; r++) sheet.rowTop(r)],
      [
        0, normal, normal, normal, normal + lines, 2 * normal + lines, //
      ],
    );
    expect(sheet.rowAt(normal - 1), 0);
    expect(sheet.rowAt(normal), 3);
    expect(sheet.rowAt(normal + lines), 4);
    expect(sheet.rowTop(SmlWorksheet.excelRowCount + 5), sheet.rowTop(1 << 20));
  });

  test(
    'the places of the rows of a large filtered sheet are found quickly',
    () {
      final sheet = SmlWorkbook().firstSheet;
      for (var r = 0; r < 100000; r++) {
        sheet.cell(SmlCellRef(0, r)).value = 'value ${r % 100}';
      }
      sheet.autoFilter = SmlAutoFilter(range: SmlRange.parse('A1:A100000'))
        ..hiddenValues[0] = {'value 1'};
      final watch = Stopwatch()..start();
      sheet.rowOffsets();
      printOnFailure('${watch.elapsedMilliseconds} ms');
      // Slow computers and a first run included.
      expect(watch.elapsedMilliseconds, lessThan(5000));
    },
  );
}
