import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _w = OfficeNamespaces.w;
const _x = 'urn:table-margin-test-extension';

String _margins(String width, {String prefix = 'w'}) =>
    '<$prefix:tblCellMar>'
    '${[
      for (final edge in ['top', 'left', 'bottom', 'right']) '<$prefix:$edge $prefix:w="$width" $prefix:type="dxa"/>',
    ].join()}'
    '</$prefix:tblCellMar>';

String _style(
  String id, {
  String properties = '',
  String basedOn = '',
  String extra = '',
  bool isDefault = false,
}) =>
    '<w:style w:type="table" w:styleId="$id"'
    '${isDefault ? ' w:default="1"' : ''}>'
    '$basedOn<w:tblPr>$properties</w:tblPr>$extra</w:style>';

OpcPackage _package(String properties, {String styles = ''}) {
  final package = OpcPackage.create(OpcPackageKind.word);
  package
      .getPart('/word/document.xml')!
      .writeText(
        '<w:document xmlns:w="$_w" xmlns:m="$_w" xmlns:x="$_x">'
        '<w:body><w:tbl><w:tblPr>$properties</w:tblPr>'
        '<w:tblGrid><w:gridCol w:w="2400"/></w:tblGrid>'
        '<w:tr><w:tc><w:p><w:r><w:t>Cell</w:t></w:r></w:p></w:tc></w:tr>'
        '</w:tbl></w:body></w:document>',
      );
  if (styles.isNotEmpty) {
    (package.getPart('/word/styles.xml') ??
            package.createPart(
              '/word/styles.xml',
              OfficeContentTypes.wordStyles,
            ))
        .writeText('<w:styles xmlns:w="$_w" xmlns:x="$_x">$styles</w:styles>');
    if (package
            .relationshipsFor('/word/document.xml')
            .firstByType(RelationshipTypes.styles) ==
        null) {
      package
          .relationshipsFor('/word/document.xml')
          .add(type: RelationshipTypes.styles, target: 'styles.xml');
    }
  }
  return package;
}

WmlDocument _import(String properties, {String styles = ''}) =>
    WordDeserializer().read(_package(properties, styles: styles));

WmlTable _table(WmlDocument document) =>
    document.sections.single.blocks.whereType<WmlTable>().single;

