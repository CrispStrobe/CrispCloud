import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

typedef _Segment = ({
  double x1,
  double y1,
  double x2,
  double y2,
  double weight,
  String color,
});

WmlTableCell _cell(
  String text,
  WmlCellEdge edge,
  String style,
  String color,
  double width,
) {
  final visible = style != 'none' && style != 'nil';
  return WmlTableCell(
    blocks: [
      WmlParagraph(inlines: [WmlRun(text: text)]),
    ],
    fillColor: 'EEEEEE',
    borderLeft: edge == WmlCellEdge.left ? visible : null,
    borderRight: edge == WmlCellEdge.right ? visible : null,
    borderTop: edge == WmlCellEdge.top ? visible : null,
    borderBottom: edge == WmlCellEdge.bottom ? visible : null,
    borders: {edge: WmlCellBorder(style: style, color: color, width: width)},
  );
}

WmlDocument _document(
  WmlTableCell a,
  WmlTableCell b, {
  bool horizontalBoundary = false,
  bool rtl = false,
}) => WmlDocument(
  sections: [
    WmlSection(
      blocks: [
        WmlTable(
          properties: WmlTableProps(borders: false, rightToLeft: rtl),
          grid: horizontalBoundary ? [120] : [120, 120],
          rows: horizontalBoundary
              ? [
                  WmlTableRow(cells: [a]),
                  WmlTableRow(cells: [b]),
                ]
              : [
                  WmlTableRow(cells: [a, b]),
                ],
        ),
      ],
    ),
  ],
);

WmlTable _table(WmlDocument doc) =>
    doc.sections.single.blocks.whereType<WmlTable>().single;

List<_Segment> _segments(WmlDocument doc) => WordLayoutEngine(font: null)
    .layout(doc)
    .pages
    .expand((page) => page.frames)
    .where((box) => box.kind == LaidOutBoxKind.tableCell)
    .expand((box) => box.tableBorderSegments())
    .toList();

