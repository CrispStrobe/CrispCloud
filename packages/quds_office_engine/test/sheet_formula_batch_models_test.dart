import 'dart:math' as math;

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late SmlWorkbook book;
  late SmlWorksheet sheet;
  setUp(() {
    book = SmlWorkbook();
    sheet = book.firstSheet;
  });

  Object? eval(String formula, {FormulaBudget? budget}) => evaluateFormula(
    formula,
    FormulaContext(
      workbook: book,
      sheet: sheet,
      origin: SmlCellRef.parse('Z10'),
      budget: budget,
    ),
  );

  List<List<Object?>> rows(String formula) =>
      (eval(formula) as FormulaSpill).rows;
  Matcher near(num value) => closeTo(value, 1e-12);

  test('LINEST reports coefficients, residuals, and pivoted rank', () {
    final stats = rows('LINEST({1;3;2;4},{1;2;3;4},TRUE,TRUE)');
    expect(stats[0], [near(0.8), near(0.5)]);
    expect(stats[1], [near(math.sqrt(0.18)), near(math.sqrt(1.35))]);
    expect(stats[2], [near(0.64), near(math.sqrt(0.9))]);
    expect(stats[3], [near(3.2 / 0.9), 2]);
    expect(stats[4], [near(3.2), near(1.8)]);
    expect(rows('LINEST({5;4;13;12},{1,0;2,1;3,0;4,1})'), [
      [near(-5), near(4), near(1)],
    ]);
    expect(rows('LINEST({3;5;7;9},{1,2;2,4;3,6;4,8},TRUE,FALSE)'), [
      [near(1), 0, near(1)],
    ]);
    expect(rows('LINEST({3,5,7},,TRUE,TRUE)')[3], ['#NUM!', 1]);
    expect(rows('LINEST({3;5},{1;2},TRUE,TRUE)')[1], [0, 0]);
    expect(rows('LINEST({3;5;7},{1;2;3},FALSE,TRUE)')[0][1], 0);
    expect(rows('LINEST({3;5;7},{1;2;3},FALSE,TRUE)')[1][1], '#N/A');
    expect(eval('LINEST({3;5;7},{1;2})'), '#REF!');
    expect(eval('LINEST({3;"text";7},{1;2;3})'), '#VALUE!');
  });

  test(
    'TREND predicts in the new X orientation and handles multiple predictors',
    () {
      expect(eval('TREND({3;5;7},{1;2;3},4)'), near(9));
      expect(rows('TREND({3;5;7},,{4;5})'), [
        [near(9)],
        [near(11)],
      ]);
      expect(rows('TREND({3,5,7},,{4,5})'), [
        [near(9), near(11)],
      ]);
      expect(rows('TREND({5,4,13,12},{1,2,3,4;0,1,0,1},{5,6;0,1})'), [
        [near(21), near(20)],
      ]);
      expect(eval('TREND({5;4;13;12},{1,0;2,1;3,0;4,1},{3;4;5})'), '#REF!');
    },
  );

  test(
    'LOGEST fits an exponential curve and validates positive observations',
    () {
      expect(rows('LOGEST({2;4;8},{1;2;3})'), [
        [near(2), near(1)],
      ]);
      expect(
        rows('LOGEST({2;6;17;57},{1;2;3;4},TRUE,TRUE)')[1][0],
        near(0.023740799486306),
      );
      expect(eval('LOGEST({2;0;8},{1;2;3})'), '#NUM!');
      expect(rows('LOGEST({2;4;8},,FALSE,TRUE)')[0][1], 1);
    },
  );

  test('GROWTH extrapolates fitted exponential values to new inputs', () {
    expect(eval('GROWTH({2;4;8},{1;2;3},4)'), near(16));
    expect(rows('GROWTH({2;4;8},{1;2;3},{4;5})'), [
      [near(16)],
      [near(32)],
    ]);
    expect(rows('GROWTH({2,4,8})'), [
      [near(2), near(4), near(8)],
    ]);
    expect(eval('TEXTJOIN("|",FALSE,GROWTH({2;4;8},{1;2;3},{4;5}))'), '16|32');
    expect(eval('GROWTH({2;#N/A;8})'), '#N/A');
  });

  test('COVAR calculates population covariance of paired observations', () {
    expect(eval('COVAR({1,2,3},{2,4,6})'), near(4 / 3));
    expect(eval('COVAR({1,2,3},{2;4;6})'), near(4 / 3));
    expect(eval('COVAR({1,2},{2,4,6})'), '#N/A');
    expect(eval('COVAR({1,#N/A},{2,4})'), '#N/A');
  });

  test(
    'STDEVA uses sample variance with logical and referenced text values',
    () {
      sheet.cellA1('A1').value = 1;
      sheet.cellA1('A2').value = 'text';
      sheet.cellA1('A4').value = 4;
      expect(eval('STDEVA(1,TRUE,4)'), near(math.sqrt(3)));
      expect(eval('STDEVA(A1:A4)'), near(math.sqrt(13 / 3)));
      expect(eval('STDEVA(1,"text",4)'), '#VALUE!');
      expect(eval('STDEVA(TRUE)'), '#DIV/0!');
    },
  );

  test('STDEVPA uses population variance with logical values', () {
    expect(eval('STDEVPA(1,TRUE,4)'), near(math.sqrt(2)));
    expect(eval('STDEVA({1;TRUE;3;"text"})'), near(math.sqrt(2)));
    expect(eval('STDEVPA({1;TRUE;3;"text"})'), 1);
    expect(eval('STDEVPA(TRUE)'), 0);
    expect(eval('STDEVPA("text")'), '#VALUE!');
    expect(eval('STDEVPA(1,#N/A)'), '#N/A');
  });

  test(
    'Z.TEST returns the one-sided probability and checks standard deviation',
    () {
      expect(eval('Z.TEST({1;2;3},2)'), near(0.5));
      expect(eval('Z.TEST({1;2;3},3,1)'), near(0.9583677416682248));
      expect(eval('Z.TEST({1;1;1},1)'), '#DIV/0!');
      expect(eval('Z.TEST({1;2;3},2,0)'), '#NUM!');
    },
  );

  test('F.TEST returns the two-sided probability for two sample variances', () {
    expect(eval('F.TEST({1;2;3},{2;3;4})'), near(1));
    expect(eval('F.TEST({1;2;3},{2;3;4;5})'), near(0.79263677895926188));
    expect(eval('F.TEST({2;3;4;5},{1;2;3})'), near(0.79263677895926188));
    expect(eval('F.TEST({1;1;1},{2;3;4})'), '#DIV/0!');
  });

  test('F.DIST supplies cumulative probability and density', () {
    expect(eval('F.DIST(1,5,5,TRUE)'), near(0.5));
    expect(eval('F.DIST(1,2,2,FALSE)'), near(0.25));
    expect(eval('F.DIST(0,2,5,FALSE)'), 1);
    expect(eval('F.DIST(0,1,2,FALSE)'), '#NUM!');
  });

  test('F.DIST.RT gives the right-tail probability including small tails', () {
    expect(eval('F.DIST.RT(1,5,5)'), near(0.5));
    expect(eval('F.DIST.RT(0,1,2)'), 1);
    expect(eval('F.DIST.RT(1E40,2,2)'), closeTo(1e-40, 1e-52));
    expect(eval('F.DIST.RT(-1,5,5)'), '#NUM!');
  });

  test('F.INV inverts the cumulative probability and honors its endpoints', () {
    expect(eval('F.INV(0.5,5,5)'), near(1));
    expect(
      eval('F.INV(0.000000000001,2,2)'),
      closeTo(1.000000000001e-12, 1e-24),
    );
    expect(eval('F.INV(0,5,5)'), 0);
    expect(eval('F.INV(1,5,5)'), '#NUM!');
  });

  test('Model fitting is bounded and flows through spill references', () {
    final first = sheet.cellA1('B1')..formula = 'TREND({3;5;7},,{4;5})';
    final last = sheet.cellA1('D1')..formula = 'SUM(B1#)';
    FormulaEvaluator.recalculate(book);
    expect(first.value, near(9));
    expect(sheet.cellA1('B2').value, near(11));
    expect(last.value, near(20));
    expect(
      eval('LINEST(A:A,B:B)', budget: FormulaBudget(maxRangeCells: 100)),
      startsWith('#ERROR!'),
    );
  });
}