WmlDocument _authored(double margin, {String? styleId}) => WmlDocument(
  sections: [
    WmlSection(
      blocks: [
        WmlTable(
          grid: [120],
          properties: WmlTableProps(cellMargin: margin, styleId: styleId),
          rows: [
            WmlTableRow(
              cells: [
                WmlTableCell(
                  blocks: [
                    WmlParagraph(inlines: [WmlRun(text: 'Cell')]),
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

WmlDocument _reopen(WmlDocument document) =>
    WordDeserializer().readBytes(WordSerializer().writeBytes(document));

List<XmlElement> _directMargins(WmlDocument document) {
  final xml = _table(document).properties.sourcePropertiesXml!;
  return XmlDocument.parse(xml).root!.childElements
      .where(
        (element) =>
            element.namespaceUri == _w && element.localName == 'tblCellMar',
      )
      .toList();
}

List<String> _marginXml(WmlDocument document) => [
  for (final margin in _directMargins(document))
    XmlDocument(root: margin.copy()).toXmlString(declaration: false),
];

String _stylesXml(WmlDocument document) => XmlDocument.parse(
  document.package!.getPart('/word/styles.xml')!.readText(),
).toXmlString(declaration: false);

void main() {
  group('authored uniform DOCX table margins', () {
    for (final margin in [0.0, 1.25, 4.0, 7.2, 1638.35]) {
      test('$margin points is explicit and survives repeated saves', () {
        var document = _authored(margin);
        for (var cycle = 0; cycle < 3; cycle++) {
          document = _reopen(document);
          expect(_table(document).properties.cellMargin, margin);
          final edges = _directMargins(document).single.childElements.toList();
          expect(edges.map((edge) => edge.localName), [
            'top',
            'left',
            'bottom',
            'right',
          ]);
          for (final edge in edges) {
            expect(edge.namespaceUri, _w);
            expect(edge.getAttribute('type', namespaceUri: _w), 'dxa');
            expect(
              edge.getAttribute('w', namespaceUri: _w),
              '${(margin * 20).round()}',
            );
          }
        }
      });
    }

    for (final margin in [-0.1, double.nan, double.infinity, 1638.4]) {
      test('invalid new margin $margin does not generate invalid XML', () {
        expect(
          () => WordSerializer().writeBytes(_authored(margin)),
          throwsArgumentError,
        );
      });
    }

    test('a newly authored scalar overrides a named table style', () {
      final document = _authored(4, styleId: 'Styled');
      document.package = _package(
        '',
        styles: _style('Styled', properties: _margins('160')),
      );
      final reopened = _reopen(document);
      expect(_table(reopened).properties.cellMargin, 4);
      expect(_directMargins(reopened), hasLength(1));
    });
  });

  group('undeclared DOCX table margins', () {
    const nativeDefaults =
        '<w:tblCellMar><w:top w:w="0" w:type="dxa"/>'
        '<w:left w:w="115" w:type="dxa"/><w:bottom w:w="0" w:type="dxa"/>'
        '<w:right w:w="115" w:type="dxa"/></w:tblCellMar>';

    for (final (label, properties, styles) in [
      ('unstyled default', '', ''),
      ('empty margin declaration', '<w:tblCellMar/>', ''),
      (
        'named style with no margins',
        '<w:tblStyle w:val="Bare"/>',
        _style('Bare'),
      ),
      (
        'implicit default style with no margins',
        '',
        _style('Bare', isDefault: true),
      ),
    ]) {
      test('$label matches the format defaults without adding padding XML', () {
        var document = _import(properties, styles: styles);
        final flattened = _import(
          '$properties$nativeDefaults'.replaceFirst('<w:tblCellMar/>', ''),
          styles: styles,
        );
        final source = _marginXml(document);
        final expectedPage = WordLayoutEngine(
          font: null,
        ).layout(flattened).pages.single;
        for (var cycle = 0; cycle <= 3; cycle++) {
          final insets = _table(document).properties.cellInsets;
          expect(
            (insets.left, insets.top, insets.right, insets.bottom),
            (5.75, 0, 5.75, 0),
          );
          final page = WordLayoutEngine(
            font: null,
          ).layout(document).pages.single;
          final line = page.lines.single;
          final expected = expectedPage.lines.single;
          expect(
            (line.boxX, line.y, line.boxWidth),
            (expected.boxX, expected.y, expected.boxWidth),
          );
          expect(page.frames.single.height, expectedPage.frames.single.height);
          expect(_marginXml(document), source);
          document = _reopen(document);
        }
      });
    }

    test('implicit padding fits a cell narrower than the native insets', () {
      final package = _package('');
      final part = package.getPart('/word/document.xml')!;
      part.writeText(part.readText().replaceFirst('w:w="2400"', 'w:w="200"'));
      var document = WordDeserializer().read(package);
      for (var cycle = 0; cycle <= 2; cycle++) {
        final page = WordLayoutEngine(font: null).layout(document).pages.single;
        expect(page.frames.single.width, 10);
        expect(
          page.lines.first.boxX - page.frames.single.x,
          closeTo(2.5, 1e-6),
        );
        expect(page.lines.first.boxWidth, closeTo(5, 1e-6));
        expect(_directMargins(document), isEmpty);
        expect(_table(document).properties.cellInsets.left, 5.75);
        document = _reopen(document);
      }
    });

    test('an empty declaration inherits an authored style margin', () {
      final document = _import(
        '<w:tblStyle w:val="Padded"/><w:tblCellMar/>',
        styles: _style('Padded', properties: _margins('120')),
      );
      final reopened = _reopen(document);
      expect(_table(reopened).properties.cellInsets.left, 6);
      expect(_table(reopened).properties.cellInsets.top, 6);
      expect(_marginXml(reopened), _marginXml(document));
    });

    test('changing the style materializes the implicit insets', () {
      final document = _import('');
      final table = _table(document);
      final reader = WordDeserializer();
      const preset = WordTableStylePreset.ocean;
      reader.editTableStructure(
        document,
        [table],
        [table],
        () => reader.setTableStylePreset(table, preset),
        preset: preset,
      );
      final reopened = _reopen(document);
      final insets = _table(reopened).properties.cellInsets;
      expect(
        (insets.left, insets.top, insets.right, insets.bottom),
        (5.75, 0, 5.75, 0),
      );
      expect(
        _directMargins(reopened).single.childElements.map(
          (element) => element.getAttribute('w', namespaceUri: _w),
        ),
        ['0', '115', '0', '115'],
      );
    });
  });

  group('direct uniform source margins', () {
    for (final width in ['0', '120', '32767', ' +00120 ']) {
      test('native width $width is projected and source remains sparse', () {
        var document = _import('${_margins(width)}<x:opaque x:value="keep"/>');
        final original = _marginXml(document);
        for (var cycle = 0; cycle < 3; cycle++) {
          expect(
            _table(document).properties.cellMargin,
            int.parse(width.trim()) / 20,
          );
          expect(_marginXml(document), original);
          _table(document).properties.alignment = WmlJustification.center;
          document = _reopen(document);
          expect(
            _table(document).properties.sourcePropertiesXml,
            contains('<x:opaque x:value="keep"/>'),
          );
        }
      });
    }

    test('native namespace aliases retain their original source', () {
      final document = _import(_margins('25', prefix: 'm'));
      final original = _marginXml(document);
      expect(_table(document).properties.cellMargin, 1.25);
      expect(_marginXml(_reopen(document)), original);
    });

    test(
      'an intentional scalar edit replaces only its direct margin subtree',
      () {
        final document = _import(
          '${_margins('120')}<x:opaque x:value="keep"/>',
        );
        _table(document).properties.cellMargin = 0;
        final reopened = _reopen(document);
        expect(_table(reopened).properties.cellMargin, 0);
        expect(_directMargins(reopened), hasLength(1));
        expect(
          _table(reopened).properties.sourcePropertiesXml,
          contains('<x:opaque x:value="keep"/>'),
        );
      },
    );
  });

  group('direct physical margins in layout', () {
    for (final hasVerticalPadding in [false, true]) {
      test('preserves and lays out the authored edges, vertical padding '
          '$hasVerticalPadding', () {
        final properties =
            '<w:tblCellMar>'
            '${hasVerticalPadding ? '<w:top w:w="40" w:type="dxa"/>' : ''}'
            '<w:left w:w="70" w:type="dxa"/>'
            '${hasVerticalPadding ? '<w:bottom w:w="180" w:type="dxa"/>' : ''}'
            '<w:right w:w="120" w:type="dxa"/></w:tblCellMar>';
        final document = _import(properties);
        final original = _marginXml(document);
        final engine = WordLayoutEngine(font: null, measure: (_, _, _) => 5);
        for (final version in [document, _reopen(document)]) {
          expect(_marginXml(version), original);
          final page = engine.layout(version).pages.single;
          final cell = page.frames.single;
          final line = page.lines.single;
          expect(line.boxX, cell.x + 3.5);
          expect(line.boxWidth, cell.width - 9.5);
          expect(line.y, cell.y + (hasVerticalPadding ? 2 : 0));
          expect(
            cell.height,
            closeTo(line.height + (hasVerticalPadding ? 11 : 0), 0.001),
          );
        }

        _table(document).properties.cellMargin = 8;
        for (final version in [document, _reopen(document)]) {
          final page = engine.layout(version).pages.single;
          final cell = page.frames.single;
          final line = page.lines.single;
          expect(line.boxX, cell.x + 8);
          expect(line.boxWidth, cell.width - 16);
          expect(line.y, cell.y + 8);
        }
      });
    }
  });

  group('row table margin exceptions', () {
    const rowMargins =
        '<m:tblCellMar><m:top m:w="60" m:type="dxa"/>'
        '<m:start m:w="360" m:type="dxa"/><m:end m:w="0" m:type="dxa"/>'
        '</m:tblCellMar>';
    const cellMargins =
        '<w:tcPr><w:tcMar><w:start w:w="40" w:type="dxa"/>'
        '<w:bottom w:w="100" w:type="dxa"/></w:tcMar></w:tcPr>';

    WmlDocument readRows(
      String declaration, {
      bool rtl = false,
      bool local = false,
    }) {
      final package = _package(
        '${rtl ? '<w:bidiVisual/>' : ''}<w:tblStyle w:val="Parent"/>',
        styles: _style('Parent', properties: _margins('80')),
      );
      final part = package.getPart('/word/document.xml')!;
      final xml = part.readText();
      final row = xml.substring(xml.indexOf('<w:tr>'), xml.indexOf('</w:tbl>'));
      final withException = row
          .replaceFirst('<w:tr>', '<w:tr><w:tblPrEx>$declaration</w:tblPrEx>')
          .replaceFirst('<w:tc>', '<w:tc>${local ? cellMargins : ''}');
      part.writeText(xml.replaceFirst(row, '$row$withException'));
      return WordDeserializer().read(package);
    }

    void expectLayoutInsets(
      WmlDocument document,
      List<(double, double, double, double)> expected,
    ) {
      final page = WordLayoutEngine(font: null).layout(document).pages.single;
      expect(page.frames, hasLength(expected.length));
      expect(page.lines, hasLength(expected.length));
      for (final (index, cell) in page.frames.indexed) {
        final line = page.lines[index];
        final left = line.boxX - cell.x;
        final top = line.y - cell.y;
        final (expectedLeft, expectedTop, expectedRight, expectedBottom) =
            expected[index];
        expect(left, closeTo(expectedLeft, 1e-6));
        expect(top, closeTo(expectedTop, 1e-6));
        expect(cell.width - line.boxWidth - left, closeTo(expectedRight, 1e-6));
        expect(cell.height - line.height - top, closeTo(expectedBottom, 1e-6));
      }
    }

    String marginContent(WmlTableRow row) => row.tableMarginException!.xml
        .replaceAll(RegExp(r' xmlns:[^=]+="[^"]*"'), '');

    for (final rtl in [false, true]) {
      test(
        'style, row, and cell edges cascade through DOCX saves (RTL=$rtl)',
        () {
          const spacing = '<w:tblCellSpacing w:w="40" w:type="dxa"/>';
          var document = readRows('$spacing$rowMargins', rtl: rtl, local: true);
          for (var cycle = 0; cycle <= 3; cycle++) {
            final row = _table(document).rows.last;
            expect(row.tableSpacingExceptionTwips, 40);
            expect(marginContent(row), rowMargins);
            expectLayoutInsets(document, [
              (4.0, 4.0, 4.0, 4.0),
              (rtl ? 0.0 : 2.0, 3.0, rtl ? 2.0 : 0.0, 5.0),
            ]);
            document = _reopen(document);
          }
        },
      );
    }

    test(
      'row geometry feeds AutoFit, cloning, row insertion, and ODT export',
      () async {
        final document = readRows(rowMargins, local: false);
        final table = _table(document);
        final fitted = WordTable.contentFitGrid(
          table,
          contentWidth: 400,
          measureBlock: (_) => 80.0,
        );
        expect(fitted.single, 98);
        final expected = [(4.0, 4.0, 4.0, 4.0), (18.0, 3.0, 0.0, 4.0)];
        expectLayoutInsets(document, expected);
        table.properties.rightToLeft = true;
        expectLayoutInsets(document, [
          (4.0, 4.0, 4.0, 4.0),
          (0.0, 3.0, 18.0, 4.0),
        ]);
        table.properties.rightToLeft = false;
        final odt = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(document),
        );
        expectLayoutInsets(odt, expected);
        final cloned = WmlClone.block(table) as WmlTable;
        final margin = table.rows.last.tableMarginException;
        expect(cloned.rows.last.tableMarginException, margin);
        WordTable.insertRow(cloned, cloned.rows.length);
        expect(cloned.rows.last.tableMarginException, margin);
      },
    );

    test(
      'duplicate or unsupported margins round-trip without changing layout',
      () {
        for (final declaration in [
          '$rowMargins$rowMargins',
          rowMargins.replaceFirst('m:type="dxa"', 'm:type="pct"'),
        ]) {
          final document = readRows(declaration);
          final source = _table(document).rows.last.tableMarginException!;
          expect(source.edges, isNull);
          final reopened = _reopen(document);
          expect(marginContent(_table(reopened).rows.last), declaration);
          expectLayoutInsets(reopened, [
            (4.0, 4.0, 4.0, 4.0),
            (4.0, 4.0, 4.0, 4.0),
          ]);
        }
      },
    );
  });

  group('style cell margin overrides', () {
    String override(String region, String edges) {
      final properties = '<w:tcPr><w:tcMar>$edges</w:tcMar></w:tcPr>';
      return region == 'base'
          ? properties
          : '<w:tblStylePr w:type="$region">$properties</w:tblStylePr>';
    }

    String edge(String name, int twips) =>
        '<w:$name w:w="$twips" w:type="dxa"/>';

    test(
      'row-wide styles cascade by region, direction, and direct formatting',
      () async {
        final parent = _style(
          'Parent',
          properties: _margins('80'),
          extra:
              override('base', edge('bottom', 100)) +
              override('firstCol', edge('left', 240) + edge('top', 100)) +
              override('firstRow', edge('top', 120) + edge('bottom', 0)) +
              override('band1Horz', edge('end', 160)) +
              override('band2Horz', edge('end', 180)),
        );
        final child = _style(
          'Child',
          basedOn: '<w:basedOn w:val="Parent"/>',
          extra:
              override('firstRow', edge('top', 160)) +
              override('nwCell', edge('start', 320)) +
              override('wholeTable', edge('bottom', 1000)),
        );
        final package = _package(
          '<w:tblStyle w:val="Child"/><w:tblLook w:firstColumn="1" w:firstRow="1" '
          'w:noHBand="0" w:noVBand="1"/>',
          styles: '$parent$child',
        );
        final part = package.getPart('/word/document.xml')!;
        final xml = part.readText();
        const cell = '<w:tc><w:p><w:r><w:t>Cell</w:t></w:r></w:p></w:tc>';
        final direct = cell.replaceFirst(
          '<w:tc>',
          '<w:tc><w:tcPr><w:tcMar>${edge('top', 0)}</w:tcMar></w:tcPr>',
        );
        part.writeText(
          xml
              .replaceFirst(
                '<w:gridCol w:w="2400"/>',
                '<w:gridCol w:w="2400"/>' * 2,
              )
              .replaceFirst(
                '<w:tr>$cell</w:tr>',
                '<w:tr>$direct$cell</w:tr>'
                    '<w:tr><w:tblPrEx><w:tblCellMar>${edge('top', 200)}'
                    '</w:tblCellMar></w:tblPrEx>$cell$cell</w:tr>'
                    '<w:tr>$cell$cell</w:tr>',
              ),
        );
        var document = WordDeserializer().read(package);
        final styles = _stylesXml(document);

        List<(double, double, double, double)> rowInsets(WmlDocument doc) {
          final table = _table(doc);
          final padding = WordTableRowInsets(table);
          return List.generate(table.rows.length, (index) {
            final i = padding.at(index);
            return (i.left, i.top, i.right, i.bottom);
          });
        }

        const expected = [
          (16.0, 8.0, 4.0, 0.0),
          (12.0, 10.0, 8.0, 5.0),
          (12.0, 5.0, 9.0, 5.0),
        ];
        expect(rowInsets(document), expected);
        final table = _table(document);
        expect(
          WordTable.contentFitGrid(
            table,
            contentWidth: 400,
            measureBlock: (_) => 80,
          ),
          [101, 101],
        );

        List<double> topPadding(WmlDocument doc) {
          final page = WordLayoutEngine(font: null).layout(doc).pages.single;
          return [
            for (final (index, frame) in page.frames.indexed)
              page.lines[index].y - frame.y,
          ];
        }

        expect(topPadding(document), [0, 8, 10, 10, 5, 5]);
        final odt = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(document),
        );
        expect(topPadding(odt), [0, 8, 10, 10, 5, 5]);
        for (var cycle = 0; cycle < 3; cycle++) {
          document = _reopen(document);
          expect(_stylesXml(document), styles);
          expect(rowInsets(document), expected);
          expect(topPadding(document), [0, 8, 10, 10, 5, 5]);
        }

        final changed = _table(document).properties;
        changed.rightToLeft = true;
        // The first logical column is now physically right, so nwCell is inactive.
        expect(rowInsets(document), [
          (4.0, 8.0, 12.0, 0.0),
          (8.0, 10.0, 12.0, 5.0),
          (9.0, 5.0, 12.0, 5.0),
        ]);
        changed.styleLook = const WmlTableStyleLook(
          firstRow: false,
          firstColumn: false,
          lastRow: false,
          lastColumn: false,
          bandedRows: true,
          bandedColumns: false,
        );
        expect(rowInsets(_reopen(document)), [
          (8.0, 4.0, 4.0, 5.0),
          (9.0, 10.0, 4.0, 5.0),
          (8.0, 4.0, 4.0, 5.0),
        ]);
      },
    );

    test(
      'an implicit style updates when a different named style is applied',
      () {
        final document = _import(
          '<w:tblLook w:firstRow="1"/>',
          styles:
              _style(
                'Default',
                properties: _margins('80'),
                extra: override('firstRow', edge('top', 100)),
                isDefault: true,
              ) +
              _style(
                'Replacement',
                extra: override('firstRow', edge('top', 240)),
              ),
        );
        final table = _table(document);
        expect(WordTableRowInsets(table).at(0).top, 5);
        final reader = WordDeserializer();
        final style = reader
            .documentTableStyles(document)
            .singleWhere((style) => style.id == 'Replacement');
        reader.setDocumentTableStyle(table, style, document: document);
        expect(WordTableRowInsets(table).at(0).top, 12);
        expect(WordTableRowInsets(_table(_reopen(document))).at(0).top, 12);
      },
    );

    test('a tall banded row keeps its original style when paginated', () {
      WmlDocument fixture({required bool flattened}) {
        final package = _package(
          '<w:tblStyle w:val="Probe"/><w:tblLook w:firstRow="1" w:noHBand="0"/>',
          styles: _style(
            'Probe',
            properties: _margins('80'),
            extra: flattened
                ? ''
                : override('firstRow', edge('start', 520)) +
                      override('band1Horz', edge('start', 340)),
          ),
        );
        final part = package.getPart('/word/document.xml')!;
        final xml = part.readText();
        final row = xml.substring(
          xml.indexOf('<w:tr>'),
          xml.indexOf('</w:tbl>'),
        );
        String directRow(int width) => flattened
            ? '<w:tblPrEx><w:tblCellMar>${edge('left', width)}</w:tblCellMar></w:tblPrEx>'
            : '';
        final header = row.replaceFirst('<w:tr>', '<w:tr>${directRow(520)}');
        final body = row
            .replaceFirst('<w:tr>', '<w:tr>${directRow(340)}')
            .replaceFirst(
              '>Cell<',
              '>${List.filled(260, 'continuation').join(' ')}<',
            );
        part.writeText(xml.replaceFirst(row, '$header$body'));
        final document = WordDeserializer().read(package);
        document.sections.single
          ..pageSize = const WmlPageSize(width: 310, height: 190)
          ..margins = const WmlPageMargins(
            top: 24,
            bottom: 24,
            left: 24,
            right: 24,
            header: 0,
            footer: 0,
          );
        return document;
      }

      List<List<(double, double, double)>> position(WmlDocument doc) => [
        for (final page in WordLayoutEngine(font: null).layout(doc).pages)
          [for (final line in page.lines) (line.boxX, line.y, line.boxWidth)],
      ];
      final styled = position(fixture(flattened: false));
      final flattened = position(fixture(flattened: true));
      expect(styled.length, greaterThan(2));
      expect(styled, flattened);
    });
  });

  group('table style margin inheritance', () {
    final parent = _style('Parent', properties: _margins('120'));
    final child = _style('Child', basedOn: '<w:basedOn w:val="Parent"/>');

    test('named inheritance stays inherited through unrelated saves', () {
      var document = _import(
        '<w:tblStyle w:val="Child"/>',
        styles: '$parent$child',
      );
      for (var cycle = 0; cycle < 3; cycle++) {
        expect(_table(document).properties.cellMargin, 6);
        expect(_directMargins(document), isEmpty);
        _table(document).properties.alignment = WmlJustification.right;
        document = _reopen(document);
      }
      final styles = document.package!.getPart('/word/styles.xml')!;
      styles.writeText(styles.readText().replaceAll('w:w="120"', 'w:w="160"'));
      final changedStyle = WordDeserializer().read(document.package!);
      expect(_table(changedStyle).properties.cellMargin, 8);
      expect(_directMargins(changedStyle), isEmpty);
    });

    test('child and direct exact values each override their parent', () {
      final styles =
          '$parent${_style('Child', basedOn: '<w:basedOn w:val="Parent"/>', properties: _margins('0'))}';
      expect(
        _table(
          _import('<w:tblStyle w:val="Child"/>', styles: styles),
        ).properties.cellMargin,
        0,
      );
      final direct = _import(
        '<w:tblStyle w:val="Child"/>${_margins('40')}',
        styles: styles,
      );
      expect(_table(_reopen(direct)).properties.cellMargin, 2);
    });

    test('an opaque child declaration blocks a guessed parent margin', () {
      final styles =
          '$parent${_style('Child', basedOn: '<w:basedOn w:val="Parent"/>', properties: '<w:tblCellMar><x:top w:w="0" w:type="dxa"/></w:tblCellMar>')}';
      final document = _import('<w:tblStyle w:val="Child"/>', styles: styles);
      final sourceStyles = _stylesXml(document);
      final reopened = _reopen(document);
      expect(_table(reopened).properties.cellInsets.vertical, 8);
      expect(_directMargins(reopened), isEmpty);
      expect(_stylesXml(reopened), sourceStyles);
    });

    test('a unique default table style supplies an inherited scalar', () {
      var document = _import(
        '',
        styles: _style('Default', properties: _margins('140'), isDefault: true),
      );
      for (var cycle = 0; cycle < 2; cycle++) {
        expect(_table(document).properties.cellMargin, 7);
        expect(_directMargins(document), isEmpty);
        document = _reopen(document);
      }
    });

    const asymmetric =
        '<w:tblCellMar><w:top w:w="40" w:type="dxa"/>'
        '<w:left w:w="108" w:type="dxa"/>'
        '<w:bottom w:w="80" w:type="dxa"/>'
        '<w:right w:w="144" w:type="dxa"/></w:tblCellMar>';

    (double, double, double, double) insets(WmlDocument document) {
      final padding = _table(document).properties.cellInsets;
      return (padding.left, padding.top, padding.right, padding.bottom);
    }

    test('each edge inherits through the parent, child and direct table', () {
      const explicitBottom =
          '<w:tblCellMar><w:bottom w:w="0" w:type="dxa"/></w:tblCellMar>';
      var document = _import(
        '<w:tblStyle w:val="Child"/>$explicitBottom',
        styles:
            '${_style('Parent', properties: asymmetric)}'
            '${_style('Child', basedOn: '<w:basedOn w:val="Parent"/>', properties: '<w:tblCellMar><w:top w:w="60" w:type="dxa"/></w:tblCellMar>')}',
      );
      final sourceStyles = _stylesXml(document);
      final sourceMargins = _marginXml(document);
      for (var cycle = 0; cycle <= 3; cycle++) {
        expect(insets(document), (5.4, 3, 7.2, 0));
        final page = WordLayoutEngine(font: null).layout(document).pages.single;
        expect(page.lines.single.y - page.frames.single.y, closeTo(3, .001));
        expect(
          page.frames.single.height - page.lines.single.height,
          closeTo(3, .001),
        );
        expect(_marginXml(document), sourceMargins);
        expect(_stylesXml(document), sourceStyles);
        if (cycle < 3) document = _reopen(document);
      }
      final reader = WordDeserializer();
      final table = _table(document);
      const preset = WordTableStylePreset.ocean;
      reader.editTableStructure(
        document,
        [table],
        [table],
        () => reader.setTableStylePreset(table, preset),
        preset: preset,
      );
      expect(insets(document), (5.4, 3, 7.2, 0));
      final reopened = _reopen(document);
      expect(insets(reopened), (5.4, 3, 7.2, 0));
      expect(_directMargins(reopened).single.childElements, hasLength(4));
    });

    test(
      'a partial declaration fills unresolved physical edges with defaults',
      () {
        final document = _import(
          '<w:tblCellMar><w:top w:w="60" w:type="dxa"/></w:tblCellMar>',
        );
        final reopened = _reopen(document);
        expect(insets(reopened), (5.75, 3, 5.75, 0));
        expect(_marginXml(reopened), _marginXml(document));
      },
    );

    test('logical aliases obey cascade order and follow inherited direction', () {
      const parentMargins =
          '<w:bidiVisual/><w:tblCellMar><w:top w:w="40" w:type="dxa"/>'
          '<w:start w:w="108" w:type="dxa"/><w:end w:w="144" w:type="dxa"/>'
          '<w:bottom w:w="80" w:type="dxa"/></w:tblCellMar>';
      const childMargins =
          '<w:tblCellMar><w:left w:w="160" w:type="dxa"/></w:tblCellMar>';
      const directMargins =
          '<w:tblCellMar><w:right w:w="200" w:type="dxa"/>'
          '<w:end w:w="60" w:type="dxa"/></w:tblCellMar>';
      var document = _import(
        '<w:tblStyle w:val="Child"/>$directMargins',
        styles:
            '${_style('Parent', properties: parentMargins)}'
            '${_style('Child', basedOn: '<w:basedOn w:val="Parent"/>', properties: childMargins)}',
      );
      expect(_table(document).properties.rightToLeft, isTrue);
      expect(insets(document), (3, 2, 8, 4));
      final source = _marginXml(document);
      final styles = _stylesXml(document);
      for (final rtl in [true, false, true]) {
        _table(document).properties.rightToLeft = rtl;
        final expected = rtl ? (3.0, 2.0, 8.0, 4.0) : (8.0, 2.0, 3.0, 4.0);
        expect(insets(document), expected);
        final page = WordLayoutEngine(font: null).layout(document).pages.single;
        expect(
          page.lines.single.boxX,
          closeTo(page.frames.single.x + expected.$1, .001),
        );
        document = _reopen(document);
        expect(_table(document).properties.rightToLeft, rtl);
        expect(insets(document), expected);
        expect(_marginXml(document), source);
        expect(_stylesXml(document), styles);
      }

      final reader = WordDeserializer();
      final table = _table(document);
      const preset = WordTableStylePreset.ocean;
      reader.editTableStructure(
        document,
        [table],
        [table],
        () => reader.setTableStylePreset(table, preset),
        preset: preset,
      );
      final reopened = _reopen(document);
      expect(insets(reopened), (3, 2, 8, 4));
      final margins = _directMargins(reopened).single;
      expect(
        margins
            .firstChild('left', namespaceUri: _w)
            ?.getAttribute('w', namespaceUri: _w),
        '160',
      );
      expect(
        margins
            .firstChild('right', namespaceUri: _w)
            ?.getAttribute('w', namespaceUri: _w),
        '60',
      );
    });

    test('a direct start margin wins over its legacy alias', () {
      final document = _import(
        '<w:tblCellMar><w:start w:w="0" w:type="dxa"/>'
        '<w:left w:w="80" w:type="dxa"/><w:right w:w="140" w:type="dxa"/>'
        '</w:tblCellMar>',
      );
      final reopened = _reopen(document);
      expect(insets(reopened), (0, 0, 7, 0));
      expect(_marginXml(reopened), _marginXml(document));
    });

    for (final named in [false, true]) {
      test(
        'asymmetric margins inherit from a ${named ? 'named parent' : 'default style'}',
        () {
          var document = _import(
            named ? '<w:tblStyle w:val="Child"/>' : '',
            styles:
                '${_style('Parent', properties: asymmetric, isDefault: !named)}'
                '${_style('Child', basedOn: '<w:basedOn w:val="Parent"/>')}',
          );
          final styles = _stylesXml(document);
          for (var cycle = 0; cycle <= 3; cycle++) {
            expect(insets(document), (5.4, 2, 7.2, 4));
            final page = WordLayoutEngine(
              font: null,
            ).layout(document).pages.single;
            final line = page.lines.single;
            final cell = page.frames.single;
            expect(line.boxX, closeTo(cell.x + 5.4, .001));
            expect(line.boxWidth, closeTo(cell.width - 12.6, .001));
            expect(line.y, closeTo(cell.y + 2, .001));
            expect(cell.height, closeTo(line.height + 6, .001));
            expect(_directMargins(document), isEmpty);
            expect(_stylesXml(document), styles);
            if (cycle < 3) {
              _table(document).properties.alignment = WmlJustification.right;
              document = _reopen(document);
            }
          }
          _table(document).properties.cellMargin = 6;
          expect(insets(_reopen(document)), (6, 6, 6, 6));
        },
      );
    }

    test('replacing a table style retains inherited physical margins', () {
      final document = _import(
        '',
        styles: _style('Parent', properties: asymmetric, isDefault: true),
      );
      final reader = WordDeserializer();
      final table = _table(document);
      const preset = WordTableStylePreset.ocean;
      reader.editTableStructure(
        document,
        [table],
        [table],
        () => reader.setTableStylePreset(table, preset),
        preset: preset,
      );
      expect(insets(document), (5.4, 2, 7.2, 4));
      final reopened = _reopen(document);
      expect(insets(reopened), (5.4, 2, 7.2, 4));
      expect(_directMargins(reopened), hasLength(1));
      expect(_table(reopened).properties.styleId, preset.id);
    });

    test('ambiguous default styles use format defaults', () {
      final document = _import(
        '',
        styles:
            '${_style('One', properties: _margins('0'), isDefault: true)}'
            '${_style('Two', properties: _margins('120'), isDefault: true)}',
      );
      final insets = _table(document).properties.cellInsets;
      expect(
        (insets.left, insets.top, insets.right, insets.bottom),
        (5.75, 0, 5.75, 0),
      );
      expect(_directMargins(_reopen(document)), isEmpty);
    });

    test(
      'reusing a reader does not carry direct-margin ownership across documents',
      () {
        final reader = WordDeserializer();
        expect(
          _table(reader.read(_package(_margins('0')))).properties.cellMargin,
          0,
        );
        final inherited = reader.read(
          _package('<w:tblStyle w:val="Child"/>', styles: '$parent$child'),
        );
        expect(_table(inherited).properties.cellMargin, 6);
      },
    );
  });

  group('opaque source margin containers', () {
    final uniform = _margins('120');
    final invalid = <String, String>{
      'duplicate edge': uniform.replaceFirst(
        '</w:tblCellMar>',
        '<w:left w:w="120" w:type="dxa"/></w:tblCellMar>',
      ),
      'duplicate logical edge': uniform
          .replaceAll('w:left', 'w:start')
          .replaceAll('w:right', 'w:start'),
      'negative': _margins('-1'),
      'noninteger': _margins('120.0'),
      'nonfinite': _margins('NaN'),
      'overflow': _margins('32768'),
      'nil': uniform.replaceAll('w:type="dxa"', 'w:type="nil"'),
      'missing type': uniform.replaceAll(' w:type="dxa"', ''),
      'foreign edge': uniform.replaceFirst('<w:left ', '<x:left '),
      'foreign attribute': uniform.replaceFirst('w:w="120"', 'x:w="120"'),
      'extension root attribute': uniform.replaceFirst(
        '<w:tblCellMar>',
        '<w:tblCellMar x:mode="keep">',
      ),
      'nested content': uniform.replaceFirst(
        '<w:top w:w="120" w:type="dxa"/>',
        '<w:top w:w="120" w:type="dxa"><x:keep/></w:top>',
      ),
      'nonwhitespace text': uniform.replaceFirst(
        '<w:tblCellMar>',
        '<w:tblCellMar>active',
      ),
      'duplicate containers': '$uniform$uniform',
    };
    for (final entry in invalid.entries) {
      test('${entry.key} remains opaque through unrelated edits', () {
        var document = _import(
          '<w:tblStyle w:val="Zero"/>${entry.value}',
          styles: _style('Zero', properties: _margins('0')),
        );
        final original = _marginXml(document);
        for (var cycle = 0; cycle < 3; cycle++) {
          expect(_table(document).properties.cellMargin, 4);
          expect(_marginXml(document), original);
          _table(document).properties.alignment = WmlJustification.center;
          document = _reopen(document);
        }
      });
    }
  });

  group('margin style lookup obeys native XML ownership', () {
    final zero = _style('Zero', properties: _margins('0'));
    final invalidChildren = <String, String>{
      'foreign basedOn': _style('Child', basedOn: '<x:basedOn w:val="Zero"/>'),
      'nested basedOn': _style(
        'Child',
        basedOn: '<x:extension><w:basedOn w:val="Zero"/></x:extension>',
      ),
      'duplicate basedOn': _style(
        'Child',
        basedOn: '<w:basedOn w:val="Zero"/><w:basedOn w:val="Zero"/>',
      ),
      'foreign style':
          '<x:style w:type="table" w:styleId="Child"><w:basedOn w:val="Zero"/></x:style>',
      'nested style':
          '<x:extension>${_style('Child', properties: _margins('0'))}</x:extension>',
      'historical properties': _style(
        'Child',
        properties:
            '<w:tblPrChange><w:tblPr>${_margins('0')}</w:tblPr></w:tblPrChange>',
      ),
      'conditional properties': _style(
        'Child',
        extra:
            '<w:tblStylePr w:type="firstRow"><w:tblPr>${_margins('0')}</w:tblPr></w:tblStylePr>',
      ),
      'foreign properties': _style(
        'Child',
        extra: '<x:tblPr>${_margins('0')}</x:tblPr>',
      ),
      'outside properties': _style(
        'Child',
        extra: '<x:extension>${_margins('0')}</x:extension>',
      ),
    };
    for (final entry in invalidChildren.entries) {
      test('${entry.key} does not supply an effective table margin', () {
        final document = _import(
          '<w:tblStyle w:val="Child"/>',
          styles: '$zero${entry.value}',
        );
        final sourceStyles = _stylesXml(document);
        for (final version in [document, _reopen(document)]) {
          final insets = _table(version).properties.cellInsets;
          expect(
            (insets.left, insets.top, insets.right, insets.bottom),
            (5.75, 0, 5.75, 0),
          );
        }
        final reopened = _reopen(document);
        expect(_directMargins(reopened), isEmpty);
        expect(_stylesXml(reopened), sourceStyles);
      });
    }

    test('historical direct properties do not replace current margins', () {
      final document = _import(
        '<w:tblStyle w:val="Zero"/><w:tblPrChange><w:tblPr>'
        '${_margins('120')}</w:tblPr></w:tblPrChange>',
        styles: zero,
      );
      expect(_table(document).properties.cellMargin, 0);
      expect(_directMargins(document), isEmpty);
      final reopened = _reopen(document);
      expect(_table(reopened).properties.cellMargin, 0);
      expect(
        _table(reopened).properties.sourcePropertiesXml,
        contains('w:w="120"'),
      );
    });
  });
}
