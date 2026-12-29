import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

/// A form as Excel saves it: protected, with A1 and the column C open.
Uint8List _form() {
  final book = SmlWorkbook();
  book.firstSheet.cellA1('A1').value = 'Name';
  book.firstSheet.cellA1('B1').value = 2;
  final package = OpcPackage.openBytes(SheetSerializer().writeBytes(book));
  void part(String uri, String type, String text) {
    final old = package.getPart(uri);
    if (old == null) {
      package.createPart(uri, type, utf8.encode(text));
    } else {
      old.writeText(text);
    }
  }

  part('/xl/styles.xml', OfficeContentTypes.sheetStyles, '''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <fills count="2"><fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125"/></fill></fills>
  <borders count="1"><border/></borders>
  <cellStyleXfs count="1"><xf/></cellStyleXfs>
  <cellXfs count="3"><xf xfId="0"/>
    <xf xfId="0" applyProtection="1"><protection locked="0"/></xf>
    <xf xfId="0" numFmtId="10" applyNumberFormat="1" applyProtection="1">
      <protection locked="0" hidden="1"/></xf></cellXfs>
</styleSheet>''');
  part('/xl/worksheets/sheet1.xml', OfficeContentTypes.sheetWorksheet, '''
<worksheet xmlns="${OfficeNamespaces.x}">
  <cols><col min="3" max="3" width="9.140625" style="2"/></cols>
  <sheetData><row r="1"><c r="A1" s="1" t="inlineStr"><is><t>Name</t></is></c>
    <c r="B1"><v>2</v></c></row></sheetData>
  <sheetProtection sheet="1"/>
</worksheet>''');
  return package.save();
}

void main() {
  SmlWorkbook saved(SmlWorkbook book) =>
      SheetDeserializer().readBytes(SheetSerializer().writeBytes(book));

  test('Excel files say which cells of a protected sheet are open', () {
    final sheet = SheetDeserializer().readBytes(_form()).firstSheet;
    expect(sheet.protection!.enabled, isTrue);
    expect(sheet.cellA1('A1').locked, isFalse);
    expect(sheet.cellA1('B1').locked, isTrue);
    // The whole column has its format once, also for cells that are not there.
    expect(sheet.cellA1('C5').locked, isFalse);
    expect(sheet.cellA1('D5').locked, isTrue);
  });

  test('a new cell has the number format of its column', () {
    final book = SheetDeserializer().readBytes(_form());
    book.firstSheet.cellA1('C5').value = 0.5;
    final again = saved(book);
    final cell = again.firstSheet.cellA1('C5');
    expect(again.styles!.format(cell.value, cell.styleIndex), '50.00%');
    expect(cell.locked, isFalse);
  });

  test('cells keep being open or locked on saving', () {
    final book = SheetDeserializer().readBytes(_form());
    book.firstSheet.cellA1('A1').locked = true;
    book.firstSheet.cellA1('B1').locked = false;
    final sheet = saved(book).firstSheet;
    expect(sheet.cellA1('A1').locked, isTrue);
    expect(sheet.cellA1('B1').locked, isFalse);

    final fresh = SmlWorkbook();
    fresh.firstSheet.cellA1('A1')
      ..value = 1
      ..locked = false;
    fresh.firstSheet.cellA1('A2').value = 1;
    final read = saved(fresh).firstSheet;
    expect(read.cellA1('A1').locked, isFalse);
    expect(read.cellA1('A2').locked, isTrue);
  });

  test('text rotation and indentation can be set and saved', () {
    final book = SheetDeserializer().readBytes(_form());
    for (final workbook in [book, SmlWorkbook(styles: SmlStyleSheet())]) {
      final cell = workbook.firstSheet.cellA1('B1')..value = 'x';
      cell
        ..styleIndex = workbook.styles!.xfWithDecorations(
          cell.styleIndex,
          rotation: -45,
          indent: 2,
        )
        ..hasExplicitStyleIndex = true;
      final again = saved(workbook);
      final index = again.firstSheet.cellA1('B1').styleIndex;
      expect(again.styles!.textRotationAt(index), -45);
      expect(again.styles!.indentationAt(index), 2);
    }
  });
}
