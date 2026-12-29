import 'dart:convert';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

SmlWorkbook _book({bool totals = false}) {
  final book = SmlWorkbook(sheets: [SmlWorksheet(name: 'Data', sheetId: 1)]);
  final sheet = book.firstSheet;
  void type(String cell, String text) => FormulaEvaluator.applyInput(
    book,
    sheet,
    sheet.cell(SmlCellRef.parse(cell)),
    text,
  );
  for (final (index, row) in [
    ['Item', 'Unit price', 'Count', 'Total'],
    ['Pens', '2', '10', ''],
    ['Books', '12', '3', ''],
    ['Bags', '30', '2', ''],
    if (totals) ['Total', '', '', ''],
  ].indexed) {
    for (final (col, text) in row.indexed) {
      if (text.isNotEmpty) type(SmlCellRef(col, index).a1, text);
    }
  }
  sheet.tables.add(
    SmlTable(
      name: 'Items',
      range: SmlRange.parse(totals ? 'A1:D5' : 'A1:D4'),
      totalsRow: totals,
    ),
  );
  for (final row in [2, 3, 4]) {
    type('D$row', '=[@[Unit price]]*[@Count]');
  }
  if (totals) type('D5', '=SUBTOTAL(109,[Total])');
  return book;
}

Object? _eval(SmlWorkbook book, String formula, {SmlWorksheet? sheet}) =>
    evaluateFormula(
      formula,
      FormulaContext(
        workbook: book,
        sheet: sheet ?? book.firstSheet,
        origin: SmlCellRef.parse('H2'),
      ),
    );

SmlWorkbook _reopen(SmlWorkbook book) =>
    SheetDeserializer().readBytes(SheetSerializer().write(book).save());

