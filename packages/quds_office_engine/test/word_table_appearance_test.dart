import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:quds_office_engine/src/automation/operations/word_structure_steps.dart';
import 'package:test/test.dart';

const _w = OfficeNamespaces.w;

WmlTable _table(WmlDocument document) =>
    document.sections.single.blocks.whereType<WmlTable>().single;

const _allRegions =
    '<a:tblLook xmlns:a="$_w" xmlns:x="urn:table-extension" '
    'x:val="retain" a:val="81E0" a:firstRow="1" a:lastRow="1" '
    'a:firstColumn="1" a:lastColumn="1" a:noHBand="0" a:noVBand="0"/>';

WmlDocument _styledDocument({bool rtl = false, String look = _allRegions}) {
  String region(String name, String fill, {bool bold = false}) =>
      '<w:tblStylePr w:type="$name">'
      '${name == 'firstRow' ? '<w:pPr><w:spacing w:after="160"/></w:pPr>' : ''}'
      '${bold ? '<w:rPr><w:b/></w:rPr>' : ''}'
      '<w:tcPr><w:shd w:val="clear" w:fill="$fill"/></w:tcPr></w:tblStylePr>';
  final package = OpcPackage.create(OpcPackageKind.word);
  final styles =
      '<w:styles xmlns:w="$_w">'
      '<w:style w:type="table" w:customStyle="1" w:styleId="Parent"><w:name w:val="Parent"/>'
      '<w:tblPr><w:tblStyleRowBandSize w:val="2"/>'
      '<w:tblStyleColBandSize w:val="2"/></w:tblPr>'
      '${region('firstRow', '112233', bold: true)}'
      '${region('lastRow', '223344')}'
      '${region('firstCol', '334455')}'
      '${region('lastCol', '445566')}'
      '${region('band1Horz', '506070', bold: true)}'
      '${region('band2Horz', '605040')}'
      '${region('band1Vert', '708090')}'
      '${region('band2Vert', '908070')}'
      '${region('nwCell', 'AA1100')}'
      '${region('neCell', 'AA2200')}'
      '${region('wholeTable', 'EFEFEF')}'
      '</w:style>'
      '<w:style w:type="table" w:customStyle="1" w:styleId="Child"><w:name w:val="Child"/><w:basedOn w:val="Parent"/>'
      '${region('lastRow', '778899')}'
      '</w:style></w:styles>';
  package
      .createPart('/word/styles.xml', OfficeContentTypes.wordStyles)
      .writeText(styles);
  package
      .relationshipsFor('/word/document.xml')
      .add(type: RelationshipTypes.styles, target: 'styles.xml');
  final rows = [
    for (var row = 0; row < 6; row++)
      '<w:tr>${[for (var col = 0; col < 5; col++) '<w:tc>${row == 5 && col == 4 ? '<w:tcPr><w:shd w:val="clear" w:fill="010203"/></w:tcPr>' : ''}'
            '<w:p><w:r><w:t>R${row}C$col</w:t></w:r></w:p></w:tc>'].join()}</w:tr>',
  ].join();
  package
      .getPart('/word/document.xml')!
      .writeText(
        '<w:document xmlns:w="$_w"><w:body>'
        '<w:tbl><w:tblPr><w:tblStyle w:val="Child"/>'
        '${rtl ? '<w:bidiVisual w:val="on"/>' : ''}'
        '$look</w:tblPr>'
        '<w:tblGrid>${List.filled(5, '<w:gridCol w:w="1100"/>').join()}</w:tblGrid>'
        '$rows</w:tbl></w:body></w:document>',
      );
  return WordDeserializer().read(package);
}

List<LaidOutBox> _cells(WmlDocument document) => WordLayoutEngine(font: null)
    .layout(document)
    .pages
    .expand((page) => page.frames)
    .where((box) => box.kind == LaidOutBoxKind.tableCell && box.height > 0)
    .toList();

