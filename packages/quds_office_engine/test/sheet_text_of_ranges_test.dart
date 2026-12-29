import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  Object? eval(String formula) {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    sheet.cellA1('A1').value = 1;
    sheet.cellA1('A2').value = 'two';
    sheet.cellA1('A3').value = true;
    sheet.cellA1('A4').value = 5;
    sheet.cellA1('D1').formula = formula;
    FormulaEvaluator.recalculate(book);
    return sheet.cellA1('D1').value;
  }

  test('CONCAT joins the cells of ranges', () {
    expect(eval('CONCAT(A1:A2)'), '1two');
    expect(eval('CONCAT("x",A1:B2,"y")'), 'x1twoy');
    expect(eval('CONCAT(A1:A2&"-")'), '1-two-');
    expect(eval('TEXTJOIN("/",TRUE,A1:A2&"-")'), '1-/two-');
    expect(eval('CONCAT(A1,1/0)'), '#DIV/0!');
  });

  test('CONCATENATE gives one text for each cell of a range', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    sheet.cellA1('A1').value = 1;
    sheet.cellA1('A2').value = 'two';
    sheet.cellA1('D1').formula = 'CONCATENATE(A1:A2,"!")';
    FormulaEvaluator.recalculate(book);
    expect(sheet.cellA1('D1').value, '1!');
    expect(sheet.cellA1('D2').value, 'two!');
  });

  test('ISERR does not count a missing value', () {
    expect(eval('ISERR(NA())'), isFalse);
    expect(eval('ISERR(1/0)'), isTrue);
    expect(eval('ISERROR(NA())'), isTrue);
  });

  test('AVERAGEA, MAXA and MINA count text and logical values in cells', () {
    expect(eval('AVERAGEA(A1:A4)'), 1.75);
    expect(eval('MINA(A1:A4)'), 0);
    expect(eval('MAXA(A2:A3)'), 1);
    expect(eval('AVERAGEA(1,TRUE)'), 1);
    expect(eval('MAXA(B1:B9)'), 0);
    expect(eval('AVERAGEA(B1:B9)'), '#DIV/0!');
  });
}
