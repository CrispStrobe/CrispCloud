import 'dart:math' as math;

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  Object? calculate(String expression, {FormulaBudget? budget}) {
    final book = SmlWorkbook();
    return evaluateFormula(
      '=$expression',
      FormulaContext(
        workbook: book,
        sheet: book.firstSheet,
        origin: SmlCellRef.parse('B1'),
        budget: budget,
      ),
    );
  }

  test('ACOS returns radians and rejects arguments outside its domain', () {
    expect(calculate('ACOS(0)'), closeTo(math.pi / 2, 1e-14));
    expect(calculate('ACOS(-1)'), closeTo(math.pi, 1e-14));
    expect(calculate('ACOS(1.001)'), '#NUM!');
  });

  test(
    'ASIN returns signed radians and rejects arguments outside its domain',
    () {
      expect(calculate('ASIN(-1)'), closeTo(-math.pi / 2, 1e-14));
      expect(calculate('ASIN(0.5)'), closeTo(math.pi / 6, 1e-14));
      expect(calculate('ASIN(-2)'), '#NUM!');
    },
  );

  test('ATAN accepts large values and rejects nonnumeric text', () {
    expect(calculate('ATAN(-1)'), closeTo(-math.pi / 4, 1e-14));
    expect(calculate('ATAN(1E100)'), closeTo(math.pi / 2, 1e-14));
    expect(calculate('ATAN("bad")'), '#VALUE!');
  });

  test('ATAN2 uses Excel x-then-y order and detects the zero vector', () {
    expect(calculate('ATAN2(0,1)'), closeTo(math.pi / 2, 1e-14));
    expect(calculate('ATAN2(-1,-1)'), closeTo(-3 * math.pi / 4, 1e-14));
    expect(calculate('ATAN2 (-1,-0)'), closeTo(math.pi, 1e-14));
    expect(calculate('ATAN2(0,0)'), '#DIV/0!');
  });

  test('DEGREES converts negative radians and detects numeric overflow', () {
    expect(calculate('DEGREES(-PI()/2)'), closeTo(-90, 1e-12));
    expect(calculate('DEGREES(1E308)'), '#NUM!');
  });

  test('RADIANS converts degrees and handles large magnitudes', () {
    expect(calculate('RADIANS(180)'), closeTo(math.pi, 1e-14));
    expect(calculate('RADIANS(1E308)'), closeTo(1.7453292519943295e306, 1e291));
    expect(calculate('RADIANS(1,2)'), '#VALUE!');
  });

  test('CEILING.MATH supports default significance and negative mode', () {
    expect(calculate('CEILING.MATH(2.4)'), 3);
    expect(calculate('CEILING.MATH(-7,3)'), -6);
    expect(calculate('CEILING.MATH(-7,-3,1)'), -9);
    expect(calculate('CEILING.MATH(5,0)'), 0);
    expect(calculate('CEILING.MATH(-7.3,,1)'), -8);
  });

  test('FLOOR.MATH supports default significance and negative mode', () {
    expect(calculate('FLOOR.MATH(-2.4)'), -3);
    expect(calculate('FLOOR.MATH(-7,3)'), -9);
    expect(calculate('FLOOR.MATH(-7,-3,1)'), -6);
    expect(calculate('FLOOR.MATH(5,0)'), 0);
    expect(calculate('FLOOR.MATH(-7.3,,1)'), -7);
  });

  test('CEILING.PRECISE ignores step sign and avoids a spurious next step', () {
    expect(calculate('CEILING.PRECISE(-7,-3)'), -6);
    expect(calculate('CEILING.PRECISE(0.07,0.01)'), closeTo(0.07, 1e-16));
    expect(calculate('CEILING.PRECISE(1E-200,1E200)'), 1e200);
    expect(calculate('CEILING.PRECISE(2,3,1)'), '#VALUE!');
  });

  test('FLOOR.PRECISE ignores step sign and avoids a spurious prior step', () {
    expect(calculate('FLOOR.PRECISE(-7,-3)'), -9);
    expect(calculate('FLOOR.PRECISE(0.3,0.1)'), closeTo(0.3, 1e-15));
    expect(calculate('FLOOR.PRECISE(-1E-200,1E200)'), -1e200);
    expect(calculate('FLOOR.PRECISE(8,0)'), 0);
  });

  test(
    'DECIMAL recognizes radix digits, bounds input, and keeps large values',
    () {
      expect(calculate('DECIMAL("fF",16)'), 255);
      expect(calculate('DECIMAL(111,2)'), 7);
      expect(calculate('DECIMAL("",2)'), 0);
      expect(calculate('DECIMAL("2",2)'), '#NUM!');
      expect(calculate('DECIMAL("1",1)'), '#NUM!');
      expect(calculate('DECIMAL(REPT("1",256),2)'), '#NUM!');
      expect(calculate('DECIMAL(REPT("Z",255),36)'), '#NUM!');
      expect(calculate('DECIMAL(REPT("1",255),2)'), math.pow(2.0, 255));
    },
  );

  test('BASE emits uppercase padded text and enforces Excel bounds', () {
    expect(calculate('BASE(100.9,16.9,4.9)'), '0064');
    expect(calculate('BASE(35,36)'), 'Z');
    expect(calculate('BASE(0,2,4)'), '0000');
    expect(calculate('BASE(1,2,255)'), '${'0' * 254}1');
    expect(calculate('BASE(1,2,256)'), '#NUM!');
    expect(calculate('BASE(9007199254740991,16)'), '1FFFFFFFFFFFFF');
    expect(calculate('BASE(2^53,2)'), '#NUM!');
    expect(calculate('BASE(1/0,2)'), '#DIV/0!');
    final budget = FormulaBudget(maxTextChars: 4);
    expect(calculate('BASE(15,16,4)', budget: budget), '000F');
    expect(budget.textChars, 4);
  });
}
