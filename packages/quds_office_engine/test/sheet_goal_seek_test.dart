import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

(bool, double?) _seek(String formula, double goal, {Object? start = 1}) {
  final book = SmlWorkbook();
  final sheet = book.firstSheet;
  sheet.cellA1('A1').value = start;
  sheet.cellA1('B1').formula = formula;
  FormulaEvaluator.recalculate(book);
  final found = SmlSolver.goalSeek(
    workbook: book,
    sheet: sheet,
    target: SmlCellRef.parse('B1'),
    changing: SmlCellRef.parse('A1'),
    goal: goal,
  );
  return (found, sheet.cellA1('A1').asNumber);
}

void main() {
  test('rising, falling and curved results are found', () {
    for (final (formula, goal, expected) in [
      ('=A1*3', 12.0, 4.0),
      ('=100-A1', 40.0, 60.0),
      ('=A1*A1*A1', 1e9, 1000.0),
      ('=1/A1', 0.25, 4.0),
      ('=A1*1.19', 119e6, 1e8),
      ('=(A1-5)*(A1-5)', 0.0, 5.0),
    ]) {
      final (found, value) = _seek(formula, goal);
      expect(found, isTrue, reason: formula);
      expect(value, closeTo(expected, expected * 1e-3), reason: formula);
    }
    final (found, value) = _seek('=A1+2', 5, start: null);
    expect(found, isTrue);
    expect(value, closeTo(3, 1e-5));
  });

  test('the solution next to the present value is taken', () {
    expect(_seek('=A1*A1', 16, start: 3).$2, closeTo(4, 1e-5));
    expect(_seek('=A1*A1', 2.25, start: 10).$2, closeTo(1.5, 1e-5));
    expect(_seek('=A1*A1', 16, start: -3).$2, closeTo(-4, 1e-5));
  });

  test('without a solution the cell stays as it was', () {
    expect(_seek('=A1*A1+1', 0, start: 7), (false, 7));
    expect(_seek('="text"', 1, start: 7), (false, 7));
  });
}
