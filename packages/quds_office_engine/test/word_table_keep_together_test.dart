import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

WmlParagraph _paragraph(String text) => WmlParagraph(
  properties: WmlParagraphProps(
    spacingBefore: 0,
    spacingAfter: 0,
    lineSpacingRule: WmlLineSpacingRule.exact,
    lineSpacing: 25,
  ),
  inlines: [WmlRun(text: text)],
);

WmlTable _table(WmlDocument document) =>
    document.sections.single.blocks.whereType<WmlTable>().single;

WmlDocument _document({bool keep = true, int rowCount = 3, int columns = 1}) =>
    WmlDocument(
      sections: [
        WmlSection(
          pageSize: const WmlPageSize(width: 420, height: 204),
          margins: const WmlPageMargins(
            left: 24,
            right: 24,
            top: 24,
            bottom: 24,
          ),
          columnCount: columns,
          columnSpace: 20,
          blocks: [
            _paragraph('BeforeOne'),
            _paragraph('BeforeTwo'),
            _paragraph('BeforeThree'),
            WmlTable(
              grid: [140],
              properties: WmlTableProps(cellMargin: 2, keepTogether: keep),
              rows: [
                for (var row = 0; row < rowCount; row++)
                  WmlTableRow(
                    height: 36,
                    heightIsExact: true,
                    repeatHeader: row == 0,
                    cells: [
                      WmlTableCell(blocks: [_paragraph('InvoiceRow$row')]),
                    ],
                  ),
              ],
            ),
            _paragraph('AfterTable'),
          ],
        ),
      ],
    );

List<List<LaidOutBox>> _rows(LaidOutDocument layout) => [
  for (final page in layout.pages)
    page.frames.where((box) => box.kind == LaidOutBoxKind.tableCell).toList(),
];

LaidOutDocument _layout(WmlDocument document) =>
    WordLayoutEngine(font: null).layout(document);

const _w = OfficeNamespaces.w;

XmlElement _body(OpcPackage package) => XmlDocument.parse(
  package.getPart('/word/document.xml')!.readText(),
).root!.firstChild('body', namespaceUri: _w)!;

List<XmlElement> _wordChildren(XmlElement parent, String localName) =>
    parent.childrenNamed(localName, namespaceUri: _w).toList();

XmlElement? _nativeKeep(XmlElement paragraph) => paragraph
    .firstChild('pPr', namespaceUri: _w)
    ?.firstChild('keepNext', namespaceUri: _w);

XmlElement? _nativeCantSplit(XmlElement row) => row
    .firstChild('trPr', namespaceUri: _w)
    ?.firstChild('cantSplit', namespaceUri: _w);

XmlElement _rowParagraph(XmlElement row, {int index = 0}) =>
    _wordChildren(_wordChildren(row, 'tc').first, 'p')[index];

