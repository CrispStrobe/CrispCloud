import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

import 'support/zotero_converter_fixtures.dart';

const _ns =
    'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" '
    'xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" '
    'xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" '
    'xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" '
    'xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0"';

Uint8List _input({
  String defaults = '',
  String parent = '',
  String child = '',
  String? second,
  String? borderModel = 'collapsing',
  bool merged = false,
  String covered = '',
}) {
  String style(String name, String properties, {String? parentName}) =>
      '<style:style style:name="$name" style:family="table-cell" '
      '${parentName == null ? '' : 'style:parent-style-name="$parentName"'}>'
      '<style:table-cell-properties $properties/></style:style>';
  final zip = ZipWriter();
  zip.addFile(
    'mimetype',
    utf8.encode('application/vnd.oasis.opendocument.text'),
    store: true,
  );
  zip.addFile(
    'styles.xml',
    utf8.encode(
      '<office:document-styles $_ns><office:styles>'
      '<style:default-style style:family="table-cell">'
      '<style:table-cell-properties $defaults/></style:default-style>'
      '<style:default-style style:family="table">'
      '<style:table-properties '
      '${borderModel == null ? '' : 'table:border-model="$borderModel"'}/>'
      '</style:default-style>${style('Parent', parent)}'
      '${style('Unused', 'fo:border="malformed"')}'
      '</office:styles></office:document-styles>',
    ),
  );
  zip.addFile(
    'content.xml',
    utf8.encode(
      '<office:document-content $_ns><office:automatic-styles>'
      '${style('Child', child, parentName: 'Parent')}'
      '${style('Second', second ?? child, parentName: 'Parent')}'
      '${style('Covered', covered)}'
      '<style:style style:name="Column" style:family="table-column">'
      '<style:table-column-properties style:column-width="120pt"/>'
      '</style:style></office:automatic-styles><office:body><office:text>'
      '<table:table><table:table-column table:style-name="Column" '
      'table:number-columns-repeated="2"/><table:table-row>'
      '<table:table-cell table:style-name="Child" '
      '${merged ? 'table:number-columns-spanned="2"' : ''}>'
      '<text:p>First cell</text:p></table:table-cell>'
      '${merged ? '<table:covered-table-cell table:style-name="Covered"/>' : '<table:table-cell table:style-name="Second"><text:p>Second cell</text:p></table:table-cell>'}'
      '</table:table-row></table:table>'
      '</office:text></office:body></office:document-content>',
    ),
  );
  return zip.close();
}

List<bool> _sides(WmlTable table, WmlTableCell cell) => [
  cell.borderTop ?? table.properties.borders,
  cell.borderRight ?? table.properties.borders,
  cell.borderBottom ?? table.properties.borders,
  cell.borderLeft ?? table.properties.borders,
];

List<WmlTable> _tables(WmlDocument document) {
  final result = <WmlTable>[];
  void walk(Iterable<WmlBlock> blocks) {
    for (final block in blocks) {
      if (block is! WmlTable) continue;
      result.add(block);
      for (final row in block.rows) {
        for (final cell in row.cells) {
          walk(cell.blocks);
        }
      }
    }
  }

  for (final section in document.sections) {
    walk(section.blocks);
  }
  return result;
}

List<Object?> _geometry(WmlDocument document) => [
  for (final table in _tables(document))
    {
      'width': table.properties.borderWidth,
      'color': table.properties.borderColor ?? '000000',
      'margin': table.properties.cellMargin,
      'grid': table.grid,
      'cells': [
        for (final row in table.rows)
          for (final cell in row.cells)
            {
              'span': cell.gridSpan,
              'merge': cell.vMerge.name,
              'sides': _sides(table, cell),
            },
      ],
    },
];

WmlParagraph _cited(String id) {
  final paragraph = WmlParagraph(inlines: [WmlRun(text: 'Source ')]);
  WordZotero.insertCitation(
    paragraph,
    ZoteroCitation.fromJson({
      'citationID': id,
      'citationItems': [
        {
          'id': 'http://zotero.org/users/42/items/ABCD1234',
          'uris': ['http://zotero.org/users/42/items/ABCD1234'],
          'locator': '12–14',
          'prefix': 'see ',
          'future': {'keep': true},
        },
      ],
      'properties': {'plainCitation': '($id)'},
    }),
  );
  return paragraph;
}

WmlDocument _document({bool inherit = true}) => WmlDocument(
  zoteroDocumentData: jsonEncode({
    'dataVersion': 4,
    'style': {'styleID': 'http://www.zotero.org/styles/apa'},
    'prefs': {'fieldType': 'Field', 'noteType': 0},
  }),
  sections: [
    WmlSection(
      blocks: [
        WmlTable(
          grid: [120, 120],
          properties: WmlTableProps(
            borders: inherit,
            borderColor: '123456',
            borderWidth: 1.25,
            cellMargin: 4,
          ),
          rows: [
            for (final continuation in [false, true])
              WmlTableRow(
                cells: [
                  WmlTableCell(
                    width: 240,
                    gridSpan: 2,
                    vMerge: continuation ? WmlVMerge.cont : WmlVMerge.restart,
                    borderTop: false,
                    borderRight: true,
                    borderBottom: true,
                    borderLeft: false,
                    blocks: [continuation ? WmlParagraph() : _cited('merged')],
                  ),
                ],
              ),
            WmlTableRow(
              cells: [
                WmlTableCell(
                  width: 120,
                  blocks: [
                    WmlTable(
                      grid: [80],
                      properties: WmlTableProps(
                        borderColor: 'A0B1C2',
                        borderWidth: 0.375,
                        cellMargin: 3,
                      ),
                      rows: [
                        WmlTableRow(
                          cells: [
                            WmlTableCell(
                              width: 80,
                              borderRight: false,
                              blocks: [_cited('nested')],
                            ),
                          ],
                        ),
                      ],
                    ),
                    WmlParagraph(),
                  ],
                ),
                WmlTableCell(width: 120, blocks: [WmlParagraph()]),
              ],
            ),
          ],
        ),
      ],
    ),
  ],
);

WmlDocument _docx(WmlDocument document) =>
    WordDeserializer().readBytes(WordSerializer().writeBytes(document));

