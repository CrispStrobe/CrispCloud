import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  const settlement = 'DATE(2025,1,1)';
  const maturity = 'DATE(2025,1,1)+90';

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
      budget: FormulaBudget(maxEvaluations: 10000),
    ),
  );

  test('DOLLARDE decodes signed fractional quotations', () {
    expect(eval('DOLLARDE(1.02,16)'), closeTo(1.125, 1e-14));
    expect(eval('DOLLARDE(1.1,32)'), closeTo(1.3125, 1e-14));
    expect(eval('DOLLARDE(-1.02,16.9)'), closeTo(-1.125, 1e-14));
    expect(eval('DOLLARDE(1.02,-0.5)'), '#NUM!');
    expect(eval('DOLLARDE(1.02,0.5)'), '#DIV/0!');
  });

  test('DOLLARFR encodes signed fractional quotations', () {
    expect(eval('DOLLARFR(1.125,16)'), 1.02);
    expect(eval('DOLLARFR(1.125,32)'), 1.04);
    expect(eval('DOLLARFR(-1.125,16.9)'), -1.02);
    expect(eval('DOLLARFR(1.125,0)'), '#DIV/0!');
    expect(eval('DOLLARFR(1.125,-16)'), '#NUM!');
  });

  test(
    'TBILLPRICE discounts actual settlement days and validates maturity',
    () {
      expect(eval('TBILLPRICE($settlement,$maturity,0.08)'), 98);
      expect(eval('TBILLPRICE("2025-01-01","2025-04-01",0.08)'), 98);
      expect(eval('TBILLPRICE($settlement,$maturity+0.9,0.08)'), 98);
      expect(eval('TBILLPRICE("bad",$maturity,0.08)'), '#VALUE!');
      expect(eval('TBILLPRICE($settlement,$settlement,0.08)'), '#NUM!');
      expect(eval('TBILLPRICE($settlement,$settlement+366,0.08)'), '#NUM!');
      expect(eval('TBILLPRICE($settlement,$maturity,5)'), '#NUM!');
    },
  );

  test('TBILLYIELD converts a purchase price to annual yield', () {
    expect(
      eval('TBILLYIELD($settlement,$maturity,98)'),
      closeTo(0.08163265306122448, 1e-14),
    );
    expect(
      eval('TBILLYIELD($settlement,$maturity,101)'),
      closeTo(-4 / 101, 1e-14),
    );
    expect(eval('TBILLYIELD($settlement,$maturity,0)'), '#NUM!');
  });

  test('TBILLEQ switches to the longer-term bond-equivalent yield', () {
    expect(
      eval('TBILLEQ($settlement,$maturity,0.08)'),
      closeTo(0.08276643990929705, 1e-14),
    );
    expect(
      eval('TBILLEQ(DATE(2024,3,31),DATE(2025,3,31),0.0914)'),
      closeTo(0.09965155236972731, 1e-14),
    );
    expect(eval('TBILLEQ($settlement,$maturity,0)'), '#NUM!');
  });

  test('DISC recognizes omitted basis and actual day-count conventions', () {
    expect(eval('DISC($settlement,$maturity,98,100,)'), closeTo(0.08, 1e-14));
    expect(
      eval('DISC($settlement,$maturity,98,100,2.9)'),
      closeTo(0.08, 1e-14),
    );
    expect(
      eval('DISC($settlement,$maturity,98,100,3)'),
      closeTo(0.02 * 365 / 90, 1e-14),
    );
    expect(eval('DISC($settlement,$maturity,98,100,5)'), '#NUM!');
  });

  test('INTRATE annualizes the change from investment to redemption', () {
    expect(
      eval('INTRATE($settlement,$maturity,98,100,2)'),
      closeTo(0.08163265306122448, 1e-14),
    );
    expect(
      eval('INTRATE($settlement,$maturity,100,95,2)'),
      closeTo(-0.2, 1e-14),
    );
    expect(eval('INTRATE($settlement,$maturity,0,100,2)'), '#NUM!');
  });

  test('RECEIVED computes redemption on the selected day-count basis', () {
    expect(eval('RECEIVED($settlement,$maturity,98,0.08,2)'), 100);
    expect(
      eval('RECEIVED(DATE(2024,2,15),DATE(2024,8,15),1000000,0.0575,1)'),
      closeTo(1029434.514, 0.001),
    );
    expect(eval('RECEIVED($settlement,$maturity,100,5,2)'), '#NUM!');
  });

  test('PRICEDISC discounts redemption and supports the 1904 system', () {
    book.uses1904Dates = true;
    expect(eval('PRICEDISC($settlement,$maturity,0.08,100,2)'), 98);
    expect(eval('PRICEDISC($settlement,$maturity,0.08,100,0)'), 98);
    expect(eval('PRICEDISC($settlement,$maturity,0,100,2)'), '#NUM!');
  });

  test('YIELDDISC converts discounted prices and validates date order', () {
    expect(
      eval('YIELDDISC($settlement,$maturity,98,100,2)'),
      closeTo(0.08163265306122448, 1e-14),
    );
    expect(
      eval('YIELDDISC($settlement,$maturity,105,100,2)'),
      closeTo(-4 / 21, 1e-14),
    );
    expect(eval('YIELDDISC($maturity,$settlement,98,100,2)'), '#NUM!');
  });

  test('VDB prorates intervals and honors the straight-line switch', () {
    expect(eval('VDB(2400,300,10,0,0.875,1.5)'), 315);
    expect(eval('VDB(2400,300,10,0.5,1.5)'), closeTo(432, 1e-12));
    expect(eval('VDB(1000,0,5,3,5,,TRUE)'), closeTo(138.24, 1e-12));
    expect(eval('VDB(1000,0,5,3,5,2,FALSE)'), closeTo(216, 1e-12));
    expect(eval('VDB(1000,2000,5,0,1)'), -1000);
    expect(eval('VDB(2400,300,10,0,1,0)'), 210);
    expect(eval('VDB(2400,300,10,0,11)'), '#NUM!');
    expect(
      eval('VDB(1000,100,8,2.1,7.15,1.3)'),
      closeTo(507.11049463388883, 1e-12),
    );
    expect(
      eval('VDB(1000,100,8,2.1,7.15,1.3,TRUE)'),
      closeTo(408.05545654567476, 1e-12),
    );
    expect(
      eval('VDB(1000,100,8,4.2,7.15)'),
      closeTo(171.66275024414062, 1e-12),
    );
    expect(eval('VDB(1000,0,5,3.5,4.5)'), closeTo(115.2, 1e-12));
  });

  test('VDB shifts the switch schedule by the fractional opening period', () {
    expect(
      eval('VDB(1000,100,8,4.2,7.15,1.3)'),
      closeTo(287.8317046610514, 1e-12),
    );
    expect(
      eval('VDB(1000,100,7.5,4.2,4.45,2)'),
      closeTo(18.252044993141286, 1e-11),
    );
    expect(
      eval('VDB(1000,100,7,6.2,6.45,2)'),
      closeTo(6.305287034192496, 1e-12),
    );
    expect(eval('VDB(1000,502,.6,.24,.54,3)'), closeTo(249, 1e-12));
    expect(eval('VDB(1000,0,1,.47,.59,1)'), closeTo(120, 1e-12));
    expect(eval('VDB(1000,0,1,.77,1,1.99)'), closeTo(52.9, 1e-12));
    expect(eval('VDB(1000,1200,2.5,.68,1.28,2)'), closeTo(-120, 1e-12));
    expect(eval('VDB(1000,1200,2.5,.26,1.65,.5,TRUE)'), 0);
  });

  test('AMORLINC prorates the first period and caps final depreciation', () {
    const firstPeriod = 'DATE(2025,7,1)';
    expect(eval('AMORLINC(1000,$settlement,$firstPeriod,100,1,0.1,3)'), 100);
    expect(
      eval('AMORLINC(1000,$settlement,$firstPeriod,100,0,0.1,3)'),
      closeTo(18100 / 365, 1e-12),
    );
    expect(
      eval('AMORLINC(1000,$settlement,$firstPeriod,100,9,0.1,3)'),
      closeTo(100 - 18100 / 365, 1e-12),
    );
    expect(eval('AMORLINC(1000,$settlement,$firstPeriod,100,10,0.1,3)'), 0);
    expect(eval('AMORLINC(1000,$settlement,$firstPeriod,100,0,0,3)'), '#NUM!');
    expect(
      eval('AMORLINC(1000,$settlement,$firstPeriod,100,1,0.1,2)'),
      '#NUM!',
    );
  });

  test('security functions broadcast dates and preserve cell errors', () {
    sheet.cellA1('A1').value = '2025-04-01';
    sheet.cellA1('A2')
      ..value = '#REF!'
      ..type = SmlCellType.error;
    final result = eval('TBILLPRICE($settlement,A1:A2,0.08)');
    expect(result, isA<FormulaSpill>());
    expect((result! as FormulaSpill).rows, [
      [98],
      ['#REF!'],
    ]);
  });
}
