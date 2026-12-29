import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

String _sheetXml(SmlWorkbook book) => OpcPackage.openBytes(
  SheetSerializer().writeBytes(book),
).getPart('/xl/worksheets/sheet1.xml')!.readText();

void main() {
  test('a number is one value, whether typed or calculated', () {
    final book = SmlWorkbook(styles: SmlStyleSheet());
    final sheet = book.firstSheet
      ..cellA1('A1').value = 'Count'
      ..cellA1('A2').value = 2
      ..cellA1('A3').formula = '1+1'
      ..cellA1('A4').value = 2.5
      ..cellA1('A5').value = '2.0';
    FormulaEvaluator.recalculate(book);
    final filter = SmlAutoFilter(range: SmlRange.parse('A1:A5'));
    sheet.autoFilter = filter;
    expect(filter.uniqueValues(sheet, 0), ['2', '2.0', '2.5']);
    filter.hideValues(sheet, 0, {'2'});
    expect(
      [for (var row = 1; row < 5; row++) filter.isRowHidden(sheet, row)],
      [true, true, false, false],
    );
  });

  test('Excel files have the values as the cells show them', () {
    final book = SmlWorkbook(styles: SmlStyleSheet());
    final sheet = book.firstSheet;
    final day = book.styles!.xfFor(numFmtCode: 'yyyy-mm-dd');
    final price = book.styles!.xfFor(numFmtCode: '#,##0.00');
    for (var row = 0; row < 5; row++) {
      sheet.cell(SmlCellRef(0, row))
        ..value = row == 0 ? 'Day' : 45678 + row
        ..styleIndex = day;
      if (row == 3) continue;
      sheet.cell(SmlCellRef(1, row))
        ..value = row == 0 ? 'Price' : row * 1000.0
        ..styleIndex = price;
    }
    sheet.autoFilter = SmlAutoFilter(
      range: SmlRange.parse('A1:B5'),
      hiddenValues: {
        0: {'45680'},
        1: {'1000'},
      },
    );
    final xml = _sheetXml(book);
    expect(
      RegExp('<filter val="([^"]*)"').allMatches(xml).map((match) => match[1]),
      ['2025-01-22', '2025-01-24', '2025-01-25', '2,000.00', '4,000.00'],
    );
    expect(xml, contains('blank="1"'));

    // What Excel saved is understood, and can be changed.
    final read = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    final filter = read.firstSheet.autoFilter!;
    expect(filter.hiddenIn(read.firstSheet, 0), {'45680'});
    expect(filter.hiddenIn(read.firstSheet, 1), {'1000'});
    expect(filter.isRowExcludedFromSubtotal(read.firstSheet, 2), isTrue);
    expect(filter.isRowExcludedFromSubtotal(read.firstSheet, 3), isFalse);
    filter.hideValues(read.firstSheet, 1, {});
    expect(filter.isRowHidden(read.firstSheet, 1), isFalse);
    expect(filter.isRowHidden(read.firstSheet, 2), isTrue);
  });

  test('logarithms of powers are whole numbers', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    const formulas = {
      'LOG10(1000)': 3,
      'INT(LOG10(1000000))': 6,
      'LOG(125,5)': 3,
      'LOG(0.001)': -3,
      'LOG(8,2)': 3,
      'ROUND(LOG(7),6)': 0.845098,
    };
    for (final (row, formula) in formulas.keys.indexed) {
      sheet.cell(SmlCellRef(0, row)).formula = formula;
    }
    FormulaEvaluator.recalculate(book);
    for (final (row, entry) in formulas.entries.indexed) {
      expect(
        sheet.cell(SmlCellRef(0, row)).value,
        entry.value,
        reason: entry.key,
      );
    }
  });
}
