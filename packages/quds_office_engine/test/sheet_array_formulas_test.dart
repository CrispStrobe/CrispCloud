import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  SmlWorkbook data() {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    for (var row = 0; row < 4; row++) {
      sheet.cell(SmlCellRef(0, row)).value = row + 1;
      sheet.cell(SmlCellRef(1, row)).value = 't' * (row + 1);
    }
    return book;
  }

  Object? eval(String formula) {
    final book = data();
    book.firstSheet.cellA1('H1').formula = formula;
    FormulaEvaluator.recalculate(book);
    return book.firstSheet.cellA1('H1').value;
  }

  test('operators calculate with each cell of a range', () {
    expect(eval('SUM(A1:A4*A1:A4)'), 30);
    expect(eval('SUM((A1:A4>2)*A1:A4)'), 7);
    expect(eval('SUM(--(A1:A4>2))'), 2);
    expect(eval('SUM(-A1:A4)'), -10);
    expect(eval('SUMPRODUCT(A1:A4*2)'), 20);
    expect(eval('SUMPRODUCT((A1:A4>1)*(B1:B4<>"ttt")*A1:A4)'), 6);
    expect(eval('MAX(A1:A4-A2:A5)'), 4);
    expect(eval('COUNT(1/(A1:A4>2))'), 2);
    expect(eval('OR(A1:A4=3)'), isTrue);
    expect(eval('AND(A1:A4=3)'), isFalse);
  });

  test('functions of one value give a result for each', () {
    expect(eval('SUM(LEN(B1:B4))'), 10);
    expect(eval('SUMPRODUCT(LEN(B1:B4)*A1:A4)'), 30);
    expect(eval('MAX(ABS(A1:A4-3))'), 2);
    expect(eval('SUM(ROUND(A1:A4/3,0))'), 3);
    expect(eval('SUM(IF(A1:A4>2,A1:A4,0))'), 7);
    expect(eval('AVERAGE(IF(A1:A4>2,A1:A4))'), 3.5);
    expect(eval('SUM(COUNTIF(A1:A4,A1:A4))'), 4);
    expect(eval('SUMPRODUCT(1/COUNTIF(A1:A4,A1:A4))'), 4);
    expect(eval('SUM(IFERROR(1/(A1:A4-1),0))'), closeTo(11 / 6, 1e-12));
    expect(eval('SUM(LARGE(A1:A4,{1,2}))'), 7);
    expect(eval('SUM(ROW(A1:A4))'), 10);
    expect(eval('SUMPRODUCT(ROW(INDIRECT("1:4")))'), 10);
    expect(eval('SUM(SUMIF(A1:A4,{1,3}))'), 4);
    expect(eval('SUM(VLOOKUP({1,3},A1:A4,1,FALSE))'), 4);
    expect(eval('TEXTJOIN(",",TRUE,UPPER(B1:B2))'), 'T,TT');
    expect(eval('SUM(YEAR(A1:A4))'), 7600);
    expect(eval('SUM(INDEX(A1:A4,{1,3}))'), 4);
    expect(eval('SUM(IFNA(MATCH(A1:A4,{1,2},0),0))'), 3);
    expect(eval('SUM(XLOOKUP({1,3},A1:A4,A1:A4))'), 4);
    expect(eval('SUM(IF(FREQUENCY(A1:A4,A1:A4)>0,1))'), 4);
    expect(
      eval('SUMPRODUCT(SUBTOTAL(9,OFFSET(A1,ROW(A1:A4)-1,0))*(A1:A4>2))'),
      7,
    );
    expect(eval('SUM(1*MID("1234",ROW(INDIRECT("1:"&LEN("1234"))),1))'), 10);
  });

  test('ranges with texts, blanks and different sizes', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    sheet.cellA1('A1').value = 1;
    sheet.cellA1('A3').value = 3;
    sheet.cellA1('A4').value = 'x';
    for (var row = 0; row < 4; row++) {
      sheet.cell(SmlCellRef(1, row)).value = (row + 1) * 10;
    }
    sheet.cellA1('D1').formula = 'SUMPRODUCT(A1:A4,B1:B4)';
    sheet.cellA1('D2').formula = 'SUMPRODUCT(A1:A3,B1:B4)';
    sheet.cellA1('D3').formula = 'SUM(A1:A3*{1,2})';
    sheet.cellA1('D4').formula = '-A2';
    FormulaEvaluator.recalculate(book);
    expect(sheet.cellA1('D1').value, 100);
    expect(sheet.cellA1('D2').value, '#VALUE!');
    expect(sheet.cellA1('D3').value, 12);
    expect(sheet.cellA1('D4').value, 0);
  });

  test('results with several values fill the cells below and beside', () {
    final book = data();
    final sheet = book.firstSheet;
    sheet.cellA1('D1').formula = 'A1:A4*{1,10}';
    FormulaEvaluator.recalculate(book);
    expect(sheet.cellA1('D4').value, 4);
    expect(sheet.cellA1('E4').value, 40);
    sheet.cellA1('D1').formula = 'LEN(B1:B2)';
    FormulaEvaluator.recalculate(book);
    expect(sheet.cellA1('D2').value, 2);
    expect(sheet.cellA1('E4').value, isNull);
    sheet.cellA1('D1').formula = 'B1:B3';
    FormulaEvaluator.recalculate(book);
    expect(sheet.cellA1('D3').value, 'ttt');
  });

  String sheetXml(List<int> bytes) => OpcPackage.openBytes(
    Uint8List.fromList(bytes),
  ).getPart('/xl/worksheets/sheet1.xml')!.readText();

  test('Excel is told which formulas need arrays', () {
    final book = data();
    final sheet = book.firstSheet;
    sheet.cellA1('H1').formula = 'SUM(A1:A4*2)';
    sheet.cellA1('H2').formula = 'SUM(A1:A4)*2';
    sheet.cellA1('H3').formula = 'SUMPRODUCT(A1:A4*2)';
    FormulaEvaluator.recalculate(book);
    final bytes = SheetSerializer().writeBytes(book);
    final xml = sheetXml(bytes);
    expect(xml, contains('t="array" ref="H1">SUM(A1:A4*2)</f>'));
    expect(xml, contains('<f>SUM(A1:A4)*2</f>'));
    expect(xml, contains('<f>SUMPRODUCT(A1:A4*2)</f>'));
    final restored = SheetDeserializer().readBytes(bytes);
    restored.firstSheet.cellA1('A1').value = 11;
    FormulaEvaluator.recalculate(restored);
    expect(restored.firstSheet.cellA1('H1').value, 40);
    expect(restored.firstSheet.cellA1('H3').value, 40);
  });

  test('formulas of older files take the cell beside them', () {
    final book = data();
    final sheet = book.firstSheet;
    sheet.cellA1('D2').formula = 'A1:A4*10';
    final package = OpcPackage.openBytes(SheetSerializer().writeBytes(book));
    final part = package.getPart('/xl/worksheets/sheet1.xml')!;
    part.writeText(
      part
          .readText()
          .replaceAll(RegExp('<f [^>]*>'), '<f>')
          .replaceAll(' cm="1"', '')
          .replaceAll(RegExp('<c r="D[345]">.*?</c>'), ''),
    );
    final old = SheetDeserializer().read(package);
    final cells = old.firstSheet;
    expect(cells.cellA1('D2').formula, 'A1:A4*10');
    FormulaEvaluator.recalculate(old);
    expect(cells.cellA1('D2').value, 20);
    expect(cells.cellA1('D3').value, isNull);

    // This stays so when the formula moves, but not for one typed here.
    SmlStructureEdit(old, cells, rows: true, at: 0).apply();
    FormulaEvaluator.recalculate(old);
    expect(cells.cellA1('D3').formula, 'A2:A5*10');
    expect(cells.cellA1('D3').value, 20);
    FormulaEvaluator.applyInput(old, cells, cells.cellA1('E1'), '=A2:A5*10');
    expect(cells.cellA1('E4').value, 40);
  });

  test('array formulas that fill a range are kept', () {
    final book = data();
    final sheet = book.firstSheet;
    sheet.cellA1('D1').formula = 'A1:A4*10';
    FormulaEvaluator.recalculate(book);
    final package = OpcPackage.openBytes(SheetSerializer().writeBytes(book));
    final part = package.getPart('/xl/worksheets/sheet1.xml')!;
    part.writeText(part.readText().replaceAll(' cm="1"', ''));
    final old = SheetDeserializer().read(package);
    old.firstSheet.cellA1('A4').value = 9;
    FormulaEvaluator.recalculate(old);
    expect(old.firstSheet.cellA1('D1').value, 10);
    expect(old.firstSheet.cellA1('D4').value, 90);
    expect(
      sheetXml(SheetSerializer().writeBytes(old)),
      contains('ref="D1:D4">A1:A4*10</f>'),
    );
  });
}
