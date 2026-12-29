import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

SmlWorkbook _book() {
  final book = SmlWorkbook(styles: SmlStyleSheet());
  for (final name in ['Data', 'Tax rates', 'Sum']) {
    book.sheets.add(SmlWorksheet(name: name, sheetId: book.sheets.length + 1));
  }
  book.sheets.removeAt(0);
  final [data, rates, sum] = book.sheets;
  data
    ..cellA1('A1').value = 'Secret'
    ..cellA1('A2').value = 3
    ..comments.add(SmlComment(ref: SmlCellRef.parse('A1'), text: 'hidden note'))
    ..drawings.add(
      SmlDrawing(
        visual: OfficeVisual(
          kind: OfficeVisualKind.picture,
          title: 'x',
          imageBytes: PngBytes.studioCard(),
        ),
      ),
    );
  rates.cellA1('A1').value = 2;
  sum
    ..cellA1('A1').formula = "Data!A2*'Tax rates'!A1"
    ..cellA1('A2').formula = 'A1+Rate'
    ..cellA1('A3').formula = 'SUM(Items[Price])&"Items"'
    ..validations.add(
      SmlDataValidation(
        range: SmlRange.parse('B1:B2'),
        kind: SmlValidationKind.list,
        formula1: 'Data!A1:A2',
      ),
    )
    ..drawings.add(
      SmlDrawing(
        visual: OfficeVisual(
          kind: OfficeVisualKind.chartBar,
          title: 'Chart',
          points: [ChartPoint(label: 'a', value: 3)],
        ),
        sourceSheetName: 'Data',
        sourceFromA1: 'A1',
        sourceToA1: 'A2',
      ),
    );
  data.tables.add(SmlTable(name: 'Items', range: SmlRange.parse('A1:A2')));
  book.namedRanges.addAll([
    SmlNamedRange(
      name: 'Rate',
      sheetName: 'Tax rates',
      range: SmlRange.parse('A1:A1'),
      localSheetId: 2,
    ),
    SmlNamedRange(
      name: 'Own',
      sheetName: 'Data',
      range: SmlRange.parse('A1:A1'),
      localSheetId: 0,
    ),
  ]);
  FormulaEvaluator.recalculate(book);
  return book;
}

List<String> _names(SmlWorkbook book) => [
  for (final sheet in book.sheets) sheet.name,
];

