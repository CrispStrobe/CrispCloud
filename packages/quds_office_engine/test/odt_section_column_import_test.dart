import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

WmlParagraph _p(String text, {bool columnBreak = false}) => WmlParagraph(
  properties: WmlParagraphProps(
    columnBreakBefore: columnBreak,
    spacingAfter: 0,
    spacingBefore: 0,
  ),
  inlines: [WmlRun(text: text)],
);

WmlDocument _document({bool mixed = false}) => WmlDocument(
  sections: [
    if (mixed) WmlSection(blocks: [_p('Before')]),
    WmlSection(
      breakKind: mixed
          ? WmlSectionBreakKind.continuous
          : WmlSectionBreakKind.nextPage,
      columnCount: 2,
      columnSpace: 24,
      blocks: [_p('First'), _p('Second', columnBreak: true)],
    ),
    if (mixed)
      WmlSection(
        breakKind: WmlSectionBreakKind.continuous,
        blocks: [_p('After')],
      ),
  ],
);

Uint8List _variant(Uint8List bytes, String Function(String) update) {
  final zip = ZipReader.fromBytes(bytes);
  final out = ZipWriter();
  for (final file in zip.entries) {
    final data = zip.read(file.fileName);
    if (file.fileName == 'content.xml') {
      final original = utf8.decode(data);
      final changed = update(original);
      expect(changed, isNot(original));
      out.addFile(file.fileName, utf8.encode(changed));
    } else {
      out.addFile(
        file.fileName,
        data,
        store: file.compressionMethod == zipMethodStore,
      );
    }
  }
  return out.close();
}

const _columns = '<style:columns fo:column-count="2" fo:column-gap="24.00pt"/>';
const _explicitColumns =
    '<style:columns fo:column-count="2" fo:column-gap="0.3335in">'
    '<style:column style:rel-width="32767*" fo:end-indent="0.1665in"/>'
    '<style:column style:rel-width="32768*" fo:start-indent="0.1665in"/>'
    '</style:columns>';

void main() {
  test('ODT and DOCX round trips retain continuous column regions', () async {
    final original = _document(mixed: true);
    final imported = await OdtDocumentReader.readBytes(
      OdtDocumentWriter.writeBytes(original),
    );
    for (final doc in [
      imported,
      WordDeserializer().readBytes(WordSerializer().writeBytes(imported)),
      await OdtDocumentReader.readBytes(OdtDocumentWriter.writeBytes(imported)),
    ]) {
      expect(doc.sections.map((s) => s.columnCount), [1, 2, 1]);
      final region = doc.sections[1];
      expect(region.columnSpace, 24);
      expect(region.breakKind, WmlSectionBreakKind.continuous);
      expect(doc.sections.last.breakKind, WmlSectionBreakKind.continuous);
      final page = WordLayoutEngine(font: null).layout(doc).pages.single;
      expect(page.lines.map((line) => line.text), [
        'Before',
        'First',
        'Second',
        'After',
      ]);
      expect(page.lines.map((line) => line.x), [
        region.margins.left,
        region.columnOriginX(0),
        region.columnOriginX(1),
        region.margins.left,
      ]);
      expect(page.lines[1].y, closeTo(page.lines[2].y, .01));
      expect(page.lines[3].y, greaterThan(page.lines[2].y));
    }
  });

  test(
    'LibreOffice-style explicit equal widths use the authored indents',
    () async {
      final bytes = OdtDocumentWriter.writeBytes(_document());
      final doc = await OdtDocumentReader.readBytes(
        _variant(bytes, (xml) => xml.replaceFirst(_columns, _explicitColumns)),
      );
      final section = doc.sections.single;
      expect(section.columnCount, 2);
      expect(section.columnSpace, closeTo(23.976, .001));
      expect(section.blocks.whereType<WmlParagraph>().map((p) => p.text), [
        'First',
        'Second',
      ]);
    },
  );

  test('an empty LibreOffice background reset keeps a solid cell fill', () async {
    final source = _document();
    source.sections.single.blocks.add(
      WmlTable(
        grid: [80],
        rows: [
          WmlTableRow(
            cells: [
              WmlTableCell(fillColor: 'F1DFC0', blocks: [_p('Cell')]),
            ],
          ),
        ],
      ),
    );
    final bytes = OdtDocumentWriter.writeBytes(source);
    final property = RegExp(
      r'(<style:table-cell-properties[^>]*fo:background-color="[^"]+"[^>]*?)/>',
    );
    Uint8List withBackground(String attributes) => _variant(
      bytes,
      (xml) => xml.replaceFirstMapped(
        property,
        (match) =>
            '${match[1]}><style:background-image$attributes/></style:table-cell-properties>',
      ),
    );
    final document = await OdtDocumentReader.readBytes(withBackground(''));
    final table = document.sections.single.blocks.whereType<WmlTable>().single;
    expect(table.rows.single.cells.single.fillColor, 'F1DFC0');
    await expectLater(
      OdtDocumentReader.readBytes(
        withBackground(' xlink:href="Pictures/art.png"'),
      ),
      throwsA(anyOf(isA<UnsupportedError>(), isA<FormatException>())),
    );
  });

  final invalid = <String, String Function(String)>{
    'protected region': (xml) => xml.replaceFirst(
      '<text:section ',
      '<text:section text:protected="true" ',
    ),
    'linked region': (xml) => xml.replaceFirst(
      '<text:section ',
      '<text:section xlink:href="other.odt" ',
    ),
    'hidden region': (xml) => xml.replaceFirst(
      '<text:section ',
      '<text:section text:display="none" ',
    ),
    'unsupported gutter': (xml) =>
        xml.replaceFirst('fo:column-gap="24.00pt"', 'fo:column-gap="800pt"'),
    'missing explicit column': (xml) => xml.replaceFirst(
      _columns,
      _explicitColumns.replaceFirst(
        RegExp(r'<style:column style:rel-width="32768\*"[^>]*/>'),
        '',
      ),
    ),
  };
  for (final entry in invalid.entries) {
    test('rejects ${entry.key}', () async {
      final original = OdtDocumentWriter.writeBytes(_document());
      final changed = _variant(original, entry.value);
      await expectLater(
        OdtDocumentReader.readBytes(changed),
        throwsA(anyOf(isA<UnsupportedError>(), isA<FormatException>())),
      );
    });
  }

  if (Platform.environment['CRISP_WRITER_COLUMNS_RESAVED'] case final input?) {
    test('imports a LibreOffice-resaved two-column invoice', () async {
      final document = await OdtDocumentReader.readBytes(
        File(input).readAsBytesSync(),
      );
      final section = document.sections.single;
      expect(section.columnCount, 2);
      expect(section.columnSpace, closeTo(24, .1));
      final layout = WordLayoutEngine(font: null).layout(document);
      expect(
        layout.pages.single.lines
            .map((line) => line.text.trim())
            .where((line) => line.startsWith('BreakLine')),
        [for (var index = 1; index <= 7; index++) 'BreakLine$index'],
      );
    });
  }
}
