import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _x14 = 'http://schemas.microsoft.com/office/spreadsheetml/2009/9/main';
const _xm = 'http://schemas.microsoft.com/office/excel/2006/main';

List<String> _rules(SmlWorksheet sheet) => [
  for (final rule in sheet.activeValidations)
    '${rule.range.start.a1}:${rule.range.end.a1} ${rule.formula1}',
];

void main() {
  test('a rule leaves the cells around a new one, with moved formulas', () {
    final sheet = SmlWorksheet(name: 'S', sheetId: 1);
    final old = SmlDataValidation(
      range: SmlRange.parse('B2:D6'),
      kind: SmlValidationKind.custom,
      formula1: r'B2>$A$1',
    );
    sheet.validations.add(old);
    sheet.setValidation(
      SmlRange.parse('C3:C4'),
      SmlDataValidation(
        range: SmlRange.parse('A1'),
        kind: SmlValidationKind.list,
        formula1: 'Q1,Q2',
      ),
    );
    expect(_rules(sheet), [
      r'B2:D2 B2>$A$1',
      r'B3:B4 B3>$A$1',
      r'D3:D4 D3>$A$1',
      r'B5:D6 B5>$A$1',
      'C3:C4 Q1,Q2',
    ]);
    expect(old.range.end.a1, 'D6');

    // The items of a list only look like cells.
    sheet.setValidation(SmlRange.parse('C3'), null);
    expect(_rules(sheet).last, 'C4:C4 Q1,Q2');
    sheet.setValidation(SmlRange.parse('A1:Z99'), null);
    expect(sheet.validations, isEmpty);
  });

  test('a rule from the extension of a file is really replaced', () {
    final book = SmlWorkbook(
      sheets: [
        SmlWorksheet(name: 'Data', sheetId: 1),
        SmlWorksheet(name: 'Lists', sheetId: 2),
      ],
    );
    book.firstSheet.cellA1('A1').value = 'x';
    final package = OpcPackage.openBytes(SheetSerializer().writeBytes(book));
    final part = package.getPart('/xl/worksheets/sheet1.xml')!;
    part.writeText(
      part.readText().replaceFirst(
        '</worksheet>',
        '<extLst><ext uri="{CCE6A557-97BC-4b89-ADB6-D9C93CAAB3DF}" '
            'xmlns:x14="$_x14"><x14:dataValidations xmlns:xm="$_xm" count="1">'
            '<x14:dataValidation type="list" allowBlank="1"><x14:formula1>'
            r'<xm:f>Lists!$A$1:$A$3</xm:f></x14:formula1>'
            '<xm:sqref>A1:A3</xm:sqref></x14:dataValidation>'
            '</x14:dataValidations></ext></extLst></worksheet>',
      ),
    );
    SmlWorkbook read(Uint8List bytes) =>
        SheetDeserializer().read(OpcPackage.openBytes(bytes));
    var again = read(package.save());
    expect(again.firstSheet.importedExtendedValidations, hasLength(1));
    // Elsewhere it stays where it was.
    again.firstSheet.setValidation(SmlRange.parse('C1'), null);
    expect(again.firstSheet.importedExtendedValidations, hasLength(1));

    again.firstSheet.setValidation(SmlRange.parse('A2'), null);
    final bytes = SheetSerializer().writeBytes(again);
    expect(
      OpcPackage.openBytes(
        bytes,
      ).getPart('/xl/worksheets/sheet1.xml')!.readText(),
      isNot(contains('x14:dataValidation')),
    );
    again = read(bytes);
    expect(_rules(again.firstSheet), [
      r'A1:A1 Lists!$A$1:$A$3',
      r'A3:A3 Lists!$A$1:$A$3',
    ]);
  });
}
