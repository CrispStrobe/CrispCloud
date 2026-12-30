import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

/// Formulas with cells of other files, which are never opened.
void main() {
  Uint8List links() =>
      File('test/fixtures/fidelity/legacy-links.xls').readAsBytesSync();
  SmlWorkbook saved(SmlWorkbook book) =>
      SheetDeserializer().readBytes(SheetSerializer().writeBytes(book));
  SmlWorkbook openDocument(SmlWorkbook book) =>
      OdsSheetReader.readBytes(OdsSheetWriter.writeBytes(book));
  String content(SmlWorkbook book) => utf8.decode(
    ZipReader.fromBytes(OdsSheetWriter.writeBytes(book)).read('content.xml'),
  );

  void expectLinks(SmlWorkbook book, String reason) {
    expect(book.sheets.map((sheet) => sheet.name), ['Data'], reason: reason);
    expect(book.externalBooks.single.target, '../other.xls', reason: reason);
    expect(book.externalBooks.single.sheets, ['Prices', 'My Data']);
    final sheet = book.firstSheet;
    for (final (cell, formula, value) in [
      ('A1', '[1]Prices!B1*2', 7),
      ('A2', 'SUM([1]Prices!B1:B3)', 12.75),
      ('A3', "'[1]My Data'!A1&\"!\"", 'word!'),
      ('A4', r'VLOOKUP("Milk",[1]Prices!$A$1:$B$3,2,FALSE)', 2),
      ('A5', "IF('[1]My Data'!B2,1,2)", 1),
      ('A6', '[1]Prices!C9', 0),
      ('A7', 'SUM(Prices)', 12.75),
    ]) {
      expect(sheet.cellA1(cell).formula, formula, reason: reason);
      expect(sheet.cellA1(cell).value, value, reason: '$reason $cell');
    }
    expect(book.formulaNames.single.formula, r'[1]Prices!$B$1:$B$3');
    expect(book.externalCellValues[(1, 'prices', 'B3')], 7.25);
    expect(book.externalCellValues[(1, 'my data', 'A1')], 'word');
  }

  test('old files keep formulas with cells of other files', () {
    final read = LegacySheetReader.readBytes(links());
    expectLinks(read, 'xls');
    final open = openDocument(read);
    expectLinks(open, 'ods');
    expectLinks(saved(open), 'ods and xlsx');
    final native = saved(read);
    expectLinks(native, 'xlsx');
    expectLinks(openDocument(native), 'xlsx and ods');
    // The book that was saved has a package now, and keeps its one link.
    final again = SheetSerializer().writeBytes(read);
    expectLinks(SheetDeserializer().readBytes(again), 'xlsx, twice');
    final workbook = OpcPackage.openBytes(
      again,
    ).getPart('/xl/workbook.xml')!.readText();
    expect('<externalReference '.allMatches(workbook), hasLength(1));
    expect(
      workbook.indexOf('</sheets>'),
      lessThan(workbook.indexOf('<externalReferences>')),
    );
    expect(
      workbook.indexOf('</externalReferences>'),
      lessThan(workbook.indexOf('<definedNames>')),
    );
  });

  test(
    'recalculates stale direct and named ranges across XLS, XLSX and ODS',
    () {
      final old = LegacySheetReader.readBytes(links());
      for (final book in [old, saved(old), openDocument(old)]) {
        final sheet = book.firstSheet;
        for (final address in ['A2', 'A7']) {
          sheet.cellA1(address).value = -1;
        }
        FormulaDepGraph(book).recalculate();
        expect(sheet.cellA1('A2').value, 12.75);
        expect(sheet.cellA1('A7').value, 12.75);
        book.externalCellValues[(1, 'prices', 'B2')] = 4;
        FormulaDepGraph(book).recalculate();
        expect(sheet.cellA1('A2').value, 14.75);
        expect(sheet.cellA1('A7').value, 14.75);
      }
    },
  );

  test(
    'uses the link index, sheet name and rectangle for lookups and arrays',
    () {
      final book = SmlWorkbook();
      book.externalCellValues.addAll({
        (1, 'prices', 'A1'): 'Tea',
        (1, 'prices', 'A2'): 'Milk',
        (1, 'prices', 'B1'): 7,
        (1, 'prices', 'B2'): 3,
        (2, "joe's data", 'B1'): 10,
        (2, "joe's data", 'B2'): 20,
        (2, "joe's data", 'C1'): 30,
        (2, "joe's data", 'C2'): 40,
        (1, "joe's data", 'B1'): 999,
      });
      final sheet = book.firstSheet;
      sheet.cellA1('A1').formula =
          r'VLOOKUP("Milk",[1]Prices!$A$1:$B$2,2,FALSE)';
      sheet.cellA1('A2').formula = r"SUM('[2]Joe''s Data'!$C$2:$B$1)";
      sheet.cellA1('A3').formula = 'SUM([1]PRICES!B1:B2*2)';
      sheet.cellA1('A4').formula = 'INDEX([1]Prices!A1:B2,1,2)';
      sheet.cellA1('A5').formula = 'SUM([1]Prices!A1:B2)';
      sheet.cellA1('A6').formula = 'D2+1';
      sheet.cellA1('C1').formula = '[1]Prices!A1:B2';
      FormulaDepGraph(book).recalculate();
      expect(
        [for (var i = 1; i <= 6; i++) sheet.cellA1('A$i').value],
        [3, 100, 20, 7, 10, 4],
      );
      expect(sheet.cellA1('C2').value, 'Milk');
      expect(sheet.cellA1('D1').value, 7);
      expect(sheet.cellA1('D2').value, 3);
    },
  );

  test('keeps native errors distinct from text and missing values', () {
    final book = SmlWorkbook();
    book.externalCellValues.addAll({
      (1, 'data', 'B1'): 4,
      (1, 'data', 'B2'): '#N/A',
      (1, 'data', 'B3'): const FormulaErrorValue('#N/A'),
    });
    final sheet = book.firstSheet;
    sheet.cellA1('A1').formula = 'SUM([1]Data!B1:B2)';
    sheet.cellA1('A2').formula = 'SUM([1]Data!B1:B3)';
    sheet.cellA1('A3').formula = 'IFNA(SUM([1]Data!B1:B3),5)';
    FormulaDepGraph(book).recalculate();
    expect(sheet.cellA1('A1').value, 4);
    expect(sheet.cellA1('A2').value, '#N/A');
    expect(sheet.cellA1('A2').type, SmlCellType.error);
    expect(sheet.cellA1('A3').value, 5);
  });

  test('incomplete rectangles preserve saved results and dependents', () {
    final book = SmlWorkbook();
    book.externalCellValues.addAll({
      (1, 'data', 'B1'): 4,
      (1, 'data', 'B3'): 8,
      (2, 'data', 'B2'): 100,
    });
    final sheet = book.firstSheet;
    final formulas = [
      'IFERROR(SUM([1]Data!B1:B3),0)',
      'A1+1',
      'A3+SUM([1]Data!B1:B3)',
      'SUM([1]Data!A1:XFD1048576)',
      'SUM([1]Data!B1:XFE1)',
      'SUM([1]Data!B:B)',
      'SHEET([1]Data!B1:B1)',
    ];
    for (final (i, formula) in formulas.indexed) {
      sheet.cellA1('A${i + 1}')
        ..formula = formula
        ..value = 90 + i;
    }
    final graph = FormulaDepGraph(book)..recalculate();
    expect(graph.circular, isEmpty);
    for (final (i, formula) in formulas.indexed) {
      expect(sheet.cellA1('A${i + 1}').value, 90 + i, reason: formula);
    }
    book.externalCellValues[(1, 'data', 'B2')] = 0;
    graph.recalculate();
    expect(sheet.cellA1('A1').value, 12);
    expect(sheet.cellA1('A2').value, 13);
    expect(sheet.cellA1('A3').value, '#CIRC!');
  });

  test('respects range limits, local bindings and legacy intersection', () {
    final book = SmlWorkbook();
    book.externalCellValues.addAll({
      (1, 'data', 'B1'): 4,
      (1, 'data', 'B2'): 8,
    });
    book.formulaNames.add(
      SmlFormulaName(name: 'Rates', formula: r'[1]Data!$B$1:$B$2'),
    );
    final sheet = book.firstSheet;
    sheet.cellA1('A1')
      ..formula = 'SUM(Rates)'
      ..value = 99;
    FormulaDepGraph(book).recalculate(budget: FormulaBudget(maxRangeCells: 1));
    expect(sheet.cellA1('A1').value, 99);
    const formula = '[1]Data!B1:B2+1';
    sheet.cellA1('A2')
      ..formula = formula
      ..arrayMode = (formula: formula, scalar: true);
    sheet.cellA1('A3').formula = 'LET(Rates,42,SUM(Rates))';
    FormulaDepGraph(book).recalculate();
    expect(sheet.cellA1('A1').value, 12);
    expect(sheet.cellA1('A2').value, 9);
    expect(sheet.cellA1('A3').value, 42);
  });

  test('places of other files are addresses', () {
    String target(String path) {
      final bytes = links();
      final old = latin1.encode('\x01\x04other.xls');
      final next = latin1.encode(path);
      expect(next, hasLength(old.length));
      final at = Iterable<int>.generate(bytes.length - old.length).firstWhere(
        (i) => Iterable<int>.generate(
          old.length,
        ).every((k) => bytes[i + k] == old[k]),
      );
      bytes.setAll(at, next);
      return LegacySheetReader.readBytes(
        bytes,
      ).externalBooks.map((book) => book.target).join();
    }

    expect(target('\x01other1.xls'), 'other1.xls');
    expect(target('\x01\x01Cd\x03a b.xl'), 'file:///C:/d/a%20b.xl');
    expect(target('\x01\x01@srv\x03a.xl'), 'file://srv/a.xl');
    expect(target('\x01\x02d\x03abc.xls'), '/d/abc.xls');
    // Cells of a program are no file.
    expect(target('Prog\x03topic1'), '');
  });

  test('files without a whole address say where they are from here', () {
    final book = LegacySheetReader.readBytes(links());
    final xml = content(book);
    expect(xml, contains(r"['file:///other.xls'#$Prices.B1]*2"));
    expect(xml, contains(r"#$Prices.$A$1:.$B$3]"));
    expect(xml, contains('xlink:href="../../other.xls"'));
    book.externalBooks[0] = SmlExternalBook(
      "file:///home/Tom's/other.xls",
      sheets: ['Prices', 'My Data'],
    );
    final other = openDocument(book);
    expect(other.externalBooks.single.target, "file:///home/Tom's/other.xls");
    expect(other.firstSheet.cellA1('A3').formula, "'[1]My Data'!A1&\"!\"");
    expect(other.externalCellValues[(1, 'prices', 'B1')], 3.5);
  });

  test('cells of another file can stand under another folder', () {
    const table = 'urn:oasis:names:tc:opendocument:xmlns:table:1.0';
    final zip = ZipWriter()
      ..addFile(
        'content.xml',
        utf8.encode(
          '<office:document-content '
          'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" '
          'xmlns:xlink="http://www.w3.org/1999/xlink" '
          'xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" '
          'xmlns:table="$table"><office:body><office:spreadsheet>'
          '<table:table table:name="Data"><table:table-row><table:table-cell '
          "table:formula=\"of:=['file:///a/b/x.ods'#\$One.C2]+"
          "['file:///a/y.ods'#\$'It''s'.A1]\" office:value-type=\"float\" "
          'office:value="5"/></table:table-row></table:table>'
          '<table:table table:name="\'file:///a/x.ods\'#One">'
          '<table:table-source xlink:href="../x.ods" table:table-name="One"/>'
          '<table:table-row table:number-rows-repeated="2">'
          '<table:table-cell table:number-columns-repeated="2"/>'
          '<table:table-cell office:value-type="float" office:value="4"/>'
          '</table:table-row></table:table>'
          '</office:spreadsheet></office:body></office:document-content>',
        ),
      );
    final book = OdsSheetReader.readBytes(zip.close());
    expect(book.sheets, hasLength(1));
    expect(book.firstSheet.cellA1('A1').formula, "[1]One!C2+'[2]It''s'!A1");
    expect(book.externalBooks.map((book) => book.target), [
      'file:///a/b/x.ods',
      'file:///a/y.ods',
    ]);
    expect(book.externalCellValues, {(1, 'one', 'C1'): 4, (1, 'one', 'C2'): 4});
    // Without a value for the second cell, the result stays.
    expect(saved(book).firstSheet.cellA1('A1').value, 5);
  });
}
