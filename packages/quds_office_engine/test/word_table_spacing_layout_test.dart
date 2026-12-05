import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

WmlTableCell _cell(
  String text, {
  int span = 1,
  WmlVMerge merge = WmlVMerge.none,
}) => WmlTableCell(
  gridSpan: span,
  vMerge: merge,
  fillColor: 'CCCCCC',
  blocks: [
    WmlParagraph(inlines: [WmlRun(text: text)]),
  ],
);

WmlTable _table(WmlDocument document) =>
    document.sections.single.blocks.whereType<WmlTable>().single;

WmlDocument _document(WmlTable table, {double pageHeight = 500}) => WmlDocument(
  sections: [
    WmlSection(
      pageSize: WmlPageSize(width: 360, height: pageHeight),
      margins: const WmlPageMargins(top: 24, bottom: 24, left: 24, right: 24),
      blocks: [table],
    ),
  ],
);

LaidOutDocument _layout(WmlDocument document) =>
    WordLayoutEngine(font: null).layout(document);

List<LaidOutBox> _boxes(LaidOutPage page) => page.frames
    .where((box) => box.kind == LaidOutBoxKind.tableCell && box.height > 0)
    .toList();

double _horizontalGap(List<LaidOutBox> boxes) {
  final sorted = [...boxes]..sort((a, b) => a.x.compareTo(b.x));
  return sorted.last.x - (sorted.first.x + sorted.first.width);
}