WmlDocument _relativeDocument() => WmlDocument(
  sections: [
    WmlSection(
      pageSize: const WmlPageSize(width: 480, height: 500),
      margins: const WmlPageMargins(left: 40, right: 40, top: 35, bottom: 35),
      blocks: [
        WmlTable(
          grid: [60, 90],
          properties: WmlTableProps(
            alignment: WmlJustification.center,
            preferredWidthPercent: 50,
            title: 'Sales & service',
            description: 'Monthly units < target',
          ),
          rows: [
            WmlTableRow(
              cells: [
                for (final text in ['Left width', 'Right width'])
                  WmlTableCell(
                    blocks: [
                      WmlParagraph(inlines: [WmlRun(text: text)]),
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

WmlDocument _conditionalGrid({required bool rtl, required bool merged}) {
  final package = _styledDocument(rtl: rtl).package!;
  String region(String name, String edge, String color) =>
      '<w:tblStylePr w:type="$name"><w:tcPr><w:tcBorders>'
      '<w:$edge w:val="single" w:sz="24" w:color="$color"/>'
      '</w:tcBorders></w:tcPr></w:tblStylePr>';
  package
      .getPart('/word/styles.xml')!
      .writeText(
        '<w:styles xmlns:w="$_w"><w:style w:type="table" w:styleId="Child">'
        '<w:name w:val="Conditional grid"/>'
        '${region('firstCol', 'start', 'FF0000')}'
        '${region('lastCol', 'end', '0000FF')}'
        '${merged ? region('lastRow', 'bottom', '0000FF') : ''}'
        '${merged ? region('band1Horz', 'insideV', '006600') : region('wholeTable', 'insideH', '006600')}'
        '</w:style></w:styles>',
      );
  String cell(String text, {int span = 1, String merge = ''}) =>
      '<w:tc><w:tcPr>'
      '${span > 1 ? '<w:gridSpan w:val="$span"/>' : ''}'
      '${merge.isNotEmpty ? '<w:vMerge w:val="$merge"/>' : ''}'
      '</w:tcPr><w:p><w:r><w:t>$text</w:t></w:r></w:p></w:tc>';
  const omissions =
      '<w:trPr><w:gridBefore w:val="1"/><w:gridAfter w:val="1"/></w:trPr>';
  package
      .getPart('/word/document.xml')!
      .writeText(
        '<w:document xmlns:w="$_w"><w:body>'
        '<w:tbl><w:tblPr><w:tblStyle w:val="Child"/>'
        '${rtl ? '<w:bidiVisual/>' : ''}'
        '<w:tblLook w:val="05E0"/></w:tblPr>'
        '<w:tblGrid><w:gridCol w:w="1200"/><w:gridCol w:w="1700"/>'
        '<w:gridCol w:w="2200"/><w:gridCol w:w="1300"/></w:tblGrid>'
        '${merged ? '<w:tr>${cell('Lead', span: 2, merge: 'restart')}${cell('Header', span: 2)}</w:tr>'
                  '<w:tr>${cell('', span: 2, merge: 'continue')}${cell('Middle', span: 2)}</w:tr>'
                  '<w:tr>${cell('', span: 2, merge: 'continue')}${cell('Foot', span: 2)}</w:tr>' : '<w:tr>${cell('Lead', span: 2)}${cell('Header', span: 2)}</w:tr>'
                  '<w:tr>$omissions${cell('Inset', span: 2)}</w:tr>'
                  '<w:tr>$omissions${cell('Left')}${cell('Right')}</w:tr>'}'
        '</w:tbl></w:body></w:document>',
      );
  return WordDeserializer().read(package);
}

void main() {
  for (final rtl in [false, true]) {
    test(
      'conditional edges align on omitted grid positions, RTL=$rtl',
      () async {
        final doc = _conditionalGrid(rtl: rtl, merged: false);
        final docx = WordSerializer().writeBytes(doc);
        final odt = OdtDocumentWriter.writeBytes(doc);
        final reopened = WordDeserializer().readBytes(docx);
        for (final source in [doc, reopened]) {
          final boxes = _cells(source);
          final header = boxes.first;
          final inset = boxes.singleWhere((box) => box.tableRow == 1);
          expect(inset.tableGridCol, 1);
          expect(inset.width, closeTo(195, .001));
          final offset = rtl
              ? header.x + header.width - inset.x - inset.width
              : inset.x - header.x;
          expect(offset, closeTo(60, .001));
          expect(
            inset.tableBorderSegments().where((edge) => edge.x1 == edge.x2),
            isEmpty,
          );
          final strokes = boxes.expand((box) => box.tableBorderSegments());
          expect(strokes.where((edge) => edge.color == 'FF0000'), hasLength(1));
          expect(strokes.where((edge) => edge.color == '0000FF'), hasLength(1));
          expect(
            strokes
                .where((edge) => edge.color == '006600')
                .map((edge) => edge.x2 - edge.x1),
            unorderedEquals([195.0, 85.0, 110.0]),
          );
        }
        final odtDoc = await OdtDocumentReader.readBytes(odt);
        expect(
          WordTree.paragraphs([
            _table(odtDoc),
          ]).map((p) => p.text).where((text) => text.isNotEmpty),
          ['Lead', 'Header', 'Inset', 'Left', 'Right'],
        );
        expect(
          _cells(odtDoc)
              .expand((box) => box.tableBorderSegments())
              .map((edge) => edge.color)
              .toSet(),
          {'FF0000', '0000FF', '006600'},
        );
        if (Platform.environment['CRISP_WRITER_SHARED_BORDER_DIR']
            case final dir? when !rtl) {
          File('$dir/irregular-style.docx').writeAsBytesSync(docx);
          File('$dir/irregular-style-odt.odt').writeAsBytesSync(odt);
          File(
            '$dir/crisp-irregular-style.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(reopened));
        }
      },
    );

    test(
      'conditional edges follow a vertical merge and terminal row, RTL=$rtl',
      () async {
        final doc = _conditionalGrid(rtl: rtl, merged: true);
        final docx = WordSerializer().writeBytes(doc);
        final odt = OdtDocumentWriter.writeBytes(doc);
        final reopened = WordDeserializer().readBytes(docx);
        for (final source in [
          doc,
          reopened,
          await OdtDocumentReader.readBytes(odt),
        ]) {
          final boxes = _cells(source);
          final master = boxes.first;
          final middle = boxes.singleWhere((box) => box.tableRow == 1);
          final foot = boxes.singleWhere((box) => box.tableRow == 2);
          final strokes = boxes
              .expand((box) => box.tableBorderSegments())
              .toList();
          expect(master.height, closeTo(foot.y + foot.height - master.y, .001));
          final start = strokes.singleWhere((edge) => edge.color == 'FF0000');
          expect(start.y2 - start.y1, closeTo(master.height, .001));
          expect(
            start.x1,
            closeTo(rtl ? master.x + master.width : master.x, .001),
          );
          final inner = strokes.singleWhere((edge) => edge.color == '006600');
          expect(inner.y1, closeTo(middle.y, .001));
          expect(inner.y2, closeTo(middle.y + middle.height, .001));
          final bottom = strokes
              .where((edge) => edge.color == '0000FF' && edge.x1 != edge.x2)
              .toList();
          expect(bottom, hasLength(2));
          expect(
            bottom.map((edge) => edge.y1),
            everyElement(closeTo(foot.y + foot.height, .001)),
          );
        }
        expect(_table(reopened).rows.last.cells.first.borderBottom, isNull);
        if (Platform.environment['CRISP_WRITER_SHARED_BORDER_DIR']
            case final dir?) {
          final name = rtl ? 'merged-style-rtl' : 'merged-style';
          File('$dir/$name.docx').writeAsBytesSync(docx);
          File('$dir/$name-odt.odt').writeAsBytesSync(odt);
          File(
            '$dir/crisp-$name.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(reopened));
        }
      },
    );
  }

  for (final rtl in [false, true]) {
    test(
      'column-region borders follow logical start and insideH, RTL=$rtl',
      () {
        final seed = _styledDocument(
          rtl: rtl,
          look: '<w:tblLook w:val="0480"/>',
        );
        final package = seed.package!;
        final styles = package.getPart('/word/styles.xml')!;
        styles.writeText(
          styles.readText().replaceFirst(
            'w:fill="334455"/></w:tcPr>',
            'w:fill="334455"/><w:tcBorders>'
                '<w:left w:val="single" w:sz="24" w:color="FF00FF"/>'
                '<w:start w:val="single" w:sz="16" w:color="FF0000"/>'
                '<w:insideH w:val="single" w:sz="24" w:color="006600"/>'
                '</w:tcBorders></w:tcPr>',
          ),
        );
        final document = WordDeserializer().read(package);
        final boxes = _cells(document);
        final first = boxes.firstWhere(
          (box) => box.tableRow == 0 && box.tableCol == 0,
        );
        final strokes = boxes
            .expand((box) => box.tableBorderSegments())
            .toList();
        final start = strokes.where((line) => line.color == 'FF0000');
        final inside = strokes.where((line) => line.color == '006600');
        expect(start, hasLength(6));
        expect(
          start.map((line) => line.x1),
          everyElement(rtl ? first.x + first.width : first.x),
        );
        expect(inside, hasLength(5));
        expect(
          inside.map((line) => line.x2 - line.x1),
          everyElement(first.width),
        );
        expect(strokes.where((line) => line.color == 'FF00FF'), isEmpty);
      },
    );
  }

  for (final rtl in [false, true]) {
    for (final merged in [false, true]) {
      test(
        'a conditional stroke follows each overlap, RTL=$rtl merged=$merged',
        () async {
          final seed = _conditionalGrid(rtl: rtl, merged: false).package!;
          seed
              .getPart('/word/styles.xml')!
              .writeText(
                '<w:styles xmlns:w="$_w"><w:style w:type="table" w:styleId="Child">'
                '<w:name w:val="Conditional grid"/>'
                '<w:tblStylePr w:type="wholeTable"><w:tcPr><w:tcBorders>'
                '<w:bottom w:val="single" w:sz="24" w:color="FF0000"/>'
                '<w:insideH w:val="single" w:sz="24" w:color="0000FF"/>'
                '</w:tcBorders></w:tcPr></w:tblStylePr></w:style></w:styles>',
              );
          String spanningRow(String label, String? merge) =>
              '<w:tr><w:trPr><w:trHeight w:val="760" w:hRule="exact"/></w:trPr>'
              '<w:tc><w:tcPr><w:gridSpan w:val="3"/>'
              '${merge == null ? '' : '<w:vMerge w:val="$merge"/>'}'
              '</w:tcPr><w:p><w:r><w:t>$label</w:t></w:r></w:p></w:tc></w:tr>';
          seed
              .getPart('/word/document.xml')!
              .writeText(
                '<w:document xmlns:w="$_w"><w:body>'
                '<w:tbl><w:tblPr><w:tblStyle w:val="Child"/>'
                '<w:tblLayout w:type="fixed"/>'
                '${rtl ? '<w:bidiVisual/>' : ''}</w:tblPr>'
                '<w:tblGrid><w:gridCol w:w="1200"/><w:gridCol w:w="1700"/>'
                '<w:gridCol w:w="2200"/></w:tblGrid>'
                '${spanningRow('Wide', merged ? 'restart' : null)}'
                '${merged ? spanningRow('', 'continue') : ''}'
                '<w:tr><w:trPr><w:gridBefore w:val="1"/><w:gridAfter w:val="1"/>'
                '<w:trHeight w:val="760" w:hRule="exact"/></w:trPr>'
                '<w:tc><w:p><w:r><w:t>Inset</w:t></w:r></w:p></w:tc>'
                '</w:tr></w:tbl></w:body></w:document>',
              );
          final reader = WordDeserializer();
          final doc = reader.read(seed);
          final docx = WordSerializer().writeBytes(doc);
          final reopened = reader.readBytes(docx);
          final odt = OdtDocumentWriter.writeBytes(reopened);
          final odtReopened = await OdtDocumentReader.readBytes(odt);
          for (final source in [doc, reopened, odtReopened]) {
            final boxes = _cells(source);
            final y = boxes.last.y;
            final strokes =
                boxes
                    .expand((box) => box.tableBorderSegments())
                    .where(
                      (edge) =>
                          (edge.y1 - y).abs() < .001 && edge.y1 == edge.y2,
                    )
                    .toList()
                  ..sort((a, b) => a.x1.compareTo(b.x1));
            expect(strokes.map((line) => line.color), [
              'FF0000',
              '0000FF',
              'FF0000',
            ]);
            expect(
              strokes.map((line) => line.x2 - line.x1),
              orderedEquals(
                (rtl ? [110, 85, 60] : [60, 85, 110]).map(
                  (width) => closeTo(width, .001),
                ),
              ),
            );
          }
          if (Platform.environment['CRISP_WRITER_SHARED_BORDER_DIR']
              case final dir? when !rtl && merged) {
            File('$dir/split-style.docx').writeAsBytesSync(docx);
            File('$dir/split-style-odt.odt').writeAsBytesSync(odt);
            File(
              '$dir/crisp-split-style-odt.pdf',
            ).writeAsBytesSync(OfficePdfExport.word(odtReopened));
            File(
              '$dir/crisp-split-style.pdf',
            ).writeAsBytesSync(OfficePdfExport.word(reopened));
          }
        },
      );
    }
  }

  WmlTable insetOverlapTable({required bool wideFirst, bool merged = false}) {
    WmlTableRow wide({WmlVMerge merge = WmlVMerge.none}) => WmlTableRow(
      height: 34,
      heightIsExact: true,
      cells: [WmlTableCell(gridSpan: 3, vMerge: merge)],
    );
    WmlTableRow inset() => WmlTableRow(
      gridBefore: 1,
      gridAfter: 1,
      height: 34,
      heightIsExact: true,
      cells: [WmlTableCell()],
    );
    final table = WmlTable(
      grid: [80, 90, 110],
      properties: WmlTableProps(borders: false)
        ..styleRegionBorders = {
          'wholeTable': {
            'top': (style: 'single', color: 'FF0000', width: 3),
            'bottom': (style: 'single', color: 'FF0000', width: 3),
            'insideH': (style: 'single', color: '0000FF', width: 3),
          },
        },
      rows: wideFirst
          ? [
              wide(merge: merged ? WmlVMerge.restart : WmlVMerge.none),
              if (merged) wide(merge: WmlVMerge.cont),
              inset(),
            ]
          : [inset(), wide()],
    );
    return table;
  }

  WmlDocument gridDocument(WmlTable table) => WmlDocument(
    sections: [
      WmlSection(
        pageSize: const WmlPageSize(width: 440, height: 224),
        margins: const WmlPageMargins(left: 30, right: 30, top: 26, bottom: 26),
        blocks: [table],
      ),
    ],
  );

  test('spaced cells clip a partitioned top edge to the wide cell', () {
    final table = insetOverlapTable(wideFirst: false)
      ..properties.cellSpacingTwips = 100;
    final wide = _cells(gridDocument(table)).last;
    final top =
        wide
            .tableBorderSegments()
            .where((edge) => edge.y1 == wide.y && edge.y2 == wide.y)
            .toList()
          ..sort((a, b) => a.x1.compareTo(b.x1));
    expect(top.map((edge) => edge.color), ['FF0000', '0000FF', 'FF0000']);
    expect(top.first.x1, closeTo(wide.x, .001));
    expect(top.last.x2, closeTo(wide.x + wide.width, .001));
    expect(top[1].x2 - top[1].x1, closeTo(90, .001));
  });

  test(
    'ODT materializes a conditional top edge over omitted columns',
    () async {
      final table = insetOverlapTable(wideFirst: false)
        ..properties.fixedLayout = true;
      final exported = OdtDocumentWriter.writeBytes(gridDocument(table));
      final imported = await OdtDocumentReader.readBytes(exported);
      final boxes = _cells(imported);
      final wide = boxes.last;
      final top =
          boxes
              .expand((box) => box.tableBorderSegments())
              .where((edge) => edge.y1 == wide.y && edge.y2 == wide.y)
              .toList()
            ..sort((a, b) => a.x1.compareTo(b.x1));
      expect(top.map((edge) => edge.color), ['FF0000', '0000FF', 'FF0000']);
      expect(top.map((edge) => edge.x2 - edge.x1), [80, 90, 110]);
      expect(top.first.x1, wide.x);
      expect(top.last.x2, wide.x + wide.width);
    },
  );

  for (final rtl in [false, true]) {
    test(
      'ODT preserves split strokes and mixed row spacing, RTL=$rtl',
      () async {
        const violet = WmlCellBorder(
          style: 'single',
          color: 'FF00FF',
          width: 2,
        );
        const green = WmlCellBorder(style: 'single', color: '006600', width: 3);
        final table = insetOverlapTable(wideFirst: true)
          ..properties.fixedLayout = true
          ..properties.rightToLeft = rtl
          ..properties.styleCellSpacingTwips = 100;
        table.rows.first.cells.single.blocks = [
          WmlParagraph(inlines: [WmlRun(text: 'Wide')]),
        ];
        table.rows[1]
          ..cellSpacingTwips = 0
          ..cells.single.blocks = [
            WmlParagraph(inlines: [WmlRun(text: 'Inset')]),
          ];
        table.rows.addAll([
          WmlTableRow(
            cellSpacingTwips: 0,
            height: 34,
            heightIsExact: true,
            cells: [
              WmlTableCell(
                borderLeft: rtl ? true : null,
                borderRight: rtl ? null : true,
                borders: {rtl ? WmlCellEdge.left : WmlCellEdge.right: violet},
                blocks: [
                  WmlParagraph(inlines: [WmlRun(text: 'First')]),
                ],
              ),
              WmlTableCell(
                gridSpan: 2,
                borderLeft: rtl ? null : true,
                borderRight: rtl ? true : null,
                borders: {rtl ? WmlCellEdge.right : WmlCellEdge.left: green},
                blocks: [
                  WmlParagraph(inlines: [WmlRun(text: 'Second')]),
                ],
              ),
            ],
          ),
          WmlTableRow(
            tableSpacingExceptionTwips: 40,
            height: 34,
            heightIsExact: true,
            cells: [WmlTableCell(gridSpan: 3)],
          ),
        ]);
        final source = gridDocument(table);
        final odt = OdtDocumentWriter.writeBytes(source);
        final opened = await OdtDocumentReader.readBytes(odt);
        for (final doc in [source, opened]) {
          final grid = _table(doc);
          expect(grid.properties.separateCellBorders, isFalse);
          expect(
            grid.rows.map((row) => WordTable.cellSpacingTwips(grid, row: row)),
            [100, 0, 0, 40],
          );
          final boxes = _cells(doc);
          final wide = boxes.first;
          final rowBelow = boxes.firstWhere((box) => box.tableRow == 1);
          final bottom = wide.y + wide.height;
          expect(rowBelow.y - bottom, closeTo(5, .001));
          final strokes = wide
              .tableBorderSegments()
              .where((edge) => edge.y1 == bottom)
              .toList();
          expect(strokes.map((line) => line.color), [
            'FF0000',
            '0000FF',
            'FF0000',
          ]);
          expect(
            strokes.map((line) => line.x2 - line.x1),
            rtl ? [100, 90, 70] : [70, 90, 100],
          );
          final gridStrokes = boxes
              .where((box) => box.tableRow == 2)
              .expand((box) => box.tableBorderSegments());
          expect(
            gridStrokes
                .where((line) => line.x1 == line.x2)
                .map((line) => line.color),
            ['006600'],
          );
        }
        final docx = WordDeserializer().readBytes(
          WordSerializer().writeBytes(opened),
        );
        expect(_table(docx).properties.cellSpacingTwips, 100);
        expect(_table(docx).rows.map((row) => row.cellSpacingTwips), [
          null,
          0,
          0,
          40,
        ]);
        if (Platform.environment['CRISP_WRITER_SHARED_BORDER_DIR']
            case final dir? when !rtl) {
          File('$dir/spaced-conditional.odt').writeAsBytesSync(odt);
          File(
            '$dir/crisp-spaced-conditional.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(opened));
        }
      },
    );
  }

  test('ODT spacing extensions reject values outside native twips', () async {
    final table = insetOverlapTable(wideFirst: true)
      ..properties.cellSpacingTwips = 100;
    table.rows[1].cellSpacingTwips = 0;
    final bytes = OdtDocumentWriter.writeBytes(gridDocument(table));
    for (final (valid, invalid) in [
      ('100', '-1'),
      ('100', '32768'),
      ('0', '1.5'),
    ]) {
      final package = OpcPackage.openBytes(bytes);
      final part = package.getPart('/content.xml')!;
      final xml = part.readText();
      final updated = xml.replaceFirst(
        'crisp:cell-spacing-twips="$valid"',
        'crisp:cell-spacing-twips="$invalid"',
      );
      expect(updated, isNot(xml));
      part.writeText(updated);
      await expectLater(
        OdtDocumentReader.readBytes(package.save()),
        throwsUnsupportedError,
      );
    }
  });

  test('a partitioned nil blocks only the facing section of a border', () {
    final table = insetOverlapTable(wideFirst: true);
    table.properties.styleRegionBorders['wholeTable']!['insideH'] = (
      style: 'nil',
      color: null,
      width: null,
    );
    final inset = table.rows.last.cells.single;
    inset
      ..borderTop = true
      ..borders = {
        WmlCellEdge.top: const WmlCellBorder(
          style: 'single',
          color: '0000FF',
          width: 3,
        ),
      };
    final boxes = _cells(gridDocument(table));
    final y = boxes.last.y;
    final seam = boxes
        .expand((box) => box.tableBorderSegments())
        .where((edge) => edge.y1 == y && edge.y2 == y)
        .toList();
    expect(seam.map((edge) => edge.color), ['FF0000', 'FF0000']);
    expect(seam.map((edge) => edge.x2 - edge.x1), unorderedEquals([80, 110]));
    expect(seam[1].x1 - seam[0].x2, closeTo(90, .001));
  });

  test('a repeated spanning table header retains the partitioned edge', () {
    final table = insetOverlapTable(wideFirst: true);
    table.rows.first.repeatHeader = true;
    final body = table.rows.last;
    table.rows.addAll([
      for (var i = 0; i < 10; i++)
        WmlTableRow(
          gridBefore: body.gridBefore,
          gridAfter: body.gridAfter,
          height: body.height,
          heightIsExact: true,
          cells: [WmlTableCell()],
        ),
    ]);
    final headers = _cells(
      gridDocument(table),
    ).where((box) => box.tableRow == 0).toList();
    expect(headers.where((box) => box.isRepeatedTableHeader), isNotEmpty);
    for (final header in headers) {
      final bottom = header.y + header.height;
      final red = header.tableBorderSegments().where(
        (edge) =>
            edge.y1 == bottom && edge.y2 == bottom && edge.color == 'FF0000',
      );
      expect(red.map((edge) => edge.x2 - edge.x1), unorderedEquals([80, 110]));
    }
  });

  test('terminal merge partitions use the displayed cell insets', () {
    final table = insetOverlapTable(wideFirst: true, merged: true);
    table.rows[1].cellSpacingTwips = 100;
    final wide = _cells(gridDocument(table)).first;
    final bottom = wide.y + wide.height;
    final strokes =
        wide
            .tableBorderSegments()
            .where((edge) => edge.y1 == bottom && edge.y2 == bottom)
            .toList()
          ..sort((a, b) => a.x1.compareTo(b.x1));
    expect(strokes.map((edge) => edge.color), ['FF0000', '0000FF', 'FF0000']);
    expect(strokes[1].x1 - wide.x, closeTo(80, .001));
    expect(strokes[1].x2 - strokes[1].x1, closeTo(90, .001));
  });

  test('tall body rows retain the source table style across page slices', () {
    final package = _conditionalGrid(rtl: false, merged: false).package!;
    String region(String name, String color) =>
        '<w:tblStylePr w:type="$name"><w:tcPr><w:tcBorders>'
        '<w:top w:val="single" w:sz="24" w:color="$color"/>'
        '</w:tcBorders></w:tcPr></w:tblStylePr>';
    package
        .getPart('/word/styles.xml')!
        .writeText(
          '<w:styles xmlns:w="$_w"><w:style w:type="table" w:styleId="Child">'
          '<w:name w:val="Conditional grid"/>'
          '${region('firstRow', 'FF00FF')}${region('band1Horz', '009999')}'
          '</w:style></w:styles>',
        );
    final doc = WordDeserializer().read(package);
    _table(doc).rows[1].cells.single.blocks.addAll([
      for (var i = 1; i <= 105; i++)
        WmlParagraph(inlines: [WmlRun(text: 'Line $i')]),
    ]);
    final boxes = _cells(doc);
    final fragments = boxes.where((box) => box.tableRow == 1).toList();
    expect(fragments.length, greaterThan(1));
    expect(fragments.first.tableBorderSegments().map((edge) => edge.color), [
      '009999',
    ]);
    expect(
      fragments.skip(1).expand((box) => box.tableBorderSegments()),
      isEmpty,
    );
    expect(
      boxes
          .where((box) => box.tableRow == 0)
          .expand((box) => box.tableBorderSegments())
          .map((edge) => edge.color),
      ['FF00FF', 'FF00FF'],
    );
  });

  test('conditional edges inherit per side and survive DOCX and ODT', () async {
    final seed = _styledDocument(look: '<w:tblLook w:val="0420"/>');
    final package = seed.package!;
    final styles = package.getPart('/word/styles.xml')!;
    styles.writeText(
      styles
          .readText()
          .replaceFirst(
            'w:fill="112233"/></w:tcPr>',
            'w:fill="112233"/><w:tcBorders>'
                '<w:bottom w:val="single" w:sz="24" w:color="FF0000"/>'
                '<w:insideV w:val="single" w:sz="16" w:color="006600"/>'
                '</w:tcBorders></w:tcPr>',
          )
          .replaceFirst(
            '<w:basedOn w:val="Parent"/>',
            '<w:basedOn w:val="Parent"/>'
                '<w:tblStylePr w:type="firstRow"><w:tcPr><w:tcBorders>'
                '<w:bottom w:val="single" w:sz="24" w:color="FF00FF" w:themeColor="accent3"/>'
                '</w:tcBorders></w:tcPr></w:tblStylePr>',
          ),
    );
    final body = package.getPart('/word/document.xml')!;
    body.writeText(
      body.readText().replaceFirst(
        '<w:tc>',
        '<w:tc><w:tcPr><w:tcBorders>'
            '<w:bottom w:val="single" w:sz="32" w:color="FF0000"/>'
            '</w:tcBorders></w:tcPr>',
      ),
    );
    final theme = XmlDocument.parse(
      utf8.decode(
        ZipReader.fromBytes(
          File(
            'test/fixtures/zotero/converter/docx-cycle-1/cell.docx',
          ).readAsBytesSync(),
        ).read('word/theme/theme1.xml'),
      ),
    );
    theme.root!
        .firstChild('themeElements')!
        .firstChild('clrScheme')!
        .firstChild('accent3')!
        .childElements
        .single
        .setAttribute('val', '0000FF');
    package
        .createPart(
          '/word/theme/theme1.xml',
          'application/vnd.openxmlformats-officedocument.theme+xml',
        )
        .writeText(theme.toXmlString());
    package
        .relationshipsFor('/word/document.xml')
        .add(type: RelationshipTypes.theme, target: 'theme/theme1.xml');

    final reader = WordDeserializer();
    final doc = reader.read(package);
    final table = _table(doc);
    expect(table.rows.first.cells[1].borders, isEmpty);
    final docx = WordSerializer().writeBytes(doc);
    final odt = OdtDocumentWriter.writeBytes(doc);
    for (final reopened in [
      doc,
      reader.readBytes(docx),
      await OdtDocumentReader.readBytes(odt),
    ]) {
      final strokes = _cells(
        reopened,
      ).expand((box) => box.tableBorderSegments()).toList();
      expect(strokes.where((line) => line.color == 'FF0000'), hasLength(1));
      expect(strokes.where((line) => line.color == '0000FF'), hasLength(4));
      expect(strokes.where((line) => line.color == '006600'), hasLength(4));
      expect(strokes.where((line) => line.color == 'FF00FF'), isEmpty);
    }

    final look = table.properties.styleLook;
    table.properties.styleLook = const WmlTableStyleLook(firstRow: false);
    expect(
      _cells(
        doc,
      ).expand((box) => box.tableBorderSegments()).map((line) => line.color),
      ['FF0000'],
    );
    table.properties.styleLook = look;
    reader.setTableStylePreset(table, WordTableStylePreset.ocean);
    expect(
      _cells(
        doc,
      ).expand((box) => box.tableBorderSegments()).map((line) => line.color),
      ['FF0000'],
    );
    reader.setDocumentTableStyle(
      table,
      reader
          .documentTableStyles(doc)
          .singleWhere((style) => style.id == 'Child'),
      document: doc,
    );
    expect(
      _cells(doc)
          .expand((box) => box.tableBorderSegments())
          .where((line) => line.color == '0000FF'),
      hasLength(4),
    );
    final inherited = table.rows.first.cells[1];
    inherited
      ..borderBottom = false
      ..borders = {WmlCellEdge.bottom: const WmlCellBorder(style: 'none')};
    Iterable<String> colors() => _cells(
      doc,
    ).expand((box) => box.tableBorderSegments()).map((line) => line.color);
    expect(colors().where((color) => color == '0000FF'), hasLength(4));
    inherited.borders = {WmlCellEdge.bottom: const WmlCellBorder(style: 'nil')};
    expect(colors().where((color) => color == '0000FF'), hasLength(3));

    if (Platform.environment['CRISP_WRITER_CONDITIONAL_BORDER_DIR']
        case final dir?) {
      File('$dir/region-ink.docx').writeAsBytesSync(docx);
      File('$dir/region-ink-odt.odt').writeAsBytesSync(odt);
      File(
        '$dir/crisp-region-ink.pdf',
      ).writeAsBytesSync(OfficePdfExport.word(reader.readBytes(docx)));
    }
  });

  test(
    'table themes resolve mapped shading and keep native declarations',
    () async {
      final seed = _styledDocument(look: '<w:tblLook w:val="0420"/>');
      final package = seed.package!;
      final styles = package.getPart('/word/styles.xml')!;
      styles.writeText(
        styles
            .readText()
            .replaceFirst(
              'w:fill="112233"',
              'w:fill="AA0000" w:themeFill="accent1" w:themeFillShade="BF"',
            )
            .replaceFirst(
              'w:fill="506070"',
              'w:fill="BB0000" w:themeFill="accent3" w:themeFillTint="80"',
            ),
      );
      final body = package.getPart('/word/document.xml')!;
      body.writeText(
        body
            .readText()
            .replaceFirst(
              '</w:tblPr>',
              '<w:shd w:val="clear" w:fill="CC0000" w:themeFill="accent4"/></w:tblPr>',
            )
            .replaceFirst(
              'w:fill="010203"',
              'w:fill="DD0000" w:themeFill="text1"',
            ),
      );
      final themeTemplate = File(
        'test/fixtures/zotero/converter/docx-cycle-1/cell.docx',
      );
      final theme = XmlDocument.parse(
        utf8.decode(
          ZipReader.fromBytes(
            themeTemplate.readAsBytesSync(),
          ).read('word/theme/theme1.xml'),
        ),
      );
      final palette = theme.root!
          .firstChild('themeElements')!
          .firstChild('clrScheme')!;
      for (final (name, value) in [
        ('accent2', 'FFFFFF'),
        ('accent3', '000000'),
        ('accent4', '4E5E6E'),
        ('accent6', '0000FF'),
        ('dk2', '123456'),
      ]) {
        palette
            .firstChild(name)!
            .childElements
            .single
            .setAttribute('val', value);
      }
      package
          .createPart(
            '/word/theme/theme1.xml',
            'application/vnd.openxmlformats-officedocument.theme+xml',
          )
          .writeText(theme.toXmlString());
      package
          .relationshipsFor('/word/document.xml')
          .add(type: RelationshipTypes.theme, target: 'theme/theme1.xml');
      package
          .createPart('/word/settings.xml', OfficeContentTypes.wordSettings)
          .writeText(
            '<w:settings xmlns:w="$_w"><w:clrSchemeMapping w:accent1="accent2" '
            'w:accent5="accent6" w:t1="dark2"/></w:settings>',
          );
      package
          .relationshipsFor('/word/document.xml')
          .add(type: RelationshipTypes.settings, target: 'settings.xml');
      final reader = WordDeserializer();
      final doc = reader.read(package);
      final table = _table(doc);
      expect(table.rows.first.cells.first.fillColor, 'BFBFBF');
      expect(table.rows[1].cells.first.fillColor, '7F7F7F');
      expect(table.rows.last.cells.last.directFillColor, '123456');
      expect(table.properties.fillColor, '4E5E6E');
      final choice = reader
          .documentTableStyles(doc)
          .singleWhere((style) => style.id == 'Child');
      expect(choice.fills['firstRow'], 'BFBFBF');
      expect(choice.rowBandSize, 2);
      final docx = WordSerializer().writeBytes(doc);
      final reopened = reader.readBytes(docx);
      final saved = _table(reopened);
      expect(saved.rows.first.cells.first.fillColor, 'BFBFBF');
      expect(saved.rows.last.cells.last.directFillColor, '123456');
      expect(
        saved.properties.sourcePropertiesXml,
        contains('themeFill="accent4"'),
      );
      expect(
        saved.rows.last.cells.last.nativeShadingXml,
        contains('themeFill="text1"'),
      );
      expect(
        reopened.package!.getPart('/word/styles.xml')!.readText(),
        contains('themeFillTint="80"'),
      );
      final odt = OdtDocumentWriter.writeBytes(reopened);
      final resolved = _table(await OdtDocumentReader.readBytes(odt));
      expect(resolved.rows.first.cells.first.fillColor, 'BFBFBF');
      expect(resolved.rows.last.cells.last.fillColor, '123456');
      final themedPackage = OpcPackage.openBytes(docx);
      final themedBody = themedPackage.getPart('/word/document.xml')!;
      themedBody.writeText(
        themedBody.readText().replaceFirstMapped(
          RegExp(r'<w:shd [^>]+w:themeFill="text1"[^>]*/>'),
          (shading) =>
              '<w:tcBorders>'
              '<w:top w:val="single" w:sz="24" w:color="FF0000" w:themeColor="accent5"/>'
              '<w:right w:val="single" w:sz="16" w:color="FF0000" '
              'w:themeColor="accent1" w:themeShade="BF"/></w:tcBorders>'
              '${shading[0]}',
        ),
      );
      final themed = reader.read(themedPackage);
      final borders = _table(themed).rows.last.cells.last.borders;
      expect(borders[WmlCellEdge.top]?.color, '0000FF');
      expect(borders[WmlCellEdge.right]?.color, 'BFBFBF');
      expect(borders[WmlCellEdge.top]?.nativeAttributes?['w:color'], 'FF0000');
      final themedBytes = WordSerializer().writeBytes(themed);
      final reopenedThemed = reader.readBytes(themedBytes);
      final savedBorders = _table(reopenedThemed).rows.last.cells.last.borders;
      expect(savedBorders[WmlCellEdge.top]?.color, '0000FF');
      expect(
        savedBorders[WmlCellEdge.right]?.nativeAttributes?['w:themeShade'],
        'BF',
      );
      final themedOdt = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(reopenedThemed),
      );
      final odtBorders = _table(themedOdt).rows.last.cells.last.borders;
      expect(odtBorders[WmlCellEdge.top]?.color, '0000FF');
      expect(odtBorders[WmlCellEdge.right]?.color, 'BFBFBF');
      if (Platform.environment['CRISP_WRITER_SHARED_BORDER_DIR']
          case final dir?) {
        File('$dir/themed-border.docx').writeAsBytesSync(themedBytes);
        File(
          '$dir/crisp-themed-border.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(reopenedThemed));
      }
      if (Platform.environment['CRISP_WRITER_GALLERY_DIR']
          case final directory?) {
        File('$directory/theme.docx').writeAsBytesSync(docx);
        File('$directory/theme.odt').writeAsBytesSync(odt);
      }
    },
  );

  test('theme accent presets keep remapped colors and native roles', () async {
    final doc = _styledDocument(look: '<w:tblLook w:val="0420"/>');
    final package = doc.package!;
    final theme = XmlDocument.parse(
      utf8.decode(
        ZipReader.fromBytes(
          File(
            'test/fixtures/zotero/converter/docx-cycle-1/cell.docx',
          ).readAsBytesSync(),
        ).read('word/theme/theme1.xml'),
      ),
    );
    final palette = theme.root!
        .firstChild('themeElements')!
        .firstChild('clrScheme')!;
    for (final (name, value) in [
      ('accent1', 'FF0000'),
      ('accent2', '0000FF'),
    ]) {
      palette.firstChild(name)!.childElements.single.setAttribute('val', value);
    }
    package
        .createPart(
          '/word/theme/theme1.xml',
          'application/vnd.openxmlformats-officedocument.theme+xml',
        )
        .writeText(theme.toXmlString());
    final rels = package.relationshipsFor('/word/document.xml');
    rels.add(type: RelationshipTypes.theme, target: 'theme/theme1.xml');
    package
        .createPart('/word/settings.xml', OfficeContentTypes.wordSettings)
        .writeText(
          '<w:settings xmlns:w="$_w"><w:clrSchemeMapping w:accent1="accent2"/></w:settings>',
        );
    rels.add(type: RelationshipTypes.settings, target: 'settings.xml');

    final reader = WordDeserializer();
    const preset = WordTableStylePreset.accent1;
    final themePresets = reader
        .availableTableStylePresets(doc)
        .where((style) => style.themeAccent != null);
    expect(themePresets.map((style) => style.themeAccent), [1, 2, 3, 4, 5, 6]);
    final table = _table(doc);
    final colors = reader.tableStylePresetFills(doc)[preset]!;
    expect(colors['firstRow'], '9999FF');
    expect(colors['band1Vert'], 'D2D2FF');
    reader.editTableStructure(
      doc,
      [table],
      [table],
      () => reader.setTableStylePreset(table, preset, document: doc),
      preset: preset,
    );
    expect(table.rows.first.cells.first.fillColor, '9999FF');
    expect(table.rows[1].cells.first.fillColor, 'D2D2FF');
    expect(table.rows.last.cells.last.fillColor, '010203');
    final docx = WordSerializer().writeBytes(doc);
    final saved = reader.readBytes(docx);
    final styles = saved.package!.getPart('/word/styles.xml')!.readText();
    expect(
      styles,
      contains('w:fill="9999FF" w:themeFill="accent1" w:themeFillTint="66"'),
    );
    expect(
      styles,
      contains('w:fill="D2D2FF" w:themeFill="accent1" w:themeFillTint="2D"'),
    );
    expect(reader.availableTableStylePresets(saved), contains(preset));
    expect(
      reader.documentTableStyles(saved).map((style) => style.id),
      isNot(contains(preset.id)),
    );
    expect(_table(saved).rows.first.cells.first.fillColor, '9999FF');
    final odt = OdtDocumentWriter.writeBytes(saved);
    final imported = _table(await OdtDocumentReader.readBytes(odt));
    expect(imported.rows.first.cells.first.fillColor, '9999FF');
    expect(imported.rows[1].cells.first.fillColor, 'D2D2FF');
    expect(imported.rows.last.cells.last.fillColor, '010203');
    if (Platform.environment['CRISP_WRITER_THEME_PRESET_DIR'] case final dir?) {
      File('$dir/accent-preset.docx').writeAsBytesSync(docx);
      File('$dir/accent-preset.odt').writeAsBytesSync(odt);
    }
    final settings = saved.package!.getPart('/word/settings.xml')!;
    settings.writeText(
      settings.readText().replaceFirst(
        'w:accent1="accent2"',
        'w:accent1="accent1"',
      ),
    );
    final remapped = reader.read(saved.package!);
    expect(_table(remapped).rows.first.cells.first.fillColor, 'FF9999');
    final remappedDocx = reader.readBytes(
      WordSerializer().writeBytes(remapped),
    );
    final updatedStyles = remappedDocx.package!
        .getPart('/word/styles.xml')!
        .readText();
    expect(updatedStyles, contains('w:fill="FF9999" w:themeFill="accent1"'));
    expect('w:styleId="${preset.id}"'.allMatches(updatedStyles), hasLength(1));
    final native = remappedDocx.package!.getPart('/word/styles.xml')!;
    native.writeText(
      updatedStyles.replaceAll(
        'w:themeFill="accent1"',
        'w:themeFill="accent3"',
      ),
    );
    expect(
      reader.availableTableStylePresets(remappedDocx),
      isNot(contains(preset)),
    );
  });

  test(
    'gallery replaces inherited shading and text with reusable native style',
    () async {
      final doc = _styledDocument(look: '<w:tblLook w:val="0420"/>');
      final table = _table(doc);
      final first = table.rows.first.cells.first;
      final run =
          (first.blocks.single as WmlParagraph).inlines.single as WmlRun;
      const preset = WordTableStylePreset.ocean;
      final reader = WordDeserializer();
      expect(run.properties.bold, isTrue);
      expect(table.properties.styleRowBandSize, 2);
      final geometry = (table.properties.cellMargin, table.properties.borders);
      reader.editTableStructure(
        doc,
        [table],
        [table],
        () => reader.setTableStylePreset(table, preset),
        preset: preset,
      );
      expect(run.properties.bold, isFalse);
      expect(first.fillColor, preset.heading);
      expect(table.properties.styleRowBandSize, isNull);
      expect(table.rows[1].cells.first.fillColor, preset.band);
      expect(table.rows[2].cells.first.fillColor, isNull);
      final docx = WordSerializer().writeBytes(doc);
      final reopened = reader.readBytes(docx);
      final saved = _table(reopened);
      expect((saved.properties.cellMargin, saved.properties.borders), geometry);
      expect(saved.properties.styleId, preset.id);
      expect(saved.rows.first.cells.first.fillColor, preset.heading);
      expect(saved.rows.last.cells.last.directFillColor, '010203');
      final odt = OdtDocumentWriter.writeBytes(reopened);
      final odtTable = _table(await OdtDocumentReader.readBytes(odt));
      expect(odtTable.rows.first.cells.first.fillColor, preset.heading);
      expect(odtTable.rows[1].cells.first.fillColor, preset.band);
      expect(odtTable.rows.last.cells.last.fillColor, '010203');
      if (Platform.environment['CRISP_WRITER_GALLERY_DIR']
          case final directory?) {
        File('$directory/gallery.docx').writeAsBytesSync(docx);
        File('$directory/gallery.odt').writeAsBytesSync(odt);
      }
    },
  );

  test('gallery avoids collisions with imported style IDs', () {
    final doc = _styledDocument();
    final part = doc.package!.getPart('/word/styles.xml')!;
    part.writeText(
      part.readText().replaceFirst(
        '</w:styles>',
        '<w:style w:type="table" w:styleId="CrispOfficeOcean">'
            '<w:name w:val="Document-owned style"/></w:style></w:styles>',
      ),
    );
    final presets = WordDeserializer().availableTableStylePresets(doc);
    expect(presets, isNot(contains(WordTableStylePreset.ocean)));
    expect(presets, contains(WordTableStylePreset.slate));
  });

  for (final rtl in [false, true]) {
    test(
      'native bands, edge regions, corners and sparse DOCX save, RTL=$rtl',
      () {
        final document = _styledDocument(rtl: rtl);
        final table = _table(document);
        final top = table.rows.first.cells;
        final last = table.rows.last.cells;
        expect(top.first.fillColor, rtl ? 'AA2200' : 'AA1100');
        expect(top.last.fillColor, rtl ? 'AA1100' : 'AA2200');
        expect(top[2].fillColor, '112233');
        expect(table.rows[1].cells.map((cell) => cell.fillColor), [
          '334455',
          '708090',
          '708090',
          '908070',
          '445566',
        ]);
        bool boldAt(int row, int col) =>
            (table.rows[row].cells[col].blocks.single as WmlParagraph).inlines
                .whereType<WmlRun>()
                .single
                .properties
                .bold;
        expect(
          [for (var row = 0; row < 6; row++) boldAt(row, 2)],
          [true, true, true, false, false, false],
        );
        expect(last[2].fillColor, '778899');
        expect(last[4].fillColor, '010203');
        final docx = WordSerializer().writeBytes(document);
        final saved = WordDeserializer().readBytes(docx);
        final savedTable = _table(saved);
        expect(savedTable.rows.first.cells.first.directFillColor, isNull);
        expect(
          savedTable.rows.first.cells.first.fillColor,
          top.first.fillColor,
        );
        expect(savedTable.rows.last.cells.last.directFillColor, '010203');
        final moving = table.rows.removeLast();
        table.rows.insert(1, moving);
        final current = _cells(document);
        expect(
          current
              .singleWhere((box) => box.tableRow == 1 && box.tableCol == 2)
              .fillColor,
          '708090',
        );
        expect(
          current
              .singleWhere((box) => box.tableRow == 5 && box.tableCol == 2)
              .fillColor,
          '778899',
        );
        if (Platform.environment['CRISP_WRITER_TABLE_FIXTURES']
            case final directory? when !rtl) {
          File('$directory/conditional.docx').writeAsBytesSync(docx);
          File(
            '$directory/conditional.odt',
          ).writeAsBytesSync(OdtDocumentWriter.writeBytes(saved));
        }
      },
    );
  }

  test(
    'changing native table regions refreshes inherited ink and exports sparsely',
    () {
      final document = _styledDocument();
      final table = _table(document);
      final previous = table.properties.styleLook;
      const disabled = WmlTableStyleLook(firstRow: false, bandedRows: false);
      final paragraph = table.rows.first.cells[2].blocks.single as WmlParagraph;
      final run = paragraph.inlines.whereType<WmlRun>().single;
      final unchanged = table.rows[3].cells[2].blocks.single as WmlParagraph;
      expect(run.properties.bold, isTrue);
      expect(paragraph.properties.spacingAfter, 8);
      run.properties.italic = true;
      final inserted = WmlRun(
        text: ' edited',
        properties: WmlRunProps(color: '345678'),
      );
      paragraph.inlines.add(inserted);
      paragraph.properties.spacingBefore = 5;

      table.properties.styleLook = disabled;
      WordDeserializer().refreshTableLook(
        document,
        table,
        previous,
        previousRightToLeft: false,
      );
      expect(paragraph.inlines.first, same(run));
      expect(run.properties.bold, isFalse);
      expect(run.properties.italic, isTrue);
      expect(inserted.properties.color, '345678');
      expect(paragraph.properties.spacingBefore, 5);
      expect(paragraph.properties.spacingAfter, 0);
      expect(
        unchanged.inlines.whereType<WmlRun>().single.properties.bold,
        isFalse,
      );
      expect(table.rows.first.cells[2].fillColor, 'EFEFEF');
      expect(table.rows.last.cells.last.directFillColor, '010203');

      XmlElement lookIn(Uint8List bytes) =>
          XmlDocument.parse(
                OpcPackage.openBytes(
                  bytes,
                ).getPart('/word/document.xml')!.readText(),
              ).root!
              .firstChild('body')!
              .firstChild('tbl')!
              .firstChild('tblPr')!
              .firstChild('tblLook', namespaceUri: _w)!;

      final docx = WordSerializer().writeBytes(document);
      final look = lookIn(docx);
      expect(look.getAttribute('val', namespaceUri: _w), '8600');
      expect(
        look.getAttribute('val', namespaceUri: 'urn:table-extension'),
        'retain',
      );
      for (final name in ['firstRow', 'lastRow', 'firstColumn', 'lastColumn']) {
        expect(look.getAttribute(name, namespaceUri: _w), '0');
      }
      for (final name in ['noHBand', 'noVBand']) {
        expect(look.getAttribute(name, namespaceUri: _w), '1');
      }
      final reopened = _table(WordDeserializer().readBytes(docx));
      final reopenedParagraph =
          reopened.rows.first.cells[2].blocks.single as WmlParagraph;
      final reopenedRun = reopenedParagraph.inlines.whereType<WmlRun>().first;
      expect(reopened.properties.styleLook.nativeMask, disabled.nativeMask);
      expect(reopenedRun.properties.bold, isFalse);
      expect(reopenedRun.properties.italic, isTrue);
      expect(reopenedParagraph.properties.spacingBefore, 5);
      expect(reopenedParagraph.properties.spacingAfter, 0);

      if (Platform.environment['CRISP_WRITER_TABLE_FIXTURES']
          case final path?) {
        File('$path/conditional-disabled.docx').writeAsBytesSync(docx);
        File(
          '$path/conditional-disabled.odt',
        ).writeAsBytesSync(OdtDocumentWriter.writeBytes(document));
      }

      table.properties.styleLook = previous;
      WordDeserializer().refreshTableLook(
        document,
        table,
        disabled,
        previousRightToLeft: false,
      );
      expect(run.properties.bold, isTrue);
      expect(run.properties.italic, isTrue);
      expect(paragraph.properties.spacingAfter, 8);
      expect(
        lookIn(
          WordSerializer().writeBytes(document),
        ).getAttribute('val', namespaceUri: _w),
        '81E0',
      );
    },
  );

  for (final source in ['', '<tblLook xmlns="$_w"/>']) {
    test('native table flags can be written over source "$source"', () {
      final document = _styledDocument(look: source);
      final table = _table(document);
      const look = WmlTableStyleLook(
        firstRow: false,
        lastColumn: true,
        bandedColumns: true,
      );
      table.properties.styleLook = look;
      final reopened = WordDeserializer().readBytes(
        WordSerializer().writeBytes(document),
      );
      expect(_table(reopened).properties.styleLook.nativeMask, look.nativeMask);
    });
  }

  test(
    'fresh table blanks inherit text while nested tables retain their style',
    () {
      final document = _styledDocument();
      final table = _table(document);
      final cell = table.rows.first.cells[2];
      final inserted = WordTable.emptyCell();
      final outerParagraph = cell.blocks.single as WmlParagraph;
      final original = outerParagraph.inlines.single as WmlRun;
      final nested = _table(_styledDocument());
      final nestedParagraph =
          nested.rows.first.cells[2].blocks.single as WmlParagraph;
      final nestedRun = nestedParagraph.inlines.single as WmlRun;
      final nestedProperties = nestedRun.properties;
      cell.blocks.add(nested);
      final unaffected =
          table.rows.first.cells[1].blocks.single as WmlParagraph;
      final unaffectedProps = unaffected.properties;
      WordDeserializer().editTableStructure(document, [table], [table], () {
        WordTable.insertRow(table, 0);
        table.rows.first.cells[2] = inserted;
      });
      final blank = inserted.blocks.single as WmlParagraph;
      expect(blank.properties.spacingAfter, 8);
      expect((blank.inlines.single as WmlRun).properties.bold, isTrue);
      expect(blank.properties.sourcePropertiesXml, isEmpty);
      expect(original.properties.bold, isTrue); // First horizontal band.
      expect(original.properties.sourcePropertiesXml, isEmpty);
      expect(outerParagraph.properties.spacingAfter, 0);
      expect(unaffected.properties, isNot(same(unaffectedProps)));
      expect(nestedRun.properties, same(nestedProperties));
    },
  );

  test('table automation recascades style and keeps inherited fill sparse', () {
    final document = _styledDocument();
    final table = _table(document);
    final header = table.rows.first.cells.first;
    expect(header.fillColor, 'AA1100');
    applyWordStructureStep(document, {
      'op': 'tableCellFormat',
      'table': 0,
      'row': 0,
      'column': 0,
      'width': 50,
    });
    expect(header.directFillColor, isNull);
    applyWordStructureStep(document, {
      'op': 'tableFormat',
      'table': 0,
      'rtl': true,
    });
    expect(header.fillColor, 'AA2200');
    applyWordStructureStep(document, {
      'op': 'tableRowInsert',
      'table': 0,
      'row': 0,
    });
    expect(header.fillColor, '334455');
    expect(table.rows.first.cells.first.fillColor, 'AA2200');
    final reopened = _table(
      WordDeserializer().readBytes(WordSerializer().writeBytes(document)),
    );
    expect(reopened.rows[1].cells.first.directFillColor, isNull);
    expect(reopened.rows[1].cells.first.fillColor, '334455');
  });

  test('imported table saves edited native width, indent, and spacing', () {
    final document = _styledDocument();
    _table(document).properties
      ..preferredWidthPercent = 50
      ..leadingIndent = 18
      ..cellSpacingTwips = 44;
    final reopened = WordDeserializer().readBytes(
      WordSerializer().writeBytes(document),
    );
    final properties = _table(reopened).properties;
    expect(properties.preferredWidthPercent, 50);
    expect(properties.leadingIndent, 18);
    expect(properties.cellSpacingTwips, 44);
  });

  test(
    'AutoFit measures hard lines, spans, inline pictures, insets and gaps',
    () async {
      WmlParagraph text(String value, double size) => WmlParagraph(
        inlines: [
          WmlRun(
            text: value,
            properties: WmlRunProps(fontSizeHalfPoints: (size * 2).round()),
          ),
        ],
      );
      final header = WmlTableCell(
        gridSpan: 2,
        blocks: [
          WmlParagraph(
            inlines: [
              WmlRun(
                text: 'MMMMM\n',
                properties: WmlRunProps(fontSizeHalfPoints: 40),
              ),
              WmlBreak(WmlBreakType.textWrapping),
              WmlRun(
                text: 'MMMMMM',
                properties: WmlRunProps(fontSizeHalfPoints: 40),
              ),
            ],
          ),
        ],
      );
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAYAAACddGYaAAAAF0lEQVR4nGP4z8DwHwwZ/v8HIyABZgEAqm8O8tH19KMAAAAASUVORK5CYII=',
      );
      WmlVisual picture(double width) => WmlVisual(
        visual: OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: width,
          height: 16,
          imageBytes: png,
        ),
      );
      final table = WmlTable(
        grid: [110, 110, 110],
        properties: WmlTableProps(cellSpacingTwips: 40, borders: true),
        rows: [
          WmlTableRow(
            cells: [
              header,
              WmlTableCell(blocks: [picture(70)]),
            ],
          ),
          WmlTableRow(
            cellSpacingTwips: 0,
            cells: [
              WmlTableCell(
                padding: (left: 20, right: 4, top: null, bottom: null),
                blocks: [text('WW', 14)],
              ),
              WmlTableCell(blocks: [text('abcdefgh', 8)]),
              WmlTableCell(
                blocks: [
                  WmlParagraph(
                    inlines: [WmlRun(text: '￼', inlineVisual: picture(88))],
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final section = WmlSection(blocks: [table]);
      final document = WmlDocument(sections: [section]);
      final engine = WordLayoutEngine(
        font: null,
        measure: (_, point, _) => point,
      );
      engine.autoFitTableContents(table, section, contentWidth: 350);
      expect(table.grid, [57, 77, 96]);
      expect(header.width, 134);
      expect(table.properties.fixedLayout, isFalse);
      expect(table.rows.last.cells.map((cell) => cell.width), [57, 77, 96]);

      final docx = WordSerializer().writeBytes(document);
      final odt = OdtDocumentWriter.writeBytes(document);
      expect(_table(WordDeserializer().readBytes(docx)).grid, table.grid);
      expect(_table(await OdtDocumentReader.readBytes(odt)).grid, table.grid);
      if (Platform.environment['CRISP_WRITER_AUTOFIT_DIR'] case final dir?) {
        File('$dir/autofit-contents.docx').writeAsBytesSync(docx);
        File('$dir/autofit-contents.odt').writeAsBytesSync(odt);
        File(
          '$dir/crisp-autofit-contents.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(document));
        table.properties.contentAutoFit = true;
        File(
          '$dir/continuous-autofit.docx',
        ).writeAsBytesSync(WordSerializer().writeBytes(document));
        File(
          '$dir/continuous-autofit.odt',
        ).writeAsBytesSync(OdtDocumentWriter.writeBytes(document));
      }
    },
  );

  test(
    'AutoFit respects real tab positions and preserves padding under a width cap',
    () {
      final paragraph = WmlParagraph(
        properties: WmlParagraphProps(tabs: [WmlTabStop(position: 65)]),
        inlines: [
          WmlRun(text: 'A\tB', properties: WmlRunProps(fontSizeHalfPoints: 20)),
        ],
      );
      final table = WmlTable(
        grid: [100, 100],
        properties: WmlTableProps(borders: false),
        rows: [
          WmlTableRow(
            cells: [
              WmlTableCell(
                padding: (left: 50, right: 8, top: null, bottom: null),
                blocks: [paragraph],
              ),
              WmlTableCell(
                blocks: [
                  WmlParagraph(inlines: [WmlRun(text: 'W' * 24)]),
                ],
              ),
            ],
          ),
        ],
      );
      final section = WmlSection(blocks: [table]);
      final engine = WordLayoutEngine(
        font: null,
        measure: (_, point, _) => point,
      );
      engine.autoFitTableContents(table, section, contentWidth: 500);
      expect(table.grid.first, closeTo(133, .001));
      engine.autoFitTableContents(table, section, contentWidth: 145);
      expect(WordTable.gridWidth(table), closeTo(145, .001));
      expect(table.grid.first, greaterThan(58));
      expect(engine.layout(WmlDocument(sections: [section])).pages, isNotEmpty);
    },
  );

  test('continuous table fit is pure and agrees across incremental layout', () {
    final run = WmlRun(text: 'Short');
    final p = WmlParagraph(inlines: [run]);
    final table = WmlTable(
      grid: [110, 110],
      properties: WmlTableProps(
        fixedLayout: false,
        contentAutoFit: true,
        borders: false,
      ),
      rows: [
        WmlTableRow(
          cells: [
            WmlTableCell(blocks: [p]),
            WmlTableCell(),
          ],
        ),
      ],
    );
    final doc = WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            WmlParagraph(inlines: [WmlRun(text: 'Before table')]),
            table,
            WmlParagraph(inlines: [WmlRun(text: 'After table')]),
          ],
        ),
      ],
    );
    final engine = WordLayoutEngine(
      font: null,
      measure: (_, point, _) => point,
    );
    final initial = engine.layout(doc);
    final original = initial.contentFitGrids[table]!;
    expect(original, [63, 36]);
    run.text = 'Significantly longer';
    final changed = engine.layout(
      doc,
      updateFields: false,
      reuse: initial,
      dirtyParagraphs: {p},
    );
    final again = WordLayoutEngine(
      font: null,
      measure: (_, point, _) => point,
    ).layout(doc, updateFields: false);
    expect(changed.contentFitGrids[table], again.contentFitGrids[table]);
    expect(changed.contentFitGrids[table]!.first, greaterThan(original.first));
    expect(table.grid, [110, 110]);

    run.text = 'A';
    final smaller = engine.layout(
      doc,
      updateFields: false,
      reuse: changed,
      dirtyParagraphs: {p},
    );
    expect(smaller.contentFitGrids[table], [36, 36]);
  });

  test('an unmarked native AutoFit layout keeps its authored grid', () {
    final table = WmlTable(
      grid: [90],
      properties: WmlTableProps(fixedLayout: false),
      rows: [
        WmlTableRow(
          cells: [
            WmlTableCell(
              blocks: [
                WmlParagraph(inlines: [WmlRun(text: 'W' * 40)]),
              ],
            ),
          ],
        ),
      ],
    );
    final doc = WmlDocument(
      sections: [
        WmlSection(blocks: [table]),
      ],
    );
    final reopened = WordDeserializer().readBytes(
      WordSerializer().writeBytes(doc),
    );
    final layout = WordLayoutEngine(font: null).layout(reopened);
    expect(layout.contentFitGrids, isEmpty);
    expect(_cells(reopened).single.width, 90);
  });

  test('relative layout scales the grid and DOCX preserves table metadata', () {
    final document = _relativeDocument();
    final table = _table(document);
    var boxes = _cells(document);
    expect(boxes.map((box) => box.width), [80, 120]);
    expect(boxes.first.x, 140);
    expect(table.grid, [60, 90]);

    final bytes = WordSerializer().writeBytes(document);
    final reopened = WordDeserializer().readBytes(bytes);
    final properties = _table(reopened).properties;
    expect(properties.preferredWidthPercent, 50);
    expect(properties.title, 'Sales & service');
    expect(properties.description, 'Monthly units < target');
    expect(_cells(reopened).map((box) => box.width), [80, 120]);
    properties.preferredWidthPercent = null;
    properties.title = null;
    final cleared = WordDeserializer().readBytes(
      WordSerializer().writeBytes(reopened),
    );
    expect(_table(cleared).properties.title, isNull);
    expect(_table(cleared).properties.preferredWidthPercent, isNull);
    expect(_cells(cleared).map((box) => box.width), [60, 90]);

    table.properties.preferredWidthPercent = 1;
    boxes = _cells(document);
    expect(boxes.map((box) => box.width), [
      closeTo(1.6, 0.01),
      closeTo(2.4, 0.01),
    ]);
    if (Platform.environment['CRISP_WRITER_TABLE_FIXTURES']
        case final directory?) {
      File('$directory/relative.docx').writeAsBytesSync(bytes);
      File(
        '$directory/relative.odt',
      ).writeAsBytesSync(OdtDocumentWriter.writeBytes(_relativeDocument()));
    }
  });

  test(
    'relative widths stay stable when a tall row continues onto other pages',
    () {
      final document = _relativeDocument();
      final section = document.sections.single;
      section.pageSize = const WmlPageSize(width: 480, height: 140);
      final table = _table(document);
      final first = table.rows.single.cells.first.blocks.single as WmlParagraph;
      first.inlines = [WmlRun(text: List.filled(24, 'Tall row').join('\n'))];
      final boxes = _cells(document);
      final continued = boxes.where((box) => box.tableCol == 0);
      expect(continued.length, greaterThan(1));
      expect(
        continued.map((box) => box.width),
        everyElement(closeTo(80, 0.01)),
      );
      expect(
        boxes.where((box) => box.tableCol == 1).map((box) => box.width),
        everyElement(closeTo(120, 0.01)),
      );
    },
  );

  test(
    'relative widths and column ratios survive ODT export and reopen',
    () async {
      final document = _relativeDocument();
      final bytes = OdtDocumentWriter.writeBytes(document);
      final reopened = await OdtDocumentReader.readBytes(bytes);
      final table = _table(reopened);
      expect(table.properties.alignment, WmlJustification.center);
      expect(table.properties.preferredWidthPercent, 50);
      expect(table.grid, [60, 90]);
      expect(_cells(reopened).map((box) => box.width), [80, 120]);
    },
  );
  test(
    'ODT round trip distinguishes exact, minimum and kept-together rows',
    () async {
      final document = _relativeDocument();
      final table = _table(document);
      table.rows.first.height = 28;
      table.rows.first.heightIsExact = true;
      table.rows.addAll([
        WmlTableRow(
          height: 36,
          cantSplit: true,
          cells: [WordTable.emptyCell(), WordTable.emptyCell()],
        ),
        WmlTableRow(
          cantSplit: true,
          cells: [WordTable.emptyCell(), WordTable.emptyCell()],
        ),
      ]);
      final odt = OdtDocumentWriter.writeBytes(document);
      final odtRows = _table(await OdtDocumentReader.readBytes(odt)).rows;
      expect(odtRows.map((row) => row.height), [28, 36, null]);
      expect(odtRows.map((row) => row.heightIsExact), [true, false, false]);
      expect(odtRows.map((row) => row.cantSplit), [false, true, true]);
      final fixture = Platform.environment['CRISP_WRITER_TABLE_FIXTURES'];
      if (fixture != null) File('$fixture/row-rules.odt').writeAsBytesSync(odt);
    },
  );
  test(
    'leading indent survives DOCX and stays stable through tall-row pagination',
    () {
      final document = _relativeDocument();
      final table = _table(document);
      table.properties
        ..alignment = WmlJustification.left
        ..leadingIndent = 15;
      final bytes = WordSerializer().writeBytes(document);
      final reopened = WordDeserializer().readBytes(bytes);
      final authored = _table(reopened);
      expect(authored.properties.leadingIndent, 15);
      expect(_cells(reopened).first.x, 55);
      expect(_cells(reopened).first.width, 80);
      authored.properties.rightToLeft = true;
      final right = _cells(reopened).first;
      expect(right.x + right.width, 425);
      authored.properties
        ..rightToLeft = false
        ..leadingIndent = -5;
      expect(_cells(reopened).first.x, 35);
      authored.properties.leadingIndent = 15;
      reopened.sections.single.pageSize = const WmlPageSize(
        width: 480,
        height: 140,
      );
      final first =
          authored.rows.single.cells.first.blocks.single as WmlParagraph;
      first.inlines = [WmlRun(text: List.filled(24, 'Tall row').join('\n'))];
      final continued = _cells(reopened).where((box) => box.tableCol == 0);
      expect(continued.length, greaterThan(1));
      expect(continued.map((box) => box.x), everyElement(55));
      if (Platform.environment['CRISP_WRITER_INDENT_FIXTURE']
          case final path?) {
        File(path).writeAsBytesSync(bytes);
      }
    },
  );
}
