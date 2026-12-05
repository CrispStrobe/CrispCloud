import 'dart:math' as math;

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late SmlWorkbook workbook;
  late SmlWorksheet data;
  late SmlWorksheet checks;
  const database = 'Data!A1:D6';
  const fruit = 'Data!F1:F2';
  const apricot = 'Data!H1:H2';
  const noMatch = 'Data!L1:L2';

  setUp(() {
    data = SmlWorksheet(name: 'Data', sheetId: 1);
    checks = SmlWorksheet(name: 'Checks', sheetId: 2);
    workbook = SmlWorkbook(sheets: [data, checks]);
    const records = <List<Object?>>[
      ['Item', 'Group', 'Amount', 'Label'],
      ['Apple', 'Fruit', 2, 'first'],
      ['Apricot', 'Fruit', 4, 'second'],
      ['Berry', 'Fruit', 8, null],
      ['Celery', 'Vegetable', 10, 'text'],
      ['Fig', 'Fruit', 12, 'third'],
    ];
    for (final (row, fields) in records.indexed) {
      for (final (column, field) in fields.indexed) {
        if (field != null) data.cell(SmlCellRef(column, row)).value = field;
      }
    }
    data
      ..cellA1('F1').value = 'GROUP'
      ..cellA1('F2').value = 'fruit'
      ..cellA1('G1').value = 'Item'
      ..cellA1('G2').value = 'ap'
      ..cellA1('H1').value = 'Item'
      ..cellA1('H2').formula = '"=Apricot"'
      ..cellA1('I1').value = 'Amount'
      ..cellA1('J1').value = 'Amount'
      ..cellA1('I2').value = '>2'
      ..cellA1('J2').value = '<12'
      ..cellA1('I3').value = '>=10'
      ..cellA1('J3').value = '<=12'
      ..cellA1('K1').value = 'Item'
      ..cellA1('L1').value = 'Group'
      ..cellA1('L2').value = 'Beverage';
  });

  Object? eval(String formula, {FormulaBudget? budget}) => evaluateFormula(
    formula,
    FormulaContext(
      workbook: workbook,
      sheet: checks,
      origin: const SmlCellRef(0, 0),
      budget: budget,
    ),
  );

  test('DSUM joins rows with OR, fields with AND and counts records once', () {
    expect(eval('DSUM($database,"amount",$fruit)'), 26);
    expect(eval('DSUM($database,3,Data!I1:J3)'), 34);
    expect(eval('DSUM($database,3,Data!G1:G2)'), 6);
    expect(eval('DSUM($database,3,Data!K1:K2)'), 36);
    expect(eval('DSUM($database,3,$noMatch)'), 0);
    data.cellA1('L1').value = 'Grp';
    expect(eval('DSUM($database,3,$noMatch)'), 0);
    expect(eval('DSUM($database,0,$fruit)'), '#VALUE!');
    expect(eval('DSUM($database,"unknown",$fruit)'), '#VALUE!');
  });

  test('DAVERAGE skips nonnumeric fields and rejects an empty selection', () {
    data.cellA1('C3').value = '4';
    expect(eval('DAVERAGE($database,"Amount",$fruit)'), closeTo(22 / 3, 1e-12));
    expect(eval('DAVERAGE($database,"Amount",$noMatch)'), '#DIV/0!');
  });

  test('DCOUNT uses numeric cells or whole records for an omitted field', () {
    data
      ..cellA1('C3').value = '4'
      ..cellA1('C4').value = true;
    expect(eval('DCOUNT($database,3,$fruit)'), 2);
    expect(eval('DCOUNT($database,,$fruit)'), 4);
  });

  test(
    'DCOUNTA includes empty text and errors, while skipping unused cells',
    () {
      expect(eval('DCOUNTA($database,"Label",$fruit)'), 3);
      expect(eval('DCOUNTA($database,,$fruit)'), 4);
      data.cellA1('D4').formula = '""';
      data.cellA1('D6')
        ..value = '#N/A'
        ..type = SmlCellType.error;
      expect(eval('DCOUNTA($database,"Label",$fruit)'), 4);
    },
  );

  test('DMAX applies case-insensitive wildcard and exact-name criteria', () {
    data.cellA1('G2').value = 'A*';
    expect(eval('DMAX($database,"amount",Data!G1:G2)'), 4);
    expect(eval('DMAX($database,3,$apricot)'), 4);
    expect(eval('DMAX($database,3,$noMatch)'), 0);
  });

  test('DMIN uses numeric criteria and skips a nonnumeric result field', () {
    expect(eval('DMIN($database,3,Data!I1:J2)'), 4);
    data.cellA1('C3').value = '4';
    expect(eval('DMIN($database,3,$fruit)'), 2);
    expect(eval('DMIN($database,3,$noMatch)'), 0);
  });

  test('DPRODUCT multiplies numeric results and returns zero on no match', () {
    expect(eval('DPRODUCT($database,3,$fruit)'), 768);
    expect(eval('DPRODUCT($database,3,$noMatch)'), 0);
  });

  test('DSTDEV uses a sample and needs at least two numbers', () {
    expect(
      eval('DSTDEV($database,3,$fruit)'),
      closeTo(math.sqrt(59 / 3), 1e-12),
    );
    expect(eval('DSTDEV($database,3,$apricot)'), '#DIV/0!');
  });

  test('DSTDEVP uses the population and permits one observation', () {
    expect(
      eval('DSTDEVP($database,3,$fruit)'),
      closeTo(math.sqrt(14.75), 1e-12),
    );
    expect(eval('DSTDEVP($database,3,$apricot)'), 0);
  });

  test('DVAR calculates sample variance for matched records', () {
    expect(eval('DVAR($database,3,$fruit)'), closeTo(59 / 3, 1e-12));
    expect(eval('DVAR($database,3,$apricot)'), '#DIV/0!');
  });

  test('DVARP calculates population variance for matched records', () {
    expect(eval('DVARP($database,3,$fruit)'), 14.75);
    expect(eval('DVARP($database,3,$apricot)'), 0);
  });

  test(
    'DGET returns one field and differentiates zero and multiple matches',
    () {
      expect(eval('DGET($database,"Label",$apricot)'), 'second');
      expect(eval('DGET($database,3,$fruit)'), '#NUM!');
      expect(eval('DGET($database,3,$noMatch)'), '#VALUE!');
      data.cellA1('H2').formula = '"=Berry"';
      expect(eval('DGET($database,"Label",$apricot)'), '#VALUE!');
    },
  );

  test(
    'calculated database criteria fill relative references for each record',
    () {
      data.cellA1('M1').value = 'Calculated filter';
      data.cellA1('M2').value = 1;
      expect(eval('DSUM($database,3,Data!M1:M2)'), 36);
      data.cellA1('M2').formula = '1';
      expect(eval('DSUM($database,3,Data!M1:M2)'), 36);
      data.cellA1('M2').formula = r'AND(C2>=7,$B2="Fruit")';
      expect(eval('DSUM($database,3,Data!M1:M2)'), 20);

      checks.cellA1('A1').formula = 'DSUM($database,3,Data!M1:M2)';
      data.cellA1('C4').formula = 'C2+3';
      FormulaDepGraph(workbook).recalculate();
      expect(checks.cellA1('A1').value, 12);
      data.cellA1('C2').value = 5;
      FormulaDepGraph(workbook).recalculate();
      expect(checks.cellA1('A1').value, 20);
    },
  );

  test('database criteria and record scans share the formula budget', () {
    final evaluation = eval(
      'DCOUNT($database,,$fruit)',
      budget: FormulaBudget(maxRangeCells: 8),
    );
    expect(evaluation, startsWith('#ERROR!'));
  });
}
