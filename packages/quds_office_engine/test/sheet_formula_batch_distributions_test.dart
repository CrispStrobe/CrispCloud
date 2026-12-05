import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late FormulaContext context;
  setUp(() {
    final book = SmlWorkbook();
    context = FormulaContext(
      workbook: book,
      sheet: book.firstSheet,
      origin: SmlCellRef.parse('Z10'),
    );
  });

  Object? eval(String formula) => evaluateFormula(formula, context);
  void close(String formula, double expected) {
    expect(
      eval(formula),
      closeTo(expected, expected.abs() * 2e-12),
      reason: formula,
    );
  }

  test('GAMMA handles factorials and reflection at negative fractions', () {
    expect(eval('GAMMA(5)'), 24);
    close('GAMMA(2.5)', 1.329340388179137);
    close('GAMMA(-0.5)', -3.544907701811032);
    close('GAMMA(-1e-100)', -1e100);
    expect(eval('GAMMA(-2)'), '#NUM!');
    expect(eval('GAMMA(172)'), '#NUM!');
  });

  test('GAMMALN computes the log without overflowing the factorial', () {
    expect(eval('GAMMALN(1)'), 0);
    close('GAMMALN(5)', 3.1780538303479458);
    close('GAMMALN(400)', 1994.5092334361334);
    expect(eval('GAMMALN(0)'), '#NUM!');
  });

  test('GAMMALN.PRECISE preserves small positive parameters and errors', () {
    close('GAMMALN.PRECISE(0.5)', 0.5723649429247001);
    close('GAMMALN.PRECISE(1e-100)', 230.25850929940458);
    expect(eval('GAMMALN.PRECISE(-0.5)'), '#NUM!');
    expect(eval('GAMMALN.PRECISE("bad")'), '#VALUE!');
  });

  test('GAMMA.DIST evaluates both density and cumulative mass', () {
    close('GAMMA.DIST(4,2,2,TRUE)', 0.5939941502901619);
    close('GAMMA.DIST(4,2,2,FALSE)', 0.1353352832366127);
    expect(eval('GAMMA.DIST(0,1,2,FALSE)'), '#NUM!');
    expect(eval('GAMMA.DIST(-1,2,2,TRUE)'), '#NUM!');
  });

  test('GAMMA.INV solves scaled quantiles including small probabilities', () {
    close('GAMMA.INV(0.5939941502901619,2,2)', 4);
    close('GAMMA.INV(1e-30,1,2)', 2e-30);
    close('GAMMA.INV(1e-50,2,2)', 2.8284271247461903e-25);
    expect(eval('GAMMA.INV(0,2,2)'), 0);
    expect(eval('GAMMA.INV(-0.1,2,2)'), '#NUM!');
  });

  test('BETA.DIST evaluates CDF and scaled density at optional bounds', () {
    close('BETA.DIST(0.5,2,3,TRUE)', 0.6875);
    close('BETA.DIST(0.5,2,3,TRUE,,1)', 0.6875);
    close('BETA.DIST(15,2,3,FALSE,10,20)', 0.15);
    close('BETA.DIST(2,8,10,TRUE,1,3)', 0.6854705810546875);
    expect(eval('BETA.DIST(3,2,3,TRUE)'), '#NUM!');
    expect(eval('BETA.DIST(2,1,2,FALSE,2,5)'), 0);
    expect(eval('BETA.DIST(1,2,0.5,FALSE)'), '#NUM!');
  });

  test('BETA.INV solves interior quantiles with scaling', () {
    close('BETA.INV(0.6875,2,3)', 0.5);
    close('BETA.INV(0.6875,2,3,10,20)', 15);
    close('BETA.INV(0.6875,2,3,,1)', 0.5);
    close('BETA.INV(1e-24,2,1)', 1e-12);
    expect(eval('BETA.INV(1,2,3,10,20)'), '#NUM!');
    expect(eval('BETA.INV(0,2,3)'), '#NUM!');
  });

  test('LOGNORM.DIST normalizes logarithms and applies the density factor', () {
    close('LOGNORM.DIST(1,0,1,TRUE)', 0.5);
    close('LOGNORM.DIST(1,0,1,FALSE)', 0.3989422804014327);
    expect(eval('LOGNORM.DIST(0,0,1,TRUE)'), '#NUM!');
    expect(eval('LOGNORM.DIST(2,0,0,TRUE)'), '#NUM!');
  });

  test('LOGNORM.INV uses a normal quantile before exponentiation', () {
    expect(eval('LOGNORM.INV(0.5,0,1)'), 1);
    close('LOGNORM.INV(0.5,2,3)', 7.3890560989306502);
    close('LOGNORM.INV(0.8413447460685429,0,1)', 2.718281828459045);
    expect(eval('LOGNORM.INV(1,0,1)'), '#NUM!');
  });

  test('HYPGEOM.DIST uses support bounds and cumulative probabilities', () {
    close('HYPGEOM.DIST(2,5,5,10,FALSE)', 0.3968253968253968);
    close('HYPGEOM.DIST(2,5,5,10,TRUE)', 0.5);
    close('HYPGEOM.DIST(3.9,5.9,5.9,10.9,TRUE)', 0.8968253968253968);
    expect(eval('HYPGEOM.DIST(5,5,5,5,FALSE)'), 1);
    expect(eval('HYPGEOM.DIST(0,5,5,6,TRUE)'), 0);
  });

  test(
    'BINOM.DIST.RANGE includes both endpoints without losing small tails',
    () {
      close('BINOM.DIST.RANGE(4,0.5,2,3)', 0.625);
      close('BINOM.DIST.RANGE(4,0.5,2)', 0.375);
      close('BINOM.DIST.RANGE(4,0.5,2,)', 0.375);
      close('BINOM.DIST.RANGE(100,0.5,96,100)', 3.224844447881771e-24);
      expect(eval('BINOM.DIST.RANGE(4,1,2,4)'), 1);
      expect(eval('BINOM.DIST.RANGE(4,0.5,3,2)'), '#NUM!');
    },
  );

  test(
    'NEGBINOM.DIST evaluates truncated counts and both probability modes',
    () {
      close('NEGBINOM.DIST(2,3,0.5,FALSE)', 0.1875);
      close('NEGBINOM.DIST(2.9,3.8,0.5,TRUE)', 0.5);
      expect(eval('NEGBINOM.DIST(1,3,1,FALSE)'), '#NUM!');
      expect(eval('NEGBINOM.DIST(1,3,1,TRUE)'), '#NUM!');
      expect(eval('NEGBINOM.DIST(1,0,0.5,TRUE)'), '#NUM!');
    },
  );

  test('distributions broadcast arrays and retain individual cell errors', () {
    final result = eval('GAMMA({1;#N/A;5})') as FormulaSpill;
    expect(result.rows, [
      [1],
      ['#N/A'],
      [24],
    ]);
  });
}
