import 'dart:math' as math;

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late SmlWorkbook workbook;
  late SmlWorksheet sheet;

  setUp(() {
    workbook = SmlWorkbook();
    sheet = workbook.firstSheet;
  });

  Object? evaluate(String formula) => evaluateFormula(
    formula,
    FormulaContext(
      workbook: workbook,
      sheet: sheet,
      origin: SmlCellRef.parse('D1'),
    ),
  );

  void cases(Map<String, Object> cases) {
    for (final MapEntry(key: formula, value: expected) in cases.entries) {
      expect(evaluate(formula), expected, reason: formula);
    }
  }

  test('COMPLEX formats real and imaginary coefficients as Excel text', () {
    cases({
      'COMPLEX(3,4,"j")': '3+4j',
      'COMPLEX(3,4,)': '3+4i',
      'COMPLEX(3,4,"")': '3+4i',
      'COMPLEX(3,4,"I")': '#VALUE!',
      'COMPLEX(TRUE,0)': '#VALUE!',
      'COMPLEX(1E-8,1E-8)': '0.00000001+0.00000001i',
      'COMPLEX(1000000000000000,1)': '1000000000000000+i',
      'COMPLEX("bad",4)': '#VALUE!',
      'COMPLEX(0,-1)': '-i',
      'COMPLEX(5,0)': '5',
      'COMPLEX(0,0)': '0',
      'COMPLEX(1.2345678901234567,2.567891234567891)':
          '1.23456789012346+2.56789123456789i',
    });
  });

  test('IMREAL extracts the real term and preserves typed errors', () {
    cases({
      'IMREAL("3+4i")': 3,
      'IMREAL("3e+2-4e-2j")': 300,
      'IMREAL("3+4I")': '#NUM!',
      'IMREAL("  +3 + 4i  ")': 3,
      'IMREAL("")': '#NUM!',
      'IMREAL("3+-4i")': '#NUM!',
      'IMREAL("0x10")': '#NUM!',
      'IMREAL(#REF!)': '#REF!',
      'IMREAL(A1)': 0,
    });
  });

  test('IMAGINARY accepts omitted unit coefficients and signed exponents', () {
    cases({
      'IMAGINARY("3+4i")': 4,
      'IMAGINARY("3-j")': -1,
      'IMAGINARY("i")': 1,
      'IMAGINARY("3e-2+4e+2j")': 400,
      'IMAGINARY(-5)': 0,
      'IMAGINARY("abc")': '#NUM!',
    });
  });

  test('IMABS computes a scaled magnitude without square overflow', () {
    cases({
      'IMABS("3+4i")': 5,
      'IMABS("-4j")': 4,
      'IMABS("0")': 0,
      'IMABS("abc")': '#NUM!',
    });
    expect(evaluate('IMABS("3E200+4E200i")'), closeTo(5e200, 1e185));
    expect(evaluate('IMABS("3E-200+4E-200i")'), closeTo(5e-200, 1e-215));
  });

  test('IMARGUMENT returns radians in the correct quadrant', () {
    expect(evaluate('IMARGUMENT("1+i")'), closeTo(math.pi / 4, 1e-15));
    expect(evaluate('IMARGUMENT("-1+i")'), closeTo(3 * math.pi / 4, 1e-15));
    expect(evaluate('IMARGUMENT("-i")'), closeTo(-math.pi / 2, 1e-15));
    cases({'IMARGUMENT(0)': '#DIV/0!', 'IMARGUMENT("abc")': '#NUM!'});
  });

  test('IMCONJUGATE negates the imaginary coefficient and retains j', () {
    cases({
      'IMCONJUGATE("3+4j")': '3-4j',
      'IMCONJUGATE("-j")': 'j',
      'IMCONJUGATE(5)': '5',
      'IMCONJUGATE("bad")': '#NUM!',
    });
  });

  test('IMSUM aggregates ranges, arrays, numbers, and compatible suffixes', () {
    sheet.cellA1('A1').value = '2+j';
    sheet.cellA1('A3').value = '-j';
    sheet.cellA1('A1048576').value = 1;
    cases({
      'IMSUM("1+2i","3+4i")': '4+6i',
      'IMSUM({"1+i","2-i"})': '3',
      'IMSUM(A1:A3,"2j")': '2+2j',
      'IMSUM(A:A)': '3',
      'IMSUM("i","j")': '#VALUE!',
      'IMSUM(TRUE,"i")': '#VALUE!',
    });
  });

  test('IMSUB subtracts complex terms without losing a j suffix', () {
    cases({
      'IMSUB("13+4i","5+3i")': '8+i',
      'IMSUB(2,"j")': '2-j',
      'IMSUB("i","j")': '#NUM!',
      'IMSUB(A1,A2)': '0',
      'IMSUB("abc",1)': '#NUM!',
    });
  });

  test('IMPRODUCT multiplies scalar and array operands in sequence', () {
    cases({
      'IMPRODUCT("1+i","1-i")': '2',
      'IMPRODUCT({"1+i","2-i"})': '3+i',
      'IMPRODUCT(2,"j")': '2j',
      'IMPRODUCT(0,"j")': '0',
      'IMPRODUCT("i","j")': '#VALUE!',
      'IMPRODUCT("j")': 'j',
      'IMPRODUCT(#N/A,"i")': '#N/A',
    });
  });

  test('IMDIV scales the divisor and rejects division by zero', () {
    cases({
      'IMDIV("-238+240i","10+24i")': '5+12i',
      'IMDIV("3+j",2)': '1.5+0.5j',
      'IMDIV(2,"j")': '-2j',
      'IMDIV("i","j")': '#NUM!',
      'IMDIV("1e-250+1e-250i","1e-250+1e-250i")': '1',
      'IMDIV("1e250+1e250i","1e250+1e250i")': '1',
      'IMDIV(1,0)': '#NUM!',
    });
  });

  test('IMSQRT uses the principal root with the original suffix', () {
    cases({
      'IMSQRT("3+4i")': '2+i',
      'IMSQRT("3-4j")': '2-j',
      'IMSQRT(0)': '0',
      'IMSQRT("abc")': '#NUM!',
    });
    expect(evaluate('IMAGINARY(IMSQRT(-4))'), closeTo(2, 1e-14));
  });

  test('IMPOWER accepts fractional and negative exponents', () {
    cases({
      'IMPOWER(2,3)': '8',
      'IMPOWER("3+4i",2)': '-7+24i',
      'IMPOWER("3+4j",0)': '1',
      'IMPOWER(0,0)': '#NUM!',
      'IMPOWER(0,-1)': '#NUM!',
      'IMPOWER("i","bad")': '#VALUE!',
    });
    expect(evaluate('IMREAL(IMPOWER("1+i",-1))'), closeTo(0.5, 1e-14));
    expect(evaluate('IMAGINARY(IMPOWER(-4,0.5))'), closeTo(2, 1e-14));
  });

  test('complex text input and output honor the workbook locale', () {
    workbook.formulaLocale = 'de_DE';
    cases({
      'COMPLEX(1.25,2.5,"j")': '1,25+2,5j',
      'IMREAL("1.234,5 + 2,5j")': 1234.5,
      'IMCONJUGATE("1,25+2,5j")': '1,25-2,5j',
      'IMCONJUGATE("3.0000000000000008-4i")': '30000000000000000+4i',
    });
  });

  test(
    'complex scalar functions broadcast ranges through workbook recalculation',
    () {
      sheet.cellA1('A1').value = '3+4i';
      sheet.cellA1('A2').value = '5+12j';
      sheet.cellA1('B1').formula = 'IMABS(A1:A2)';
      sheet.cellA1('C1').formula = 'SUM(B1#)';
      FormulaDepGraph(workbook).recalculate();
      expect(sheet.cellA1('B1').value, 5);
      expect(sheet.cellA1('B2').value, 13);
      expect(sheet.cellA1('C1').value, 18);
    },
  );
}
