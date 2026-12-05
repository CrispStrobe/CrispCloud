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

  test('MMULT computes a rectangular matrix product and keeps range shape', () {
    input('A1', '1');
    input('B1', '2');
    input('A2', '3');
    input('B2', '4');
    expect(rows('=MMULT(A1:B2,{1,2,3;4,5,6})'), [
      [9, 12, 15],
      [19, 26, 33],
    ]);
    expect(eval('=MMULT({1,2},{1,2})'), '#VALUE!');
    expect(eval('=MMULT(A1:C1,{1;2;3})'), '#VALUE!');
    expect(eval('=MMULT(NA(),1)'), '#N/A');
  });

  test('MUNIT spills an identity matrix and validates its dimension', () {
    expect(rows('=_xlfn.MUNIT(3.9)'), [
      [1, 0, 0],
      [0, 1, 0],
      [0, 0, 1],
    ]);
    expect(rows('=MUNIT(1)'), [
      [1],
    ]);
    expect(eval('=MUNIT(0)'), '#VALUE!');
    expect(eval('=MUNIT("bad")'), '#VALUE!');
    expect(eval('=MUNIT(16384)'), startsWith('#ERROR! FormulaBudgetException'));
  });

  test('MDETERM uses row swaps, handles singularity and rejects text', () {
    expect(eval('=MDETERM({0,1;2,3})'), -2);
    expect(
      eval('=MDETERM({1,3,8,5;1,3,6,1;1,1,1,0;7,3,10,2})'),
      closeTo(88, 1e-12),
    );
    expect(eval('=MDETERM({1,2;2,4})'), 0);
    expect(eval('=MDETERM({1,2})'), '#VALUE!');
    expect(eval('=MDETERM({"2",1;2,3})'), '#VALUE!');
  });

  test('MINVERSE calculates the inverse and detects a singular matrix', () {
    final inverse = rows('=MINVERSE({4,7;2,6})');
    expect(inverse[0], [closeTo(0.6, 1e-12), closeTo(-0.7, 1e-12)]);
    expect(inverse[1], [closeTo(-0.2, 1e-12), closeTo(0.4, 1e-12)]);
    expect(rows('=MMULT({0,1;2,3},MINVERSE({0,1;2,3}))'), [
      [1, 0],
      [0, 1],
    ]);
    expect(eval('=MINVERSE({1,2;2,4})'), '#NUM!');
    expect(eval('=MINVERSE({1,2,3;4,5,6})'), '#VALUE!');
    expect(eval('=MINVERSE(A1)'), '#VALUE!');
  });

  test('FREQUENCY handles unordered bins, duplicate bounds and overflow', () {
    expect(rows('=FREQUENCY({1,2,3,4,5,6},{4,"text",2,4,5})'), [
      [2],
      [2],
      [0],
      [1],
      [1],
    ]);
    input('A1', '1');
    input('A3', '2');
    input('A4', 'text');
    expect(rows('=FREQUENCY(A:A,B1:B2)'), [
      [2],
    ]);
    expect(rows('=FREQUENCY(B1:B2,{1,2})'), [
      [0],
      [0],
      [0],
    ]);
    expect(rows('=FREQUENCY({1,TRUE,"text",2},{TRUE,"text"})'), [
      [0],
      [2],
    ]);
    expect(eval('=FREQUENCY({1,2,#N/A},{1,2})'), '#N/A');
  });

  test('MODE.MULT returns all tied modes in first-appearance order', () {
    expect(rows('=_xlfn.MODE.MULT({5,8,2;8,2,5})'), [
      [5],
      [8],
      [2],
    ]);
    expect(rows('=MODE.MULT({2,3,3,4,3})'), [
      [3],
    ]);
    input('A1', '4');
    input('A3', '4');
    input('A4', 'text');
    expect(rows('=MODE.MULT(A:A)'), [
      [4],
    ]);
    expect(eval('=MODE.MULT({1,2,3})'), '#N/A');
    expect(eval('=MODE.MULT("3",3)'), '#N/A');
    expect(eval('=MODE.MULT(TRUE,1)'), '#N/A');
    expect(eval('=MODE.MULT({1,1,#REF!})'), '#REF!');
  });

  test('SUMXMY2 skips nonnumeric pairs and keeps positional alignment', () {
    expect(eval('=SUMXMY2({2,3,9,1,8,7,5},{6,5,11,7,5,4,4})'), 79);
    input('A1', '1');
    input('A3', '3');
    input('A4', '0');
    input('B1', '5');
    input('B2', '2');
    input('B3', 'text');
    input('B4', '3');
    expect(eval('=SUMXMY2(A1:A4,B1:B4)'), 25);
    expect(eval('=SUMXMY2({1,2},{3})'), '#N/A');
    expect(eval('=SUMXMY2({1,2,3},{1;2;3})'), 0);
    expect(eval('=SUMXMY2("2",1)'), '#DIV/0!');
    expect(eval('=SUMXMY2({1,#REF!},{1,2})'), '#REF!');
  });

  test('COMBIN truncates and counts selections without replacement', () {
    expect(eval('=COMBIN(8.9,2.1)'), 28);
    expect(eval('=COMBIN(8,6)'), 28);
    expect(eval('=COMBIN(2,3)'), '#NUM!');
    expect(eval('=COMBIN("bad",2)'), '#VALUE!');
    expect(eval('=COMBIN(1E100,1E90)'), '#NUM!');
  });

  test('COMBINA counts combinations with repeated items', () {
    expect(eval('=_xlfn.COMBINA(4,3)'), 20);
    expect(eval('=COMBINA(10,3)'), 220);
    expect(eval('=COMBINA(2,3)'), 4);
    expect(eval('=COMBINA(0,0)'), 1);
    expect(eval('=COMBINA(-1,2)'), '#NUM!');
    expect(eval('=COMBINA("bad",1)'), '#VALUE!');
  });

  test('PERMUT counts ordered selections without replacement', () {
    expect(eval('=PERMUT(100,3)'), 970200);
    expect(eval('=PERMUT(3.9,2.9)'), 6);
    expect(eval('=PERMUT(2,0)'), 1);
    expect(eval('=PERMUT(0,0)'), 1);
    expect(eval('=PERMUT(3,4)'), '#NUM!');
    expect(eval('=PERMUT(1000,1000)'), '#NUM!');
  });

  test('PERMUTATIONA counts ordered selections with replacement', () {
    expect(eval('=_xlfn.PERMUTATIONA(3,2)'), 9);
    expect(eval('=PERMUTATIONA(2,3)'), 8);
    expect(eval('=PERMUTATIONA(0,2)'), 0);
    expect(eval('=PERMUTATIONA(0,0)'), 1);
    expect(eval('=PERMUTATIONA(2,2000)'), '#NUM!');
  });

  test('MULTINOMIAL handles range counts and enforces the factorial limit', () {
    expect(eval('=MULTINOMIAL(2,3,4)'), 1260);
    input('A1', '2');
    input('A2', '3');
    input('A3', '4');
    expect(eval('=MULTINOMIAL(A1:A3)'), 1260);
    expect(eval('=MULTINOMIAL(100,100)'), '#NUM!');
    expect(eval('=MULTINOMIAL(-0.2,4)'), '#NUM!');
    expect(eval('=MULTINOMIAL({2,TRUE,4})'), '#VALUE!');
    expect(eval('=MULTINOMIAL({2,"3",4})'), 1260);
    expect(eval('=MULTINOMIAL("bad",1)'), '#VALUE!');
  });

  test('Matrix spills recalculate dependent cells and charge output work', () {
    input('A1', '=MUNIT(2)');
    input('D1', '=MDETERM(A1#)');
    FormulaDepGraph(workbook).recalculate();
    expect(sheet.cellA1('B2').value, 1);
    expect(sheet.cellA1('D1').value, 1);
    final bounded = FormulaContext(
      workbook: workbook,
      sheet: sheet,
      origin: SmlCellRef.parse('J1'),
      budget: FormulaBudget(maxRangeCells: 5),
    );
    expect(
      evaluateFormula('=MUNIT(3)', bounded),
      startsWith('#ERROR! FormulaBudgetException'),
    );
  });
}