void main() {
  test('the numbers of names follow their sheets', () {
    final book = _book();
    final sum = book.sheets.last;
    final edit = SmlSheetsEdit.move(book, sum, 0)..apply();
    expect(_names(book), ['Sum', 'Data', 'Tax rates']);
    expect(book.namedRanges.map((name) => name.localSheetId), [0, 1]);
    FormulaEvaluator.recalculate(book);
    expect(sum.cellA1('A2').value, 8);
    edit.undo();
    expect(_names(book), ['Data', 'Tax rates', 'Sum']);
    expect(book.namedRanges.map((name) => name.localSheetId), [2, 0]);
    edit.apply();
    expect(_names(book), ['Sum', 'Data', 'Tax rates']);
  });

  test('a deleted sheet leaves #REF!, and undo brings it back', () {
    final book = _book();
    final sum = book.sheets.last;
    final before = book.definedNameState();
    final edit = SmlSheetsEdit.delete(book, book.sheets.first)..apply();
    FormulaEvaluator.recalculate(book);
    expect(_names(book), ['Tax rates', 'Sum']);
    expect(sum.cellA1('A1').formula, "#REF!*'Tax rates'!A1");
    expect(sum.cellA1('A1').value, '#REF!');
    expect(sum.cellA1('A3').formula, 'SUM(#REF!)&"Items"');
    expect(sum.validations.single.formula1, '#REF!');
    expect(sum.drawings.single.sourceFromA1, isNull);
    expect(book.namedRanges.single.localSheetId, 1);

    edit.undo();
    FormulaEvaluator.recalculate(book);
    expect(_names(book), ['Data', 'Tax rates', 'Sum']);
    expect(sum.cellA1('A1').formula, "Data!A2*'Tax rates'!A1");
    expect(sum.cellA1('A1').value, 6);
    expect(sum.cellA1('A3').formula, 'SUM(Items[Price])&"Items"');
    expect(sum.validations.single.formula1, 'Data!A1:A2');
    expect(sum.drawings.single.sourceFromA1, 'A1');
    expect(book.definedNameState(), before);
  });

  test('the last sheet that can be seen stays', () {
    final book = _book();
    book.sheets[0].hidden = true;
    book.sheets[1].hidden = true;
    expect(
      () => SmlSheetsEdit.delete(book, book.sheets[2]),
      throwsArgumentError,
    );
    SmlSheetsEdit.delete(book, book.sheets[0]).apply();
    expect(_names(book), ['Tax rates', 'Sum']);
  });

  test('nothing of a deleted sheet is saved, unless it comes back', () {
    final bytes = SheetSerializer().writeBytes(_book());
    final book = SheetDeserializer().readBytes(bytes);
    Iterable<String> parts(Uint8List file) => ZipReader.fromBytes(
      file,
    ).fileNames.where((name) => !name.endsWith('sharedStrings.xml'));
    String all(Uint8List file) {
      final zip = ZipReader.fromBytes(file);
      return [
        for (final name in zip.fileNames)
          if (name.endsWith('.xml') || name.endsWith('.rels'))
            String.fromCharCodes(zip.read(name)),
      ].join();
    }

    expect(all(bytes), allOf(contains('Secret'), contains('hidden note')));
    final edit = SmlSheetsEdit.delete(book, book.sheets.first)..apply();
    final without = SheetSerializer().writeBytes(book);
    expect(
      all(without),
      isNot(anyOf(contains('Secret'), contains('hidden note'))),
    );
    expect(parts(without).where((name) => name.contains('media')), isEmpty);
    final types = String.fromCharCodes(
      ZipReader.fromBytes(without).read('[Content_Types].xml'),
    );
    final names = ZipReader.fromBytes(without).fileNames.toSet();
    for (final match in RegExp('PartName="/([^"]+)"').allMatches(types)) {
      expect(names, contains(match[1]));
    }
    expect(_names(SheetDeserializer().readBytes(without)), [
      'Tax rates',
      'Sum',
    ]);

    // Undoing works after saving as well.
    edit.undo();
    final again = SheetSerializer().writeBytes(book);
    expect(parts(again).toSet(), parts(bytes).toSet());
    final back = SheetDeserializer().readBytes(again);
    expect(_names(back), ['Data', 'Tax rates', 'Sum']);
    expect(back.sheets.first.comments.single.text, 'hidden note');
    expect(back.sheets.first.drawings.single.visual.imageBytes, isNotNull);
  });

  test('a copy has all that its sheet has', () {
    final book = _book();
    final sum = book.sheets.last
      ..protection = SmlSheetProtection(nativeAttributes: {'sort': '0'})
      ..pageSetup = SmlPageSetup(scale: 80)
      ..autoFilter = SmlAutoFilter(
        range: SmlRange.parse('A1:B3'),
        hiddenValues: {
          0: {'8'},
        },
      )
      ..tabColorRgb = 'FF0000'
      ..importManualPageBreak(2, rows: true)
      ..sparklines.add(
        SmlSparkline(
          source: SmlRange.parse('A1:A3'),
          anchor: SmlCellRef.parse('C1'),
        ),
      )
      ..tables.add(SmlTable(name: 'Own', range: SmlRange.parse('D1:E2')));
    expect(SmlSheets.copyName(book, sum), 'Sum (2)');
    final copy = SmlSheets.copy(book, sum, 'Sum (2)');
    SmlSheetsEdit.insert(
      book,
      copy,
      3,
      localNames: SmlSheets.copyLocalNames(book, sum, copy),
    ).apply();
    FormulaEvaluator.recalculate(book);
    // The name is one that only the sheet had.
    expect(copy.cellA1('A2').value, sum.cellA1('A2').value);
    expect(book.sheets.map((sheet) => sheet.sheetId).toSet(), hasLength(4));
    expect(copy.tables.single.name, isNot('Own'));
    copy.cellA1('A1').value = 'changed';
    copy.drawings.single.visual.title = 'changed';
    expect(sum.cellA1('A1').formula, isNotNull);
    expect(sum.drawings.single.visual.title, 'Chart');

    final read = SheetDeserializer()
        .readBytes(SheetSerializer().writeBytes(book))
        .sheets
        .last;
    expect(read.protection!.nativeAttributes['sort'], '0');
    expect(read.pageSetup!.scale, 80);
    expect(read.autoFilter!.hiddenIn(read, 0), {'8'});
    expect(read.tabColorRgb, 'FF0000');
    expect(read.importedRowPageBreaks, [2]);
    expect(read.drawings.single.sourceSheetName, 'Data');
    expect(read.validations, hasLength(1));
  });

  test('new names are free and like the ones that are there', () {
    final book = SmlWorkbook();
    expect(SmlSheets.newName(book), 'Sheet2');
    book.sheets.add(SmlWorksheet(name: 'sheet3', sheetId: 3));
    expect(SmlSheets.newName(book, base: 'Tabelle'), 'Sheet4');
    book.sheets.removeAt(0);
    expect(SmlSheets.newName(book, base: 'Tabelle'), 'Tabelle2');
    final long = SmlWorksheet(name: 'x' * 31, sheetId: 4);
    book.sheets.add(long);
    expect(SmlSheets.copyName(book, long), '${'x' * 27} (2)');
    expect(SmlSheets.isFreeName(book, 'SHEET3'), isFalse);
    expect(
      SmlSheets.isFreeName(book, 'SHEET3', except: book.sheets.first),
      isTrue,
    );
    expect(SmlSheets.isFreeName(book, 'a/b'), isFalse);
  });

  test('the sheet that a file opens with is one that it has', () {
    final package = SheetSerializer().write(_book());
    final part = package.getPart('/xl/workbook.xml')!;
    part.writeText(
      part.readText().replaceFirst(
        '<sheets>',
        '<bookViews><workbookView firstSheet="2" activeTab="2"/></bookViews><sheets>',
      ),
    );
    SmlWorkbook open() => SheetDeserializer().readBytes(package.save());
    int? active(SmlWorkbook book) => SheetDeserializer()
        .readBytes(SheetSerializer().writeBytes(book))
        .importedActiveSheetIndex;
    expect(active(open()), 2);
    final shorter = open();
    SmlSheetsEdit.delete(shorter, shorter.sheets[2]).apply();
    expect(active(shorter), 1);
    final moved = open();
    SmlSheetsEdit.move(moved, moved.sheets[2], 0).apply();
    expect(active(moved), 0);
  });

  test('the color of a tab and fitting the pages can change in a file', () {
    final package = SheetSerializer().write(SmlWorkbook());
    final part = package.getPart('/xl/worksheets/sheet1.xml')!;
    final plain = part.readText();
    SmlWorksheet open(String properties) {
      part.writeText(
        plain.replaceFirstMapped(
          RegExp('<worksheet[^>]*>'),
          (tag) => '${tag[0]}$properties',
        ),
      );
      return SheetDeserializer().readBytes(package.save()).firstSheet;
    }

    SmlWorksheet save(String properties, void Function(SmlWorksheet) change) {
      open(properties);
      final book = SheetDeserializer().readBytes(package.save());
      change(book.firstSheet);
      return SheetDeserializer()
          .readBytes(SheetSerializer().writeBytes(book))
          .firstSheet;
    }

    const file =
        '<sheetPr codeName="Own"><tabColor indexed="10"/><outlinePr summaryBelow="0"/></sheetPr>';
    expect(open(file).tabColorRgb, 'FF0000');
    expect(save(file, (_) {}).tabColorRgb, 'FF0000');
    final changed = save(
      file,
      (sheet) => sheet
        ..tabColorRgb = '0070C0'
        ..pageSetup = SmlPageSetup(fitToPage: true),
    );
    expect(changed.tabColorRgb, '0070C0');
    expect(changed.pageSetup!.fitToPage, isTrue);
    expect(save(file, (sheet) => sheet.tabColorRgb = null).tabColorRgb, isNull);
  });
}
