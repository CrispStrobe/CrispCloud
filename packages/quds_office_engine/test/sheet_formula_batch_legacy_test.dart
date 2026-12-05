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

  test('PERCENTILE interpolates across inclusive endpoints', () {
    expect(eval('PERCENTILE({1,3,7,9},0.25)'), 2.5);
    expect(eval('PERCENTILE({1,3,7,9},0)'), 1);
    expect(eval('PERCENTILE({1,3,7,9},1)'), 9);
    expect(eval('PERCENTILE({1,3,7,9},1.1)'), '#NUM!');
  });

  test('QUARTILE accepts zero and four and truncates its index', () {
    expect(eval('QUARTILE({1,3,7,9},3.9)'), 7.5);
    expect(eval('QUARTILE({1,3,7,9},0)'), 1);
    expect(eval('QUARTILE({1,3,7,9},4)'), 9);
    expect(eval('QUARTILE({1,3,7,9},5)'), '#NUM!');
  });

  test('RANK shares tied ranks and defaults to descending order', () {
    for (final (row, value) in [10, 5, 5, 2].indexed) {
      sheet.cellA1('A${row + 1}').value = value;
    }
    expect(eval('RANK(5,A1:A4)'), 2);
    expect(eval('RANK(2,A1:A4,)'), 4);
    expect(eval('RANK(2,A1:A4,1)'), 1);
    expect(eval('RANK(9,A1:A4)'), '#N/A');
  });

  test('PERCENTRANK interpolates and defaults to three decimal places', () {
    expect(eval('PERCENTRANK({1,2,3,4,5},3.5)'), 0.625);
    expect(eval('PERCENTRANK({1,2,3,4,5},3.5,)'), 0.625);
    expect(eval('PERCENTRANK({1,2,3,4,5},3.5,2)'), 0.62);
    expect(eval('PERCENTRANK({1,2,3,4,5},6)'), '#N/A');
  });

  test('NORMDIST selects the cumulative distribution or density', () {
    expect(eval('NORMDIST(10,10,2,TRUE)'), 0.5);
    expect(eval('NORMDIST(10,10,2,FALSE)'), closeTo(0.1994711402007164, 1e-14));
    expect(eval('NORMDIST(10,10,0,FALSE)'), '#NUM!');
  });

  test('NORMINV offsets and scales the standard normal quantile', () {
    expect(eval('NORMINV(0.5,10,2)'), 10);
    expect(eval('NORMINV(0.975,10,2)'), closeTo(13.9199279690801, 1e-12));
    expect(eval('NORMINV(1,10,2)'), '#NUM!');
  });

  test('NORMSDIST accepts only the z-score and returns the CDF', () {
    expect(eval('NORMSDIST(1)'), closeTo(0.841344746068543, 1e-14));
    expect(eval('NORMSDIST(0,TRUE)'), '#VALUE!');
  });

  test('NORMSINV computes a standard normal quantile', () {
    expect(eval('NORMSINV(0.025)'), closeTo(-1.95996398454005, 1e-12));
    expect(eval('NORMSINV(0)'), '#NUM!');
  });

  test('LOGNORMDIST always returns the CDF and rejects an extra argument', () {
    expect(eval('LOGNORMDIST(1,0,1)'), 0.5);
    expect(eval('LOGNORMDIST(0,0,1)'), '#NUM!');
    expect(eval('LOGNORMDIST(1,0,1,FALSE)'), '#VALUE!');
  });

  test('LOGINV exponentiates the normal quantile', () {
    expect(eval('LOGINV(0.5,1,1)'), closeTo(2.718281828459045, 1e-14));
    expect(eval('LOGINV(1,0,1)'), '#NUM!');
  });

  test('POISSON selects the CDF or mass and truncates event counts', () {
    expect(eval('POISSON(1.9,2,TRUE)'), closeTo(0.406005849709838, 1e-14));
    expect(eval('POISSON(0,2,FALSE)'), closeTo(0.135335283236613, 1e-14));
    expect(eval('POISSON(-1,2,FALSE)'), '#NUM!');
  });

  test('EXPONDIST selects the cumulative distribution or density', () {
    expect(eval('EXPONDIST(1,2,TRUE)'), closeTo(0.864664716763387, 1e-14));
    expect(eval('EXPONDIST(1,2,FALSE)'), closeTo(0.270670566473225, 1e-14));
    expect(eval('EXPONDIST(1,0,TRUE)'), '#NUM!');
  });

  test('legacy functions register spill dependencies during recalculation', () {
    sheet.cellA1('A1').value = 0;
    sheet.cellA1('A2').value = 1;
    sheet.cellA1('B1').formula = 'NORMSDIST(A1:A2)';
    sheet.cellA1('C1').formula = 'B2';
    FormulaDepGraph(book).recalculate();
    expect(sheet.cellA1('B1').value, 0.5);
    expect(sheet.cellA1('B2').spillAnchor?.a1, 'B1');
    expect(sheet.cellA1('C1').value, closeTo(0.841344746068543, 1e-14));
  });
}