void main() {
  test(
    'resolves inherited border shorthands and explicit side overrides',
    () async {
      final document = await OdtDocumentReader.readBytes(
        _input(
          defaults: 'fo:border="2pt solid #A0B0C0" fo:padding="4pt"',
          parent: 'fo:border="1.25pt solid #123456" fo:border-left="none"',
          child: 'fo:border-top="none"',
          second: 'fo:border="none" fo:border-right="1.25pt solid #123456"',
        ),
      );
      final table = _tables(document).single;
      expect(table.properties.borderColor, '123456');
      expect(table.properties.borderWidth, 1.25);
      expect(table.properties.cellMargin, 4);
      expect(_sides(table, table.rows.single.cells.first), [
        false,
        true,
        true,
        false,
      ]);
      expect(_sides(table, table.rows.single.cells.last), [
        false,
        true,
        false,
        false,
      ]);
      expect(_geometry(_docx(document)), _geometry(document));
    },
  );

  test(
    'child shorthand resets earlier sides regardless of XML attribute order',
    () async {
      final document = await OdtDocumentReader.readBytes(
        _input(
          parent: 'fo:border-top="1pt solid #123456"',
          child: 'fo:border-left="0.5pt solid #123456" fo:border="none"',
        ),
      );
      final table = _tables(document).single;
      expect(table.properties.borderWidth, 0.5);
      expect(_sides(table, table.rows.single.cells.first), [
        false,
        false,
        false,
        true,
      ]);
    },
  );

  test(
    'borderless tables retain sparse disabled sides in either style-cache order',
    () async {
      for (final model in [null, 'separating', 'collapsing']) {
        for (final explicit in ['fo:border="none"', 'fo:border-top="none"']) {
          for (final explicitFirst in [false, true]) {
            var document = await OdtDocumentReader.readBytes(
              _input(
                borderModel: model,
                child: explicitFirst ? explicit : '',
                second: explicitFirst ? '' : explicit,
              ),
            );
            for (var cycle = 0; cycle < 2; cycle++) {
              final table = _tables(document).single;
              final absent = table.rows.single.cells[explicitFirst ? 1 : 0];
              final disabled = table.rows.single.cells[explicitFirst ? 0 : 1];
              expect(table.properties.borders, isFalse);
              expect(absent.borderTop, isNull);
              expect(absent.borderRight, isNull);
              expect(disabled.borderTop, isFalse);
              expect(
                disabled.borderRight,
                explicit.contains('border-top') ? isNull : isFalse,
              );
              document = await OdtDocumentReader.readBytes(
                OdtDocumentWriter.writeEditableZoteroBytes(document),
              );
            }
          }
        }
      }
    },
  );

  test(
    'matching or absent covered borders preserve the merged owner',
    () async {
      for (final covered in ['', 'fo:border="1pt solid #123456"']) {
        final document = await OdtDocumentReader.readBytes(
          _input(
            child: 'fo:border="1pt solid #123456"',
            merged: true,
            covered: covered,
          ),
        );
        final table = _tables(document).single;
        expect(table.rows.single.cells.single.gridSpan, 2);
        expect(_sides(table, table.rows.single.cells.single), [
          true,
          true,
          true,
          true,
        ]);
      }
    },
  );

  for (final inherit in [false, true]) {
    test(
      'merged nested citations retain strokes, masks and margins through exchange inherit=$inherit',
      () async {
        final original = _document(inherit: inherit);
        final expectedGeometry = _geometry(original);
        final expectedFields = WordZotero.fields(
          original,
        ).map((field) => field.citation!.toJson()).toList();
        final preferences = WordZoteroDocumentData.read(original);
        var document = original;
        for (var cycle = 0; cycle < 3; cycle++) {
          final bytes = OdtDocumentWriter.writeEditableZoteroBytes(document);
          final xml = OpcPackage.openBytes(
            bytes,
          ).getPart('/content.xml')!.readText();
          expect(xml, contains('table:border-model="collapsing"'));
          expect(xml, contains('1.250pt solid #123456'));
          expect(xml, contains('0.375pt solid #A0B1C2'));
          expect(xml, contains('fo:border-top="none"'));
          document = await OdtDocumentReader.readBytes(bytes);
          expect(_geometry(document), expectedGeometry);
          expect(
            WordZotero.fields(
              document,
            ).map((field) => field.citation!.toJson()),
            expectedFields,
          );
          expect(
            WordZotero.fields(document).every((field) => field.canEdit),
            isTrue,
          );
          expect(WordZoteroDocumentData.read(document), preferences);
          expect(WordFieldSpans.unbalanced(document), isEmpty);
          document = _docx(document);
          expect(_geometry(document), expectedGeometry);
        }
        expect(_geometry(original), expectedGeometry);
        expect(
          WordZotero.fields(original).map((field) => field.citation!.toJson()),
          expectedFields,
        );
      },
    );
  }

  test(
    'native layout retains nested ink and paints the merged edge once',
    () async {
      final original = _document();
      final document = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeEditableZoteroBytes(original),
      );
      final tables = _tables(document);
      final frames = WordLayoutEngine(font: null)
          .layout(document)
          .pages
          .expand((page) => page.frames)
          .where((frame) => frame.table != null && frame.height > 0)
          .toList();
      final outer = frames.firstWhere(
        (frame) => identical(frame.table, tables.first) && frame.tableRow == 0,
      );
      expect(outer.strokeColor, '123456');
      expect(outer.strokeWidth, 1.25);
      expect(
        [
          outer.strokeTop,
          outer.strokeRight,
          outer.strokeBottom,
          outer.strokeLeft,
        ],
        [false, true, false, false],
      );
      final sharedY = outer.y + outer.height;
      final shared =
          frames
              .where((frame) => identical(frame.table, tables.first))
              .expand((frame) => frame.tableBorderSegments())
              .where(
                (line) =>
                    (line.y1 - sharedY).abs() < 0.00001 &&
                    (line.y2 - sharedY).abs() < 0.00001,
              )
              .toList()
            ..sort((a, b) => a.x1.compareTo(b.x1));
      expect(shared, hasLength(2));
      expect(shared.map((line) => line.color), everyElement('123456'));
      expect(shared.first.x1, outer.x);
      expect(shared.first.x2, shared.last.x1);
      expect(shared.last.x2, outer.x + outer.width);
      final inner = frames.singleWhere(
        (frame) => identical(frame.table, tables.last),
      );
      expect(inner.strokeColor, 'A0B1C2');
      expect(inner.strokeWidth, 0.375);
      expect(
        [
          inner.strokeTop,
          inner.strokeRight,
          inner.strokeBottom,
          inner.strokeLeft,
        ],
        [true, false, true, true],
      );
    },
  );

  for (final cycle in [1, 2]) {
    test(
      'retained Writer DOCX cell cycle $cycle reopens as editable ODT and refreshes',
      () async {
        final bytes = File(
          '$zoteroConverterFixtureRoot/docx-cycle-$cycle/cell.docx',
        ).readAsBytesSync();
        final original = Uint8List.fromList(bytes);
        var document = WordDeserializer().readBytes(bytes);
        final geometry = _geometry(document);
        final sourceTable = _tables(document).single;
        for (final cell in sourceTable.rows.single.cells) {
          // The retained raw DOCX declares top/start/bottom/end as single.
          // Assert this independently of the native snapshot to catch alias loss.
          expect(_sides(sourceTable, cell), [true, true, true, true]);
        }
        expectConverterSnapshot(document, 'cell');
        document = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeEditableZoteroBytes(document),
        );
        expectConverterSnapshot(document, 'cell');
        expect(_geometry(document), geometry);
        const id = 'border-refresh';
        final session = WordZoteroCitingSession(
          document: document,
          documentId: id,
          insertionParagraph: document.paragraphs.first,
        );
        Object? call(String command, [List<Object?> args = const []]) =>
            session.handle(command, [id, ...args]);
        final fields = (call('Document.getFields', ['Http']) as List<Object?>)
            .cast<Map<String, Object>>();
        final originalFields = WordZotero.fields(document);
        for (var i = 0; i < fields.length; i++) {
          final citation = originalFields[i].citation!.withItems(
            originalFields[i].citation!.items,
            plainCitation: '(Updated ${i + 1})',
            noteIndex: 0,
          );
          call('Field.setCode', [
            fields[i]['id'],
            'ITEM CSL_CITATION ${jsonEncode(citation.toJson())}',
          ]);
          call('Field.setText', [
            fields[i]['id'],
            '<i>(Updated ${i + 1})</i>',
            true,
          ]);
        }
        expectConverterSnapshot(document, 'cell');
        call('Document.complete');
        session.apply();
        for (var save = 0; save < 2; save++) {
          expect(_geometry(document), geometry);
          final actual = WordZotero.fields(document);
          expect(actual.map((field) => field.cachedText), [
            '(Updated 1)',
            '(Updated 2)',
          ]);
          expect(actual.map((field) => field.citation!.citationId), [
            'FIRST1',
            'SECOND2',
          ]);
          expect(
            actual.every(
              (field) =>
                  field.canEdit &&
                  converterStory(document, 'cell').contains(field.paragraph),
            ),
            isTrue,
          );
          document = await OdtDocumentReader.readBytes(
            OdtDocumentWriter.writeEditableZoteroBytes(_docx(document)),
          );
        }
        expect(_geometry(document), geometry);
        expect(bytes, original);
      },
    );
  }

  final refused = <String, Uint8List Function()>{
    'unspecified visible model': () =>
        _input(borderModel: null, child: 'fo:border="1pt solid #123456"'),
    'different covered stroke': () => _input(
      child: 'fo:border="1pt solid #123456"',
      merged: true,
      covered: 'fo:border="2pt solid #123456"',
    ),
    'different covered pattern': () => _input(
      child: 'fo:border="1pt dotted #123456"',
      merged: true,
      covered: 'fo:border="1pt dashed #123456"',
    ),
    'covered edge erases visible owner': () => _input(
      child: 'fo:border="1pt solid #123456"',
      merged: true,
      covered: 'fo:border-left="none"',
    ),
    for (final border in [
      '1pt groove #123456',
      '0pt solid #123456',
      '0.1pt solid #123456',
      '13pt solid #123456',
      '1pt solid red',
      '1pt solid #12345678',
      'NaNpt solid #123456',
    ])
      'unsupported $border': () => _input(child: 'fo:border="$border"'),
    'unequal double border components': () => _input(
      child:
          'fo:border="3pt double #123456" '
          'style:border-line-width="0.5pt 1pt 1.5pt"',
    ),
    'incomplete double border components': () => _input(
      child:
          'fo:border="3pt double #123456" '
          'style:border-line-width="1pt 1pt"',
    ),
    'baseline cell alignment': () =>
        _input(child: 'style:vertical-align="baseline"'),
  };
  for (final entry in refused.entries) {
    test('refuses ${entry.key} without changing input', () async {
      final bytes = entry.value();
      final original = Uint8List.fromList(bytes);
      await expectLater(
        OdtDocumentReader.readBytes(bytes),
        throwsA(anyOf(isA<UnsupportedError>(), isA<FormatException>())),
      );
      expect(bytes, original);
    });
  }

  test('ordinary ODT preserves custom widths, and DOCX uses eighths', () async {
    final doc = await OdtDocumentReader.readBytes(
      _input(
        child: 'fo:border-top="0.012cm solid #FF0000"',
        second: 'fo:border-top="1.07pt dashed #0000FF"',
      ),
    );
    List<(String?, double?)> ink(WmlDocument document) => [
      for (final cell in _tables(document).single.rows.single.cells)
        (
          cell.borders[WmlCellEdge.top]?.color,
          cell.borders[WmlCellEdge.top]?.width,
        ),
    ];
    final before = ink(doc);
    expect(before.first.$2, closeTo(0.012 * 72 / 2.54, 0.000001));
    expect(before.last, ('0000FF', 1.07));
    final odt = OdtDocumentWriter.writeBytes(doc);
    final reopened = await OdtDocumentReader.readBytes(odt);
    expect(ink(reopened).first.$1, 'FF0000');
    expect(ink(reopened).first.$2, closeTo(before.first.$2!, 0.000001));
    expect(ink(reopened).last, before.last);
    final docx = WordSerializer().writeBytes(doc);
    expect(ink(WordDeserializer().readBytes(docx)), [
      ('FF0000', 0.375),
      ('0000FF', 1.125),
    ]);
    if (Platform.environment['CRISP_WRITER_SHARED_BORDER_DIR']
        case final dir?) {
      File('$dir/custom-width.odt').writeAsBytesSync(odt);
      File('$dir/custom-width.docx').writeAsBytesSync(docx);
      File(
        '$dir/crisp-custom-width.pdf',
      ).writeAsBytesSync(OfficePdfExport.word(doc));
    }
  });

  test(
    'custom widths survive equal and asymmetric double ODT borders',
    () async {
      final doc = await OdtDocumentReader.readBytes(
        _input(
          child: 'fo:border-top="1.07pt double #FF0000"',
          second:
              'fo:border-top="4.58pt double #0000FF" '
              'style:border-line-width-top="1.145pt 1.145pt 2.29pt"',
        ),
      );
      final odt = OdtDocumentWriter.writeBytes(doc);
      final reopened = await OdtDocumentReader.readBytes(odt);
      final strokes = _tables(reopened).single.rows.single.cells
          .map((cell) => cell.borders[WmlCellEdge.top]!)
          .toList();
      expect(strokes.map((stroke) => stroke.style), [
        'double',
        'thinThickMediumGap',
      ]);
      expect(strokes.first.width, closeTo(1.07, 0.000001));
      expect(strokes.last.width, closeTo(2.29, 0.000001));
    },
  );

  test('separating ODT draws both facing borders inside their cells', () async {
    final doc = await OdtDocumentReader.readBytes(
      _input(
        borderModel: 'separating',
        child: 'fo:border-right="2pt solid #FF0000"',
        second: 'fo:border-left="3pt solid #0000FF"',
      ),
    );
    final odt = OdtDocumentWriter.writeBytes(doc);
    final reopened = await OdtDocumentReader.readBytes(odt);
    for (final source in [doc, reopened]) {
      final table = _tables(source).single;
      expect(table.properties.separateCellBorders, isTrue);
      expect(table.properties.cellSpacingTwips, isNull);
      final boxes = WordLayoutEngine(font: null)
          .layout(source)
          .pages
          .single
          .frames
          .where((box) => box.kind == LaidOutBoxKind.tableCell)
          .toList();
      final seam = boxes.first.x + boxes.first.width;
      expect(boxes.last.x, closeTo(seam, .001));
      final red = boxes.first.tableBorderSegments().single;
      final blue = boxes.last.tableBorderSegments().single;
      expect((red.color, red.weight, red.x1), ('FF0000', 2, seam - 1));
      expect((blue.color, blue.weight, blue.x1), ('0000FF', 3, seam + 1.5));
    }
    if (Platform.environment['CRISP_WRITER_SHARED_BORDER_DIR']
        case final dir?) {
      File('$dir/independent-edges.odt').writeAsBytesSync(odt);
      File(
        '$dir/crisp-independent-edges.pdf',
      ).writeAsBytesSync(OfficePdfExport.word(reopened));
    }
  });

  test('cell alignment inherits and can reset to top', () async {
    final document = await OdtDocumentReader.readBytes(
      _input(
        defaults: 'style:vertical-align="bottom"',
        parent: 'style:vertical-align="middle"',
        child: '',
        second: 'style:vertical-align="auto"',
      ),
    );
    expect(
      _tables(
        document,
      ).single.rows.single.cells.map((cell) => cell.verticalAlignment),
      [WmlCellVerticalAlignment.center, WmlCellVerticalAlignment.top],
    );
  });

  test('double borders resolve component widths through cell styles', () async {
    final document = await OdtDocumentReader.readBytes(
      _input(
        defaults: 'style:border-line-width="1pt 1pt 1pt"',
        parent: 'fo:border-top="6pt double #FF0000"',
        child: 'style:border-line-width-top="2pt 2pt 2pt"',
        second: 'fo:border-top="1pt solid #0000FF"',
      ),
    );
    final cells = _tables(document).single.rows.single.cells;
    expect(cells.first.borders[WmlCellEdge.top]?.width, 6);
    expect(cells.last.borders[WmlCellEdge.top]?.width, 1);
    final shorthand = await OdtDocumentReader.readBytes(
      _input(child: 'fo:border-top="3pt double #FF0000"'),
    );
    expect(_tables(shorthand).single.properties.borderStyle, 'double');
  });

  test('vertical cell alignment and double borders round trip', () async {
    final document = WmlDocument();
    final row = WmlTableRow(
      height: 96,
      heightIsExact: true,
      cells: [
        for (final (label, alignment) in _alignedCells)
          WmlTableCell(
            blocks: [
              WmlParagraph(inlines: [WmlRun(text: label)]),
            ],
            verticalAlignment: alignment,
            borderTop: alignment != WmlCellVerticalAlignment.bottom,
            borders: {
              if (alignment == WmlCellVerticalAlignment.center)
                WmlCellEdge.top: const WmlCellBorder(
                  style: 'double',
                  color: 'FF0000',
                  width: 6,
                )
              else if (alignment == WmlCellVerticalAlignment.top)
                WmlCellEdge.top: const WmlCellBorder(
                  style: 'single',
                  color: '0000FF',
                  width: 3,
                ),
            },
          ),
      ],
    );
    document.sections.first.blocks.add(
      WmlTable(
        grid: [110, 110, 110],
        properties: WmlTableProps(borders: false, fixedLayout: true),
        rows: [row],
      ),
    );
    final docx = WordSerializer().writeBytes(document);
    final reopened = WordDeserializer().readBytes(docx);
    final ordinary = OdtDocumentWriter.writeBytes(reopened);
    for (final bytes in [
      ordinary,
      OdtDocumentWriter.writeEditableZoteroBytes(reopened),
    ]) {
      final xml = utf8.decode(ZipReader.fromBytes(bytes).read('content.xml'));
      expect(
        xml,
        contains(
          'style:border-line-width-top="2.000000pt 2.000000pt 2.000000pt"',
        ),
      );
      expect(xml, contains('style:vertical-align="middle"'));
      final imported = await OdtDocumentReader.readBytes(bytes);
      _expectAlignmentAndDoubleBorder(imported);
      _expectAlignmentAndDoubleBorder(_docx(imported));
    }
    if (Platform.environment['CRISP_WRITER_DOUBLE_BORDER_DIR']
        case final dir?) {
      File('$dir/odt-double.odt').writeAsBytesSync(ordinary);
      File('$dir/odt-double-docx.docx').writeAsBytesSync(docx);
      File('$dir/crisp-odt-double.pdf').writeAsBytesSync(
        OfficePdfExport.word(await OdtDocumentReader.readBytes(ordinary)),
      );
    }
  });

  test(
    'asymmetric doubles retain six native presets and component widths',
    () async {
      final document = WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              WmlTable(
                grid: [110, 110],
                properties: WmlTableProps(borders: false, fixedLayout: true),
                rows: [
                  for (
                    var index = 0;
                    index < _asymmetricBorders.length;
                    index += 2
                  )
                    WmlTableRow(
                      height: 42,
                      heightIsExact: true,
                      cells: [
                        for (final (column, (style, _, _, _))
                            in _asymmetricBorders.skip(index).take(2).indexed)
                          WmlTableCell(
                            borderTop: true,
                            borders: {
                              WmlCellEdge.top: WmlCellBorder(
                                style: style,
                                color: column == 0 ? 'FF0000' : '0000FF',
                                width: 4,
                              ),
                            },
                            blocks: [
                              WmlParagraph(
                                inlines: [
                                  WmlRun(text: 'Cell${index + column + 1}'),
                                ],
                              ),
                            ],
                          ),
                      ],
                    ),
                ],
              ),
            ],
          ),
        ],
      );
      final docx = WordSerializer().writeBytes(document);
      final source = WordDeserializer().readBytes(docx);
      _expectAsymmetricBorders(source);
      final odt = OdtDocumentWriter.writeBytes(source);
      for (final bytes in [
        odt,
        OdtDocumentWriter.writeEditableZoteroBytes(source),
      ]) {
        final imported = await OdtDocumentReader.readBytes(bytes);
        _expectAsymmetricBorders(imported);
        _expectAsymmetricBorders(_docx(imported));
      }
      if (Platform.environment['CRISP_WRITER_ASYMMETRIC_BORDER_DIR']
          case final dir?) {
        File('$dir/asymmetric.odt').writeAsBytesSync(odt);
        File('$dir/asymmetric-docx.docx').writeAsBytesSync(docx);
        File(
          '$dir/crisp-asymmetric.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(source));
      }
    },
  );

  if (Platform.environment['CRISP_WRITER_ASYMMETRIC_BORDER_RESAVED']
      case final path?) {
    test('LibreOffice resaves native asymmetric border geometry', () async {
      _expectAsymmetricBorders(
        await OdtDocumentReader.readBytes(File(path).readAsBytesSync()),
      );
    });
  }

  test('collapsed asymmetric stroke keeps its source side orientation', () {
    final table = WmlTable(
      grid: [140],
      properties: WmlTableProps(borders: false),
      rows: [
        WmlTableRow(
          cells: [
            WmlTableCell(
              borderBottom: true,
              borders: {
                WmlCellEdge.bottom: const WmlCellBorder(
                  style: 'thinThickMediumGap',
                  color: 'FF0000',
                  width: 4,
                ),
              },
              blocks: [
                WmlParagraph(inlines: [WmlRun(text: 'Source')]),
              ],
            ),
          ],
        ),
        WmlTableRow(
          cells: [
            WmlTableCell(blocks: [WmlParagraph()]),
          ],
        ),
      ],
    );
    final document = WmlDocument(
      sections: [
        WmlSection(blocks: [table]),
      ],
    );
    final frames = WordLayoutEngine(
      font: null,
    ).layout(document).pages.single.frames;
    final strokes =
        frames
            .expand((frame) => frame.tableBorderSegments())
            .where((line) => line.color == 'FF0000')
            .toList()
          ..sort((a, b) => a.y1.compareTo(b.y1));
    expect(strokes.map((line) => line.weight), [2, 4]);
    expect(strokes[1].y1 - strokes[0].y1, 5);
  });

  if (Platform.environment['CRISP_WRITER_DOUBLE_BORDER_RESAVED']
      case final path?) {
    test(
      'LibreOffice-resaved cells retain alignment and double borders',
      () async {
        _expectAlignmentAndDoubleBorder(
          await OdtDocumentReader.readBytes(File(path).readAsBytesSync()),
        );
      },
    );
  }

  test(
    'patterned strokes and fixed widths survive DOCX and ODT export',
    () async {
      final document = await OdtDocumentReader.readBytes(
        _input(
          child:
              'fo:border-top="1.25pt dashed #FF0000" '
              'fo:border-right="2pt solid #006600"',
          second: 'fo:border-top="3pt dotted #0000FF"',
        ),
      );
      WordTable.autoFit(_tables(document).single, WordTableAutoFit.fixed);
      final docx = WordSerializer().writeBytes(document);
      final reopened = WordDeserializer().readBytes(docx);
      final ordinary = OdtDocumentWriter.writeBytes(reopened);
      final editable = OdtDocumentWriter.writeEditableZoteroBytes(reopened);
      for (final bytes in [ordinary, editable]) {
        final xml = utf8.decode(ZipReader.fromBytes(bytes).read('content.xml'));
        expect(xml, contains('style:width="240.00pt"'));
        expect(xml, contains('fo:border-top="1.250pt dashed #FF0000"'));
        expect(xml, contains('fo:border-top="3.000pt dotted #0000FF"'));
        _expectPatternedFixed(await OdtDocumentReader.readBytes(bytes));
      }
      _expectPatternedFixed(reopened);
      if (Platform.environment['CRISP_WRITER_PATTERN_BORDER_DIR']
          case final dir?) {
        File('$dir/odt-patterned.odt').writeAsBytesSync(ordinary);
        File('$dir/odt-patterned-docx.docx').writeAsBytesSync(docx);
        File(
          '$dir/crisp-odt-patterned.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(reopened));
      }
    },
  );

  if (Platform.environment['CRISP_WRITER_PATTERN_BORDER_RESAVED']
      case final path?) {
    test('LibreOffice-resaved patterns reopen as a fixed grid', () async {
      _expectPatternedFixed(
        await OdtDocumentReader.readBytes(File(path).readAsBytesSync()),
      );
    });
  }

  test('a uniform dotted grid keeps its native table-level pattern', () async {
    final document = await OdtDocumentReader.readBytes(
      _input(child: 'fo:border="2pt dotted #006600"'),
    );
    final saved = _docx(document);
    expect(_tables(saved).single.properties.borderStyle, 'dotted');
    final xml = utf8.decode(
      ZipReader.fromBytes(
        OdtDocumentWriter.writeBytes(saved),
      ).read('content.xml'),
    );
    expect(xml, contains('2.000pt dotted #006600'));
  });

  test(
    'dash-dot and dash-dot-dot strokes survive both document formats',
    () async {
      final doc = await OdtDocumentReader.readBytes(
        _input(
          child:
              'fo:border-top="1.25pt dash-dot #FF0000" '
              'fo:border-right="2pt solid #006600"',
          second: 'fo:border-top="3pt dash-dot-dot #0000FF"',
        ),
      );
      WordTable.autoFit(_tables(doc).single, WordTableAutoFit.fixed);
      final docx = WordSerializer().writeBytes(doc);
      final reopened = WordDeserializer().readBytes(docx);
      final ordinary = OdtDocumentWriter.writeBytes(reopened);
      for (final bytes in [
        ordinary,
        OdtDocumentWriter.writeEditableZoteroBytes(reopened),
      ]) {
        final xml = utf8.decode(ZipReader.fromBytes(bytes).read('content.xml'));
        expect(xml, contains('1.250pt dash-dot #FF0000'));
        expect(xml, contains('3.000pt dash-dot-dot #0000FF'));
        _expectPatternedFixed(
          await OdtDocumentReader.readBytes(bytes),
          first: 'dotDash',
          last: 'dotDotDash',
        );
      }
      if (Platform.environment['CRISP_WRITER_DECORATIVE_BORDER_DIR']
          case final dir?) {
        File('$dir/odt-patterned.odt').writeAsBytesSync(ordinary);
        File('$dir/odt-patterned-docx.docx').writeAsBytesSync(docx);
        File(
          '$dir/crisp-odt-patterned.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(reopened));
      }
    },
  );

  if (Platform.environment['CRISP_WRITER_DECORATIVE_BORDER_RESAVED']
      case final path?) {
    test(
      'LibreOffice-resaved dash-dot patterns retain their native types',
      () async {
        final doc = await OdtDocumentReader.readBytes(
          File(path).readAsBytesSync(),
        );
        _expectPatternedFixed(doc, first: 'dotDash', last: 'dotDotDash');
      },
    );
  }

  test(
    'mixed colors and widths survive DOCX and both ODT export paths',
    () async {
      final document = await OdtDocumentReader.readBytes(
        _input(
          defaults: 'fo:padding="4pt"',
          parent: 'fo:border-top="1.25pt solid #FF0000"',
          child: 'fo:border-right="2pt solid #006600"',
          second: 'fo:border-top="3pt solid #0000FF" fo:border-left="none"',
        ),
      );
      final docx = WordSerializer().writeBytes(document);
      final reopened = WordDeserializer().readBytes(docx);
      final ordinary = OdtDocumentWriter.writeBytes(reopened);
      final editable = OdtDocumentWriter.writeEditableZoteroBytes(reopened);
      for (final bytes in [ordinary, editable]) {
        final xml = utf8.decode(ZipReader.fromBytes(bytes).read('content.xml'));
        expect(xml, contains('table:border-model="collapsing"'));
        expect(xml, contains('fo:border-top="1.250pt solid #FF0000"'));
        expect(xml, contains('fo:border-right="2.000pt solid #006600"'));
        expect(xml, contains('fo:border-top="3.000pt solid #0000FF"'));
        expect(xml, contains('fo:border-left="none"'));
        _expectMixedStrokes(await OdtDocumentReader.readBytes(bytes));
      }
      _expectMixedStrokes(document);
      _expectMixedStrokes(reopened);

      if (Platform.environment['CRISP_WRITER_MIXED_BORDER_DIR']
          case final dir?) {
        File('$dir/odt-mixed.odt').writeAsBytesSync(ordinary);
        File('$dir/odt-mixed-docx.docx').writeAsBytesSync(docx);
        File(
          '$dir/crisp-odt-mixed.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(reopened));
      }
    },
  );

  if (Platform.environment['CRISP_WRITER_MIXED_BORDER_RESAVED']
      case final path?) {
    test(
      'LibreOffice-resaved mixed borders reopen with both top colors',
      () async {
        final document = await OdtDocumentReader.readBytes(
          File(path).readAsBytesSync(),
        );
        _expectMixedStrokes(document);
      },
    );
  }

  group('ordinary export of suppressed shared Word borders', () {
    void check(
      String label, {
      bool rtl = false,
      bool stacked = false,
      String spelling = 'nil',
      bool spaced = false,
      bool separating = false,
      bool omitted = false,
      bool visible = false,
    }) {
      test(label, () async {
        final off = stacked
            ? WmlCellEdge.bottom
            : rtl
            ? WmlCellEdge.left
            : WmlCellEdge.right;
        final on = stacked
            ? WmlCellEdge.top
            : rtl
            ? WmlCellEdge.right
            : WmlCellEdge.left;
        final disabled = WmlTableCell(
          borderBottom: off == WmlCellEdge.bottom ? false : null,
          borderLeft: off == WmlCellEdge.left ? false : null,
          borderRight: off == WmlCellEdge.right ? false : null,
          borders: {
            if (spelling.isNotEmpty) off: WmlCellBorder(style: spelling),
          },
          blocks: [
            WmlParagraph(inlines: [WmlRun(text: 'Disabled')]),
          ],
        );
        const red = WmlCellBorder(style: 'single', color: 'FF0000', width: 3);
        final competing = WmlTableCell(
          borderTop: on == WmlCellEdge.top ? true : null,
          borderLeft: on == WmlCellEdge.left ? true : null,
          borderRight: on == WmlCellEdge.right ? true : null,
          borders: {on: red},
          blocks: [
            WmlParagraph(inlines: [WmlRun(text: 'Competing')]),
          ],
        );
        final table = WmlTable(
          grid: stacked && !omitted ? [110] : [110, 110],
          properties: WmlTableProps(
            rightToLeft: rtl,
            separateCellBorders: separating,
            borders: false,
          ),
          rows: [
            WmlTableRow(
              cells: [disabled, if (!stacked) competing],
              cellSpacingTwips: spaced ? 60 : null,
            ),
            if (stacked)
              WmlTableRow(cells: [competing], gridBefore: omitted ? 1 : 0),
          ],
        );
        final document = WmlDocument(
          sections: [
            WmlSection(blocks: [table]),
          ],
        );
        final bytes = OdtDocumentWriter.writeBytes(document);
        final xml = OpcPackage.openBytes(
          bytes,
        ).getPart('/content.xml')!.readText();
        expect(
          xml.contains('fo:border-${on.name}="3.000pt solid #FF0000"'),
          visible,
        );
        if (!visible) expect(xml, contains('fo:border-${on.name}="none"'));
        final reopened = await OdtDocumentReader.readBytes(bytes);
        final restored = _tables(reopened).single;
        final saved = restored.rows.last.cells.last;
        final restoredStroke = switch (on) {
          WmlCellEdge.top => saved.borderTop,
          WmlCellEdge.right => saved.borderRight,
          WmlCellEdge.bottom => saved.borderBottom,
          WmlCellEdge.left => saved.borderLeft,
        };
        expect(restoredStroke ?? restored.properties.borders, visible);
        if (visible) {
          expect(
            saved.borders[on]?.color ?? restored.properties.borderColor,
            'FF0000',
          );
        } else {
          expect(saved.borders[on]?.style, 'none');
        }
        expect(competing.borders[on], same(red));
      });
    }

    check('left-to-right nil');
    check('right-to-left nil', rtl: true);
    check('stacked nil', stacked: true);
    check('an explicitly disabled edge', spelling: '');
    check('none admits the other stroke', spelling: 'none', visible: true);
    check('row spacing keeps distinct edges', spaced: true, visible: true);
    check('separating keeps distinct edges', separating: true, visible: true);
    check(
      'different grid columns do not share an edge',
      stacked: true,
      omitted: true,
      visible: true,
    );
  });

  group('ordinary export of suppressed merged-edge segments', () {
    const red = WmlCellBorder(style: 'single', color: 'FF0000', width: 3);
    const blue = WmlCellBorder(style: 'single', color: '0000FF', width: 2);
    const nil = WmlCellBorder(style: 'nil');
    const off = WmlCellBorder(style: 'none');

    WmlTableCell cell(
      String label, {
      WmlCellBorder? top,
      WmlCellBorder? bottom,
      int span = 1,
    }) => WmlTableCell(
      blocks: [
        WmlParagraph(inlines: [WmlRun(text: label)]),
      ],
      borderTop: top == null ? null : top != nil && top != off,
      borderBottom: bottom == null ? null : bottom != nil && bottom != off,
      borders: {WmlCellEdge.top: ?top, WmlCellEdge.bottom: ?bottom},
    )..gridSpan = span;

    // Set the span before attaching sections, since resizing clears them.
    WmlTableCell withSections(
      WmlTableCell cell, {
      List<WordTableBorderSection> top = const [],
      List<WordTableBorderSection> bottom = const [],
    }) => cell
      ..topBorderSections = top
      ..bottomBorderSections = bottom;

    WmlDocument document(
      List<WmlTableCell> above,
      List<WmlTableCell> below, {
      List<double> grid = const [70, 90, 110],
      bool rtl = false,
      bool spaced = false,
      bool separating = false,
    }) => WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            WmlTable(
              grid: grid,
              properties: WmlTableProps(
                borders: false,
                fixedLayout: true,
                rightToLeft: rtl,
                separateCellBorders: separating,
              ),
              rows: [
                WmlTableRow(cells: above, cellSpacingTwips: spaced ? 60 : null),
                WmlTableRow(cells: below),
              ],
            ),
          ],
        ),
      ],
    );

    List<(String, int)> strokes(WmlDocument doc) {
      final edges =
          [
            for (final page in WordLayoutEngine(font: null).layout(doc).pages)
              for (final box in page.frames)
                if (box.kind == LaidOutBoxKind.tableCell)
                  for (final edge in box.tableBorderSegments())
                    if (edge.y1 == edge.y2 &&
                        (edge.color == red.color || edge.color == blue.color))
                      edge,
          ]..sort((a, b) {
            final row = a.y1.compareTo(b.y1);
            return row == 0 ? a.x1.compareTo(b.x1) : row;
          });
      return [
        for (final edge in edges) (edge.color, (edge.x2 - edge.x1).round()),
      ];
    }

    for (final rtl in [false, true]) {
      for (final mergedAbove in [false, true]) {
        test('moves two surviving strokes to smaller cells, RTL=$rtl, '
            'span above=$mergedAbove', () async {
          final edge = mergedAbove ? WmlCellEdge.bottom : WmlCellEdge.top;
          final opposing = mergedAbove ? WmlCellEdge.top : WmlCellEdge.bottom;
          final merged = cell(
            'Span',
            span: 3,
            top: mergedAbove ? null : red,
            bottom: mergedAbove ? red : null,
          );
          final peers = [
            cell('Left'),
            cell(
              'Off',
              top: mergedAbove ? nil : null,
              bottom: mergedAbove ? null : nil,
            ),
            cell('Right'),
          ];
          final doc = document(
            mergedAbove ? [merged] : peers,
            mergedAbove ? peers : [merged],
            rtl: rtl,
          );
          final bytes = OdtDocumentWriter.writeBytes(doc);
          final reopened = await OdtDocumentReader.readBytes(bytes);
          final table = _tables(reopened).single;
          final owner = table.rows[mergedAbove ? 0 : 1].cells.single;
          final recipients = table.rows[mergedAbove ? 1 : 0].cells;
          expect(owner.borders[edge]?.style, 'none');
          expect(
            recipients.map((cell) {
              final visible = mergedAbove ? cell.borderTop : cell.borderBottom;
              return (visible ?? table.properties.borders)
                  ? cell.borders[opposing]?.color ??
                        table.properties.borderColor
                  : null;
            }),
            ['FF0000', null, 'FF0000'],
          );
          expect(merged.borders[edge], same(red));
          final expected = rtl
              ? [('FF0000', 110), ('FF0000', 70)]
              : [('FF0000', 70), ('FF0000', 110)];
          expect(strokes(doc), expected);
          expect(strokes(reopened), expected);
          if (Platform.environment['CRISP_WRITER_MERGED_NIL_DIR']
              case final dir? when !rtl && mergedAbove) {
            File('$dir/merged-nil.odt').writeAsBytesSync(bytes);
            File(
              '$dir/crisp-merged-nil.pdf',
            ).writeAsBytesSync(OfficePdfExport.word(doc));
          }
        });
      }
    }

    test(
      'clips overlapping spans while retaining the other split edge',
      () async {
        final merged = withSections(
          cell('Span', span: 2, bottom: red),
          top: const [
            (start: 0, end: 1, border: blue),
            (start: 1, end: 2, border: off),
          ],
        );
        final doc = document(
          [merged, cell('End')],
          [cell('First'), cell('Off', span: 2, top: nil)],
        );
        final reopened = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(doc),
        );
        expect(strokes(doc), [('0000FF', 70), ('FF0000', 70)]);
        expect(strokes(reopened), strokes(doc));
        final owner = _tables(reopened).single.rows.first.cells.first;
        expect(owner.topBorderSections.map((part) => part.border?.style), [
          'single',
          'none',
        ]);
        expect(owner.bottomBorderSections.map((part) => part.border?.style), [
          'single',
          'none',
        ]);
      },
    );

    test('clips just the authored nil segment on an aligned span', () async {
      final upper = withSections(
        cell('Partition', span: 3),
        bottom: const [
          (start: 0, end: 1, border: nil),
          (start: 1, end: 2, border: off),
          (start: 2, end: 3, border: nil),
        ],
      );
      final doc = document([upper], [cell('Ink', span: 3, top: red)]);
      final reopened = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(doc),
      );
      expect(strokes(doc), [('FF0000', 90)]);
      expect(strokes(reopened), strokes(doc));
      expect(
        strokes(
          await OdtDocumentReader.readBytes(
            OdtDocumentWriter.writeBytes(reopened),
          ),
        ),
        strokes(doc),
      );
    });

    group('row-spanning outside edges', () {
      WmlTableCell opening(
        String label, {
        WmlCellBorder? top,
        WmlCellBorder? bottom,
        int span = 1,
      }) =>
          cell(label, top: top, bottom: bottom, span: span)
            ..vMerge = WmlVMerge.restart;

      WmlTableCell continuation({
        WmlCellBorder? top,
        WmlCellBorder? bottom,
        int span = 1,
      }) =>
          cell('', top: top, bottom: bottom, span: span)
            ..vMerge = WmlVMerge.cont;

      WmlDocument rows(
        List<List<WmlTableCell>> cells, {
        bool rtl = false,
        List<double> grid = const [70, 90, 110],
      }) {
        final doc = document(cells[0], cells[1], rtl: rtl, grid: grid);
        final table = _tables(doc).single;
        table.rows.addAll(
          cells.skip(2).map((cells) => WmlTableRow(cells: cells)),
        );
        for (final row in table.rows) {
          row.height = 32;
        }
        return doc;
      }

      Future<Uint8List> roundTrips(
        WmlDocument source,
        List<(String, int)> expected,
      ) async {
        expect(strokes(source), expected);
        final bytes = OdtDocumentWriter.writeBytes(source);
        final reopened = await OdtDocumentReader.readBytes(bytes);
        expect(strokes(reopened), expected);
        expect(
          strokes(
            await OdtDocumentReader.readBytes(
              OdtDocumentWriter.writeBytes(reopened),
            ),
          ),
          expected,
        );
        return bytes;
      }

      test(
        'clips the opening top without introducing an interior edge',
        () async {
          final top = opening('Span', top: red, bottom: blue, span: 3);
          final source = rows([
            [cell('Above', bottom: nil, span: 3)],
            [top],
            [continuation(span: 3)],
          ]);
          await roundTrips(source, [('0000FF', 270)]);
          expect(top.borders[WmlCellEdge.top], same(red));
        },
      );

      for (final border in [nil, off]) {
        test(
          'terminal ${border.style} overrides an inherited visible foot',
          () async {
            final source = rows([
              [opening('Span', bottom: red, span: 3)],
              [continuation(bottom: border, span: 3)],
              [cell('Below', top: red, span: 3)],
            ]);
            await roundTrips(source, border == off ? [('FF0000', 270)] : []);
          },
        );
      }

      for (final rtl in [false, true]) {
        test('moves surviving segments of a terminal foot, RTL=$rtl', () async {
          final bottom = continuation(bottom: red, span: 3);
          final source = rows([
            [opening('Span', bottom: blue, span: 3)],
            [continuation(span: 3)],
            [bottom],
            [cell('First'), cell('Off', top: nil), cell('Last')],
          ], rtl: rtl);
          final expected = rtl
              ? [('FF0000', 110), ('FF0000', 70)]
              : [('FF0000', 70), ('FF0000', 110)];
          final bytes = await roundTrips(source, expected);
          final saved = _tables(
            await OdtDocumentReader.readBytes(bytes),
          ).single;
          expect(saved.rows.first.cells.single.borderBottom, isFalse);
          expect(bottom.borders[WmlCellEdge.bottom], same(red));
          if (Platform.environment['CRISP_WRITER_ROW_SPAN_NIL_DIR']
              case final dir? when !rtl) {
            File('$dir/row-span-nil.odt').writeAsBytesSync(bytes);
            File(
              '$dir/crisp-row-span-nil.pdf',
            ).writeAsBytesSync(OfficePdfExport.word(source));
          }
        });
      }

      WmlTableCell side(
        WmlTableCell cell,
        WmlCellEdge edge,
        WmlCellBorder border,
      ) {
        final enabled = border != nil && border != off;
        if (edge == WmlCellEdge.left) {
          cell.borderLeft = enabled;
        } else {
          cell.borderRight = enabled;
        }
        return cell..borders = {...cell.borders, edge: border};
      }

      List<int> verticalStrokes(WmlDocument doc) => [
        for (final page in WordLayoutEngine(font: null).layout(doc).pages)
          for (final box in page.frames)
            if (box.kind == LaidOutBoxKind.tableCell)
              for (final edge in box.tableBorderSegments())
                if (edge.x1 == edge.x2 &&
                    (edge.color == red.color || edge.color == blue.color))
                  (edge.y2 - edge.y1).round(),
      ];

      for (final rtl in [false, true]) {
        final trailing = rtl ? WmlCellEdge.left : WmlCellEdge.right;
        final leading = rtl ? WmlCellEdge.right : WmlCellEdge.left;
        test(
          'clears a whole side including covered-slot strokes, RTL=$rtl',
          () async {
            final source = rows([
              [
                side(opening('Span', span: 2), trailing, red),
                side(cell('First'), leading, nil),
              ],
              [
                side(continuation(span: 2), trailing, blue),
                side(cell('Second'), leading, nil),
              ],
            ], rtl: rtl);
            expect(verticalStrokes(source), isEmpty);
            final bytes = OdtDocumentWriter.writeBytes(source);
            final reopened = await OdtDocumentReader.readBytes(bytes);
            expect(verticalStrokes(reopened), isEmpty);
            final table = _tables(reopened).single;
            expect(
              table.rows.map((row) => row.cells.first.borders[trailing]?.style),
              ['none', 'none'],
            );
            expect(
              verticalStrokes(
                await OdtDocumentReader.readBytes(
                  OdtDocumentWriter.writeBytes(reopened),
                ),
              ),
              isEmpty,
            );
            if (Platform.environment['CRISP_WRITER_ROW_SPAN_NIL_DIR']
                case final dir? when !rtl) {
              File('$dir/row-span-side-nil.odt').writeAsBytesSync(bytes);
            }
          },
        );

        test(
          'moves a surviving side segment to a facing cell, RTL=$rtl',
          () async {
            final source = rows([
              [side(opening('Span', span: 2), trailing, red), cell('First')],
              [continuation(span: 2), side(cell('Off'), leading, nil)],
              [continuation(span: 2), cell('Last')],
            ], rtl: rtl);
            expect(verticalStrokes(source), [closeTo(32, 2), closeTo(32, 2)]);
            final bytes = OdtDocumentWriter.writeBytes(source);
            final reopened = await OdtDocumentReader.readBytes(bytes);
            expect(verticalStrokes(reopened), [closeTo(32, 2), closeTo(32, 2)]);
            final table = _tables(reopened).single;
            expect(
              table.rows.first.cells.first.borders[trailing]?.style,
              'none',
            );
            if (Platform.environment['CRISP_WRITER_ROW_SPAN_NIL_DIR']
                case final dir? when !rtl) {
              File('$dir/row-span-side-split.odt').writeAsBytesSync(bytes);
              File(
                '$dir/crisp-row-span-side-split.pdf',
              ).writeAsBytesSync(OfficePdfExport.word(source));
            }
          },
        );

        test(
          'moves a surviving stroke to a shorter facing merge, RTL=$rtl',
          () async {
            final source = rows([
              [
                side(opening('Long', span: 2), trailing, red),
                side(opening('Blocked'), leading, nil),
              ],
              [continuation(span: 2), continuation()],
              [continuation(span: 2), opening('Recipient')],
              [continuation(span: 2), continuation()],
            ], rtl: rtl);
            expect(verticalStrokes(source), [closeTo(64, 3)]);
            final bytes = OdtDocumentWriter.writeBytes(source);
            final reopened = await OdtDocumentReader.readBytes(bytes);
            expect(verticalStrokes(reopened), [closeTo(64, 3)]);
            final table = _tables(reopened).single;
            expect(
              table.rows.first.cells.first.borders[trailing]?.style,
              'none',
            );
            final recipient = table.rows[2].cells.last;
            final visible = rtl ? recipient.borderRight : recipient.borderLeft;
            expect(visible, isTrue);
            if (Platform.environment['CRISP_WRITER_PARTIAL_SIDE_DIR']
                case final dir? when !rtl) {
              File('$dir/shorter-recipient.odt').writeAsBytesSync(bytes);
              File(
                '$dir/crisp-shorter-recipient.pdf',
              ).writeAsBytesSync(OfficePdfExport.word(source));
            }
          },
        );

        for (final targetFirst in [false, true]) {
          test(
            'clips overlapping side spans, RTL=$rtl, target first=$targetFirst',
            () async {
              final targetSide = targetFirst ? trailing : leading;
              final facingSide = targetFirst ? leading : trailing;
              List<WmlTableCell> pair(
                WmlTableCell target,
                WmlTableCell facing,
              ) => targetFirst ? [target, facing] : [facing, target];
              final source = rows([
                pair(
                  side(opening('Long', span: 2), targetSide, red),
                  side(opening('Staggered'), facingSide, nil),
                ),
                pair(
                  continuation(span: 2),
                  side(continuation(), facingSide, off),
                ),
                pair(
                  continuation(span: 2),
                  side(continuation(), facingSide, nil),
                ),
                pair(
                  side(continuation(span: 2), targetSide, blue),
                  cell('End'),
                ),
              ], rtl: rtl);
              final bytes = OdtDocumentWriter.writeBytes(source);
              final reopened = await OdtDocumentReader.readBytes(bytes);
              expect(verticalStrokes(source), [closeTo(32, 2), closeTo(32, 2)]);
              for (final saved in [
                reopened,
                await OdtDocumentReader.readBytes(
                  OdtDocumentWriter.writeBytes(reopened),
                ),
                _docx(reopened),
              ]) {
                expect(verticalStrokes(saved), [
                  closeTo(32, 2),
                  closeTo(32, 2),
                ]);
                final target = [
                  for (final row in _tables(saved).single.rows)
                    row.cells[targetFirst ? 0 : 1],
                ];
                expect(target.map((cell) => cell.borders[targetSide]?.color), [
                  null,
                  'FF0000',
                  null,
                  '0000FF',
                ]);
              }
              if (Platform.environment['CRISP_WRITER_PARTIAL_SIDE_DIR']
                  case final dir? when !rtl && targetFirst) {
                File('$dir/covered-override.odt').writeAsBytesSync(bytes);
                File(
                  '$dir/crisp-covered-override.pdf',
                ).writeAsBytesSync(OfficePdfExport.word(reopened));
              }
            },
          );
        }

        test(
          'a side nil blocks the facing ordinary cell in that row, RTL=$rtl',
          () async {
            final source = rows([
              [
                side(opening('Span', span: 2), trailing, nil),
                side(cell('First'), leading, red),
              ],
              [
                side(continuation(span: 2), trailing, off),
                side(cell('Second'), leading, red),
              ],
            ], rtl: rtl);
            final reopened = await OdtDocumentReader.readBytes(
              OdtDocumentWriter.writeBytes(source),
            );
            expect(verticalStrokes(source), [closeTo(32, 2)]);
            expect(verticalStrokes(reopened), [closeTo(32, 2)]);
          },
        );
      }

      test('retains the competing stroke on an unblocked row', () async {
        const strong = WmlCellBorder(
          style: 'single',
          color: '0000FF',
          width: 5,
        );
        final source = rows([
          [
            side(opening('Long', span: 2), WmlCellEdge.right, red),
            side(cell('Blocked'), WmlCellEdge.left, nil),
          ],
          [
            continuation(span: 2),
            side(cell('Competing'), WmlCellEdge.left, strong),
          ],
          [continuation(span: 2), cell('End')],
        ]);
        final reopened = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(source),
        );
        List<String> colors(WmlDocument doc) => [
          for (final page in WordLayoutEngine(font: null).layout(doc).pages)
            for (final frame in page.frames)
              if (frame.kind == LaidOutBoxKind.tableCell)
                for (final stroke in frame.tableBorderSegments())
                  if (stroke.x1 == stroke.x2) stroke.color,
        ];
        expect(colors(source), unorderedEquals(['0000FF', 'FF0000']));
        expect(colors(reopened), unorderedEquals(colors(source)));
      });

      test(
        'keeps a trailing override on the last slot of a repeated run',
        () async {
          final source = rows(
            [
              [
                side(opening('Long', span: 4), WmlCellEdge.right, red),
                side(opening('Neighbor'), WmlCellEdge.left, nil),
              ],
              [
                continuation(span: 4),
                side(continuation(), WmlCellEdge.left, off),
              ],
              [
                withSections(
                  continuation(span: 4),
                  bottom: const [
                    (start: 0, end: 1, border: blue),
                    (start: 1, end: 4, border: off),
                  ],
                ),
                side(continuation(), WmlCellEdge.left, off),
              ],
            ],
            grid: const [37, 41, 43, 47, 51],
          );
          final reopened = await OdtDocumentReader.readBytes(
            OdtDocumentWriter.writeBytes(source),
          );
          final terminal = _tables(reopened).single.rows.last.cells.first;
          expect(terminal.borders[WmlCellEdge.right]?.color, 'FF0000');
          expect(terminal.bottomBorderSections.map((part) => part.end), [1, 4]);
          expect(strokes(reopened), [('0000FF', 37)]);
          expect(verticalStrokes(reopened), [closeTo(64, 3)]);
        },
      );

      test('clips just the overlapping part of a terminal foot', () async {
        final source = rows([
          [opening('Span', bottom: blue, span: 2), cell('First')],
          [continuation(bottom: red, span: 2), cell('Second')],
          [cell('Third'), cell('Off', top: nil, span: 2)],
        ]);
        await roundTrips(source, [('FF0000', 70)]);
      });

      test('clips just an authored nil segment of a compound merge', () async {
        final source = rows([
          [opening('Span', span: 3)],
          [
            withSections(
              continuation(span: 3),
              bottom: const [
                (start: 0, end: 1, border: off),
                (start: 1, end: 2, border: nil),
                (start: 2, end: 3, border: off),
              ],
            ),
          ],
          [cell('Below', span: 3, top: red)],
        ]);
        await roundTrips(source, [('FF0000', 70), ('FF0000', 110)]);
      });
    });

    test('keeps an asymmetric double on its original side', () async {
      const asymmetric = WmlCellBorder(
        style: 'thinThickMediumGap',
        color: 'FF0000',
        width: 4,
      );
      final source = document(
        [cell('Span', bottom: asymmetric, span: 3)],
        [cell('First'), cell('Off', top: nil), cell('Last')],
      );
      final saved = _tables(
        await OdtDocumentReader.readBytes(OdtDocumentWriter.writeBytes(source)),
      ).single;
      final edge = saved.rows.first.cells.single.bottomBorderSections;
      expect(edge.map((part) => part.border?.style), [
        'thinThickMediumGap',
        'none',
        'thinThickMediumGap',
      ]);
      expect(saved.rows.last.cells.first.borderTop, isFalse);
      expect(saved.rows.last.cells.last.borderTop, isFalse);
    });

    test('a cut in a billion-column edge stays a compact run', () {
      const span = 1000000000;
      final doc = document(
        [cell('Wide', span: span, bottom: red)],
        [cell('First'), cell('Off', top: nil, span: span)],
        grid: const [],
      );
      final xml = OpcPackage.openBytes(
        OdtDocumentWriter.writeBytes(doc),
      ).getPart('/content.xml')!.readText();
      expect(xml.length, lessThan(6000));
      expect(xml, contains('table:number-columns-repeated="${span - 1}"'));
      expect(xml, contains('fo:border-bottom="none"'));
      expect(xml, contains('fo:border-bottom="3.000pt solid #FF0000"'));
    });

    for (final separating in [false, true]) {
      test('keeps the continuous border for distinct edges, '
          'separating=$separating', () async {
        final doc = document(
          [cell('Span', span: 3, bottom: red)],
          [cell('First', top: nil), cell('Second'), cell('Third')],
          spaced: !separating,
          separating: separating,
        );
        final reopened = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(doc),
        );
        final table = _tables(reopened).single;
        final owner = table.rows.first.cells.single;
        expect(
          owner.borders[WmlCellEdge.bottom]?.color ??
              table.properties.borderColor,
          'FF0000',
        );
        expect(owner.borderBottom ?? table.properties.borders, isTrue);
        expect(owner.bottomBorderSections, isEmpty);
      });
    }
  });

  test('ordinary export keeps the grid behind individual overrides', () async {
    final inherited = WmlTableCell();
    final overridden = WmlTableCell(
      borderTop: true,
      borderBottom: false,
      borders: {
        WmlCellEdge.top: const WmlCellBorder(
          style: 'single',
          color: 'FF0000',
          width: 3,
        ),
      },
    );
    final document = WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            WmlTable(
              grid: [110, 110],
              properties: WmlTableProps(
                borderColor: '123456',
                borderWidth: 1.25,
              ),
              rows: [
                WmlTableRow(cells: [inherited, overridden]),
              ],
            ),
          ],
        ),
      ],
    );
    final reopened = await OdtDocumentReader.readBytes(
      OdtDocumentWriter.writeBytes(document),
    );
    final saved = _tables(reopened).single.rows.single.cells;
    expect(
      saved.first.borders.values.map((stroke) => (stroke.color, stroke.width)),
      everyElement(('123456', 1.25)),
    );
    expect(saved.first.borders, hasLength(4));
    expect(saved.last.borders[WmlCellEdge.top]?.color, 'FF0000');
    expect(saved.last.borders[WmlCellEdge.right]?.color, '123456');
    expect(saved.last.borders[WmlCellEdge.bottom]?.style, 'none');
  });

  test(
    'export refuses covered border conflicts without changing active fields',
    () {
      final document = _document();
      final table = _tables(document).first;
      table.rows[1].cells.single.borderTop = true;
      final before = WordZotero.fields(
        document,
      ).map((field) => field.instruction).toList();
      expect(
        () => OdtDocumentWriter.writeEditableZoteroBytes(document),
        throwsUnsupportedError,
      );
      expect(
        WordZotero.fields(document).map((field) => field.instruction),
        before,
      );
      expect(table.rows[1].cells.single.borderTop, isTrue);
    },
  );

  for (final invalid in [0.0, 0.3, 13.0, double.infinity, double.nan]) {
    test('export refuses nonportable border width $invalid', () {
      final document = _document();
      _tables(document).first.properties.borderWidth = invalid;
      expect(
        () => OdtDocumentWriter.writeEditableZoteroBytes(document),
        throwsUnsupportedError,
      );
      expect(WordZotero.fields(document), hasLength(2));
    });
  }

  test('editable export detects competing ink on the same covered side', () {
    final document = _document();
    final table = _tables(document).first;
    table.rows.first.cells.single.borderTop = true;
    final continuation = table.rows[1].cells.single;
    continuation
      ..borderTop = true
      ..borders = {
        WmlCellEdge.top: const WmlCellBorder(
          style: 'single',
          color: 'FF0000',
          width: 3,
        ),
      };
    expect(
      _sides(table, continuation),
      _sides(table, table.rows.first.cells.single),
    );
    expect(
      () => OdtDocumentWriter.writeEditableZoteroBytes(document),
      throwsUnsupportedError,
    );
  });

  test(
    'compound continuation borders reach the proper covered positions',
    () async {
      WmlTableCell cell(
        WmlVMerge merge, {
        String text = '',
        String? left,
        String? right,
        String? bottom,
      }) => WmlTableCell(
        gridSpan: 4,
        width: 140,
        vMerge: merge,
        blocks: [
          WmlParagraph(inlines: [WmlRun(text: text)]),
        ],
        borderLeft: left == null ? null : left != 'none',
        borderRight: right == null ? null : true,
        borderBottom: bottom == null ? null : true,
        borders: {
          for (final (edge, color) in [
            (WmlCellEdge.left, left),
            (WmlCellEdge.right, right),
            (WmlCellEdge.bottom, bottom),
          ])
            if (color != null)
              edge: color == 'none'
                  ? const WmlCellBorder(style: 'none')
                  : WmlCellBorder(style: 'single', color: color, width: 3),
        },
      );
      final table = WmlTable(
        grid: [30, 40, 30, 40],
        properties: WmlTableProps(borders: false, fixedLayout: true),
        rows: [
          WmlTableRow(
            height: 32,
            cells: [
              cell(WmlVMerge.restart, text: 'Compound merge', left: 'FF0000'),
            ],
          ),
          WmlTableRow(
            height: 32,
            cells: [cell(WmlVMerge.cont, left: 'none', right: '006600')],
          ),
          WmlTableRow(
            height: 32,
            cells: [
              cell(
                WmlVMerge.cont,
                left: '0000FF',
                right: '006600',
                bottom: 'FF00FF',
              ),
            ],
          ),
        ],
      );
      final document = WmlDocument(
        sections: [
          WmlSection(blocks: [table]),
        ],
      );
      final ordinary = OdtDocumentWriter.writeBytes(document);
      final editable = OdtDocumentWriter.writeEditableZoteroBytes(document);
      for (final bytes in [ordinary, editable]) {
        final imported = await OdtDocumentReader.readBytes(bytes);
        for (final doc in [imported, _docx(imported)]) {
          final cells = _tables(
            doc,
          ).single.rows.map((row) => row.cells.single).toList();
          expect(cells.map((cell) => cell.gridSpan), [4, 4, 4]);
          expect(cells[1].borders[WmlCellEdge.left]?.style, 'none');
          expect(cells[1].borders[WmlCellEdge.right]?.color, '006600');
          expect(cells[2].borders[WmlCellEdge.left]?.color, '0000FF');
          expect(cells[2].borders[WmlCellEdge.bottom]?.color, 'FF00FF');
          final strokes = WordLayoutEngine(font: null)
              .layout(doc)
              .pages
              .single
              .frames
              .expand((box) => box.tableBorderSegments())
              .toList();
          expect(
            strokes.map((line) => line.color),
            unorderedEquals(['FF0000', '0000FF', '006600', 'FF00FF']),
          );
          final green = strokes.singleWhere((line) => line.color == '006600');
          final foot = strokes.singleWhere((line) => line.color == 'FF00FF');
          expect(foot.x2 - foot.x1, 140);
          expect(green.x1, foot.x2);
        }
      }

      final altered = OpcPackage.openBytes(ordinary);
      final part = altered.getPart('/content.xml')!;
      final original = part.readText();
      // Change the final covered position only, leaving the other pieces
      // of the bottom edge in their original style.
      final bottom = RegExp(
        r'(<style:table-cell-properties [^>]*fo:border-right="3\.000pt solid #006600"[^>]*fo:border-bottom=")3\.000pt solid #FF00FF',
      );
      final changed = original.replaceFirstMapped(
        bottom,
        (match) => '${match[1]}3.000pt solid #FF0000',
      );
      expect(changed, isNot(original));
      part.writeText(changed);
      final split = await OdtDocumentReader.readBytes(altered.save());
      final splitOdt = OdtDocumentWriter.writeBytes(split);
      expect(
        () => OdtDocumentWriter.writeEditableZoteroBytes(split),
        throwsUnsupportedError,
      );
      for (final doc in [split, await OdtDocumentReader.readBytes(splitOdt)]) {
        final table = _tables(doc).single;
        final continuation = table.rows.last.cells.single;
        expect(
          continuation.bottomBorderSections.map(
            (part) => (part.start, part.end, part.border?.color),
          ),
          [(0, 3, 'FF00FF'), (3, 4, 'FF0000')],
        );
        final box = WordLayoutEngine(font: null)
            .layout(doc)
            .pages
            .expand((page) => page.frames)
            .firstWhere(
              (frame) =>
                  frame.kind == LaidOutBoxKind.tableCell && frame.height > 0,
            );
        final bottom = box.y + box.height;
        final strokes = box
            .tableBorderSegments()
            .where((edge) => edge.y1 == bottom && edge.y2 == bottom)
            .toList();
        expect(strokes.map((line) => line.color), ['FF00FF', 'FF0000']);
        expect(strokes.map((line) => line.x2 - line.x1), [100, 40]);
      }
      final first = _tables(_docx(split)).single.rows.last.cells.single;
      expect(first.borders[WmlCellEdge.bottom]?.color, 'FF00FF');

      if (Platform.environment['CRISP_WRITER_SHARED_BORDER_DIR']
          case final dir?) {
        File('$dir/split-covered.odt').writeAsBytesSync(splitOdt);
        File(
          '$dir/crisp-split-covered.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(split));
      }

      if (Platform.environment['CRISP_WRITER_COMPOUND_BORDER_DIR']
          case final dir?) {
        final reopened = await OdtDocumentReader.readBytes(ordinary);
        File('$dir/compound-ink.odt').writeAsBytesSync(ordinary);
        File(
          '$dir/compound-ink-docx.docx',
        ).writeAsBytesSync(WordSerializer().writeBytes(reopened));
        File(
          '$dir/crisp-compound-ink.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(reopened));
      }
    },
  );

  for (final rtl in [false, true]) {
    test(
      'ODT preserves different top and bottom breaks in one span, RTL=$rtl',
      () async {
        const red = WmlCellBorder(style: 'single', color: 'FF0000', width: 2);
        const blue = WmlCellBorder(style: 'single', color: '0000FF', width: 3);
        const green = WmlCellBorder(style: 'single', color: '006600', width: 2);
        const off = WmlCellBorder(style: 'none');
        final table = WmlTable(
          grid: [30, 50, 70, 90],
          properties: WmlTableProps(
            borders: false,
            fixedLayout: true,
            rightToLeft: rtl,
          ),
          rows: [
            WmlTableRow(
              cells: [
                WmlTableCell(
                  gridSpan: 4,
                  blocks: [
                    WmlParagraph(inlines: [WmlRun(text: 'Span')]),
                  ],
                  topBorderSections: const [
                    (start: 0, end: 1, border: red),
                    (start: 1, end: 3, border: off),
                    (start: 3, end: 4, border: blue),
                  ],
                  bottomBorderSections: const [
                    (start: 0, end: 2, border: green),
                    (start: 2, end: 4, border: red),
                  ],
                ),
              ],
            ),
          ],
        );
        final source = WmlDocument(
          sections: [
            WmlSection(blocks: [table]),
          ],
        );
        final odt = OdtDocumentWriter.writeBytes(source);
        final doc = await OdtDocumentReader.readBytes(odt);
        final reexported = OdtDocumentWriter.writeBytes(doc);
        for (final reopened in [
          doc,
          await OdtDocumentReader.readBytes(reexported),
        ]) {
          final cell = _tables(reopened).single.rows.single.cells.single;
          expect(cell.topBorderSections.map((part) => part.end), [1, 3, 4]);
          expect(cell.bottomBorderSections.map((part) => part.end), [2, 4]);
          final box = WordLayoutEngine(font: null)
              .layout(reopened)
              .pages
              .single
              .frames
              .firstWhere((box) => box.kind == LaidOutBoxKind.tableCell);
          final top = box
              .tableBorderSegments()
              .where((edge) => edge.y1 == box.y)
              .toList();
          expect(
            top.map((edge) => edge.color),
            rtl ? ['0000FF', 'FF0000'] : ['FF0000', '0000FF'],
          );
          expect(
            top.map((edge) => edge.x2 - edge.x1),
            rtl ? [90, 30] : [30, 90],
          );
          expect(top.last.x1 - top.first.x2, 120);
          final bottom = box
              .tableBorderSegments()
              .where((edge) => edge.y1 > box.y)
              .toList();
          expect(
            bottom.map((edge) => edge.color),
            rtl ? ['FF0000', '006600'] : ['006600', 'FF0000'],
          );
          expect(
            bottom.map((edge) => edge.x2 - edge.x1),
            rtl ? [160, 80] : [80, 160],
          );
        }
        final docx = _tables(_docx(doc)).single.rows.single.cells.single;
        expect(docx.borders[WmlCellEdge.top]?.color, 'FF0000');
        expect(docx.borders[WmlCellEdge.bottom]?.color, '006600');
        expect(
          () => OdtDocumentWriter.writeEditableZoteroBytes(doc),
          throwsUnsupportedError,
        );
        if (Platform.environment['CRISP_WRITER_SHARED_BORDER_DIR']
            case final dir? when !rtl) {
          File('$dir/split-horizontal.odt').writeAsBytesSync(reexported);
          File(
            '$dir/crisp-split-horizontal.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(doc));
        }
      },
    );
  }

  test(
    'split bottom edges preserve logical order and gaps in RTL ODT',
    () async {
      const red = WmlCellBorder(style: 'single', color: 'FF0000', width: 2);
      const blue = WmlCellBorder(style: 'single', color: '0000FF', width: 3);
      final table = WmlTable(
        grid: [30, 50, 70],
        properties: WmlTableProps(
          borders: false,
          fixedLayout: true,
          rightToLeft: true,
        ),
        rows: [
          WmlTableRow(
            cells: [WmlTableCell(gridSpan: 3, vMerge: WmlVMerge.restart)],
          ),
          WmlTableRow(
            cells: [
              WmlTableCell(
                gridSpan: 3,
                vMerge: WmlVMerge.cont,
                bottomBorderSections: const [
                  (start: 0, end: 1, border: red),
                  (start: 1, end: 2, border: WmlCellBorder(style: 'none')),
                  (start: 2, end: 3, border: blue),
                ],
              ),
            ],
          ),
        ],
      );
      final source = WmlDocument(
        sections: [
          WmlSection(blocks: [table]),
        ],
      );
      final saved = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(source),
      );
      final imported = _tables(saved).single;
      expect(imported.properties.rightToLeft, isTrue);
      final copy = WmlClone.table(imported);
      expect(copy.rows.last.cells.single.bottomBorderSections, hasLength(3));
      final box = WordLayoutEngine(font: null)
          .layout(saved)
          .pages
          .single
          .frames
          .firstWhere(
            (frame) =>
                frame.kind == LaidOutBoxKind.tableCell && frame.height > 0,
          );
      final strokes = box.tableBorderSegments().toList()
        ..sort((a, b) => a.x1.compareTo(b.x1));
      expect(strokes.map((line) => line.color), ['0000FF', 'FF0000']);
      expect(strokes.map((line) => line.x2 - line.x1), [70, 30]);
      expect(strokes.last.x1 - strokes.first.x2, 50);
      copy.rows.last.cells.single.gridSpan = 2;
      expect(copy.rows.last.cells.single.bottomBorderSections, isEmpty);
    },
  );

  test(
    'single-column continuations retain side overrides and the terminal foot',
    () async {
      WmlTableCell cell(
        WmlVMerge merge, {
        String text = '',
        String? left,
        String? bottom,
      }) => WmlTableCell(
        vMerge: merge,
        blocks: [
          WmlParagraph(inlines: [WmlRun(text: text)]),
        ],
        borderLeft: left == null ? null : left != 'none',
        borderBottom: bottom == null ? null : true,
        borders: {
          if (left != null)
            WmlCellEdge.left: left == 'none'
                ? const WmlCellBorder(style: 'none')
                : WmlCellBorder(style: 'single', color: left, width: 3),
          if (bottom != null)
            WmlCellEdge.bottom: WmlCellBorder(
              style: 'single',
              color: bottom,
              width: 3,
            ),
        },
      );
      final table = WmlTable(
        grid: [140],
        properties: WmlTableProps(borders: false, fixedLayout: true),
        rows: [
          WmlTableRow(
            height: 32,
            cells: [
              cell(WmlVMerge.restart, text: 'Merged cell', left: 'FF0000'),
            ],
          ),
          WmlTableRow(height: 32, cells: [cell(WmlVMerge.cont, left: 'none')]),
          WmlTableRow(
            height: 32,
            cells: [cell(WmlVMerge.cont, left: '0000FF', bottom: 'FF00FF')],
          ),
        ],
      );
      final document = WmlDocument(
        sections: [
          WmlSection(blocks: [table]),
        ],
      );
      final ordinary = OdtDocumentWriter.writeBytes(document);
      final editable = OdtDocumentWriter.writeEditableZoteroBytes(document);
      for (final bytes in [ordinary, editable]) {
        final imported = await OdtDocumentReader.readBytes(bytes);
        for (final doc in [imported, _docx(imported)]) {
          final cells = _tables(
            doc,
          ).single.rows.map((row) => row.cells.single).toList();
          expect(cells[1].borderLeft, isFalse);
          expect(cells[1].borders[WmlCellEdge.left]?.style, 'none');
          expect(cells[2].borders[WmlCellEdge.left]?.color, '0000FF');
          expect(cells[2].borders[WmlCellEdge.bottom]?.color, 'FF00FF');
          final strokes = WordLayoutEngine(font: null)
              .layout(doc)
              .pages
              .single
              .frames
              .expand((box) => box.tableBorderSegments())
              .toList();
          expect(
            strokes.map((line) => line.color),
            unorderedEquals(['FF0000', '0000FF', 'FF00FF']),
          );
          final upper = strokes.singleWhere((line) => line.color == 'FF0000');
          final lower = strokes.singleWhere((line) => line.color == '0000FF');
          final foot = strokes.singleWhere((line) => line.color == 'FF00FF');
          expect(lower.y1, greaterThan(upper.y2 + 20));
          expect(foot.y1, closeTo(lower.y2, 0.0001));
        }
      }
      if (Platform.environment['CRISP_WRITER_COVERED_BORDER_DIR']
          case final dir?) {
        final reopened = await OdtDocumentReader.readBytes(ordinary);
        File('$dir/odt-covered-ink.odt').writeAsBytesSync(ordinary);
        File(
          '$dir/odt-covered-ink-docx.docx',
        ).writeAsBytesSync(WordSerializer().writeBytes(reopened));
        File(
          '$dir/crisp-odt-covered-ink.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(reopened));
      }
      table.rows[1].cells.single.borderBottom = true;
      expect(
        () => OdtDocumentWriter.writeEditableZoteroBytes(document),
        throwsUnsupportedError,
      );
    },
  );

  if (Platform.environment['CRISP_WRITER_COVERED_BORDER_RESAVED']
      case final path?) {
    test('LibreOffice-resaved covered cells retain the merged story', () async {
      final doc = await OdtDocumentReader.readBytes(
        File(path).readAsBytesSync(),
      );
      final cells = _tables(doc).single.rows.map((row) => row.cells.single);
      expect(cells.map((cell) => cell.vMerge), [
        WmlVMerge.restart,
        WmlVMerge.cont,
        WmlVMerge.cont,
      ]);
      expect((cells.first.blocks.single as WmlParagraph).text, 'Merged cell');
      expect(cells.first.borderLeft, isTrue);
    });
  }
}

const _asymmetricBorders = [
  ('thinThickSmallGap', 0.75, 0.75, 4.0),
  ('thickThinSmallGap', 4.0, 0.75, 0.75),
  ('thinThickMediumGap', 2.0, 2.0, 4.0),
  ('thickThinMediumGap', 4.0, 2.0, 2.0),
  ('thinThickLargeGap', 0.75, 4.0, 1.5),
  ('thickThinLargeGap', 1.5, 4.0, 0.75),
];

void _expectAsymmetricBorders(WmlDocument document) {
  final table = _tables(document).single;
  final frames = WordLayoutEngine(
    font: null,
  ).layout(document).pages.single.frames;
  for (final (index, (style, inner, gap, outer))
      in _asymmetricBorders.indexed) {
    final row = index ~/ 2;
    final column = index % 2;
    final cell = table.rows[row].cells[column];
    final border = cell.borders[WmlCellEdge.top]!;
    expect((border.style, border.width), (style, 4));
    final lines =
        frames
            .singleWhere(
              (frame) => frame.tableRow == row && frame.tableCol == column,
            )
            .tableBorderSegments()
            .toList()
          ..sort((a, b) => a.y1.compareTo(b.y1));
    expect(lines.map((line) => line.weight), [outer, inner]);
    expect(lines[1].y1 - lines[0].y1 - (inner + outer) / 2, gap);
  }
}

const _alignedCells = [
  ('Upper', WmlCellVerticalAlignment.top),
  ('Middle', WmlCellVerticalAlignment.center),
  ('Lower', WmlCellVerticalAlignment.bottom),
];

void _expectAlignmentAndDoubleBorder(WmlDocument document) {
  final table = _tables(document).single;
  final cells = table.rows.single.cells;
  final alignment = cells.map(
    (cell) => cell.verticalAlignment ?? WmlCellVerticalAlignment.top,
  );
  expect(alignment, _alignedCells.map((entry) => entry.$2));
  final ink = cells[1].borders[WmlCellEdge.top]!;
  expect((ink.style, ink.width, ink.color), ('double', 6, 'FF0000'));
  final strokes =
      WordLayoutEngine(font: null)
          .layout(document)
          .pages
          .single
          .frames
          .expand((box) => box.tableBorderSegments())
          .where((line) => line.color == 'FF0000')
          .toList()
        ..sort((a, b) => a.y1.compareTo(b.y1));
  expect(strokes.map((line) => line.weight), [2, 2]);
  expect(strokes.last.y1 - strokes.first.y1, 4);
}

void _expectPatternedFixed(
  WmlDocument document, {
  String first = 'dashed',
  String last = 'dotted',
}) {
  final table = _tables(document).single;
  expect(table.properties.fixedLayout, isTrue);
  expect(table.properties.preferredWidthPercent, isNull);
  for (final width in table.grid) {
    expect(width, closeTo(120, 0.15));
  }
  final cells = table.rows.single.cells;
  expect(cells.first.borders[WmlCellEdge.top]?.style, first);
  expect(cells.last.borders[WmlCellEdge.top]?.style, last);
  final strokes = WordLayoutEngine(font: null)
      .layout(document)
      .pages
      .single
      .frames
      .expand((box) => box.tableBorderSegments())
      .toList();
  expect(strokes.map((line) => (line.color, line.weight)).toSet(), {
    ('FF0000', 1.25),
    ('006600', 2.0),
    ('0000FF', 3.0),
  });
  for (final color in ['FF0000', '0000FF']) {
    final pattern = strokes.where((line) => line.color == color).toList();
    expect(pattern.length, greaterThan(8));
    expect(pattern[1].x1, greaterThan(pattern[0].x2));
  }
}

void _expectMixedStrokes(WmlDocument document) {
  final table = _tables(document).single;
  expect(table.properties.borders, isFalse);
  final cells = table.rows.single.cells;
  final first = cells.first.borders;
  final second = cells.last.borders;
  expect(
    (first[WmlCellEdge.top]?.color, first[WmlCellEdge.top]?.width),
    ('FF0000', 1.25),
  );
  expect(
    (second[WmlCellEdge.top]?.color, second[WmlCellEdge.top]?.width),
    ('0000FF', 3.0),
  );
  final strokes = WordLayoutEngine(font: null)
      .layout(document)
      .pages
      .single
      .frames
      .expand((box) => box.tableBorderSegments())
      .toList();
  expect(
    strokes.map((line) => (line.color, line.weight)),
    unorderedEquals([('FF0000', 1.25), ('006600', 2.0), ('0000FF', 3.0)]),
  );
}
