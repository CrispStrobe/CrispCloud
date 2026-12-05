import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

WmlTable _table(List<String> values, {double width = 150}) => WmlTable(
  grid: [width],
  rows: [
    for (final (index, text) in values.indexed)
      WmlTableRow(
        repeatHeader: index == 0,
        cells: [
          WmlTableCell(
            width: width,
            blocks: [
              WmlParagraph(
                inlines: [
                  WmlRun(
                    text: text,
                    properties: WmlRunProps(bold: index == 0),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
  ],
);

List<WmlTable> _tables(WmlDocument doc) =>
    doc.sections.single.blocks.whereType<WmlTable>().toList();

List<String> _values(WmlTable table) =>
    WordTree.paragraphs([table]).map((paragraph) => paragraph.text).toList();

WmlDocument _styledDocument() {
  const w = OfficeNamespaces.w;
  final package = OpcPackage.create(OpcPackageKind.word);
  package
      .createPart('/word/styles.xml', OfficeContentTypes.wordStyles)
      .writeText(
        '<w:styles xmlns:w="$w"><w:style w:type="table" w:styleId="Region">'
        '<w:name w:val="Region"/><w:tblStylePr w:type="firstRow">'
        '<w:rPr><w:b/></w:rPr><w:pPr><w:spacing w:after="80"/></w:pPr>'
        '<w:tcPr><w:shd w:val="clear" w:fill="228844"/></w:tcPr></w:tblStylePr>'
        '<w:tblStylePr w:type="lastRow"><w:rPr><w:i/></w:rPr>'
        '</w:tblStylePr><w:tblStylePr w:type="firstCol"><w:rPr>'
        '<w:color w:val="333399"/></w:rPr></w:tblStylePr>'
        '</w:style></w:styles>',
      );
  package
      .relationshipsFor('/word/document.xml')
      .add(type: RelationshipTypes.styles, target: 'styles.xml');
  final rows = [
    for (final key in ['Zulu', 'Amber', 'Pear'])
      '<w:tr><w:tc><w:p><w:r><w:t>$key</w:t></w:r></w:p></w:tc>'
          '<w:tc><w:p><w:r><w:t>${key}Value</w:t></w:r></w:p></w:tc></w:tr>',
  ].join();
  package
      .getPart('/word/document.xml')!
      .writeText(
        '<w:document xmlns:w="$w"><w:body><w:tbl><w:tblPr>'
        '<w:tblStyle w:val="Region"/><w:tblLook w:val="06E0"/></w:tblPr>'
        '<w:tblGrid><w:gridCol w:w="1500"/><w:gridCol w:w="1500"/></w:tblGrid>'
        '$rows</w:tbl></w:body></w:document>',
      );
  return WordDeserializer().read(package);
}

WmlParagraph _cellParagraph(WmlTableCell cell) =>
    cell.blocks.single as WmlParagraph;

WmlRun _cellRun(WmlTableCell cell) =>
    _cellParagraph(cell).inlines.single as WmlRun;

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

Future<void> _openCell(
  WidgetTester tester,
  WordEditorController controller,
  WmlTable table,
  int row,
) async {
  final canvas = tester.renderObject<RenderWordCanvas>(find.byType(WordCanvas));
  final box = controller.documentLaidOut.pages.first.frames.firstWhere(
    (box) => identical(box.table, table) && box.tableRow == row,
  );
  final gesture = await tester.startGesture(
    canvas.localToGlobal(
      canvas.windowForPagePoint(0, Offset(box.x + 10, box.y + 8)),
    ),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await gesture.up();
  await _frames(tester);
}

void main() {
  testWidgets('Tab enters a leading nested table and appends its own row', (
    tester,
  ) async {
    final inner = _table(['Inner first', 'Inner last'], width: 100);
    final outer = WmlTable(
      grid: [140, 180, 130],
      rows: [
        WmlTableRow(
          cells: [
            _table(['Outer first']).rows.single.cells.single,
            WmlTableCell(blocks: [inner, WmlParagraph()]),
            _table(['Outer last']).rows.single.cells.single,
          ],
        ),
      ],
    );
    final source = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(blocks: [outer]),
        ],
      ),
    );
    final controller = WordEditorController()..loadBytes(source.saveBytes());
    source.dispose();
    final liveOuter = _tables(controller.document).single;
    final liveInner = liveOuter.rows.single.cells[1].blocks
        .whereType<WmlTable>()
        .single;
    final focus = FocusNode();
    addTearDown(focus.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QudsWordEditor(
            controller: controller,
            focusNode: focus,
            enableLiveProofing: false,
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    Future<void> tab({bool backwards = false, bool option = false}) async {
      final modifier = backwards
          ? LogicalKeyboardKey.shiftLeft
          : option
          ? LogicalKeyboardKey.altLeft
          : null;
      if (modifier != null) await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      if (modifier != null) await tester.sendKeyUpEvent(modifier);
      await tester.pump();
    }

    expect(controller.tableAtCaret?.table, same(liveOuter));
    await tab();
    expect(controller.tableAtCaret, (table: liveInner, row: 0, col: 0));
    await tab(backwards: true);
    expect(controller.tableAtCaret, (table: liveInner, row: 0, col: 0));
    await tab();
    expect(controller.tableAtCaret, (table: liveInner, row: 1, col: 0));
    await tab(option: true);
    expect(_cellParagraph(liveInner.rows[1].cells.single).text, '\tInner last');
    await tab(backwards: true);
    expect(controller.tableAtCaret, (table: liveInner, row: 0, col: 0));
    await tab();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(controller.caret.logicalIndex, 1);
    await tab();
    expect(controller.tableAtCaret, (table: liveInner, row: 2, col: 0));
    expect(liveInner.rows, hasLength(3));
    expect(liveOuter.rows, hasLength(1));

    controller.undo();
    expect(liveInner.rows, hasLength(2));
    expect(controller.tableAtCaret, (table: liveInner, row: 1, col: 0));
    expect(controller.caret.logicalIndex, 1);
    controller.redo();
    expect(liveInner.rows, hasLength(3));
    expect(controller.tableAtCaret, (table: liveInner, row: 2, col: 0));
    final bytes = controller.saveBytes();
    final savedOuter = _tables(WordDeserializer().readBytes(bytes)).single;
    final savedInner = savedOuter.rows.single.cells[1].blocks
        .whereType<WmlTable>()
        .single;
    expect(_values(savedInner), ['Inner first', '\tInner last', '']);
    expect(
      _cellParagraph(savedOuter.rows.single.cells.last).text,
      'Outer last',
    );
    if (Platform.environment['CRISP_WRITER_NESTED_NAVIGATION_FIXTURE']
        case final path?) {
      File(path).writeAsBytesSync(bytes);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('table navigation skips empty physical rows and covered slots', () {
    final table = WmlTable(
      grid: [70, 70],
      rows: [
        WmlTableRow(
          cells: [
            _table(['Owner']).rows.single.cells.single
              ..vMerge = WmlVMerge.restart,
            _table(['Top peer']).rows.single.cells.single,
          ],
        ),
        WmlTableRow(
          cells: [
            _table(['Covered']).rows.single.cells.single
              ..vMerge = WmlVMerge.cont,
            _table(['Bottom peer']).rows.single.cells.single,
          ],
        ),
        WmlTableRow(cells: []),
        WmlTableRow(
          cells: [
            _table(['Last']).rows.single.cells.single..gridSpan = 2,
          ],
        ),
      ],
    );
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(blocks: [table]),
        ],
      ),
    );
    addTearDown(controller.dispose);
    controller.setMode(OfficeInteractionMode.selecting);
    for (final (row, col) in [(0, 1), (1, 1), (3, 0), (3, 0)]) {
      expect(controller.moveTableCell(forward: true), isTrue);
      expect(controller.tableAtCaret, (table: table, row: row, col: col));
    }
    for (final (row, col) in [(1, 1), (0, 1), (0, 0), (0, 0)]) {
      expect(controller.moveTableCell(forward: false), isTrue);
      expect(controller.tableAtCaret, (table: table, row: row, col: col));
    }
    expect(table.rows, hasLength(4));
  });

  setUpAll(OfficeHostFonts.ensureRegistered);

  test('structural row and column edits update style and undo cleanly', () {
    final document = _styledDocument();
    final controller = WordEditorController(document: document);
    addTearDown(controller.dispose);
    final table = _tables(document).single;
    final cell = table.rows.first.cells.first;
    final run = _cellRun(cell);
    final unaffected = _cellRun(table.rows[1].cells[1]).properties;
    expect(run.properties.bold, isTrue);
    run.properties.underline = WmlUnderline.single;

    controller.insertTableRowAt(table, 0);
    final inserted = table.rows.first.cells.first;
    expect(_cellRun(inserted).properties.bold, isTrue);
    expect(_cellParagraph(inserted).properties.spacingAfter, 4);
    expect(run.properties.bold, isFalse);
    expect(run.properties.underline, WmlUnderline.single);
    expect(_cellParagraph(cell).properties.spacingAfter, 0);
    expect(cell.fillColor, isNull);
    expect(inserted.fillColor, '228844');
    expect(_cellRun(table.rows[2].cells[1]).properties, same(unaffected));

    controller.undo();
    expect(_cellRun(table.rows.first.cells.first), same(run));
    expect(run.properties.bold, isTrue);
    expect(cell.fillColor, '228844');
    controller.redo();
    expect(run.properties.bold, isFalse);
    controller.deleteTableRow(table: table, row: 0);
    expect(run.properties.bold, isTrue);

    controller.insertTableColumnAt(table, 0);
    expect(run.properties.color, isNot('333399'));
    expect(_cellRun(table.rows.first.cells.first).properties.color, '333399');
    controller.undo();
    expect(run.properties.color, '333399');
    controller.redo();
    controller.deleteTableColumn(table: table, col: 0);
    expect(run.properties.color, '333399');

    final reopened = _tables(
      WordDeserializer().readBytes(controller.saveBytes()),
    ).single;
    final saved = _cellRun(reopened.rows.first.cells.first);
    expect(saved.properties.bold, isTrue);
    expect(saved.properties.underline, WmlUnderline.single);
    expect(saved.properties.color, '333399');
  });

  test('merged content inherits its destination column style', () {
    final document = _styledDocument();
    final controller = WordEditorController(document: document);
    addTearDown(controller.dispose);
    final table = _tables(document).single;
    final row = table.rows[1];
    final moved = _cellRun(row.cells[1]);
    expect(moved.properties.color, isNot('333399'));
    controller.documentCaret
      ..selectionAnchorParagraph = 2
      ..selectionAnchor = 0
      ..paragraphIndex = 3
      ..logicalIndex = moved.text.length;
    expect(controller.canMergeTableCells, isTrue);
    controller.mergeTableCells();
    expect(row.cells.single.blocks, hasLength(2));
    expect(moved.properties.color, '333399');
    controller.undo();
    expect(_cellRun(row.cells[1]), same(moved));
    expect(moved.properties.color, isNot('333399'));
    controller.redo();
    expect(moved.properties.color, '333399');
  });

  test('sorting, splitting and joining recascade styles for the new edges', () {
    final document = _styledDocument();
    final controller = WordEditorController(document: document);
    addTearDown(controller.dispose);
    final table = _tables(document).single;
    final zulu = _cellRun(table.rows.first.cells.first);
    final amber = _cellRun(table.rows[1].cells.first);
    final pear = _cellRun(table.rows.last.cells.first);
    expect(zulu.properties.bold, isTrue);
    expect(pear.properties.italic, isTrue);
    expect(
      controller.sortTableRows(table, [
        (column: 0, kind: WordTableSortKind.text, descending: false),
      ], headerRows: 0),
      WordTableSortOutcome.applied,
    );
    final sorted = _tables(document).single;
    expect(amber.properties.bold, isTrue);
    expect(zulu.properties.bold, isFalse);
    expect(zulu.properties.italic, isTrue);
    expect(pear.properties.italic, isFalse);
    expect(controller.splitTable(sorted, 1), isTrue);
    final split = _tables(document);
    expect(amber.properties.italic, isTrue);
    expect(pear.properties.bold, isTrue);
    expect(split.last.rows.first.cells.first.fillColor, '228844');
    final fixture =
        Platform.environment['CRISP_WRITER_TABLE_STRUCTURE_FIXTURE'];
    if (fixture != null) {
      File(
        '$fixture-styled-split.odt',
      ).writeAsBytesSync(OdtDocumentWriter.writeBytes(document));
    }

    final original = split.last.properties.styleLook;
    split.last.properties.styleLook = const WmlTableStyleLook();
    expect(controller.canJoinTable(split.first, previous: false), isFalse);
    split.last.properties.styleLook = original;
    expect(controller.joinTable(split.first, previous: false), isTrue);
    expect(amber.properties.italic, isFalse);
    expect(pear.properties.bold, isFalse);
    expect(zulu.properties.italic, isTrue);
    if (fixture != null) {
      File(
        '$fixture-styled-joined.odt',
      ).writeAsBytesSync(OdtDocumentWriter.writeBytes(document));
    }

    controller.undo();
    expect(pear.properties.bold, isTrue);
    controller.undo();
    expect(pear.properties.bold, isFalse);
    controller.undo();
    expect(zulu.properties.bold, isTrue);
    expect(pear.properties.italic, isTrue);
    controller.redo();
    controller.redo();
    controller.redo();
    expect(
      _cellRun(_tables(document).single.rows.first.cells.first),
      same(amber),
    );
    expect(pear.properties.bold, isFalse);
  });

  test('split and join preserve live rows, bookmark and revision identity', () {
    final original = _table(['Heading', 'First', 'Second', 'Third']);
    final rows = List.of(original.rows);
    final paragraphs = WordTree.paragraphs([original]).toList();
    final start = WmlBookmarkBoundary(id: '11', isStart: true, name: 'Across');
    final end = WmlBookmarkBoundary(id: '11', isStart: false);
    paragraphs[1].inlines.insert(0, start);
    paragraphs[2].inlines.add(end);
    final document = WmlDocument(
      sections: [
        WmlSection(blocks: [original]),
      ],
    );
    final revision = WmlRevision(
      id: 4,
      kind: WmlRevisionKind.insert,
      paragraphIndex: 2,
      start: 0,
      end: 6,
      text: 'Second',
    );
    document.revisions.add(revision);
    final controller = WordEditorController(document: document);
    addTearDown(controller.dispose);
    controller.documentCaret
      ..paragraphIndex = 2
      ..logicalIndex = 3
      ..collapseSelection();

    expect(controller.splitTable(original, 2), isTrue);
    final split = _tables(document);
    expect(split.map(_values), [
      ['Heading', 'First'],
      ['Second', 'Third'],
    ]);
    expect(split.first.rows.first, same(rows.first));
    expect(split.last.rows.first, same(rows[2]));
    expect(split.map(WordTable.headerRowCount), [1, 0]);
    expect(document.sections.single.blocks[1], isA<WmlParagraph>());
    expect(paragraphs[1].inlines.first, same(start));
    expect(paragraphs[2].inlines.last, same(end));
    expect(
      WordRevisions.resolveParagraph(document, revision),
      same(paragraphs[2]),
    );
    expect(controller.tableAtCaret?.table, same(split.last));
    expect(controller.documentCaret.logicalIndex, 3);

    expect(controller.joinTable(split.last, previous: true), isTrue);
    expect(_tables(document).single.rows, rows);
    expect(controller.documentCaret.paragraphIndex, 2);
    expect(controller.documentCaret.logicalIndex, 3);
    controller.undo();
    expect(_tables(document), split);
    expect(controller.tableAtCaret?.table, same(split.last));
    controller.undo();
    expect(_tables(document).single, same(original));
    expect(controller.tableAtCaret?.row, 2);
    controller.redo();
    controller.redo();
    expect(_tables(document).single.rows, rows);
    expect(
      WordRevisions.resolveParagraph(document, revision),
      same(paragraphs[2]),
    );
    expect(WordBookmarks.boundariesInBlocks(document.sections.single.blocks), [
      start,
      end,
    ]);
  });

  test(
    'copy heading keeps body identity, caret offset and DOCX headers',
    () async {
      final source = _table(['Stock', 'Apples', 'Pears', 'Plums']);
      final document = WmlDocument(
        sections: [
          WmlSection(blocks: [source]),
        ],
      );
      final controller = WordEditorController(document: document);
      addTearDown(controller.dispose);
      final body = _cellParagraph(source.rows[2].cells.first);
      controller.documentCaret
        ..paragraphIndex = 2
        ..logicalIndex = 3
        ..collapseSelection();
      expect(
        controller.splitTable(source, 2, heading: WordTableSplitHeading.copy),
        isTrue,
      );
      final split = _tables(document);
      final copy = _cellParagraph(split.last.rows.first.cells.first);
      expect(copy, isNot(same(_cellParagraph(source.rows.first.cells.first))));
      expect(
        document.paragraphs.elementAt(controller.documentCaret.paragraphIndex),
        same(body),
      );
      expect(controller.documentCaret.logicalIndex, 3);
      expect(split.map(WordTable.headerRowCount), [1, 1]);
      expect(split.map(_values), [
        ['Stock', 'Apples'],
        ['Stock', 'Pears', 'Plums'],
      ]);
      controller.undo();
      expect(_tables(document).single, same(source));
      controller.redo();
      expect(
        _cellParagraph(_tables(document).last.rows.first.cells.first),
        same(copy),
      );
      final bytes = controller.saveBytes();
      for (final reopened in [
        WordDeserializer().readBytes(bytes),
        await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(document),
        ),
      ]) {
        final tables = _tables(reopened);
        expect(tables.map(WordTable.headerRowCount), [1, 1]);
        expect(tables.map(_values), [
          ['Stock', 'Apples'],
          ['Stock', 'Pears', 'Plums'],
        ]);
      }
      if (Platform.environment['CRISP_WRITER_TABLE_STRUCTURE_FIXTURE']
          case final path?) {
        File('$path-copied-heading.docx').writeAsBytesSync(bytes);
      }
    },
  );

  test('revisions disable copy while preserving styled blank at the split', () {
    final source = _table(['Heading', 'Body']);
    final document = WmlDocument(
      sections: [
        WmlSection(blocks: [source]),
      ],
    );
    final revision = WmlRevision(
      id: 1,
      kind: WmlRevisionKind.insert,
      paragraphIndex: 0,
      start: 0,
      end: 7,
      text: 'Heading',
    );
    document.revisions.add(revision);
    final controller = WordEditorController(document: document);
    addTearDown(controller.dispose);
    expect(controller.splitTableHeadingChoices(source, 1), [
      WordTableSplitHeading.none,
      WordTableSplitHeading.styledBlank,
      WordTableSplitHeading.blank,
    ]);
    expect(
      controller.splitTable(source, 1, heading: WordTableSplitHeading.copy),
      isFalse,
    );
    expect(_tables(document).single, same(source));
    expect(
      controller.splitTable(
        source,
        1,
        heading: WordTableSplitHeading.styledBlank,
      ),
      isTrue,
    );
    expect(_values(_tables(document).last), ['', 'Body']);
    expect(
      WordRevisions.resolveParagraph(document, revision),
      same(_cellParagraph(source.rows.first.cells.first)),
    );
  });

  testWidgets('split heading dialog can copy a heading using Enter', (
    tester,
  ) async {
    final source = _table(['Heading', 'Body']);
    final document = WmlDocument(
      sections: [
        WmlSection(blocks: [source]),
      ],
    );
    final controller = WordEditorController(document: document);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showWordSplitTableDialog(context, controller, source, 1),
              child: const Text('Open split options'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open split options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('No added heading'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy heading').last);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(_tables(document).map(_values), [
      ['Heading'],
      ['Heading', 'Body'],
    ]);
    expect(controller.tableAtCaret?.row, 1);
  });

  test(
    'joining unequal grids keeps row positions and restores both grids on undo',
    () async {
      WmlTable table(List<double> grid, List<String> labels) => WmlTable(
        grid: grid,
        rows: [
          WmlTableRow(
            cells: [
              for (final (index, label) in labels.indexed)
                WmlTableCell(
                  width: grid[index],
                  blocks: [
                    WmlParagraph(inlines: [WmlRun(text: label)]),
                  ],
                ),
            ],
          ),
        ],
      );
      final upper = table([60, 120], ['Upper A', 'Upper B']);
      final lower = table([30, 60, 90], ['Lower A', 'Lower B', 'Lower C']);
      final gap = WmlParagraph();
      final document = WmlDocument(
        sections: [
          WmlSection(blocks: [upper, gap, lower]),
        ],
      );
      final controller = WordEditorController(document: document);
      addTearDown(controller.dispose);
      final selected = _cellParagraph(lower.rows.single.cells[1]);
      List<(double, double)> cellGeometry() => [
        for (final page in controller.documentLaidOut.pages)
          for (final frame in page.frames)
            if (frame.kind == LaidOutBoxKind.tableCell) (frame.x, frame.width),
      ];
      final originalGeometry = cellGeometry();
      controller.documentCaret
        ..paragraphIndex = document.paragraphs.toList().indexOf(selected)
        ..logicalIndex = 3
        ..collapseSelection();

      expect(controller.canJoinTable(lower, previous: true), isTrue);
      expect(controller.canJoinTable(upper, previous: false), isTrue);
      expect(controller.joinTable(lower, previous: true), isTrue);
      final joined = _tables(document).single;
      expect(joined.grid, [30, 30, 30, 90]);
      expect(joined.rows.map((row) => row.cells.map((cell) => cell.gridSpan)), [
        [2, 2],
        [1, 2, 1],
      ]);
      expect(joined.rows[0], same(upper.rows.first));
      expect(joined.rows[1], same(lower.rows.first));
      expect(cellGeometry(), originalGeometry);
      expect(controller.documentCaret.logicalIndex, 3);
      expect(
        document.paragraphs.elementAt(controller.documentCaret.paragraphIndex),
        same(selected),
      );
      expect(controller.tableAtCaret?.table, same(joined));

      controller.undo();
      expect(document.sections.single.blocks, [upper, gap, lower]);
      expect(upper.grid, [60, 120]);
      expect(lower.grid, [30, 60, 90]);
      expect(upper.rows.single.cells.map((cell) => cell.gridSpan), [1, 1]);
      expect(lower.rows.single.cells.map((cell) => cell.gridSpan), [1, 1, 1]);
      expect(controller.tableAtCaret?.table, same(lower));
      controller.redo();
      expect(_tables(document).single, same(joined));

      final bytes = controller.saveBytes();
      for (final reopened in [
        WordDeserializer().readBytes(bytes),
        await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(document),
        ),
      ]) {
        final result = _tables(reopened).single;
        expect(result.grid, [30, 30, 30, 90]);
        expect(
          result.rows.map((row) => row.cells.map((cell) => cell.gridSpan)),
          [
            [2, 2],
            [1, 2, 1],
          ],
        );
        expect(_values(result), [
          'Upper A',
          'Upper B',
          'Lower A',
          'Lower B',
          'Lower C',
        ]);
      }
      if (Platform.environment['CRISP_WRITER_TABLE_STRUCTURE_FIXTURE']
          case final path?) {
        File('$path-refined-join.docx').writeAsBytesSync(bytes);
        File(
          '$path-refined-join.odt',
        ).writeAsBytesSync(OdtDocumentWriter.writeBytes(document));
      }
    },
  );

  for (final (alignment, rtl, indent) in [
    (WmlJustification.left, false, null),
    (WmlJustification.center, false, null),
    (WmlJustification.right, false, null),
    (WmlJustification.left, true, null),
    (WmlJustification.left, true, 15.0),
    (WmlJustification.center, true, null),
  ]) {
    test(
      'unequal total widths preserve row positions, $alignment RTL=$rtl indent=$indent',
      () async {
        final upper = _table(['Wide'], width: 180);
        final lower = _table(['Narrow'], width: 100);
        for (final table in [upper, lower]) {
          table.properties
            ..alignment = alignment
            ..rightToLeft = rtl
            ..leadingIndent = indent;
        }
        final document = WmlDocument(
          sections: [
            WmlSection(blocks: [upper, WmlParagraph(), lower]),
          ],
        );
        final controller = WordEditorController(document: document);
        addTearDown(controller.dispose);

        List<(double, double)> positions(WmlDocument doc) => [
          for (final page in WordLayoutEngine(font: null).layout(doc).pages)
            for (final frame in page.frames)
              if (frame.kind == LaidOutBoxKind.tableCell)
                (frame.x, frame.width),
        ];
        final before = positions(document);
        expect(controller.joinTable(lower, previous: true), isTrue);
        final joined = _tables(document).single;
        final narrow = joined.rows.last;
        expect(narrow.cells, hasLength(1));
        expect(narrow.cells.single.width, 100);
        expect(narrow.gridBefore + narrow.gridAfter, greaterThan(0));
        expect(_values(joined), ['Wide', 'Narrow']);
        expect(positions(document), before);
        final docx = controller.saveBytes();
        final odt = OdtDocumentWriter.writeBytes(document);
        for (final reopened in [
          WordDeserializer().readBytes(docx),
          await OdtDocumentReader.readBytes(odt),
        ]) {
          final saved = _tables(reopened).single.rows.last;
          expect(saved.cells, hasLength(1));
          expect(
            (saved.gridBefore, saved.gridAfter),
            (narrow.gridBefore, narrow.gridAfter),
          );
          final restored = positions(reopened);
          expect(restored, hasLength(before.length));
          for (final (index, (x, width)) in restored.indexed) {
            expect(x, closeTo(before[index].$1, 0.05));
            expect(width, closeTo(before[index].$2, 0.05));
          }
        }

        if (Platform.environment['CRISP_WRITER_TABLE_STRUCTURE_FIXTURE']
            case final path?
            when alignment == WmlJustification.center && !rtl) {
          File('$path-unequal-join.docx').writeAsBytesSync(docx);
          File('$path-unequal-join.odt').writeAsBytesSync(odt);
        }

        expect(controller.splitTable(joined, 1), isTrue);
        expect(positions(document), before);
        final split = _tables(document);
        expect(controller.joinTable(split.last, previous: true), isTrue);
        expect(_values(_tables(document).single), ['Wide', 'Narrow']);
        controller.undo();
        controller.undo();
        controller.undo();
        expect(_tables(document), [upper, lower]);
        expect(lower.rows.single.gridBefore, 0);
        expect(lower.rows.single.gridAfter, 0);
        expect(positions(document), before);
      },
    );
  }

  test(
    'percentage joins preserve responsive positions after import and resize',
    () async {
      WmlTable responsiveRow(String label, double percent, double width) {
        final table = _table(['${label}Left'], width: width);
        table.grid.add(width);
        table.rows.single.cells.add(
          _table(['${label}Right'], width: width).rows.single.cells.single,
        );
        table.properties
          ..preferredWidthPercent = percent
          ..alignment = WmlJustification.center;
        return table;
      }

      final narrow = responsiveRow('Narrow', 40, 50);
      final wide = responsiveRow('Wide', 80, 90);
      final source = WmlDocument(
        sections: [
          WmlSection(blocks: [narrow, WmlParagraph(), wide]),
        ],
      );
      final sourceDocx = WordSerializer().writeBytes(source);
      final document = WordDeserializer().readBytes(sourceDocx);
      final originals = _tables(document);
      final controller = WordEditorController(document: document);
      addTearDown(controller.dispose);

      List<(double, double)> positions(WmlDocument doc, double pageWidth) {
        final section = doc.sections.single;
        section.pageSize = WmlPageSize(
          width: pageWidth,
          height: section.pageSize.height,
        );
        return [
          for (final page in WordLayoutEngine(font: null).layout(doc).pages)
            for (final frame in page.frames)
              if (frame.kind == LaidOutBoxKind.tableCell)
                (frame.x, frame.width),
        ];
      }

      final pageWidth = document.sections.single.pageSize.width;
      const broadPageWidth = 900.0;
      final expected = [
        positions(document, pageWidth),
        positions(document, broadPageWidth),
      ];
      positions(document, pageWidth);
      expect(controller.joinTable(originals.last, previous: true), isTrue);
      final joined = _tables(document).single;
      expect(joined.properties.preferredWidthPercent, 80);
      expect(joined.rows.first.gridBefore, 1);
      expect(joined.rows.first.gridAfter, 1);
      final docx = controller.saveBytes();
      final odt = OdtDocumentWriter.writeBytes(document);
      for (final copy in [
        document,
        WordDeserializer().readBytes(docx),
        await OdtDocumentReader.readBytes(odt),
      ]) {
        expect(_tables(copy).single.properties.preferredWidthPercent, 80);
        for (final (index, width) in [pageWidth, broadPageWidth].indexed) {
          final actual = positions(copy, width);
          expect(actual, hasLength(expected[index].length));
          for (final (cell, (x, width)) in actual.indexed) {
            expect(x, closeTo(expected[index][cell].$1, 0.05));
            expect(width, closeTo(expected[index][cell].$2, 0.05));
          }
        }
      }
      controller.undo();
      expect(_tables(document), originals);
      expect(originals.first.rows.single.gridBefore, 0);
      expect(originals.first.rows.single.gridAfter, 0);
      expect(originals.first.properties.preferredWidthPercent, 40);
      expect(originals.first.rows.single.cells.map((cell) => cell.width), [
        50,
        50,
      ]);

      if (Platform.environment['CRISP_WRITER_TABLE_STRUCTURE_FIXTURE']
          case final path?) {
        File('$path-responsive-before.docx').writeAsBytesSync(sourceDocx);
        File(
          '$path-responsive-before.odt',
        ).writeAsBytesSync(OdtDocumentWriter.writeBytes(source));
        File('$path-responsive-join.docx').writeAsBytesSync(docx);
        File('$path-responsive-join.odt').writeAsBytesSync(odt);
      }
    },
  );

  test(
    'row edits on a joined table preserve narrower rows and history',
    () async {
      final wide = _table(['Wide'], width: 180);
      final narrow = _table(['Narrow', 'Last'], width: 100);
      for (final table in [wide, narrow]) {
        table.properties.alignment = WmlJustification.center;
      }
      final controller = WordEditorController(
        document: WmlDocument(
          sections: [
            WmlSection(blocks: [wide, WmlParagraph(), narrow]),
          ],
        ),
      );
      addTearDown(controller.dispose);
      expect(controller.joinTable(narrow, previous: true), isTrue);
      final joined = _tables(controller.document).single;
      final original = List<WmlTableRow>.of(joined.rows);
      controller.insertTableRow(after: false, table: joined, row: 1);
      final added = joined.rows[1];
      expect(joined.rows, [original.first, added, ...original.skip(1)]);
      expect((added.gridBefore, added.gridAfter), (1, 1));
      expect(added.cells.single.width, 100);
      expect(controller.tableAtCaret?.row, 1);
      controller.insertText('Inserted');
      expect(_values(joined), ['Wide', 'Inserted', 'Narrow', 'Last']);

      controller.selectTableBand(joined, column: false, from: 3, to: 2);
      controller.deleteSelectedTableBand();
      expect(_values(joined), ['Wide', 'Inserted']);
      controller.undo();
      expect(joined.rows, [original.first, added, ...original.skip(1)]);
      controller.redo();
      expect(joined.rows, [original.first, added]);
      final docx = controller.saveBytes();
      final odt = OdtDocumentWriter.writeBytes(controller.document);
      for (final reopened in [
        WordDeserializer().readBytes(docx),
        await OdtDocumentReader.readBytes(odt),
      ]) {
        final table = _tables(reopened).single;
        expect(_values(table), ['Wide', 'Inserted']);
        expect(table.grid, [40, 100, 40]);
        expect((table.rows.last.gridBefore, table.rows.last.gridAfter), (1, 1));
      }
      if (Platform.environment['CRISP_WRITER_TABLE_STRUCTURE_FIXTURE']
          case final path?) {
        File('$path-omitted-row-edit.docx').writeAsBytesSync(docx);
        File('$path-omitted-row-edit.odt').writeAsBytesSync(odt);
      }
      controller.undo();
      controller.undo();
      controller.undo();
      expect(joined.rows, original);
      final finalParagraph = original.last.cells.single.blocks.single;
      controller.caret.paragraphIndex = controller.document.paragraphs
          .toList()
          .indexOf(finalParagraph as WmlParagraph);
      expect(controller.moveTableCell(forward: true), isTrue);
      expect((joined.rows.last.gridBefore, joined.rows.last.gridAfter), (1, 1));
      expect(controller.tableAtCaret?.row, 3);
      controller.undo();
      expect(joined.rows, original);
    },
  );

  test(
    'column edits resolve joined rows by logical grid and undo atomically',
    () async {
      final wide = _table(['Wide'], width: 180);
      final narrow = _table(['Narrow'], width: 100);
      for (final table in [wide, narrow]) {
        table.properties.alignment = WmlJustification.center;
      }
      final controller = WordEditorController(
        document: WmlDocument(
          sections: [
            WmlSection(blocks: [wide, WmlParagraph(), narrow]),
          ],
        ),
      );
      addTearDown(controller.dispose);
      expect(controller.joinTable(narrow, previous: true), isTrue);
      final joined = _tables(controller.document).single;
      final original = joined.rows.last.cells.single;
      expect(
        controller.canDeleteTableColumn(table: joined, row: 1, col: 0),
        isFalse,
      );
      expect(joined.grid, [40, 100, 40]);
      controller.insertTableColumn(after: false, table: joined, row: 1, col: 0);
      expect(joined.grid, [40, 100, 100, 40]);
      expect(joined.rows.first.cells.single.gridSpan, 4);
      expect(joined.rows.last.cells.last, same(original));
      expect(
        (controller.tableAtCaret?.row, controller.tableAtCaret?.col),
        (1, 0),
      );
      controller.insertText('Inserted');
      expect(_values(joined), ['Wide', 'Inserted', 'Narrow']);

      final docx = controller.saveBytes();
      final odt = OdtDocumentWriter.writeBytes(controller.document);
      for (final reopened in [
        WordDeserializer().readBytes(docx),
        await OdtDocumentReader.readBytes(odt),
      ]) {
        final table = _tables(reopened).single;
        expect(_values(table), ['Wide', 'Inserted', 'Narrow']);
        expect(table.grid, [40, 100, 100, 40]);
        expect((table.rows.last.gridBefore, table.rows.last.gridAfter), (1, 1));
      }
      if (Platform.environment['CRISP_WRITER_TABLE_STRUCTURE_FIXTURE']
          case final path?) {
        File('$path-omitted-column-edit.docx').writeAsBytesSync(docx);
        File('$path-omitted-column-edit.odt').writeAsBytesSync(odt);
      }

      controller.selectTableBand(joined, column: true, from: 1, to: 1);
      expect(controller.selectedTableBand?.from, 1);
      controller.deleteSelectedTableBand();
      expect(joined.grid, [40, 100, 40]);
      expect(_values(joined), ['Wide', 'Narrow']);
      expect(joined.rows.last.cells.single, same(original));
      controller.undo();
      expect(_values(joined), ['Wide', 'Inserted', 'Narrow']);
      controller.redo();
      expect(_values(joined), ['Wide', 'Narrow']);
    },
  );

  test('unequal join rejects when the larger grid would scale to the page', () {
    final wide = _table(['Wide'], width: 550);
    final narrow = _table(['Narrow'], width: 300);
    final document = WmlDocument(
      sections: [
        WmlSection(blocks: [wide, WmlParagraph(), narrow]),
      ],
    );
    final controller = WordEditorController(document: document);
    addTearDown(controller.dispose);
    expect(WordTable.canJoin(wide, narrow), isTrue);
    expect(controller.canJoinTable(wide, previous: false), isFalse);
    expect(controller.joinTable(wide, previous: false), isFalse);
    expect(_tables(document), [wide, narrow]);
  });

  test('joining protects meaningful separators and incompatible tables', () {
    final upper = _table(['Upper']);
    final lower = _table(['Lower'], width: 149);
    final gap = WmlParagraph(
      properties: WmlParagraphProps(pageBreakBefore: true),
    );
    final section = WmlSection(blocks: [upper, gap, lower]);
    final document = WmlDocument(sections: [section]);
    final controller = WordEditorController(document: document);
    addTearDown(controller.dispose);
    expect(controller.joinTable(upper, previous: false), isFalse);
    lower.grid[0] = 150;
    expect(controller.joinTable(upper, previous: false), isFalse);
    gap.properties.pageBreakBefore = false;
    gap.inlines.add(WmlBookmarkBoundary(id: '12', isStart: true, name: 'Keep'));
    expect(controller.joinTable(upper, previous: false), isFalse);
    gap.inlines.clear();
    gap.inlines.add(WmlRun(text: ' '));
    expect(controller.joinTable(upper, previous: false), isFalse);
    gap.inlines.clear();
    expect(controller.canJoinTable(upper, previous: false), isTrue);
    document.trackRevisions = true;
    expect(controller.joinTable(upper, previous: false), isFalse);
    expect(section.blocks, [upper, gap, lower]);
    expect(controller.canUndo, isFalse);
    document.trackRevisions = false;
    section.blocks.remove(gap);
    expect(controller.joinTable(lower, previous: true), isTrue);
    expect(_values(_tables(document).single), ['Upper', 'Lower']);
  });

  test('saved split stays separate and can be joined after reopening', () {
    final original = _table(['Stock', 'Apples', 'Pears', 'Plums']);
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(blocks: [original]),
        ],
      ),
    );
    addTearDown(controller.dispose);
    expect(controller.splitTable(original, 2), isTrue);
    final splitBytes = controller.saveBytes();
    final reopened = WordEditorController.fromBytes(splitBytes);
    addTearDown(reopened.dispose);
    final split = _tables(reopened.document);
    expect(split.map(_values), [
      ['Stock', 'Apples'],
      ['Pears', 'Plums'],
    ]);
    expect(reopened.document.sections.single.blocks[1], isA<WmlParagraph>());
    expect(reopened.joinTable(split.first, previous: false), isTrue);
    final joinedBytes = reopened.saveBytes();
    final joined = _tables(WordDeserializer().readBytes(joinedBytes)).single;
    expect(_values(joined), ['Stock', 'Apples', 'Pears', 'Plums']);
    expect(joined.grid, [150]);
    expect(WordTable.headerRowCount(joined), 1);
    final heading = joined.rows.first.cells.first.blocks.single as WmlParagraph;
    expect((heading.inlines.first as WmlRun).properties.bold, isTrue);
    if (Platform.environment['CRISP_WRITER_TABLE_STRUCTURE_FIXTURE']
        case final path?) {
      File('$path-split.docx').writeAsBytesSync(splitBytes);
      File('$path-joined.docx').writeAsBytesSync(joinedBytes);
    }
  });

  testWidgets('cell context menu splits at the clicked row and rejoins', (
    tester,
  ) async {
    final controller = WordEditorController(
      config: const OfficeSurfaceConfig(showRulers: false),
      document: WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              _table(['Heading', 'First', 'Second', 'Third']),
            ],
          ),
        ],
      ),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QudsWordEditor(
            controller: controller,
            enableLiveProofing: false,
          ),
        ),
      ),
    );
    await _frames(tester);

    await _openCell(tester, controller, _tables(controller.document).single, 2);
    await tester.tap(find.text('Split Table'));
    await _frames(tester);
    expect(find.text('No added heading'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Split'));
    await _frames(tester);
    final split = _tables(controller.document);
    expect(split.map(_values), [
      ['Heading', 'First'],
      ['Second', 'Third'],
    ]);
    await _openCell(tester, controller, split.last, 0);
    await tester.tap(find.text('Join with Previous Table'));
    await _frames(tester);
    expect(_values(_tables(controller.document).single), [
      'Heading',
      'First',
      'Second',
      'Third',
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('cell menu inserts and deletes a row on an omitted grid', (
    tester,
  ) async {
    final wide = _table(['Wide'], width: 180);
    final narrow = _table(['Narrow'], width: 100);
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(blocks: [wide, WmlParagraph(), narrow]),
        ],
      ),
    );
    addTearDown(controller.dispose);
    expect(controller.joinTable(narrow, previous: true), isTrue);
    final table = _tables(controller.document).single;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QudsWordEditor(
            controller: controller,
            enableLiveProofing: false,
          ),
        ),
      ),
    );
    await _frames(tester);
    await _openCell(tester, controller, table, 1);
    await tester.tap(find.text('Insert row above'));
    await _frames(tester);
    expect(_values(table), ['Wide', '', 'Narrow']);
    expect(table.rows[1].gridAfter, greaterThan(0));

    await _openCell(tester, controller, table, 1);
    final deleteRow = find.text('Delete row');
    final menuCenter = tester.getCenter(
      find.byKey(const Key('office-context-menu')),
    );
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: menuCenter,
        scrollDelta: Offset(0, tester.getCenter(deleteRow).dy - menuCenter.dy),
      ),
    );
    await _frames(tester);
    await tester.tap(deleteRow);
    await _frames(tester);
    expect(_values(table), ['Wide', 'Narrow']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  for (final rtl in [false, true]) {
    testWidgets('gutter selects an entirely omitted grid column (RTL=$rtl)', (
      tester,
    ) async {
      final table = _table(['Narrow'], width: 100);
      table.grid
        ..insert(0, 40)
        ..add(40);
      table.rows.single
        ..gridBefore = 1
        ..gridAfter = 1;
      table.properties.rightToLeft = rtl;
      final controller = WordEditorController(
        document: WmlDocument(
          sections: [
            WmlSection(blocks: [table]),
          ],
        ),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: QudsWordEditor(
              controller: controller,
              enableLiveProofing: false,
            ),
          ),
        ),
      );
      await _frames(tester);
      final canvas = tester.renderObject<RenderWordCanvas>(
        find.byType(WordCanvas),
      );
      final frame = controller.documentLaidOut.pages.first.frames.firstWhere(
        (frame) =>
            identical(frame.table, table) &&
            frame.kind == LaidOutBoxKind.tableCell,
      );
      final point = Offset(
        rtl ? frame.tableGridLeft - 20 : frame.tableGridRight + 20,
        frame.y - 12,
      );
      final gesture = await tester.startGesture(
        canvas.localToGlobal(canvas.windowForPagePoint(0, point)),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.up();
      await _frames(tester);
      expect(controller.selectedTableBand?.column, isTrue);
      expect(controller.selectedTableBand?.from, 2);
      controller.deleteSelectedTableBand();
      expect(table.grid, [40, 100]);
      expect(
        (table.rows.single.gridBefore, table.rows.single.gridAfter),
        (1, 0),
      );
      expect(_values(table), ['Narrow']);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
