import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  String part(Uint8List bytes, String uri) =>
      OpcPackage.openBytes(bytes).getPart(uri)!.readText();

  test('functions newer than Excel 2010 are stored with their prefix', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    const formulas = {
      'CONCAT(B1:B2)': '_xlfn.CONCAT(B1:B2)',
      'IFS(B1,1)': '_xlfn.IFS(B1,1)',
      'STDEV.S(B1:B2)': '_xlfn.STDEV.S(B1:B2)',
      'SWITCH(1,1,2)': '_xlfn.SWITCH(1,1,2)',
      'LET(x,2,y,x+1,x*y)':
          '_xlfn.LET(_xlpm.x,2,_xlpm.y,_xlpm.x+1,_xlpm.x*_xlpm.y)',
      'NETWORKDAYS.INTL(1,9)': 'NETWORKDAYS.INTL(1,9)',
    };
    for (final (row, formula) in formulas.keys.indexed) {
      sheet.cell(SmlCellRef(0, row)).formula = formula;
    }
    final bytes = SheetSerializer().writeBytes(book);
    final xml = part(bytes, '/xl/worksheets/sheet1.xml');
    for (final stored in formulas.values) {
      expect(xml, contains('>$stored</f>'));
    }
    final restored = SheetDeserializer().readBytes(bytes);
    FormulaEvaluator.recalculate(restored);
    expect(restored.firstSheet.cellA1('A5').value, 6);
  });

  test('the range of a filter is stored as a hidden name', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet..name = "It's";
    for (var row = 0; row < 4; row++) {
      sheet.cell(SmlCellRef(0, row)).value = 'v$row';
    }
    sheet.autoFilter = SmlAutoFilter(range: SmlRange.parse('A1:A4'));
    var bytes = SheetSerializer().writeBytes(book);
    const stored =
        '<definedName name="_xlnm._FilterDatabase" localSheetId="0" '
        'hidden="1">';
    expect(
      part(bytes, '/xl/workbook.xml'),
      contains("$stored'It''s'!\$A\$1:\$A\$4</definedName>"),
    );

    // It belongs to the filter, and is no name of the user's.
    final restored = SheetDeserializer().readBytes(bytes);
    expect(restored.namedRanges, isEmpty);
    restored.firstSheet.autoFilter = SmlAutoFilter(
      range: SmlRange.parse('A1:A3'),
    );
    bytes = SheetSerializer().writeBytes(restored);
    final xml = part(bytes, '/xl/workbook.xml');
    expect(xml, contains(r"!$A$1:$A$3</definedName>"));
    expect('_FilterDatabase'.allMatches(xml), hasLength(1));
    restored.firstSheet.autoFilter = null;
    expect(
      part(SheetSerializer().writeBytes(restored), '/xl/workbook.xml'),
      isNot(contains('_FilterDatabase')),
    );
  });
}
