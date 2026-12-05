import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  test('a no-edit save keeps native formula caches', () async {
    final book = SmlWorkbook(
      sheets: [SmlWorksheet(name: 'Sheet1', sheetId: 1)],
    );
    final sheet = book.firstSheet;
    sheet.cellA1('A1').value = '8.880,00 EUR';
    final cached = sheet.cellA1('B1')
      ..formula =
          '=NUMBERVALUE(SUBSTITUTE(SUBSTITUTE(A1," ",""),"EUR",""),",",".")'
      ..value = 8700
      ..type = SmlCellType.formula;
    expect(cached.formula, isNotNull);

    final preserved = await OfficeIsolateSave.workbook(
      book,
      recalculate: false,
    );
    final reopened = SheetDeserializer().readBytes(preserved);
    final cell = reopened.firstSheet.cellA1('B1');
    expect(cell.formula, contains('NUMBERVALUE'));
    expect(cell.value, 8700);

    // Recalculation remains available for edited workbooks, and it is the
    // caller's explicit choice rather than a side effect of saving.
    final recalculated = await OfficeIsolateSave.workbook(
      book,
      recalculate: true,
    );
    final recalculatedCell = SheetDeserializer()
        .readBytes(recalculated)
        .firstSheet
        .cellA1('B1');
    expect(recalculatedCell.value, 8880);
  });

  test('unchanged single-cell array formulas keep native attributes', () async {
    const uri = '/xl/worksheets/sheet1.xml';
    const metadata = '/xl/metadata.xml';
    final book = SmlWorkbook();
    book.firstSheet.cellA1('A1')
      ..formula = 'SQRT(4)'
      ..value = 2;
    book.firstSheet.cellA1('B1')
      ..formula = 'SUM(A1)'
      ..value = 2;
    final package = SheetSerializer().write(book, recalculate: false);
    final worksheet = package.getPart(uri)!;
    worksheet.writeText(
      worksheet.readText().replaceFirst(
        '<c r="A1"><f>',
        '<c r="A1" cm="1"><f t="array" ref="A1" aca="1" ca="0">',
      ),
    );
    const metadataXml =
        '''
<metadata xmlns="${OfficeNamespaces.x}" xmlns:xda="http://schemas.microsoft.com/office/spreadsheetml/2017/dynamicarray">
  <metadataTypes count="1"><metadataType name="XLDAPR" minSupportedVersion="120000" cellMeta="1"/></metadataTypes>
  <futureMetadata name="XLDAPR" count="1"><bk><extLst>
    <ext uri="{bdbb8cdc-fa1e-496e-a857-3c3f30c029c3}"><xda:dynamicArrayProperties fDynamic="1"/></ext>
  </extLst></bk></futureMetadata>
  <cellMetadata count="1"><bk><rc t="1" v="0"/></bk></cellMetadata>
</metadata>''';
    package
        .createPart(
          metadata,
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheetMetadata+xml',
          [],
        )
        .writeText(metadataXml);
    package
        .relationshipsFor('/xl/workbook.xml')
        .add(
          type: '${OfficeNamespaces.r}/sheetMetadata',
          target: 'metadata.xml',
        );

    final imported = SheetDeserializer().read(package);
    imported.firstSheet.cellA1('B1').value = 10;
    Future<OpcPackage> save() async => OpcPackage.openBytes(
      await OfficeIsolateSave.workbook(imported, recalculate: false),
    );

    final saved = await save();
    expect(
      saved.getPart(uri)!.readText(),
      contains(
        '<c r="A1" cm="1"><f t="array" ref="A1" aca="1" ca="0">SQRT(4)</f>',
      ),
    );
    expect(saved.getPart(metadata)!.readText(), metadataXml);
    final reopened = SheetDeserializer().read(saved).firstSheet;
    expect(reopened.cellA1('A1').value, 2);
    expect(reopened.cellA1('B1').value, 10);

    imported.firstSheet.cellA1('A1').formula = 'SQRT(9)';
    final edited = await save();
    expect(
      edited.getPart(uri)!.readText(),
      contains('<c r="A1"><f>SQRT(9)</f>'),
    );
    expect(edited.getPart(uri)!.readText(), isNot(contains('cm="1"')));
  });

  test('saving retains opaque formula text and its cache', () {
    final book = SmlWorkbook();
    const formula = 'TEXTBEFORE(1E+,",")';
    book.firstSheet.cellA1('A1')
      ..formula = formula
      ..value = 37;
    final saved = SheetSerializer().writeBytes(book, recalculate: false);
    final reopened = SheetDeserializer()
        .readBytes(saved)
        .firstSheet
        .cellA1('A1');
    expect(reopened.formula, formula);
    expect(reopened.value, 37);
  });

  test('cached formula strings round-trip spreadsheet escapes', () {
    const text = 'left\r\nright\u0001_x000D_😀';
    final book = SmlWorkbook();
    book.firstSheet.cellA1('A1')
      ..formula = 'UNSUPPORTED()'
      ..value = text;
    final saved = SheetSerializer().writeBytes(book, recalculate: false);
    final xml = OpcPackage.openBytes(
      saved,
    ).getPart('/xl/worksheets/sheet1.xml')!.readText();
    expect(xml, contains('left_x000D_\nright_x0001__x005F_x000D_😀'));
    expect(
      SheetDeserializer().readBytes(saved).firstSheet.cellA1('A1').value,
      text,
    );
  });

  test('frozenSplit panes retain the legacy anchor fallback', () async {
    final book = SmlWorkbook(
      sheets: [SmlWorksheet(name: 'Sheet1', sheetId: 1)],
    );
    book.firstSheet
      ..freezeCols = 36
      ..freezeRows = 1
      ..cellA1('AK2').value = 'anchor';
    final saved = await OfficeIsolateSave.workbook(book);
    final xml = OpcPackage.openBytes(
      saved,
    ).getPart('/xl/worksheets/sheet1.xml')!.readText();
    expect(xml, contains('topLeftCell="AK2"'));

    // Excel writes xSplit="1" beside topLeftCell="AK2" when many narrow
    // columns fit in the frozen area; the anchor must still win on import.
    final excelStyle = xml
        .replaceFirst('xSplit="36"', 'xSplit="1"')
        .replaceFirst('state="frozen"', 'state="frozenSplit"');
    expect(excelStyle, isNot(xml));
    final package = OpcPackage.openBytes(saved);
    package.getPart('/xl/worksheets/sheet1.xml')!.writeText(excelStyle);
    final reopened = SheetDeserializer().read(package);
    expect(reopened.firstSheet.freezeCols, 36);
    expect(reopened.firstSheet.freezeRows, 1);

    final again = await OfficeIsolateSave.workbook(reopened);
    final reparsed = OpcPackage.openBytes(
      again,
    ).getPart('/xl/worksheets/sheet1.xml')!.readText();
    expect(reparsed, contains('topLeftCell="AK2"'));
  });

  test('round-trips the frozen split independently of pane scroll', () async {
    const uri = '/xl/worksheets/sheet1.xml';
    final book = SmlWorkbook();
    book.firstSheet
      ..freezeRows = 2
      ..freezeCols = 1
      ..viewSelection = const SmlCellRef(6, 139);
    final serializer = SheetSerializer();
    final source = serializer.write(book);
    final part = source.getPart(uri)!;
    part.writeText(
      part
          .readText()
          .replaceFirst('ySplit="2"', 'ySplit="2.0"')
          .replaceFirst('topLeftCell="B3"', 'topLeftCell="E134"'),
    );
    final imported = SheetDeserializer().read(source).firstSheet;
    expect(imported.freezeRows, 2);
    expect(imported.freezeCols, 1);
    expect(imported.frozenPaneTopLeft?.a1, 'E134');
    expect(imported.viewSelection?.a1, 'G140');

    final saved = await OfficeIsolateSave.workbook(
      SheetDeserializer().read(source),
    );
    final reopened = SheetDeserializer().readBytes(saved).firstSheet;
    expect(reopened.freezeRows, 2);
    expect(reopened.freezeCols, 1);
    expect(reopened.frozenPaneTopLeft?.a1, 'E134');
    expect(reopened.viewSelection?.a1, 'G140');
  });

  test(
    'preserves a 409.6-point automatic row height across XLSX saves',
    () async {
      const uri = '/xl/worksheets/sheet1.xml';
      final writer = SheetSerializer();
      final initial = SmlWorkbook();
      initial.firstSheet.cellA1('A61').value = 'Wrapped text';
      final source = writer.write(initial);
      final part = source.getPart(uri)!;
      part.writeText(
        part.readText().replaceFirst('<row r="61"', '<row r="61" ht="409.6"'),
      );
      var book = SheetDeserializer().read(source);
      final height = SmlWorksheet.rowHeightFromExcel(409.6);
      for (var cycle = 0; cycle < 3; cycle++) {
        expect(book.firstSheet.rowHeightAt(60), closeTo(height, 1e-9));
        expect(book.firstSheet.hasImportedAutomaticRowHeight(60), isTrue);
        book = SheetDeserializer().readBytes(
          await OfficeIsolateSave.workbook(book),
        );
      }
      expect(book.firstSheet.rowHeightAt(60), closeTo(height, 1e-9));
      expect(book.firstSheet.hasImportedAutomaticRowHeight(60), isTrue);
    },
  );

  test(
    'retains authored row-height spelling through saves and edits',
    () async {
      const uri = '/xl/worksheets/sheet1.xml';
      final initial = SmlWorkbook();
      initial.firstSheet.cellA1('A2').value = 'Manual';
      initial.firstSheet.cellA1('A4').value = 'Automatic';
      final source = SheetSerializer().write(initial);
      final part = source.getPart(uri)!;
      part.writeText(
        part
            .readText()
            .replaceFirst(
              '<row r="2">',
              '<row r="2" ht="24.9" customHeight="1">',
            )
            .replaceFirst('<row r="4">', '<row r="4" ht="24.900">'),
      );
      final book = await OfficeIsolateOpen.workbook(source.save());
      final sheet = book.firstSheet;

      Future<List<(String?, String?, String?)>> savedHeights() async {
        final saved = OpcPackage.openBytes(
          await OfficeIsolateSave.workbook(book),
        );
        final rows = XmlDocument.parse(
          saved.getPart(uri)!.readText(),
        ).root!.firstChild('sheetData')!.childrenNamed('row');
        return [
          for (final row in rows)
            (
              row.getAttribute('r'),
              row.getAttribute('ht'),
              row.getAttribute('customHeight'),
            ),
        ];
      }

      expect(await savedHeights(), [('2', '24.9', '1'), ('4', '24.900', null)]);
      final original = sheet.captureRowHeight(3);
      sheet.setRowHeight(3, 48);
      expect(await savedHeights(), [('2', '24.9', '1'), ('4', '36.0', '1')]);

      final resized = {
        for (final row in sheet.rowHeights.keys)
          row: sheet.captureRowHeight(row),
      };
      final authored = sheet.captureAuthoredRowHeights();
      sheet.insertRows(0);
      expect(await savedHeights(), [('3', '24.9', '1'), ('5', '36.0', '1')]);
      sheet.deleteRows(0);
      sheet.restoreRowHeights(resized, authoredAttributes: authored);
      sheet.restoreRowHeight(3, original);
      expect(await savedHeights(), [('2', '24.9', '1'), ('4', '24.900', null)]);
    },
  );

  test('absent, empty and space-only formula caches stay distinct', () {
    final book = SmlWorkbook();
    book.firstSheet.cellA1('A1')
      ..formula = '1+2'
      ..type = SmlCellType.formula;
    book.firstSheet.cellA1('A2')
      ..formula = 'IF(TRUE,"","value")'
      ..type = SmlCellType.string
      ..value = '';
    book.firstSheet.cellA1('A3')
      ..formula = 'IF(TRUE," ","value")'
      ..type = SmlCellType.string
      ..value = ' ';
    final saved = SheetSerializer().writeBytes(book, recalculate: false);
    final reopened = SheetDeserializer().readBytes(saved);
    expect(reopened.firstSheet.cellA1('A1').value, isNull);
    expect(reopened.firstSheet.cellA1('A2').value, isEmpty);
    expect(reopened.firstSheet.cellA1('A3').value, ' ');
  });

  test('page setup and print options round-trip', () async {
    final book = SmlWorkbook(
      sheets: [
        SmlWorksheet(name: 'Sheet1', sheetId: 1)
          ..pageSetup = SmlPageSetup(
            orientation: SmlPageOrientation.landscape,
            marginLeftIn: 0.5,
            marginRightIn: 0.6,
            marginTopIn: 0.7,
            marginBottomIn: 0.8,
            headerMarginIn: 0.2,
            footerMarginIn: 0.25,
            scale: 85,
            fitToWidth: 2,
            fitToHeight: 0,
            printGridlines: true,
            printHeadings: true,
            centerHorizontally: true,
            firstPageNumber: 3,
            useFirstPageNumber: true,
            blackAndWhite: true,
            draft: true,
          ),
      ],
    );
    final saved = await OfficeIsolateSave.workbook(book);
    final xml = OpcPackage.openBytes(
      saved,
    ).getPart('/xl/worksheets/sheet1.xml')!.readText();
    expect(xml, contains('<pageMargins'));
    expect(xml, contains('<pageSetup'));
    expect(xml, contains('orientation="landscape"'));
    expect(xml, contains('fitToWidth="2"'));
    expect(xml, contains('fitToHeight="0"'));
    final reopened = SheetDeserializer().readBytes(saved).firstSheet.pageSetup!;
    expect(reopened.orientation, SmlPageOrientation.landscape);
    expect(reopened.marginLeftIn, closeTo(0.5, 0.0001));
    expect(reopened.marginRightIn, closeTo(0.6, 0.0001));
    expect(reopened.marginTopIn, closeTo(0.7, 0.0001));
    expect(reopened.marginBottomIn, closeTo(0.8, 0.0001));
    expect(reopened.headerMarginIn, closeTo(0.2, 0.0001));
    expect(reopened.footerMarginIn, closeTo(0.25, 0.0001));
    expect(reopened.scale, 85);
    expect(reopened.fitToWidth, 2);
    expect(reopened.fitToHeight, 0);
    expect(reopened.printGridlines, isTrue);
    expect(reopened.printHeadings, isTrue);
    expect(reopened.centerHorizontally, isTrue);
    expect(reopened.firstPageNumber, 3);
    expect(reopened.useFirstPageNumber, isTrue);
    expect(reopened.blackAndWhite, isTrue);
    expect(reopened.draft, isTrue);
  });

  test('calendar-relative conditional rules round-trip', () async {
    final book = SmlWorkbook(
      sheets: [SmlWorksheet(name: 'Sheet1', sheetId: 1)],
    );
    book.firstSheet.cellA1('A1').value = 1;
    book.firstSheet.conditionalFormats.add(
      SmlConditionalRule(
        range: SmlRange.parse('A1'),
        kind: SmlConditionalKind.timePeriod,
        formula: 'last7Days',
        fillRgb: 'FF0000',
      ),
    );
    final saved = await OfficeIsolateSave.workbook(book);
    final xml = OpcPackage.openBytes(
      saved,
    ).getPart('/xl/worksheets/sheet1.xml')!.readText();
    expect(xml, contains('type="timePeriod"'));
    expect(xml, contains('timePeriod="last7Days"'));
    final rule = SheetDeserializer()
        .readBytes(saved)
        .firstSheet
        .conditionalFormats
        .single;
    expect(rule.kind, SmlConditionalKind.timePeriod);
    expect(rule.formula, 'last7Days');
  });

  test('icon-set conditional rules round-trip', () async {
    final book = SmlWorkbook(
      sheets: [SmlWorksheet(name: 'Sheet1', sheetId: 1)],
    );
    final sheet = book.firstSheet;
    for (var row = 0; row < 3; row++) {
      sheet.cellA1('A${row + 1}').value = row + 1;
    }
    sheet.conditionalFormats.add(
      SmlConditionalRule(
        range: SmlRange.parse('A1:A3'),
        kind: SmlConditionalKind.iconSet,
        iconSetType: '3TrafficLights1',
        colorScaleStops: const [
          SmlColorScaleStop(type: 'number', value: 1, colorRgb: '638EC6'),
          SmlColorScaleStop(type: 'number', value: 2, colorRgb: '638EC6'),
          SmlColorScaleStop(type: 'number', value: 3, colorRgb: '638EC6'),
        ],
      ),
    );
    final saved = await OfficeIsolateSave.workbook(book);
    final xml = OpcPackage.openBytes(
      saved,
    ).getPart('/xl/worksheets/sheet1.xml')!.readText();
    expect(xml, contains('type="iconSet"'));
    final reopened = SheetDeserializer().readBytes(saved).firstSheet;
    final rule = reopened.conditionalFormats.single;
    expect(rule.kind, SmlConditionalKind.iconSet);
    expect(rule.iconSetType, '3TrafficLights1');
    expect(rule.colorScaleStops.length, 3);
  });

  test('data-bar conditional rules round-trip', () async {
    final book = SmlWorkbook(
      sheets: [SmlWorksheet(name: 'Sheet1', sheetId: 1)],
    );
    final sheet = book.firstSheet;
    for (var row = 0; row < 3; row++) {
      sheet.cellA1('A${row + 1}').value = row + 1;
    }
    sheet.conditionalFormats.add(
      SmlConditionalRule(
        range: SmlRange.parse('A1:A3'),
        kind: SmlConditionalKind.dataBar,
        dataBarColor: 'FF0000',
        colorScaleStops: const [
          SmlColorScaleStop(type: 'min', colorRgb: 'FF0000'),
          SmlColorScaleStop(type: 'max', colorRgb: 'FF0000'),
        ],
      ),
    );
    final saved = await OfficeIsolateSave.workbook(book);
    final xml = OpcPackage.openBytes(
      saved,
    ).getPart('/xl/worksheets/sheet1.xml')!.readText();
    expect(xml, contains('type="dataBar"'));
    final reopened = SheetDeserializer().readBytes(saved).firstSheet;
    final rule = reopened.conditionalFormats.single;
    expect(rule.kind, SmlConditionalKind.dataBar);
    expect(rule.dataBarColor, 'FF0000');
  });

  test('color-scale conditional rules round-trip', () async {
    final book = SmlWorkbook(
      sheets: [SmlWorksheet(name: 'Sheet1', sheetId: 1)],
    );
    final sheet = book.firstSheet;
    for (var row = 0; row < 3; row++) {
      sheet.cellA1('A${row + 1}').value = row + 1;
    }
    sheet.conditionalFormats.add(
      SmlConditionalRule(
        range: SmlRange.parse('A1:A3'),
        kind: SmlConditionalKind.colorScale,
        colorScaleStops: const [
          SmlColorScaleStop(type: 'min', colorRgb: 'FF0000'),
          SmlColorScaleStop(type: 'max', colorRgb: '00FF00'),
        ],
      ),
    );
    final saved = await OfficeIsolateSave.workbook(book);
    final xml = OpcPackage.openBytes(
      saved,
    ).getPart('/xl/worksheets/sheet1.xml')!.readText();
    expect(xml, contains('type="colorScale"'));
    final reopened = SheetDeserializer().readBytes(saved).firstSheet;
    final rule = reopened.conditionalFormats.single;
    expect(rule.kind, SmlConditionalKind.colorScale);
    expect(rule.colorScaleStops.length, 2);
    expect(rule.colorScaleStops.first.colorRgb, 'FF0000');
    expect(rule.colorScaleStops.last.colorRgb, '00FF00');
  });

  test('top, bottom and average conditional rules round-trip', () async {
    final book = SmlWorkbook(
      sheets: [SmlWorksheet(name: 'Sheet1', sheetId: 1)],
    );
    final sheet = book.firstSheet;
    for (var row = 0; row < 5; row++) {
      sheet.cellA1('A${row + 1}').value = row + 1;
    }
    sheet.conditionalFormats.addAll([
      SmlConditionalRule(
        range: SmlRange.parse('A1:A5'),
        kind: SmlConditionalKind.top,
        rank: 3,
        fillRgb: '00FF00',
      ),
      SmlConditionalRule(
        range: SmlRange.parse('A1:A5'),
        kind: SmlConditionalKind.bottomPercent,
        rank: 20,
        fillRgb: 'FF0000',
      ),
      SmlConditionalRule(
        range: SmlRange.parse('A1:A5'),
        kind: SmlConditionalKind.belowAverage,
        fillRgb: '0000FF',
      ),
    ]);
    final saved = await OfficeIsolateSave.workbook(book);
    final xml = OpcPackage.openBytes(
      saved,
    ).getPart('/xl/worksheets/sheet1.xml')!.readText();
    expect(xml, contains('type="top10"'));
    expect(xml, contains('bottom="1"'));
    expect(xml, contains('aboveAverage="0"'));
    final reopened = SheetDeserializer().readBytes(saved).firstSheet;
    expect(reopened.conditionalFormats[0].kind, SmlConditionalKind.top);
    expect(reopened.conditionalFormats[0].rank, 3);
    expect(reopened.conditionalFormats[0].fillRgb, '00FF00');
    expect(
      reopened.conditionalFormats[1].kind,
      SmlConditionalKind.bottomPercent,
    );
    expect(reopened.conditionalFormats[1].rank, 20);
    expect(reopened.conditionalFormats[1].fillRgb, 'FF0000');
    expect(
      reopened.conditionalFormats[2].kind,
      SmlConditionalKind.belowAverage,
    );
    expect(reopened.conditionalFormats[2].fillRgb, '0000FF');
  });
}
