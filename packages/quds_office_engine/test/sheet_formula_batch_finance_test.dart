import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late SmlWorkbook book;
  late SmlWorksheet sheet;

  setUp(() {
    book = SmlWorkbook(
      formulaLocale: 'en_US',
      sheets: [SmlWorksheet(name: 'Data', sheetId: 1)],
    );
    sheet = book.firstSheet;
  });

  Object? eval(String formula) => evaluateFormula(
    formula,
    FormulaContext(
      workbook: book,
      sheet: sheet,
      origin: SmlCellRef.parse('H1'),
      budget: FormulaBudget(maxRangeCells: 10000),
    ),
  );

  void cashFlowSchedule() {
    final values = [-10000, 2750, 4250, 3250, 2750];
    final dates = [
      'DATE(2008,1,1)',
      'DATE(2008,3,1)',
      'DATE(2008,10,30)',
      'DATE(2009,2,15)',
      'DATE(2009,4,1)',
    ];
    for (final (i, value) in values.indexed) {
      sheet.cellA1('A${i + 1}').value = value;
      sheet.cellA1('B${i + 1}').value = eval(dates[i]);
    }
  }

  test('XIRR discounts irregular cash flows and honors the initial guess', () {
    cashFlowSchedule();
    expect(eval('XIRR(A1:A5,B1:B5)'), closeTo(0.373362534, 1e-8));
    expect(eval('XIRR({-100,90},{100,465},-0.1)'), closeTo(-0.1, 1e-13));
    expect(
      eval('XIRR({-100,230,-132},{100,465,830},0.12)'),
      closeTo(0.1, 1e-12),
    );
    expect(
      eval('XIRR({-100,230,-132},{100,465,830},0.21)'),
      closeTo(0.2, 1e-12),
    );
    expect(
      eval('XIRR({-100,110},{"2024-01-01","2025-01-01"},)'),
      closeTo(0.099713585934141, 1e-10),
    );
    expect(eval('XIRR({100,110},{100,465})'), '#NUM!');
    expect(eval('XIRR({-100,110},{100})'), '#NUM!');
    expect(eval('XIRR({-100,110},{100,99})'), '#NUM!');
    expect(eval('XIRR({-100,"abc"},{100,465})'), '#VALUE!');
  });

  test('XNPV uses a 365-day year and truncates date serials', () {
    cashFlowSchedule();
    expect(eval('XNPV(0.09,A1:A5,B1:B5)'), closeTo(2086.647602031536, 1e-8));
    expect(eval('XNPV(0.1,{-100,121},{100.9,465.1})'), closeTo(10, 1e-12));
    expect(
      eval('XNPV(0.1,{100,100},{100,465})'),
      closeTo(190.909090909091, 1e-12),
    );
    expect(eval('XNPV({0.1,0.2},{-100,121},{100,465})'), '#VALUE!');
    expect(eval('XNPV(0,{-100,110},{100,465})'), '#NUM!');
    expect(eval('XNPV(-0.1,{-100,110},{100,465})'), '#NUM!');
    expect(eval('XNPV(0.1,{-100,110},{"2024-01-01","2025-01-01"})'), '#VALUE!');
    expect(eval('XNPV(0.1,{-100,110},{100,99})'), '#NUM!');
    expect(eval('XNPV(0.1,{-100,110},{-1,365})'), '#NUM!');
    sheet.cellA1('B2')
      ..type = SmlCellType.error
      ..value = '#REF!';
    expect(eval('XNPV(0.09,A1:A5,B1:B5)'), '#REF!');
  });

  test('RATE solves annuities with optional future balances and timing', () {
    expect(eval('RATE(10,0,-1000,2000)'), closeTo(0.0717734625362931, 1e-13));
    expect(
      eval('RATE(60,-377.42,20000,,,0.01)'),
      closeTo(0.004166241682190817, 1e-8),
    );
    expect(eval('RATE(12,-100,1100,0,1)'), closeTo(0.01623132817446206, 1e-8));
    expect(
      eval('RATE(60,-377.42,20000)'),
      closeTo(0.004166241682190817, 1e-12),
    );
    expect(eval('RATE(10,-100,1000,0,0,0)'), closeTo(0, 1e-13));
    expect(eval('RATE(10,100,1000)'), '#NUM!');
    expect(eval('RATE(0,-100,1000)'), '#NUM!');
  });

  test('NPER handles loan repayment, zero rates, and insolvent payments', () {
    expect(eval('NPER(0.01,-100,1000)'), closeTo(10.58864445942324, 1e-12));
    expect(eval('NPER(0.01,-100,-1000,10000,1)'), closeTo(59.67386567, 1e-8));
    expect(eval('NPER(0,-100,1000)'), 10);
    expect(eval('NPER(0.01,100,1000)'), closeTo(-9.57859404, 1e-8));
    expect(eval('NPER(0,0,1000)'), '#DIV/0!');
    expect(eval('NPER(0.1,-50,1000)'), '#NUM!');
  });

  test('IPMT handles fractional periods and loans paid upfront', () {
    expect(eval('IPMT(0.05,1,10,1000)'), closeTo(-50, 1e-12));
    expect(eval('IPMT(0.05,1.5,10,1000)'), closeTo(-48.03662843149873, 1e-8));
    expect(eval('IPMT(0.05,1,10,1000,,1)'), 0);
    expect(eval('IPMT(0.05,2,10,1000,,1)'), closeTo(-43.83311547784, 1e-8));
    expect(eval('IPMT(0,1,10,1000)'), 0);
    expect(eval('IPMT(-0.05,2,10,1000)'), closeTo(43.7696732032726, 1e-12));
    expect(eval('IPMT(0.05,11,10,1000)'), '#NUM!');
  });

  test('PPMT preserves signs and accounts for future balances', () {
    expect(eval('PPMT(0.05,1,10,1000)'), closeTo(-79.50457496545661, 1e-12));
    expect(
      eval('PPMT(0.05,1,10,-1000,200)'),
      closeTo(63.60365997236529, 1e-12),
    );
    expect(eval('PPMT(0,2,10,1000,500)'), -150);
    expect(eval('PPMT(0.05,0,10,1000)'), '#NUM!');
  });

  test(
    'CUMIPMT sums the inclusive interest interval without looping over it',
    () {
      expect(
        eval('CUMIPMT(0.09/12,360,125000,13,24,0)'),
        closeTo(-11135.232130750845, 1e-8),
      );
      expect(eval('CUMIPMT(0.09/12,360,125000,1,1,0)'), closeTo(-937.5, 1e-10));
      expect(eval('CUMIPMT(0.09/12,360,125000,1,1,1)'), 0);
      expect(
        eval('CUMIPMT(0.01,10,100,1.5,2.5,0)'),
        closeTo(-1.90441792344883, 1e-12),
      );
      expect(eval('CUMIPMT(0.01,10,100,1,11,0)'), '#NUM!');
      expect(eval('CUMIPMT(0,10,100,1,2,0)'), '#NUM!');
    },
  );

  test('CUMPRINC handles beginning payments and very long schedules', () {
    expect(
      eval('CUMPRINC(0.09/12,360,125000,13,24,0)'),
      closeTo(-934.107123420878, 1e-8),
    );
    expect(eval('CUMPRINC(0.05,10,1000,1,10,1)'), closeTo(-1000, 1e-10));
    expect(
      eval('CUMPRINC(0.00001,1000000000,1000,1,1000000000,0)'),
      closeTo(-1000, 1e-10),
    );
    expect(eval('CUMPRINC(0.01,10,100,3,2,0)'), '#NUM!');
    expect(eval('CUMPRINC(0.01,10,100,1,2,2)'), '#NUM!');
  });

  test('SLN spreads the difference between cost and salvage across life', () {
    expect(eval('SLN(30000,7500,10)'), 2250);
    expect(eval('SLN(1000,2000,5)'), -200);
    expect(eval('SLN(1000,100,-5)'), -180);
    expect(eval('SLN(30000,7500,0)'), '#DIV/0!');
    expect(eval('SLN(NA(),7500,10)'), '#N/A');
  });

  test('SYD handles fractional periods and rejects periods beyond life', () {
    expect(eval('SYD(30000,7500,10,1)'), closeTo(4090.909090909091, 1e-12));
    expect(eval('SYD(30000,7500,10,1.5)'), closeTo(3886.363636363636, 1e-12));
    expect(eval('SYD(1000,2000,5,1)'), closeTo(-333.3333333333333, 1e-12));
    expect(eval('SYD(30000,7500,10,11)'), '#NUM!');
  });

  test('DB rounds the rate and accounts for partial first and last years', () {
    expect(eval('DB(1000000,100000,6,1,)'), 319000);
    expect(eval('DB(1000000,100000,6,1,7)'), closeTo(186083.3333333333, 1e-8));
    expect(eval('DB(1000000,100000,6,7,7)'), closeTo(15845.098473848082, 1e-8));
    expect(eval('DB(1000,100,5,1.5)'), 369);
    expect(eval('DB(1000,100,5.5,3)'), closeTo(148.073688, 1e-10));
    expect(eval('DB(1000,100,5,2,7.5)'), closeTo(289.57275, 1e-10));
    expect(eval('DB(1000,2000,5,1)'), -149);
    expect(eval('DB(1000000,100000,6,7)'), '#NUM!');
    expect(eval('DB(1000000,100000,6,1,0)'), '#NUM!');
  });

  test('DDB handles fractional periods without depreciating below salvage', () {
    expect(eval('DDB(2400,300,10,1,)'), 480);
    expect(eval('DDB(2400,300,10,1.5)'), closeTo(429.32505167995964, 1e-12));
    expect(eval('DDB(2400,300,10,10)'), closeTo(22.1225472, 1e-10));
    expect(eval('DDB(2400,300,10,1,1.5)'), 360);
    expect(eval('DDB(1000,2000,5,1)'), 0);
    expect(eval('DDB(2400,300,10,11)'), '#NUM!');
  });

  test('scalar finance arguments spill and preserve errors in the output', () {
    sheet.cellA1('A1').value = 5;
    sheet.cellA1('A2').value = 10;
    sheet.cellA1('A3').value = 0;
    sheet.cellA1('H1').formula = 'SLN(30000,7500,A1:A3)';
    FormulaDepGraph(book).recalculate();
    expect(sheet.cellA1('H1').value, 4500);
    expect(sheet.cellA1('H2').value, 2250);
    expect(sheet.cellA1('H3').value, '#DIV/0!');

    final result = eval('RATE({10,20},0,-1000,2000)');
    expect(result, isA<FormulaSpill>());
    expect((result as FormulaSpill).rows.single, [
      closeTo(0.0717734625362931, 1e-12),
      closeTo(0.0352649238413776, 1e-12),
    ]);
  });
}
