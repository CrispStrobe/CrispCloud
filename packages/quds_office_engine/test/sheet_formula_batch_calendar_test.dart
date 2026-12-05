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
      budget: FormulaBudget(maxRangeCells: 80),
    ),
  );

  test(
    'DATEVALUE parses regional dates and honors the workbook date system',
    () {
      expect(eval('=DATEVALUE("22-MAY-2011")'), 40685);
      expect(eval('=DATEVALUE("May 22, 2011 3:15 PM")'), 40685);
      expect(eval('=DATEVALUE("1/1/2008")'), 39448);
      expect(eval('=DATEVALUE("1900-02-29")'), 60);
      expect(eval('=DATEVALUE("2/30/2025")'), '#VALUE!');
      expect(eval('=DATEVALUE(39448)'), '#VALUE!');
      book.formulaLocale = 'de_DE';
      expect(eval('=DATEVALUE("22.05.2011")'), 40685);
      book.uses1904Dates = true;
      expect(eval('=DATEVALUE("01.01.1904")'), 0);
      expect(eval('=DATEVALUE("31.12.1903")'), '#VALUE!');
    },
  );

  test('TIMEVALUE handles meridiem, date portions, and elapsed hours', () {
    expect(
      eval('=TIMEVALUE("2011-01-05 6:35 AM")'),
      closeTo(395 / 1440, 1e-14),
    );
    expect(eval('=TIMEVALUE("12:00 AM")'), 0);
    expect(eval('=TIMEVALUE("12:00 PM")'), 0.5);
    expect(eval('=TIMEVALUE("25:30")'), closeTo(1.5 / 24, 1e-14));
    expect(eval('=TIMEVALUE("12:60")'), '#VALUE!');
    expect(eval('=TIMEVALUE("13:00 PM")'), '#VALUE!');
    expect(eval('=TIMEVALUE(0.5)'), '#VALUE!');
  });

  test('WEEKNUM distinguishes Sunday, Monday, and ISO week starts', () {
    expect(eval('=WEEKNUM(DATE(2023,1,1))'), 1);
    expect(eval('=WEEKNUM(DATE(2023,1,2),1)'), 1);
    expect(eval('=WEEKNUM(DATE(2023,1,2),2)'), 2);
    expect(eval('=WEEKNUM(DATE(2023,1,2),11)'), 2);
    expect(eval('=WEEKNUM(DATE(2023,1,1),21)'), 52);
    expect(eval('=WEEKNUM(DATE(2023,1,1),18)'), '#NUM!');
  });

  test(
    'ISOWEEKNUM follows the Thursday year boundary in either date system',
    () {
      expect(eval('=ISOWEEKNUM(DATE(2021,1,1))'), 53);
      expect(eval('=ISOWEEKNUM(DATE(2021,1,4))'), 1);
      expect(eval('=ISOWEEKNUM(DATE(2018,12,31))'), 1);
      expect(eval('=ISOWEEKNUM(-1)'), '#NUM!');
      book.uses1904Dates = true;
      expect(eval('=ISOWEEKNUM(DATE(2021,1,1))'), 53);
    },
  );

  test('WORKDAY skips weekends and deduplicates sparse holidays', () {
    sheet.cellA1('B2').value = eval('=DATE(2024,1,8)');
    sheet.cellA1('B10').value = sheet.cellA1('B2').value;
    expect(eval('=WORKDAY(DATE(2024,1,5),1,B:B)'), eval('=DATE(2024,1,9)'));
    expect(eval('=WORKDAY(DATE(2024,1,8),-1)'), eval('=DATE(2024,1,5)'));
    expect(eval('=WORKDAY(DATE(2024,1,6),0)'), eval('=DATE(2024,1,6)'));
    expect(eval('=WORKDAY(2958465,2)'), '#NUM!');
  });

  test(
    'WORKDAY.INTL handles custom weekend codes, masks and omitted weekends',
    () {
      sheet.cellA1('B2').value = eval('=DATE(2024,1,8)');
      expect(eval('=WORKDAY.INTL(DATE(2012,1,1),90,11)'), 41013);
      expect(
        eval('=WORKDAY.INTL(DATE(2024,1,4),1,7)'),
        eval('=DATE(2024,1,7)'),
      );
      expect(
        eval('=WORKDAY.INTL(DATE(2024,1,4),1,"0000110")'),
        eval('=DATE(2024,1,7)'),
      );
      expect(
        eval('=WORKDAY.INTL(DATE(2024,1,5),1,,B2)'),
        eval('=DATE(2024,1,9)'),
      );
      expect(eval('=WORKDAY.INTL(DATE(2024,1,5),1,"1111111")'), '#VALUE!');
      expect(eval('=WORKDAY.INTL(DATE(2024,1,5),1,0)'), '#NUM!');
    },
  );

  test(
    'NETWORKDAYS.INTL counts endpoints, negative ranges and custom holidays',
    () {
      expect(eval('=NETWORKDAYS.INTL(DATE(2006,1,1),DATE(2006,1,31))'), 22);
      expect(eval('=NETWORKDAYS.INTL(DATE(2006,2,28),DATE(2006,1,31))'), -21);
      expect(
        eval(
          '=NETWORKDAYS.INTL(DATE(2006,1,1),DATE(2006,2,1),7,{"2006/1/2","2006/1/16"})',
        ),
        22,
      );
      expect(
        eval('=NETWORKDAYS.INTL(DATE(2024,1,1),DATE(2024,1,8),"1111111")'),
        0,
      );
      expect(eval('=NETWORKDAYS.INTL(40000,40010,"0")'), '#VALUE!');
    },
  );

  test('YEARFRAC uses all five bases with leap years and reversed dates', () {
    const dates = 'DATE(2012,1,1),DATE(2012,7,30)';
    expect(eval('=YEARFRAC($dates)'), closeTo(0.5805555555555556, 1e-14));
    expect(eval('=YEARFRAC($dates,1)'), closeTo(211 / 366, 1e-14));
    expect(eval('=YEARFRAC($dates,2)'), closeTo(211 / 360, 1e-14));
    expect(eval('=YEARFRAC($dates,3)'), closeTo(211 / 365, 1e-14));
    expect(eval('=YEARFRAC($dates,4)'), closeTo(209 / 360, 1e-14));
    expect(
      eval('=YEARFRAC(DATE(2024,3,31),DATE(2024,2,29),0)'),
      closeTo(31 / 360, 1e-14),
    );
    expect(
      eval('=YEARFRAC(DATE(2024,3,31),DATE(2024,2,29),4)'),
      closeTo(31 / 360, 1e-14),
    );
    expect(eval('=YEARFRAC($dates,5)'), '#NUM!');
  });

  test('DAYS360 implements US and European month-end conventions', () {
    expect(eval('=DAYS360(DATE(2011,1,1),DATE(2011,12,31))'), 360);
    expect(eval('=DAYS360(DATE(2011,1,1),DATE(2011,12,31),TRUE)'), 359);
    expect(eval('=DAYS360(DATE(2024,2,29),DATE(2024,3,31))'), 30);
    expect(eval('=DAYS360(DATE(2024,2,29),DATE(2024,3,31),TRUE)'), 31);
    expect(eval('=DAYS360(DATE(2011,2,1),DATE(2011,1,30),TRUE)'), -1);
    expect(eval('=DAYS360("invalid",42000)'), '#VALUE!');
  });

  test(
    'ISPMT calculates interest at beginning and end of an even-principal loan',
    () {
      expect(eval('=ISPMT(0.10,0,3,8000000)'), -800000);
      expect(eval('=ISPMT(0.10,3,3,8000000)'), 0);
      expect(eval('=ISPMT(0.01,18,24,120000)'), -300);
      expect(eval('=ISPMT(0.01,1,0,1000)'), '#DIV/0!');
    },
  );

  test('EFFECT converts nominal rates with truncated compounding periods', () {
    expect(eval('=EFFECT(0.0525,4.9)'), closeTo(0.053542667370758, 1e-14));
    expect(eval('=EFFECT(1E-16,12)'), closeTo(1e-16, 1e-29));
    expect(eval('=EFFECT(0.0525,0.9)'), '#NUM!');
    expect(eval('=EFFECT(0,4)'), '#NUM!');
  });

  test('NOMINAL reverses EFFECT and propagates invalid inputs', () {
    expect(eval('=NOMINAL(EFFECT(0.0525,4),4.9)'), closeTo(0.0525, 1e-14));
    expect(eval('=NOMINAL(0.053542667370758,4)'), closeTo(0.0525, 1e-14));
    expect(eval('=NOMINAL(0.05,0)'), '#NUM!');
    expect(eval('=NOMINAL(1/0,4)'), '#DIV/0!');
  });
}
