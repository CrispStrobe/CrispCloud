import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late SmlWorkbook book;

  setUp(() => book = SmlWorkbook());

  Object? eval(String formula, {FormulaBudget? budget}) => evaluateFormula(
    formula,
    FormulaContext(
      workbook: book,
      sheet: book.firstSheet,
      origin: SmlCellRef.parse('B1'),
      budget: budget,
    ),
  );

  test('ASINH preserves sign and checks the large-argument limit', () {
    expect(eval('ASINH(3)'), closeTo(1.8184464592320668, 1e-14));
    expect(eval('ASINH(-1E-15)'), closeTo(-1e-15, 1e-29));
    expect(eval('ASINH(-1E150)'), closeTo(-346.0809111296668, 1e-12));
    expect(eval('ASINH(1E300)'), '#NUM!');
  });

  test('ACOSH handles its closed lower bound and checks overflow', () {
    expect(eval('ACOSH(1)'), 0);
    expect(eval('ACOSH(0.9)'), '#NUM!');
    expect(eval('ACOSH(10)'), closeTo(2.993222846126381, 1e-14));
    expect(eval('ACOSH(1E300)'), '#NUM!');
  });

  test('ATANH has an open domain and preserves tiny inputs', () {
    expect(eval('ATANH(0.5)'), closeTo(0.5493061443340548, 1e-14));
    expect(eval('ATANH(1E-15)'), closeTo(1e-15, 1e-29));
    expect(eval('ATANH(-1)'), '#NUM!');
  });

  test('FISHER returns signed transformed values and enforces its domain', () {
    expect(eval('FISHER(-0.5)'), closeTo(-0.5493061443340548, 1e-14));
    expect(eval('FISHER(0)'), 0);
    expect(eval('FISHER(1)'), '#NUM!');
  });

  test('FISHERINV preserves small values and inverts the transformation', () {
    expect(eval('FISHERINV(FISHER(0.8))'), closeTo(0.8, 1e-14));
    expect(eval('FISHERINV(-1E-15)'), closeTo(-1e-15, 1e-29));
    expect(eval('FISHERINV(710)'), 1);
  });

  test('ERF integrates oriented intervals with Excel tail rounding', () {
    expect(eval('ERF(1)'), closeTo(0.8427007929497149, 1e-14));
    expect(eval('ERF(1,)'), closeTo(0.8427007929497149, 1e-14));
    expect(eval('ERF(2,1)'), closeTo(-0.1526214720692379, 1e-14));
    expect(eval('ERF(8,9)'), 0);
  });

  test(
    'ERFC computes the complementary error function without cancellation',
    () {
      expect(eval('ERFC(1)'), closeTo(0.15729920705028513, 1e-14));
      expect(eval('ERFC(-1)'), closeTo(1.842700792949715, 1e-14));
      expect(eval('ERFC(26)'), closeTo(5.663192408856143e-296, 1e-307));
      expect(eval('ERFC(27)'), 0);
    },
  );

  test('ERF.PRECISE accepts negative and tiny values and preserves errors', () {
    expect(eval('_xlfn.ERF.PRECISE(-1)'), closeTo(-0.8427007929497149, 1e-14));
    expect(eval('ERF.PRECISE(1E-20)'), closeTo(1.1283791670955126e-20, 1e-34));
    expect(eval('ERF.PRECISE(NA())'), '#N/A');
  });

  test(
    'ERFC.PRECISE handles both sides of zero and rejects nonnumeric arguments',
    () {
      expect(
        eval('_xlfn.ERFC.PRECISE(-3)'),
        closeTo(1.9999779095030015, 1e-14),
      );
      expect(eval('ERFC.PRECISE(8)'), closeTo(1.1224297172982928e-29, 1e-41));
      expect(eval('ERFC.PRECISE("text")'), '#VALUE!');
    },
  );

  test(
    'DEVSQ ignores referenced text and logical cells but coerces direct arguments',
    () {
      final sheet = book.firstSheet;
      sheet.cellA1('A1').value = 1;
      sheet.cellA1('A2').value = true;
      sheet.cellA1('A3').value = 3;
      sheet.cellA1('A1048576').value = 'ignored';
      expect(eval('DEVSQ(A:A)'), closeTo(2, 1e-14));
      expect(eval('DEVSQ(1,TRUE,"3")'), closeTo(8 / 3, 1e-14));
      expect(eval('DEVSQ(1,2,"bad")'), '#VALUE!');
      expect(eval('DEVSQ({1;TRUE;3;"text"})'), closeTo(2, 1e-14));
    },
  );

  test('VARA counts nonnumeric reference text as zero and ignores blanks', () {
    final sheet = book.firstSheet;
    sheet.cellA1('A1').value = 1;
    sheet.cellA1('A3').value = true;
    sheet.cellA1('A4').value = 4;
    sheet.cellA1('A1048576').value = 'text';
    expect(eval('VARA(A:A)'), closeTo(3, 1e-14));
    expect(eval('VARA(1,TRUE,4)'), closeTo(3, 1e-14));
    expect(eval('VARA(1,"3",4)'), closeTo(7 / 3, 1e-14));
    expect(eval('VARA(1,"bad",4)'), '#VALUE!');
    expect(eval('VARA(1)'), '#DIV/0!');
    expect(eval('VARA({1;TRUE;4;"text"})'), closeTo(4.5, 1e-14));
    expect(eval('VARA({1,TRUE,3,"text"})'), closeTo(2, 1e-14));
  });

  test(
    'VARPA uses a population divisor for numeric, text, and logical values',
    () {
      expect(eval('VARPA(1,TRUE,4)'), closeTo(2, 1e-14));
      expect(eval('VARPA({1;TRUE;4;"text"})'), closeTo(2.25, 1e-14));
      expect(eval('VARPA({1;TRUE;3;"text"})'), closeTo(1, 1e-14));
      expect(eval('VARPA(1)'), 0);
      expect(eval('VARPA(1,NA())'), '#N/A');
      expect(
        eval('VARPA(1E16,10000000000000002,10000000000000004)'),
        closeTo(8 / 3, 1e-12),
      );
    },
  );

  test(
    'scalar special functions broadcast across arrays under the formula budget',
    () {
      final result = eval('ERF({0;1},{1;2})') as FormulaSpill;
      expect(result.rows, [
        [closeTo(0.8427007929497149, 1e-14)],
        [closeTo(0.1526214720692379, 1e-14)],
      ]);
      expect(
        eval('ERFC({1;2})', budget: FormulaBudget(maxRangeCells: 1)),
        startsWith('#ERROR!'),
      );
    },
  );
}
