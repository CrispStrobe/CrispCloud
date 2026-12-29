import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late SmlWorkbook book;
  late SmlWorksheet sheet;
  setUp(() {
    book = SmlWorkbook();
    sheet = book.firstSheet;
  });

  Object? eval(String formula, {FormulaBudget? budget}) => evaluateFormula(
    formula,
    FormulaContext(
      workbook: book,
      sheet: sheet,
      origin: SmlCellRef.parse('Z10'),
      budget: budget,
    ),
  );

  List<List<Object?>> rows(String formula) =>
      (eval(formula) as FormulaSpill).rows;

  test('PERCENTOF uses SUM coercion and sparse ranges', () {
    sheet.cellA1('A1').value = 2;
    sheet.cellA1('A2').value = '9';
    sheet.cellA1('A3').value = true;
    sheet.cellA1('A4').value = 6;
    sheet.cellA1('B1').formula = 'NA()';

    expect(eval('PERCENTOF(A1:A3,A1:A4)'), 0.25);
    expect(eval('PERCENTOF(A1,A:A)'), 0.25);
    expect(eval('PERCENTOF({2,3},{5,15})'), 0.25);
    expect(eval('PERCENTOF("2",TRUE)'), 2);
    expect(eval('PERCENTOF(1,0)'), '#DIV/0!');
    expect(eval('PERCENTOF(B1,10)'), '#NUM!');
    expect(eval('PERCENTOF(1,B1:B2)'), '#NUM!');
    expect(eval('PERCENTOF(1/0,2)'), '#NUM!');
    expect(eval('PERCENTOF(1,{2,#REF!})'), '#NUM!');
    expect(eval('PERCENTOF("text",2)'), '#VALUE!');
    expect(eval('PERCENTOF(1)'), '#VALUE!');
  });

  test('PERCENTOF is discoverable and recalculates after XLSX export', () {
    expect(
      FormulaFunctionGuide.all.any((doc) => doc.name == 'PERCENTOF'),
      true,
    );
    sheet.cellA1('A1').value = 3;
    sheet.cellA1('A2').value = 9;
    sheet.cellA1('B1').formula = 'PERCENTOF(A1,A:A)';
    final bytes = SheetSerializer().writeBytes(book);
    final xml = OpcPackage.openBytes(
      bytes,
    ).getPart('/xl/worksheets/sheet1.xml')!.readText();
    expect(xml, contains('_xlfn.PERCENTOF(A1,A:A)'));
    final restored = SheetDeserializer().readBytes(bytes);
    restored.firstSheet.cellA1('A2').value = 3;
    FormulaDepGraph(restored).recalculate();
    expect(restored.firstSheet.cellA1('B1').value, 0.5);
  });

  test('LAMBDA invokes direct, nested, LET-bound and named definitions', () {
    expect(eval('LAMBDA(value,value+1)(2)'), 3);
    expect(eval('LAMBDA(عدد,عدد+1)(2)'), 3);
    expect(eval('LAMBDA(xx,LAMBDA(yy,xx+yy))(10)(2)'), 12);
    expect(eval('LAMBDA(42)()'), 42);
    expect(eval('LAMBDA(x,x+1)'), '#CALC!');
    expect(eval('LAMBDA(x,x+1)(2,3)'), '#VALUE!');
    expect(eval('LAMBDA(A1,A1)(2)'), '#VALUE!');
    expect(eval('LET(xx,10,fn,LAMBDA(xx,xx+1),fn(2)+xx)'), 13);
    expect(eval('LET(SUM,1,SUM(2)+SUM)'), 3);
    expect(eval('LET(xx,10,fn,LAMBDA(yy,xx+yy),LET(xx,1,fn(2))+xx)'), 22);
    book.formulaNames.add(
      SmlFormulaName(
        name: 'Fibonacci',
        formula:
            '_xlfn.LAMBDA(_xlpm.nn,IF(_xlpm.nn<2,_xlpm.nn,Fibonacci(_xlpm.nn-1)+Fibonacci(_xlpm.nn-2)))',
      ),
    );
    expect(eval('Fibonacci(6)'), 8);
    book.formulaNames.add(
      SmlFormulaName(name: 'LoopForever', formula: 'LAMBDA(LoopForever())'),
    );
    expect(eval('LoopForever()'), '#NUM!');
  });

  test('MAP applies a callable to corresponding elements', () {
    expect(rows('MAP({1,2;3,4},{2,3;4,5},LAMBDA(x,y,x*y))'), [
      [2, 6],
      [12, 20],
    ]);
    expect(rows('MAP({1,#N/A},LAMBDA(x,IFERROR(x,9)))'), [
      [1, 9],
    ]);
    expect(eval('MAP({1,2},LAMBDA(x,y,x+y))'), '#VALUE!');
  });

  test('REDUCE folds each cell in row-major order with optional initial', () {
    expect(eval('REDUCE(0,{1,2;3,4},LAMBDA(acc,x,acc*10+x))'), 1234);
    expect(eval('REDUCE(,{3,2,1},LAMBDA(acc,x,acc-x))'), 0);
    expect(eval('REDUCE(0,{1,2},LAMBDA(x,x))'), '#VALUE!');
  });

  test('SCAN returns successive accumulators with the original shape', () {
    expect(rows('SCAN(0,{1,2;3,4},LAMBDA(acc,x,acc+x))'), [
      [1, 3],
      [6, 10],
    ]);
    expect(rows('SCAN(,{3,2,1},LAMBDA(acc,x,acc-x))'), [
      [3, 1, 0],
    ]);
  });

  test('BYROW passes rows to the lambda as horizontal arrays', () {
    expect(rows('BYROW({1,2;3,4},LAMBDA(line,SUM(line)))'), [
      [3],
      [7],
    ]);
    expect(rows('BYROW({1,2;3,4},LAMBDA(line,COLUMNS(line)))'), [
      [2],
      [2],
    ]);
    expect(eval('BYROW({1,2},LAMBDA(line,unused,0))'), '#VALUE!');
  });

  test('BYCOL passes columns to the lambda as vertical arrays', () {
    expect(rows('BYCOL({1,2;3,4},LAMBDA(line,SUM(line)))'), [
      [4, 6],
    ]);
    expect(rows('BYCOL({1,2;3,4},LAMBDA(line,ROWS(line)))'), [
      [2, 2],
    ]);
  });

  test('MAKEARRAY supplies one-based indices and limits allocation', () {
    expect(rows('MAKEARRAY(2,3,LAMBDA(rr,cc,rr*10+cc))'), [
      [11, 12, 13],
      [21, 22, 23],
    ]);
    expect(eval('MAKEARRAY(0,2,LAMBDA(rr,cc,0))'), '#VALUE!');
    expect(
      eval(
        'MAKEARRAY(100,100,LAMBDA(rr,cc,0))',
        budget: FormulaBudget(maxRangeCells: 5),
      ),
      startsWith('#ERROR!'),
    );
  });

  test(
    'ISOMITTED distinguishes a missing slot from zero or a blank reference',
    () {
      expect(eval('LAMBDA(x,y,IF(ISOMITTED(y),x,x+y))(4,)'), 4);
      expect(eval('LAMBDA(x,ISOMITTED(x))(A1)'), false);
      expect(eval('LAMBDA(x,ISOMITTED(x))(0)'), false);
      expect(eval('LAMBDA(x,y,ISOMITTED(y))(0,TRUE)'), false);
    },
  );

  test('RANDARRAY produces the requested size and respects integer bounds', () {
    expect(rows('RANDARRAY(2,3,7,7,TRUE)'), [
      [7, 7, 7],
      [7, 7, 7],
    ]);
    final values = rows('RANDARRAY(3,2,-2,2,TRUE)');
    expect(values, hasLength(3));
    for (final row in values) {
      expect(row, hasLength(2));
      for (final item in row) {
        expect(item, isA<num>());
        final number = item as num;
        expect(number, inInclusiveRange(-2, 2));
        expect(number, number.round());
      }
    }
    expect(rows('RANDARRAY(,2,3,3)'), [
      [3, 3],
    ]);
    expect(eval('RANDARRAY(1,1,3,2)'), '#VALUE!');
  });

  test(
    'ARRAYTOTEXT writes a concise list or a quoted rectangular constant',
    () {
      expect(eval('ARRAYTOTEXT({1,"A";TRUE,#N/A})'), '1, A, TRUE, #N/A');
      expect(eval('ARRAYTOTEXT({1,"A";TRUE,#N/A},1)'), '{1,"A";TRUE,#N/A}');
      expect(eval('ARRAYTOTEXT(1,1)'), '{1}');
      expect(eval('ARRAYTOTEXT({1,2},2)'), '#VALUE!');
    },
  );

  test('VALUETOTEXT converts each value and escapes strict strings', () {
    expect(eval('VALUETOTEXT("a""b",1)'), '"a""b"');
    expect(eval('VALUETOTEXT(#N/A)'), '#N/A');
    expect(rows('VALUETOTEXT({3,TRUE},1)'), [
      ['3', 'TRUE'],
    ]);
    expect(eval('VALUETOTEXT("x",9)'), '#VALUE!');
  });

  test('TRIMRANGE trims selected borders and handles sparse full columns', () {
    sheet.cellA1('H2').value = 7;
    sheet.cellA1('H3').value = '';
    expect(rows('TRIMRANGE(G1:I4)'), [
      [7],
      [''],
    ]);
    expect(rows('TRIMRANGE(H:H)'), [
      [7],
      [''],
    ]);
    expect(rows('TRIMRANGE(G1:I4,1,1)'), [
      [7, 0],
      ['', 0],
      [0, 0],
    ]);
    expect(rows('TRIMRANGE(G1:I4,2,2)'), [
      [0, 0],
      [0, 7],
      [0, ''],
    ]);
    expect(eval('TRIMRANGE(A1:A5)'), '#REF!');
  });

  test(
    'lambda parameter prefixes and spill dependencies survive XLSX export',
    () {
      sheet.cellA1('A1').formula = 'G2';
      sheet.cellA1('F1').formula = 'MAP({1,2;3,4},LAMBDA(xx,xx+B2))';
      sheet.cellA1('B2').formula = '2+3';
      book.formulaNames.add(
        SmlFormulaName(name: 'AddOne', formula: 'LAMBDA(xx,xx+1)'),
      );
      sheet.cellA1('A2').formula = 'AddOne(9)';
      sheet.cellA1('A3').formula =
          'TEXTJOIN(",",FALSE,MAP({1,2},LAMBDA(xx,LET(xx,2,xx))))';
      final bytes = SheetSerializer().writeBytes(book);
      final package = OpcPackage.openBytes(bytes);
      final xml = package.getPart('/xl/worksheets/sheet1.xml')!.readText();
      expect(
        xml,
        contains('_xlfn.MAP({1,2;3,4},_xlfn.LAMBDA(_xlpm.xx,_xlpm.xx+B2))'),
      );
      expect(
        xml,
        contains('_xlfn.LAMBDA(_xlpm.xx,_xlfn.LET(_xlpm.xx,2,_xlpm.xx))'),
      );
      expect(
        package.getPart('/xl/workbook.xml')!.readText(),
        contains('_xlfn.LAMBDA(_xlpm.xx,_xlpm.xx+1)'),
      );
      final restored = SheetDeserializer().readBytes(bytes);
      FormulaDepGraph(restored).recalculate();
      expect(restored.firstSheet.cellA1('A1').value, 9);
      expect(restored.firstSheet.cellA1('A2').value, 10);
      expect(restored.firstSheet.cellA1('A3').value, '2,2');
      expect(restored.firstSheet.cellA1('G2').spillAnchor?.a1, 'F1');
    },
  );
}