void main() {
  for (final rtl in [false, true]) {
    test(
      'native gaps keep grid width, padding and exact rows distinct RTL=$rtl',
      () {
        final table = WmlTable(
          grid: [96, 112],
          properties: WmlTableProps(
            cellMargin: 4,
            cellSpacingTwips: 240,
            rightToLeft: rtl,
          ),
          rows: [
            for (final labels in [
              ['North', 'East'],
              ['South', 'West'],
            ])
              WmlTableRow(
                height: 32,
                heightIsExact: true,
                cells: [for (final text in labels) _cell(text)],
              ),
          ],
        );
        final source = _document(table);
        final reopened = WordDeserializer().readBytes(
          WordSerializer().writeBytes(source),
        );
        final laid = _layout(reopened);
        final page = laid.pages.single;
        final boxes = _boxes(page);
        expect(
          WordTable.cellSpacingPoints(
            _table(reopened).properties.cellSpacingTwips,
          ),
          24,
        );
        expect(_horizontalGap(boxes.take(2).toList()), 24);
        expect(boxes.first.y - boxes.first.tableRowGeometry!.y, 24);
        final visualLeft = rtl ? boxes[1] : boxes.first;
        final visualRight = rtl ? boxes.first : boxes[1];
        expect(visualLeft.x - visualLeft.tableGridLeft, 24);
        expect(
          visualRight.tableGridRight - visualRight.x - visualRight.width,
          24,
        );
        expect(boxes[2].y - boxes[0].y - boxes[0].height, 24);
        expect(boxes.map((box) => box.height), everyElement(32));
        expect(boxes.first.tableGridRight - boxes.first.tableGridLeft, 96);
        expect(boxes[1].tableGridRight - boxes[1].tableGridLeft, 112);
        expect(boxes.first.tableRowGeometry?.height, greaterThan(32));

        final line = page.lines.firstWhere(
          (line) => line.sourceText == 'North',
        );
        expect(line.boxX - boxes.first.x, closeTo(4, 0.01));
        expect(line.boxWidth, closeTo(boxes.first.width - 8, 0.01));

        final dir = Platform.environment['CRISP_WRITER_SPACING_DIR'];
        if (!rtl && dir != null) {
          File(
            '$dir/crisp-spacing.docx',
          ).writeAsBytesSync(WordSerializer().writeBytes(source));
          File(
            '$dir/crisp-spacing.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(reopened, laidOut: laid));
          final baselineTable = WmlClone.table(_table(reopened));
          baselineTable.properties.cellSpacingTwips = 0;
          final baseline = _document(baselineTable);
          File('$dir/crisp-baseline.pdf').writeAsBytesSync(
            OfficePdfExport.word(baseline, laidOut: _layout(baseline)),
          );
        }
      },
    );
  }

  test(
    'row overrides affect only their own gap and zero rows still resolve borders',
    () {
      WmlTableRow makeRow(int? spacing) {
        final a = _cell('A')
          ..borderRight = true
          ..borders = {
            WmlCellEdge.right: const WmlCellBorder(
              style: 'single',
              width: 1,
              color: 'FF0000',
            ),
          };
        final b = _cell('B')
          ..borderLeft = true
          ..borders = {
            WmlCellEdge.left: const WmlCellBorder(
              style: 'single',
              width: 0.5,
              color: '0000FF',
            ),
          };
        return WmlTableRow(cellSpacingTwips: spacing, cells: [a, b]);
      }

      final table = WmlTable(
        grid: [100, 100],
        properties: WmlTableProps(cellSpacingTwips: 120, borders: false),
        rows: [makeRow(null), makeRow(0), makeRow(40)],
      );
      final boxes = _boxes(_layout(_document(table)).pages.single);
      final expected = [12.0, 0.0, 4.0];
      for (var row = 0; row < 3; row++) {
        final pair = boxes.sublist(row * 2, row * 2 + 2);
        expect(_horizontalGap(pair), closeTo(expected[row], 0.01));
        expect(
          pair
              .expand((box) => box.tableBorderSegments())
              .map((line) => line.color),
          row == 1 ? ['FF0000'] : ['FF0000', '0000FF'],
        );
      }
    },
  );

  test(
    'spanning cells continue across the internal gap of a vertical merge',
    () {
      final table = WmlTable(
        grid: [70, 70, 70],
        properties: WmlTableProps(cellSpacingTwips: 100),
        rows: [
          WmlTableRow(
            height: 28,
            heightIsExact: true,
            cells: [
              _cell('Merged', span: 2, merge: WmlVMerge.restart),
              _cell('Top'),
            ],
          ),
          WmlTableRow(
            height: 28,
            heightIsExact: true,
            cells: [
              _cell('', span: 2, merge: WmlVMerge.cont),
              _cell('Bottom'),
            ],
          ),
        ],
      );
      final boxes = _boxes(_layout(_document(table)).pages.single);
      final merged = boxes.first;
      expect(merged.width, 125);
      expect(merged.height, 66);
      expect(boxes.length, 3);
      expect(merged.tableRowGeometry?.height, greaterThan(28));
    },
  );

  test('spacing survives repeated headers and tall split rows', () {
    final table = WmlTable(
      grid: [100, 100],
      properties: WmlTableProps(cellSpacingTwips: 60),
      rows: [
        WmlTableRow(
          height: 20,
          heightIsExact: true,
          repeatHeader: true,
          cells: [_cell('Head A'), _cell('Head B')],
        ),
        WmlTableRow(
          cells: [
            _cell(List.generate(50, (i) => 'row ${i + 1}').join(' ')),
            _cell('Side'),
          ],
        ),
      ],
    );
    final pages = _layout(_document(table, pageHeight: 140)).pages;
    expect(pages.length, greaterThan(1));
    expect(
      pages
          .skip(1)
          .any((page) => _boxes(page).any((box) => box.isRepeatedTableHeader)),
      isTrue,
    );
    for (final page in pages) {
      final boxes = _boxes(page);
      expect(
        boxes.map((box) => box.tableCellInsetLeft),
        everyElement(anyOf(3, 6)),
      );
      expect(
        boxes.map((box) => box.tableCellInsetRight),
        everyElement(anyOf(3, 6)),
      );
      for (final pair
          in boxes
              .fold(
                <double, List<LaidOutBox>>{},
                (rows, box) => rows..putIfAbsent(box.y, () => []).add(box),
              )
              .values
              .where((row) => row.length == 2)) {
        expect(_horizontalGap(pair), 6);
      }
    }
  });

  test('Word zero-width spacing types override an inherited positive gap', () {
    final table = WmlTable(
      grid: [100, 100],
      properties: WmlTableProps(cellSpacingTwips: 120),
      rows: [
        WmlTableRow(cellSpacingTwips: 0, cells: [_cell('A'), _cell('B')]),
      ],
    );
    final package = OpcPackage.openBytes(
      WordSerializer().writeBytes(_document(table)),
    );
    final document = package.getPart('/word/document.xml')!;
    final xml = document.readText();
    expect(xml, contains('w:type="dxa" w:w="0"'));
    for (final type in ['nil', 'auto', 'pct']) {
      document.writeText(
        xml.replaceFirst('w:type="dxa" w:w="0"', 'w:type="$type" w:w="0"'),
      );
      final decoded = WordDeserializer().read(package);
      expect(_table(decoded).rows.single.cellSpacingTwips, 0);
      expect(_horizontalGap(_boxes(_layout(decoded).pages.single)), 0);
    }
  });
}
