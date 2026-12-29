import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

SmlCell _formula(
  SmlWorksheet sheet,
  String address,
  String formula,
  Object? cache, {
  SmlCellType type = SmlCellType.formula,
}) => sheet.cellA1(address)
  ..formula = formula
  ..value = cache
  ..type = type;

void main() {
  test('SUM recalculates sparse whole columns and rows across worksheets', () {
    final data = SmlWorksheet(name: "Owner's Data", sheetId: 1);
    final totals = SmlWorksheet(name: 'Totals', sheetId: 2);
    final book = SmlWorkbook(sheets: [data, totals]);
    data
      ..cellA1('E1').value = 5
      ..cellA1('E2').value = '25'
      ..cellA1('E3').value = true
      ..cellA1('XFD4').value = 10;
    _formula(data, 'E1048576', 'E1*2', 99);
    _formula(totals, 'A1', r"SUM('Owner''s Data'!$E:$F,3)", 99);
    _formula(totals, 'A2', "SUM('Owner''s Data'!4:4)", 99);
    _formula(totals, 'A3', 'SUM(A1:A2)', 99);
    _formula(totals, 'A4', 'SUM(6:7)', 99);
    final before = [data.allCells.length, totals.allCells.length];

    FormulaDepGraph(book).recalculate(budget: FormulaBudget(maxRangeCells: 40));
    expect(totals.cellA1('A1').value, 18);
    expect(totals.cellA1('A2').value, 10);
    expect(totals.cellA1('A3').value, 28);
    expect(totals.cellA1('A4').value, 0);
    expect([data.allCells.length, totals.allCells.length], before);

    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    expect(reopened.sheets[1].cellA1('A1').value, 18);
    reopened.firstSheet.cellA1('E1').value = 6;
    FormulaDepGraph(reopened).recalculate();
    expect(reopened.sheets[1].cellA1('A1').value, 21);
  });

  test('reading missing formula inputs leaves the worksheet sparse', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    sheet.cellA1('A1').value = 7;
    _formula(sheet, 'A5', 'SUM(A1:B4)', null);
    _formula(sheet, 'B5', 'Z20', null);
    _formula(sheet, 'C5', 'FORMULATEXT(Z20)', null);

    final context = FormulaContext(
      workbook: book,
      sheet: sheet,
      origin: const SmlCellRef(25, 19),
    );
    expect(FormulaEvaluator.evaluate('SUM(A1:B4)', context), 7);
    expect(FormulaEvaluator.evaluate('CELL("type")', context), 'b');
    expect(FormulaEvaluator.evaluate('FORMULATEXT(Z20)', context), '#N/A');
    expect(sheet.rows.keys, unorderedEquals([0, 4]));
    expect(sheet.allCells.length, 4);

    FormulaDepGraph(book).recalculate(keepCachedOnUnsupported: false);
    expect(sheet.cellA1('A5').value, 7);
    expect(sheet.cellA1('B5').value, 0);
    expect(sheet.cellA1('C5').value, '#N/A');
    expect(sheet.rows.keys, unorderedEquals([0, 4]));
    expect(sheet.allCells.length, 4);
    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    expect(reopened.firstSheet.rows.keys, unorderedEquals([0, 4]));
    expect(reopened.firstSheet.allCells.length, 4);
  });

  test('CELL location metadata does not read its own formula result', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    final filename = _formula(
      sheet,
      'A1',
      r'RIGHT(CELL("Dateiname",$A$1),8)',
      '#VALUE!',
      type: SmlCellType.error,
    );
    final address = _formula(sheet, 'B2', 'CELL("address",B2:C3)', null);
    final row = _formula(sheet, 'C3', 'CELL("r"&"ow",C3)', null);
    final column = _formula(sheet, 'D4', 'CELL("column",D4)', null);

    final graph = FormulaDepGraph(book)..recalculate();
    expect(graph.circular, isEmpty);
    expect(filename.value, '#VALUE!');
    expect(filename.type, SmlCellType.error);
    expect(address.value, r'$B$2');
    expect(row.value, 3);
    expect(column.value, 4);

    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    final saved = reopened.firstSheet.cellA1('A1');
    expect(saved.formula, filename.formula);
    expect(saved.value, '#VALUE!');
    expect(saved.type, SmlCellType.error);
  });

  test('CELL contents and type still depend on the referenced value', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    final contents = _formula(sheet, 'A1', 'CELL("contents",A1)', 42);
    final type = _formula(sheet, 'B2', 'CELL("type",B2)', 42);
    final result = _formula(sheet, 'C3', 'CELL("contents",D4)', null);
    _formula(sheet, 'D4', '6*7', 0);

    final graph = FormulaDepGraph(book)..recalculate();
    expect(
      graph.circular,
      unorderedEquals(['${sheet.name}!A1', '${sheet.name}!B2']),
    );
    expect(contents.value, '#CIRC!');
    expect(type.value, '#CIRC!');
    expect(result.value, 42);
  });

  test('numeric aggregates distinguish scalar arguments from references', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    sheet.cellA1('A1').value = 15;
    sheet.cellA1('A2').value = '5';
    sheet.cellA1('A3').value = true;
    book.namedRanges.add(
      SmlNamedRange(
        name: 'TextCell',
        sheetName: sheet.name,
        range: SmlRange.parse('A2'),
      ),
    );
    final context = FormulaContext(
      workbook: book,
      sheet: sheet,
      origin: const SmlCellRef(1, 0),
    );
    final expectations = {
      'SUM(A1:A4)': 15,
      'SUM(A:A)': 15,
      'SUM(A2,A3,2)': 2,
      'SUM("5",15,TRUE)': 21,
      'SUM("not a number")': '#VALUE!',
      'SUM(TextCell,2)': 2,
      'SUM(INDIRECT("A2"),OFFSET(A2,0,0),INDEX(A1:A3,2),2)': 2,
      'AVERAGE(2,TRUE,"5")': 8 / 3,
      'AVERAGE(2,"text")': '#VALUE!',
      'MIN(A2,A3,7)': 7,
      'MAX(A2:A3,TRUE,"4")': 4,
      'COUNT(2,TRUE,"5",NA(),"text")': 3,
    };
    for (final entry in expectations.entries) {
      expect(
        FormulaEvaluator.evaluate(entry.key, context),
        entry.value,
        reason: entry.key,
      );
    }
  });

  test('whole-axis SUM preserves error and circular dependency semantics', () {
    final sheet = SmlWorksheet(name: 'Data', sheetId: 1);
    final book = SmlWorkbook(sheets: [sheet]);
    _formula(sheet, 'A2', '1/0', 10);
    _formula(sheet, 'B1', 'SUM(A:A)', 42);
    _formula(sheet, 'C1', 'IFERROR(SUM(C:C),0)', 42);
    _formula(sheet, 'D1', 'AVERAGE(A:A)', 42);
    _formula(sheet, 'E1', 'SUM(Missing!A:A)', 42);
    _formula(sheet, 'F1', 'SUM(A:A)', 42);
    final graph = FormulaDepGraph(book)..recalculate();
    expect(sheet.cellA1('B1').value, '#DIV/0!');
    expect(sheet.cellA1('C1').value, '#CIRC!');
    expect(sheet.cellA1('D1').value, '#DIV/0!');
    expect(sheet.cellA1('E1').value, '#REF!');
    expect(graph.circular, contains('Data!C1'));

    sheet.cellA1('F1').value = 42;
    graph.recalculate(budget: FormulaBudget(maxRangeCells: 1));
    expect(sheet.cellA1('F1').value, 42);
  });

  test('numeric aggregates recalculate mixed sparse rows and columns', () {
    final inputs = SmlWorksheet(name: 'Inputs', sheetId: 1);
    final output = SmlWorksheet(name: 'Results', sheetId: 2);
    final book = SmlWorkbook(sheets: [inputs, output]);
    inputs
      ..cellA1('A1').value = 12
      ..cellA1('A2').value = '40'
      ..cellA1('A3').value = true
      ..cellA1('A4').value = 0
      ..cellA1('A5').value = false
      ..cellA1('XFD8').value = 60;
    _formula(inputs, 'A1048576', 'A1*2', 999);
    _formula(inputs, 'C1', '1/0', 999);
    final expectations = <String, (String, Object)>{
      'A1': ('AVERAGE(Inputs!A:A)', 12),
      'A2': ('MIN(Inputs!A:A)', 0),
      'A3': ('MAX(Inputs!A:A)', 24),
      'A4': ('COUNT(Inputs!A:A)', 3),
      'A5': ('AVERAGE(Inputs!8:8)', 60),
      'A6': ('AVERAGE(Inputs!B:B)', '#DIV/0!'),
      'A7': ('MIN(Inputs!B:B)', 0),
      'A8': ('MAX(Inputs!B:B)', 0),
      'A9': ('COUNT(Inputs!C:C)', 0),
      'A10': ('MAX(Inputs!C:C)', '#DIV/0!'),
      'A11': ('AVERAGE(Inputs!A2:A4,Inputs!A1)', 6),
      'A12': ('COUNT(Inputs!A2:A3,"5",TRUE,Inputs!A4)', 3),
      'A13': ('CONCAT(Inputs!A:A)', 999),
    };
    for (final entry in expectations.entries) {
      _formula(output, entry.key, entry.value.$1, 999);
    }
    final before = book.sheets.map((sheet) => sheet.allCells.length).toList();
    FormulaDepGraph(
      book,
    ).recalculate(budget: FormulaBudget(maxRangeCells: 300));
    for (final entry in expectations.entries) {
      expect(
        output.cellA1(entry.key).value,
        entry.value.$2,
        reason: entry.value.$1,
      );
    }
    expect(book.sheets.map((sheet) => sheet.allCells.length), before);
    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    expect(reopened.firstSheet.cellA1('A3').type, SmlCellType.boolean);
    expect(reopened.firstSheet.cellA1('A3').value, isTrue);
    expect(reopened.firstSheet.cellA1('A5').type, SmlCellType.boolean);
    expect(reopened.firstSheet.cellA1('A5').value, isFalse);
    reopened.firstSheet.cellA1('A1').value = 9;
    FormulaDepGraph(reopened).recalculate();
    expect(reopened.sheets[1].cellA1('A1').value, 9);
    expect(reopened.sheets[1].cellA1('A3').value, 18);
  });

  test('blank counts distinguish empty strings from missing cells', () {
    final inputs = SmlWorksheet(name: 'Inputs', sheetId: 1);
    final output = SmlWorksheet(name: 'Results', sheetId: 2);
    final book = SmlWorkbook(sheets: [inputs, output]);
    inputs
      ..cellA1('A1').value = 0
      ..cellA1('A2').value = false
      ..cellA1('A3').value = ' '
      ..cellA1('A7').fontBold = true
      ..cellA1('XFD8').value = 60;
    _formula(inputs, 'A4', '""', 999);
    _formula(inputs, 'A5', '1/0', 999);
    _formula(inputs, 'A1048576', '2*12', 999);
    final examples = <String, (String, Object)>{
      'A1': ('COUNTA(Inputs!A:A)', 6),
      'A2': ('COUNTBLANK(Inputs!A:A)', 1048571),
      'A3': (r'COUNTBLANK(Inputs!$A:$B)', 2097147),
      'A4': ('COUNTA(Inputs!8:8)', 1),
      'A5': ('COUNTBLANK(Inputs!8:8)', 16383),
      'A6': ('COUNTA(Inputs!A1:A7)', 5),
      'A7': ('COUNTBLANK(Inputs!A1:A7)', 3),
      'A8': ('COUNTA(Inputs!A4,Inputs!B2,Inputs!A5,"")', 3),
      'A9': ('COUNTBLANK(Inputs!A4)', 1),
      'A10': ('COUNTBLANK(Inputs!A5)', 0),
      'A11': ('COUNTBLANK(Inputs!A:XFD)', 17179869178),
      'A12': ('COUNTBLANK(Missing!A:A)', '#REF!'),
      'A13': ('COUNTA(Inputs!A:A,Inputs!8:8,Inputs!B5)', 7),
      'A14': ('COUNTBLANK(42)', '#VALUE!'),
    };
    for (final entry in examples.entries) {
      _formula(output, entry.key, entry.value.$1, 999);
    }
    final before = inputs.allCells.length;
    FormulaDepGraph(
      book,
    ).recalculate(budget: FormulaBudget(maxRangeCells: 300));
    for (final entry in examples.entries) {
      expect(
        output.cellA1(entry.key).value,
        entry.value.$2,
        reason: entry.value.$1,
      );
    }
    expect(inputs.allCells.length, before);
    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    expect(reopened.firstSheet.cellA1('A4').value, '');
    reopened.firstSheet.cellA1('A6').value = 7;
    FormulaDepGraph(reopened).recalculate();
    expect(reopened.sheets[1].cellA1('A1').value, 7);
    expect(reopened.sheets[1].cellA1('A2').value, 1048570);
  });

  test('COUNTIF applies criteria across sparse worksheet rows and columns', () {
    final inputs = SmlWorksheet(name: 'Inputs', sheetId: 1);
    final output = SmlWorksheet(name: 'Results', sheetId: 2);
    final book = SmlWorkbook(sheets: [inputs, output]);
    inputs
      ..cellA1('A1').value = 0
      ..cellA1('A2').value = '0'
      ..cellA1('A3').value = 'oak'
      ..cellA1('A4').value = false
      ..cellA1('A7').value = 12
      ..cellA1('A8').value = '12'
      ..cellA1('XFD8').value = 'O*K'
      ..cellA1('A1048576').value = 'OAK';
    _formula(inputs, 'A5', '""', 999);
    _formula(inputs, 'A6', '1/0', 999);
    final examples = <String, (String, Object)>{
      'A1': ('COUNTIF(Inputs!A:A,"")', 1048568),
      'A2': ('COUNTIF(Inputs!A:A,"=")', 1048567),
      'A3': ('COUNTIF(Inputs!A:A,"<>")', 9),
      'A4': ('COUNTIF(Inputs!A:A,Inputs!B2)', 2),
      'A5': ('COUNTIF(Inputs!A:A,"<>0")', 1048575),
      'A6': ('COUNTIF(Inputs!A1:A9,"<>0")', 8),
      'A7': ('COUNTIF(Inputs!A:A,12)', 2),
      'A8': ('COUNTIF(Inputs!A:A,"<>12")', 1048575),
      'A9': ('COUNTIF(Inputs!A:A,"*")', 5),
      'A10': ('COUNTIF(Inputs!A:XFD,"o?k")', 3),
      'A11': ('COUNTIF(Inputs!8:8,"o~*k")', 1),
      'A12': ('COUNTIF(Inputs!A:A,"#DIV/0!")', 1),
      'A13': ('COUNTIF(Missing!A:A,"")', '#REF!'),
      'A14': ('AGGREGATE(4,0,Inputs!A:A)', '#DIV/0!'),
      'A15': ('AGGREGATE(4,6,Inputs!A:A)', 12),
    };
    for (final entry in examples.entries) {
      _formula(output, entry.key, entry.value.$1, 999);
    }
    final before = inputs.allCells.length;
    FormulaDepGraph(
      book,
    ).recalculate(budget: FormulaBudget(maxRangeCells: 300));
    for (final entry in examples.entries) {
      expect(
        output.cellA1(entry.key).value,
        entry.value.$2,
        reason: entry.value.$1,
      );
    }
    expect(inputs.allCells.length, before);
    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    reopened.firstSheet.cellA1('A2').value = 'oak';
    FormulaDepGraph(reopened).recalculate();
    expect(reopened.sheets[1].cellA1('A4').value, 1);
    expect(reopened.sheets[1].cellA1('A10').value, 4);
  });

  test('COUNTIFS aligns sparse criteria across sheets and shifted ranges', () {
    final orders = SmlWorksheet(name: 'Orders', sheetId: 1);
    final flags = SmlWorksheet(name: 'Flags', sheetId: 2);
    final checks = SmlWorksheet(name: 'Checks', sheetId: 3);
    final book = SmlWorkbook(sheets: [orders, flags, checks]);
    orders
      ..cellA1('A1').value = 'Oak'
      ..cellA1('A2').value = 'OAK'
      ..cellA1('A3').value = 'Elm'
      ..cellA1('A4').value = '0'
      ..cellA1('A5').value = 0
      ..cellA1('A8').value = 'O*K'
      ..cellA1('XFD8').value = 'oak';
    _formula(orders, 'A6', '""', 999);
    _formula(orders, 'A7', '1/0', 999);
    _formula(orders, 'A1048576', '"oak"', 999);
    _formula(flags, 'C6', '""', 999);
    for (final address in [
      'C2',
      'C3',
      'C4',
      'C5',
      'C8',
      'C1048576',
      'A17',
      'XFD17',
    ]) {
      flags.cellA1(address).value = 'keep';
    }

    final examples = <String, (String, Object)>{
      'A1': ('COUNTIFS(Orders!A:A,"oak",Flags!C:C,"keep")', 2),
      'A2': ('COUNTIFS(Orders!A:A,"o~*k",Flags!C:C,"keep")', 1),
      'A3': ('COUNTIFS(Orders!A:A,"",Flags!C:C,"")', 1048568),
      'A4': ('COUNTIFS(Orders!A:A,"=",Flags!C:C,"=")', 1048567),
      'A5': ('COUNTIFS(Orders!A:A,"<>0",Flags!C:C,"keep")', 5),
      'A6': ('COUNTIFS(Orders!8:8,"o?k",Flags!17:17,"keep")', 2),
      'A7': ('COUNTIFS(Orders!A:A,"oak",Flags!C1:C1048576,"keep")', 2),
      'A8': ('COUNTIFS(Orders!A:A,"oak",Flags!C1:C10,"keep")', '#VALUE!'),
      'A9': ('COUNTIFS(Orders!A:A,"#DIV/0!",Flags!C:C,"")', 1),
      'A10': ('COUNTIFS(Orders!A:XFD,"=",Flags!A:XFD,"=")', 17179869165),
      'A11': ('COUNTIFS(Orders!A:A,Orders!B1,Flags!C:C,"keep")', 2),
      'A12': ('COUNTIFS(Orders!A:A,"oak",Missing!C:C,"keep")', '#REF!'),
    };
    for (final entry in examples.entries) {
      _formula(checks, entry.key, entry.value.$1, 999);
    }
    final before = book.sheets.map((sheet) => sheet.allCells.length).toList();
    FormulaDepGraph(
      book,
    ).recalculate(budget: FormulaBudget(maxRangeCells: 1500));
    for (final entry in examples.entries) {
      expect(
        checks.cellA1(entry.key).value,
        entry.value.$2,
        reason: entry.value.$1,
      );
    }
    expect(book.sheets.map((sheet) => sheet.allCells.length), before);

    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    final result = reopened.sheets[2].cellA1('A7');
    expect(result.value, 2);
    reopened.sheets[1].cellA1('C1').value = 'keep';
    FormulaDepGraph(reopened).recalculate();
    expect(result.value, 3);
    FormulaDepGraph(
      reopened,
    ).recalculate(budget: FormulaBudget(maxRangeCells: 2));
    expect(result.value, 3);
  });

  test('SUMIF and AVERAGEIF align sparse numeric cells across sheets', () {
    final keys = SmlWorksheet(name: 'Keys', sheetId: 1);
    final amounts = SmlWorksheet(name: 'Amounts', sheetId: 2);
    final checks = SmlWorksheet(name: 'Checks', sheetId: 3);
    final book = SmlWorkbook(sheets: [keys, amounts, checks]);
    keys
      ..cellA1('A1').value = 'Oak'
      ..cellA1('A2').value = '0'
      ..cellA1('A3').value = 0
      ..cellA1('A5').value = 'OAK'
      ..cellA1('A1048576').value = 'oak'
      ..cellA1('XFD8').value = 'oak';
    _formula(keys, 'A4', '""', 999);
    amounts
      ..cellA1('C1').value = 4
      ..cellA1('C2').value = 6
      ..cellA1('C3').value = 8
      ..cellA1('C4').value = 10
      ..cellA1('C5').value = 0
      ..cellA1('C6').value = 12
      ..cellA1('C1048576').value = 2
      ..cellA1('B17').value = 25
      ..cellA1('XFD17').value = 17;
    _formula(amounts, 'D1', '1/0', 999);
    final examples = <String, (String, Object)>{
      'A1': ('SUMIF(Keys!A:A,"oak",Amounts!C:C)', 6),
      'A2': ('AVERAGEIF(Keys!A:A,"oak",Amounts!C1:C1048576)', 2),
      'A3': ('SUMIF(Keys!A:A,"=",Amounts!C:C)', 12),
      'A4': ('SUMIF(Keys!A:A,"",Amounts!C:C)', 22),
      'A5': ('SUMIF(Keys!A:A,"<>0",Amounts!C:C)', 34),
      'A6': ('SUMIF(Keys!A:A,"oak",Amounts!C2)', 18),
      'A7': ('AVERAGEIF(Keys!A:A,"oak",Amounts!C2)', 9),
      'A8': ('SUMIF(Keys!8:8,"oak",Amounts!17:17)', 17),
      'A9': ('SUMIF(Keys!8:8,"oak",Amounts!B17)', 0),
      'A10': ('SUMIF(Keys!A1:A5,"oak",Amounts!C:C)', 4),
      'A11': ('SUMIF(Keys!A1:A5,"oak",Amounts!C1048576)', 2),
      'A12': ('AVERAGEIF(Keys!A:A,"oak",Amounts!D:D)', '#DIV/0!'),
      'A13': ('SUMIF(Keys!A:A,Keys!B1,Amounts!C:C)', 14),
      'A14': ('AVERAGEIF(Keys!A:A,"never",Amounts!C:C)', '#DIV/0!'),
    };
    for (final entry in examples.entries) {
      _formula(checks, entry.key, entry.value.$1, 999);
    }
    final initialCellCounts = book.sheets
        .map((sheet) => sheet.allCells.length)
        .toList();
    FormulaDepGraph(
      book,
    ).recalculate(budget: FormulaBudget(maxRangeCells: 750));
    for (final entry in examples.entries) {
      expect(
        checks.cellA1(entry.key).value,
        entry.value.$2,
        reason: entry.value.$1,
      );
    }
    expect(
      book.sheets.map((sheet) => sheet.allCells.length),
      initialCellCounts,
    );

    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    final sum = reopened.sheets[2].cellA1('A1');
    expect(sum.value, 6);
    reopened.sheets[1].cellA1('C1048576').value = 3;
    FormulaDepGraph(reopened).recalculate();
    expect(sum.value, 7);
    FormulaDepGraph(
      reopened,
    ).recalculate(budget: FormulaBudget(maxRangeCells: 2));
    expect(sum.value, 7);
  });

  test('SUMIFS sums matching sparse operands across parallel ranges', () {
    final orders = SmlWorksheet(name: 'Orders', sheetId: 1);
    final totals = SmlWorksheet(name: 'Totals', sheetId: 2);
    final results = SmlWorksheet(name: 'Results', sheetId: 3);
    final book = SmlWorkbook(sheets: [orders, totals, results]);
    orders
      ..cellA1('A1').value = 'Oak'
      ..cellA1('A2').value = 'oak'
      ..cellA1('A3').value = 'elm'
      ..cellA1('A5').value = 'oak'
      ..cellA1('A6').value = '0'
      ..cellA1('A7').value = 0
      ..cellA1('A9').value = 'oak'
      ..cellA1('A1048576').value = 'OAK'
      ..cellA1('A17').value = 'oak'
      ..cellA1('XFD17').value = 'oak'
      ..cellA1('B1').value = 1
      ..cellA1('B2').value = 0
      ..cellA1('B3').value = 1
      ..cellA1('B5').value = 1
      ..cellA1('B9').value = 1
      ..cellA1('B1048576').value = 1;
    totals
      ..cellA1('C1').value = 4
      ..cellA1('C2').value = 5
      ..cellA1('C4').value = 8
      ..cellA1('C5').value = true
      ..cellA1('C9').value = '31'
      ..cellA1('A25').value = 11
      ..cellA1('XFD25').value = 12;
    _formula(orders, 'A8', '1/0', 999);
    _formula(totals, 'C3', '1/0', 999);
    totals
      ..cellA1('C6').value = 7
      ..cellA1('C7').value = 8
      ..cellA1('C8').value = 9;
    _formula(totals, 'C1048576', '2*3', 999);
    final examples = <String, (String, Object)>{
      'A1': ('SUMIFS(Totals!C:C,Orders!A:A,"oak",Orders!B:B,1)', 10),
      'A2': ('SUMIFS(Totals!C1:C1048576,Orders!A:A,"oak")', 15),
      'A3': ('SUMIFS(Totals!C:C,Orders!A1:A1048576,"oak")', 15),
      'A4': ('SUMIFS(Totals!C:C,Orders!A:A,"",Orders!B:B,"")', 8),
      'A5': ('SUMIFS(Totals!C:C,Orders!A:A,"elm",Orders!B:B,0)', 0),
      'A6': ('SUMIFS(Totals!C:C,Orders!A:A,"elm",Orders!B:B,1)', '#DIV/0!'),
      'A7': ('SUMIFS(Totals!25:25,Orders!17:17,"o?k")', 23),
      'A8': ('SUMIFS(Totals!C:C,Orders!A1:A10,"oak")', '#VALUE!'),
      'A9': ('SUMIFS(Totals!C:C,Missing!A:A,"oak")', '#REF!'),
      'A10': ('SUMIFS(Totals!C:C,Orders!A:A,Totals!C3)', 9),
      'A11': ('SUMIFS(Totals!C6:C8,Orders!A6:A8,#DIV/0!)', 9),
      'A12': ('SUMIFS(Totals!C6:C7,Orders!A6:A7,"<>0")', 7),
    };
    for (final entry in examples.entries) {
      _formula(results, entry.key, entry.value.$1, 999);
    }
    final initialCellCounts = book.sheets
        .map((sheet) => sheet.allCells.length)
        .toList();
    FormulaDepGraph(
      book,
    ).recalculate(budget: FormulaBudget(maxRangeCells: 600));
    for (final entry in examples.entries) {
      expect(
        results.cellA1(entry.key).value,
        entry.value.$2,
        reason: entry.value.$1,
      );
    }
    expect(
      book.sheets.map((sheet) => sheet.allCells.length),
      initialCellCounts,
    );

    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    final sum = reopened.sheets[2].cellA1('A1');
    expect(sum.value, 10);
    reopened.sheets[0].cellA1('B2').value = 1;
    FormulaDepGraph(reopened).recalculate();
    expect(sum.value, 15);
    FormulaDepGraph(
      reopened,
    ).recalculate(budget: FormulaBudget(maxRangeCells: 2));
    expect(sum.value, 15);
  });

  test('MINIFS and MAXIFS preserve extrema across sparse criteria ranges', () {
    final amounts = SmlWorksheet(name: 'Amounts', sheetId: 1);
    final criteria = SmlWorksheet(name: 'Criteria', sheetId: 2);
    final results = SmlWorksheet(name: 'Results', sheetId: 3);
    final book = SmlWorkbook(sheets: [amounts, criteria, results]);
    amounts
      ..cellA1('A1').value = 8
      ..cellA1('A2').value = 3
      ..cellA1('A4').value = '2'
      ..cellA1('A5').value = true
      ..cellA1('A6').value = -6
      ..cellA1('A7').value = -2
      ..cellA1('A8').value = 0
      ..cellA1('A17').value = 14
      ..cellA1('XFD17').value = 17;
    _formula(amounts, 'A9', '1/0', 999);
    _formula(amounts, 'A1048576', '2*6', 999);
    for (final (row, group, state) in [
      (1, 'Oak', 'keep'),
      (2, 'OAK', 'skip'),
      (3, 'Oak', 'keep'),
      (4, 'Oak', 'keep'),
      (5, 'Oak', 'keep'),
      (6, 'Ash', 'keep'),
      (7, 'Ash', 'keep'),
      (8, 'Oak', 'skip'),
      (9, 'Error', 'keep'),
      (1048576, 'OaK', 'keep'),
    ]) {
      criteria.cellA1('C$row').value = group;
      criteria.cellA1('D$row').value = state;
    }
    criteria
      ..cellA1('A25').value = 'yes'
      ..cellA1('XFD25').value = 'yes';
    final cases = <String, (String, Object)>{
      'A1': ('MINIFS(Amounts!A:A,Criteria!C:C,"o?k",Criteria!D:D,"keep")', 8),
      'A2': (
        'MAXIFS(Amounts!A1:A1048576,Criteria!C:C,"oak",Criteria!D:D,"keep")',
        12,
      ),
      'A3': ('MAXIFS(Amounts!A:A,Criteria!C:C,"ash")', -2),
      'A4': ('MINIFS(Amounts!A:A,Criteria!C:C,"ash")', -6),
      'A5': ('MINIFS(Amounts!A:A,Criteria!C:C,"oak")', 0),
      'A6': ('MINIFS(Amounts!A:A,Criteria!C:C,"never")', 0),
      'A7': ('MAXIFS(Amounts!A:A,Criteria!C:C,"error")', '#DIV/0!'),
      'A8': ('MINIFS(Amounts!A:A,Criteria!C1:C9,"oak")', '#VALUE!'),
      'A9': ('MINIFS(Amounts!17:17,Criteria!25:25,"yes")', 14),
      'A10': ('MAXIFS(Amounts!17:17,Criteria!25:25,"yes")', 17),
      'A11': ('MINIFS(Amounts!A1:A3,Criteria!C2:C4,"oak")', 3),
      'A12': ('MAXIFS(Amounts!A:A,Missing!C:C,"oak")', '#REF!'),
    };
    for (final entry in cases.entries) {
      _formula(results, entry.key, entry.value.$1, 999);
    }
    final initialCellCounts = book.sheets
        .map((sheet) => sheet.allCells.length)
        .toList();
    FormulaDepGraph(
      book,
    ).recalculate(budget: FormulaBudget(maxRangeCells: 800));
    for (final entry in cases.entries) {
      expect(
        results.cellA1(entry.key).value,
        entry.value.$2,
        reason: entry.value.$1,
      );
    }
    expect(
      book.sheets.map((sheet) => sheet.allCells.length),
      initialCellCounts,
    );

    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book, recalculate: false),
    );
    final maximum = reopened.sheets[2].cellA1('A2');
    expect(maximum.formula, startsWith('_xlfn.MAXIFS('));
    expect(maximum.value, 12);
    reopened.sheets[1].cellA1('D1048576').value = 'skip';
    FormulaDepGraph(reopened).recalculate();
    expect(maximum.value, 8);
    FormulaDepGraph(
      reopened,
    ).recalculate(budget: FormulaBudget(maxRangeCells: 2));
    expect(maximum.value, 8);
  });

  test('external cell caches recalculate without opening the source', () {
    const x = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
    const r =
        'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
    const workbookUri = '/xl/workbook.xml';
    final original = SmlWorkbook();
    final sheet = original.firstSheet;
    sheet.cellA1('B1').value = 7;
    _formula(sheet, 'A1', r"'[1]Other Data'!$A$1+B1", 100);
    _formula(sheet, 'A2', '[2]Other!A1', 100);
    _formula(
      sheet,
      'A3',
      r'''LEN('[1]Other Data'!A2)+IF('[1]Other Data'!A3,1,0)''',
      100,
    );
    _formula(sheet, 'A4', r"IFNA('[1]Other Data'!A4,99)", 100);
    _formula(sheet, 'A5', r"IFERROR('[1]Other Data'!A5+A5,0)", 95);
    _formula(sheet, 'A6', 'A5+B1', 101);
    _formula(sheet, 'A7', r"SUM('[1]Other Data'!A1:A5)", 102);
    _formula(
      sheet,
      'A8',
      r'''CELL("filename",'[1]Other Data'!A1)''',
      'previous',
    );
    final package = SheetSerializer().write(original, recalculate: false);
    final workbook = package.getPart(workbookUri)!;
    const nativeMetadata =
        '<mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006">'
        '<mc:Fallback/></mc:AlternateContent>'
        '<xr:revisionPtr xmlns:xr="http://schemas.microsoft.com/office/spreadsheetml/2014/revision"'
        ' revIDLastSave="0"/>';
    workbook.writeText(
      workbook
          .readText()
          .replaceFirst('<sheets>', '$nativeMetadata<sheets>')
          .replaceFirst(
            '</sheets>',
            '</sheets><externalReferences><externalReference r:id="first"/>'
                '<externalReference r:id="second"/></externalReferences><extLst/>',
          ),
    );

    // Workbook relationship order and part names are independent of indices.
    for (final (id, file, body) in [
      (
        'second',
        'externalLink1.xml',
        '<sheetNames><sheetName val="Other"/></sheetNames>'
            '<sheetDataSet><sheetData sheetId="0"><row r="1">'
            '<cell r="A1"><v>82</v></cell></row></sheetData></sheetDataSet>',
      ),
      (
        'first',
        'externalLink9.xml',
        '<sheetNames><sheetName val="Unused"/><sheetName val="Other Data"/></sheetNames>'
            '<sheetDataSet><sheetData sheetId="1">'
            '<row r="1"><cell r="A1"><v>42</v></cell></row>'
            '<row r="2"><cell r="A2" t="str"><v xml:space="preserve"> </v></cell></row>'
            '<row r="3"><cell r="A3" t="b"><v>1</v></cell></row>'
            '<row r="4"><cell r="A4" t="e"><v>#N/A</v></cell></row>'
            '</sheetData></sheetDataSet>',
      ),
    ]) {
      final uri = '/xl/externalLinks/$file';
      package
          .relationshipsFor(workbookUri)
          .add(id: id, type: '$r/externalLink', target: 'externalLinks/$file');
      package.createPart(
        uri,
        'application/vnd.openxmlformats-officedocument.spreadsheetml.externalLink+xml',
        '<externalLink xmlns="$x" xmlns:r="$r">'
                '<externalBook r:id="outside">$body</externalBook></externalLink>'
            .codeUnits,
      );
      package
          .relationshipsFor(uri)
          .add(
            id: 'outside',
            type: '$r/externalLinkPath',
            target: 'file:///missing.xlsx',
            targetMode: RelationshipTargetMode.external,
          );
    }

    final book = SheetDeserializer().read(package);
    final graph = FormulaDepGraph(book)..recalculate();
    expect(graph.circular, isEmpty);
    final values = [49, 82, 2, 99, 95, 101, 102, 'previous'];
    expect(
      List.generate(8, (i) => book.firstSheet.cellA1('A${i + 1}').value),
      values,
    );
    final saved = SheetSerializer().writeBytes(book);
    final reopened = SheetDeserializer().readBytes(saved);
    final xml = reopened.package!.getPart(workbookUri)!.readText();
    expect(xml, contains('$nativeMetadata<sheets>'));
    expect(xml, contains('</externalReferences><extLst'));
    FormulaDepGraph(reopened).recalculate();
    expect(
      List.generate(8, (i) => reopened.firstSheet.cellA1('A${i + 1}').value),
      values,
    );
    expect(
      reopened.firstSheet.cellA1('A1').formula,
      r"'[1]Other Data'!$A$1+B1",
    );
    const uri = '/xl/externalLinks/externalLink9.xml';
    expect(
      reopened.package!.getPart(uri)!.readBytes(),
      package.getPart(uri)!.readBytes(),
    );
    expect(
      reopened.package!.relationshipsFor(uri).byId('outside')!.target,
      'file:///missing.xlsx',
    );

    final editablePackage = reopened.package!;
    final externalPart = editablePackage.getPart(uri)!;
    externalPart.writeText(
      externalPart.readText().replaceFirst(
        '<sheetNames>',
        '<links:alternateUrls xmlns:links="http://schemas.microsoft.com/office/spreadsheetml/2021/extlinks2021">'
            '<links:absoluteUrl r:id="oldAbsolute"/></links:alternateUrls><sheetNames>',
      ),
    );
    editablePackage
        .relationshipsFor(uri)
        .add(
          id: 'oldAbsolute',
          type: '$r/externalLinkPath',
          target: 'file:///old%5B2%5D.xlsx',
          targetMode: RelationshipTargetMode.external,
        );
    expect(
      () => SheetSerializer().writeBytes(
        reopened,
        externalWorkbookFiles: {1: 'Link Copy.xlsx', 2: '../outside.xlsx'},
      ),
      throwsArgumentError,
    );
    expect(
      editablePackage.relationshipsFor(uri).byId('outside')!.target,
      'file:///missing.xlsx',
    );
    final relinked = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        reopened,
        externalWorkbookFiles: {1: 'Link Copy.xlsx'},
      ),
    );
    final output = relinked.package!;
    expect(
      output.relationshipsFor(uri).byId('outside')!.target,
      'Link%20Copy.xlsx',
    );
    expect(output.relationshipsFor(uri).byId('oldAbsolute'), isNull);
    expect(output.getPart(uri)!.readText(), isNot(contains('alternateUrls')));
    expect(
      output
          .relationshipsFor('/xl/externalLinks/externalLink1.xml')
          .byId('outside')!
          .target,
      'file:///missing.xlsx',
    );
    FormulaDepGraph(relinked).recalculate();
    expect(
      List.generate(8, (i) => relinked.firstSheet.cellA1('A${i + 1}').value),
      values,
    );
  });

  for (final reverse in [false, true]) {
    test('unsupported dependencies retain every cache; reverse=$reverse', () {
      final book = SmlWorkbook();
      final sheet = book.firstSheet;
      final values = <String, (String, num)>{
        'A1': ('A2*2', 83),
        'A2': ('UNMODELED(2)', 41),
        'A3': ('A1+5', 97),
        'A4': ('2+3', 999),
      };
      for (final key in reverse ? values.keys.toList().reversed : values.keys) {
        final (formula, cache) = values[key]!;
        _formula(sheet, key, formula, cache);
      }
      final graph = FormulaDepGraph(book)..recalculate();
      expect(graph.circular, isEmpty);
      expect(sheet.cellA1('A1').value, 83);
      expect(sheet.cellA1('A2').value, 41);
      expect(sheet.cellA1('A3').value, 97);
      expect(sheet.cellA1('A4').value, 5);
      graph.recalculate();
      expect(sheet.cellA1('A1').value, 83);
      expect(sheet.cellA1('A3').value, 97);
    });
  }

  for (final formula in [
    'A1+1',
    '-A1',
    'SUM(A1:A2)',
    'COUNT(A1:A2)',
    'COUNTA(A1:A2)',
    'ISERROR(A1)',
    'ISNUMBER(A1)',
    'AND(A1,TRUE)',
    'CONCAT(A1,"tail")',
    'IFERROR(A1,0)',
    'IFNA(A1,0)',
    'IF(A1,1,0)',
    'IF(A1:A2,1,0)',
    'IFERROR(A1:A2,0)',
    '(A1:A2)+0',
    '-(A1:A2)',
    'LET(values,A1:A2,COUNT(values))',
    'SUM(IF(TRUE,A1:A2,A3:A4))',
    'INDIRECT("A1")+1',
    'SUM(INDIRECT("A1:A2"))',
    'OFFSET(B1,0,-1)+1',
    'SUM(OFFSET(B1,0,-1,2,1))',
  ]) {
    test('unsupported capability survives nested consumption: $formula', () {
      final book = SmlWorkbook();
      final sheet = book.firstSheet;
      _formula(sheet, 'D1', formula, 'authored', type: SmlCellType.string);
      _formula(sheet, 'A1', 'UNMODELED(2)', 41);
      sheet.cellA1('A2').value = 3;
      FormulaDepGraph(book).recalculate();
      expect(sheet.cellA1('D1').value, 'authored');
      expect(sheet.cellA1('D1').type, SmlCellType.string);
      expect(sheet.cellA1('A1').value, 41);
    });
  }

  for (final formula in [
    'COUNT(UNMODELED(2))',
    'ISERROR(UNMODELED(2))',
    'IFERROR(COUNT(UNMODELED(2)),0)',
    'AND(TRUE,UNMODELED(2))',
  ]) {
    test('own nested unsupported expression retains cache: $formula', () {
      final book = SmlWorkbook();
      final cell = _formula(book.firstSheet, 'A1', formula, 71);
      FormulaDepGraph(book).recalculate();
      expect(cell.value, 71);
    });
  }

  test(
    'cross-sheet runtime references read fresh values in their own scope',
    () {
      final book = SmlWorkbook(
        sheets: [
          SmlWorksheet(name: 'Summary', sheetId: 1),
          SmlWorksheet(name: "O'Brien Data", sheetId: 2),
        ],
      );
      final summary = book.firstSheet;
      final data = book.sheets[1];
      _formula(summary, 'A1', 'INDIRECT("\'O\'\'Brien Data\'!A1")', 99);
      _formula(summary, 'A2', "OFFSET('O''Brien Data'!B1,0,-1)", 99);
      _formula(summary, 'A3', "SUM(OFFSET('O''Brien Data'!B1:B2,0,-1))", 99);
      _formula(data, 'A1', '2+3', 71);
      data.cellA1('A2').value = 7;
      final graph = FormulaDepGraph(book)..recalculate();
      expect(graph.circular, isEmpty);
      expect(summary.cellA1('A1').value, 5);
      expect(summary.cellA1('A2').value, 5);
      expect(summary.cellA1('A3').value, 12);

      data.cellA1('A1').formula = 'UNMODELED(2)';
      _formula(summary, 'A1', 'INDIRECT("\'O\'\'Brien Data\'!A1")', 88);
      _formula(summary, 'A2', "OFFSET('O''Brien Data'!B1,0,-1)", 89);
      _formula(summary, 'A3', "SUM('O''Brien Data'!A1:A2)", 90);
      graph.recalculate();
      expect(summary.cellA1('A1').value, 88);
      expect(summary.cellA1('A2').value, 89);
      expect(summary.cellA1('A3').value, 90);
      expect(data.cellA1('A1').value, 5);
    },
  );

  test(
    'OFFSET reads the target and does not evaluate its address argument',
    () {
      final book = SmlWorkbook();
      final sheet = book.firstSheet;
      _formula(sheet, 'A1', 'OFFSET(A1,1,0)', 88);
      sheet.cellA1('A2').value = 6;
      _formula(sheet, 'B1', 'UNMODELED(2)', 71);
      _formula(sheet, 'B2', 'OFFSET(B1,1,0)', 99);
      final graph = FormulaDepGraph(book)..recalculate();
      expect(sheet.cellA1('A1').value, 6);
      expect(sheet.cellA1('B1').value, 71);
      expect(sheet.cellA1('B2').value, '#CIRC!');
      expect(graph.circular, {'Sheet1!B2'});
    },
  );

  for (final dynamicFormula in ['INDIRECT("A1")', 'OFFSET(A2,-1,0)']) {
    test(
      'runtime cycles invalidate all participating caches: $dynamicFormula',
      () {
        final book = SmlWorkbook();
        final sheet = book.firstSheet;
        _formula(sheet, 'A1', 'A2+1', 11);
        _formula(sheet, 'A2', dynamicFormula, 22);
        _formula(sheet, 'A3', 'IFERROR(A1,7)', 33);
        final graph = FormulaDepGraph(book)..recalculate();
        expect(graph.circular, {'Sheet1!A1', 'Sheet1!A2'});
        expect(sheet.cellA1('A1').value, '#CIRC!');
        expect(sheet.cellA1('A2').value, '#CIRC!');
        expect(sheet.cellA1('A1').type, SmlCellType.error);
        expect(sheet.cellA1('A2').type, SmlCellType.error);
        expect(sheet.cellA1('A3').value, 7);
      },
    );
  }

  test('unused dynamic branches cannot manufacture a cycle', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    _formula(sheet, 'A1', 'IF(B1,A2,7)', 99);
    _formula(sheet, 'A2', 'A1+1', 88);
    _formula(sheet, 'B1', '1>2', true);
    final graph = FormulaDepGraph(book)..recalculate();
    expect(graph.circular, isEmpty);
    expect(sheet.cellA1('A1').value, 7);
    expect(sheet.cellA1('A2').value, 8);
    expect(sheet.cellA1('B1').value, false);
  });

  test('ordinary native errors are recalculated and remain handleable', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    _formula(sheet, 'A1', '1/0', 41);
    _formula(sheet, 'B1', 'A1+1', 87);
    _formula(sheet, 'C1', 'IFERROR(A1,7)', 99);
    _formula(sheet, 'D1', 'ISERROR(A1)', false);
    _formula(sheet, 'E1', 'IF(FALSE,UNMODELED(2),8)', 99);
    _formula(sheet, 'F1', 'IFERROR("#REF!",7)', 99);
    _formula(sheet, 'G1', 'INDIRECT(A1)', 99);
    FormulaDepGraph(book).recalculate();
    expect(sheet.cellA1('A1').value, '#DIV/0!');
    expect(sheet.cellA1('B1').value, '#DIV/0!');
    expect(sheet.cellA1('A1').type, SmlCellType.error);
    expect(sheet.cellA1('B1').type, SmlCellType.error);
    expect(sheet.cellA1('C1').value, 7);
    expect(sheet.cellA1('D1').value, true);
    expect(sheet.cellA1('E1').value, 8);
    expect(sheet.cellA1('F1').value, '#REF!');
    expect(sheet.cellA1('F1').type, SmlCellType.string);
    expect(sheet.cellA1('G1').value, '#DIV/0!');
    expect(sheet.cellA1('G1').type, SmlCellType.error);
  });

  test(
    'disabling preservation exposes unsupported results to all dependents',
    () {
      final book = SmlWorkbook();
      final sheet = book.firstSheet;
      _formula(sheet, 'A1', 'UNMODELED(2)', 41);
      _formula(sheet, 'A2', 'A1+1', 87);
      _formula(sheet, 'A3', 'A2+1', null);
      FormulaDepGraph(book).recalculate(keepCachedOnUnsupported: false);
      for (final address in ['A1', 'A2', 'A3']) {
        expect(sheet.cellA1(address).value, '#NAME?');
        expect(sheet.cellA1(address).type, SmlCellType.error);
      }
    },
  );

  test(
    'strict XLSX recalculation retains typed native errors for unparsed formulas',
    () {
      final book = SmlWorkbook();
      final sheet = book.firstSheet;
      const formula = '-Unknown transport operator. Thank you.';
      _formula(sheet, 'A1', formula, '#NAME?', type: SmlCellType.error);
      _formula(sheet, 'A2', formula, '#NAME?', type: SmlCellType.string);
      _formula(sheet, 'A3', 'IFERROR(A1,7)', 41);
      _formula(sheet, 'A4', '1/0', '#NAME?', type: SmlCellType.error);
      final source = SheetSerializer().writeBytes(book, recalculate: false);
      final imported = SheetDeserializer().readBytes(source);
      FormulaDepGraph(imported).recalculate(keepCachedOnUnsupported: false);

      final saved = SheetSerializer().writeBytes(imported, recalculate: false);
      final reopened = SheetDeserializer().readBytes(saved).firstSheet;
      expect(reopened.cellA1('A1').formula, formula);
      expect(reopened.cellA1('A1').type, SmlCellType.error);
      expect(reopened.cellA1('A1').value, '#NAME?');
      expect(reopened.cellA1('A2').value, startsWith('#ERROR!'));
      expect(reopened.cellA1('A3').value, '#NAME?');
      expect(reopened.cellA1('A4').value, '#DIV/0!');
    },
  );

  test('a missing dependent cache receives an explicit unsupported error', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    _formula(sheet, 'A1', 'UNMODELED(2)', 41);
    _formula(sheet, 'A2', 'A1+1', null);
    FormulaDepGraph(book).recalculate();
    expect(sheet.cellA1('A1').value, 41);
    expect(sheet.cellA1('A2').value, '#NAME?');
    expect(sheet.cellA1('A2').type, SmlCellType.error);
  });

  for (final formula in [
    'OFFSET(A1,-1,0)',
    'OFFSET(A1,0,-1)',
    'OFFSET(A1,0,0,0,1)',
    'OFFSET(Missing!A1,0,0)',
    'INDIRECT("Missing!A1")',
    'INDIRECT("A0")',
    'INDIRECT("XFE1")',
    'INDIRECT("A1+2")',
  ]) {
    test('invalid dynamic target is a genuine reference error: $formula', () {
      final book = SmlWorkbook();
      final cell = _formula(book.firstSheet, 'B1', formula, 41);
      FormulaDepGraph(book).recalculate();
      expect(cell.value, '#REF!');
      expect(cell.type, SmlCellType.error);
    });
  }

  for (final formula in [
    'INDIRECT("R2C1",FALSE)',
    'INDIRECT("[1]Data!B2")',
    'INDIRECT("Table1[Amount]")',
  ]) {
    test(
      'unsupported dynamic reference preserves dependent caches: $formula',
      () {
        final book = SmlWorkbook();
        final sheet = book.firstSheet;
        _formula(sheet, 'A1', formula, 41);
        _formula(sheet, 'A2', 'A1+1', 87);
        FormulaDepGraph(book).recalculate();
        expect(sheet.cellA1('A1').value, 41);
        expect(sheet.cellA1('A2').value, 87);
      },
    );
  }

  test(
    'imported scalar cache types survive three direct/isolate saves',
    () async {
      final package = OpcPackage.openBytes(
        File(
          'test/fixtures/fidelity/sheet-rename-native.xlsx',
        ).readAsBytesSync(),
      );
      const worksheet = '/xl/worksheets/sheet2.xml';
      // Independently authored native values intentionally disagree with a
      // calculation using A1's stale 41. Expected caches are never derived from
      // the serializer under test.
      package.getPart(worksheet)!.writeText('''
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetData>
    <row r="1"><c r="A1"><f>UNMODELED(2)</f><v>41</v></c></row>
    <row r="2"><c r="A2"><f>A1*2</f><v>87</v></c></row>
    <row r="3"><c r="A3" t="b"><f>A1&gt;0</f><v>0</v></c></row>
    <row r="4"><c r="A4" t="str"><f>A1&amp;"text"</f><v>0007</v></c></row>
    <row r="5"><c r="A5" t="e"><f>A1+1</f><v>#N/A</v></c></row>
    <row r="6"><c r="A6" t="str"><f>A1&amp;"error"</f><v>#REF!</v></c></row>
    <row r="7"><c r="A7" t="str"><f>A1&amp;"empty"</f><v></v></c></row>
    <row r="8"><c r="A8"><f>A2+1</f><v>101</v></c></row>
  </sheetData>
</worksheet>''');
      var book = SheetDeserializer().read(package);
      final expected = <String, (String?, String, String)>{
        'A1': (null, '41', 'UNMODELED(2)'),
        'A2': (null, '87', 'A1*2'),
        'A3': ('b', '0', 'A1>0'),
        'A4': ('str', '0007', 'A1&"text"'),
        'A5': ('e', '#N/A', 'A1+1'),
        'A6': ('str', '#REF!', 'A1&"error"'),
        'A7': ('str', '', 'A1&"empty"'),
        'A8': (null, '101', 'A2+1'),
      };
      for (var cycle = 0; cycle < 3; cycle++) {
        final bytes = cycle == 1
            ? await OfficeIsolateSave.workbook(book)
            : SheetSerializer().writeBytes(book);
        final saved = OpcPackage.openBytes(bytes);
        final root = XmlDocument.parse(
          saved.getPart(worksheet)!.readText(),
        ).root!;
        final cells = root
            .firstChild('sheetData')!
            .childrenNamed('row')
            .expand((row) => row.childrenNamed('c'));
        for (final entry in expected.entries) {
          final cell = cells.singleWhere(
            (cell) => cell.getAttribute('r') == entry.key,
          );
          final (type, value, formula) = entry.value;
          expect(
            cell.firstChild('f')!.text,
            formula,
            reason: '${entry.key} cycle $cycle',
          );
          expect(
            cell.getAttribute('t'),
            type,
            reason: '${entry.key} cycle $cycle',
          );
          final savedValue = cell.firstChild('v')!.text;
          expect(
            type == null ? double.parse(savedValue) : savedValue,
            type == null ? double.parse(value) : value,
            reason: '${entry.key} cycle $cycle',
          );
        }
        book = SheetDeserializer().read(saved);
      }
    },
  );
}
