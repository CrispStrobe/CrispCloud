import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  test('IFERROR and IFNA replace only matching errors in an array result', () {
    final workbook = SmlWorkbook();
    final sheet = workbook.firstSheet;
    final context = FormulaContext(
      workbook: workbook,
      sheet: sheet,
      origin: SmlCellRef.parse('D1'),
    );
    expect(
      evaluateFormula(
        'TEXTJOIN("|",FALSE,IFNA(HSTACK({1;2},{3}),"pad"))',
        context,
      ),
      '1|3|2|pad',
    );
    expect(
      evaluateFormula(
        'TEXTJOIN("|",FALSE,IFERROR(VSTACK({1,2},{3}),0))',
        context,
      ),
      '1|2|3|0',
    );
    expect(evaluateFormula('ROWS(HSTACK({1;2},{3}))', context), 2);
    expect(evaluateFormula('COLUMNS(VSTACK({1,2},{3,4}))', context), 2);
    final formula = sheet.cellA1('D1');
    formula.formula = 'IFERROR(HSTACK({1;2},{3}),0)';
    FormulaDepGraph(workbook).recalculate();
    expect(sheet.cellA1('E2').value, 0);
    expect(sheet.cellA1('E2').spillAnchor?.a1, 'D1');
  });

  test('XLSX preserves scalar and array IFNA evaluation inside TEXTJOIN', () {
    const formula =
        'TEXTJOIN("|",FALSE,IFNA(MAP({1,2},{10,20,30},'
        'LAMBDA(xx,yy,xx+yy)),"NA"))';
    final workbook = SmlWorkbook();
    workbook.firstSheet.cellA1('A1').formula = formula;

    final bytes = SheetSerializer().writeBytes(workbook);
    final native = OpcPackage.openBytes(bytes);
    final part = native.getPart('/xl/worksheets/sheet1.xml')!;
    final xml = part.readText();
    expect(xml, contains('cm="1"'));
    expect(xml, contains('<f t="array" ref="A1">'));

    final arrayWorkbook = SheetDeserializer().readBytes(bytes);
    FormulaDepGraph(arrayWorkbook).recalculate();
    expect(arrayWorkbook.firstSheet.cellA1('A1').value, '11|22|NA');

    part.writeText(
      xml
          .replaceFirst(' cm="1"', '')
          .replaceFirst('<f t="array" ref="A1">', '<f>'),
    );
    final scalarWorkbook = SheetDeserializer().read(native);
    FormulaDepGraph(scalarWorkbook).recalculate();
    final scalarBytes = SheetSerializer().writeBytes(scalarWorkbook);
    final reopened = SheetDeserializer().readBytes(scalarBytes);
    final sheet = reopened.firstSheet;
    expect(sheet.cellA1('A1').value, '11');
    FormulaEvaluator.applyInput(
      reopened,
      sheet,
      sheet.cellA1('A1'),
      '=$formula',
    );
    expect(sheet.cellA1('A1').value, '11|22|NA');
  });

  late SmlWorkbook book;
  late SmlWorksheet sheet;
  late FormulaContext context;
  setUp(() {
    book = SmlWorkbook();
    sheet = book.firstSheet;
    context = FormulaContext(
      workbook: book,
      sheet: sheet,
      origin: SmlCellRef.parse('J1'),
    );
  });

  Object? evaluate(String formula) => evaluateFormula(formula, context);
  List<List<Object?>> rows(String formula) =>
      (evaluate(formula) as FormulaSpill).rows;
  void input(String address, String formula) =>
      FormulaEvaluator.applyInput(book, sheet, sheet.cellA1(address), formula);

  test('FILTER selects full rows or columns and preserves include errors', () {
    input('A1', 'Oak');
    input('A2', 'Elm');
    input('A3', 'Oak');
    input('B1', '7');
    input('B2', '5');
    input('B3', '3');
    expect(rows('=FILTER(A1:B3,(A1:A3="oak")*(B1:B3>4))'), [
      ['Oak', 7],
    ]);
    expect(rows('=_xlfn._xlws.FILTER(A1:B3,{FALSE,TRUE})'), [
      [7],
      [5],
      [3],
    ]);
    expect(evaluate('=FILTER(A1:B3,{FALSE;FALSE;FALSE},"nothing")'), 'nothing');
    expect(evaluate('=FILTER(A1:B3,{FALSE;FALSE;FALSE})'), '#CALC!');
    expect(evaluate('=FILTER(A1:B3,{TRUE;TRUE})'), '#VALUE!');
    expect(evaluate('=FILTER(A1:B3,{TRUE;#N/A;FALSE},"fallback")'), '#N/A');
    expect(evaluate('=FILTER(A1:B3,{TRUE;"yes";FALSE})'), '#VALUE!');
    expect(rows('=FILTER({1;2;3},{"2";2;"a"}=2)'), [
      [2],
    ]);
    expect(rows('=FILTER({1;2;3},{"a";"e";"z"}>"f")'), [
      [3],
    ]);
    expect(rows('=FILTER(A1:B3,{TRUE;FALSE;FALSE},NA())'), [
      ['Oak', 7],
    ]);
  });

  test('SORT and UNIQUE preserve orientation, typed values and nesting', () {
    expect(rows('=SORT({"A",3;"B",1;"C",3},2,-1)'), [
      ['A', 3],
      ['C', 3],
      ['B', 1],
    ]);
    expect(rows('=SORT({"X","Z","Y";1,3,2},2,-1,TRUE)'), [
      ['Z', 'Y', 'X'],
      [3, 2, 1],
    ]);
    expect(rows('=UNIQUE({"X","x","X";1,1,2},TRUE,TRUE)'), [
      ['X'],
      [2],
    ]);
    expect(rows('=SORT(UNIQUE({"b",2;"A",1;"a",1}))'), [
      ['A', 1],
      ['b', 2],
    ]);
    expect(rows('=UNIQUE({1;"1";TRUE;1;#N/A})'), [
      [1],
      ['1'],
      [true],
      ['#N/A'],
    ]);
    expect(evaluate('=UNIQUE({1;1},,TRUE)'), '#CALC!');
    expect(evaluate('=SORT({1;2},2)'), '#VALUE!');
    expect(evaluate('=SORT({1;2},,0)'), '#VALUE!');
    expect(evaluate('=SUM(SORT({3;1;2}))'), 6);
  });

  test('TEXTBEFORE and TEXTAFTER handle signed occurrences and fallbacks', () {
    expect(evaluate('=TEXTBEFORE("red:green:blue",":",2)'), 'red:green');
    expect(evaluate('=TEXTAFTER("red:green:blue",":",-2)'), 'green:blue');
    expect(evaluate('=TEXTBEFORE("aXYbxyC","xy",,1)'), 'a');
    expect(evaluate('=TEXTAFTER("aXYbxyC","xy",,0)'), 'C');
    expect(evaluate('=TEXTBEFORE("Socrates"," ",,,1)'), 'Socrates');
    expect(evaluate('=TEXTAFTER("Socrates"," ",,,,17)'), 17);
    expect(evaluate('=TEXTAFTER("Socrates"," ",,,,FALSE)'), isFalse);
    expect(evaluate('=TEXTBEFORE("red","", -1)'), 'red');
    expect(evaluate('=TEXTAFTER("red","")'), 'red');
    expect(evaluate('=TEXTAFTER("red",":",0)'), '#VALUE!');
    expect(evaluate('=TEXTAFTER("red",":")'), '#N/A');
    expect(evaluate('=TEXTBEFORE(#REF!,":")'), '#REF!');
  });

  test(
    'TEXTSPLIT creates rectangular, typed grids with literal delimiters',
    () {
      expect(rows('=TEXTSPLIT("1,2;3",",",";")'), [
        ['1', '2'],
        ['3', '#N/A'],
      ]);
      expect(
        rows(
          '=_xlfn.TEXTSPLIT("AlphaXxBravo;Charlie",{"x",","},";",TRUE,1,FALSE)',
        ),
        [
          ['Alpha', 'Bravo'],
          ['Charlie', false],
        ],
      );
      expect(rows('=TEXTSPLIT("one|two|three",,"|")'), [
        ['one'],
        ['two'],
        ['three'],
      ]);
      expect(rows('=TEXTSPLIT("a,,c",",")'), [
        ['a', '', 'c'],
      ]);
      expect(evaluate('=TEXTSPLIT("abcdef","")'), '#VALUE!');
      expect(
        evaluate('=TEXTJOIN("|",TRUE,TEXTSPLIT("1,2;3",",",";"))'),
        '#N/A',
      );
    },
  );

  test(
    'recalculation publishes spill caches and updates them across edits',
    () {
      sheet.cellA1('J4').formula = '=E3+1';
      sheet.cellA1('J5').formula = '=SUM(E1#)';
      sheet.cellA1('E1').formula = '=FILTER(A1:A3,B1:B3)';
      for (var row = 1; row <= 3; row++) {
        input('A$row', row.toString());
        input('B$row', 'TRUE');
      }
      FormulaEvaluator.recalculate(book);
      expect(sheet.cellA1('E1').value, 1);
      expect(sheet.cellA1('E2').value, 2);
      expect(sheet.cellA1('E3').value, 3);
      expect(sheet.cellA1('J4').value, 4);
      expect(sheet.cellA1('J5').value, 6);
      input('B2', 'FALSE');
      FormulaEvaluator.recalculate(book);
      expect(sheet.cellA1('E2').value, 3);
      expect(sheet.cellA1('E3').value, isNull);
      expect(sheet.cellA1('J4').value, 1);
      expect(sheet.cellA1('J5').value, 4);
      input('E1', '42');
      expect(sheet.cellA1('E2').value, isNull);
    },
  );

  test('matrix spills feed forward references and survive XLSX export', () {
    sheet.cellA1('A1').formula = 'G2';
    sheet.cellA1('B1').formula = 'SUM(F1#)';
    sheet.cellA1('F1').formula = 'MMULT({1,2;3,4},MUNIT(2))';
    sheet.cellA1('J1').formula = 'MUNIT(2)';
    sheet.cellA1('L1').formula = 'FREQUENCY({1;3;5},{2;4})';

    final bytes = SheetSerializer().writeBytes(book);
    final worksheet = OpcPackage.openBytes(
      bytes,
    ).getPart('/xl/worksheets/sheet1.xml')!.readText();
    expect(worksheet, contains('t="array" ref="F1:G2"'));
    expect(worksheet, contains('MMULT({1,2;3,4},_xlfn.MUNIT(2))'));
    expect(worksheet, contains('t="array" ref="J1:K2"'));
    expect(worksheet, contains('t="array" ref="L1:L3"'));

    final restored = SheetDeserializer().readBytes(bytes);
    expect(restored.firstSheet.cellA1('A1').value, 4);
    expect(restored.firstSheet.cellA1('B1').value, 10);
    expect(restored.firstSheet.cellA1('G2').spillAnchor?.a1, 'F1');
    expect(restored.firstSheet.cellA1('L3').value, 1);
  });

  test('blocked spills leave occupied cells untouched and retry on recalc', () {
    input('D2', 'existing');
    input('D1', '=TEXTSPLIT("a;b,c",",",";")');
    expect(sheet.cellA1('D1').value, '#SPILL!');
    expect(sheet.cellA1('D1').type, SmlCellType.error);
    expect(sheet.cellA1('D2').value, 'existing');
    expect(sheet.cellA1('E2').value, isNull);
    input('D2', '');
    FormulaEvaluator.recalculate(book);
    expect(sheet.cellA1('D1').value, 'a');
    expect(sheet.cellA1('E1').value, '#N/A');
    expect(sheet.cellA1('E1').type, SmlCellType.error);
    input('E2', '=42');
    FormulaEvaluator.recalculate(book);
    expect(sheet.cellA1('D1').value, '#SPILL!');
    expect(sheet.cellA1('D2').value, isNull);
    expect(sheet.cellA1('E2').value, 42);
  });

  test(
    'native XLSX saves spill references, metadata and individually typed caches',
    () {
      input('A1', '=TEXTSPLIT("a;b,c",",",";")');
      input('D1', '=FILTER({TRUE;FALSE;TRUE},{TRUE;FALSE;TRUE})');
      input('G1', '=TEXTBEFORE("Missing"," :",,,, "TEXTSPLIT(")');
      input('H1', '=TEXTJOIN("|",TRUE,D1#)');
      input('H2', '=IFNA(NA(),0)');
      input('J1', '=FILTER({1;2},{FALSE;FALSE})');
      input('K4', 'occupied');
      input('J4', '=TEXTSPLIT("left,right",",")');

      final bytes = SheetSerializer().writeBytes(book);
      final package = OpcPackage.openBytes(bytes);
      final worksheet = package
          .getPart('/xl/worksheets/sheet1.xml')!
          .readText();
      expect(worksheet, contains('cm="1"'));
      expect(worksheet, contains('t="array" ref="A1:B2"'));
      expect(worksheet, contains('_xlfn.TEXTSPLIT'));
      expect(worksheet, contains('_xlfn._xlws.FILTER'));
      expect(worksheet, contains('_xlfn.TEXTBEFORE'));
      expect(worksheet, contains('_xlfn.ANCHORARRAY(D1)'));
      expect(worksheet, contains('_xlfn.TEXTJOIN'));
      expect(worksheet, contains('_xlfn.IFNA(NA(),0)'));
      expect(worksheet, contains('t="array" ref="J1"'));
      expect(worksheet, isNot(contains('<v>#CALC!</v>')));
      expect(worksheet, isNot(contains('<v>#SPILL!</v>')));
      expect(worksheet, contains('vm="1"'));
      expect(worksheet, isNot(contains('_xlfn.TEXTSPLIT(&quot;)')));
      expect(
        package.getPart('/xl/metadata.xml')!.readText(),
        contains('XLDAPR'),
      );
      final opened = SheetDeserializer().readBytes(bytes);
      final cells = opened.firstSheet;
      expect(cells.cellA1('D2').value, isTrue);
      expect(cells.cellA1('J1').value, '#CALC!');
      expect(cells.cellA1('J1').type, SmlCellType.error);
      expect(cells.cellA1('J4').value, '#SPILL!');
      expect(cells.cellA1('J4').type, SmlCellType.error);
      expect(cells.cellA1('J4').blockedSpillSize, (columns: 2, rows: 1));
      expect(cells.cellA1('K4').value, 'occupied');
      expect(cells.cellA1('D2').type, SmlCellType.boolean);
      expect(cells.cellA1('B1').type, SmlCellType.error);
      expect(cells.cellA1('B2').spillAnchor?.a1, 'A1');
      FormulaEvaluator.recalculate(opened);
      expect(cells.cellA1('A1').value, 'a');
      expect(cells.cellA1('B2').value, 'c');
      expect(cells.cellA1('G1').value, 'TEXTSPLIT(');
      final repeated = SheetSerializer().write(opened, recalculate: false);
      expect(
        repeated.getPart('/xl/metadata.xml')!.readText(),
        contains('<valueMetadata count="2">'),
      );
    },
  );
}
