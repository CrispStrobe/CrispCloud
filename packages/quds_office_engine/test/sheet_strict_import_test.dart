import 'dart:convert';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _strictX = '${OfficeNamespaces.strictBase}/spreadsheetml/main';
const _strictR = '${OfficeNamespaces.strictBase}/officeDocument/relationships';
const _workbookUri = '/xl/workbook.xml';
const _worksheetUri = '/xl/worksheets/sheet1.xml';

OpcPackage _strictWorkbook({
  required bool uses1904Dates,
  bool declaresConformance = false,
}) {
  final package = SheetSerializer().write(
    SmlWorkbook(sheets: [SmlWorksheet(name: 'Dates', sheetId: 1)]),
  );
  for (final relationships in [
    package.packageRelationships,
    package.relationshipsFor(_workbookUri),
  ]) {
    for (final link in relationships.items) {
      if (!link.type.startsWith('${OfficeNamespaces.r}/')) continue;
      relationships.removeById(link.id);
      relationships.add(
        id: link.id,
        type: link.type.replaceFirst(OfficeNamespaces.r, _strictR),
        target: link.target,
      );
    }
  }
  final workbookPart = package.getPart(_workbookUri)!;
  final workbookXml = workbookPart.readText();
  workbookPart.writeText(
    (declaresConformance
            ? workbookXml.replaceFirst(
                '<workbook ',
                '<workbook conformance="strict" ',
              )
            : workbookXml)
        .replaceAll(OfficeNamespaces.x, _strictX)
        .replaceAll(OfficeNamespaces.r, _strictR)
        .replaceFirst(
          '<sheets>',
          '<workbookPr dateCompatibility="0" '
              'date1904="${uses1904Dates ? 1 : 0}"/><sheets>',
        ),
  );
  package.getPart(_worksheetUri)!.writeText('''
<worksheet xmlns="$_strictX" xmlns:r="$_strictR">
  <sheetData>
    <row r="1">
      <c r="A1" t="d"><v>2025-07-15T06:49:00.00000015366822150</v></c>
      <c r="B1" t="d"><v>2025-07-15</v></c>
      <c r="C1" t="d"><v>1900-02-28</v></c>
      <c r="D1" t="d"><v>1900-03-01</v></c>
      <c r="E1" t="inlineStr"><is><t>xmlns="$_strictX"</t></is></c>
      <c r="F1"><f>A1-B1</f><v>0</v></c>
      <c r="G1" t="d"><v>08:30</v></c>
      <c r="H1" t="d"><v>08:30:01.250</v></c>
      <c r="I1" t="d"><v>2025-07-15T08:30</v></c>
      <c r="J1" t="d"><v>2025-07-15T08:30+02:00</v></c>
      <c r="K1" t="d"><v>2025-02-29</v></c>
      <c r="L1" t="d"><v>24:01</v></c>
      <c r="M1" t="d"><v>2025-07-15T08:60</v></c>
      <c r="N1"><f>I1-B1+H1</f><v>0</v></c>
      <c r="O1" t="d"><f>I1</f><v>2025-07-15T08:30</v></c>
    </row>
  </sheetData>
  <hyperlinks><hyperlink ref="E1" r:id="rId1"/></hyperlinks>
</worksheet>
''');
  package
      .relationshipsFor(_worksheetUri)
      .add(
        id: 'rId1',
        type: '$_strictR/hyperlink',
        target: 'https://example.test/strict',
        targetMode: RelationshipTargetMode.external,
      );
  return OpcPackage.openBytes(package.save());
}

