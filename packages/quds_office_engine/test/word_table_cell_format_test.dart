import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

WmlTable _table(WmlDocument document) =>
    document.sections.single.blocks.whereType<WmlTable>().single;

void main() {
  group('native cell margins', () {
    const source =
        '<w:tcMar xmlns:x="urn:cell-margin-test">'
        '<w:top w:w="0" w:type="dxa"/>'
        '<w:left w:w="200" w:type="dxa"/>'
        '<w:start w:w="160" w:type="dxa"/>'
        '<w:bottom w:type="nil"/>'
        '<w:right w:w="120" w:type="dxa"/>'
        '<w:end w:type="nil"/>'
        '<x:extension x:preserved="yes"/>'
        '</w:tcMar>';

    WmlDocument fixture(String xml) {
      final document = WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              WmlTable(
                grid: [140],
                properties: WmlTableProps(cellMargin: 4),
                rows: [
                  WmlTableRow(
                    tableMarginException: (
                      xml:
                          '<w:tblCellMar><w:right w:w="60" w:type="dxa"/>'
                          '<w:bottom w:w="120" w:type="dxa"/></w:tblCellMar>',
                      edges: null,
                    ),
                    cells: [
                      WmlTableCell(
                        sourceCellMargins: (xml: xml, rightToLeft: false),
                        blocks: [
                          WmlParagraph(
                            properties: WmlParagraphProps(
                              spacingBefore: 0,
                              spacingAfter: 0,
                              explicitSpacingBefore: true,
                              explicitSpacingAfter: true,
                            ),
                            inlines: [WmlRun(text: 'Cell')],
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
      return WordDeserializer().readBytes(
        WordSerializer().writeBytes(document),
      );
    }

    void expectLayout(
      WmlDocument document,
      (double, double, double, double) expected,
    ) {
      final page = WordLayoutEngine(font: null).layout(document).pages.single;
      final line = page.lines.single;
      final frame = page.frames.single;
      final left = line.boxX - frame.x;
      final top = line.y - frame.y;
      expect(left, closeTo(expected.$1, 1e-6));
      expect(top, closeTo(expected.$2, 1e-6));
      expect(frame.width - line.boxWidth - left, closeTo(expected.$3, 1e-6));
      expect(frame.height - line.height - top, closeTo(expected.$4, 1e-6));
    }

    test(
      'preserves declarations through direction changes and format conversion',
      () async {
        var document = fixture(source);
        final originalXml = _table(
          document,
        ).rows.single.cells.single.sourceCellMargins!.xml;
        expect(originalXml, contains('<x:extension x:preserved="yes"/>'));
        expect(originalXml, contains('<w:end w:type="nil"/>'));
        for (final rtl in [false, true, false, true]) {
          final table = _table(document);
          table.properties.rightToLeft = rtl;
          final expected = rtl ? (3.0, 0.0, 8.0, 6.0) : (8.0, 0.0, 3.0, 6.0);
          expectLayout(document, expected);

          document = WordDeserializer().readBytes(
            WordSerializer().writeBytes(document),
          );
          final cell = _table(document).rows.single.cells.single;
          expect(cell.sourceCellMargins!.xml, originalXml);
          expect(cell.sourceCellMargins!.rightToLeft, rtl);
          expectLayout(document, expected);
        }
        final odt = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(document),
        );
        expectLayout(odt, (3.0, 0.0, 8.0, 6.0));
      },
    );

    test(
      'explicit edits replace preserved declarations and copies retain them',
      () {
        var document = fixture(source);
        final table = _table(document);
        final cell = table.rows.single.cells.single;
        final copy = WmlClone.block(table) as WmlTable;
        expect(
          copy.rows.single.cells.single.sourceCellMargins,
          cell.sourceCellMargins,
        );
        WordTable.insertRow(copy, 1);
        expect(
          copy.rows.last.cells.single.sourceCellMargins,
          cell.sourceCellMargins,
        );

        table.properties.rightToLeft = true;
        // Apply the original physical values in the new direction.
        cell.padding = cell.padding;
        expect(cell.sourceCellMargins, isNull);
        expectLayout(document, (8.0, 0.0, 4.0, 6.0));
        document = WordDeserializer().readBytes(
          WordSerializer().writeBytes(document),
        );
        final reloaded = _table(document).rows.single.cells.single;
        expect(reloaded.sourceCellMargins!.xml, isNot(contains('x:extension')));
        expectLayout(document, (8.0, 0.0, 4.0, 6.0));
        reloaded.padding = null;
        document = WordDeserializer().readBytes(
          WordSerializer().writeBytes(document),
        );
        expect(
          _table(document).rows.single.cells.single.sourceCellMargins,
          isNull,
        );
        expectLayout(document, (3.0, 4.0, 4.0, 6.0));
      },
    );

    test('duplicate margin containers remain opaque on save', () {
      final document = fixture('$source$source');
      expectLayout(document, (4.0, 4.0, 3.0, 6.0));
      final saved = WordDeserializer().readBytes(
        WordSerializer().writeBytes(document),
      );
      final cell = _table(saved).rows.single.cells.single;
      expect(cell.padding, isNull);
      expect(
        '<x:extension'.allMatches(cell.sourceCellMargins!.xml),
        hasLength(2),
      );
    });
  });

  test(
    'DOCX retains cell geometry, wrap, vertical alignment, and edge ink',
    () {
      final cell = WmlTableCell(
        width: 96,
        verticalAlignment: WmlCellVerticalAlignment.bottom,
        noWrap: true,
        padding: (left: 7, top: 2, right: 11, bottom: null),
        fillColor: 'DDEEFF',
        borderTop: false,
        borderLeft: true,
        borders: {
          WmlCellEdge.left: const WmlCellBorder(
            style: 'double',
            width: 3,
            color: '336699',
            nativeAttributes: {
              'w:val': 'double',
              'w:sz': '24',
              'w:color': '336699',
              'w:themeColor': 'accent2',
            },
          ),
        },
        nativeTextDirection: 'tbRl',
        nativeFitText: '1',
        blocks: [
          WmlParagraph(inlines: [WmlRun(text: 'Status')]),
        ],
      );
      var document = WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              WmlTable(
                grid: [96],
                properties: WmlTableProps(
                  rightToLeft: true,
                  borderStyle: 'dashed',
                  fillColor: 'EEEEEE',
                ),
                rows: [
                  WmlTableRow(height: 60, heightIsExact: true, cells: [cell]),
                ],
              ),
            ],
          ),
        ],
      );
      for (var cycle = 0; cycle < 2; cycle++) {
        document = WordDeserializer().readBytes(
          WordSerializer().writeBytes(document),
        );
        final table = _table(document);
        final row = table.rows.single;
        final loaded = row.cells.single;
        expect(table.properties.fillColor, 'EEEEEE');
        expect(table.properties.borderStyle, 'dashed');
        expect(row.exactHeight, 60);
        expect(loaded.width, 96);
        expect(loaded.noWrap, isTrue);
        expect(loaded.padding, (
          left: 7.0,
          top: 2.0,
          right: 11.0,
          bottom: null,
        ));
        expect(loaded.verticalAlignment, WmlCellVerticalAlignment.bottom);
        expect(loaded.fillColor, 'DDEEFF');
        expect(loaded.borderTop, isFalse);
        expect(loaded.borderLeft, isTrue);
        expect(loaded.borders[WmlCellEdge.left]?.style, 'double');
        expect(loaded.borders[WmlCellEdge.left]?.width, 3);
        expect(
          loaded.borders[WmlCellEdge.left]?.nativeAttributes?['w:themeColor'],
          'accent2',
        );
        expect(loaded.nativeTextDirection, 'tbRl');
        expect(loaded.nativeFitText, '1');
      }
    },
  );

  test(
    'layout honors local padding, no-wrap, vertical alignment, and strokes',
    () {
      const text = 'Long words in a narrow column';
      final a = WmlParagraph(inlines: [WmlRun(text: text)]);
      final b = WmlParagraph(inlines: [WmlRun(text: text)]);
      final table = WmlTable(
        grid: [75, 75],
        properties: WmlTableProps(fillColor: 'EEEEEE', borders: false),
        rows: [
          WmlTableRow(
            height: 95,
            cells: [
              WmlTableCell(
                blocks: [a],
                padding: (left: 13, top: 2, right: 6, bottom: 9),
                verticalAlignment: WmlCellVerticalAlignment.bottom,
                noWrap: true,
                borderTop: true,
                borders: {
                  WmlCellEdge.top: const WmlCellBorder(
                    style: 'double',
                    width: 3,
                    color: '113355',
                  ),
                },
              ),
              WmlTableCell(blocks: [b]),
            ],
          ),
        ],
      );
      final page = WordLayoutEngine(font: null, measure: (_, _, _) => 6)
          .layout(
            WmlDocument(
              sections: [
                WmlSection(blocks: [table]),
              ],
            ),
          )
          .pages
          .single;
      final first = page.lines
          .where((line) => identical(line.sourceParagraph, a))
          .single;
      final second = page.lines
          .where((line) => identical(line.sourceParagraph, b))
          .toList();
      final box = page.frames.singleWhere((frame) => frame.tableCol == 0);
      expect(second.length, greaterThan(1));
      expect(first.y, greaterThan(second.first.y + 20));
      expect(
        first.glyphs.first.y,
        greaterThan(second.first.glyphs.first.y + 20),
      );
      expect(first.boxX, closeTo(box.x + 13, 0.01));
      expect(first.boxWidth, closeTo(box.width - 19, 0.01));
      expect(box.fillColor, 'EEEEEE');
      final strokes = box.tableBorderSegments().toList();
      expect(strokes, hasLength(2));
      expect(strokes.map((s) => s.color).toSet(), {'113355'});
      expect(strokes.map((s) => s.weight).toSet(), {1.0});
    },
  );
}
