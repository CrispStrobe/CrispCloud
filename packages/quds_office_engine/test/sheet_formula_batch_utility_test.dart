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
      origin: SmlCellRef.parse('D1'),
      budget: budget,
    ),
  );

  test(
    'AGGREGATE applies options to referenced cells and array statistics',
    () {
      sheet.cellA1('A1').value = 3;
      sheet.cellA1('A2').value = 5;
      sheet.cellA1('A3').value = 9;
      sheet.cellA1('A4').value = 12;
      sheet.cellA1('A5').formula = 'SUBTOTAL(9,A1:A4)';
      sheet.cellA1('A6').formula = 'AGGREGATE(9,0,A1:A4)';
      sheet.cellA1('A7').formula = 'NA()';
      sheet.hiddenRows.add(1);
      expect(eval('AGGREGATE(9,,A1:A6)'), 29);
      expect(eval('AGGREGATE(9,1,A1:A6)'), 24);
      expect(eval('AGGREGATE(9,4,A1:A5)'), 58);
      expect(eval('AGGREGATE(9,5,A1:A4)'), 24);
      expect(eval('AGGREGATE(9,6,A1:A7)'), 87);
      expect(eval('AGGREGATE(9,4,A1:A7)'), '#N/A');
      expect(eval('AGGREGATE(9,4,12)'), '#VALUE!');
      expect(eval('AGGREGATE(9,6,{1,2,3})'), '#VALUE!');
      expect(eval('AGGREGATE(9,5,A1:A4+1)'), '#VALUE!');
      expect(eval('AGGREGATE(14,6,{1,#N/A,3},2)'), 1);
      expect(eval('AGGREGATE(15,6,{1,#N/A,3},2)'), 3);
      expect(eval('AGGREGATE(16,6,{1,3,5},0.25)'), 2);
      expect(eval('AGGREGATE(17,6,A1:A4,2)'), 7);
      expect(eval('AGGREGATE(18,6,A1:A4,0.2)'), 3);
      expect(eval('AGGREGATE(19,6,A1:A4,0)'), '#NUM!');
      expect(eval('AGGREGATE(13,0,A1:A4)'), '#N/A');
      expect(eval('AGGREGATE(16,6,A1:A4)'), '#VALUE!');
      expect(eval('AGGREGATE(9,8,A1:A4)'), '#VALUE!');
    },
  );

  test('MIRR uses separate finance and reinvestment rates in period order', () {
    expect(
      eval('MIRR({-100,-100,100,170},0.1,0.2)'),
      closeTo(0.14953922789482732, 1e-14),
    );
    expect(eval('MIRR({-100,"skip",FALSE,110},0.1,0.1)'), closeTo(0.1, 1e-14));
    expect(
      eval('MIRR({-100,0,110},0.1,0.1)'),
      closeTo(0.0488088481701516, 1e-14),
    );
    expect(eval('MIRR({-100,110},-1,0.1)'), closeTo(0.1, 1e-14));
    expect(eval('MIRR({1,2,3},0.1,0.2)'), '#DIV/0!');
    expect(eval('MIRR({-1,#REF!,3},0.1,0.2)'), '#REF!');
  });

  test('PDURATION allows a target below the initial investment', () {
    expect(eval('PDURATION(0.1,100,121)'), closeTo(2, 1e-14));
    expect(eval('PDURATION(0.06,20,10)'), closeTo(-11.89566104594187, 1e-13));
    expect(eval('PDURATION(1E-15,100,100)'), 0);
    expect(eval('PDURATION(0,100,121)'), '#NUM!');
    expect(eval('PDURATION(0.1,0,100)'), '#NUM!');
  });

  test('RRI calculates a compound rate including a complete loss', () {
    expect(eval('RRI(2,100,121)'), closeTo(0.1, 1e-14));
    expect(eval('RRI(2,100,0)'), -1);
    expect(eval('RRI(0,100,121)'), '#NUM!');
    expect(eval('RRI(2,0,100)'), '#NUM!');
    expect(eval('RRI(2,100,-121)'), '#NUM!');
  });

  test('FVSCHEDULE compounds each rate and preserves empty periods', () {
    sheet.cellA1('A1').value = 0.1;
    sheet.cellA1('A3').value = 0.2;
    expect(eval('FVSCHEDULE(100,{0.1,0.2})'), closeTo(132, 1e-12));
    expect(eval('FVSCHEDULE(100,A1:A3)'), closeTo(132, 1e-12));
    expect(eval('FVSCHEDULE(100,{0.1,"none"})'), '#VALUE!');
    expect(eval('FVSCHEDULE(100,{0.1,#N/A})'), '#N/A');
  });

  test('FACTDOUBLE alternates factors, truncates, and bounds the result', () {
    expect(eval('FACTDOUBLE(7)'), 105);
    expect(eval('FACTDOUBLE(6.9)'), 48);
    expect(eval('FACTDOUBLE(-1)'), 1);
    expect(eval('FACTDOUBLE(-2)'), '#NUM!');
    expect(eval('FACTDOUBLE(301)'), '#NUM!');
  });

  test('SERIESSUM evaluates exponents while keeping coefficient positions', () {
    sheet.cellA1('A1').value = 1;
    sheet.cellA1('A3').value = 3;
    expect(eval('SERIESSUM(2,1,2,{1,2,3})'), 114);
    expect(eval('SERIESSUM(2,0,1,A1:A3)'), 13);
    expect(eval('SERIESSUM(0,-1,1,{1,2})'), '#DIV/0!');
    expect(eval('SERIESSUM(2,0,1,{1,"text"})'), '#VALUE!');
  });

  test('DELTA compares full numeric values with zero as a default', () {
    expect(eval('DELTA(4,4)'), 1);
    expect(eval('DELTA(1E-15,0)'), 0);
    expect(eval('DELTA(0)'), 1);
    expect(eval('DELTA(0,)'), 1);
    expect(eval('DELTA("text",0)'), '#VALUE!');
    expect(eval('DELTA(TRUE,1)'), '#VALUE!');
    expect(eval('DELTA("5",5)'), 1);
  });

  test('GESTEP includes equality and defaults to the zero threshold', () {
    expect(eval('GESTEP(4,4)'), 1);
    expect(eval('GESTEP(1E-15,0)'), 1);
    expect(eval('GESTEP(-1)'), 0);
    expect(eval('GESTEP(4,4.1)'), 0);
    expect(eval('GESTEP(#REF!,0)'), '#REF!');
    expect(eval('GESTEP(TRUE,1)'), '#VALUE!');
    expect(eval('GESTEP("5","4")'), 1);
  });

  test('SKEW.P scales population moments and rejects degenerate data', () {
    expect(eval('SKEW.P(1,2,5)'), closeTo(0.5280049792181879, 1e-14));
    expect(
      eval('SKEW.P({1,2,5,"ignored",FALSE})'),
      closeTo(0.5280049792181879, 1e-14),
    );
    expect(eval('SKEW.P(1,2,3)'), closeTo(0, 1e-14));
    expect(eval('SKEW.P(1,2)'), '#DIV/0!');
    expect(eval('SKEW.P(1,1,1)'), '#DIV/0!');
  });

  test('PERCENTRANK.INC respects ties, interpolation, and significance', () {
    expect(eval('PERCENTRANK.INC({5},5)'), 1);
    expect(eval('PERCENTRANK.INC({0,0,10,20},0)'), 0);
    expect(eval('PERCENTRANK.INC({0,0,10,20},5,8)'), 0.5);
    expect(eval('PERCENTRANK.INC({3,5,9,12},5)'), 0.333);
    expect(eval('PERCENTRANK.INC({3,5,9,12},5,)'), 0.333);
    expect(eval('PERCENTRANK.INC({3,5,9,12},5,0)'), '#NUM!');
    expect(eval('PERCENTRANK.INC({3,5,9,12},13)'), '#N/A');
  });

  test('PERCENTRANK.EXC excludes endpoints and broadcasts target ranks', () {
    expect(eval('PERCENTRANK.EXC({0,0,10,20},0)'), 0.2);
    expect(eval('PERCENTRANK.EXC({0,0,10,20},20)'), 0.8);
    expect(eval('PERCENTRANK.EXC({0,0,10,20},21,8)'), '#N/A');
    final spill = eval('PERCENTRANK.EXC({0,0,10,20},{0;20})') as FormulaSpill;
    expect(spill.rows, [
      [0.2],
      [0.8],
    ]);
  });

  test('utility functions check ranges and work against the shared budget', () {
    sheet.cellA1('A1').value = 3;
    sheet.cellA1('A40000').value = 5;
    expect(eval('AGGREGATE(9,0,A:A)'), 8);
    expect(
      eval('FACTDOUBLE(200)', budget: FormulaBudget(maxEvaluations: 4)),
      startsWith('#ERROR!'),
    );
  });
}
