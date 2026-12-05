import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late SmlWorkbook workbook;
  late SmlWorksheet sheet;
  late FormulaContext context;

  setUp(() {
    workbook = SmlWorkbook();
    sheet = workbook.firstSheet;
    context = FormulaContext(
      workbook: workbook,
      sheet: sheet,
      origin: SmlCellRef.parse('J1'),
    );
  });

  Object? eval(String formula) => evaluateFormula(formula, context);
  List<List<Object?>> rows(String formula) =>
      (eval(formula) as FormulaSpill).rows;
  void input(String address, String value) => FormulaEvaluator.applyInput(
    workbook,
    sheet,
    sheet.cellA1(address),
    value,
  );

  test(
    'VSTACK concatenates rows and pads to the widest argument with errors',
    () {
      expect(rows('=VSTACK({1,2;3,4},{5},6)'), [
        [1, 2],
        [3, 4],
        [5, '#N/A'],
        [6, '#N/A'],
      ]);
      expect(eval('=VSTACK()'), '#VALUE!');
      expect(rows('=TOCOL(VSTACK({1,2},{"#N/A"}),2)'), [
        [1],
        [2],
        ['#N/A'],
      ]);
    },
  );

  test('HSTACK concatenates columns and pads to the tallest argument', () {
    input('A1', '7');
    expect(rows('=_xlfn.HSTACK(A1:A2,{TRUE},"note")'), [
      [7, true, 'note'],
      [0, '#N/A', '#N/A'],
    ]);
    expect(rows('=HSTACK(NA(),{2;3})'), [
      ['#N/A', 2],
      ['#N/A', 3],
    ]);
    expect(eval('=HSTACK()'), '#VALUE!');
  });

  test('TAKE selects edges and clamps counts to the available size', () {
    expect(rows('=TAKE({1,2,3;4,5,6},-1,2)'), [
      [4, 5],
    ]);
    expect(rows('=TAKE({1,2,3;4,5,6},,-1)'), [
      [3],
      [6],
    ]);
    expect(rows('=TAKE({1,2;3,4},50)'), [
      [1, 2],
      [3, 4],
    ]);
    expect(eval('=TAKE({1,2;3,4},1,0)'), '#CALC!');
    expect(eval('=TAKE({1,2;3,4},"x")'), '#VALUE!');
  });

  test(
    'DROP trims either edge, treats zero as a no-op and detects empty results',
    () {
      expect(rows('=DROP({1,2,3;4,5,6;7,8,9},-1,1)'), [
        [2, 3],
        [5, 6],
      ]);
      expect(rows('=DROP({1,2;3,4},0,0)'), [
        [1, 2],
        [3, 4],
      ]);
      expect(rows('=DROP({1,2;3,4},,-1)'), [
        [1],
        [3],
      ]);
      expect(eval('=DROP({1,2;3,4},-4)'), '#CALC!');
    },
  );

  test('CHOOSEROWS selects repeated signed row indices in argument order', () {
    expect(rows('=CHOOSEROWS({1,2;3,4;5,6},{-1;1},1)'), [
      [5, 6],
      [1, 2],
      [1, 2],
    ]);
    expect(eval('=CHOOSEROWS({1;2},0)'), '#VALUE!');
    expect(eval('=CHOOSEROWS({1;2},-3)'), '#VALUE!');
  });

  test(
    'CHOOSECOLS selects repeated signed column indices in argument order',
    () {
      expect(rows('=CHOOSECOLS({1,2,3;4,5,6},{-1,1},-1)'), [
        [3, 1, 3],
        [6, 4, 6],
      ]);
      expect(eval('=CHOOSECOLS({1;2},2)'), '#VALUE!');
      expect(eval('=CHOOSECOLS({1;2},NA())'), '#N/A');
    },
  );

  test(
    'TOCOL ignores blanks and errors independently and supports column scan',
    () {
      input('A1', '7');
      input('B1', '=NA()');
      input('B2', '=""');
      expect(rows('=TOCOL(A1:B2,3,TRUE)'), [
        [7],
        [''],
      ]);
      expect(rows('=TOCOL(A1:B2,1)'), [
        [7],
        ['#N/A'],
        [''],
      ]);
      expect(rows('=TOCOL(A1:B2,2)'), [
        [7],
        [0],
        [''],
      ]);
      expect(eval('=TOCOL(C1:C2,1)'), '#CALC!');
      expect(eval('=TOCOL(A1:B2,4)'), '#VALUE!');
    },
  );

  test('TOROW selects row or column traversal and keeps cell types', () {
    expect(rows('=TOROW({1,2;3,4},,TRUE)'), [
      [1, 3, 2, 4],
    ]);
    expect(rows('=TOROW({TRUE,#N/A;"2",4},2)'), [
      [true, '2', 4],
    ]);
    expect(eval('=TOROW({1,2},0,"bad")'), '#VALUE!');
  });

  test(
    'WRAPROWS fills each row with a fixed-width slice and optional padding',
    () {
      expect(rows('=WRAPROWS({1;2;3;4;5},2)'), [
        [1, 2],
        [3, 4],
        [5, '#N/A'],
      ]);
      expect(rows('=WRAPROWS({1,2,3},2,"pad")'), [
        [1, 2],
        [3, 'pad'],
      ]);
      expect(rows('=WRAPROWS({1;2},5)'), [
        [1, 2],
      ]);
      expect(eval('=WRAPROWS({1,2;3,4},2)'), '#VALUE!');
      expect(eval('=WRAPROWS({1,2},0)'), '#NUM!');
    },
  );

  test(
    'WRAPCOLS fills each column with a fixed-height slice and optional padding',
    () {
      expect(rows('=WRAPCOLS({1,2,3,4,5},2,FALSE)'), [
        [1, 3, 5],
        [2, 4, false],
      ]);
      expect(rows('=WRAPCOLS({1;2;3},2)'), [
        [1, 3],
        [2, '#N/A'],
      ]);
      expect(rows('=WRAPCOLS({1,2},5)'), [
        [1],
        [2],
      ]);
      expect(eval('=WRAPCOLS({1,2;3,4},2)'), '#VALUE!');
      expect(eval('=WRAPCOLS({1,2},-2)'), '#NUM!');
    },
  );

  test(
    'EXPAND pads both axes, defaults either axis and rejects invalid dimensions',
    () {
      expect(rows('=EXPAND({1,2;3,4},3,3,0)'), [
        [1, 2, 0],
        [3, 4, 0],
        [0, 0, 0],
      ]);
      expect(rows('=EXPAND({1;2},,2)'), [
        [1, '#N/A'],
        [2, '#N/A'],
      ]);
      expect(rows('=EXPAND({1,2},2,,TRUE)'), [
        [1, 2],
        [true, true],
      ]);
      expect(eval('=EXPAND({1,2;3,4},1,3)'), '#VALUE!');
      expect(eval('=EXPAND({1},1048577)'), '#NUM!');
    },
  );

  test('SORTBY sorts rows and columns by multiple keys and preserves ties', () {
    expect(rows('=SORTBY({"a";"b";"c";"d"},{1;1;2;1},,{2;3;9;3},-1)'), [
      ['b'],
      ['d'],
      ['a'],
      ['c'],
    ]);
    expect(rows('=SORTBY({1,2,3;4,5,6},{"c","b","a"})'), [
      [3, 2, 1],
      [6, 5, 4],
    ]);
    expect(eval('=SORTBY({1;2},{1;2},0)'), '#VALUE!');
    expect(eval('=SORTBY({1;2},{1;2},1.5)'), '#VALUE!');
    expect(eval('=SORTBY({1;2},{1,2},1)'), '#VALUE!');
    expect(eval('=SORTBY({1,2;3,4},{1;2},1,{1,2})'), '#VALUE!');
  });
  test(
    'array functions place typed spill cells and refresh dependent formulas',
    () {
      input('A1', '3');
      input('A2', '8');
      input('E1', '=HSTACK(A1:A2,{4})');
      input('J1', '=SUM(TAKE(E1#,1))');
      expect(sheet.cellA1('E2').value, 8);
      expect(sheet.cellA1('F2').value, '#N/A');
      expect(sheet.cellA1('F2').type, SmlCellType.error);
      expect(sheet.cellA1('J1').value, 7);
      input('A1', '7');
      FormulaEvaluator.recalculate(workbook);
      expect(sheet.cellA1('J1').value, 11);
    },
  );

  test(
    'EXPAND charges the shared range budget before allocating the spill',
    () {
      final result = eval('=EXPAND(1,1048576,16384)');
      expect(result, contains('Formula range exceeds its limit'));
    },
  );
}
