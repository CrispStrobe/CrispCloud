import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

WmlTable _table() => WmlTable(
  grid: [72, 108],
  rows: [
    WmlTableRow(cells: [WordTable.emptyCell(), WordTable.emptyCell()]),
    WmlTableRow(cells: [WordTable.emptyCell(), WordTable.emptyCell()]),
    WmlTableRow(cells: [WordTable.emptyCell(), WordTable.emptyCell()]),
  ],
);

WmlTable _gridTable(List<double> widths) => WmlTable(
  grid: widths,
  rows: [
    WmlTableRow(
      cells: [for (final width in widths) WordTable.emptyCell()..width = width],
    ),
  ],
);

void main() {
  test(
    'cell clipboard clips a merge and promotes its owner into the fragment',
    () {
      final owner = WordTable.emptyCell()
        ..gridSpan = 2
        ..vMerge = WmlVMerge.restart;
      (owner.blocks.single as WmlParagraph).inlines = [WmlRun(text: 'Owner')];
      final tail = WordTable.emptyCell()
        ..gridSpan = 2
        ..vMerge = WmlVMerge.cont;
      final table = WmlTable(
        grid: [40, 60, 80],
        rows: [
          WmlTableRow(gridBefore: 1, cells: [owner]),
          WmlTableRow(cells: [WordTable.emptyCell(), tail]),
        ],
      );
      final fragment = WordTableClipboard.copy((
        table: table,
        r0: 1,
        g0: 0,
        r1: 1,
        g1: 1,
      ))!;
      expect(fragment.grid, [40, 60]);
      expect(WordTableClipboard.textRows(fragment), [
        ['', 'Owner'],
      ]);
      expect(fragment.rows.single.cells.last.gridSpan, 1);
      expect(fragment.rows.single.cells.last.vMerge, WmlVMerge.none);
      expect(table.rows.last.cells.last, same(tail));
      expect(tail.gridSpan, 2);
      expect(WordTableClipboard.match(fragment, table, 0, 0), isNull);

      final topOnly = WordTableClipboard.copy((
        table: table,
        r0: 0,
        g0: 1,
        r1: 0,
        g1: 2,
      ))!;
      expect(WordTableClipboard.match(topOnly, table, 0, 1), isNull);
      final both = WordTableClipboard.copy((
        table: table,
        r0: 0,
        g0: 1,
        r1: 1,
        g1: 2,
      ))!;
      expect(WordTableClipboard.match(both, table, 0, 1)!.length, 2);
    },
  );

  test(
    'rectangular formatting resolves visible owners and skips omissions',
    () {
      final owner = WordTable.emptyCell()
        ..gridSpan = 2
        ..vMerge = WmlVMerge.restart;
      final continuation = WordTable.emptyCell()
        ..gridSpan = 2
        ..vMerge = WmlVMerge.cont;
      final bottom = List.generate(3, (_) => WordTable.emptyCell());
      final table = WmlTable(
        grid: [40, 50, 60, 70],
        rows: [
          WmlTableRow(gridBefore: 1, gridAfter: 1, cells: [owner]),
          WmlTableRow(
            cells: [WordTable.emptyCell(), continuation, WordTable.emptyCell()],
          ),
          WmlTableRow(gridBefore: 1, cells: bottom),
        ],
      );
      final rect = WordTable.gridRect(table, 2, 1, 1, 1)!;
      expect(rect, (r0: 1, g0: 1, r1: 2, g1: 2));
      expect(
        WordTable.cellsInGridRect(table, rect.r0, rect.g0, rect.r1, rect.g1),
        [owner, bottom[0], bottom[1]],
      );
      expect(WordTable.cellsInGridRect(table, 0, 0, 0, 0), isEmpty);
      expect(WordTable.cellsInGridRect(table, 0, 1, 2, 2), [
        owner,
        bottom[0],
        bottom[1],
      ]);
      continuation.gridSpan = 1;
      expect(WordTable.cellsInGridRect(table, 0, 1, 2, 2), isEmpty);
    },
  );

  test(
    'column edits preserve omitted slots, merge owners and segmented borders',
    () async {
      final wide = WordTable.emptyCell()..gridSpan = 3;
      final narrow = WordTable.emptyCell()
        ..vMerge = WmlVMerge.restart
        ..fillColor = '115599';
      final continuation = WordTable.emptyCell()..vMerge = WmlVMerge.cont;
      const stroke = WmlCellBorder(style: 'single', width: 1);
      wide.topBorderSections = [(start: 1, end: 2, border: stroke)];
      final table = WmlTable(
        grid: [40, 100, 40],
        rows: [
          WmlTableRow(cells: [wide]),
          for (final cell in [narrow, continuation])
            WmlTableRow(gridBefore: 1, gridAfter: 1, cells: [cell]),
        ],
      );
      final run =
          (narrow.blocks.single as WmlParagraph).inlines.single as WmlRun;
      run.fieldInstruction = '=A1';
      expect(WordTable.canInsertColumn(table), isFalse);
      expect(WordTable.canDeleteColumns(table, 0, 1), isFalse);
      run.fieldInstruction = null;

      WordTable.insertColumn(table, 1);
      expect(table.grid, [40, 40, 100, 40]);
      expect(table.rows[1].gridBefore, 2);
      expect(table.rows[1].cells.single, same(narrow));
      expect(wide.gridSpan, 4);
      expect(wide.topBorderSections, [(start: 2, end: 3, border: stroke)]);
      WordTable.deleteColumn(table, 1);
      expect(wide.topBorderSections, [(start: 1, end: 2, border: stroke)]);

      WordTable.insertColumn(table, 1, copyFollowingColumn: true);
      expect(table.grid, [40, 100, 100, 40]);
      expect(wide.gridSpan, 4);
      expect(wide.topBorderSections, [(start: 1, end: 3, border: stroke)]);
      for (final row in table.rows.skip(1)) {
        expect((row.gridBefore, row.gridAfter), (1, 1));
        expect(row.cells, hasLength(2));
        expect(row.cells.first.vMerge, WmlVMerge.none);
      }
      expect(table.rows[1].cells.last, same(narrow));
      expect(table.rows[1].cells.first.fillColor, '115599');
      expect(table.rows[2].cells.last, same(continuation));

      WordTable.deleteColumn(table, 1);
      expect(table.grid, [40, 100, 40]);
      expect(wide.gridSpan, 3);
      expect(table.rows[1].cells.single, same(narrow));
      expect(table.rows[2].cells.single, same(continuation));
      expect(WordTable.canDeleteColumns(table, 1, 2), isFalse);
      expect(() => WordTable.deleteColumn(table, 1), throwsUnsupportedError);

      final source = WmlDocument(
        sections: [
          WmlSection(blocks: [table]),
        ],
      );
      final odt = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(source),
      );
      for (final reopened in [
        WordDeserializer().readBytes(WordSerializer().writeBytes(source)),
        odt,
      ]) {
        final saved = reopened.sections.single.blocks.single as WmlTable;
        expect(saved.grid, [40, 100, 40]);
        expect(saved.rows.first.cells.single.gridSpan, 3);
        expect(saved.rows.last.cells.single.vMerge, WmlVMerge.cont);
        expect((saved.rows.last.gridBefore, saved.rows.last.gridAfter), (1, 1));
      }
      final odtWide = (odt.sections.single.blocks.single as WmlTable)
          .rows
          .first
          .cells
          .single;
      expect(
        odtWide.topBorderSections.any(
          (section) =>
              section.start == 1 &&
              section.end == 2 &&
              section.border?.style == 'single',
        ),
        isTrue,
      );
      WordTable.deleteColumn(table, 0);
      WordTable.deleteColumn(table, 1);
      expect(table.grid, [100]);
      expect(wide.gridSpan, 1);
      expect(wide.topBorderSections, isEmpty);
      expect(wide.borders[WmlCellEdge.top], same(stroke));
    },
  );

  test(
    'omitted-grid row edits maintain merges at different physical indexes',
    () async {
      final owner = WordTable.emptyCell()
        ..gridSpan = 2
        ..vMerge = WmlVMerge.restart;
      WmlTableRow continuation() => WmlTableRow(
        gridBefore: 1,
        cantSplit: true,
        cells: [
          WordTable.emptyCell()
            ..gridSpan = 2
            ..vMerge = WmlVMerge.cont,
          WordTable.emptyCell()..fillColor = 'F0E0D0',
        ],
      );
      final leading = WmlTableRow(
        cells: [WordTable.emptyCell(), owner, WordTable.emptyCell()],
      );
      final middle = continuation();
      final trailing = continuation();
      final table = WmlTable(
        grid: [30, 40, 50, 60],
        rows: [leading, middle, trailing],
      );
      expect(WordTable.canEditRows(table), isTrue);
      WordTable.insertRow(table, 1, copyFollowingRow: true);
      final inserted = table.rows[1];
      expect((inserted.gridBefore, inserted.gridAfter), (1, 0));
      expect(inserted.cantSplit, isTrue);
      expect(inserted.cells.map((cell) => cell.gridSpan), [2, 1]);
      expect(inserted.cells.first.vMerge, WmlVMerge.cont);
      expect(inserted.cells.last.fillColor, 'F0E0D0');
      expect(inserted.cells.first, isNot(same(middle.cells.first)));
      expect(WordTable.canEditRows(table), isTrue);

      WordTable.insertRow(table, table.rows.length);
      final appended = table.rows.last;
      expect(appended.gridBefore, 1);
      expect(appended.cells.first.vMerge, WmlVMerge.none);
      WordTable.deleteRows(table, 0, 2);
      expect(table.rows, [middle, trailing, appended]);
      expect(middle.cells.first.vMerge, WmlVMerge.restart);
      expect(trailing.cells.first.vMerge, WmlVMerge.cont);
      expect(WordTable.canEditRows(table), isTrue);
      expect(table.grid, [30, 40, 50, 60]);

      final document = WmlDocument(
        sections: [
          WmlSection(blocks: [table]),
        ],
      );
      for (final reopened in [
        WordDeserializer().readBytes(WordSerializer().writeBytes(document)),
        await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(document),
        ),
      ]) {
        final saved = reopened.sections.single.blocks.single as WmlTable;
        expect(saved.rows.map((row) => row.gridBefore), [1, 1, 1]);
        expect(saved.rows.map((row) => row.cells.first.gridSpan), [2, 2, 2]);
        expect(saved.rows.map((row) => row.cells.first.vMerge), [
          WmlVMerge.restart,
          WmlVMerge.cont,
          WmlVMerge.none,
        ]);
      }

      // An orphaned continuation makes further edits unsafe.
      middle.cells.first.vMerge = WmlVMerge.cont;
      expect(WordTable.canEditRows(table), isFalse);
      expect(() => WordTable.insertRow(table, 0), throwsUnsupportedError);
      expect(() => WordTable.deleteRow(table, 0), throwsUnsupportedError);
      expect(table.rows, [middle, trailing, appended]);
    },
  );

  test('split boundaries preserve vertical merge chains', () {
    final table = _table();
    table.rows[0].cells[1].vMerge = WmlVMerge.restart;
    table.rows[1].cells[1].vMerge = WmlVMerge.cont;
    expect(WordTable.canSplitAt(table, 0), isFalse);
    expect(WordTable.canSplitAt(table, 1), isFalse);
    expect(WordTable.canSplitAt(table, 2), isTrue);
    expect(WordTable.canSplitAt(table, 3), isFalse);
    table.rows[0].gridBefore = 1;
    expect(WordTable.canSplitAt(table, 2), isFalse);
  });

  test('copy and styled blank preserve a two-row heading geometry', () {
    final table = _table();
    table.rows[0]
      ..repeatHeader = true
      ..height = 30
      ..heightIsExact = true;
    table.rows[1].repeatHeader = true;
    final original = table.rows.first.cells.first
      ..vMerge = WmlVMerge.restart
      ..fillColor = 'F0E0D0';
    table.rows[1].cells.first.vMerge = WmlVMerge.cont;
    final run = WmlRun(text: 'Heading', properties: WmlRunProps(bold: true));
    (original.blocks.single as WmlParagraph).inlines = [run];
    final copy = WordTable.splitHeadings(table, 2, WordTableSplitHeading.copy)!;
    final styled = WordTable.splitHeadings(
      table,
      2,
      WordTableSplitHeading.styledBlank,
    )!;
    final blank = WordTable.splitHeadings(
      table,
      2,
      WordTableSplitHeading.blank,
    )!;
    for (final heading in [copy, styled]) {
      expect(heading, hasLength(2));
      expect(heading.map((row) => row.cells.first.vMerge), [
        WmlVMerge.restart,
        WmlVMerge.cont,
      ]);
      expect(heading.map((row) => row.repeatHeader), everyElement(isTrue));
      expect(heading.first, isNot(same(table.rows.first)));
      final cell = heading.first.cells.first;
      expect(cell, isNot(same(original)));
      expect(cell.fillColor, 'F0E0D0');
      expect(heading.first.exactHeight, 30);
      final newRun =
          (cell.blocks.single as WmlParagraph).inlines.single as WmlRun;
      expect(newRun, isNot(same(run)));
      expect(newRun.properties.bold, isTrue);
      expect(newRun.text, identical(heading, copy) ? 'Heading' : '');
    }
    expect(blank.single.repeatHeader, isTrue);
    expect(blank.single.cells.map((cell) => cell.width), [72, 108]);
    expect(blank.single.cells.first.fillColor, isNull);
    expect(table.rows.length, 3);
    expect(run.text, 'Heading');
  });

  test('heading choices avoid copying protected content or partial merges', () {
    final table = _table();
    table.rows.first.repeatHeader = true;
    final cell = table.rows.first.cells.first;
    cell
      ..vMerge = WmlVMerge.restart
      ..blocks = [
        WmlParagraph(
          inlines: [WmlRun(text: 'Formula', fieldInstruction: 'SUM(ABOVE)')],
        ),
      ];
    table.rows[1].cells.first.vMerge = WmlVMerge.cont;
    expect(WordTable.splitHeadingChoices(table, 1), isEmpty);
    expect(WordTable.splitHeadingChoices(table, 2), [
      WordTableSplitHeading.none,
      WordTableSplitHeading.blank,
    ]);
    table.rows[1].repeatHeader = true;
    expect(WordTable.splitHeadingChoices(table, 2), [
      WordTableSplitHeading.none,
      WordTableSplitHeading.styledBlank,
      WordTableSplitHeading.blank,
    ]);
    expect(
      WordTable.splitHeadings(table, 2, WordTableSplitHeading.copy),
      isNull,
    );
    final empty = WordTable.splitHeadings(
      table,
      2,
      WordTableSplitHeading.styledBlank,
    )!.first;
    expect((empty.cells.first.blocks.single as WmlParagraph).text, isEmpty);
    expect((cell.blocks.single as WmlParagraph).text, 'Formula');
    cell.blocks = [
      WmlParagraph(
        properties: WmlParagraphProps(numId: 7),
        inlines: [WmlRun(text: 'Numbered heading')],
      ),
    ];
    expect(
      WordTable.splitHeadingChoices(table, 2),
      isNot(contains(WordTableSplitHeading.copy)),
    );
  });

  test(
    'grid union retains row geometry, border sections and vertical owners',
    () {
      const red = WmlCellBorder(style: 'single', color: 'FF0000', width: 3);
      const blue = WmlCellBorder(style: 'single', color: '0000FF', width: 2);
      final upper = _gridTable([60, 120]);
      final wide = WordTable.emptyCell()
        ..gridSpan = 2
        ..width = 180
        ..bottomBorderSections = const [
          (start: 0, end: 1, border: red),
          (start: 1, end: 2, border: blue),
        ];
      upper.rows.add(WmlTableRow(cells: [wide]));
      final lower = _gridTable([30, 60, 90]);
      final head = lower.rows.single.cells[1]..vMerge = WmlVMerge.restart;
      final another = _gridTable([30, 60, 90]).rows.single;
      final tail = another.cells[1]..vMerge = WmlVMerge.cont;
      lower.rows.add(another);
      expect(WordTable.canJoin(upper, lower), isTrue);
      final plan = WordTable.joinPlan(upper, lower)!;
      expect(plan.grid, [30, 30, 30, 90]);
      expect(upper.rows.first.cells.map((cell) => cell.gridSpan), [1, 1]);
      plan.refineRows(upper, lower);
      final joined = WmlTable(
        grid: List.of(plan.grid),
        rows: [...upper.rows, ...lower.rows],
      );
      expect(joined.rows.map((row) => row.cells.map((cell) => cell.gridSpan)), [
        [2, 2],
        [4],
        [1, 2, 1],
        [1, 2, 1],
      ]);
      expect(wide.bottomBorderSections, [
        (start: 0, end: 2, border: red),
        (start: 2, end: 4, border: blue),
      ]);
      expect(head.width, 60);
      expect(tail.width, 60);
      expect(WordTable.supportsGridAddressing(joined), isTrue);
      expect(WordTable.cellAtGrid(joined, 3, 2)?.cell, same(head));
    },
  );

  test(
    'centered unequal joins preserve existing omissions and vertical spans',
    () {
      final wide = _gridTable([60, 120])
        ..properties.alignment = WmlJustification.center;
      final narrow = _gridTable([20, 40, 40])
        ..properties.alignment = WmlJustification.center;
      narrow.rows.first
        ..gridBefore = 1
        ..cells.removeAt(0);
      final owner = narrow.rows.first.cells.first..vMerge = WmlVMerge.restart;
      final continuation = _gridTable([20, 40, 40]).rows.first;
      continuation
        ..gridBefore = 1
        ..cells.removeAt(0);
      continuation.cells.first.vMerge = WmlVMerge.cont;
      narrow.rows.add(continuation);
      final plan = WordTable.joinPlan(wide, narrow)!;
      expect(plan.hasUnequalWidths, isTrue);
      expect(plan.grid, [40, 20, 40, 40, 40]);
      plan.refineRows(wide, narrow);
      expect(narrow.rows.map((row) => (row.gridBefore, row.gridAfter)), [
        (2, 1),
        (2, 1),
      ]);
      expect(narrow.rows.first.cells.first, same(owner));
      final joined = WmlTable(
        grid: List.of(plan.grid),
        rows: [...wide.rows, ...narrow.rows],
        properties: wide.properties.copy(),
      );
      expect(WordTable.canSplitAt(joined, 1), isTrue);
      expect(WordTable.canSplitAt(joined, 2), isFalse);
      expect(
        WordTable.joinPlan(
          joined,
          _gridTable([180])..properties.alignment = WmlJustification.center,
        ),
        isNotNull,
      );
    },
  );

  test('grid union follows serialized twips', () {
    final upper = _gridTable([60.0000000001, 119.9999999999]);
    final lower = _gridTable([60, 60, 60]);
    final plan = WordTable.joinPlan(upper, lower)!;
    expect(plan.grid, [60, 60, 60]);
  });

  test(
    'grid refinement protects mixed width modes, formulas, and column bounds',
    () {
      final upper = _gridTable([60, 120]);
      final lower = _gridTable([30, 60, 80]);
      upper.properties.preferredWidthPercent = 80;
      expect(WordTable.joinPlan(upper, lower), isNull);
      upper.properties.preferredWidthPercent = null;
      lower.properties.preferredWidthPercent = null;
      lower.grid[2] = 90;
      lower.rows.single.cells.first.blocks = [
        WmlParagraph(
          inlines: [WmlRun(text: '2', fieldInstruction: '=SUM(A1)')],
        ),
      ];
      expect(WordTable.joinPlan(upper, lower), isNull);
      lower.rows.single.cells.first.blocks = [WmlParagraph()];
      lower.properties.contentAutoFit = true;
      upper.properties.contentAutoFit = true;
      expect(WordTable.joinPlan(upper, lower), isNull);
      final even = _gridTable(List.filled(64, 2));
      final odd = _gridTable([1, 3, ...List.filled(62, 2)]);
      expect(WordTable.joinPlan(even, odd), isNull);
      final incomplete = _gridTable([60, 120])..grid.removeLast();
      expect(WordTable.joinPlan(incomplete, _gridTable([60])), isNull);
    },
  );

  test(
    'percentage joins use proportions even with different authored widths',
    () {
      final upper = _gridTable([60, 120]);
      final lower = _gridTable([30, 60]);
      upper.properties.preferredWidthPercent = 80;
      lower.properties.preferredWidthPercent = 80;

      final plan = WordTable.joinPlan(upper, lower)!;
      expect(plan.preferredWidthPercent, 80);
      expect(plan.grid, hasLength(2));
      expect(
        plan.grid.first / plan.grid.reduce((a, b) => a + b),
        closeTo(1 / 3, 0.00002),
      );
      plan.refineRows(upper, lower);
      for (final table in [upper, lower]) {
        final row = table.rows.single;
        expect((row.gridBefore, row.gridAfter), (0, 0));
        expect(row.cells.map((cell) => cell.gridSpan), [1, 1]);
      }
    },
  );

  test('responsive refinement rejects spacing that could shrink', () {
    final upper = _gridTable([60, 120]);
    final lower = _gridTable([90, 90]);
    for (final table in [upper, lower]) {
      table.properties
        ..preferredWidthPercent = 80
        ..cellSpacingTwips = 20;
    }
    expect(WordTable.joinPlan(upper, lower), isNull);
  });

  test('join requires valid grids and compatible native table properties', () {
    final first = _table();
    final second = _table();
    expect(WordTable.canJoin(first, second), isTrue);
    expect(WordTable.canJoin(first, first), isFalse);
    second.grid[1] = 109;
    expect(WordTable.joinPlan(first, second)?.hasUnequalWidths, isTrue);
    second.grid[1] = 108;
    second.properties.rightToLeft = true;
    expect(WordTable.canJoin(first, second), isFalse);
    second.properties.rightToLeft = false;
    second.properties.sourcePropertiesXml =
        '<w:tblPr><w:tblCaption/></w:tblPr>';
    expect(WordTable.canJoin(first, second), isFalse);
    second.properties.sourcePropertiesXml = null;
    second.rows.first.cells.first.vMerge = WmlVMerge.cont;
    expect(WordTable.canJoin(first, second), isFalse);
    second.rows.first.cells.first.vMerge = WmlVMerge.none;
    first.properties.floating = true;
    expect(WordTable.canJoin(first, second), isFalse);
    expect(WordTable.canSplitAt(first, 1), isFalse);
  });
}
