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

  Object? eval(String formula) => evaluateFormula(
    formula,
    FormulaContext(
      workbook: book,
      sheet: sheet,
      origin: SmlCellRef.parse('Z10'),
    ),
  );

  Matcher near(double value) => closeTo(value, 1e-12);

  test('TDIST selects the tail count and truncates integer arguments', () {
    expect(eval('TDIST(1,1.9,1.9)'), near(0.25));
    expect(eval('TDIST(1,1.9,2.9)'), near(0.5));
    expect(eval('TDIST(-1,1,1)'), '#NUM!');
    expect(eval('TDIST(1,1,3)'), '#NUM!');
    expect(eval('TDIST(1,1,"tail")'), '#VALUE!');
  });

  test('TINV returns the critical value of the two-tailed t distribution', () {
    expect(eval('TINV(0.5,1.9)'), near(1));
    expect(eval('TINV(0.05,10)'), near(2.228138851986273));
    expect(eval('TINV(1,2)'), 0);
    expect(eval('TINV(0,2)'), '#NUM!');
  });

  test('TTEST compares samples with selected tails and test type', () {
    expect(eval('TTEST({1;2;3},{2;3;4},1,2)'), near(0.14393206736334532));
    expect(eval('TTEST({1;2;3},{2;3;4},2,2)'), near(0.28786413472669065));
    expect(eval('TTEST({1;2;3},{2;3},2,1)'), '#N/A');
    expect(eval('TTEST({1;2;3},{2;3;4},2,4)'), '#NUM!');
  });

  test('CHIDIST evaluates the right tail and truncates degrees of freedom', () {
    expect(eval('CHIDIST(2,2.9)'), near(math.exp(-1)));
    expect(eval('CHIDIST(0,2)'), 1);
    expect(eval('CHIDIST(-1,2)'), '#NUM!');
    expect(eval('CHIDIST(2,10000000001)'), '#NUM!');
  });

  test('CHIINV inverts the right tail and validates the probability', () {
    expect(eval('CHIINV(EXP(-1),2.9)'), near(2));
    expect(eval('CHIINV(1,2)'), 0);
    expect(eval('CHIINV(1.1,2)'), '#NUM!');
    expect(eval('CHIINV(0.5,"bad")'), '#VALUE!');
  });

  test('CHITEST compares observed and expected values across a table', () {
    expect(eval('CHITEST({2,4,6},{4,4,4})'), near(math.exp(-1)));
    expect(eval('CHITEST({4,6;2,8},{5,5;5,5})'), near(0.0455002638963584));
    expect(eval('CHITEST({2,4},{0,6})'), '#DIV/0!');
    expect(eval('CHITEST({2,4},{4,4,4})'), '#N/A');
  });

  test('FDIST computes a right-tail probability, including at zero', () {
    expect(eval('FDIST(3,2.9,2.1)'), near(0.25));
    expect(eval('FDIST(0,2,2)'), 1);
    expect(eval('FDIST(-1,2,2)'), '#NUM!');
    expect(eval('FDIST(1,2,10000000000)'), '#NUM!');
  });

  test('FINV returns a right-tail quantile with truncated degrees', () {
    expect(eval('FINV(0.25,2.9,2.1)'), near(3));
    expect(eval('FINV(0.75,2,2)'), near(1 / 3));
    expect(eval('FINV(1,2,2)'), 0);
    expect(eval('FINV(0.5,0,2)'), '#NUM!');
  });

  test('FTEST compares sample variances and rejects zero variance', () {
    expect(eval('FTEST({1;2;3},{2;3;4;5})'), near(0.79263677895926188));
    expect(eval('FTEST({2;3;4;5},{1;2;3})'), near(0.79263677895926188));
    expect(eval('FTEST({1;1;1},{2;3;4})'), '#DIV/0!');
  });

  test('ZTEST computes the one-tailed test with optional sigma', () {
    expect(eval('ZTEST({1;2;3},2)'), near(0.5));
    expect(eval('ZTEST({1;2;3},2,)'), near(0.5));
    expect(eval('ZTEST({1;2;3},3,1)'), near(0.9583677416682248));
    expect(eval('ZTEST({1;2;3},2,0)'), '#NUM!');
    expect(eval('ZTEST({1;1;1},1)'), '#DIV/0!');
  });

  test('CONFIDENCE returns the normal margin with a truncated sample size', () {
    expect(eval('CONFIDENCE(0.05,2,4.9)'), near(1.959963984540054));
    expect(eval('CONFIDENCE(0,2,4)'), '#NUM!');
    expect(eval('CONFIDENCE(0.05,2,0.9)'), '#NUM!');
    expect(eval('CONFIDENCE(0.05,"bad",4)'), '#VALUE!');
  });

  test('F.INV.RT retains small right-tail probabilities', () {
    expect(eval('_xlfn.F.INV.RT(0.25,2,2)'), near(3));
    expect(eval('F.INV.RT(1E-24,2,2)'), closeTo(1e24, 1e12));
    expect(eval('F.INV.RT(0.5,2,10000000000)'), '#NUM!');
    expect(eval('F.INV.RT(1.1,2,2)'), '#NUM!');
  });

  test('Legacy statistical arrays spill only from elementwise parameters', () {
    sheet.cellA1('A1').value = 1;
    sheet.cellA1('A2').value = 3;
    sheet.cellA1('B1').formula = 'FDIST(A1:A2,2,2)';
    sheet.cellA1('C1').formula = 'B2+1';
    FormulaDepGraph(book).recalculate();
    expect(sheet.cellA1('B1').value, near(0.5));
    expect(sheet.cellA1('B2').value, near(0.25));
    expect(sheet.cellA1('C1').value, near(1.25));

    expect((eval('TTEST({1;2;3},{2;3;4},{1;2},2)') as FormulaSpill).rows, [
      [near(0.14393206736334532)],
      [near(0.28786413472669065)],
    ]);
  });
}
