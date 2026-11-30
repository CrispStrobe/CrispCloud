import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

SmlCell _formula(
  SmlWorksheet sheet,
  String address,
  String formula,
  Object? cache, {
  SmlCellType type = SmlCellType.formula,
}) => sheet.cellA1(address)
  ..formula = formula
  ..value = cache
  ..type = type;

void main() {
  test('SUM recalculates sparse whole columns and rows across worksheets', () {
    final data = SmlWorksheet(name: "Owner's Data", sheetId: 1);
    final totals = SmlWorksheet(name: 'Totals', sheetId: 2);
    final book = SmlWorkbook(sheets: [data, totals]);
    data
      ..cellA1('E1').value = 5
      ..cellA1('E2').value = '25'
      ..cellA1('E3').value = true
      ..cellA1('XFD4').value = 10;
    _formula(data, 'E1048576', 'E1*2', 99);
    _formula(totals, 'A1', r"SUM('Owner''s Data'!$E:$F,3)", 99);
    _formula(totals, 'A2', "SUM('Owner''s Data'!4:4)", 99);
    _formula(totals, 'A3', 'SUM(A1:A2)', 99);
    _formula(totals, 'A4', 'SUM(6:7)', 99);
    final before = [data.allCells.length, totals.allCells.length];

    FormulaDepGraph(book).recalculate(budget: FormulaBudget(maxRangeCells: 40));
    expect(totals.cellA1('A1').value, 18);
    expect(totals.cellA1('A2').value, 10);
    expect(totals.cellA1('A3').value, 28);
    expect(totals.cellA1('A4').value, 0);
    expect([data.allCells.length, totals.allCells.length], before);

    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    expect(reopened.sheets[1].cellA1('A1').value, 18);
    reopened.firstSheet.cellA1('E1').value = 6;
    FormulaDepGraph(reopened).recalculate();
    expect(reopened.sheets[1].cellA1('A1').value, 21);
  });

  test('reading missing formula inputs leaves the worksheet sparse', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    sheet.cellA1('A1').value = 7;
    _formula(sheet, 'A5', 'SUM(A1:B4)', null);
    _formula(sheet, 'B5', 'Z20', null);
    _formula(sheet, 'C5', 'FORMULATEXT(Z20)', null);

    final context = FormulaContext(
      workbook: book,
      sheet: sheet,
      origin: const SmlCellRef(25, 19),
    );
    expect(FormulaEvaluator.evaluate('SUM(A1:B4)', context), 7);
    expect(FormulaEvaluator.evaluate('CELL("type")', context), 'b');
    expect(FormulaEvaluator.evaluate('FORMULATEXT(Z20)', context), '#N/A');
    expect(sheet.rows.keys, unorderedEquals([0, 4]));
    expect(sheet.allCells.length, 4);

    FormulaDepGraph(book).recalculate(keepCachedOnUnsupported: false);
    expect(sheet.cellA1('A5').value, 7);
    expect(sheet.cellA1('B5').value, 0);
    expect(sheet.cellA1('C5').value, '#N/A');
    expect(sheet.rows.keys, unorderedEquals([0, 4]));
    expect(sheet.allCells.length, 4);
    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    expect(reopened.firstSheet.rows.keys, unorderedEquals([0, 4]));
    expect(reopened.firstSheet.allCells.length, 4);
  });

  test('SUM coerces scalar arguments and ignores text and logical cells', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    sheet.cellA1('A1').value = 15;
    sheet.cellA1('A2').value = '5';
    sheet.cellA1('A3').value = true;
    book.namedRanges.add(
      SmlNamedRange(
        name: 'TextCell',
        sheetName: sheet.name,
        range: SmlRange.parse('A2'),
      ),
    );
    final context = FormulaContext(
      workbook: book,
      sheet: sheet,
      origin: const SmlCellRef(1, 0),
    );
    final expectations = {
      'SUM(A1:A4)': 15,
      'SUM(A:A)': 15,
      'SUM(A2,A3,2)': 2,
      'SUM("5",15,TRUE)': 21,
      'SUM("not a number")': '#VALUE!',
      'SUM(TextCell,2)': 2,
      'SUM(INDIRECT("A2"),OFFSET(A2,0,0),INDEX(A1:A3,2),2)': 2,
    };
    for (final entry in expectations.entries) {
      expect(
        FormulaEvaluator.evaluate(entry.key, context),
        entry.value,
        reason: entry.key,
      );
    }
  });

  test('whole-axis SUM preserves error and circular dependency semantics', () {
    final sheet = SmlWorksheet(name: 'Data', sheetId: 1);
    final book = SmlWorkbook(sheets: [sheet]);
    _formula(sheet, 'A2', '1/0', 10);
    _formula(sheet, 'B1', 'SUM(A:A)', 42);
    _formula(sheet, 'C1', 'IFERROR(SUM(C:C),0)', 42);
    _formula(sheet, 'D1', 'AVERAGE(A:A)', 42);
    _formula(sheet, 'E1', 'SUM(Missing!A:A)', 42);
    _formula(sheet, 'F1', 'SUM(A:A)', 42);
    final graph = FormulaDepGraph(book)..recalculate();
    expect(sheet.cellA1('B1').value, '#DIV/0!');
    expect(sheet.cellA1('C1').value, '#CIRC!');
    expect(sheet.cellA1('D1').value, 42);
    expect(sheet.cellA1('E1').value, '#REF!');
    expect(graph.circular, contains('Data!C1'));

    sheet.cellA1('F1').value = 42;
    graph.recalculate(budget: FormulaBudget(maxRangeCells: 1));
    expect(sheet.cellA1('F1').value, 42);
  });

  test('external cell caches recalculate without opening the source', () {
    const x = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
    const r =
        'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
    const workbookUri = '/xl/workbook.xml';
    final original = SmlWorkbook();
    final sheet = original.firstSheet;
    sheet.cellA1('B1').value = 7;
    _formula(sheet, 'A1', r"'[1]Other Data'!$A$1+B1", 100);
    _formula(sheet, 'A2', '[2]Other!A1', 100);
    _formula(
      sheet,
      'A3',
      r'''LEN('[1]Other Data'!A2)+IF('[1]Other Data'!A3,1,0)''',
      100,
    );
    _formula(sheet, 'A4', r"IFNA('[1]Other Data'!A4,99)", 100);
    _formula(sheet, 'A5', r"IFERROR('[1]Other Data'!A5+A5,0)", 95);
    _formula(sheet, 'A6', 'A5+B1', 101);
    _formula(sheet, 'A7', r"SUM('[1]Other Data'!A1:A5)", 102);
    _formula(
      sheet,
      'A8',
      r'''CELL("filename",'[1]Other Data'!A1)''',
      'previous',
    );
    final package = SheetSerializer().write(original, recalculate: false);
    final workbook = package.getPart(workbookUri)!;
    const nativeMetadata =
        '<mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006">'
        '<mc:Fallback/></mc:AlternateContent>'
        '<xr:revisionPtr xmlns:xr="http://schemas.microsoft.com/office/spreadsheetml/2014/revision"'
        ' revIDLastSave="0"/>';
    workbook.writeText(
      workbook
          .readText()
          .replaceFirst('<sheets>', '$nativeMetadata<sheets>')
          .replaceFirst(
            '</sheets>',
            '</sheets><externalReferences><externalReference r:id="first"/>'
                '<externalReference r:id="second"/></externalReferences><extLst/>',
          ),
    );

    // Workbook relationship order and part names are independent of indices.
    for (final (id, file, body) in [
      (
        'second',
        'externalLink1.xml',
        '<sheetNames><sheetName val="Other"/></sheetNames>'
            '<sheetDataSet><sheetData sheetId="0"><row r="1">'
            '<cell r="A1"><v>82</v></cell></row></sheetData></sheetDataSet>',
      ),
      (
        'first',
        'externalLink9.xml',
        '<sheetNames><sheetName val="Unused"/><sheetName val="Other Data"/></sheetNames>'
            '<sheetDataSet><sheetData sheetId="1">'
            '<row r="1"><cell r="A1"><v>42</v></cell></row>'
            '<row r="2"><cell r="A2" t="str"><v xml:space="preserve"> </v></cell></row>'
            '<row r="3"><cell r="A3" t="b"><v>1</v></cell></row>'
            '<row r="4"><cell r="A4" t="e"><v>#N/A</v></cell></row>'
            '</sheetData></sheetDataSet>',
      ),
    ]) {
      final uri = '/xl/externalLinks/$file';
      package
          .relationshipsFor(workbookUri)
          .add(id: id, type: '$r/externalLink', target: 'externalLinks/$file');
      package.createPart(
        uri,
        'application/vnd.openxmlformats-officedocument.spreadsheetml.externalLink+xml',
        '<externalLink xmlns="$x" xmlns:r="$r">'
                '<externalBook r:id="outside">$body</externalBook></externalLink>'
            .codeUnits,
      );
      package
          .relationshipsFor(uri)
          .add(
            id: 'outside',
            type: '$r/externalLinkPath',
            target: 'file:///missing.xlsx',
            targetMode: RelationshipTargetMode.external,
          );
    }

    final book = SheetDeserializer().read(package);
    final graph = FormulaDepGraph(book)..recalculate();
    expect(graph.circular, isEmpty);
    final values = [49, 82, 2, 99, 95, 101, 102, 'previous'];
    expect(
      List.generate(8, (i) => book.firstSheet.cellA1('A${i + 1}').value),
      values,
    );
    final saved = SheetSerializer().writeBytes(book);
    final reopened = SheetDeserializer().readBytes(saved);
    final xml = reopened.package!.getPart(workbookUri)!.readText();
    expect(xml, contains('$nativeMetadata<sheets>'));
    expect(xml, contains('</externalReferences><extLst'));
    FormulaDepGraph(reopened).recalculate();
    expect(
      List.generate(8, (i) => reopened.firstSheet.cellA1('A${i + 1}').value),
      values,
    );
    expect(
      reopened.firstSheet.cellA1('A1').formula,
      r"'[1]Other Data'!$A$1+B1",
    );
    const uri = '/xl/externalLinks/externalLink9.xml';
    expect(
      reopened.package!.getPart(uri)!.readBytes(),
      package.getPart(uri)!.readBytes(),
    );
    expect(
      reopened.package!.relationshipsFor(uri).byId('outside')!.target,
      'file:///missing.xlsx',
    );

    final editablePackage = reopened.package!;
    final externalPart = editablePackage.getPart(uri)!;
    externalPart.writeText(
      externalPart.readText().replaceFirst(
        '<sheetNames>',
        '<links:alternateUrls xmlns:links="http://schemas.microsoft.com/office/spreadsheetml/2021/extlinks2021">'
            '<links:absoluteUrl r:id="oldAbsolute"/></links:alternateUrls><sheetNames>',
      ),
    );
    editablePackage
        .relationshipsFor(uri)
        .add(
          id: 'oldAbsolute',
          type: '$r/externalLinkPath',
          target: 'file:///old%5B2%5D.xlsx',
          targetMode: RelationshipTargetMode.external,
        );
    expect(
      () => SheetSerializer().writeBytes(
        reopened,
        externalWorkbookFiles: {1: 'Link Copy.xlsx', 2: '../outside.xlsx'},
      ),
      throwsArgumentError,
    );
    expect(
      editablePackage.relationshipsFor(uri).byId('outside')!.target,
      'file:///missing.xlsx',
    );
    final relinked = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        reopened,
        externalWorkbookFiles: {1: 'Link Copy.xlsx'},
      ),
    );
    final output = relinked.package!;
    expect(
      output.relationshipsFor(uri).byId('outside')!.target,
      'Link%20Copy.xlsx',
    );
    expect(output.relationshipsFor(uri).byId('oldAbsolute'), isNull);
    expect(output.getPart(uri)!.readText(), isNot(contains('alternateUrls')));
    expect(
      output
          .relationshipsFor('/xl/externalLinks/externalLink1.xml')
          .byId('outside')!
          .target,
      'file:///missing.xlsx',
    );
    FormulaDepGraph(relinked).recalculate();
    expect(
      List.generate(8, (i) => relinked.firstSheet.cellA1('A${i + 1}').value),
      values,
    );
  });

  for (final reverse in [false, true]) {
    test('unsupported dependencies retain every cache; reverse=$reverse', () {
      final book = SmlWorkbook();
      final sheet = book.firstSheet;
      final values = <String, (String, num)>{
        'A1': ('A2*2', 83),
        'A2': ('UNMODELED(2)', 41),
        'A3': ('A1+5', 97),
        'A4': ('2+3', 999),
      };
      for (final key in reverse ? values.keys.toList().reversed : values.keys) {
        final (formula, cache) = values[key]!;
        _formula(sheet, key, formula, cache);
      }
      final graph = FormulaDepGraph(book)..recalculate();
      expect(graph.circular, isEmpty);
      expect(sheet.cellA1('A1').value, 83);
      expect(sheet.cellA1('A2').value, 41);
      expect(sheet.cellA1('A3').value, 97);
      expect(sheet.cellA1('A4').value, 5);
      graph.recalculate();
      expect(sheet.cellA1('A1').value, 83);
      expect(sheet.cellA1('A3').value, 97);
    });
  }

  for (final formula in [
    'A1+1',
    '-A1',
    'SUM(A1:A2)',
    'COUNT(A1:A2)',
    'COUNTA(A1:A2)',
    'ISERROR(A1)',
    'ISNUMBER(A1)',
    'AND(A1,TRUE)',
    'CONCAT(A1,"tail")',
    'IFERROR(A1,0)',
    'IFNA(A1,0)',
    'IF(A1,1,0)',
    'IF(A1:A2,1,0)',
    'IFERROR(A1:A2,0)',
    '(A1:A2)+0',
    '-(A1:A2)',
    'LET(values,A1:A2,COUNT(values))',
    'SUM(IF(TRUE,A1:A2,A3:A4))',
    'INDIRECT("A1")+1',
    'SUM(INDIRECT("A1:A2"))',
    'OFFSET(B1,0,-1)+1',
    'SUM(OFFSET(B1,0,-1,2,1))',
  ]) {
    test('unsupported capability survives nested consumption: $formula', () {
      final book = SmlWorkbook();
      final sheet = book.firstSheet;
      _formula(sheet, 'D1', formula, 'authored', type: SmlCellType.string);
      _formula(sheet, 'A1', 'UNMODELED(2)', 41);
      sheet.cellA1('A2').value = 3;
      FormulaDepGraph(book).recalculate();
      expect(sheet.cellA1('D1').value, 'authored');
      expect(sheet.cellA1('D1').type, SmlCellType.string);
      expect(sheet.cellA1('A1').value, 41);
    });
  }

  for (final formula in [
    'COUNT(UNMODELED(2))',
    'ISERROR(UNMODELED(2))',
    'IFERROR(COUNT(UNMODELED(2)),0)',
    'AND(TRUE,UNMODELED(2))',
  ]) {
    test('own nested unsupported expression retains cache: $formula', () {
      final book = SmlWorkbook();
      final cell = _formula(book.firstSheet, 'A1', formula, 71);
      FormulaDepGraph(book).recalculate();
      expect(cell.value, 71);
    });
  }

  test(
    'cross-sheet runtime references read fresh values in their own scope',
    () {
      final book = SmlWorkbook(
        sheets: [
          SmlWorksheet(name: 'Summary', sheetId: 1),
          SmlWorksheet(name: "O'Brien Data", sheetId: 2),
        ],
      );
      final summary = book.firstSheet;
      final data = book.sheets[1];
      _formula(summary, 'A1', 'INDIRECT("\'O\'\'Brien Data\'!A1")', 99);
      _formula(summary, 'A2', "OFFSET('O''Brien Data'!B1,0,-1)", 99);
      _formula(summary, 'A3', "SUM(OFFSET('O''Brien Data'!B1:B2,0,-1))", 99);
      _formula(data, 'A1', '2+3', 71);
      data.cellA1('A2').value = 7;
      final graph = FormulaDepGraph(book)..recalculate();
      expect(graph.circular, isEmpty);
      expect(summary.cellA1('A1').value, 5);
      expect(summary.cellA1('A2').value, 5);
      expect(summary.cellA1('A3').value, 12);

      data.cellA1('A1').formula = 'UNMODELED(2)';
      _formula(summary, 'A1', 'INDIRECT("\'O\'\'Brien Data\'!A1")', 88);
      _formula(summary, 'A2', "OFFSET('O''Brien Data'!B1,0,-1)", 89);
      _formula(summary, 'A3', "SUM('O''Brien Data'!A1:A2)", 90);
      graph.recalculate();
      expect(summary.cellA1('A1').value, 88);
      expect(summary.cellA1('A2').value, 89);
      expect(summary.cellA1('A3').value, 90);
      expect(data.cellA1('A1').value, 5);
    },
  );

  test(
    'OFFSET reads the target and does not evaluate its address argument',
    () {
      final book = SmlWorkbook();
      final sheet = book.firstSheet;
      _formula(sheet, 'A1', 'OFFSET(A1,1,0)', 88);
      sheet.cellA1('A2').value = 6;
      _formula(sheet, 'B1', 'UNMODELED(2)', 71);
      _formula(sheet, 'B2', 'OFFSET(B1,1,0)', 99);
      final graph = FormulaDepGraph(book)..recalculate();
      expect(sheet.cellA1('A1').value, 6);
      expect(sheet.cellA1('B1').value, 71);
      expect(sheet.cellA1('B2').value, '#CIRC!');
      expect(graph.circular, {'Sheet1!B2'});
    },
  );

  for (final dynamicFormula in ['INDIRECT("A1")', 'OFFSET(A2,-1,0)']) {
    test(
      'runtime cycles invalidate all participating caches: $dynamicFormula',
      () {
        final book = SmlWorkbook();
        final sheet = book.firstSheet;
        _formula(sheet, 'A1', 'A2+1', 11);
        _formula(sheet, 'A2', dynamicFormula, 22);
        _formula(sheet, 'A3', 'IFERROR(A1,7)', 33);
        final graph = FormulaDepGraph(book)..recalculate();
        expect(graph.circular, {'Sheet1!A1', 'Sheet1!A2'});
        expect(sheet.cellA1('A1').value, '#CIRC!');
        expect(sheet.cellA1('A2').value, '#CIRC!');
        expect(sheet.cellA1('A1').type, SmlCellType.error);
        expect(sheet.cellA1('A2').type, SmlCellType.error);
        expect(sheet.cellA1('A3').value, 7);
      },
    );
  }

  test('unused dynamic branches cannot manufacture a cycle', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    _formula(sheet, 'A1', 'IF(B1,A2,7)', 99);
    _formula(sheet, 'A2', 'A1+1', 88);
    _formula(sheet, 'B1', '1>2', true);
    final graph = FormulaDepGraph(book)..recalculate();
    expect(graph.circular, isEmpty);
    expect(sheet.cellA1('A1').value, 7);
    expect(sheet.cellA1('A2').value, 8);
    expect(sheet.cellA1('B1').value, false);
  });

  test('ordinary native errors are recalculated and remain handleable', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    _formula(sheet, 'A1', '1/0', 41);
    _formula(sheet, 'B1', 'A1+1', 87);
    _formula(sheet, 'C1', 'IFERROR(A1,7)', 99);
    _formula(sheet, 'D1', 'ISERROR(A1)', false);
    _formula(sheet, 'E1', 'IF(FALSE,UNMODELED(2),8)', 99);
    _formula(sheet, 'F1', 'IFERROR("#REF!",7)', 99);
    _formula(sheet, 'G1', 'INDIRECT(A1)', 99);
    FormulaDepGraph(book).recalculate();
    expect(sheet.cellA1('A1').value, '#DIV/0!');
    expect(sheet.cellA1('B1').value, '#DIV/0!');
    expect(sheet.cellA1('A1').type, SmlCellType.error);
    expect(sheet.cellA1('B1').type, SmlCellType.error);
    expect(sheet.cellA1('C1').value, 7);
    expect(sheet.cellA1('D1').value, true);
    expect(sheet.cellA1('E1').value, 8);
    expect(sheet.cellA1('F1').value, '#REF!');
    expect(sheet.cellA1('F1').type, SmlCellType.string);
    expect(sheet.cellA1('G1').value, '#DIV/0!');
    expect(sheet.cellA1('G1').type, SmlCellType.error);
  });

  test(
    'disabling preservation exposes unsupported results to all dependents',
    () {
      final book = SmlWorkbook();
      final sheet = book.firstSheet;
      _formula(sheet, 'A1', 'UNMODELED(2)', 41);
      _formula(sheet, 'A2', 'A1+1', 87);
      _formula(sheet, 'A3', 'A2+1', null);
      FormulaDepGraph(book).recalculate(keepCachedOnUnsupported: false);
      for (final address in ['A1', 'A2', 'A3']) {
        expect(sheet.cellA1(address).value, '#NAME?');
        expect(sheet.cellA1(address).type, SmlCellType.error);
      }
    },
  );

  test(
    'strict XLSX recalculation retains typed native errors for unparsed formulas',
    () {
      final book = SmlWorkbook();
      final sheet = book.firstSheet;
      const formula = '-Unknown transport operator. Thank you.';
      _formula(sheet, 'A1', formula, '#NAME?', type: SmlCellType.error);
      _formula(sheet, 'A2', formula, '#NAME?', type: SmlCellType.string);
      _formula(sheet, 'A3', 'IFERROR(A1,7)', 41);
      _formula(sheet, 'A4', '1/0', '#NAME?', type: SmlCellType.error);
      final source = SheetSerializer().writeBytes(book, recalculate: false);
      final imported = SheetDeserializer().readBytes(source);
      FormulaDepGraph(imported).recalculate(keepCachedOnUnsupported: false);

      final saved = SheetSerializer().writeBytes(imported, recalculate: false);
      final reopened = SheetDeserializer().readBytes(saved).firstSheet;
      expect(reopened.cellA1('A1').formula, formula);
      expect(reopened.cellA1('A1').type, SmlCellType.error);
      expect(reopened.cellA1('A1').value, '#NAME?');
      expect(reopened.cellA1('A2').value, startsWith('#ERROR!'));
      expect(reopened.cellA1('A3').value, '#NAME?');
      expect(reopened.cellA1('A4').value, '#DIV/0!');
    },
  );

  test('a missing dependent cache receives an explicit unsupported error', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    _formula(sheet, 'A1', 'UNMODELED(2)', 41);
    _formula(sheet, 'A2', 'A1+1', null);
    FormulaDepGraph(book).recalculate();
    expect(sheet.cellA1('A1').value, 41);
    expect(sheet.cellA1('A2').value, '#NAME?');
    expect(sheet.cellA1('A2').type, SmlCellType.error);
  });

  for (final formula in [
    'OFFSET(A1,-1,0)',
    'OFFSET(A1,0,-1)',
    'OFFSET(A1,0,0,0,1)',
    'OFFSET(Missing!A1,0,0)',
    'INDIRECT("Missing!A1")',
    'INDIRECT("A0")',
    'INDIRECT("XFE1")',
    'INDIRECT("A1+2")',
  ]) {
    test('invalid dynamic target is a genuine reference error: $formula', () {
      final book = SmlWorkbook();
      final cell = _formula(book.firstSheet, 'B1', formula, 41);
      FormulaDepGraph(book).recalculate();
      expect(cell.value, '#REF!');
      expect(cell.type, SmlCellType.error);
    });
  }

  for (final formula in [
    'INDIRECT("R2C1",FALSE)',
    'INDIRECT("[1]Data!B2")',
    'INDIRECT("Table1[Amount]")',
  ]) {
    test(
      'unsupported dynamic reference preserves dependent caches: $formula',
      () {
        final book = SmlWorkbook();
        final sheet = book.firstSheet;
        _formula(sheet, 'A1', formula, 41);
        _formula(sheet, 'A2', 'A1+1', 87);
        FormulaDepGraph(book).recalculate();
        expect(sheet.cellA1('A1').value, 41);
        expect(sheet.cellA1('A2').value, 87);
      },
    );
  }

  test(
    'imported scalar cache types survive three direct/isolate saves',
    () async {
      final package = OpcPackage.openBytes(
        File(
          'test/fixtures/fidelity/sheet-rename-native.xlsx',
        ).readAsBytesSync(),
      );
      const worksheet = '/xl/worksheets/sheet2.xml';
      // Independently authored native values intentionally disagree with a
      // calculation using A1's stale 41. Expected caches are never derived from
      // the serializer under test.
      package.getPart(worksheet)!.writeText('''
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetData>
    <row r="1"><c r="A1"><f>UNMODELED(2)</f><v>41</v></c></row>
    <row r="2"><c r="A2"><f>A1*2</f><v>87</v></c></row>
    <row r="3"><c r="A3" t="b"><f>A1&gt;0</f><v>0</v></c></row>
    <row r="4"><c r="A4" t="str"><f>A1&amp;"text"</f><v>0007</v></c></row>
    <row r="5"><c r="A5" t="e"><f>A1+1</f><v>#N/A</v></c></row>
    <row r="6"><c r="A6" t="str"><f>A1&amp;"error"</f><v>#REF!</v></c></row>
    <row r="7"><c r="A7" t="str"><f>A1&amp;"empty"</f><v></v></c></row>
    <row r="8"><c r="A8"><f>A2+1</f><v>101</v></c></row>
  </sheetData>
</worksheet>''');
      var book = SheetDeserializer().read(package);
      final expected = <String, (String?, String, String)>{
        'A1': (null, '41', 'UNMODELED(2)'),
        'A2': (null, '87', 'A1*2'),
        'A3': ('b', '0', 'A1>0'),
        'A4': ('str', '0007', 'A1&"text"'),
        'A5': ('e', '#N/A', 'A1+1'),
        'A6': ('str', '#REF!', 'A1&"error"'),
        'A7': ('str', '', 'A1&"empty"'),
        'A8': (null, '101', 'A2+1'),
      };
      for (var cycle = 0; cycle < 3; cycle++) {
        final bytes = cycle == 1
            ? await OfficeIsolateSave.workbook(book)
            : SheetSerializer().writeBytes(book);
        final saved = OpcPackage.openBytes(bytes);
        final root = XmlDocument.parse(
          saved.getPart(worksheet)!.readText(),
        ).root!;
        final cells = root
            .firstChild('sheetData')!
            .childrenNamed('row')
            .expand((row) => row.childrenNamed('c'));
        for (final entry in expected.entries) {
          final cell = cells.singleWhere(
            (cell) => cell.getAttribute('r') == entry.key,
          );
          final (type, value, formula) = entry.value;
          expect(
            cell.firstChild('f')!.text,
            formula,
            reason: '${entry.key} cycle $cycle',
          );
          expect(
            cell.getAttribute('t'),
            type,
            reason: '${entry.key} cycle $cycle',
          );
          final savedValue = cell.firstChild('v')!.text;
          expect(
            type == null ? double.parse(savedValue) : savedValue,
            type == null ? double.parse(value) : value,
            reason: '${entry.key} cycle $cycle',
          );
        }
        book = SheetDeserializer().read(saved);
      }
    },
  );
}
