import 'dart:math' as math;

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late SmlWorkbook workbook;
  late SmlWorksheet data;
  late SmlWorksheet checks;

  setUp(() {
    data = SmlWorksheet(name: 'Data', sheetId: 1);
    checks = SmlWorksheet(name: 'Checks', sheetId: 2);
    workbook = SmlWorkbook(sheets: [data, checks]);
    for (final (row, value) in [3, 5, 7, 10].indexed) {
      data.cell(SmlCellRef(0, row)).value = value;
      data.cell(SmlCellRef(1, row)).value = row + 1;
    }
  });

  Object? eval(String formula, {FormulaBudget? budget}) =>
      FormulaErrorValue.unwrap(
        evaluateFormulaForCache(
          formula,
          FormulaContext(
            workbook: workbook,
            sheet: checks,
            origin: const SmlCellRef(0, 0),
            budget: budget,
          ),
        ),
      );

  test('SLOPE calculates the least-squares rate over paired positions', () {
    data
      ..cellA1('A5').value = '12'
      ..cellA1('B5').value = 100
      ..cellA1('A6').value = true
      ..cellA1('B6').value = 200
      ..cellA1('A7').value = 500;
    expect(eval('SLOPE(Data!A1:A7,Data!B1:B7)'), closeTo(2.3, 1e-12));
    expect(eval('SLOPE(Data!A1:A4,Data!B1:B3)'), '#N/A');
    expect(eval('SLOPE({3,5,7,10},{1;2;3;4})'), closeTo(2.3, 1e-12));
    expect(eval('SLOPE({3,5,7,10},{2,2,2,2})'), '#DIV/0!');
  });

  test('INTERCEPT predicts the response at an independent value of zero', () {
    expect(eval('INTERCEPT(Data!A1:A4,Data!B1:B4)'), closeTo(0.5, 1e-12));
    expect(eval('INTERCEPT(Data!E1:E4,Data!F1:F4)'), '#DIV/0!');
    expect(eval('INTERCEPT(Data!A1:A4,{1;1;1;1})'), '#DIV/0!');
  });

  test('FORECAST extrapolates and checks the requested observation', () {
    expect(eval('FORECAST(6,Data!A1:A4,Data!B1:B4)'), closeTo(14.3, 1e-12));
    expect(eval('FORECAST("unknown",Data!A1:A4,Data!B1:B4)'), '#VALUE!');
    expect(eval('FORECAST(6,Data!A1:A4,Data!B1:B2)'), '#N/A');
  });

  test(
    'FORECAST.LINEAR preserves close x differences and lifts a target array',
    () {
      const knownY = '{2,4,6}';
      const knownX = '{1000000000000000,1000000000000001,1000000000000002}';
      expect(eval('FORECAST.LINEAR(1000000000000003,$knownY,$knownX)'), 8);
      expect(
        eval(
          'FORECAST.LINEAR({1000000000000003,1000000000000004},$knownY,$knownX)',
        ),
        isA<FormulaSpill>().having((spill) => spill.rows, 'rows', [
          [8, 10],
        ]),
      );
    },
  );

  test('RSQ returns squared correlation and rejects zero variance', () {
    expect(eval('RSQ(Data!A1:A4,Data!B1:B4)'), closeTo(132.25 / 133.75, 1e-12));
    expect(eval('RSQ(Data!A1:A4,{4;4;4;4})'), '#DIV/0!');
    expect(eval('RSQ(Data!E1:E4,Data!F1:F4)'), '#DIV/0!');
  });

  test('STEYX uses residual variance with two fitted degrees of freedom', () {
    expect(
      eval('STEYX(Data!A1:A4,Data!B1:B4)'),
      closeTo(math.sqrt(0.15), 1e-12),
    );
    expect(eval('STEYX({2,4,6},{1,2,3})'), closeTo(0, 1e-12));
    expect(eval('STEYX(Data!A1:A2,Data!B1:B2)'), '#DIV/0!');
    expect(eval('STEYX(Data!A1:A4,Data!B1:B3)'), '#N/A');
  });

  test('COVARIANCE.P divides by all valid pairs, including one pair', () {
    expect(eval('_xlfn.COVARIANCE.P(Data!A1:A4,Data!B1:B4)'), 2.875);
    expect(eval('COVARIANCE.P(Data!A1,Data!B1)'), 0);
    expect(eval('COVARIANCE.P(TRUE,2)'), '#DIV/0!');
    expect(eval('COVARIANCE.P(Data!E1:E4,Data!F1:F4)'), '#DIV/0!');
  });

  test('COVARIANCE.S applies the sample denominator and propagates errors', () {
    expect(
      eval('COVARIANCE.S(Data!A1:A4,Data!B1:B4)'),
      closeTo(11.5 / 3, 1e-12),
    );
    expect(eval('COVARIANCE.S(Data!A1,Data!B1)'), '#DIV/0!');
    data.cellA1('B4')
      ..type = SmlCellType.error
      ..value = '#REF!';
    expect(eval('COVARIANCE.S(Data!A1:A4,Data!B1:B4)'), '#REF!');
  });

  test('PEARSON preserves the sign of the paired correlation', () {
    expect(eval('PEARSON({4,3,2,1},{1,2,3,4})'), closeTo(-1, 1e-12));
    expect(eval('PEARSON({1,1,1},{1,2,3})'), '#DIV/0!');
    expect(eval('PEARSON({1,2},{1,2,3})'), '#N/A');
  });

  test('STANDARDIZE computes z-scores and broadcasts elementwise errors', () {
    expect(eval('STANDARDIZE("42",40,1.5)'), closeTo(4 / 3, 1e-12));
    expect(eval('STANDARDIZE(42,40,0)'), '#NUM!');
    expect(eval('STANDARDIZE(42,40,-1)'), '#NUM!');
    expect(
      eval('STANDARDIZE({2;4;6},2,{2,0})'),
      isA<FormulaSpill>().having((spill) => spill.rows, 'rows', [
        [0, '#NUM!'],
        [1, '#NUM!'],
        [2, '#NUM!'],
      ]),
    );
  });

  test('SKEW applies the sample correction and ignores text references', () {
    expect(
      eval('SKEW({3,4,5,2,3,4,5,6,4,7})'),
      closeTo(0.359543071406797, 1e-12),
    );
    expect(eval('SKEW(1,1,4)'), closeTo(math.sqrt(3), 1e-12));
    data.cellA1('A5').value = '5';
    expect(eval('SKEW(Data!A1:A5)'), eval('SKEW(Data!A1:A4)'));
    expect(eval('SKEW(TRUE,"2",3)'), closeTo(0, 1e-12));
    expect(eval('SKEW(1,2)'), '#DIV/0!');
  });

  test(
    'KURT calculates bias-corrected excess kurtosis and rejects constants',
    () {
      expect(
        eval('KURT({3,4,5,2,3,4,5,6,4,7})'),
        closeTo(-0.151799637208414, 1e-12),
      );
      expect(eval('KURT(1,2,3,4)'), closeTo(-1.2, 1e-12));
      expect(eval('KURT(TRUE,"2",3,4)'), closeTo(-1.2, 1e-12));
      expect(eval('KURT(2,2,2,2)'), '#DIV/0!');
      expect(eval('KURT(1,2,3)'), '#DIV/0!');
    },
  );

  test('paired and higher statistics recalculate whole columns sparsely', () {
    data
      ..cellA1('A900000').value = 12
      ..cellA1('B900000').value = 5;
    final occupied = data.allCells.length;
    final slope = checks.cellA1('A1')..formula = 'SLOPE(Data!A:A,Data!B:B)';
    final skew = checks.cellA1('B1')..formula = 'SKEW(Data!A:A)';
    final budget = FormulaBudget(maxRangeCells: 80);
    FormulaDepGraph(workbook).recalculate(budget: budget);
    expect(slope.value, closeTo(2.3, 1e-12));
    expect(skew.value, eval('SKEW(3,5,7,10,12)'));
    expect(data.allCells.length, occupied);
    expect(budget.rangeCells, lessThan(80));
  });
}
