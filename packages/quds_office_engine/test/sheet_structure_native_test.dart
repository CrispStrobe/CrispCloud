import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _main = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
const _x14 = 'http://schemas.microsoft.com/office/spreadsheetml/2009/9/main';
const _xm = 'http://schemas.microsoft.com/office/excel/2006/main';

/// A file with parts that the workbook model only carries along.
Uint8List _file() {
  final sheet = SmlWorksheet(name: 'Data', sheetId: 1);
  final book = SmlWorkbook(sheets: [sheet]);
  void put(String cell, String text) => FormulaEvaluator.applyInput(
    book,
    sheet,
    sheet.cell(SmlCellRef.parse(cell)),
    text,
  );
  for (final (row, values) in [
    ['Name', 'Count'],
    ['a', '1'],
    ['b', '2'],
    ['c', '3'],
  ].indexed) {
    put('B${row + 3}', values[0]);
    put('C${row + 3}', values[1]);
  }
  final package = OpcPackage.openBytes(SheetSerializer().writeBytes(book));
  final part = package.parts.firstWhere(
    (part) => part.contentType.endsWith('.worksheet+xml'),
  );
  final uri = part.uri;
  final table = package.createPart(
    '/xl/tables/table1.xml',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.table+xml',
    utf8.encode(
      '<table xmlns="$_main" id="1" name="Things" displayName="Things" '
      'ref="B3:C6" totalsRowShown="0"><autoFilter ref="B3:C6">'
      '<filterColumn colId="1"><filters><filter val="1"/><filter val="2"/>'
      '</filters></filterColumn></autoFilter><tableColumns count="2">'
      '<tableColumn id="1" name="Name"/><tableColumn id="2" name="Count"/>'
      '</tableColumns></table>',
    ),
  );
  final relation = package
      .relationshipsFor(uri)
      .add(
        type:
            'http://schemas.openxmlformats.org/officeDocument/2006/'
            'relationships/table',
        target: OpcUris.relativize(uri, table.uri),
      );
  final loaded = package.getPart(uri)!;
  loaded.writeText(
    loaded.readText().replaceFirst(
      '</worksheet>',
      '<rowBreaks count="1" manualBreakCount="1">'
          '<brk id="4" max="16383" man="1"/></rowBreaks>'
          '<tableParts count="1"><tablePart xmlns:r="http://schemas.openxml'
          'formats.org/officeDocument/2006/relationships" r:id="${relation.id}"'
          '/></tableParts><extLst><ext uri="{78C0D931-6437-407d-A8EE-'
          'F0AAD7539E65}" xmlns:x14="$_x14"><x14:conditionalFormattings>'
          '<x14:conditionalFormatting xmlns:xm="$_xm"><x14:cfRule '
          'type="expression" priority="1" id="{11111111-2222-3333-4444-'
          r'555555555555}"><xm:f>$C$5&gt;1</xm:f></x14:cfRule>'
          '<xm:sqref>C4:C6</xm:sqref></x14:conditionalFormatting>'
          '</x14:conditionalFormattings></ext></extLst></worksheet>',
    ),
  );
  return package.save();
}

void main() {
  String part(Uint8List bytes, String name) {
    final package = OpcPackage.openBytes(bytes);
    return package
        .getPart(package.parts.firstWhere((p) => p.uri.contains(name)).uri)!
        .readText();
  }

  test('native tables, breaks and rules follow rows', () {
    final book = SheetDeserializer().readBytes(_file());
    final sheet = book.sheets.single;
    final step = SmlStructureEdit(book, sheet, rows: true, at: 3, count: 2)
      ..apply();
    var saved = SheetSerializer().writeBytes(book);
    expect(part(saved, 'table1'), contains('ref="B3:C8"'));
    expect(part(saved, 'table1'), contains('autoFilter ref="B3:C8"'));
    var xml = part(saved, 'worksheets/sheet');
    expect(xml, contains('<brk id="6"'));
    expect(xml, contains(r'$C$7&gt;1'));
    expect(xml, contains('C6:C8'));
    final again = SheetDeserializer().readBytes(saved).sheets.single;
    expect(again.importedRowPageBreaks, [6]);
    expect(again.autoFilter!.range.end.a1, 'C8');

    step.undo();
    saved = SheetSerializer().writeBytes(book);
    expect(part(saved, 'table1'), contains('ref="B3:C6"'));
    xml = part(saved, 'worksheets/sheet');
    expect(xml, contains('<brk id="4"'));
    expect(xml, contains('C4:C6'));
    expect(sheet.importedRowPageBreaks, [4]);
  });

  test('native tables get and lose columns', () {
    final book = SheetDeserializer().readBytes(_file());
    final sheet = book.sheets.single;
    SmlStructureEdit(book, sheet, rows: false, at: 2).apply();
    expect(sheet.cell(SmlCellRef.parse('C3')).value, 'Column1');
    var xml = part(SheetSerializer().writeBytes(book), 'table1');
    expect(xml, contains('ref="B3:D6"'));
    expect(xml, contains('<filterColumn colId="2"'));
    expect(xml, contains('<tableColumns count="3"'));
    expect(
      RegExp('name="([^"]*)"/>').allMatches(xml).map((match) => match[1]),
      ['Name', 'Column1', 'Count'],
    );
    SmlStructureEdit(book, sheet, rows: false, at: 3, delete: true).apply();
    xml = part(SheetSerializer().writeBytes(book), 'table1');
    expect(xml, contains('ref="B3:C6"'));
    expect(xml, isNot(contains('filterColumn')));
    expect(xml, isNot(contains('"Count"')));
    expect(
      () => SmlStructureEdit(
        book,
        sheet,
        rows: true,
        at: 2,
        delete: true,
      ).apply(),
      throwsA(isA<SmlStructureError>()),
    );
  });

  test('a protected sheet keeps its password and permissions', () {
    Uint8List file(String protection) {
      final package = OpcPackage.openBytes(_file());
      final uri = package.parts
          .firstWhere((p) => p.uri.contains('worksheets/sheet'))
          .uri;
      final loaded = package.getPart(uri)!;
      loaded.writeText(
        loaded.readText().replaceFirst(
          '</sheetData>',
          '</sheetData><sheetProtection $protection/>',
        ),
      );
      return package.save();
    }

    final book = SheetDeserializer().readBytes(
      file(
        'algorithmName="SHA-512" hashValue="aGFzaA==" saltValue="c2FsdA==" '
        'spinCount="100000" sheet="1" objects="1" deleteRows="0"',
      ),
    );
    final protection = book.sheets.single.protection!;
    expect(protection.enabled, isTrue);
    expect(protection.allows('deleteRows'), isTrue);
    expect(protection.allows('insertRows'), isFalse);
    final xml = part(SheetSerializer().writeBytes(book), 'worksheets/sheet');
    expect(xml, contains('hashValue="aGFzaA=="'));
    expect(xml, contains('saltValue="c2FsdA=="'));
    expect(xml, contains('spinCount="100000"'));
    expect(xml, contains('deleteRows="0"'));

    final open = SheetDeserializer().readBytes(file('sheet="0" objects="1"'));
    expect(open.sheets.single.protection?.enabled ?? false, isFalse);
  });
}
