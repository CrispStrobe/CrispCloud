import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late SmlWorkbook workbook;
  late SmlWorksheet data;
  late SmlWorksheet results;

  setUp(() {
    data = SmlWorksheet(name: 'Data', sheetId: 1);
    results = SmlWorksheet(name: 'Results', sheetId: 2);
    workbook = SmlWorkbook(sheets: [data, results]);
    for (final (row, value) in [5, 1, 7, 5, 9].indexed) {
      data.cell(SmlCellRef(0, row)).value = value;
    }
    data
      ..cellA1('A6').value = '8'
      ..cellA1('A7').value = true
      ..cellA1('B1').value = 1
      ..cellA1('B2').value = 2
      ..cellA1('B3').value = 3
      ..cellA1('B4').value = 4
      ..cellA1('C1').value = 3
      ..cellA1('C2').value = 1
      ..cellA1('C3').value = 'ignored'
      ..cellA1('C4').value = -3;
    data.cellA1('D1')
      ..type = SmlCellType.error
      ..value = '#DIV/0!';
  });

  Object? eval(String formula, {FormulaBudget? budget}) =>
      FormulaErrorValue.unwrap(
        evaluateFormulaForCache(
          formula,
          FormulaContext(
            workbook: workbook,
            sheet: results,
            origin: const SmlCellRef(0, 0),
            budget: budget,
          ),
        ),
      );

  test('LARGE counts duplicate positions and ignores text in ranges', () {
    expect(eval('LARGE(Data!A1:A7,3)'), 5);
    expect(eval('LARGE(Data!A1:A7,1.5)'), 7);
    expect(
      eval('LARGE(Data!A1:A7,{1,2})'),
      isA<FormulaSpill>().having((spill) => spill.rows, 'rows', [
        [9, 7],
      ]),
    );
    expect(eval('LARGE(Data!A1:A7,6)'), '#NUM!');
    expect(eval('LARGE(Data!A1:A7,"bad")'), '#VALUE!');
    expect(eval('LARGE(Data!D1:D2,1)'), '#DIV/0!');
  });

  test('SMALL truncates a fractional position and supports whole columns', () {
    expect(eval('SMALL(Data!A1:A7,2.9)'), 5);
    expect(
      eval('SMALL(Data!B:B,1)', budget: FormulaBudget(maxRangeCells: 80)),
      1,
    );
    expect(eval('SMALL(Data!E1:E2,1)'), '#NUM!');
    expect(eval('SMALL(Data!B1:B4,0)'), '#NUM!');
  });

  test('PERCENTILE.INC interpolates and accepts extrema', () {
    expect(eval('PERCENTILE.INC(Data!B1:B4,0.3)'), closeTo(1.9, 1e-12));
    expect(eval('PERCENTILE.INC(Data!B1:B4,0)'), 1);
    expect(eval('PERCENTILE.INC(Data!B1:B4,1)'), 4);
    expect(eval('PERCENTILE.INC(Data!B1:B4,1.1)'), '#NUM!');
  });

  test('PERCENTILE.EXC bounds interpolation to supported positions', () {
    expect(eval('PERCENTILE.EXC(Data!B1:B4,0.3)'), 1.5);
    expect(eval('PERCENTILE.EXC(Data!B1:B4,0.2)'), 1);
    expect(eval('PERCENTILE.EXC(Data!B1:B4,0.8)'), 4);
    expect(eval('PERCENTILE.EXC(Data!B1:B4,0.1)'), '#NUM!');
  });

  test('QUARTILE.INC truncates the selector and includes maximum', () {
    expect(eval('QUARTILE.INC(Data!B1:B4,1.9)'), 1.75);
    expect(eval('QUARTILE.INC(Data!B1:B4,4)'), 4);
    expect(eval('QUARTILE.INC(Data!B1:B4,5)'), '#NUM!');
  });

  test('QUARTILE.EXC interpolates internal quartiles only', () {
    expect(eval('QUARTILE.EXC(Data!B1:B4,3)'), 3.75);
    expect(eval('QUARTILE.EXC(Data!B1:B4,0)'), '#NUM!');
    expect(eval('QUARTILE.EXC(Data!B1:B4,4)'), '#NUM!');
  });

  test('RANK.EQ shares the best tied rank and detects a missing value', () {
    expect(eval('RANK.EQ(5,Data!A1:A7)'), 3);
    expect(eval('RANK.EQ(5,Data!A1:A7,1)'), 2);
    expect(eval('RANK.EQ(6,Data!A1:A7)'), '#N/A');
  });

  test('RANK.AVG averages ties and honors ascending order', () {
    expect(eval('RANK.AVG(5,Data!A1:A7)'), 3.5);
    expect(eval('RANK.AVG(5,Data!A1:A7,-1)'), 2.5);
    expect(eval('RANK.AVG(2,Data!B1:B4)'), 3);
    expect(
      eval('RANK.AVG({5;9},Data!A1:A7)'),
      isA<FormulaSpill>().having((spill) => spill.rows, 'rows', [
        [3.5],
        [1],
      ]),
    );
    expect(eval('RANK.AVG(6,Data!A1:A7)'), '#N/A');
  });

  test(
    'CORREL keeps paired positions across missing data and whole columns',
    () {
      expect(eval('CORREL(Data!B1:B4,Data!C1:C4)'), closeTo(-1, 1e-12));
      expect(
        eval(
          'CORREL(Data!B:B,Data!C:C)',
          budget: FormulaBudget(maxRangeCells: 80),
        ),
        closeTo(-1, 1e-12),
      );
      expect(eval('CORREL(Data!B1:B3,Data!C1:C4)'), '#N/A');
      expect(eval('CORREL(Data!B1:B1,Data!C1:C1)'), '#DIV/0!');
      expect(eval('CORREL(Data!B1:B4,Data!D1:D4)'), '#DIV/0!');
    },
  );

  test(
    'GEOMEAN coerces direct numbers and ignores ranged text and booleans',
    () {
      expect(eval('GEOMEAN(2,"8")'), closeTo(4, 1e-12));
      expect(eval('GEOMEAN(Data!A5:A7)'), 9);
      expect(eval('GEOMEAN(1,0)'), '#NUM!');
      expect(eval('GEOMEAN("bad",2)'), '#VALUE!');
    },
  );

  test('HARMEAN computes reciprocal mean and rejects nonpositive inputs', () {
    expect(eval('HARMEAN(2,3)'), closeTo(2.4, 1e-12));
    expect(eval('HARMEAN(TRUE,"4")'), closeTo(1.6, 1e-12));
    expect(eval('HARMEAN(Data!A5:A7)'), 9);
    expect(eval('HARMEAN(2,-3)'), '#NUM!');
  });

  test('TRIMMEAN removes an equal number from both tails', () {
    expect(eval('TRIMMEAN(Data!A1:A7,0.6)'), closeTo(17 / 3, 1e-12));
    expect(eval('TRIMMEAN(Data!B1:B4,0.24)'), 2.5);
    expect(eval('TRIMMEAN(Data!B1:B4,1)'), '#NUM!');
    expect(eval('TRIMMEAN(Data!B1:B4,-0.1)'), '#NUM!');
  });

  test(
    'statistics recalculate whole-axis data without creating empty cells',
    () {
      data.cellA1('Z900000').value = 16;
      final cell = results.cellA1('A1')..formula = 'LARGE(Data!Z:Z,1)';
      final occupied = data.allCells.length;
      final smallBudget = FormulaBudget(maxRangeCells: 80);
      FormulaDepGraph(workbook).recalculate(budget: smallBudget);
      expect(cell.value, 16);
      expect(data.allCells.length, occupied);
      expect(smallBudget.rangeCells, lessThan(80));
      data.cellA1('Z900000').value = 32;
      FormulaDepGraph(workbook).recalculate();
      expect(cell.value, 32);
    },
  );
}