void main() {
  for (final rtl in [false, true]) {
    test('continuation borders resolve per row and at the foot, RTL=$rtl', () {
      final side = rtl ? WmlCellEdge.left : WmlCellEdge.right;
      final opposing = rtl ? WmlCellEdge.right : WmlCellEdge.left;
      final doc = _document(
        _cell('Merged', side, 'single', '006600', 2)
          ..vMerge = WmlVMerge.restart,
        _cell('Top neighbor', opposing, 'single', 'FF0000', 3),
        rtl: rtl,
      );
      final table = _table(doc);
      final last = _cell('', side, 'single', '0000FF', 3)
        ..vMerge = WmlVMerge.cont
        ..borderBottom = true;
      last.borders = {
        ...last.borders,
        WmlCellEdge.bottom: const WmlCellBorder(
          style: 'single',
          color: 'FF00FF',
          width: 3,
        ),
      };
      table.rows.addAll([
        WmlTableRow(
          cells: [
            _cell('', side, 'nil', '000000', 1)..vMerge = WmlVMerge.cont,
            _cell('Middle neighbor', opposing, 'single', '0000FF', 1),
          ],
        ),
        WmlTableRow(
          cells: [
            last,
            _cell('Bottom neighbor', opposing, 'single', '006600', 1),
          ],
        ),
        WmlTableRow(
          cells: [
            _cell('Below', WmlCellEdge.top, 'single', '006600', 1),
            WmlTableCell(),
          ],
        ),
      ]);
      final docx = WordSerializer().writeBytes(doc);
      final reopened = WordDeserializer().readBytes(docx);
      for (final source in [doc, reopened]) {
        final strokes = _segments(source);
        final vertical = strokes.where((line) => line.x1 == line.x2).toList()
          ..sort((a, b) => a.y1.compareTo(b.y1));
        expect(vertical.map((line) => line.color), ['FF0000', '0000FF']);
        expect(vertical.map((line) => line.x1).toSet(), hasLength(1));
        expect(vertical.last.y1, greaterThan(vertical.first.y2));
        final foot = strokes.singleWhere((line) => line.x1 != line.x2);
        expect(foot.color, 'FF00FF');
        expect(foot.y1, closeTo(vertical.last.y2, 0.0001));
      }
      final saved = _table(reopened);
      expect(saved.rows[1].cells.first.borders[side]?.style, 'nil');
      expect(saved.rows[2].cells.first.borders[side]?.color, '0000FF');
      expect(
        saved.rows[2].cells.first.borders[WmlCellEdge.bottom]?.color,
        'FF00FF',
      );
      if (Platform.environment['CRISP_WRITER_SHARED_BORDER_DIR'] case final dir?
          when !rtl) {
        File('$dir/continuation-border.docx').writeAsBytesSync(docx);
        File(
          '$dir/crisp-continuation-border.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(reopened));
      }
    });
  }

  test(
    'a spanning edge resolves each neighbor and keeps the uncovered ink',
    () {
      final wide = _cell('Total', WmlCellEdge.top, 'single', '0000FF', 1)
        ..gridSpan = 3;
      final doc = WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              WmlTable(
                properties: WmlTableProps(borders: false),
                grid: [80, 80, 80],
                rows: [
                  WmlTableRow(
                    cells: [
                      _cell(
                        'Strong',
                        WmlCellEdge.bottom,
                        'single',
                        'FF0000',
                        2,
                      ),
                      _cell('Blocked', WmlCellEdge.bottom, 'nil', '000000', 1),
                      _cell('Neutral', WmlCellEdge.bottom, 'none', '000000', 1),
                    ],
                  ),
                  WmlTableRow(cells: [wide]),
                ],
              ),
            ],
          ),
        ],
      );
      final docx = WordSerializer().writeBytes(doc);
      final reopened = WordDeserializer().readBytes(docx);
      final noteDocument =
          WmlDocument(
              sections: [
                WmlSection(
                  blocks: [
                    WmlParagraph(
                      inlines: [
                        WmlRun(text: 'See note'),
                        WmlRun(text: '1', noteRefId: 1, noteRefEndnote: true),
                      ],
                    ),
                  ],
                ),
              ],
            )
            ..endnotes.add(
              WmlNote(
                id: 1,
                endnote: true,
                blocks: [WmlClone.table(_table(doc))],
              ),
            );
      for (final document in [doc, reopened, noteDocument]) {
        final segments = _segments(document)
          ..sort((a, b) => a.x1.compareTo(b.x1));
        expect(segments.map((line) => line.color), ['FF0000', '0000FF']);
        expect(segments.map((line) => line.weight), [2, 1]);
        expect(
          segments.every(
            (line) => line.y1 == segments.first.y1 && line.y2 == line.y1,
          ),
          isTrue,
        );
        expect(segments.first.x2 - segments.first.x1, closeTo(80, 0.0001));
        expect(segments.last.x1 - segments.first.x2, closeTo(80, 0.0001));
        expect(segments.last.x2 - segments.last.x1, closeTo(80, 0.0001));
      }
      if (Platform.environment['CRISP_WRITER_SHARED_BORDER_DIR']
          case final dir?) {
        File('$dir/spanning-border.docx').writeAsBytesSync(docx);
        File(
          '$dir/crisp-spanning-border.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(doc));
      }
    },
  );

  test('staggered row spans resolve across both edge partitions', () {
    final doc = _document(
      _cell('One', WmlCellEdge.bottom, 'single', 'FF0000', 2),
      _cell('Three', WmlCellEdge.top, 'single', '0000FF', 1)..gridSpan = 2,
      horizontalBoundary: true,
    );
    final table = _table(doc);
    table.grid
      ..clear()
      ..addAll([80, 80, 80]);
    table.rows.first.cells.add(
      _cell('Two', WmlCellEdge.bottom, 'single', '006600', 3)..gridSpan = 2,
    );
    table.rows.last.cells.add(
      _cell('Four', WmlCellEdge.top, 'single', '0000FF', 1),
    );
    final segments = _segments(doc)..sort((a, b) => a.x1.compareTo(b.x1));
    expect(segments.map((line) => line.color), ['FF0000', '006600', '006600']);
    expect(segments.map((line) => (line.x2 - line.x1).round()), [80, 80, 80]);
    expect(segments[1].x1, closeTo(segments[0].x2, 0.0001));
    expect(segments[2].x1, closeTo(segments[1].x2, 0.0001));
  });

  for (final rtl in [false, true]) {
    test(
      'a vertical merge resolves opposing strokes in each row, RTL=$rtl',
      () {
        final facing = rtl ? WmlCellEdge.left : WmlCellEdge.right;
        final opposite = rtl ? WmlCellEdge.right : WmlCellEdge.left;
        final doc = _document(
          _cell('Merged', facing, 'single', '006600', 1)
            ..vMerge = WmlVMerge.restart,
          _cell('Strong', opposite, 'single', 'FF0000', 2),
          rtl: rtl,
        );
        final table = _table(doc);
        table.rows.addAll([
          WmlTableRow(
            cells: [
              WmlTableCell(vMerge: WmlVMerge.cont),
              _cell('Blocked', opposite, 'nil', '000000', 1),
            ],
          ),
          WmlTableRow(
            cells: [
              WmlTableCell(vMerge: WmlVMerge.cont),
              _cell('Weak', opposite, 'single', '0000FF', 0.5),
            ],
          ),
        ]);
        final docx = WordSerializer().writeBytes(doc);
        final reopened = WordDeserializer().readBytes(docx);
        final segments = _segments(reopened)
          ..sort((a, b) => a.y1.compareTo(b.y1));
        expect(segments.map((line) => line.color), ['FF0000', '006600']);
        expect(segments.map((line) => line.x1).toSet(), hasLength(1));
        expect(segments.last.y1, greaterThan(segments.first.y2));
        expect(
          _table(reopened).rows.first.cells.first.borders[facing]?.color,
          '006600',
        );
        if ((rtl
                ? null
                : Platform.environment['CRISP_WRITER_SHARED_BORDER_DIR'])
            case final dir?) {
          File('$dir/merged-border.docx').writeAsBytesSync(docx);
          File(
            '$dir/crisp-merged-border.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(reopened));
        }
      },
    );
  }

  test('mixed row spacing leaves opposing span borders independent', () {
    final doc = _document(
      _cell('Wide', WmlCellEdge.bottom, 'single', 'FF0000', 2)..gridSpan = 2,
      _cell('Lower', WmlCellEdge.top, 'single', '0000FF', 1),
      horizontalBoundary: true,
    );
    final table = _table(doc)..grid.add(120);
    table.rows.last.cells.add(
      _cell('Right', WmlCellEdge.top, 'single', '0000FF', 1),
    );
    table.rows.last.cellSpacingTwips = 40;
    final segments = _segments(
      WordDeserializer().readBytes(WordSerializer().writeBytes(doc)),
    );
    expect(segments.where((line) => line.color == 'FF0000'), hasLength(1));
    final lower = segments.where((line) => line.color == '0000FF').toList();
    expect(lower, hasLength(2));
    expect(lower.first.y1, greaterThan(segments.first.y1));
    expect(lower.last.x1, greaterThan(lower.first.x2));
  });

  test('stronger shared border paints once above both cell fills', () {
    final a = _cell('Alpha', WmlCellEdge.right, 'single', 'FF0000', 2);
    final b = _cell('Beta', WmlCellEdge.left, 'single', '0000FF', 0.5);
    final doc = _document(a, b);
    final laid = WordLayoutEngine(font: null).layout(doc);
    final boxes = laid.pages.single.frames.where((box) => box.table != null);
    expect(boxes.first.tableBorderSegments(), isEmpty);
    final segment = boxes.last.tableBorderSegments().single;
    expect(segment.color, 'FF0000');
    expect(segment.weight, 2);
    expect(segment.x1, boxes.last.x);
    expect(a.borders[WmlCellEdge.right]?.color, 'FF0000');
    expect(b.borders[WmlCellEdge.left]?.color, '0000FF');

    final docx = WordSerializer().writeBytes(doc);
    expect(
      _segments(WordDeserializer().readBytes(docx)).single.color,
      'FF0000',
    );
    if (Platform.environment['CRISP_WRITER_SHARED_BORDER_DIR']
        case final dir?) {
      File('$dir/shared-border.docx').writeAsBytesSync(docx);
      File(
        '$dir/crisp-shared-border.pdf',
      ).writeAsBytesSync(OfficePdfExport.word(doc, laidOut: laid));
    }
  });

  test('style weight and precedence win on a horizontal shared border', () {
    final doc = _document(
      _cell('Upper', WmlCellEdge.bottom, 'single', '0000FF', 3),
      _cell('Lower', WmlCellEdge.top, 'double', 'FF0000', 1),
      horizontalBoundary: true,
    );
    final segments = _segments(doc);
    expect(segments, hasLength(2));
    expect(segments.map((segment) => segment.color), everyElement('FF0000'));
    expect(segments.map((segment) => segment.x2 - segment.x1), [120, 120]);
  });

  test('identical dashed weights use the darker color in an RTL row', () {
    final doc = _document(
      _cell('Leading', WmlCellEdge.left, 'dashed', 'FFFFFF', 2),
      _cell('Trailing', WmlCellEdge.right, 'dashed', '000000', 0.5),
      rtl: true,
    );
    final segments = _segments(
      WordDeserializer().readBytes(WordSerializer().writeBytes(doc)),
    );
    expect(segments, isNotEmpty);
    expect(segments.map((segment) => segment.color), everyElement('000000'));
    expect(segments.map((segment) => segment.x1).toSet(), hasLength(1));
  });

  for (final neutral in ['none', 'nil']) {
    test('$neutral remains distinct after DOCX save and reopen', () {
      final doc = _document(
        _cell('Alpha', WmlCellEdge.right, 'single', 'FF0000', 2),
        _cell('Beta', WmlCellEdge.left, neutral, '000000', 1),
      );
      final saved = WordDeserializer().readBytes(
        WordSerializer().writeBytes(doc),
      );
      expect(
        _table(saved).rows.single.cells.last.borders[WmlCellEdge.left]?.style,
        neutral,
      );
      expect(
        _segments(saved).map((segment) => segment.color),
        neutral == 'none' ? ['FF0000'] : isEmpty,
      );
    });
  }

  test('positive native spacing keeps the two strokes independent', () {
    final doc = _document(
      _cell('Alpha', WmlCellEdge.right, 'single', 'FF0000', 2),
      _cell('Beta', WmlCellEdge.left, 'single', '0000FF', 0.5),
    );
    final package = OpcPackage.openBytes(WordSerializer().writeBytes(doc));
    final part = package.getPart('/word/document.xml')!;
    final xml = part.readText();
    const spacing = '<w:tblCellSpacing w:w="40" w:type="dxa"/>';
    for (final change in [
      xml.replaceFirst('</w:tblPr>', '$spacing</w:tblPr>'),
      xml.replaceFirst('<w:tr>', '<w:tr><w:trPr>$spacing</w:trPr>'),
      xml.replaceFirst('<w:tr>', '<w:tr><w:tblPrEx>$spacing</w:tblPrEx>'),
    ]) {
      part.writeText(change);
      final imported = WordDeserializer().read(package);
      final original = _table(imported);
      final cloned = WmlClone.table(original);
      final saved = WordDeserializer().readBytes(
        WordSerializer().writeBytes(imported),
      );
      final reopened = _table(saved);
      for (final table in [original, cloned, reopened]) {
        expect(
          [
            table.properties.cellSpacingTwips,
            table.rows.single.cellSpacingTwips,
            table.rows.single.tableSpacingExceptionTwips,
          ].whereType<int>(),
          [40],
        );
      }
      expect(_segments(saved).map((segment) => segment.color), [
        'FF0000',
        '0000FF',
      ]);
    }
  });

  test('direct zero overrides positive row and inherited table spacing', () {
    final doc = _document(
      _cell('Alpha', WmlCellEdge.right, 'single', 'FF0000', 2),
      _cell('Beta', WmlCellEdge.left, 'single', '0000FF', 0.5),
    );
    final table = _table(doc);
    table.properties.cellSpacingTwips = 150;
    table.rows.single
      ..tableSpacingExceptionTwips = 40
      ..cellSpacingTwips = 0;
    final reopened = WordDeserializer().readBytes(
      WordSerializer().writeBytes(doc),
    );
    expect(_segments(reopened).single.color, 'FF0000');
    expect(_table(reopened).rows.single.cellSpacingTwips, 0);
  });

  test(
    'a native parent style supplies spacing without adding a direct override',
    () {
      final doc = _document(
        _cell('Alpha', WmlCellEdge.right, 'single', 'FF0000', 2),
        _cell('Beta', WmlCellEdge.left, 'single', '0000FF', 0.5),
      );
      _table(doc).properties.styleId = 'Child';
      final package = OpcPackage.openBytes(WordSerializer().writeBytes(doc));
      final part =
          package.getPart('/word/styles.xml') ??
          package.createPart('/word/styles.xml', OfficeContentTypes.wordStyles);
      final relationships = package.relationshipsFor('/word/document.xml');
      if (relationships.byType(RelationshipTypes.styles).isEmpty) {
        relationships.add(type: RelationshipTypes.styles, target: 'styles.xml');
      }
      part.writeText(
        '<w:styles xmlns:w="${OfficeNamespaces.w}">'
        '<w:style w:type="table" w:styleId="Parent"><w:tblPr>'
        '<w:tblCellSpacing w:type="dxa" w:w="40"/>'
        '</w:tblPr></w:style><w:style w:type="table" w:styleId="Child">'
        '<w:basedOn w:val="Parent"/></w:style></w:styles>',
      );
      final opened = WordDeserializer().read(package);
      final reopened = WordDeserializer().readBytes(
        WordSerializer().writeBytes(opened),
      );
      expect(_table(reopened).properties.cellSpacingTwips, isNull);
      expect(_table(reopened).properties.styleCellSpacingTwips, 40);
      expect(_segments(reopened).map((segment) => segment.color), [
        'FF0000',
        '0000FF',
      ]);
    },
  );
}