void main() {
  test(
    'native DOCX links every paragraph in the earlier rows and protects each row',
    () {
      final document = _document();
      final table = _table(document);
      table.grid.add(60);
      for (final (index, row) in table.rows.indexed) {
        row.cells.add(WmlTableCell(blocks: [_paragraph('Peer $index')]));
        row.cells.first.blocks.add(_paragraph('Second paragraph $index'));
      }
      final tail = _paragraph('Outside table');
      document.sections.single.blocks.add(tail);
      final package = OpcPackage.openBytes(
        WordSerializer().writeBytes(document),
      );
      final body = _body(package);
      final rows = _wordChildren(_wordChildren(body, 'tbl').single, 'tr');
      expect(rows.map(_nativeCantSplit), everyElement(isNotNull));
      for (final (index, row) in rows.indexed) {
        for (final cell in _wordChildren(row, 'tc')) {
          expect(
            _wordChildren(cell, 'p').map(_nativeKeep),
            everyElement(index < rows.length - 1 ? isNotNull : isNull),
          );
        }
      }
      expect(_nativeKeep(_wordChildren(body, 'p').last), isNull);
      expect(
        document.paragraphs.map((p) => p.properties.keepWithNext),
        everyElement(isFalse),
      );
      expect(table.rows.map((row) => row.cantSplit), everyElement(isFalse));
      final reopened = WordDeserializer().readBytes(package.save());
      expect(
        reopened.paragraphs.map((p) => p.properties.keepWithNext),
        everyElement(isFalse),
      );
      expect(
        _table(reopened).rows.map((row) => row.cantSplit),
        everyElement(isFalse),
      );
    },
  );

  test(
    'disabling a reopened table removes projections and preserves authored flags',
    () {
      final seed = _document(keep: false);
      _table(seed).rows[1].cantSplit = true;
      final keepAuthored = _paragraph('Authored keep with next');
      keepAuthored.properties.keepWithNext = true;
      _table(seed).rows[1].cells.single.blocks.add(keepAuthored);
      final package = OpcPackage.openBytes(WordSerializer().writeBytes(seed));
      final part = package.getPart('/word/document.xml')!;
      final before = XmlDocument.parse(part.readText());
      final originalBody = before.root!.firstChild('body', namespaceUri: _w)!;
      final originalRows = _wordChildren(
        _wordChildren(originalBody, 'tbl').single,
        'tr',
      );
      final properties = _rowParagraph(
        originalRows.first,
      ).firstChild('pPr', namespaceUri: _w)!;
      final off = XmlElement(
        localName: 'keepNext',
        prefix: 'w',
        namespaceUri: _w,
      )..setAttribute('val', 'off', prefix: 'w', namespaceUri: _w);
      properties.children.insert(0, off);
      part.writeText(before.toXmlString());
      final imported = WordDeserializer().readBytes(package.save());
      _table(imported).properties.keepTogether = true;

      final marked = OpcPackage.openBytes(
        WordSerializer().writeBytes(imported),
      );
      final markedRows = _wordChildren(
        _wordChildren(_body(marked), 'tbl').single,
        'tr',
      );
      expect(
        _nativeKeep(
          _rowParagraph(markedRows.first),
        )?.getAttribute('val', namespaceUri: _w),
        '1',
      );
      final reopened = WordDeserializer().readBytes(marked.save());
      final table = _table(reopened);
      expect(table.properties.keepTogether, isTrue);
      expect(table.rows.map((row) => row.cantSplit), [false, true, false]);
      final rowZero =
          table.rows.first.cells.single.blocks.single as WmlParagraph;
      expect(rowZero.properties.keepWithNext, isFalse);
      table.properties.keepTogether = false;

      final disabled = OpcPackage.openBytes(
        WordSerializer().writeBytes(reopened),
      );
      final rows = _wordChildren(
        _wordChildren(_body(disabled), 'tbl').single,
        'tr',
      );
      expect(
        _nativeKeep(
          _rowParagraph(rows.first),
        )?.getAttribute('val', namespaceUri: _w),
        'off',
      );
      expect(_nativeKeep(_rowParagraph(rows[1])), isNull);
      expect(_nativeKeep(_rowParagraph(rows[1], index: 1)), isNotNull);
      expect(rows.map((row) => _nativeCantSplit(row) != null), [
        false,
        true,
        false,
      ]);
    },
  );

  test(
    'an outer link crosses an inner table and stays scoped to the kept rows',
    () {
      final document = _document();
      final outer = _table(document);
      final inner = _table(_document(keep: false, rowCount: 2));
      outer.rows.first.cells.single.blocks.insert(0, inner);
      final package = OpcPackage.openBytes(
        WordSerializer().writeBytes(document),
      );
      final outerXml = _wordChildren(_body(package), 'tbl').single;
      final outerRows = _wordChildren(outerXml, 'tr');
      final outerCell = _wordChildren(outerRows.first, 'tc').single;
      final nestedRows = _wordChildren(
        _wordChildren(outerCell, 'tbl').single,
        'tr',
      );
      expect(nestedRows.map(_nativeCantSplit), everyElement(isNotNull));
      expect(
        nestedRows.map((row) => _nativeKeep(_rowParagraph(row))),
        everyElement(isNotNull),
      );
      expect(_nativeKeep(_rowParagraph(outerRows.last)), isNull);

      final reopened = WordDeserializer().readBytes(package.save());
      final innerReopened =
          _table(reopened).rows.first.cells.single.blocks.first as WmlTable;
      expect(WordTable.keepsTogether(innerReopened), isFalse);
      expect(
        innerReopened.rows.map((row) => row.cantSplit),
        everyElement(isFalse),
      );
      expect(
        WordTree.paragraphs([
          innerReopened,
        ]).map((p) => p.properties.keepWithNext),
        everyElement(isFalse),
      );
    },
  );

  test(
    'native Word keep chains paginate after custom metadata is removed',
    () async {
      final path = Platform.environment['CRISP_WRITER_WORD_RESAVED_FIXTURE'];
      final package = OpcPackage.openBytes(
        path == null
            ? WordSerializer().writeBytes(_document())
            : File(path).readAsBytesSync(),
      );
      final part = package.getPart('/word/document.xml')!;
      if (path == null) {
        final xml = XmlDocument.parse(part.readText());
        void dropMetadata(XmlElement element) {
          element.attributes.removeWhere(
            (attribute) =>
                attribute.namespaceUri ==
                'urn:crispoffice:xmlns:word-table:1.0',
          );
          for (final child in element.childElements) {
            dropMetadata(child);
          }
        }

        dropMetadata(xml.root!);
        part.writeText(xml.toXmlString());
      }
      final reopened = WordDeserializer().readBytes(package.save());
      final table = _table(reopened);
      expect(table.properties.keepTogether, isFalse);
      expect(WordTable.keepsTogether(table), isTrue);
      expect(_rows(_layout(reopened)).first, isEmpty);
      expect(_rows(_layout(reopened))[1].map((box) => box.tableRow), [0, 1, 2]);
      final odt = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(reopened),
      );
      expect(_table(odt).properties.keepTogether, isTrue);
      final lastParagraph =
          table.rows.last.cells.single.blocks.single as WmlParagraph;
      lastParagraph.properties.keepWithNext = true;
      expect(WordTable.keepsTogether(table), isFalse);
    },
  );

  test('a table that fits moves to a fresh page with the header and body', () {
    final unmarked = _rows(_layout(_document(keep: false)));
    expect(unmarked.first, isNotEmpty);
    final marked = _rows(_layout(_document()));
    expect(marked.first, isEmpty);
    expect(marked[1].map((box) => box.tableRow), [0, 1, 2]);
  });

  test('a table can move into the next column on the same page', () {
    final document = _document(columns: 2);
    final rows = _rows(_layout(document)).first;
    expect(rows.map((box) => box.tableRow), [0, 1, 2]);
    for (final row in rows) {
      expect(row.x, closeTo(document.sections.single.columnOriginX(1), .01));
    }
  });

  test('an early footnote leaves room for the rest of a kept table', () {
    final document = _document();
    final first =
        _table(document).rows.first.cells.single.blocks.single as WmlParagraph;
    first.inlines.add(WmlRun(text: '1', noteRefId: 1));
    document.footnotes.add(
      WmlNote(
        id: 1,
        endnote: false,
        addReference: false,
        blocks: [
          _paragraph('NoteFirstLine'),
          _paragraph('NoteSecondLine'),
          _paragraph('NoteThirdLine'),
        ],
      ),
    );
    final rows = _rows(_layout(document));
    expect(rows.first, isEmpty);
    expect(rows[1].map((box) => box.tableRow), [0, 1, 2]);
  });

  test('oversized tables still paginate and repeat their header', () {
    final document = _document(rowCount: 9);
    final rows = _rows(_layout(document)).where((page) => page.isNotEmpty);
    expect(rows.length, greaterThan(1));
    expect(rows.map((page) => page.first.tableRow), everyElement(0));
    expect(rows.expand((page) => page.map((box) => box.tableRow)).toSet(), {
      0,
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      8,
    });
  });

  test(
    'DOCX and ODT retain table pagination independently of row options',
    () async {
      final document = _document();
      _table(document).rows[1].cantSplit = true;
      final docx = WordSerializer().writeBytes(document);
      final odt = OdtDocumentWriter.writeBytes(document);
      for (final reopened in [
        WordDeserializer().readBytes(docx),
        await OdtDocumentReader.readBytes(odt),
      ]) {
        final table = _table(reopened);
        expect(table.properties.keepTogether, isTrue);
        expect(table.rows.map((row) => row.cantSplit), [false, true, false]);
        expect(_rows(_layout(reopened)).first, isEmpty);
        table.properties.keepTogether = false;
        expect(_rows(_layout(reopened)).first, isNotEmpty);
      }
      if (Platform.environment['CRISP_WRITER_KEEP_TABLE_FIXTURE']
          case final prefix?) {
        File('$prefix.odt').writeAsBytesSync(odt);
        File('$prefix.docx').writeAsBytesSync(docx);
        _table(document).properties.keepTogether = false;
        File(
          '$prefix-split.docx',
        ).writeAsBytesSync(WordSerializer().writeBytes(document));
        File(
          '$prefix-split.odt',
        ).writeAsBytesSync(OdtDocumentWriter.writeBytes(document));
      }
    },
  );
}
