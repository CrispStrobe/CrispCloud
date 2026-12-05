import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  const settlement = 'DATE(2024,5,15)';
  const maturity = 'DATE(2026,12,31)';
  const shortSettlement = 'DATE(2025,10,1)';
  const shortMaturity = 'DATE(2026,1,1)';
  const regularTerms = 'DATE(2008,1,1),DATE(2016,1,1),0.08,0.09,2,1';

  late SmlWorkbook book;

  setUp(() {
    book = SmlWorkbook(
      formulaLocale: 'en_US',
      sheets: [SmlWorksheet(name: 'Data', sheetId: 1)],
    );
  });

  Object? eval(String formula) => evaluateFormula(
    formula,
    FormulaContext(
      workbook: book,
      sheet: book.firstSheet,
      origin: SmlCellRef.parse('H1'),
      budget: FormulaBudget(maxEvaluations: 10000),
    ),
  );

  test('COUPDAYBS accrues from the previous coupon', () {
    expect(eval('COUPDAYBS($settlement,$maturity,2,1)'), 136);
    expect(eval('COUPDAYBS($settlement,$maturity,2,)'), 135);
    expect(eval('COUPDAYBS(DATE(2024,6,30),$maturity,2,1)'), 0);
    expect(eval('COUPDAYBS("invalid",$maturity,2,1)'), '#VALUE!');
  });

  test('COUPDAYS uses actual or nominal period lengths', () {
    expect(eval('COUPDAYS($settlement,$maturity,2,0)'), 180);
    expect(eval('COUPDAYS($settlement,$maturity,2,1)'), 182);
    expect(eval('COUPDAYS($settlement,$maturity,2,2)'), 180);
    expect(eval('COUPDAYS($settlement,$maturity,2,3)'), 182.5);
    expect(eval('COUPDAYS($settlement,$maturity,3,1)'), '#NUM!');
  });

  test('COUPDAYSNC measures the remaining time until the next coupon', () {
    expect(eval('COUPDAYSNC($settlement,$maturity,2)'), 45);
    expect(eval('COUPDAYSNC($settlement,$maturity,2,1)'), 46);
    expect(eval('COUPDAYSNC($settlement,$maturity,2,2)'), 46);
    expect(eval('COUPDAYSNC($settlement,$maturity,2,3)'), 46);
    expect(eval('COUPDAYSNC($settlement,$maturity,2,4)'), 45);
    expect(eval('COUPDAYSNC($settlement,$maturity,2,5)'), '#NUM!');
  });

  test('COUPNCD preserves end-of-month coupons across leap years', () {
    expect(eval('COUPNCD($settlement,$maturity,2,1)'), eval('DATE(2024,6,30)'));
    expect(
      eval('COUPNCD(DATE(2024,2,28),DATE(2025,8,31),2,1)'),
      eval('DATE(2024,2,29)'),
    );
    expect(
      eval('COUPNCD(DATE(2024,2,29),DATE(2025,8,30),2,1)'),
      eval('DATE(2024,8,30)'),
    );
  });

  test('COUPNUM counts the maturity payment and excludes settlement', () {
    expect(eval('COUPNUM($settlement,$maturity,2,1)'), 6);
    expect(eval('COUPNUM(DATE(2024,6,30),$maturity,2.9,1.9)'), 5);
    expect(eval('COUPNUM($maturity,$maturity,2,1)'), '#NUM!');
  });

  test('COUPPCD returns serials in the workbook date system', () {
    expect(
      eval('COUPPCD($settlement,$maturity,2,1)'),
      eval('DATE(2023,12,31)'),
    );
    book.uses1904Dates = true;
    expect(
      eval('COUPPCD("2024-06-30","2026-12-31",2,1)'),
      eval('DATE(2024,6,30)'),
    );
    expect(eval('COUPDAYBS(DATE(1904,1,1),DATE(1904,6,30),1)'), 181);
  });

  test('PRICE discounts regular cash flows and prorates the last period', () {
    expect(
      eval('PRICE(DATE(2008,2,15),DATE(2017,11,15),.0575,.065,100,2,0)'),
      closeTo(94.63436162, 1e-8),
    );
    final shortPrice = 103 / (1 + 0.5 * 0.04) - 1.5;
    expect(
      eval('PRICE($shortSettlement,$shortMaturity,.06,.08,100,2)'),
      closeTo(shortPrice, 1e-12),
    );
    expect(eval('PRICE($settlement,$maturity,.05,-.01,100,2)'), '#NUM!');
    expect(eval('PRICE($settlement,$maturity,.05,.01,0,2)'), '#NUM!');
  });

  test('YIELD inverts both multi-payment and single-payment prices', () {
    expect(
      eval('YIELD(DATE(2008,2,15),DATE(2016,11,15),.0575,95.04287,100,2,0)'),
      closeTo(.065, 1e-7),
    );
    expect(
      eval(
        'YIELD($shortSettlement,$shortMaturity,.06,103/(1+.5*.04)-1.5,100,2)',
      ),
      closeTo(.08, 1e-12),
    );
    expect(
      eval('YIELD(DATE(2024,12,31),$maturity,0,110,100,2,1)'),
      closeTo(2 * (0.9764540896763105 - 1), 1e-12),
    );
    expect(eval('YIELD($settlement,$maturity,.05,0,100,2)'), '#NUM!');
  });

  test('DURATION weights coupon and redemption cash flow times', () {
    expect(eval('DURATION($regularTerms)'), closeTo(5.9937749555, 1e-9));
    expect(
      eval('DURATION(DATE(2024,12,31),$maturity,0,0,2,1)'),
      closeTo(2, 1e-12),
    );
    expect(eval('DURATION($settlement,$maturity,-.01,0,2)'), '#NUM!');
  });

  test('MDURATION divides Macaulay duration by periodic yield growth', () {
    expect(
      eval('MDURATION($regularTerms)'),
      closeTo(5.9937749555 / 1.045, 1e-9),
    );
    expect(eval('MDURATION($settlement,$maturity,.01,-.05,2)'), '#NUM!');
  });

  test('ACCRINTM defaults par to 1000 and follows the selected basis', () {
    expect(
      eval('ACCRINTM(39539,39614,0.1,1000,3)'),
      closeTo(20.54794521, 1e-8),
    );
    expect(eval('ACCRINTM(39539,39614,0.1,,3)'), closeTo(20.54794521, 1e-8));
    expect(
      eval('ACCRINTM(39539,39614,0.1)'),
      eval('ACCRINTM(39539,39614,.1,1000,0)'),
    );
    expect(eval('ACCRINTM(39539,39614,.1,0)'), '#NUM!');
  });

  test(
    'PRICEMAT subtracts accrued interest from the discounted maturity value',
    () {
      expect(
        eval(
          'PRICEMAT(DATE(2008,2,15),DATE(2008,4,13),DATE(2007,11,11),.061,.061,0)',
        ),
        closeTo(99.98449888, 1e-8),
      );
      expect(eval('PRICEMAT($settlement,$maturity,DATE(2024,1,1),0,0,1)'), 100);
      expect(
        eval('PRICEMAT($settlement,$maturity,$maturity,.061,.061)'),
        '#NUM!',
      );
    },
  );

  test('coupon functions broadcast dates and preserve cell errors', () {
    final sheet = book.firstSheet;
    sheet.cellA1('A1').value = '2024-05-15';
    sheet.cellA1('A2')
      ..value = '#REF!'
      ..type = SmlCellType.error;
    final result = eval('COUPNUM(A1:A2,$maturity,2,1)');
    expect(result, isA<FormulaSpill>());
    expect((result! as FormulaSpill).rows, [
      [6],
      ['#REF!'],
    ]);
  });
}
