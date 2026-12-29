import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _rows = [
  ['Item', 'City', 'Price', 'Day'],
  ['Pens', 'Cairo', 2.5, 46000],
  ['books', 'Bonn', 12, 46001],
  ['Bags', 'Cairo', 30, 46000],
  ['Books', 'Bonn', 8, 46001],
  ['Pens', null, 1.5, 46002],
];

SmlWorkbook _book() {
  final book = SmlWorkbook(
    sheets: [
      SmlWorksheet(name: 'Data', sheetId: 1),
      SmlWorksheet(name: 'Sums', sheetId: 2),
    ],
  );
  final styles = book.styles ??= SmlStyleSheet();
  final date = styles.xfFor(numFmtCode: 'yyyy-mm-dd');
  final money = styles.xfFor(numFmtCode: '#,##0.00');
  for (final (row, values) in _rows.indexed) {
    for (final (col, value) in values.indexed) {
      if (value == null) continue;
      book.firstSheet.cell(SmlCellRef(col, row))
        ..value = value
        ..type = value is num ? SmlCellType.number : SmlCellType.string
        ..styleIndex = row == 0
            ? 0
            : col == 3
            ? date
            : col == 2
            ? money
            : 0;
    }
  }
  return book;
}

SmlPivotTable _add(
  SmlWorkbook book, {
  String at = 'B2',
  int rowField = 0,
  int? columnField = 1,
  SmlPivotFunction function = SmlPivotFunction.sum,
}) {
  final pivot = SmlPivotTable(
    name: SmlPivotTable.newName(book),
    source: SmlRange.parse('A1:D6'),
    sourceSheetName: 'Data',
    rowField: rowField,
    columnField: columnField,
    dataField: 2,
    function: function,
  );
  final sheet = book.sheets[1];
  sheet.pivots.add(pivot);
  expect(pivot.refresh(book, sheet, at: SmlCellRef.parse(at)), isTrue);
  return pivot;
}

List<List<Object?>> _values(SmlWorksheet sheet, SmlRange range) => [
  for (var row = range.minRow; row <= range.maxRow; row++)
    [
      for (var col = range.minCol; col <= range.maxCol; col++)
        sheet.cellOrNull(SmlCellRef(col, row))?.value,
    ],
];

SmlWorkbook _reopen(SmlWorkbook book) =>
    SheetDeserializer().readBytes(SheetSerializer().write(book).save());

const _sums = [
  ['Sum of Price', 'City', null, null, null],
  ['Item', 'Bonn', 'Cairo', '(blank)', 'Grand Total'],
  ['Bags', null, 30, null, 30],
  ['books', 20, null, null, 20],
  ['Pens', null, 2.5, 1.5, 4],
  ['Grand Total', 20, 32.5, 1.5, 54],
];

