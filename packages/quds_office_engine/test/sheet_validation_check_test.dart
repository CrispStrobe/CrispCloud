import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _x14 = 'http://schemas.microsoft.com/office/spreadsheetml/2009/9/main';
const _xm = 'http://schemas.microsoft.com/office/excel/2006/main';

/// A workbook with the sheets Data and Lists, and [xml] after the cells.
Uint8List _file(String xml, {String after = ''}) {
  final data = SmlWorksheet(name: 'Data', sheetId: 1);
  final lists = SmlWorksheet(name: 'Lists', sheetId: 2);
  data.cellA1('H1').value = 5;
  data.cellA1('H2').value = 7;
  for (final (row, item) in ['Berlin', 'Wien', 'Bern'].indexed) {
    lists.cell(SmlCellRef(0, row)).value = item;
  }
  final book = SmlWorkbook(
    sheets: [data, lists],
    namedRanges: [
      SmlNamedRange(
        name: 'Cities',
        sheetName: 'Lists',
        range: SmlRange.parse('A1:A3'),
      ),
    ],
  );
  final package = OpcPackage.openBytes(SheetSerializer().writeBytes(book));
  final part = package.getPart('/xl/worksheets/sheet1.xml')!;
  part.writeText(
    part
        .readText()
        .replaceFirst('</sheetData>', '</sheetData>$xml')
        .replaceFirst('</worksheet>', '$after</worksheet>'),
  );
  return package.save();
}

String _rule(String type, String sqref, String formula, [String more = '']) =>
    '<dataValidation type="$type" allowBlank="1" showErrorMessage="1" '
    'sqref="$sqref" $more>'
    '${formula.isEmpty ? '' : '<formula1>$formula</formula1>'}'
    '</dataValidation>';

String _rules(List<String> rules) =>
    '<dataValidations count="${rules.length}">${rules.join()}'
    '</dataValidations>';

void main() {
  bool allows(SmlWorkbook book, String cell, Object? value) =>
      SmlValidationCheck(
        book,
        book.sheets.first,
      ).broken(SmlCellRef.parse(cell), value, '$value') ==
      null;

  List<String> items(SmlWorkbook book, String cell) => [
    for (final rule in book.sheets.first.activeValidations)
      if (rule.range.containsRef(SmlCellRef.parse(cell)))
        ...SmlValidationCheck(
          book,
          book.sheets.first,
        ).items(rule, SmlCellRef.parse(cell)),
  ];

  test('lists come from cells, names, formulas and literals', () {
    final book = SheetDeserializer().readBytes(
      _file(
        _rules([
          _rule('list', 'A1', r'Lists!$A$1:$A$3'),
          _rule('list', 'A2', 'Cities'),
          _rule('list', 'A3', 'OFFSET(Cities,0,0,2,1)'),
          _rule('list', 'A4', '"Yes,No"'),
          _rule('list', 'A5', 'Missing'),
          _rule('list', 'A6', r'$H$1:$H$2'),
        ]),
      ),
    );
    expect(items(book, 'A1'), ['Berlin', 'Wien', 'Bern']);
    expect(items(book, 'A2'), ['Berlin', 'Wien', 'Bern']);
    expect(items(book, 'A3'), ['Berlin', 'Wien']);
    expect(items(book, 'A4'), ['Yes', 'No']);
    expect(allows(book, 'A1', 'wien'), isTrue);
    expect(allows(book, 'A1', 'Paris'), isFalse);
    expect(allows(book, 'A2', 'Bern'), isTrue);
    expect(allows(book, 'A3', 'Bern'), isFalse);
    expect(allows(book, 'A4', 'No'), isTrue);
    // What cannot be looked up refuses nothing.
    expect(allows(book, 'A5', 'x'), isTrue);
    expect(items(book, 'A6'), ['5', '7']);
    expect(allows(book, 'A6', 7), isTrue);
    expect(allows(book, 'A6', 6), isFalse);
  });

  test('a name as the source of a list survives a changed rule', () {
    final book = SheetDeserializer().readBytes(
      _file(_rules([_rule('list', 'A2', 'Cities')])),
    );
    SmlStructureEdit(book, book.sheets.first, rows: true, at: 0).apply();
    final again = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    expect(items(again, 'A3'), ['Berlin', 'Wien', 'Bern']);
  });

  test('limits and rules may be formulas, relative to their cell', () {
    final book = SheetDeserializer().readBytes(
      _file(
        _rules([
          _rule('whole', 'A1:A2', 'H1', 'operator="greaterThan"'),
          _rule('custom', 'B1:B9 D1:D9', 'COUNTIF(B1:B9,B1)=1'),
          _rule('time', 'C1', '0.5', 'operator="lessThan"'),
          '<dataValidation sqref="C2" prompt="Hello" allowBlank="1"/>',
        ]),
      ),
    );
    expect(allows(book, 'A1', 6), isTrue);
    expect(allows(book, 'A2', 6), isFalse);
    expect(allows(book, 'A2', 8), isTrue);
    final sheet = book.sheets.first;
    sheet.cellA1('B4').value = 'x';
    sheet.cellA1('D4').value = 'y';
    expect(allows(book, 'B1', 'y'), isTrue);
    expect(allows(book, 'D1', 'x'), isTrue);
    expect(allows(book, 'C1', 0.25), isTrue);
    expect(allows(book, 'C1', 0.75), isFalse);
    expect(allows(book, 'C2', 'anything'), isTrue);
    expect(sheet.validations, hasLength(5));
  });

  test('rules in the extension do not change the others', () {
    final bytes = _file(
      _rules([_rule('whole', 'A1', '3', 'operator="equal"')]),
      after:
          '<extLst><ext uri="{CCE6A557-97BC-4b89-ADB6-D9C93CAAB3DF}" '
          'xmlns:x14="$_x14"><x14:dataValidations xmlns:xm="$_xm" count="1">'
          '<x14:dataValidation type="list" allowBlank="1" '
          'showErrorMessage="1"><x14:formula1><xm:f>Lists!\$A\$1:\$A\$3</xm:f>'
          '</x14:formula1><xm:sqref>B1:B4</xm:sqref></x14:dataValidation>'
          '</x14:dataValidations></ext></extLst>',
    );
    final book = SheetDeserializer().readBytes(bytes);
    final sheet = book.sheets.first;
    expect(sheet.validations.single.formula1, '3');
    expect(items(book, 'B2'), ['Berlin', 'Wien', 'Bern']);
    expect(allows(book, 'B2', 'Paris'), isFalse);

    SmlStructureEdit(book, book.sheets.last, rows: true, at: 1).apply();
    expect(allows(book, 'B2', 'Bern'), isTrue);
    final again = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    expect(again.sheets.first.importedExtendedValidations, hasLength(1));
    expect(items(again, 'B2'), ['Berlin', 'Wien', 'Bern']);
  });

  test('custom rules are written to ODS as they are', () {
    final sheet = SmlWorksheet(name: 'Data', sheetId: 1);
    sheet.cellA1('B1').value = 1;
    sheet.validations.add(
      SmlDataValidation(
        range: SmlRange.parse('B1:B3'),
        kind: SmlValidationKind.custom,
        formula1: 'LEN(B1)<4',
      ),
    );
    final again = OdsSheetReader.readBytes(
      OdsSheetWriter.writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    expect(
      again.sheets.first.validations.first.formula1.replaceAll('=', ''),
      'LEN(B1)<4',
    );
  });
}