void main() {
  test('reads and saves Strict relationships, text, dates, and formulas', () {
    final source = _strictWorkbook(uses1904Dates: false);
    expect(source.kind, OpcPackageKind.sheet);
    final imported = SheetDeserializer().read(source);
    final saved = SheetSerializer().write(imported);
    final workbook = XmlDocument.parse(
      saved.getPart(_workbookUri)!.readText(),
    ).root!;
    expect(workbook.namespaceUri, OfficeNamespaces.x);
    expect(workbook.childrenNamed('sheets'), hasLength(1));
    expect(
      workbook.firstChild('workbookPr')!.getAttribute('dateCompatibility'),
      isNull,
    );
    expect(
      saved.relationshipsFor(_workbookUri).byType(RelationshipTypes.worksheet),
      hasLength(1),
    );
    final sheet = SheetDeserializer().readBytes(saved.save()).firstSheet;
    expect(sheet.cellA1('A1').value, closeTo(45853 + 409 / 1440, 1e-10));
    expect(sheet.cellA1('B1').value, 45853);
    expect(sheet.cellA1('C1').value, 59);
    expect(sheet.cellA1('D1').value, 61);
    expect(sheet.cellA1('E1').value, 'xmlns="$_strictX"');
    expect(sheet.cellA1('F1').value, closeTo(409 / 1440, 1e-10));
    expect(
      saved.relationshipsFor(_worksheetUri).byId('rId1')?.type,
      RelationshipTypes.hyperlink,
    );
  });

  test('imports date cells using the workbook 1904 epoch', () {
    final source = _strictWorkbook(uses1904Dates: true);
    final book = SheetDeserializer().read(source);
    expect(book.uses1904Dates, isTrue);
    expect(book.firstSheet.cellA1('B1').value, 45853 - 1462);
  });
  test('round-trips Strict time-only and minute-precision date cells', () {
    final imported = SheetDeserializer().read(
      _strictWorkbook(uses1904Dates: false),
    );
    final sheet = SheetDeserializer()
        .readBytes(SheetSerializer().writeBytes(imported, recalculate: false))
        .firstSheet;
    expect(sheet.cellA1('G1').value, closeTo(510 / 1440, 1e-10));
    expect(sheet.cellA1('H1').value, closeTo(30601.25 / 86400, 1e-10));
    expect(sheet.cellA1('I1').value, closeTo(45853 + 510 / 1440, 1e-10));
    expect(sheet.cellA1('J1').value, closeTo(45853 + 390 / 1440, 1e-10));
    expect(sheet.cellA1('O1').formula, 'I1');
    expect(sheet.cellA1('O1').value, closeTo(45853 + 510 / 1440, 1e-10));
    final calculated = SheetDeserializer()
        .readBytes(SheetSerializer().writeBytes(imported))
        .firstSheet;
    expect(calculated.cellA1('N1').value, closeTo(61201.25 / 86400, 1e-10));
  });

  test('retains invalid Strict date and time values as text', () {
    final imported = SheetDeserializer().read(
      _strictWorkbook(uses1904Dates: false),
    );
    final sheet = SheetDeserializer()
        .readBytes(SheetSerializer().writeBytes(imported))
        .firstSheet;
    expect(sheet.cellA1('K1').value, '2025-02-29');
    expect(sheet.cellA1('L1').value, '24:01');
    expect(sheet.cellA1('M1').value, '2025-07-15T08:60');
  });
  test('removes the Strict conformance marker for Transitional save', () {
    final source = _strictWorkbook(
      uses1904Dates: false,
      declaresConformance: true,
    );
    final sourceRoot = XmlDocument.parse(
      source.getPart(_workbookUri)!.readText(),
    ).root!;
    expect(sourceRoot.getAttribute('conformance'), 'strict');
    final saved = SheetSerializer().write(SheetDeserializer().read(source));
    final savedRoot = XmlDocument.parse(
      saved.getPart(_workbookUri)!.readText(),
    ).root!;
    expect(savedRoot.namespaceUri, OfficeNamespaces.x);
    expect(savedRoot.getAttribute('conformance'), isNull);
  });

  test('leaves custom XML unchanged regardless of namespace or encoding', () {
    const utf8Uri = '/customXml/item1.xml';
    const utf16Uri = '/customXml/item2.xml';
    final source = _strictWorkbook(uses1904Dates: false);
    final utf8Bytes = utf8.encode('<payload xmlns="$_strictX">Text</payload>');
    const utf16Xml =
        '<?xml version="1.0" encoding="UTF-16"?><payload>Text</payload>';
    final utf16Bytes = [
      0xff,
      0xfe,
      for (final unit in utf16Xml.codeUnits) ...[unit & 0xff, unit >> 8],
    ];
    source.createPart(utf8Uri, 'application/xml', utf8Bytes);
    source.createPart(utf16Uri, 'application/xml', utf16Bytes);
    for (final uri in [utf8Uri, utf16Uri]) {
      source
          .relationshipsFor(_workbookUri)
          .add(type: '$_strictR/customXml', target: '..$uri');
    }
    final saved = OpcPackage.openBytes(
      SheetSerializer().writeBytes(
        SheetDeserializer().readBytes(source.save()),
      ),
    );
    final links = saved.relationshipsFor(_workbookUri);
    expect(
      links.byType(RelationshipTypes.customXml).map(links.resolve),
      unorderedEquals([utf8Uri, utf16Uri]),
    );
    expect(saved.getPart(utf8Uri)!.bytesView, orderedEquals(utf8Bytes));
    expect(saved.getPart(utf16Uri)!.bytesView, orderedEquals(utf16Bytes));
  });
}
