import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

OpcPackage _nativePackage() => OpcPackage.openBytes(
  File('test/fixtures/fidelity/native.xlsx').readAsBytesSync(),
);

Iterable<XmlElement> _descendants(XmlElement root, String name) sync* {
  for (final child in root.childElements) {
    if (child.localName == name) yield child;
    yield* _descendants(child, name);
  }
}

void _assertDrawingSchema(OpcPackage package) {
  final rels = package.relationshipsFor('/xl/worksheets/sheet1.xml');
  final drawing = rels.byType(RelationshipTypes.drawing).single;
  final part = package.getPart(rels.resolve(drawing))!;
  final xml = XmlDocument.parse(part.readText());
  final frame = _descendants(xml.root!, 'graphicFrame').single;
  expect(frame.firstChild('xfrm')!.namespaceUri, OfficeNamespaces.xdr);
  expect(frame.firstChild('xfrm')!.firstChild('off'), isNotNull);
  expect(frame.firstChild('xfrm')!.firstChild('ext'), isNotNull);
}

void main() {
  test('saved table names use plain headers and retain referenced columns', () {
    const uri = '/xl/worksheets/sheet1.xml';
    const tableUri = '/xl/tables/table1.xml';
    const x = OfficeNamespaces.x;
    const r = OfficeNamespaces.r;
    final sheet = SmlWorksheet(name: 'Table data', sheetId: 1);
    sheet.cellA1('A1').value = 'New status';
    sheet.cellA1('B1').value = 'New cost';
    sheet.cellA1('D1')
      ..type = SmlCellType.number
      ..formula = 'SUM(Example[Old cost])'
      ..value = 1;
    final package = SheetSerializer().write(
      SmlWorkbook(sheets: [sheet]),
      recalculate: false,
    );
    final relationship = package
        .relationshipsFor(uri)
        .add(type: '$r/table', target: '../tables/table1.xml');
    final part = package.getPart(uri)!;
    part.writeText(
      part.readText().replaceFirst('</worksheet>', '''
<tableParts count="1"><tablePart xmlns:r="$r" r:id="${relationship.id}"/></tableParts>
</worksheet>'''),
    );
    package
        .createPart(
          tableUri,
          'application/vnd.openxmlformats-officedocument.spreadsheetml.table+xml',
          [],
        )
        .writeText('''
<table xmlns="$x" id="1" name="Example" displayName="Example" ref="A1:B2">
  <tableColumns count="2">
    <tableColumn id="1" name="Old status"/>
    <tableColumn id="2" name="Old cost"/>
  </tableColumns>
</table>''');

    final book = SheetDeserializer().read(package);
    final saved = SheetSerializer().write(book, recalculate: false);
    final table = XmlDocument.parse(saved.getPart(tableUri)!.readText()).root!;
    expect(
      table
          .firstChild('tableColumns')!
          .childrenNamed('tableColumn')
          .map((column) => column.getAttribute('name')),
      ['New status', 'Old cost'],
    );
    final reopened = SheetDeserializer().read(saved).firstSheet;
    expect(reopened.cellA1('A1').value, 'New status');
    expect(reopened.cellA1('B1').value, 'New cost');
    expect(reopened.cellA1('D1').formula, 'SUM(Example[Old cost])');
  });

  test('overlapping imported merges keep their first range and cell data', () {
    const uri = '/xl/worksheets/sheet1.xml';
    final sheet = SmlWorksheet(name: 'Merges', sheetId: 1);
    sheet.cellA1('D4').value = 'Keep this value';
    final source = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
    final part = source.getPart(uri)!;
    part.writeText(
      part.readText().replaceFirst('</worksheet>', '''
<mergeCells count="4">
  <mergeCell ref="A2:D2"/>
  <mergeCell ref="C2:D4"/>
  <mergeCell ref="A2:D2"/>
  <mergeCell ref="A3:B4"/>
</mergeCells></worksheet>'''),
    );

    final book = SheetDeserializer().read(source);
    expect(book.firstSheet.merges.map((merge) => merge.a1), ['A2:D2', 'A3:B4']);

    final saved = SheetSerializer().write(book);
    final xml = XmlDocument.parse(saved.getPart(uri)!.readText());
    final merges = xml.root!.firstChild('mergeCells')!;
    expect(merges.getAttribute('count'), '2');
    expect(
      merges
          .childrenNamed('mergeCell')
          .map((element) => element.getAttribute('ref')),
      ['A2:D2', 'A3:B4'],
    );
    expect(
      SheetDeserializer().read(saved).firstSheet.cellA1('D4').value,
      'Keep this value',
    );
  });

  test(
    'saves validation prompt and operator edits with native alert settings',
    () {
      const uri = '/xl/worksheets/sheet1.xml';
      final sheet = SmlWorksheet(name: 'Rules', sheetId: 1);
      final source = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
      final part = source.getPart(uri)!;
      part.writeText(
        part.readText().replaceFirst('</worksheet>', '''
<dataValidations count="2">
  <dataValidation type="list" sqref="A1" allowBlank="false"
      showInputMessage="true" showErrorMessage="false" promptTitle="Choices"
      prompt="Pick one" errorTitle="Invalid" error="Use the list" errorStyle="warning">
    <formula1>"Red,Blue"</formula1>
  </dataValidation>
  <dataValidation type="whole" sqref="A2" operator="greaterThan"
      showErrorMessage="1" errorTitle="Too small">
    <formula1>0</formula1>
  </dataValidation>
</dataValidations></worksheet>'''),
      );
      var book = SheetDeserializer().read(source);
      final original = book.firstSheet.validations.first;
      expect(original.allowBlank, isFalse);
      expect(original.showInputMessage, isTrue);
      expect(original.showErrorMessage, isFalse);
      expect(original.errorTitle, 'Invalid');
      expect(original.error, 'Use the list');

      original.prompt = 'Pick a colour';
      book = SheetDeserializer().readBytes(SheetSerializer().writeBytes(book));
      final rules = book.firstSheet.validations;
      expect(rules.first.prompt, 'Pick a colour');
      expect(rules.first.promptTitle, 'Choices');
      expect(rules.first.listItems, ['Red', 'Blue']);
      expect(rules.first.showInputMessage, isTrue);
      expect(rules.first.showErrorMessage, isFalse);
      expect(rules.first.errorTitle, 'Invalid');
      expect(rules.first.error, 'Use the list');
      expect(rules.first.errorStyle, 'warning');
      expect(rules.last.showInputMessage, isNull);
      expect(rules.last.showErrorMessage, isTrue);

      rules.last.operator = SmlValidationOperator.greaterThanOrEqual;
      book = SheetDeserializer().readBytes(SheetSerializer().writeBytes(book));
      expect(
        book.firstSheet.validations.last.operator,
        SmlValidationOperator.greaterThanOrEqual,
      );
    },
  );

  test('projects and updates native single-cell hyperlinks', () {
    const uri = '/xl/worksheets/sheet1.xml';
    const x = OfficeNamespaces.x;
    const r = OfficeNamespaces.r;
    final sheet = SmlWorksheet(name: 'Links', sheetId: 1);
    sheet.cellA1('A1').value = 'Link label';
    final source = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
    final rel = source
        .relationshipsFor(uri)
        .add(
          type: RelationshipTypes.hyperlink,
          target: 'https://example.test/article',
          targetMode: RelationshipTargetMode.external,
        );
    final part = source.getPart(uri)!;
    part.writeText(
      part.readText().replaceFirst('</worksheet>', '''
<hyperlinks xmlns:links="$r">
  <hyperlink ref="A1" links:id="${rel.id}" location="section" display="Authored" tooltip="Help"/>
  <hyperlink ref="A2" location="Links!A1"/>
  <hyperlink ref="A3" links:id="${rel.id}" location="Links!A1"/>
  <hyperlink ref="A5:A6" location="Links!A1"/>
</hyperlinks></worksheet>'''),
    );
    final book = SheetDeserializer().read(source);
    final linkSheet = book.firstSheet;
    expect(linkSheet.cellA1('A1').value, 'Link label');
    expect(
      linkSheet.cellA1('A1').hyperlink,
      'https://example.test/article#section',
    );
    expect(linkSheet.cellA1('A2').hyperlink, '#Links!A1');

    SheetRename.rename(book, linkSheet, 'New links');
    expect(linkSheet.cellA1('A2').hyperlink, "#'New links'!A1");
    expect(
      linkSheet.cellA1('A3').hyperlink,
      'https://example.test/article#Links!A1',
    );
    linkSheet.cellA1('A1').hyperlink = 'https://example.test/edited';
    linkSheet.cellA1('A3').hyperlink = null;
    linkSheet.cellA1('A4').hyperlink = 'mailto:test@example.test';

    final saved = OpcPackage.openBytes(SheetSerializer().writeBytes(book));
    final root = XmlDocument.parse(saved.getPart(uri)!.readText()).root!;
    final nodes = root
        .firstChild('hyperlinks', namespaceUri: x)!
        .childrenNamed('hyperlink', namespaceUri: x);
    final byRef = {for (final node in nodes) node.getAttribute('ref'): node};
    expect(byRef.keys, unorderedEquals(['A1', 'A2', 'A4', 'A5:A6']));
    expect(byRef['A1']!.getAttribute('display'), 'Authored');
    expect(byRef['A1']!.getAttribute('tooltip'), 'Help');
    expect(byRef['A5:A6']!.getAttribute('location'), "'New links'!A1");

    final reopened = SheetDeserializer().read(saved).firstSheet;
    expect(reopened.cellA1('A1').hyperlink, 'https://example.test/edited');
    expect(reopened.cellA1('A2').hyperlink, "#'New links'!A1");
    expect(reopened.cellA1('A3').hyperlink, isNull);
    expect(reopened.cellA1('A4').hyperlink, 'mailto:test@example.test');
  });

  test('round-trips XLSX carriage returns and literal escape sequences', () {
    const sheetUri = '/xl/worksheets/sheet1.xml';
    final sheet = SmlWorksheet(name: 'Text', sheetId: 1)
      ..cellA1('A1').value = 'First\r\nSecond _x000D_x005F_';
    final source = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
    final part = source.getPart(sheetUri)!;
    part.writeText(
      part.readText().replaceFirst('</sheetData>', '''
<row r="2"><c r="A2" t="inlineStr"><is>
  <r><rPr><b/></rPr><t>Rich&#13;
Text</t></r><r><t>_x000D_End</t></r>
</is></c></row></sheetData>'''),
    );
    final imported = SheetDeserializer().read(source);
    final first = imported.firstSheet;
    expect(first.cellA1('A1').asString, 'First\r\nSecond _x000D_x005F_');
    expect(first.cellA1('A2').asString, 'Rich\r\nText\rEnd');

    final saved = SheetSerializer().write(imported);
    final strings = saved.getPart('/xl/sharedStrings.xml')!.readText();
    expect(strings, contains('First_x000D_\nSecond'));
    expect(strings, contains('Rich_x000D_\nText'));
    final reopened = SheetDeserializer().read(saved).firstSheet;
    expect(reopened.cellA1('A1').asString, first.cellA1('A1').asString);
    expect(reopened.cellA1('A2').asString, first.cellA1('A2').asString);
    expect(reopened.cellA1('A2').richString!.runs.first.bold, isTrue);
  });

  test('retains an XLSX view containing only gridline preferences', () {
    const sheetUri = '/xl/worksheets/sheet1.xml';
    final source = SheetSerializer().write(SmlWorkbook());
    final part = source.getPart(sheetUri)!;
    part.writeText(
      part.readText().replaceFirst('<sheetData', '''
<sheetViews><sheetView workbookViewId="0" showGridLines="false" defaultGridColor="1"/></sheetViews>
<sheetData'''),
    );

    final saved = SheetSerializer().write(SheetDeserializer().read(source));
    final root = XmlDocument.parse(saved.getPart(sheetUri)!.readText()).root!;
    final view = root.firstChild('sheetViews')!.firstChild('sheetView')!;
    expect(view.getAttribute('showGridLines'), '0');
    expect(view.getAttribute('defaultGridColor'), '1');
    final reopened = SheetDeserializer().read(saved).firstSheet;
    expect(reopened.viewShowGridlines, isFalse);
    expect(reopened.viewDefaultGridColor, isTrue);
  });

  test(
    'XLSX keeps the original range selection until its active cell changes',
    () {
      const uri = '/xl/worksheets/sheet1.xml';
      final writer = SheetSerializer();
      final source = writer.write(SmlWorkbook());
      final part = source.getPart(uri)!;
      final xml = part.readText();

      for (final selection in [
        {'sqref': 'A1:E17'},
        {'activeCell': 'D5', 'activeCellId': '1', 'sqref': 'A1:B6 D4:F8'},
      ]) {
        final view = XmlWriter()
          ..writeStartElement('sheetViews')
          ..writeStartElement('sheetView')
          ..writeAttribute('workbookViewId', '0')
          ..writeEmptyElement('selection', attributes: selection);
        part.writeText(
          xml.replaceFirst('<sheetData', '${view.toXml()}<sheetData'),
        );
        final book = SheetDeserializer().read(source);

        XmlElement savedSelection() {
          final saved = writer.write(book);
          final root = XmlDocument.parse(saved.getPart(uri)!.readText()).root!;
          return root
              .firstChild('sheetViews')!
              .firstChild('sheetView')!
              .firstChild('selection')!;
        }

        expect({
          for (final a in savedSelection().attributes) a.localName: a.value,
        }, selection);
        book.firstSheet.viewSelection = const SmlCellRef(7, 8);
        final edited = savedSelection();
        expect(edited.getAttribute('activeCell'), 'H9');
        expect(edited.getAttribute('sqref'), 'H9');
        expect(edited.getAttribute('activeCellId'), isNull);
      }
    },
  );

  test('XLSX restores the active frozen pane and its range selection', () {
    const uri = '/xl/worksheets/sheet1.xml';
    final writer = SheetSerializer();
    final source = writer.write(SmlWorkbook());
    final part = source.getPart(uri)!;
    part.writeText(
      part.readText().replaceFirst('<sheetData', """
<sheetViews><sheetView workbookViewId="0">
  <pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>
  <selection activeCell="B1" sqref="B1"/>
  <selection pane="bottomLeft" activeCell="D20" sqref="D19:D21"/>
</sheetView></sheetViews>
<sheetData"""),
    );
    final book = SheetDeserializer().read(source);
    final sheet = book.firstSheet;
    expect(sheet.freezeRows, 1);
    expect(sheet.freezeCols, 0);
    expect(sheet.viewSelection?.a1, 'D20');

    XmlElement savedView() {
      final root = XmlDocument.parse(
        writer.write(book).getPart(uri)!.readText(),
      ).root!;
      return root.firstChild('sheetViews')!.firstChild('sheetView')!;
    }

    final saved = savedView();
    expect(saved.firstChild('pane')!.getAttribute('activePane'), 'bottomLeft');
    final selections = {
      for (final item in saved.childElements)
        if (item.localName == 'selection')
          item.getAttribute('pane'): item.getAttribute('sqref'),
    };
    expect(selections, {'topLeft': 'B1', 'bottomLeft': 'D19:D21'});
    expect(
      SheetDeserializer().read(writer.write(book)).firstSheet.viewSelection?.a1,
      'D20',
    );

    sheet.viewSelection = const SmlCellRef(2, 0);
    final edited = savedView();
    expect(edited.firstChild('pane')!.getAttribute('activePane'), 'topLeft');
    final editedSelection = edited.childElements.singleWhere(
      (item) =>
          item.localName == 'selection' &&
          item.getAttribute('pane') == 'topLeft',
    );
    expect(editedSelection.getAttribute('sqref'), 'C1');
    expect(
      SheetDeserializer().read(writer.write(book)).firstSheet.viewSelection?.a1,
      'C1',
    );

    sheet.freezeRows = 0;
    expect(savedView().firstChild('pane'), isNull);
    expect(savedView().firstChild('selection')!.getAttribute('pane'), isNull);
  });

  test('preserves a selected worksheet tab without other view preferences', () {
    const sheetUri = '/xl/worksheets/sheet1.xml';
    final source = SheetSerializer().write(SmlWorkbook());
    final part = source.getPart(sheetUri)!;
    part.writeText(
      part.readText().replaceFirst('<sheetData', '''
<sheetViews><sheetView workbookViewId="0" tabSelected="true"/></sheetViews>
<sheetData'''),
    );

    final book = SheetDeserializer().read(source);
    book.firstSheet.cellA1('A1').value = 'Edited';
    final saved = SheetSerializer().write(book);
    final sheet = XmlDocument.parse(saved.getPart(sheetUri)!.readText()).root!;
    final view = sheet.firstChild('sheetViews')!.firstChild('sheetView')!;
    expect(view.getAttribute('tabSelected'), '1');
  });

  test('XLSX row baseline metadata follows the row through an insertion', () {
    const uri = '/xl/worksheets/sheet1.xml';
    final writer = SheetSerializer();
    final book = SmlWorkbook()..firstSheet.cellA1('A1').value = 'Authored';
    final source = writer.write(book);
    final part = source.getPart(uri)!;
    part.writeText(
      part.readText().replaceFirst(
        '<sheetData><row r="1">',
        '<sheetData xmlns:sourceAc="${OfficeNamespaces.x14ac}">'
            '<row r="1" sourceAc:dyDescent="0.25">',
      ),
    );
    final imported = SheetDeserializer().read(source);
    expect(imported.firstSheet.rows[0]?.nativeBaselineDescentPx, 0.25);
    imported.firstSheet.insertRows(0, 1);
    final saved = writer.write(imported);
    final data = XmlDocument.parse(
      saved.getPart(uri)!.readText(),
    ).root!.firstChild('sheetData')!;
    final row = data.firstChild('row')!;
    expect(row.getAttribute('r'), '2');
    expect(
      row.getAttribute('dyDescent', namespaceUri: OfficeNamespaces.x14ac),
      '0.25',
    );
    expect(
      data.getAttribute('Ignorable', namespaceUri: OfficeNamespaces.mc),
      'x14ac',
    );
    final reopened = SheetDeserializer().read(saved);
    expect(reopened.firstSheet.rows[1]?.nativeBaselineDescentPx, 0.25);
    expect(reopened.firstSheet.cellA1('A2').value, 'Authored');
  });

  test('XLSX preserves saved zoom presets independently of current zoom', () {
    const uri = '/xl/worksheets/sheet1.xml';
    final writer = SheetSerializer();
    final source = writer.write(SmlWorkbook());
    final part = source.getPart(uri)!;
    final xml = part.readText();
    part.writeText(
      xml.replaceFirst('<sheetData', '''
<sheetViews><sheetView workbookViewId="0" zoomScale="124" zoomScaleNormal="120"
    zoomScalePageLayoutView="0" zoomScaleSheetLayoutView="85"/></sheetViews>
<sheetData'''),
    );
    final book = SheetDeserializer().read(source);
    expect(book.firstSheet.viewZoomPercent, 124);

    book.firstSheet.viewZoomPercent = 150;
    final saved = writer.write(book);
    final view = XmlDocument.parse(
      saved.getPart(uri)!.readText(),
    ).root!.firstChild('sheetViews')!.firstChild('sheetView')!;
    expect(view.getAttribute('zoomScale'), '150');
    expect(view.getAttribute('zoomScaleNormal'), '120');
    expect(view.getAttribute('zoomScalePageLayoutView'), '0');
    expect(view.getAttribute('zoomScaleSheetLayoutView'), '85');

    part.writeText(
      xml.replaceFirst('<sheetData', '''
<sheetViews><sheetView workbookViewId="0" zoomScaleNormal="120"
    zoomScalePageLayoutView="401"/></sheetViews>
<sheetData'''),
    );
    final presetsOnly = writer.write(SheetDeserializer().read(source));
    final presets = XmlDocument.parse(
      presetsOnly.getPart(uri)!.readText(),
    ).root!.firstChild('sheetViews')!.firstChild('sheetView')!;
    expect(presets.getAttribute('zoomScale'), isNull);
    expect(presets.getAttribute('zoomScaleNormal'), '120');
    expect(presets.getAttribute('zoomScalePageLayoutView'), isNull);
  });

  test(
    'keeps native worksheet filters and nested sort settings until edited',
    () {
      const uri = '/xl/worksheets/sheet1.xml';
      const nativeFilter = """
<autoFilter ref="A1:A4" xmlns:xr="http://schemas.microsoft.com/office/spreadsheetml/2014/revision" xr:uid="{00000000-0009-0000-0000-000000000000}">
  <filterColumn colId="0"><filters><filter val="One"/></filters></filterColumn>
  <sortState ref="A2:A4"><sortCondition descending="1" ref="A2:A4"/></sortState>
</autoFilter>""";
      final writer = SheetSerializer();
      final original = SmlWorkbook();
      original.firstSheet
        ..cellA1('A1').value = 'Header'
        ..cellA1('A2').value = 'One'
        ..cellA1('A4').value = 'Two';
      final source = writer.write(original);
      final part = source.getPart(uri)!;
      part.writeText(
        part.readText().replaceFirst(
          '</sheetData>',
          '</sheetData>$nativeFilter',
        ),
      );

      final book = SheetDeserializer().read(source);
      final sheet = book.firstSheet;
      sheet.cellA1('B2').value = 'Unrelated edit';

      XmlElement? savedFilter() => XmlDocument.parse(
        writer.write(book).getPart(uri)!.readText(),
      ).root!.firstChild('autoFilter');

      final retained = savedFilter()!;
      expect(retained.getAttribute('ref'), 'A1:A4');
      expect(
        retained.getAttribute(
          'uid',
          namespaceUri:
              'http://schemas.microsoft.com/office/spreadsheetml/2014/revision',
        ),
        '{00000000-0009-0000-0000-000000000000}',
      );
      expect(
        _descendants(retained, 'filter').single.getAttribute('val'),
        'One',
      );
      expect(
        _descendants(
          retained,
          'sortCondition',
        ).single.getAttribute('descending'),
        '1',
      );

      final filter = sheet.autoFilter!;
      filter.hiddenValues[0] = {'One'};
      final changed = savedFilter()!;
      expect(changed.firstChild('sortState'), isNull);
      expect(
        changed
            .firstChild('filterColumn')!
            .firstChild('filters')!
            .firstChild('filter')!
            .getAttribute('val'),
        'Two',
      );
      expect(sheet.rows.containsKey(2), isFalse);

      sheet.autoFilter = null;
      expect(savedFilter(), isNull);
    },
  );

  test('keeps printer defaults when a worksheet has only page margins', () {
    const sheetUri = '/xl/worksheets/sheet1.xml';
    final book = SmlWorkbook()..firstSheet.pageSetup = SmlPageSetup();
    final source = SheetSerializer().write(book);
    final part = source.getPart(sheetUri)!;
    part.writeText(
      part.readText().replaceFirst(RegExp(r'<pageSetup [^>]+/>'), ''),
    );

    final imported = SheetDeserializer().read(source);
    imported.firstSheet.pageSetup!.marginLeftIn = 0.75;
    final unchanged = SheetSerializer().write(imported);
    final sheet = XmlDocument.parse(
      unchanged.getPart(sheetUri)!.readText(),
    ).root!;
    expect(sheet.firstChild('pageMargins')!.getAttribute('left'), '0.75');
    expect(sheet.firstChild('pageSetup'), isNull);

    imported.firstSheet.pageSetup!.scale = 85;
    final changed = SheetSerializer().write(imported);
    final reopened = SheetDeserializer().read(changed).firstSheet.pageSetup!;
    expect(reopened.scale, 85);
    expect(reopened.paperSize, 9);

    final explicit = SheetDeserializer().read(source);
    explicit.firstSheet.pageSetup!.setExcelPaperSize(9);
    final explicitSave = SheetSerializer().write(explicit);
    expect(
      explicitSave.getPart(sheetUri)!.readText(),
      contains('paperSize="9"'),
    );
  });

  test('defaults an omitted worksheet paper size to US Letter', () {
    const sheetUri = '/xl/worksheets/sheet1.xml';
    final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
      ..pageSetup = SmlPageSetup(fitToPage: true);
    final source = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
    final part = source.getPart(sheetUri)!;
    final explicitA4 = part.readText();
    expect(explicitA4, contains('paperSize="9"'));
    expect(SheetDeserializer().read(source).firstSheet.pageSetup!.paperSize, 9);

    part.writeText(explicitA4.replaceFirst(' paperSize="9"', ''));
    final book = SheetDeserializer().read(source);
    final setup = book.firstSheet.pageSetup!;
    expect(setup.paperSize, 1);
    expect(setup.paperWidthIn, 8.5);
    expect(setup.paperHeightIn, 11);
    expect(setup.fitToPage, isTrue);

    final saved = SheetSerializer().write(book);
    expect(saved.getPart(sheetUri)!.readText(), contains('paperSize="1"'));
    final reopened = SheetDeserializer().read(saved).firstSheet.pageSetup!;
    expect(reopened.paperWidthIn, 8.5);
    expect(reopened.paperHeightIn, 11);

    part.writeText(explicitA4.replaceFirst(RegExp(r'<pageSetup [^>]+/>'), ''));
    expect(SheetDeserializer().read(source).firstSheet.pageSetup!.paperSize, 9);
  });

  test('keeps an unconfigured worksheet paper size implicit', () {
    const sheetUri = '/xl/worksheets/sheet1.xml';
    final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
      ..pageSetup = SmlPageSetup();
    final source = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
    final part = source.getPart(sheetUri)!;
    part.writeText(
      part.readText().replaceFirst(
        'paperSize="9"',
        'usePrinterDefaults="false"',
      ),
    );

    final book = SheetDeserializer().read(source);
    final setup = book.firstSheet.pageSetup!;
    expect(setup.paperSize, 9);
    expect(setup.paperWidthIn * 25.4, closeTo(210, .01));

    XmlElement savedPageSetup() => XmlDocument.parse(
      SheetSerializer().write(book).getPart(sheetUri)!.readText(),
    ).root!.firstChild('pageSetup')!;
    expect(savedPageSetup().getAttribute('usePrinterDefaults'), 'false');
    expect(savedPageSetup().getAttribute('paperSize'), isNull);

    setup.setExcelPaperSize(9);
    expect(savedPageSetup().getAttribute('paperSize'), '9');
  });

  test('resolves the implicit Normal font from the first base style', () {
    const xml =
        """
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><name val="Arial"/><sz val="10"/><scheme val="minor"/></font>
    <font><name val="Arial"/><sz val="10"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="1" xfId="0" applyFont="1"/></cellXfs>
</styleSheet>""";
    final styles = SmlStyleSheet.parse(xml);
    expect(styles.normalFont?.family, 'Aptos Narrow');
    expect(styles.normalFont?.sizePoints, 10);
    expect(styles.familyAt(0), 'Arial');
    expect(
      SmlStyleSheet.parse(
        xml,
        themeFontFamilies: {'minor': 'Calibri'},
      ).normalFont?.family,
      'Calibri',
    );
  });

  test('late automatic columns keep the width before the terminal default', () {
    const sheetUri = '/xl/worksheets/sheet1.xml';
    const normal = SmlNormalFont(
      family: 'Aptos Narrow',
      sizePoints: 10,
      bold: false,
      italic: false,
    );
    SmlWorkbook read(String columns, {double? defaultWidth}) {
      final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
        ..importDefaultColumnWidth(excelWidth: defaultWidth);
      sheet.cellA1('A1').value = 'First';
      final source = SheetSerializer().write(
        SmlWorkbook(
          sheets: [sheet],
          styles: SmlStyleSheet(normalFont: normal),
        ),
      );
      final part = source.getPart(sheetUri)!;
      part.writeText(
        part.readText().replaceFirst(
          '<sheetData',
          '<cols>$columns</cols><sheetData',
        ),
      );
      return SheetDeserializer().read(source);
    }

    const first = '<col min="1" max="1" width="12.7109375" style="0"/>';
    const tail = '<col min="4" max="16384" width="12.7109375" style="0"/>';
    const different = '<col min="2" max="2" width="18" style="0"/>';
    const custom =
        '<col min="3" max="3" width="12.7109375" style="0" customWidth="1"/>';

    final imported = read('$tail$first$different$custom');
    final sheet = imported.firstSheet;
    expect(sheet.unchangedNativeColumnWidth(0), 9);
    expect(sheet.unchangedNativeColumnWidth(1), 18);
    expect(sheet.unchangedNativeColumnWidth(2), 12.7109375);
    expect(sheet.unchangedNativeColumnWidth(3), 12.7109375);
    expect(sheet.columnProperties[0], {'style': '0', 'customWidth': '1'});
    final saved = SheetDeserializer().read(SheetSerializer().write(imported));
    expect(saved.firstSheet.unchangedNativeColumnWidth(0), 9);
    expect(
      read('$first$tail').firstSheet.unchangedNativeColumnWidth(0),
      12.7109375,
    );
    expect(
      read(
        '$tail$first',
        defaultWidth: 17,
      ).firstSheet.unchangedNativeColumnWidth(0),
      17,
    );
  });

  test('keeps print preferences when header and footer text is empty', () {
    const sheetUri = '/xl/worksheets/sheet1.xml';
    final source = SheetSerializer().write(SmlWorkbook());
    final part = source.getPart(sheetUri)!;
    part.writeText(
      part.readText().replaceFirst(
        '</worksheet>',
        '<headerFooter alignWithMargins="0" scaleWithDoc="false"/></worksheet>',
      ),
    );

    final book = SheetDeserializer().read(source);
    expect(book.firstSheet.headerFooter!.isEmpty, isTrue);
    final saved = SheetSerializer().write(book);
    final sheet = XmlDocument.parse(saved.getPart(sheetUri)!.readText()).root!;
    final element = sheet.firstChild('headerFooter')!;
    expect(element.getAttribute('alignWithMargins'), '0');
    expect(element.getAttribute('scaleWithDoc'), '0');
    expect(element.childElements, isEmpty);

    final reopened = SheetDeserializer().read(saved).firstSheet.headerFooter!;
    expect(reopened.isEmpty, isTrue);
    expect(reopened.alignWithMargins, isFalse);
    expect(reopened.scaleWithDocument, isFalse);
  });

  test('keeps implicit print scaling and native printer preferences', () {
    const uri = '/xl/worksheets/sheet1.xml';
    final writer = SheetSerializer();
    final source = writer.write(
      SmlWorkbook()..firstSheet.pageSetup = SmlPageSetup(),
    );
    final part = source.getPart(uri)!;
    part.writeText(
      part.readText().replaceFirst(
        RegExp(r'<pageSetup [^>]+/>'),
        '<pageSetup paperSize="9" orientation="portrait" '
        'copies="3" usePrinterDefaults="true" cellComments="atEnd" '
        'errors="blank" blackAndWhite="true" draft="true" fitToHeight="1"/>',
      ),
    );
    final book = SheetDeserializer().read(source);
    final setup = book.firstSheet.pageSetup!;
    expect(setup.scale, 100);
    expect(setup.fitToWidth, 1);
    expect(setup.blackAndWhite, isTrue);
    expect(setup.draft, isTrue);

    XmlElement savedSetup() {
      final saved = writer.write(book);
      return XmlDocument.parse(
        saved.getPart(uri)!.readText(),
      ).root!.firstChild('pageSetup')!;
    }

    final before = savedSetup();
    expect(before.getAttribute('scale'), isNull);
    expect(before.getAttribute('fitToWidth'), isNull);
    expect(before.getAttribute('fitToHeight'), '1');

    setup.scale = 85;
    setup.fitToWidth = 2;
    setup.fitToHeight = 0;
    setup.draft = false;
    final after = savedSetup();
    expect(after.getAttribute('scale'), '85');
    expect(after.getAttribute('fitToWidth'), '2');
    expect(after.getAttribute('fitToHeight'), '0');
    expect(after.getAttribute('copies'), '3');
    expect(after.getAttribute('usePrinterDefaults'), 'true');
    expect(after.getAttribute('cellComments'), 'atEnd');
    expect(after.getAttribute('errors'), 'blank');
    expect(after.getAttribute('blackAndWhite'), '1');
    expect(after.getAttribute('draft'), isNull);
  });

  test('keeps custom worksheet print settings in their own view', () {
    const uri = '/xl/worksheets/sheet1.xml';
    const custom = """
<customSheetViews><customSheetView guid="{F3A061A9-D5FD-4F9C-A7CD-483AD476BA25}">
  <pageMargins left="2" right="2" top="1" bottom="1" header="0.3" footer="0.3"/>
  <printOptions gridLines="true"/>
  <pageSetup paperSize="5" orientation="landscape" scale="60"/>
  <headerFooter><oddHeader>&amp;CAlternate header</oddHeader></headerFooter>
</customSheetView></customSheetViews>""";
    final writer = SheetSerializer();
    final source = writer.write(SmlWorkbook());
    final part = source.getPart(uri)!;
    part.writeText(
      part.readText().replaceFirst('</worksheet>', '$custom</worksheet>'),
    );

    final book = SheetDeserializer().read(source);
    expect(book.firstSheet.pageSetup, isNull);
    expect(book.firstSheet.headerFooter, isNull);
    final saved = writer.write(book).getPart(uri)!.readText();
    final root = XmlDocument.parse(saved).root!;
    expect(root.firstChild('pageSetup'), isNull);
    final view = root
        .firstChild('customSheetViews')!
        .firstChild('customSheetView')!;
    expect(view.firstChild('pageSetup')!.getAttribute('scale'), '60');
    expect(view.firstChild('pageMargins')!.getAttribute('left'), '2');
    expect(view.firstChild('printOptions')!.getAttribute('gridLines'), 'true');
    expect(
      view.firstChild('headerFooter')!.firstChild('oddHeader')!.text,
      '&CAlternate header',
    );
  });

  test('XLSX page setup retains explicit device resolution', () {
    const sheetUri = '/xl/worksheets/sheet1.xml';
    final book = SmlWorkbook()..firstSheet.pageSetup = SmlPageSetup();
    final source = SheetSerializer().write(book);
    final part = source.getPart(sheetUri)!;
    final worksheet = part.readText();
    for (final (x, y, expectedX, expectedY) in [
      ('0', '600', 0, 600),
      ('300', '0', 300, 0),
      ('-1', '4294967296', null, null),
    ]) {
      part.writeText(
        worksheet.replaceFirst(
          '<pageSetup ',
          '<pageSetup horizontalDpi="$x" verticalDpi="$y" ',
        ),
      );
      final imported = SheetDeserializer().read(source);
      imported.firstSheet.pageSetup!.scale = 85;
      final saved = SheetSerializer().write(imported);
      final reopened = SheetDeserializer().read(saved).firstSheet.pageSetup!;
      expect(reopened.scale, 85);
      expect(reopened.importedHorizontalDpi, expectedX);
      expect(reopened.importedVerticalDpi, expectedY);
    }
  });

  test('retains only a valid internal printer settings link in page setup', () {
    const sheetUri = '/xl/worksheets/sheet1.xml';
    const settingsUri = '/xl/printerSettings/printerSettings1.bin';
    const settingsType =
        'application/vnd.openxmlformats-officedocument.spreadsheetml.printerSettings';
    for (final mode in RelationshipTargetMode.values) {
      final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
        ..pageSetup = SmlPageSetup();
      final source = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
      source.createPart(settingsUri, settingsType, [1, 2, 3]);
      final link = source
          .relationshipsFor(sheetUri)
          .add(
            type: RelationshipTypes.printerSettings,
            target: mode == RelationshipTargetMode.internal
                ? settingsUri
                : 'https://example.invalid/printerSettings.bin',
            targetMode: mode,
          );
      final part = source.getPart(sheetUri)!;
      part.writeText(
        part.readText().replaceFirst(
          '<pageSetup ',
          '<pageSetup xmlns:settings="${OfficeNamespaces.r}" settings:id="${link.id}" ',
        ),
      );
      final book = SheetDeserializer().read(source);
      book.firstSheet.pageSetup!.scale = 85;
      final saved = OpcPackage.openBytes(SheetSerializer().writeBytes(book));
      final setup = XmlDocument.parse(
        saved.getPart(sheetUri)!.readText(),
      ).root!.firstChild('pageSetup', namespaceUri: OfficeNamespaces.x)!;
      expect(setup.getAttribute('scale'), '85');
      expect(
        setup.getAttribute('id', namespaceUri: OfficeNamespaces.r),
        mode == RelationshipTargetMode.internal ? link.id : isNull,
      );
      if (mode == RelationshipTargetMode.internal) {
        final rels = saved.relationshipsFor(sheetUri);
        expect(saved.getPart(rels.resolve(rels.byId(link.id)!))!.readBytes(), [
          1,
          2,
          3,
        ]);
      }
    }
  });

  test('absolute drawing targets remain a single relationship on save', () {
    var book = SheetDeserializer().read(_nativePackage());
    for (var cycle = 1; cycle <= 3; cycle++) {
      final package = SheetSerializer().write(book);
      _assertDrawingSchema(package);
      book = SheetDeserializer().read(package);
      expect(book.firstSheet.drawings, hasLength(1));
    }
  });

  test('repairs equivalent absolute and relative drawing relationships', () {
    final source = _nativePackage();
    source
        .relationshipsFor('/xl/worksheets/sheet1.xml')
        .add(
          type: RelationshipTypes.drawing,
          target: '../drawings/drawing1.xml',
        );
    final package = SheetSerializer().write(SheetDeserializer().read(source));
    _assertDrawingSchema(package);
  });

  test('pivot cache relationship survives removal of invalid root r:id', () {
    var book = SheetDeserializer().read(_nativePackage());
    for (var cycle = 1; cycle <= 3; cycle++) {
      final package = SheetSerializer().write(book);
      final pivot = XmlDocument.parse(
        package.getPart('/xl/pivotTables/pivotTable1.xml')!.readText(),
      ).root!;
      expect(
        pivot.getAttribute('id', namespaceUri: OfficeNamespaces.r),
        isNull,
      );
      expect(pivot.getAttribute('cacheId'), '1');
      expect(pivot.firstChild('dataFields')!.childElements, hasLength(1));
      final cache = package
          .relationshipsFor('/xl/pivotTables/pivotTable1.xml')
          .byType('${OfficeNamespaces.r}/pivotCacheDefinition')
          .single;
      expect(
        package.getPart(
          package
              .relationshipsFor('/xl/pivotTables/pivotTable1.xml')
              .resolve(cache),
        ),
        isNotNull,
      );
      book = SheetDeserializer().read(package);
      expect(book.sheets[1].pivots.single.name, 'NativePivot');
    }
  });

  test('font edits retain imported formatting and use schema child order', () {
    final package = _nativePackage();
    final part = package.getPart('/xl/styles.xml')!;
    final source = XmlDocument.parse(part.readText());
    final formats = source.root!.firstChild('numFmts')!;
    formats
      ..setAttribute('count', '1')
      ..addChild(
        XmlElement(localName: 'numFmt')
          ..setAttribute('numFmtId', '164')
          ..setAttribute('formatCode', '#,##0.0000;[Red](#,##0.0000)'),
      );
    source.root!
        .firstChild('cellXfs')!
        .childElements
        .elementAt(2)
        .setAttribute('numFmtId', '164');
    final font = source.root!.firstChild('fonts')!.childElements.first;
    font.children.insert(2, XmlElement(localName: 'i'));
    font.children.insert(5, XmlElement(localName: 'u'));
    part.writeText(source.toXmlString());
    var book = SheetDeserializer().read(package);
    book.firstSheet.cellA1('B2')
      ..fontBold = true
      ..fontSize = 16
      ..fontRgb = 'A1B2C3'
      ..horizontalAlign = SmlHAlign.center;
    final evidence = Directory('build/fidelity-schema')
      ..createSync(recursive: true);
    for (var cycle = 1; cycle <= 3; cycle++) {
      final bytes = SheetSerializer().writeBytes(book);
      File('${evidence.path}/sheet-style-$cycle.xlsx').writeAsBytesSync(bytes);
      final saved = OpcPackage.openBytes(bytes);
      final styles = XmlDocument.parse(
        saved.getPart('/xl/styles.xml')!.readText(),
      );
      final sheet = XmlDocument.parse(
        saved.getPart('/xl/worksheets/sheet1.xml')!.readText(),
      );
      final cell = _descendants(
        sheet.root!,
        'c',
      ).singleWhere((cell) => cell.getAttribute('r') == 'B2');
      final xf = styles.root!
          .firstChild('cellXfs')!
          .childElements
          .elementAt(int.parse(cell.getAttribute('s')!));
      expect(xf.getAttribute('numFmtId'), '164');
      expect(xf.getAttribute('borderId'), '1');
      final edited = styles.root!
          .firstChild('fonts')!
          .childElements
          .elementAt(int.parse(xf.getAttribute('fontId')!));
      expect(edited.childElements.map((element) => element.localName), [
        'b',
        'i',
        'u',
        'sz',
        'color',
        'name',
        'family',
        'scheme',
      ]);
      expect(edited.firstChild('name')!.getAttribute('val'), 'Calibri');
      expect(edited.firstChild('scheme')!.getAttribute('val'), 'minor');
      expect(edited.firstChild('color')!.getAttribute('rgb'), 'FFA1B2C3');
      expect(edited.firstChild('sz')!.getAttribute('val'), '16.0');
      expect(
        styles.root!
            .firstChild('numFmts')!
            .childElements
            .single
            .getAttribute('formatCode'),
        '#,##0.0000;[Red](#,##0.0000)',
      );
      _assertDrawingSchema(saved);
      book = SheetDeserializer().read(saved);
    }
  });

  test('newly generated font children follow the font schema sequence', () {
    final styles = SmlStyleSheet();
    styles.xfFor(fontRgb: '112233', bold: true, size: 18);
    final xml = XmlDocument.parse(styles.toXml());
    expect(
      xml.root!
          .firstChild('fonts')!
          .childElements
          .last
          .childElements
          .map((element) => element.localName),
      ['b', 'sz', 'color', 'name'],
    );
  });

  test('stored column widths use the ISO maximum-digit-width formula', () {
    // Published ISO example: eight displayed characters, with padding,
    // are stored as 8.7109375 and rendered as 61 pixels for Calibri 11.
    expect(SmlWorksheet.columnWidthFromExcel(8.7109375), 61);
    expect(SmlWorksheet.columnWidthFromExcel(22), 154);
    expect(
      SmlWorksheet.columnWidthFromExcel(SmlWorksheet.excelDefaultColumnWidth),
      64,
    );
    for (final mdw in [5, 7, 9, 12]) {
      for (final pixels in [8, 61, 64, 96, 154, 800]) {
        final width = SmlWorksheet.columnWidthToExcel(
          pixels.toDouble(),
          maximumDigitWidth: mdw,
        );
        expect(
          SmlWorksheet.columnWidthFromExcel(width, maximumDigitWidth: mdw),
          pixels,
        );
      }
    }
  });

  test(
    'untouched width precision survives save cycles and column insertion',
    () {
      var book = SheetDeserializer().read(_nativePackage());
      book.firstSheet.importColumnWidth(1, 8.7109375);
      book.firstSheet.importColumnWidth(2, 8.72);
      expect(book.firstSheet.columnWidth(0), 154);
      expect(book.firstSheet.columnWidth(1), 61);
      expect(book.firstSheet.columnWidth(2), 61);
      book.firstSheet.insertCols(0);
      book.firstSheet.deleteCols(0);
      for (var cycle = 1; cycle <= 3; cycle++) {
        final bytes = SheetSerializer().writeBytes(book);
        final saved = OpcPackage.openBytes(bytes);
        final columns = XmlDocument.parse(
          saved.getPart('/xl/worksheets/sheet1.xml')!.readText(),
        ).root!.firstChild('cols')!.childElements.toList();
        expect(columns, hasLength(3));
        expect(columns.map((c) => c.getAttribute('width')), [
          '22.0',
          '8.7109375',
          '8.72',
        ]);
        book = SheetDeserializer().read(saved);
      }
    },
  );

  test('an edited column exports the requested 96-pixel width', () {
    var book = SheetDeserializer().read(_nativePackage());
    book.firstSheet.columnWidths[0] = 96;
    for (var cycle = 1; cycle <= 3; cycle++) {
      final saved = SheetSerializer().write(book);
      final col = XmlDocument.parse(
        saved.getPart('/xl/worksheets/sheet1.xml')!.readText(),
      ).root!.firstChild('cols')!.childElements.single;
      final raw = double.parse(col.getAttribute('width')!);
      // Independent authored expectation for Calibri 11, not a reader call.
      expect(raw, 13.7109375);
      expect(((raw * 256 + 18) / 256 * 7).floor(), 96);
      book = SheetDeserializer().read(saved);
      expect(book.firstSheet.columnWidth(0), 96);
    }
  });

  test(
    'column flags and default styles survive edits and width-less ranges',
    () {
      final source = _nativePackage();
      final part = source.getPart('/xl/worksheets/sheet1.xml')!;
      final xml = XmlDocument.parse(part.readText());
      final cols = xml.root!.firstChild('cols')!;
      cols.children.clear();
      cols.addChild(
        XmlElement(localName: 'col')
          ..setAttribute('min', '1')
          ..setAttribute('max', '2')
          ..setAttribute('width', '22')
          ..setAttribute('customWidth', '0')
          ..setAttribute('hidden', '1')
          ..setAttribute('outlineLevel', '2')
          ..setAttribute('collapsed', '1')
          ..setAttribute('style', '2')
          ..setAttribute('bestFit', '1')
          ..setAttribute('phonetic', '1'),
      );
      cols.addChild(
        XmlElement(localName: 'col')
          ..setAttribute('min', '3')
          ..setAttribute('max', '3')
          ..setAttribute('hidden', '1')
          ..setAttribute('style', '1'),
      );
      part.writeText(xml.toXmlString());
      var book = SheetDeserializer().read(source);
      book.firstSheet.columnWidths[0] = 96;
      book.firstSheet.insertCols(1);
      expect(book.firstSheet.columnProperties[2]!['outlineLevel'], '2');
      expect(book.firstSheet.columnProperties[3]!['style'], '1');
      book.firstSheet.deleteCols(1);
      final evidence = Directory('build/fidelity-schema')
        ..createSync(recursive: true);
      for (var cycle = 1; cycle <= 3; cycle++) {
        final bytes = SheetSerializer().writeBytes(book);
        File(
          '${evidence.path}/column-metadata-$cycle.xlsx',
        ).writeAsBytesSync(bytes);
        final saved = OpcPackage.openBytes(bytes);
        final columns = XmlDocument.parse(
          saved.getPart('/xl/worksheets/sheet1.xml')!.readText(),
        ).root!.firstChild('cols')!.childElements.toList();
        expect(columns, hasLength(3));
        expect(columns[0].getAttribute('width'), '13.7109375');
        expect(columns[0].getAttribute('customWidth'), '1');
        expect(columns[1].getAttribute('width'), '22.0');
        expect(columns[1].getAttribute('customWidth'), '0');
        for (final column in columns.take(2)) {
          expect(column.getAttribute('hidden'), '1');
          expect(column.getAttribute('outlineLevel'), '2');
          expect(column.getAttribute('collapsed'), '1');
          expect(column.getAttribute('style'), '2');
          expect(column.getAttribute('bestFit'), '1');
          expect(column.getAttribute('phonetic'), '1');
        }
        expect(columns[2].getAttribute('width'), isNull);
        expect(columns[2].getAttribute('hidden'), '1');
        expect(columns[2].getAttribute('style'), '1');
        book = SheetDeserializer().read(saved);
      }
    },
  );
}