void main() {
  test('ODS files have the cells and colors of tables', () {
    final book = _book(totals: true);
    final other = SmlWorksheet(name: 'Other', sheetId: 2);
    other.cellA1('A1').formula = '=SUM(Items[Count])';
    book.sheets.add(other);
    book.firstSheet.cell(SmlCellRef.parse('B3')).value = null;
    FormulaEvaluator.recalculate(book);
    final bytes = OdsSheetWriter.writeBytes(book);
    final again = OdsSheetReader.readBytes(bytes);
    final sheet = again.firstSheet;
    expect(sheet.cellA1('D2').formula, r"'Data'!$B$2*'Data'!$C$2");
    expect(sheet.cellA1('D5').value, 80);
    expect(again.sheets[1].cellA1('A1').value, 15);
    expect(sheet.cellA1('A1').fillRgb, isNotEmpty);
    expect(sheet.cellA1('A1').fontRgb, 'FFFFFF');
    expect(sheet.cellA1('A1').fontBold, isTrue);
    expect(sheet.cellA1('A2').fillRgb, isNot(sheet.cellA1('A1').fillRgb));
    // An empty cell has the color of its row.
    expect(sheet.cellA1('B2').fillRgb, sheet.cellA1('A2').fillRgb);
    expect(sheet.cellA1('B5').fontBold, isTrue);
  });
  test('formulas refer to parts of tables, from every sheet', () {
    final book = _book(totals: true);
    final other = SmlWorksheet(name: "It's more", sheetId: 2);
    book.sheets.add(other);
    for (final sheet in book.sheets) {
      for (final MapEntry(key: formula, value: result) in {
        '=SUM(Items[Count])': 15,
        '=SUM(Items[[Unit price]:[Count]])': 59,
        '=COUNTA(Items[#All])': 18,
        '=COUNTA(Items)': 12,
        '=INDEX(Items[Item],2)': 'Books',
        '=XLOOKUP("Bags",Items[Item],Items[Count])': 2,
        '=Items[[#Headers],[Count]]': 'Count',
        '=Items[[#Totals],[Total]]': 116,
        '=COUNTA(Items[[#Headers],[#Data],[Count]])': 4,
        '=SUMIFS(Items[Total],Items[Count],">2")': 56,
        '=SUM(INDIRECT("Items[Count]"))': 15,
        '=ROWS(Items[Item])': 3,
        '=Items[Nothing]': '#REF!',
        '="Items[Count]"': 'Items[Count]',
      }.entries) {
        expect(_eval(book, formula, sheet: sheet), result, reason: formula);
      }
    }
    expect(book.firstSheet.cell(SmlCellRef.parse('D3')).value, 36);
  });

  test('the values of tables take part in recalculation', () {
    final book = _book(totals: true);
    final sheet = book.firstSheet;
    sheet.cell(SmlCellRef.parse('C2')).value = 100;
    FormulaDepGraph(book).recalculate();
    expect(sheet.cell(SmlCellRef.parse('D2')).value, 200);
    expect(sheet.cell(SmlCellRef.parse('D5')).value, 296);
  });

  test('names with brackets and apostrophes', () {
    final book = _book();
    book.firstSheet.cell(SmlCellRef.parse('C1')).value = "Count [#] it's";
    expect(_eval(book, "=SUM(Items[Count '['#'] it''s])"), 15);
    expect(_eval(book, "=SUM(Items[[#Data],[Count '['#'] it''s]])"), 15);
  });

  test('tables are saved as Excel has them', () {
    final book = _book(totals: true);
    final package = SheetSerializer().write(book);
    final part = package.getPart('/xl/tables/table1.xml')!.readText();
    expect(part, contains('displayName="Items"'));
    expect(part, contains('ref="A1:D5"'));
    expect(part, contains('totalsRowCount="1"'));
    expect(part, contains('<autoFilter ref="A1:D4"'));
    expect(part, contains('totalsRowFunction="sum"'));
    expect(part, contains('totalsRowLabel="Total"'));
    final xml = package.getPart(book.firstSheet.sourcePartUri!)!.readText();
    expect(xml, contains('<tableParts count="1"><tablePart r:id="'));
    expect(xml, contains('Items[[#This Row],[Unit price]]'));
    expect(package.getPart('/xl/tables1.xml'), isNull);

    final read = _reopen(book).firstSheet.tables.single;
    expect(read.name, 'Items');
    expect(read.range.end.a1, 'D5');
    expect(read.totalsRow, isTrue);
    expect(read.bandedRows, isTrue);
    expect(read.styleName, SmlTable.defaultStyle);
    expect(read.columnNames, ['Item', 'Unit price', 'Count', 'Total']);
  });

  test('a header gets texts that differ', () {
    final book = SmlWorkbook(sheets: [SmlWorksheet(name: 'Data', sheetId: 1)]);
    final sheet = book.firstSheet;
    sheet.cell(SmlCellRef.parse('A1')).value = 2024;
    sheet.cell(SmlCellRef.parse('B1')).value = 2024;
    sheet.tables.add(SmlTable(name: 'T_1', range: SmlRange.parse('A1:C2')));
    final read = _reopen(book).firstSheet;
    expect(
      [
        for (final cell in ['A1', 'B1', 'C1'])
          read.cell(SmlCellRef.parse(cell)).value,
      ],
      ['2024', '20242', 'Column3'],
    );
    expect(read.tables.single.columnNames, ['2024', '20242', 'Column3']);
  });

  test('a column that is renamed keeps its formulas', () {
    final book = _reopen(_book(totals: true));
    final sheet = book.firstSheet;
    sheet.cell(SmlCellRef.parse('F1')).formula = '=SUM(Items[Unit price])';
    sheet.cell(SmlCellRef.parse('B1')).value = 'Price [€]';
    FormulaDepGraph(book).recalculate();
    expect(sheet.cell(SmlCellRef.parse('F1')).value, 44);
    // Saving twice shows that nothing of the first time gets in the way.
    SheetSerializer().write(book);
    final read = _reopen(book).firstSheet;
    expect(
      read.cell(SmlCellRef.parse('F1')).formula,
      contains("SUM(Items[Price '[€']])"),
    );
    expect(
      read.cell(SmlCellRef.parse('D2')).formula,
      contains("Items[[#This Row],[Price '[€']]]"),
    );
    expect(read.cell(SmlCellRef.parse('D5')).value, 116);
    expect(read.tables.single.columnNames[1], 'Price [€]');
  });

  test('a table that is removed leaves the file, and may come back', () {
    final book = _reopen(_book());
    final table = book.firstSheet.tables.removeLast();
    expect(_reopen(book).firstSheet.tables, isEmpty);
    final zip = ZipReader.fromBytes(SheetSerializer().write(book).save());
    expect(zip.fileNames.where((name) => name.contains('table')), isEmpty);
    book.firstSheet.tables.add(table);
    expect(_reopen(book).firstSheet.tables.single.name, 'Items');
  });

  test('rows and columns change the tables of files once', () {
    final book = _reopen(_book(totals: true));
    final sheet = book.firstSheet;
    final undo = SmlStructureEdit(book, sheet, rows: false, at: 1, count: 2)
      ..apply();
    expect(sheet.tables.single.columnNames, [
      'Item',
      'Column1',
      'Column2',
      'Unit price',
      'Count',
      'Total',
    ]);
    final read = _reopen(book).firstSheet;
    expect(read.tables.single.range.end.a1, 'F5');
    expect(read.tables.single.columnNames, sheet.tables.single.columnNames);
    undo.undo();
    expect(sheet.tables.single.range.end.a1, 'D5');
    expect(_reopen(book).firstSheet.tables.single.columnNames, hasLength(4));

    // All rows of a table take it along, with what refers to it.
    sheet.cell(SmlCellRef.parse('F9')).formula = '=SUM(Items[Count])';
    final back = SmlStructureEdit(
      book,
      sheet,
      rows: true,
      at: 0,
      count: 5,
      delete: true,
    )..apply();
    expect(sheet.tables, isEmpty);
    expect(sheet.cell(SmlCellRef.parse('F4')).formula, contains('#REF!'));
    expect(_reopen(book).firstSheet.tables, isEmpty);
    back.undo();
    expect(_reopen(book).firstSheet.tables.single.range.end.a1, 'D5');
  });

  test('a copy of a sheet has a table of its own', () {
    final book = _reopen(_book(totals: true));
    book.sheets.add(SmlSheets.copy(book, book.firstSheet, 'Copy'));
    final copy = book.sheets.last;
    final name = copy.tables.single.name;
    expect(name, isNot('Items'));
    expect(copy.cell(SmlCellRef.parse('D5')).formula, contains('$name['));
    final read = _reopen(book);
    expect(
      [for (final sheet in read.sheets) sheet.tables.single.name],
      ['Items', name],
    );
  });

  test('the filter of a table can be changed and saved', () {
    var book = _reopen(_book(totals: true));
    var sheet = book.firstSheet;
    expect(sheet.importedTableFilters, isEmpty);
    expect(sheet.autoFilter!.range.end.a1, 'D4');
    sheet.autoFilter!.hideValues(sheet, 0, {'Books'});
    expect(sheet.rowHeightAt(2), 0);
    for (var time = 0; time < 2; time++) {
      book = _reopen(book);
      sheet = book.firstSheet;
      expect(sheet.rowHeightAt(2), 0);
      expect(sheet.autoFilter!.hiddenIn(sheet, 0), {'Books'});
      final package = book.package!;
      expect(
        package.getPart(sheet.sourcePartUri!)!.readText(),
        isNot(contains('autoFilter')),
      );
      expect(
        package.getPart('/xl/tables/table1.xml')!.readText(),
        allOf(contains('ref="A1:D4"'), contains('filter val="Bags"')),
      );
      expect(
        package.getPart('/xl/workbook.xml')!.readText(),
        isNot(contains('_FilterDatabase')),
      );
    }
    sheet.autoFilter!.hideValues(sheet, 0, const {});
    sheet.autoFilter = null;
    book = _reopen(book);
    expect(book.firstSheet.autoFilter, isNull);
    expect(book.firstSheet.rowHeightAt(2), greaterThan(0));
    expect(
      book.package!.getPart('/xl/tables/table1.xml')!.readText(),
      isNot(contains('autoFilter')),
    );
  });

  test('several tables and other cells are filtered on one sheet', () {
    final book = SmlWorkbook(sheets: [SmlWorksheet(name: 'A', sheetId: 1)]);
    final sheet = book.firstSheet;
    // Two tables beside each other, and plain cells below the first.
    for (final (at, rows) in [
      ('A1', ['Ort', 'Köln', 'Bonn', 'Köln']),
      ('D1', ['Art', 'x', 'y', 'z']),
      ('A8', ['Frei', '1', '2', '3']),
    ]) {
      final start = SmlCellRef.parse(at);
      for (final (row, text) in rows.indexed) {
        sheet.cell(SmlCellRef(start.col, start.row + row)).value = text;
      }
    }
    for (final (name, range) in [('Orte', 'A1:A4'), ('Arten', 'D1:D4')]) {
      final [start, end] = range.split(':').map(SmlCellRef.parse).toList();
      final table = SmlTable(name: name, range: SmlRange(start, end));
      sheet.tables.add(table);
      SmlTables.addFilter(sheet, table);
    }
    SmlTables.filterRange(
      sheet,
      SmlRange(SmlCellRef.parse('A8'), SmlCellRef.parse('A11')),
    );
    void hide(SmlWorksheet sheet, String header, Set<String> values) =>
        sheet.filterAt(SmlCellRef.parse(header))!.hideValues(sheet, 0, values);
    List<int> hidden(SmlWorksheet sheet) => [
      for (var row = 0; row < 12; row++)
        if (sheet.rowHeightAt(row) == 0) row + 1,
    ];
    hide(sheet, 'A1', {'Köln'});
    hide(sheet, 'D1', {'z'});
    hide(sheet, 'A8', {'2'});
    expect(sheet.filters, hasLength(3));
    expect(hidden(sheet), [2, 4, 10]);
    expect(sheet.rowTop(4), sheet.rowTop(3));

    final read = _reopen(book).firstSheet;
    final ods = OdsSheetReader.readBytes(
      OdsSheetWriter.writeBytes(book),
    ).firstSheet;
    final copy = SmlSheets.copy(book, sheet, 'Copy');
    for (final sheet in [read, ods, copy]) {
      expect(hidden(sheet), [2, 4, 10]);
      for (final (header, values) in [
        ('A1', {'Köln'}),
        ('D1', {'z'}),
        ('A8', {'2'}),
      ]) {
        final filter = sheet.filterAt(SmlCellRef.parse(header))!;
        expect(filter.hiddenIn(sheet, 0), values, reason: header);
      }
      // The fourth row is hidden by both tables.
      hide(sheet, 'A1', const {});
      expect(hidden(sheet), [4, 10]);
      hide(sheet, 'D1', const {});
      expect(hidden(sheet), [10]);
    }

    // A filter that is taken away is no longer in the file.
    SmlTables.removeFilter(
      sheet,
      SmlTables.filterOf(sheet, sheet.tables.last)!,
    );
    final less = _reopen(book).firstSheet;
    expect(less.filters, hasLength(2));
    expect(less.filterAt(SmlCellRef.parse('D1')), isNull);
    expect(hidden(less), [2, 4, 10]);
  });

  test('names and places that tables cannot have', () {
    for (final name in ['A1', 'R1C1', 'my table', '1st', 'c', '', 'Tab-1']) {
      expect(SmlTables.isName(name), isFalse, reason: name);
    }
    for (final name in ['Table1', 'Tabelle1', 'جدول1', '_x', 'Sales.2024']) {
      expect(SmlTables.isName(name), isTrue, reason: name);
    }
    final sheet = _book().firstSheet;
    SmlTableProblem? at(String range) =>
        SmlTables.problem(sheet, SmlRange.parse(range));
    expect(at('D4:E9'), SmlTableProblem.overlap);
    expect(at('F1:G1'), SmlTableProblem.tooSmall);
    sheet.merges.add(SmlMerge(c0: 6, r0: 2, c1: 7, r1: 2));
    expect(at('F1:G4'), SmlTableProblem.merged);
    expect(at('F5:G6'), isNull);
  });

  test('sparklines are saved as Excel has them', () {
    final book = _book()
      ..sheets.add(SmlWorksheet(name: 'More data', sheetId: 2));
    final sheet = book.firstSheet;
    sheet.sparklines.addAll([
      SmlSparkline(
        source: SmlRange.parse('B2:B4'),
        anchor: SmlCellRef.parse('F2'),
        markers: true,
      ),
      SmlSparkline(
        source: SmlRange.parse('C2:C4'),
        anchor: SmlCellRef.parse('F3'),
        kind: SmlSparklineKind.winLoss,
        colorRgb: '00B050',
        negativeRgb: 'FF0000',
        sourceSheetName: 'More data',
      ),
    ]);
    var read = _reopen(book);
    read = _reopen(read);
    var lines = read.firstSheet.sparklines;
    expect(lines, hasLength(2));
    expect(lines.first.markers, isTrue);
    expect(lines.first.source.end.a1, 'B4');
    expect(lines.first.sourceSheetName, isNull);
    expect(lines.last.kind, SmlSparklineKind.winLoss);
    expect(lines.last.colorRgb, '00B050');
    expect(lines.last.negativeRgb, 'FF0000');
    expect(lines.last.sourceSheetName, 'More data');

    SmlStructureEdit(
      read,
      read.sheets.last,
      rows: true,
      at: 0,
      count: 3,
    ).apply();
    expect(lines.last.source.start.a1, 'C5');
    lines.removeAt(0);
    read = _reopen(read);
    lines = read.firstSheet.sparklines;
    expect(lines.single.source.start.a1, 'C5');
    lines.clear();
    final package = SheetSerializer().write(read);
    expect(
      package.getPart(read.firstSheet.sourcePartUri!)!.readText(),
      isNot(contains('extLst')),
    );
  });

  test('tables and sparklines that earlier versions saved', () {
    final package = SheetSerializer().write(
      SmlWorkbook(sheets: [SmlWorksheet(name: 'Data', sheetId: 1)]),
    );
    void part(String uri, String xml) => package.createPart(
      uri,
      OfficeContentTypes.sheetWorksheet,
      utf8.encode(xml),
    );
    part(
      '/xl/tables1.xml',
      '<tables><table name="Table1" ref="A1:B3" headerRow="1"/></tables>',
    );
    part(
      '/xl/sparklines1.xml',
      '<sparklines><sparkline ref="D1" sqref="A1:A3" type="column"/>'
          '</sparklines>',
    );
    var book = SheetDeserializer().readBytes(package.save());
    for (var time = 0; time < 2; time++) {
      expect(book.firstSheet.tables.single.name, 'Table1');
      expect(book.firstSheet.sparklines.single.kind, SmlSparklineKind.column);
      book = _reopen(book);
    }
    expect(book.package!.getPart('/xl/tables1.xml'), isNull);
    expect(book.package!.getPart('/xl/sparklines1.xml'), isNull);
  });
}