void main() {
  test('a pivot table has rows, columns and totals', () {
    final book = _book();
    final pivot = _add(book);
    final sheet = book.sheets[1];
    expect(pivot.range!.end.a1, 'F7');
    expect(_values(sheet, pivot.range!), _sums);
    // Values look like those of the source.
    expect(
      book.styles!.numberFormatCodeAt(sheet.cellA1('D4').styleIndex),
      '#,##0.00',
    );
    for (final (function, total) in [
      (SmlPivotFunction.count, 5),
      (SmlPivotFunction.countNums, 5),
      (SmlPivotFunction.average, 10.8),
      (SmlPivotFunction.max, 30),
      (SmlPivotFunction.min, 1.5),
      (SmlPivotFunction.product, 10800),
    ]) {
      pivot
        ..columnField = null
        ..function = function;
      expect(pivot.refresh(book, sheet), isTrue);
      expect(pivot.range!.end.a1, 'C6');
      expect(sheet.cellA1('C6').value, total, reason: function.name);
      expect(sheet.cellA1('F7').value, isNull);
    }
  });

  test('it follows its source, and refuses to write over other cells', () {
    final book = _book();
    final data = book.firstSheet;
    final table = SmlTable(name: 'Sales', range: SmlRange.parse('A1:D6'));
    data.tables.add(table);
    final pivot = _add(book, columnField: null)..sourceName = 'Sales';
    final sheet = book.sheets[1];
    data.cellA1('A7').value = 'Zips';
    data.cellA1('C7').value = 5;
    table.range = SmlRange.parse('A1:D7');
    expect(pivot.refresh(book, sheet), isTrue);
    expect(_values(sheet, pivot.range!).last, ['Grand Total', 59]);
    expect(sheet.cellA1('B6').value, 'Zips');

    sheet.cellA1('B8').value = 'mine';
    data.cellA1('A8').value = 'Zoom lens';
    table.range = SmlRange.parse('A1:D8');
    expect(pivot.refresh(book, sheet), isFalse);
    expect(sheet.cellA1('B8').value, 'mine');
    expect(pivot.range!.end.a1, 'C7');

    SmlTables.renameIn(sheet, {'sales': 'Orders'});
    expect(pivot.sourceName, 'Orders');
  });

  test('dates stay dates, and errors are shown', () {
    final book = _book();
    book.firstSheet.cellA1('C4').value = '#N/A';
    final pivot = _add(book, rowField: 3, columnField: null);
    final sheet = book.sheets[1];
    expect(_values(sheet, pivot.range!), [
      ['Day', 'Sum of Price'],
      [46000, '#N/A'],
      [46001, 20],
      [46002, 1.5],
      ['Grand Total', '#N/A'],
    ]);
    expect(
      book.styles!.numberFormatCodeAt(sheet.cellA1('B3').styleIndex),
      'yyyy-mm-dd',
    );
    expect(sheet.cellA1('C3').type, SmlCellType.error);
  });

  test('files have the pivot table where it is, and it can be refreshed', () {
    final book = _book();
    _add(book)
      ..totalLabel = 'Summe'
      ..blankLabel = '(leer)';
    _add(
      book,
      at: 'B12',
      rowField: 3,
      columnField: null,
      function: SmlPivotFunction.average,
    );
    book.sheets[1].pivots.first.refresh(book, book.sheets[1]);
    if (Platform.environment['OUT'] case final out?) {
      File(out).writeAsBytesSync(SheetSerializer().write(book).save());
    }
    var again = _reopen(book);
    again = _reopen(again);
    final sheet = again.sheets[1];
    final [first, second] = sheet.pivots;
    expect(first.canRefresh, isTrue);
    expect(first.range!.end.a1, 'F7');
    expect(first.name, 'PivotTable1');
    expect(first.columnField, 1);
    expect(first.blankLabel, '(leer)');
    expect(second.function, SmlPivotFunction.average);
    expect(second.range!.start.a1, 'B12');
    again.firstSheet.cellA1('A2').value = 'Zips';
    expect(first.refresh(again, sheet), isTrue);
    expect(sheet.cellA1('B7').value, 'Zips');
    expect(sheet.cellA1('B8').value, 'Summe');
    final third = _reopen(again).sheets[1];
    expect(third.pivots.first.range!.end.a1, 'F8');

    final workbook = again.package!.getPart('/xl/workbook.xml')!.readText();
    expect('<pivotCache '.allMatches(workbook), hasLength(2));
    expect('xmlns:r='.allMatches(workbook), hasLength(1));
    sheet.pivots.removeAt(0);
    final last = _reopen(again);
    expect(last.sheets[1].pivots.single.name, 'PivotTable2');
    expect(
      '<pivotCache '.allMatches(
        last.package!.getPart('/xl/workbook.xml')!.readText(),
      ),
      hasLength(1),
    );
    expect(
      last.package!.parts.where((part) => part.uri.contains('/pivot')),
      hasLength(2),
    );
  });

  test('inserted rows and columns move a pivot table and its source', () {
    final book = _book();
    final pivot = _add(book);
    final sheet = book.sheets[1];
    final edit = SmlStructureEdit(
      book,
      sheet,
      rows: true,
      at: 0,
      count: 2,
      delete: false,
    )..apply();
    expect(pivot.range!.start.a1, 'B4');
    expect(_values(sheet, pivot.range!), _sums);
    edit.undo();
    expect(pivot.range!.start.a1, 'B2');
    expect(
      () => SmlStructureEdit(
        book,
        sheet,
        rows: true,
        at: 3,
        count: 1,
        delete: false,
      ).apply(),
      throwsA(isA<SmlStructureError>()),
    );
  });

  test('pivot tables with another kind of source stay in the file', () {
    final book = _book();
    _add(book);
    final package = SheetSerializer().write(book);
    final cache = package.getPart('/xl/pivotCache/pivotCacheDefinition1.xml')!;
    cache.writeText(
      cache.readText().replaceFirst(
        RegExp('<cacheSource.*</cacheSource>'),
        '<cacheSource type="external" connectionId="1"/>',
      ),
    );
    final again = _reopen(SheetDeserializer().readBytes(package.save()));
    expect(again.sheets[1].pivots, isEmpty);
    expect(
      again.package!.relationshipsFor('/xl/worksheets/sheet2.xml').items,
      contains(
        isA<PackageRelationship>().having(
          (link) => link.type,
          'type',
          endsWith('/pivotTable'),
        ),
      ),
    );
    expect(
      again.package!.getPart('/xl/pivotTables/pivotTable1.xml'),
      isNotNull,
    );
  });

  test('ODS files keep pivot tables', () {
    final book = _book();
    book.sheets[1].name = "It's more";
    _add(book).totalLabel = 'Summe';
    _add(
      book,
      at: 'B12',
      rowField: 3,
      columnField: null,
      function: SmlPivotFunction.countNums,
    );
    expect(book.sheets[1].pivots.first.refresh(book, book.sheets[1]), isTrue);
    final bytes = OdsSheetWriter.writeBytes(book);
    if (Platform.environment['OUT'] case final out?) {
      File('$out.ods').writeAsBytesSync(bytes);
    }
    final again = OdsSheetReader.readBytes(bytes);
    final sheet = again.sheets[1];
    final [first, second] = sheet.pivots;
    expect(first.range!.end.a1, 'F7');
    expect(first.columnField, 1);
    expect(first.totalLabel, 'Summe');
    expect(first.dataName, 'Sum of Price');
    expect(second.function, SmlPivotFunction.countNums);
    expect(second.canRefresh, isTrue);
    again.firstSheet.cellA1('A2').value = 'Zips';
    expect(first.refresh(again, sheet), isTrue);
    expect(sheet.cellA1('B7').value, 'Zips');
    expect(sheet.cellA1('B8').value, 'Summe');
  });
}
