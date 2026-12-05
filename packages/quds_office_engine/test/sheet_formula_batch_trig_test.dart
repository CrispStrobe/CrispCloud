import 'dart:math' as math;

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  Object? calculate(String expression) {
    final book = SmlWorkbook();
    return evaluateFormula(
      expression,
      FormulaContext(
        workbook: book,
        sheet: book.firstSheet,
        origin: SmlCellRef.parse('B1'),
      ),
    );
  }

  test('ACOT returns principal angles and preserves small positive angles', () {
    expect(calculate('ACOT(-1)'), closeTo(3 * math.pi / 4, 1e-14));
    expect(calculate('ACOT(0)'), closeTo(math.pi / 2, 1e-14));
    expect(calculate('ACOT(1E100)'), closeTo(1E-100, 1E-114));
    expect(calculate('ACOT("2")'), closeTo(0.463647609000806, 1e-14));
    expect(calculate('ACOT("text")'), '#VALUE!');
  });

  test('ACOTH rejects the closed unit interval and preserves the far tail', () {
    expect(calculate('ACOTH(2)'), closeTo(0.549306144334055, 1e-14));
    expect(calculate('ACOTH(-2)'), closeTo(-0.549306144334055, 1e-14));
    expect(calculate('ACOTH(1E100)'), closeTo(1E-100, 1E-114));
    expect(calculate('ACOTH(-1)'), '#NUM!');
    expect(calculate('ACOTH(0)'), '#NUM!');
    expect(calculate('ACOTH(1)'), '#NUM!');
  });

  test('COT accepts radians and checks its angle domain and zero', () {
    expect(calculate('COT(PI()/4)'), closeTo(1, 1e-14));
    expect(calculate('COT(1E-15)'), closeTo(1E15, 2));
    expect(calculate('COT(0)'), '#DIV/0!');
    expect(calculate('COT(2^27)'), '#NUM!');
  });

  test('COTH keeps the correct sign and tends to unity at large angles', () {
    expect(calculate('COTH(1)'), closeTo(1.3130352854993312, 1e-14));
    expect(calculate('COTH(-1E-15)'), closeTo(-1E15, 2));
    expect(calculate('COTH(-1000)'), -1);
    expect(calculate('COTH(0)'), '#DIV/0!');
    expect(calculate('COTH(-2^27)'), '#NUM!');
  });

  test('CSC is the signed sine reciprocal with the documented angle bound', () {
    expect(calculate('CSC(-PI()/2)'), closeTo(-1, 1e-14));
    expect(calculate('CSC(2)'), closeTo(1.09975017029462, 1e-14));
    expect(calculate('CSC(0)'), '#DIV/0!');
    expect(calculate('CSC(2^27)'), '#NUM!');
  });

  test('CSCH preserves its sign and small values at large arguments', () {
    expect(calculate('CSCH(-1)'), closeTo(-0.8509181282393216, 1e-14));
    expect(calculate('CSCH(709)'), closeTo(2.433561501246846e-308, 1e-321));
    expect(calculate('CSCH(-710)'), 0);
    expect(calculate('CSCH(0)'), '#DIV/0!');
    expect(calculate('CSCH(2^27)'), '#NUM!');
  });

  test('SEC returns the cosine reciprocal and checks its angle domain', () {
    expect(calculate('SEC(0)'), 1);
    expect(calculate('SEC(-PI()/3)'), closeTo(2, 1e-14));
    expect(calculate('SEC(2^27)'), '#NUM!');
    expect(calculate('SEC(NA())'), '#N/A');
  });

  test('SECH is even and handles zero and large arguments', () {
    expect(calculate('SECH(-1)'), closeTo(0.6480542736638854, 1e-14));
    expect(calculate('SECH(0)'), 1);
    expect(calculate('SECH(709)'), closeTo(2.433561501246846e-308, 1e-321));
    expect(calculate('SECH(709.2)'), 0);
    expect(calculate('SECH(-2^27)'), '#NUM!');
  });

  test('SINH avoids cancellation and detects output overflow', () {
    expect(calculate('SINH(1)'), closeTo(1.1752011936438014, 1e-14));
    expect(calculate('SINH(-1E-15)'), closeTo(-1E-15, 1e-29));
    expect(calculate('SINH(709.7827)'), closeTo(8.988349783319007e307, 1e294));
    expect(calculate('SINH(709.783)'), '#NUM!');
    expect(calculate('SINH(711)'), '#NUM!');
  });

  test('COSH is even and observes the Excel exponential limit', () {
    expect(calculate('COSH(-1)'), closeTo(1.5430806348152437, 1e-14));
    expect(calculate('COSH(0)'), 1);
    expect(calculate('COSH(709.7)'), closeTo(8.274920138401322e307, 1e294));
    expect(calculate('COSH(-709.79)'), '#NUM!');
    expect(calculate('COSH(-711)'), '#NUM!');
  });

  test('TANH preserves small values and saturates at large magnitudes', () {
    expect(calculate('TANH(1)'), closeTo(0.7615941559557649, 1e-14));
    expect(calculate('TANH(1E-15)'), closeTo(1E-15, 1e-29));
    expect(calculate('TANH(1E308)'), 1);
    expect(calculate('TANH(-1000)'), -1);
  });

  test('SQRTPI multiplies by pi and rejects negative input', () {
    expect(calculate('SQRTPI(1)'), closeTo(math.sqrt(math.pi), 1e-14));
    expect(calculate('SQRTPI(FALSE)'), 0);
    expect(calculate('SQRTPI(-1)'), '#NUM!');
    expect(calculate('SQRTPI(1E308)'), '#NUM!');
    expect(calculate('SQRTPI(1,2)'), '#VALUE!');
  });

  test('new unary math functions spill numeric results and typed errors', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    sheet.cellA1('A1').formula = 'D2+1';
    sheet.cellA1('B1').value = 0;
    sheet.cellA1('B2').value = 1;
    sheet.cellA1('B3').value = 711;
    sheet.cellA1('D1').formula = 'SINH(B1:B3)';

    FormulaDepGraph(book).recalculate();

    expect(sheet.cellA1('A1').value, closeTo(2.1752011936438014, 1e-14));
    expect(sheet.cellA1('D1').value, 0);
    expect(sheet.cellA1('D2').spillAnchor?.a1, 'D1');
    expect(sheet.cellA1('D3').value, '#NUM!');
    expect(sheet.cellA1('D3').type, SmlCellType.error);
  });
}
