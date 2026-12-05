import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late SmlWorkbook book;
  late FormulaContext context;
  setUp(() {
    book = SmlWorkbook();
    context = FormulaContext(
      workbook: book,
      sheet: book.firstSheet,
      origin: SmlCellRef.parse('D1'),
    );
  });

  Object? eval(String formula) => evaluateFormula(formula, context);
  void relative(String formula, double expected, {double tolerance = 1e-12}) {
    expect(eval(formula), closeTo(expected, expected.abs() * tolerance));
  }

  test('T.DIST evaluates the left tail, density and truncated degrees', () {
    expect(eval('T.DIST(0,5,TRUE)'), 0.5);
    relative('T.DIST(-1,1.9,TRUE)', 0.25);
    relative('T.DIST(1,1,FALSE)', 0.15915494309189535);
    relative('T.DIST(-1E200,1,TRUE)', 3.183098861837907e-201);
    expect(eval('T.DIST(0,0.9,TRUE)'), '#NUM!');
    expect(eval('T.DIST(0,5,"bad")'), '#VALUE!');
  });

  test('T.DIST.2T computes the mass outside the symmetric interval', () {
    relative('T.DIST.2T(1,1)', 0.5);
    expect(eval('T.DIST.2T(0,2)'), 1);
    expect(eval('T.DIST.2T(-1,2)'), '#NUM!');
    expect(eval('T.DIST.2T(1,0)'), '#NUM!');
  });

  test('T.DIST.RT accepts a signed statistic and preserves the far tail', () {
    relative('T.DIST.RT(1,1)', 0.25);
    relative('T.DIST.RT(-1,1)', 0.75);
    relative('T.DIST.RT(1E40,1)', 3.183098861837907e-41);
    expect(eval('T.DIST.RT(NA(),5)'), '#N/A');
  });

  test('T.INV returns signed quantiles and rejects invalid probabilities', () {
    relative('T.INV(0.75,1)', 1);
    relative('T.INV(0.25,1)', -1);
    relative('T.INV(1E-12,9)', -51.414916023282224, tolerance: 1e-10);
    expect(eval('T.INV(0.5,2)'), 0);
    expect(eval('T.INV(0,2)'), '#NUM!');
    expect(eval('T.INV(1,2)'), '#NUM!');
  });

  test(
    'T.INV.2T inverts the two-tail probability including its unit endpoint',
    () {
      relative('T.INV.2T(0.5,1)', 1);
      relative('T.INV.2T(1E-12,9)', 55.54344441553348, tolerance: 1e-10);
      relative('T.DIST.2T(T.INV.2T(1E-40,5),5)', 1e-40);
      expect(eval('T.INV.2T(1,2)'), 0);
      expect(eval('T.INV.2T(-0.2,2)'), '#NUM!');
    },
  );

  test('T.TEST handles paired, pooled and fractional Welch degrees', () {
    relative('T.TEST({1;2;3},{1;1;2},2,1)', 0.183503419072274);
    relative('T.TEST({1,2,3},{2,"x",5},2,1)', 0.204832764699133);
    relative('T.TEST({1,2,3},{2,"x",5},2.1,2)', 0.345645839028969);
    relative('T.TEST({1,2,3},{2,"x",5},1,3)', 0.245393454880018);
    expect(eval('T.TEST({1,2},{2,3,4},2,1)'), '#N/A');
    relative('T.TEST({1;2;3},{2,3,5},2,1)', 0.057190958417936644);
    expect(eval('T.TEST({1,1,1},{2,2,2},2,2)'), '#DIV/0!');
    expect(eval('T.TEST({1,1,1},{2,2,2},2,3)'), '#DIV/0!');
    expect(eval('T.TEST({1,2,3},{2,3,4},2,1)'), '#DIV/0!');
    expect(eval('T.TEST({1,2,3},{2,3,4},0,2)'), '#NUM!');
  });

  test('CONFIDENCE.T scales the critical value by the standard error', () {
    relative('CONFIDENCE.T(0.5,2,2)', 1.414213562373095);
    relative('CONFIDENCE.T(0.05,1,50.9)', 0.284196855495728);
    expect(eval('CONFIDENCE.T(0.05,2,1)'), '#DIV/0!');
    expect(eval('CONFIDENCE.T(0.05,0,10)'), '#NUM!');
    expect(eval('CONFIDENCE.T(0.05,1,0)'), '#NUM!');
  });

  test('CHISQ.DIST computes density and cumulative probability', () {
    relative('CHISQ.DIST(2,2,TRUE)', 0.6321205588285577);
    relative('CHISQ.DIST(2,3,FALSE)', 0.20755374871029736);
    relative('CHISQ.DIST(1E-20,2,TRUE)', 5e-21);
    expect(eval('CHISQ.DIST(0,2,FALSE)'), 0.5);
    expect(eval('CHISQ.DIST(0,1,FALSE)'), '#NUM!');
    expect(eval('CHISQ.DIST(-1,2,TRUE)'), '#NUM!');
  });

  test(
    'CHISQ.DIST.RT preserves small right tails and validates its domain',
    () {
      relative('CHISQ.DIST.RT(2,2.9)', 0.36787944117144233);
      relative('CHISQ.DIST.RT(1000,2)', 7.124576406741286e-218);
      expect(eval('CHISQ.DIST.RT(0,2)'), 1);
      expect(eval('CHISQ.DIST.RT(3,1E11)'), '#NUM!');
    },
  );

  test(
    'CHISQ.INV finds a left quantile including very small probabilities',
    () {
      relative('CHISQ.INV(0.5,2)', 1.3862943611198906);
      relative('CHISQ.INV(1E-80,2)', 2e-80);
      expect(eval('CHISQ.INV(0,2)'), 0);
      expect(eval('CHISQ.INV(1,2)'), '#NUM!');
      expect(eval('CHISQ.INV(-0.5,2)'), '#NUM!');
    },
  );

  test(
    'CHISQ.INV.RT finds the upper quantile without subtracting from one',
    () {
      relative('CHISQ.INV.RT(0.5,2)', 1.3862943611198906);
      relative('CHISQ.INV.RT(1E-80,2)', 368.4136148790473);
      expect(eval('CHISQ.INV.RT(1,2)'), 0);
      expect(eval('CHISQ.INV.RT(0,2)'), '#NUM!');
    },
  );

  test('CHISQ.TEST calculates the contingency statistic and degrees', () {
    relative('CHISQ.TEST({2,4,6},{4,4,4})', 0.36787944117144233);
    relative('CHISQ.TEST({2,4;6,8},{4,4,4,4})', 0.014305878435429648);
    expect(eval('CHISQ.TEST({1,2},{-1,3})'), '#NUM!');
    expect(eval('CHISQ.TEST({1,2},{0,3})'), '#DIV/0!');
    expect(eval('CHISQ.TEST({1,2},{1})'), '#N/A');
    expect(eval('CHISQ.TEST({1,2,3},{1;2;3})'), 1);
    relative('CHISQ.TEST({1,2,3},{2,"x",5})', 0.522045776761016);
    relative('CHISQ.TEST({1,"x",3},{2,3,5})', 0.522045776761016);
    expect(eval('CHISQ.TEST(1,1)'), '#N/A');
  });

  test(
    'hypothesis functions lift scalar parameters but consume sample ranges',
    () {
      final sheet = book.firstSheet;
      for (var row = 1; row <= 3; row++) {
        sheet.cellA1('A$row').value = row;
        sheet.cellA1('B$row').value = row == 1 ? 1 : row - 1;
      }
      final result = eval('T.TEST(A:A,B:B,{1;2},1)') as FormulaSpill;
      expect(result.rows, [
        [closeTo(0.091751709536137, 1e-13)],
        [closeTo(0.183503419072274, 1e-13)],
      ]);
      final quantiles =
          eval('_xlfn.CHISQ.INV({0,0.5,#REF!},2)') as FormulaSpill;
      expect(quantiles.rows, [
        [0, closeTo(1.3862943611198906, 1e-13), '#REF!'],
      ]);
      expect(context.budget!.rangeCells, lessThan(100));
    },
  );
}
