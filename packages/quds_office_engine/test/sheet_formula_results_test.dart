import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

/// Results as Excel and LibreOffice give them.
void main() {
  Object? eval(String formula) {
    final book = SmlWorkbook()..formulaLocale = 'en_US';
    final sheet = book.firstSheet;
    for (final (row, value) in [3, 1.5, null, 'text', true, 7, '5'].indexed) {
      sheet.cell(SmlCellRef(0, row)).value = value;
    }
    sheet.cellA1('H1').formula = formula;
    FormulaEvaluator.recalculate(book);
    return sheet.cellA1('H1').value;
  }

  void results(Map<String, Object?> cases) {
    for (final MapEntry(:key, :value) in cases.entries) {
      expect(
        eval(key),
        value is double ? closeTo(value, 1e-9 * (1 + value.abs())) : value,
        reason: key,
      );
    }
  }

  test('loans and savings', () {
    results({
      'PMT(0.05/12,360,200000)': -1073.643246024277,
      'PMT(0.05/12,360,200000,0,1)': -1069.1882947959632,
      'PMT(0,10,100)': -10,
      'FV(0.05,10,-100)': 1257.7892535548839,
      'FV(0.05,10,-100,-1000,1)': 2949.5733428,
      'PV(0.05,10,-100)': 772.1734929184818,
      'NPV(0.1,{100,200})': 256.198347107438,
      'IRR({-100,30,40,50})': 0.0889633946933,
      'IRR({-1000,500,500,500},0.5)': 0.2337519285,
      'IRR({100,200})': '#NUM!',
    });
  });

  test('rounding', () {
    results({
      'ROUND(1.005,2)': 1.01,
      'ROUND(2.675,2)': 2.68,
      'ROUND(-2.5,0)': -3,
      'ROUND(1234.5678,-2)': 1200,
      'ROUNDUP(1.1*3,1)': 3.3,
      'ROUNDUP(-2.1,0)': -3,
      'ROUNDDOWN(4.35*100,0)': 435,
      'TRUNC(-2.57,1)': -2.5,
      'TRUNC(1234.567,-2)': 1200,
      'CEILING(4.42,0.05)': 4.45,
      'CEILING(0.3,0.1)': 0.3,
      'CEILING(-2.5,-1)': -3,
      'CEILING(-2.5,1)': -2,
      'FLOOR(-2.5,-1)': -2,
      'FLOOR(2.5,-2)': '#NUM!',
      'FLOOR(7,3)': 6,
      'EVEN(-1.5)': -2,
      'ODD(-2.5)': -3,
      'MROUND(1.3,0.2)': 1.4,
      'MROUND(-10,3)': '#NUM!',
      'FACT(171)': '#NUM!',
      'LOG(8,2)': 3,
    });
  });

  test('days and times', () {
    results({
      'WEEKDAY(DATE(2026,1,4))': 1,
      'WEEKDAY(DATE(2026,1,4),2)': 7,
      'WEEKDAY(DATE(2026,1,4),3)': 6,
      'WEEKDAY(DATE(2026,1,4),16)': 2,
      'WEEKDAY(DATE(2026,1,4),9)': '#NUM!',
      'YEAR("2026-03-01")': 2026,
      '"2026-01-05"+1': 46028,
      '"12:00"*24': 12,
      'SECOND(0.55001)': 1,
      'MINUTE(TIME(10,30,0))': 30,
      'VALUE("12%")': 0.12,
      'VALUE("1/2/2026")': 46024,
      r'VALUE("$1,234.5")': 1234.5,
      'VALUE("abc")': '#VALUE!',
    });
  });

  test('texts, blanks and logical values in cells are no numbers', () {
    results({
      'MEDIAN(A1:A7)': 3,
      'PRODUCT(A1:A7)': 31.5,
      'SUMSQ(A1:A7)': 60.25,
      'STDEV(A1:A7)': 2.8431203515386638,
      'VARP(A1:A7)': 5.388888888888889,
      'AVEDEV(A1:A7)': 2.111111111111111,
      'STDEV(1,"2",TRUE)': 0.5773502691896257,
      'STDEV(A3:A4)': '#DIV/0!',
      'ABS("x")': '#VALUE!',
      'ABS(A3)': 0,
      'INT(A4)': '#VALUE!',
      'ISBLANK("")': false,
      'ISBLANK(A3)': true,
      '1="1"': false,
      'TRUE=1': false,
      '"5"+1': 6,
      '2^3^2': 64,
      '-2^2': 4,
    });
  });

  test('parts of texts and characters', () {
    results({
      'LEFT("abc",-1)': '#VALUE!',
      'LEFT("abc",0)': '',
      'RIGHT("abc",9)': 'abc',
      'MID("abc",0,1)': '#VALUE!',
      'MID("abc",2,9)': 'bc',
      'CHAR(128)': '€',
      'CODE("€")': 128,
      'CHAR(0)': '#VALUE!',
      'UNICHAR(1114112)': '#VALUE!',
      'CELL("address",B3)': r'$B$3',
    });
  });

  test('numbers with a format', () {
    String show(num value, String format) => applyNumberFormat(value, format);
    expect(show(12345, '0.00E+00'), '1.23E+04');
    expect(show(0.00001234, '0.00E-00'), '1.23E-05');
    expect(show(9.999, '0.00E+0'), '1.00E+1');
    expect(show(123456, '##0.0E+0'), '123.5E+3');
    expect(show(0, '0.00E+00'), '0.00E+00');
    expect(show(3.75, '# ?/?'), '3 3/4');
    expect(show(-0.5, '# ?/?'), '- 1/2');
    expect(show(3.75, '0 0/8'), '3 6/8');
    expect(show(3, '# ??/??').trimRight(), '3');
    expect(show(2.999, '# ?/?').trimRight(), '3');
    expect(show(1 / 3, '?/?'), '1/3');
    expect(show(123456789, '000-00-0000'), '123-45-6789');
    expect(show(5551234567, '(000) 000-0000'), '(555) 123-4567');
    expect(show(1234567, '0.0,,"M"'), '1.2M');
    expect(show(1234567.891, '#,##0.0,'), '1,234.6');
    expect(show(1234.5, '#,##0.00'), '1,234.50');
    expect(show(1.005, '0.00'), '1.01');
    expect(show(0.5, '.00'), '.50');
    expect(show(12.5, '.00'), '12.50');
    expect(show(1500, '[>=1000]0.0,"k";0'), '1.5k');
    expect(show(500, '[>=1000]0.0,"k";0'), '500');
    expect(show(-3, '[<0]"minus "0;0'), 'minus 3');
    expect(show(12.5, 'General" kg"'), '12.5 kg');
    expect(show(45, r'0\°'), '45°');
    expect(show(-1234.5, r'$#,##0.00;($#,##0.00)'), r'($1,234.50)');
    expect(applyNumberFormat('x', '0;0;0;"<"@">"'), '<x>');
    expect(applyNumberFormat('x', '0.00'), 'x');
  });

  test('one of several values for each number', () {
    results({
      'SUM(CHOOSE({1,2},{1;2},{10;20}))': 33,
      'CHOOSE(3,1,2)': '#VALUE!',
      'VLOOKUP("b",CHOOSE({1,2},{"x";"y"},{"a";"b"}),2,FALSE)': '#N/A',
      'VLOOKUP("y",CHOOSE({1,2},{"x";"y"},{"a";"b"}),2,FALSE)': 'b',
    });
  });
}
