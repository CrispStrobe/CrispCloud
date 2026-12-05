import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

WmlTableCell _cell(
  String text,
  double width, {
  WmlVMerge merge = WmlVMerge.none,
}) => WmlTableCell(
  width: width,
  vMerge: merge,
  blocks: [
    WmlParagraph(inlines: [WmlRun(text: text)]),
  ],
);

void main() {
  test(
    'a 2 by 3 split preserves merged neighbors, exact row height and DOCX grid',
    () {
      final selected = _cell('Split content', 90)
        ..fillColor = 'FFE4B5'
        ..borderBottom = true;
      final content = selected.blocks.single as WmlParagraph;
      content.inlines.insert(
        0,
        WmlBookmarkBoundary(id: '16', isStart: true, name: 'Keep'),
      );
      (content.inlines[1] as WmlRun).properties.bold = true;
      content.inlines.add(WmlBookmarkBoundary(id: '16', isStart: false));
      final upper = _cell('Left column', 60, merge: WmlVMerge.restart);
      final right = _cell('Neighbor', 75)..fillColor = 'DDEEFF';
      final table = WmlTable(
        grid: [60, 90, 75],
        rows: [
          WmlTableRow(cells: [upper, _cell('Before', 90), _cell('Top', 75)]),
          WmlTableRow(
            cells: [
              _cell('', 60, merge: WmlVMerge.cont),
              selected,
              right,
            ],
            height: 72,
            heightIsExact: true,
          ),
          WmlTableRow(
            cells: [
              _cell('', 60, merge: WmlVMerge.cont),
              _cell('After', 90),
              _cell('Bottom', 75),
            ],
          ),
        ],
      );
      expect(WordTable.canSplitCell(table, 1, 1, rows: 2, columns: 3), isTrue);
      WordTable.splitCell(table, 1, 1, rows: 2, columns: 3);
      expect(table.grid, [60, 30, 30, 30, 75]);
      expect(table.rows.map((r) => r.cells.map((c) => c.gridSpan)), [
        [1, 3, 1],
        [1, 1, 1, 1, 1],
        [1, 1, 1, 1, 1],
        [1, 3, 1],
      ]);
      expect(table.rows[1].cells[1], same(selected));
      expect(table.rows[1].cells[1].blocks.single, same(content));
      expect(table.rows[1].cells.last, same(right));
      expect(right.vMerge, WmlVMerge.restart);
      expect(table.rows[2].cells.last.vMerge, WmlVMerge.cont);
      expect(table.rows[2].cells.first.vMerge, WmlVMerge.cont);
      expect(table.rows[3].cells.first.vMerge, WmlVMerge.cont);
      expect(table.rows[1].exactHeight, 36);
      expect(table.rows[2].exactHeight, 36);
      expect(
        WordTree.paragraphs(table.rows[2].cells[2].blocks).single.text,
        '',
      );
      expect(table.rows[2].cells[2].fillColor, 'FFE4B5');
      expect(table.rows[2].cells[2].borderBottom, isTrue);
      expect(WordTable.supportsGridAddressing(table), isTrue);

      final doc = WmlDocument(
        sections: [
          WmlSection(blocks: [table]),
        ],
      );
      final layout = WordLayoutEngine(font: null).layout(doc);
      final box = layout.pages.single.frames.firstWhere(
        (box) => box.tableRow == 1 && box.tableCol == 4 && box.height > 0,
      );
      expect(box.height, 72);
      final bytes = WordSerializer().writeBytes(doc);
      final reopened = WordDeserializer().readBytes(bytes);
      final native = reopened.sections.single.blocks
          .whereType<WmlTable>()
          .single;
      expect(native.grid, table.grid);
      expect(native.rows.map((r) => r.exactHeight), [null, 36, 36, null]);
      expect(native.rows[2].cells.last.vMerge, WmlVMerge.cont);
      expect(WordBookmarks.ranges(reopened).single.text, 'Split content');
      expect(WordTable.supportsGridAddressing(native), isTrue);
      if (Platform.environment['CRISP_WRITER_CELL_SPLIT_FIXTURE']
          case final path?) {
        File(path).writeAsBytesSync(bytes);
      }
    },
  );

  test('horizontal-merge refinement keeps unaffected column coordinates', () {
    final table = WmlTable(
      grid: [60, 30, 80, 90],
      rows: [
        WmlTableRow(
          cells: [
            _cell('A', 60),
            _cell('Wide', 110)..gridSpan = 2,
            _cell('D', 90),
          ],
        ),
        WmlTableRow(
          cells: [
            _cell('A', 60),
            _cell('B', 30),
            _cell('C', 80),
            _cell('D', 90),
          ],
        ),
      ],
    );
    final neighbor = table.rows.last.cells[2];
    expect(WordTable.canSplitCell(table, 0, 1, columns: 1), isFalse);
    WordTable.splitCell(table, 0, 1);
    expect(table.grid, [60, 30, 25, 55, 90]);
    expect(table.rows.first.cells.map((cell) => cell.gridSpan), [1, 2, 1, 1]);
    expect(table.rows.last.cells[2], same(neighbor));
    expect(neighbor.gridSpan, 2);
    expect(neighbor.width, 80);
    expect(WordTable.supportsGridAddressing(table), isTrue);
  });

  test(
    'splitting from a continuation creates parallel vertical merges',
    () async {
      final origin = _cell('Keep', 90, merge: WmlVMerge.restart)
        ..fillColor = 'DDEEFF'
        ..gridSpan = 2;
      final stored = _cell('Stored continuation', 90, merge: WmlVMerge.cont)
        ..gridSpan = 2;
      final upper = _cell('Upper', 75);
      final lower = _cell('Lower', 75);
      final table = WmlTable(
        grid: [30, 60, 75],
        rows: [
          WmlTableRow(cells: [origin, upper], height: 45, heightIsExact: true),
          WmlTableRow(cells: [stored, lower], height: 45, heightIsExact: true),
        ],
      );
      expect(WordTable.canConfigureCellSplit(table, 1, 0), isTrue);
      WordTable.splitCell(table, 1, 0);
      expect(table.grid, [30, 15, 45, 75]);
      expect(table.rows.map((row) => row.cells.map((cell) => cell.gridSpan)), [
        [2, 1, 1],
        [2, 1, 1],
      ]);
      expect(table.rows.map((row) => row.cells.map((cell) => cell.vMerge)), [
        [WmlVMerge.restart, WmlVMerge.restart, WmlVMerge.none],
        [WmlVMerge.cont, WmlVMerge.cont, WmlVMerge.none],
      ]);
      expect(table.rows.first.cells.first, same(origin));
      expect(table.rows.last.cells.first, same(stored));
      expect(table.rows.first.cells.last, same(upper));
      expect(table.rows.last.cells.last, same(lower));
      expect(table.rows.first.cells[1].fillColor, 'DDEEFF');
      final document = WmlDocument(
        sections: [
          WmlSection(blocks: [table]),
        ],
      );
      final formats = [
        WordDeserializer().readBytes(WordSerializer().writeBytes(document)),
        await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(document),
        ),
      ];
      for (final reopened in formats) {
        final result = reopened.sections.single.blocks
            .whereType<WmlTable>()
            .single;
        expect(WordTable.supportsGridAddressing(result), isTrue);
        expect(
          WordTree.paragraphs(result.rows.first.cells.first.blocks).single.text,
          'Keep',
        );
        expect(
          WordTree.paragraphs(result.rows.last.cells.first.blocks).single.text,
          'Stored continuation',
        );
        expect(result.rows.last.cells[1].vMerge, WmlVMerge.cont);
      }
    },
  );

  test('a vertical-only split reuses rows and honors authored heights', () {
    final origin = _cell('Long', 90, merge: WmlVMerge.restart)
      ..fillColor = 'FFE4B5';
    final table = WmlTable(
      grid: [90, 75],
      rows: [
        for (var index = 0; index < 3; index++)
          WmlTableRow(
            cells: [
              index == 0 ? origin : _cell('', 90, merge: WmlVMerge.cont),
              _cell('Neighbor $index', 75),
            ],
            height: 40 + index.toDouble(),
            heightIsExact: true,
          ),
      ],
    );
    final rows = List.of(table.rows);
    WordTable.splitCell(table, 0, 0, rows: 2, columns: 1);
    expect(table.rows, rows);
    expect(table.rows.map((row) => row.exactHeight), [40, 41, 42]);
    expect(table.rows.map((row) => row.cells.first.vMerge), [
      WmlVMerge.restart,
      WmlVMerge.cont,
      WmlVMerge.none,
    ]);
    expect(table.rows.last.cells.first.fillColor, 'FFE4B5');
    expect(
      table.rows.map((row) => row.cells.last.vMerge),
      everyElement(WmlVMerge.none),
    );
  });

  test('adding rows preserves exact height and a neighboring merge', () async {
    final origin = _cell('Split merged', 90, merge: WmlVMerge.restart);
    final side = _cell('Tall neighbor', 75, merge: WmlVMerge.restart);
    final table = WmlTable(
      grid: [90, 75],
      rows: [
        WmlTableRow(cells: [origin, side], height: 60, heightIsExact: true),
        WmlTableRow(
          cells: [
            _cell('', 90, merge: WmlVMerge.cont),
            _cell('', 75, merge: WmlVMerge.cont),
          ],
          height: 45,
          heightIsExact: true,
        ),
        WmlTableRow(
          cells: [
            _cell('Following', 90),
            _cell('', 75, merge: WmlVMerge.cont),
          ],
        ),
      ],
    );
    WordTable.splitCell(table, 0, 0, rows: 5, columns: 2);
    expect(table.grid, [45, 45, 75]);
    expect(table.rows.map((row) => row.exactHeight), [
      20,
      20,
      20,
      22.5,
      22.5,
      null,
    ]);
    expect(
      table.rows
          .take(5)
          .expand((row) => row.cells.take(2))
          .map((cell) => cell.vMerge),
      everyElement(WmlVMerge.none),
    );
    expect(table.rows.first.cells.last, same(side));
    expect(
      table.rows.skip(1).map((row) => row.cells.last.vMerge),
      everyElement(WmlVMerge.cont),
    );
    expect(WordTable.supportsGridAddressing(table), isTrue);
    final doc = WmlDocument(
      sections: [
        WmlSection(blocks: [table]),
      ],
    );
    final bytes = WordSerializer().writeBytes(doc);
    final documents = [
      WordDeserializer().readBytes(bytes),
      await OdtDocumentReader.readBytes(OdtDocumentWriter.writeBytes(doc)),
    ];
    for (final reopened in documents) {
      final saved = reopened.sections.single.blocks
          .whereType<WmlTable>()
          .single;
      expect(saved.rows.map((row) => row.exactHeight), [
        20,
        20,
        20,
        22.5,
        22.5,
        null,
      ]);
      expect(WordTable.supportsGridAddressing(saved), isTrue);
      expect(
        saved.rows.skip(1).map((row) => row.cells.last.vMerge),
        everyElement(WmlVMerge.cont),
      );
    }
    if (Platform.environment['CRISP_WRITER_MERGED_SPLIT_FIXTURE']
        case final path?) {
      File(path).writeAsBytesSync(bytes);
    }
  });

  test('width refinement preserves border partitions in adjoining cells', () {
    const red = WmlCellBorder(style: 'single', color: 'FF0000', width: 3);
    const blue = WmlCellBorder(style: 'single', color: '0000FF', width: 2);
    final neighboring = _cell('Wide', 150)
      ..gridSpan = 2
      ..topBorderSections = const [
        (start: 0, end: 1, border: red),
        (start: 1, end: 2, border: blue),
      ];
    final terminal = _cell('', 90, merge: WmlVMerge.cont);
    final top = _cell('Split', 90, merge: WmlVMerge.restart);
    final table = WmlTable(
      grid: [90, 60],
      rows: [
        WmlTableRow(cells: [top, _cell('Right', 60)]),
        WmlTableRow(cells: [terminal, _cell('Right', 60)]),
        WmlTableRow(cells: [neighboring]),
      ],
    );
    WordTable.splitCell(table, 0, 0);
    expect(neighboring.topBorderSections, [
      (start: 0, end: 2, border: red),
      (start: 2, end: 3, border: blue),
    ]);
  });

  test('a split with insufficient height leaves the merge untouched', () {
    final top = _cell('Top', 90, merge: WmlVMerge.restart);
    final bottom = _cell('', 90, merge: WmlVMerge.cont);
    final table = WmlTable(
      grid: [90],
      rows: [
        WmlTableRow(cells: [top], height: 0.05, heightIsExact: true),
        WmlTableRow(cells: [bottom]),
      ],
    );
    expect(WordTable.canSplitCell(table, 1, 0, rows: 5, columns: 2), isFalse);
    WordTable.splitCell(table, 1, 0, rows: 5, columns: 2);
    expect(table.grid, [90]);
    expect(table.rows.map((row) => row.cells.single), [top, bottom]);
  });

  test(
    'vertical-only splits retain total native row height and protected headings',
    () {
      final table = WmlTable(
        grid: [96],
        rows: [
          WmlTableRow(
            cells: [_cell('Heading', 96)],
            height: 60,
            heightIsExact: true,
            repeatHeader: true,
          ),
          WmlTableRow(cells: [_cell('Body', 96)]),
        ],
      );
      expect(WordTable.canSplitCell(table, 0, 0, columns: 64), isFalse);
      WordTable.splitCell(table, 0, 0, rows: 7, columns: 1);
      expect(table.grid, [96]);
      expect(WordTable.headerRowCount(table), 7);
      final document = WmlDocument(
        sections: [
          WmlSection(blocks: [table]),
        ],
      );
      final reopened = WordDeserializer().readBytes(
        WordSerializer().writeBytes(document),
      );
      final saved = reopened.sections.single.blocks
          .whereType<WmlTable>()
          .single;
      final heights = saved.rows
          .take(7)
          .map((row) => pointsToTwips(row.exactHeight!));
      expect(heights.fold(0, (a, b) => a + b), pointsToTwips(60));
      expect(WordTable.headerRowCount(saved), 7);
    },
  );
}
