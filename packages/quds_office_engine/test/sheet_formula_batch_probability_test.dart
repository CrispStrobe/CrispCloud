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

  test('NORM.DIST evaluates both the cumulative and the density forms', () {
    relative('NORM.DIST(12,10,2,TRUE)', 0.8413447460685429);
    relative('NORM.DIST(12,10,2,FALSE)', 0.12098536225957168);
    expect(eval('NORM.DIST(1,0,0,TRUE)'), '#NUM!');
    expect(eval('NORM.DIST("bad",0,1,TRUE)'), '#VALUE!');
    expect(eval('NORM.DIST(0,0,1,1/0)'), '#DIV/0!');
  });

  test('NORM.S.DIST preserves the lower tail beyond ordinary subtraction', () {
    relative('NORM.S.DIST(-12,TRUE)', 1.776482112077679e-33);
    relative('NORM.S.DIST(0,FALSE)', 0.3989422804014327);
    expect(eval('NORM.S.DIST(0,TRUE)'), 0.5);
    expect(eval('NORM.S.DIST(0,"bad")'), '#VALUE!');
  });

  test('NORM.INV applies mean and deviation to the standard quantile', () {
    relative('NORM.INV(0.8413447460685429,10,2)', 12);
    expect(eval('NORM.INV(0.5,10,2)'), 10);
    expect(eval('NORM.INV(0,10,2)'), '#NUM!');
    expect(eval('NORM.INV(0.5,10,-1)'), '#NUM!');
  });

  test('NORM.S.INV remains accurate near the center and in a far tail', () {
    relative('NORM.S.INV(0.975)', 1.959963984540054);
    relative('NORM.S.INV(1e-100)', -21.273453560965324);
    relative('NORM.S.INV(0.4999999999999999)', -2.782916424671767e-16);
    expect(eval('NORM.S.INV(1)'), '#NUM!');
  });

  test('GAUSS preserves a signed deviation from one half near zero', () {
    relative('GAUSS(1)', 0.3413447460685429);
    relative('GAUSS(-1e-20)', -3.989422804014327e-21);
    expect(eval('GAUSS(0)'), 0);
    expect(eval('GAUSS(100)'), 0.5);
  });

  test('PHI returns the symmetric standard normal density', () {
    relative('PHI(0)', 0.3989422804014327);
    relative('PHI(-2)', 0.05399096651318805);
    expect(eval('PHI(2)'), eval('PHI(-2)'));
    expect(eval('PHI(100)'), 0);
  });

  test('EXPON.DIST retains a tiny cumulative probability', () {
    relative('EXPON.DIST(1,2,TRUE)', 0.8646647167633873);
    relative('EXPON.DIST(1e-30,2,TRUE)', 2e-30);
    relative('EXPON.DIST(1,2,FALSE)', 0.2706705664732254);
    expect(eval('EXPON.DIST(-1,2,TRUE)'), '#NUM!');
    expect(eval('EXPON.DIST(1,0,FALSE)'), '#NUM!');
  });

  test(
    'POISSON.DIST handles integer truncation and stable cumulative tails',
    () {
      relative('POISSON.DIST(1.9,2,TRUE)', 0.4060058497098381);
      relative('POISSON.DIST(1.9,2,FALSE)', 0.2706705664732254);
      relative('POISSON.DIST(1000,1000,TRUE)', 0.508409367168506);
      relative('POISSON.DIST(10,100,TRUE)', 1.1376879516952987e-30);
      expect(eval('POISSON.DIST(1,0,TRUE)'), 1);
      expect(eval('POISSON.DIST(1,0,FALSE)'), 0);
      expect(eval('POISSON.DIST(-1,2,TRUE)'), '#NUM!');
    },
  );

  test('BINOM.DIST uses a stable tail and covers degenerate probabilities', () {
    relative('BINOM.DIST(2.9,4.9,0.5,FALSE)', 0.375);
    relative('BINOM.DIST(2,4,0.5,TRUE)', 0.6875);
    relative('BINOM.DIST(500,1000,0.5,TRUE)', 0.5126125090891804);
    expect(eval('BINOM.DIST(0,4,0,TRUE)'), 1);
    expect(eval('BINOM.DIST(4,4,1,FALSE)'), 1);
    expect(eval('BINOM.DIST(3,4,1,TRUE)'), 0);
    expect(eval('BINOM.DIST(5,4,0.5,TRUE)'), '#NUM!');
  });

  test('BINOM.INV finds the smallest trial count reaching the threshold', () {
    expect(eval('BINOM.INV(6,0.5,0.75)'), 4);
    expect(eval('BINOM.INV(4,0.5,0.6875)'), 2);
    expect(eval('BINOM.INV(4,0.5,0.68750000001)'), 3);
    expect(eval('BINOM.INV(1000,0.5,0.5)'), 500);
    expect(eval('BINOM.INV(4,0,0.5)'), '#NUM!');
    expect(eval('BINOM.INV(4,0.5,1)'), '#NUM!');
  });

  test('CONFIDENCE.NORM uses the two-tailed interval and truncates size', () {
    relative('CONFIDENCE.NORM(0.05,2,4.75)', 1.959963984540054);
    relative('CONFIDENCE.NORM(0.05,2.5,50)', 0.6929519121748393);
    expect(eval('CONFIDENCE.NORM(0.05,2,0.5)'), '#NUM!');
    expect(eval('CONFIDENCE.NORM(0,2,4)'), '#NUM!');
  });

  test('WEIBULL.DIST computes density and cumulative probability', () {
    relative('WEIBULL.DIST(1,2,1,TRUE)', 0.6321205588285577);
    relative('WEIBULL.DIST(1,2,1,FALSE)', 0.7357588823428847);
    expect(eval('WEIBULL.DIST(0,2,1,FALSE)'), 0);
    expect(eval('WEIBULL.DIST(0,1,5,FALSE)'), 0);
    expect(eval('WEIBULL.DIST(0,0.5,1,FALSE)'), 0);
    relative('WEIBULL.DIST(1E-12,0.5,1,FALSE)', 499999.50000024977);
    expect(eval('WEIBULL.DIST(1,2,0,TRUE)'), '#NUM!');
  });

  test('distribution forms broadcast arrays and keep per-cell errors', () {
    final sheet = book.firstSheet;
    sheet.cellA1('A1').value = 0;
    sheet.cellA1('A2').value = 1;
    final result = eval('_xlfn.NORM.DIST(A1:A2,{0,1},1,TRUE)') as FormulaSpill;
    expect(result.rows, [
      [0.5, closeTo(0.15865525393145707, 1e-14)],
      [closeTo(0.8413447460685429, 1e-14), 0.5],
    ]);
    final errors = eval('NORM.S.INV({0,0.5,#REF!})') as FormulaSpill;
    expect(errors.rows, [
      ['#NUM!', 0, '#REF!'],
    ]);
  });
}
