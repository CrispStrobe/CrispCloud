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

  void complex(String formula, double real, double imaginary) {
    expect(evaluate(formula), endsWith('j'));
    expect(evaluate('IMREAL($formula)'), closeTo(real, 1e-14));
    expect(evaluate('IMAGINARY($formula)'), closeTo(imaginary, 1e-14));
  }

  test('IMCOS calculates the complex cosine and rejects invalid text', () {
    complex('IMCOS("1+j")', 0.8337300251311491, -0.9888977057628651);
    expect(evaluate('IMCOS(0)'), '1');
    expect(evaluate('IMCOS("bad")'), '#NUM!');
  });

  test('IMSIN calculates the complex sine and propagates errors', () {
    complex('IMSIN("1+j")', 1.2984575814159773, 0.6349639147847361);
    expect(evaluate('IMSIN(0)'), '0');
    expect(evaluate('IMSIN(#REF!)'), '#REF!');
  });

  test('IMTAN calculates the complex tangent and rejects logicals', () {
    complex('IMTAN("1+j")', 0.2717525853195118, 1.0839233273386946);
    expect(evaluate('IMTAN(0)'), '0');
    expect(evaluate('IMTAN(FALSE)'), '#VALUE!');
    expect(evaluate('IMTAN("800i")'), 'i');
  });

  test('IMCOSH calculates the complex hyperbolic cosine', () {
    complex('IMCOSH("1+j")', 0.8337300251311491, 0.9888977057628651);
    expect(evaluate('IMCOSH(0)'), '1');
    expect(evaluate('IMCOSH(800)'), '#NUM!');
  });

  test('IMSINH calculates the complex hyperbolic sine', () {
    complex('IMSINH("1+j")', 0.6349639147847361, 1.2984575814159773);
    expect(evaluate('IMSINH(0)'), '0');
    expect(evaluate('IMSINH(TRUE)'), '#VALUE!');
  });

  test('IMCSC calculates the reciprocal sine and rejects its pole', () {
    complex('IMCSC("1+j")', 0.6215180171704284, -0.3039310016284265);
    expect(evaluate('IMCSC(0)'), '#NUM!');
    expect(evaluate('IMCSC("800i")'), '0');
  });

  test('IMCSCH calculates the reciprocal hyperbolic sine', () {
    complex('IMCSCH("1+j")', 0.3039310016284265, -0.6215180171704284);
    expect(evaluate('IMCSCH(0)'), '#NUM!');
    expect(evaluate('IMCSCH(-800)'), '0');
  });

  test('IMSEC calculates the reciprocal cosine', () {
    complex('IMSEC("1+j")', 0.4983370305551869, 0.5910838417210451);
    expect(evaluate('IMSEC(0)'), '1');
    expect(evaluate('IMSEC("-800i")'), '0');
  });

  test('IMSECH calculates the reciprocal hyperbolic cosine', () {
    complex('IMSECH("1+j")', 0.4983370305551869, -0.5910838417210451);
    expect(evaluate('IMSECH(0)'), '1');
    expect(evaluate('IMSECH(800)'), '0');
  });

  test('IMCOT calculates the complex cotangent and rejects its pole', () {
    complex('IMCOT("1+j")', 0.2176215618544027, -0.8680141428959249);
    expect(evaluate('IMCOT(0)'), '#NUM!');
    expect(evaluate('IMCOT("-800j")'), 'j');
  });

  test('IMEXP preserves phase and reports overflow as a formula error', () {
    complex('IMEXP("1+j")', 1.4686939399158851, 2.2873552871788423);
    expect(evaluate('IMEXP(0)'), '1');
    expect(evaluate('IMEXP(800)'), '#NUM!');
  });

  test('IMLN returns the principal complex logarithm', () {
    complex('IMLN("1+j")', 0.3465735902799726, 0.7853981633974483);
    expect(evaluate('IMAGINARY(IMLN(-1))'), closeTo(math.pi, 1e-14));
    expect(evaluate('IMLN(1)'), '0');
    expect(evaluate('IMLN(0)'), '#NUM!');
  });

  test('complex functions use workbook locale for input and output', () {
    workbook.formulaLocale = 'de_DE';
    expect(evaluate('IMCOS("1+0,5j")'), endsWith('j'));
    expect(evaluate('IMCOS("1+0,5j")'), contains(','));
    expect(
      evaluate('IMAGINARY(IMCOS("1+0,5j"))'),
      closeTo(-0.438486579892595, 1e-14),
    );
  });

  test('complex functions spill over ranges with per-cell errors', () {
    sheet.cellA1('A1').value = 0;
    sheet.cellA1('A2').value = 'bad';
    sheet.cellA1('A3').value = -1;
    sheet.cellA1('D1').formula = 'IMLN(A1:A3)';
    FormulaDepGraph(workbook).recalculate();
    expect(sheet.cellA1('D1').value, '#NUM!');
    expect(sheet.cellA1('D2').value, '#NUM!');
    expect(sheet.cellA1('D3').value, endsWith('i'));
  });
}
