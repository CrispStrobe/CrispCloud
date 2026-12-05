import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

WmlTable _table(WordEditorController controller) =>
    controller.document.sections.first.blocks.whereType<WmlTable>().single;

Future<void> _show(
  WidgetTester tester,
  Future<void> Function(BuildContext) open,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => open(context),
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

Future<void> _editorFrames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

void main() {
  setUpAll(OfficeHostFonts.ensureRegistered);

  testWidgets('Table Layout can turn off a native Word keep chain and undo', (
    tester,
  ) async {
    final controller = WordEditorController()
      ..insertTable(rows: 3, columns: 2, focusFirstCell: true);
    addTearDown(controller.dispose);
    final table = _table(controller);
    for (final (index, row) in table.rows.indexed) {
      row.cantSplit = true;
      if (index < 2) {
        for (final paragraph in WordTree.paragraphs(
          row.cells.expand((cell) => cell.blocks),
        )) {
          paragraph.properties.keepWithNext = true;
        }
      }
    }
    expect(table.properties.keepTogether, isFalse);
    expect(WordTable.keepsTogether(table), isTrue);
    await _show(
      tester,
      (context) => showWordTableLayoutDialog(context, controller, table),
    );
    final checkbox = find.widgetWithText(
      CheckboxListTile,
      'Keep table together',
    );
    expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
    await tester.ensureVisible(checkbox);
    await tester.tap(checkbox);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(WordTable.keepsTogether(table), isFalse);
    expect(table.rows.map((row) => row.cantSplit), everyElement(isTrue));
    controller.undo();
    expect(WordTable.keepsTogether(table), isTrue);
    controller.redo();
    expect(WordTable.keepsTogether(table), isFalse);
  });

  testWidgets('Table Layout keeps the table together and restores it on undo', (
    tester,
  ) async {
    final controller = WordEditorController()
      ..insertTable(rows: 3, columns: 2, focusFirstCell: true);
    addTearDown(controller.dispose);
    final table = _table(controller);
    await _show(
      tester,
      (context) => showWordTableLayoutDialog(context, controller, table),
    );
    final setting = find.text('Keep table together');
    await tester.ensureVisible(setting);
    await tester.tap(setting);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(table.properties.keepTogether, isTrue);
    expect(table.rows.map((row) => row.cantSplit), everyElement(isFalse));
    controller.undo();
    expect(table.properties.keepTogether, isFalse);
    controller.redo();
    expect(table.properties.keepTogether, isTrue);
    final reopened = WordEditorController()..loadBytes(controller.saveBytes());
    addTearDown(reopened.dispose);
    expect(_table(reopened).properties.keepTogether, isTrue);
  });

  testWidgets(
    'Cell Layout formats a reverse rectangle and preserves mixed properties',
    (tester) async {
      WmlParagraph textOf(WmlTableCell cell) =>
          cell.blocks.first as WmlParagraph;
      final controller = WordEditorController()
        ..insertTable(
          rows: 3,
          columns: 3,
          focusFirstCell: true,
          cellText: (row, column) => '${'ABC'[column]}${row + 1}',
        );
      addTearDown(controller.dispose);
      final table = _table(controller);
      final first = table.rows.first.cells.first
        ..fillColor = 'FFEEDD'
        ..padding = (top: 2, left: 7, bottom: null, right: null)
        ..noWrap = true
        ..borderLeft = false
        ..borders = {WmlCellEdge.left: const WmlCellBorder(style: 'none')};
      final second = table.rows[1].cells[1]
        ..padding = (top: 3, left: 9, bottom: null, right: null);
      final outside = table.rows[1].cells.last..fillColor = 'F0EEDD';
      final paras = controller.document.paragraphs.toList();
      controller.caret
        ..selectionAnchorParagraph = paras.indexOf(
          textOf(table.rows.last.cells[1]),
        )
        ..selectionAnchor = 2
        ..paragraphIndex = paras.indexOf(textOf(first))
        ..logicalIndex = 0;
      expect(controller.tableCellLayoutTargets(table, row: 1, column: 2), [
        outside,
      ]);

      Future<void> open() => _show(
        tester,
        (context) => showWordTableLayoutDialog(
          context,
          controller,
          table,
          rowIndex: 0,
          columnIndex: 0,
          cellLayout: true,
        ),
      );

      final revision = controller.contentRevision;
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
      await _editorFrames(tester);
      final canvas = tester.renderObject<RenderWordCanvas>(
        find.byType(WordCanvas),
      );
      final frame = controller.documentLaidOut.pages.first.frames.firstWhere(
        (frame) =>
            identical(frame.table, table) &&
            frame.tableRow == 1 &&
            frame.tableCol == 1 &&
            frame.kind == LaidOutBoxKind.tableCell,
      );
      final gesture = await tester.startGesture(
        canvas.localToGlobal(
          canvas.windowForPagePoint(0, Offset(frame.x + 10, frame.y + 8)),
        ),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await gesture.up();
      await _editorFrames(tester);
      await tester.tap(find.text('Cell Layout…'));
      await _editorFrames(tester);
      expect(find.text('Cell Layout · 6 cells'), findsOneWidget);
      await tester.tap(find.text('Apply'));
      await _editorFrames(tester);
      expect(find.text('Cell Layout · 6 cells'), findsNothing);
      expect(controller.contentRevision, revision);

      await open();
      final alignment = find.widgetWithText(
        DropdownButtonFormField<WmlJustification>,
        'Cell text alignment',
      );
      await tester.ensureVisible(alignment);
      await tester.tap(alignment);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Center').last);
      await tester.pumpAndSettle();
      final topPadding = find.widgetWithText(TextFormField, 'Top');
      await tester.ensureVisible(topPadding);
      await tester.enterText(topPadding, '8');
      final background = find.widgetWithText(TextFormField, 'Cell background');
      await tester.ensureVisible(background);
      await tester.enterText(background, '228844');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      List<String?> fills(WmlTable value) => [
        for (final row in value.rows)
          for (final cell in row.cells) cell.directFillColor,
      ];
      const expected = [
        '228844',
        '228844',
        null,
        '228844',
        '228844',
        'F0EEDD',
        '228844',
        '228844',
        null,
      ];
      expect(fills(table), expected);
      expect(first.noWrap, isTrue);
      expect(first.borderLeft, isFalse);
      expect(first.borders[WmlCellEdge.left]?.style, 'none');
      expect(second.noWrap, isNull);
      expect((first.padding?.top, first.padding?.left), (8, 7));
      expect((second.padding?.top, second.padding?.left), (8, 9));
      expect(textOf(first).properties.justification, WmlJustification.center);
      expect(textOf(first).properties.explicitJustification, isTrue);
      expect(textOf(outside).properties.explicitJustification, isFalse);
      controller.undo();
      expect(table.rows.first.cells.first, same(first));
      expect(first.directFillColor, 'FFEEDD');
      expect(second.directFillColor, isNull);
      expect(first.padding?.top, 2);
      expect(textOf(first).properties.explicitJustification, isFalse);
      controller.redo();
      expect(fills(table), expected);
      expect(textOf(first).properties.justification, WmlJustification.center);
      expect(textOf(first).properties.explicitJustification, isTrue);

      final docx = controller.saveBytes();
      final odt = OdtDocumentWriter.writeBytes(controller.document);
      final reopenedOdt = await tester.runAsync(
        () => OdtDocumentReader.readBytes(odt),
      );
      for (final reopened in [
        WordDeserializer().readBytes(docx),
        reopenedOdt!,
      ]) {
        final saved = reopened.sections.single.blocks
            .whereType<WmlTable>()
            .single;
        expect(fills(saved), expected);
        expect(saved.rows.first.cells.first.padding?.top, 8);
        expect(
          textOf(saved.rows.first.cells.first).properties.justification,
          WmlJustification.center,
        );
      }
      if (Platform.environment['CRISP_WRITER_CELL_LAYOUT_FIXTURE']
          case final path?) {
        File('$path.docx').writeAsBytesSync(docx);
        File('$path.odt').writeAsBytesSync(odt);
      }
    },
  );

  test(
    'Cell appearance edits a merged owner on a table with omitted spots',
    () {
      final owner = WordTable.emptyCell()
        ..gridSpan = 2
        ..vMerge = WmlVMerge.restart;
      final tail = WordTable.emptyCell()
        ..gridSpan = 2
        ..vMerge = WmlVMerge.cont;
      final table = WmlTable(
        grid: [40, 60, 60],
        rows: [
          for (final cell in [owner, tail])
            WmlTableRow(gridBefore: 1, cells: [cell]),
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
      final targets = controller.tableCellLayoutTargets(
        table,
        row: 1,
        column: 0,
      );
      expect(targets, [owner]);
      controller.applyTableCellAppearance(
        table,
        targets,
        updateAppearance: (cell) => cell.fillColor = '228844',
      );
      expect(owner.directFillColor, '228844');
      expect(tail.directFillColor, isNull);
      controller.undo();
      expect(owner.directFillColor, isNull);
      expect(table.rows.last.gridBefore, 1);
      expect(table.rows.last.cells.single.vMerge, WmlVMerge.cont);
    },
  );

  testWidgets(
    'Table Layout shows native insets and can replace them with 4 pt',
    (tester) async {
      final package = OpcPackage.create(OpcPackageKind.word);
      package
          .getPart('/word/document.xml')!
          .writeText(
            '<w:document xmlns:w="${OfficeNamespaces.w}"><w:body>'
            '<w:tbl><w:tblGrid><w:gridCol w:w="3000"/></w:tblGrid>'
            '<w:tr><w:tc><w:p><w:r><w:t>Cell</w:t></w:r></w:p></w:tc></w:tr>'
            '</w:tbl></w:body></w:document>',
          );
      final controller = WordEditorController(
        document: WordDeserializer().read(package),
      );
      addTearDown(controller.dispose);

      (double, double, double, double) insets(WmlTable table) {
        final i = table.properties.cellInsets;
        return (i.left, i.top, i.right, i.bottom);
      }

      Future<void> open() => _show(
        tester,
        (context) =>
            showWordTableLayoutDialog(context, controller, _table(controller)),
      );

      Future<void> apply() async {
        final button = find.text('Apply');
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      await open();
      final field = find.widgetWithText(TextFormField, 'Cell padding (pt)');
      await tester.ensureVisible(field);
      expect(tester.widget<TextFormField>(field).initialValue, isEmpty);
      expect(
        find.text('Left 5.75 · Right 5.75 · Top 0.0 · Bottom 0.0'),
        findsOneWidget,
      );
      await apply();
      expect(insets(_table(controller)), (5.75, 0, 5.75, 0));

      await open();
      await tester.ensureVisible(field);
      await tester.enterText(field, '4');
      await apply();
      expect(insets(_table(controller)), (4, 4, 4, 4));
      final saved = WordDeserializer().readBytes(controller.saveBytes());
      expect(
        insets(saved.sections.single.blocks.whereType<WmlTable>().single),
        (4, 4, 4, 4),
      );
      controller.undo();
      expect(insets(_table(controller)), (5.75, 0, 5.75, 0));
    },
  );

  testWidgets('Table Layout repeats source rows and edits through a copy', (
    tester,
  ) async {
    final header = WmlParagraph(inlines: [WmlRun(text: 'Heading')]);
    final table = WmlTable(
      grid: [150],
      rows: [
        WmlTableRow(
          height: 30,
          cells: [
            WmlTableCell(blocks: [header]),
          ],
        ),
        for (var i = 0; i < 8; i++)
          WmlTableRow(
            height: 30,
            cantSplit: true,
            cells: [
              WmlTableCell(
                blocks: [
                  WmlParagraph(inlines: [WmlRun(text: 'Item $i')]),
                ],
              ),
            ],
          ),
      ],
    );
    final controller = WordEditorController(
      config: const OfficeSurfaceConfig(showRulers: false),
      document: WmlDocument(
        sections: [
          WmlSection(
            pageSize: const WmlPageSize(width: 240, height: 144),
            margins: const WmlPageMargins(
              top: 12,
              bottom: 12,
              left: 24,
              right: 24,
            ),
            blocks: [table],
          ),
        ],
      ),
    );
    addTearDown(controller.dispose);
    await _show(
      tester,
      (context) => showWordTableLayoutDialog(context, controller, table),
    );
    final rows = find.widgetWithText(TextFormField, 'Repeating header rows');
    await tester.enterText(rows, '1');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(WordTable.headerRowCount(table), 1);
    controller.undo();
    expect(WordTable.headerRowCount(table), 0);
    controller.redo();
    expect(WordTable.headerRowCount(table), 1);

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
    await _editorFrames(tester);
    final canvas = tester.renderObject<RenderWordCanvas>(
      find.byType(WordCanvas),
    );
    final copy = controller.documentLaidOut.pages[1].lines.first;
    expect(copy.isRepeatedTableHeader, isTrue);
    await tester.tapAt(
      canvas.localToGlobal(
        canvas.windowForPagePoint(
          1,
          Offset(copy.x + 5, copy.y + copy.height / 2),
        ),
      ),
    );
    await _editorFrames(tester);
    expect(controller.tableAtCaret?.row, 0);
    controller.insertText('X');
    expect(header.text, contains('X'));
    expect(controller.documentLaidOut.pages[1].lines.first.text, header.text);
    final reopened = WordDeserializer().readBytes(controller.saveBytes());
    final saved = reopened.sections.single.blocks.whereType<WmlTable>().single;
    expect(WordTable.headerRowCount(saved), 1);
    expect(
      (saved.rows.first.cells.first.blocks.single as WmlParagraph).text,
      header.text,
    );
    final pages = controller.documentLaidOut.pages;
    final before = pages.first.lines.last.paragraphIndex;
    final after = pages[1].lines
        .firstWhere((line) => !line.isRepeatedTableHeader)
        .paragraphIndex;
    controller.caret
      ..paragraphIndex = before
      ..logicalIndex = 0
      ..collapseSelection();
    controller.moveCaretLine(1);
    expect(controller.caret.paragraphIndex, after);
    controller.moveCaretLine(-1);
    expect(controller.caret.paragraphIndex, before);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'table properties author relative width and accessibility metadata',
    (tester) async {
      final controller = WordEditorController(
        config: const OfficeSurfaceConfig(showRulers: false),
      )..insertTable(rows: 2, columns: 2, focusFirstCell: true);
      addTearDown(controller.dispose);
      final table = _table(controller);
      await _show(
        tester,
        (context) => showWordTableLayoutDialog(context, controller, table),
      );
      for (final (label, value) in [
        ('Relative width (%)', '55,5'),
        ('Leading indent (pt)', '15,5'),
        ('Cell spacing (pt)', '12,5'),
        ('Table title', 'Sales & service'),
        ('Table description', 'Monthly quantities'),
      ]) {
        final field = find.widgetWithText(TextFormField, label);
        await tester.ensureVisible(field);
        await tester.enterText(field, value);
      }
      await tester.tap(find.text('Apply'));
      await _editorFrames(tester);

      expect(table.properties.preferredWidthPercent, 55.5);
      expect(table.properties.leadingIndent, 15.5);
      expect(table.properties.cellSpacingTwips, 125);
      expect(table.properties.title, 'Sales & service');
      expect(table.properties.description, 'Monthly quantities');
      controller.selectTable(table);
      expect(
        controller.semanticsLabel,
        contains('Sales & service, Monthly quantities'),
      );
      controller.undo();
      expect(table.properties.title, isNull);
      expect(table.properties.preferredWidthPercent, isNull);
      expect(table.properties.leadingIndent, isNull);
      expect(table.properties.cellSpacingTwips, isNull);
      controller.redo();
      final reopened = WordDeserializer().readBytes(controller.saveBytes());
      final saved = reopened.sections.single.blocks
          .whereType<WmlTable>()
          .single;
      expect(saved.properties.title, 'Sales & service');
      expect(saved.properties.cellSpacingTwips, 125);
      expect(saved.properties.description, 'Monthly quantities');
      expect(saved.properties.preferredWidthPercent, 55.5);
      expect(saved.properties.leadingIndent, 15.5);

      final widths = controller.displayedTableGridWidths(table);
      expect(
        widths.reduce((a, b) => a + b),
        closeTo(controller.sectionAtCaret.columnWidth * 0.555, 0.01),
      );
      controller.beginTableResize(table);
      controller.previewTableColumnWidth(table, 0, widths[0] - 10);
      controller.commitTableResize(table);
      expect(table.properties.preferredWidthPercent, isNull);
      expect(table.grid[1], widths[1]);
      controller.undo();
      expect(table.properties.preferredWidthPercent, 55.5);
    },
  );

  test('editing a bookmarked formula preserves endpoints and dependents', () {
    final start = WmlBookmarkBoundary(
      id: '1',
      isStart: true,
      name: 'Source_Table',
    );
    final end = WmlBookmarkBoundary(id: '1', isStart: false);
    final sourceParagraph = WmlParagraph(
      inlines: [
        start,
        WmlRun(text: '2', fieldInstruction: '=2'),
        end,
      ],
    );
    final result = WmlParagraph(
      inlines: [WmlRun(text: '4', fieldInstruction: '=Source_Table R1C1*2')],
    );
    WmlTable tableFor(WmlParagraph paragraph) => WmlTable(
      grid: [80],
      rows: [
        WmlTableRow(
          cells: [
            WmlTableCell(blocks: [paragraph]),
          ],
        ),
      ],
    );
    final source = tableFor(sourceParagraph);
    final destination = tableFor(result);
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(blocks: [source, destination]),
        ],
      ),
    );
    addTearDown(controller.dispose);

    void expectEndpoints() {
      expect(
        sourceParagraph.inlines.whereType<WmlBookmarkBoundary>().map(
          (endpoint) => (endpoint.id, endpoint.isStart, endpoint.name),
        ),
        [(start.id, true, start.name), (end.id, false, end.name)],
      );
    }

    expect(controller.setTableFormula(source, 0, 0, '=5'), isTrue);
    expectEndpoints();
    controller.recalculateTableFormulas();
    expect(result.text, '10');
    controller.undo();
    expectEndpoints();
    controller.recalculateTableFormulas();
    expect(result.text, '4');
    controller.redo();
    expectEndpoints();
    controller.recalculateTableFormulas();
    expect(result.text, '10');
    final reopened = WordDeserializer().readBytes(controller.saveBytes());
    final tables = reopened.sections.single.blocks
        .whereType<WmlTable>()
        .toList();
    expect(
      WordBookmarks.formulaTables(reopened)['SOURCE_TABLE'],
      same(tables.first),
    );
    expect(
      WordTableFormulas.field(tables.last.rows.single.cells.single)?.text,
      '10',
    );
  });

  testWidgets('formula dialog builds numbered row and column totals', (
    tester,
  ) async {
    final controller = WordEditorController()
      ..insertTable(
        rows: 3,
        columns: 3,
        cellText: (row, column) => [
          ['1', '2', '3'],
          ['4', '', '6'],
          ['7', '8', '9'],
        ][row][column],
      );
    addTearDown(controller.dispose);
    controller.document.fieldNumberSeparators = (decimal: ',', list: ';');
    final table = _table(controller);
    await _show(
      tester,
      (context) => showWordTableFormulaDialog(context, controller, table, 1, 1),
    );
    final input = find.widgetWithText(TextFormField, 'Formula');
    final index = find.widgetWithText(TextField, 'Row or column');
    await tester.enterText(input, r'=0 \# "0,00"');
    await tester.enterText(index, '4');
    await tester.tap(find.text('Sum row'));
    await tester.pumpAndSettle();
    expect(
      find.text('Choose a row or column with at least one other cell.'),
      findsOneWidget,
    );
    await tester.enterText(index, '2');
    await tester.tap(find.text('Sum column'));
    await tester.pumpAndSettle();
    expect(find.text(r'=SUM(R1C2;R3C2) \# "0,00"'), findsOneWidget);
    await tester.tap(find.text('Sum row'));
    await tester.pumpAndSettle();
    const code = r'=SUM(R2C1;R2C3) \# "0,00"';
    expect(find.text(code), findsOneWidget);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    final reopened = WordDeserializer().readBytes(controller.saveBytes());
    final saved = reopened.sections.single.blocks.whereType<WmlTable>().single;
    final field = WordTableFormulas.field(saved.rows[1].cells[1]);
    expect(field?.fieldInstruction, code);
    expect(field?.text, '10,00');
  });

  testWidgets('formula dialog resolves named bookmark and RnCn inputs', (
    tester,
  ) async {
    final rate = WmlRun(text: '3');
    final source = WmlParagraph(
      inlines: [
        WmlRun(text: 'Rate '),
        WmlBookmarkBoundary(id: '1', isStart: true, name: 'Tax_Rate'),
        rate,
        WmlBookmarkBoundary(id: '1', isStart: false),
      ],
    );
    final first = WmlParagraph(inlines: [WmlRun(text: '6')]);
    final result = WmlParagraph(inlines: [WmlRun()]);
    final table = WmlTable(
      grid: [75, 75],
      rows: [
        WmlTableRow(
          cells: [
            WmlTableCell(blocks: [first]),
            WmlTableCell(blocks: [result]),
          ],
        ),
      ],
    );
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(blocks: [source, table]),
        ],
      ),
    );
    addTearDown(controller.dispose);

    await _show(
      tester,
      (context) => showWordTableFormulaDialog(context, controller, table, 0, 1),
    );
    const code = '=IF(DEFINED(tax_rate),R1C1*Tax_Rate,0)';
    await tester.enterText(find.widgetWithText(TextFormField, 'Formula'), code);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(result.text, '18');
    rate.text = '4';
    controller.recalculateTableFormulas();
    expect(result.text, '24');
    final reopened = WordDeserializer().readBytes(controller.saveBytes());
    final saved = reopened.sections.single.blocks.whereType<WmlTable>().single;
    expect(
      WordTableFormulas.field(saved.rows.single.cells.last)?.fieldInstruction,
      code,
    );
    expect(WordTableFormulas.field(saved.rows.single.cells.last)?.text, '24');
  });

  testWidgets(
    'table formula edits and recalculates through typing, history and save',
    (tester) async {
      final controller =
          WordEditorController(
            config: const OfficeSurfaceConfig(showRulers: false),
          )..insertTable(
            rows: 3,
            columns: 1,
            focusFirstCell: true,
            cellText: (row, col) => ['2', '3', ''][row],
          );
      addTearDown(controller.dispose);
      final table = _table(controller);
      await _show(
        tester,
        (context) =>
            showWordTableFormulaDialog(context, controller, table, 2, 0),
      );
      final input = find.widgetWithText(TextFormField, 'Formula');
      await tester.enterText(input, '=SUM(A1:A3)');
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a valid table formula.'), findsOneWidget);
      await tester.enterText(input, '=IF(A1>=2,A1^2+A2*50%,0)');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final result = table.rows.last.cells.single.blocks.single as WmlParagraph;
      expect(result.text, '5.5');

      final value = table.rows.first.cells.single.blocks.single as WmlParagraph;
      controller.caret
        ..paragraphIndex = controller.document.paragraphs.toList().indexOf(
          value,
        )
        ..logicalIndex = 1
        ..collapseSelection();
      controller.insertText('0');
      expect(value.text, '20');
      expect(result.text, '401.5');
      controller.undo();
      expect(result.text, '5.5');
      controller.redo();
      expect(result.text, '401.5');
      final reopened = WordDeserializer().readBytes(controller.saveBytes());
      final saved = reopened.sections.single.blocks
          .whereType<WmlTable>()
          .single;
      expect(
        WordTableFormulas.field(saved.rows.last.cells.single)?.text,
        '401.5',
      );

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
      await _editorFrames(tester);
      final canvas = tester.renderObject<RenderWordCanvas>(
        find.byType(WordCanvas),
      );
      final firstLine = controller.documentLaidOut.pages.first.lines.firstWhere(
        (line) => identical(line.sourceParagraph, value),
      );
      await tester.tapAt(
        canvas.localToGlobal(
          canvas.windowForPagePoint(
            0,
            Offset(firstLine.x + 3, firstLine.y + firstLine.height / 2),
          ),
        ),
      );
      await _editorFrames(tester);
      value.inlines = [WmlRun(text: '40')];
      await tester.sendKeyEvent(LogicalKeyboardKey.f9);
      await _editorFrames(tester);
      expect(result.text, '1601.5');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('formula dialog uses the document decimal and list separators', (
    tester,
  ) async {
    final controller =
        WordEditorController(
          document: WmlDocument.empty()
            ..fieldNumberSeparators = (decimal: ',', list: ';'),
        )..insertTable(
          rows: 2,
          columns: 1,
          cellText: (row, column) => row == 0 ? '2,75' : '',
        );
    addTearDown(controller.dispose);
    final table = _table(controller);
    await _show(
      tester,
      (context) => showWordTableFormulaDialog(context, controller, table, 1, 0),
    );
    final input = find.widgetWithText(TextFormField, 'Formula');
    await tester.enterText(input, '=IF(AND(1,1);A1;0)');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid table formula.'), findsOneWidget);
    const instruction = r'=IF(AND(A1>0;NOT(FALSE));ABS(A1);0) \# "0,00"';
    await tester.enterText(input, instruction);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    final result = table.rows.last.cells.single.blocks.single as WmlParagraph;
    expect(result.text, '2,75');

    final value = table.rows.first.cells.single.blocks.single as WmlParagraph;
    controller.caret
      ..paragraphIndex = controller.document.paragraphs.toList().indexOf(value)
      ..logicalIndex = value.text.length
      ..collapseSelection();
    controller.insertText('7');
    expect(result.text, '2,76');
    controller.undo();
    expect(result.text, '2,75');
    controller.redo();
    expect(result.text, '2,76');

    final reopened = WordDeserializer().readBytes(controller.saveBytes());
    final saved = reopened.sections.single.blocks.whereType<WmlTable>().single;
    final field = WordTableFormulas.field(saved.rows.last.cells.single);
    expect(reopened.fieldNumberSeparators, (decimal: ',', list: ';'));
    expect(field?.fieldInstruction, instruction);
    expect(field?.text, '2,76');
  });

  testWidgets(
    'Table Layout saves triple and asymmetric double borders in DOCX and ODT',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = WordEditorController()
        ..insertTable(rows: 2, columns: 2, focusFirstCell: true);
      addTearDown(controller.dispose);
      final table = _table(controller);
      await _show(
        tester,
        (context) => showWordTableLayoutDialog(context, controller, table),
      );
      final borderStyle = find.widgetWithText(
        DropdownButtonFormField<String>,
        'Border style',
      );
      await tester.ensureVisible(borderStyle);
      await tester.pumpAndSettle();
      await tester.tap(borderStyle);
      await tester.pumpAndSettle();
      final triple = find.text('Triple').last;
      await tester.ensureVisible(triple);
      await tester.tap(triple);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();

      expect(table.properties.borderStyle, 'triple');
      final reopened = WordDeserializer().readBytes(controller.saveBytes());
      final saved = reopened.sections.single.blocks
          .whereType<WmlTable>()
          .single;
      expect(saved.properties.borderStyle, 'triple');
      await _show(
        tester,
        (context) => showWordTableLayoutDialog(context, controller, table),
      );
      await tester.ensureVisible(borderStyle);
      await tester.pumpAndSettle();
      await tester.tap(borderStyle);
      await tester.pumpAndSettle();
      final asymmetric = find.text('Thin–thick, medium gap').last;
      await tester.ensureVisible(asymmetric);
      await tester.tap(asymmetric);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(table.properties.borderStyle, 'thinThickMediumGap');
      final odt = OdtDocumentWriter.writeBytes(controller.document);
      final fromOdt = (await tester.runAsync(
        () => OdtDocumentReader.readBytes(odt),
      ))!;
      expect(
        fromOdt.sections.single.blocks
            .whereType<WmlTable>()
            .single
            .properties
            .borderStyle,
        'thinThickMediumGap',
      );
    },
  );

  testWidgets('Table Layout changes styled regions with undo and redo', (
    tester,
  ) async {
    final package = OpcPackage.create(OpcPackageKind.word);
    package
        .createPart('/word/styles.xml', OfficeContentTypes.wordStyles)
        .writeText(
          '<w:styles xmlns:w="${OfficeNamespaces.w}">'
          '<w:style w:type="table" w:styleId="Custom">'
          '<w:name w:val="Custom"/><w:tblStylePr w:type="firstRow">'
          '<w:rPr><w:b/></w:rPr>'
          '<w:tcPr><w:shd w:val="clear" w:fill="228844"/></w:tcPr>'
          '</w:tblStylePr></w:style></w:styles>',
        );
    package
        .relationshipsFor('/word/document.xml')
        .add(type: RelationshipTypes.styles, target: 'styles.xml');
    package
        .getPart('/word/document.xml')!
        .writeText(
          '<w:document xmlns:w="${OfficeNamespaces.w}"><w:body><w:tbl>'
          '<w:tblPr><w:tblStyle w:val="Custom"/><w:tblLook w:val="0420"/></w:tblPr>'
          '<w:tblGrid><w:gridCol w:w="1500"/></w:tblGrid>'
          '<w:tr><w:trPr><w:tblHeader/></w:trPr><w:tc>'
          '<w:p><w:r><w:t>Heading</w:t></w:r></w:p>'
          '</w:tc></w:tr></w:tbl></w:body></w:document>',
        );
    final controller = WordEditorController(
      document: WordDeserializer().read(package),
    );
    addTearDown(controller.dispose);
    final table = _table(controller);
    final cell = table.rows.single.cells.single;
    final paragraph = cell.blocks.single as WmlParagraph;
    final run = paragraph.inlines.single as WmlRun;
    expect(run.properties.bold, isTrue);
    expect(cell.fillColor, '228844');

    await _show(
      tester,
      (context) => showWordTableLayoutDialog(context, controller, table),
    );
    final firstRow = find.widgetWithText(CheckboxListTile, 'First row');
    final bandedColumns = find.widgetWithText(
      CheckboxListTile,
      'Banded columns',
    );
    expect(tester.widget<CheckboxListTile>(firstRow).value, isTrue);
    expect(tester.widget<CheckboxListTile>(bandedColumns).value, isFalse);
    await tester.ensureVisible(firstRow);
    await tester.pumpAndSettle();
    await tester.tap(firstRow);
    await tester.ensureVisible(bandedColumns);
    await tester.pumpAndSettle();
    await tester.tap(bandedColumns);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(table.properties.styleLook.firstRow, isFalse);
    expect(table.properties.styleLook.bandedColumns, isTrue);
    expect(WordTable.headerRowCount(table), 1);
    expect(paragraph.inlines.single, same(run));
    expect(run.properties.bold, isFalse);
    expect(cell.fillColor, isNull);
    controller.undo();
    expect(table.properties.styleLook.firstRow, isTrue);
    expect(table.properties.styleLook.bandedColumns, isFalse);
    expect(run.properties.bold, isTrue);
    expect(cell.fillColor, '228844');
    controller.redo();
    expect(run.properties.bold, isFalse);
    expect(cell.fillColor, isNull);
    final reopened = WordDeserializer().readBytes(controller.saveBytes());
    final saved = reopened.sections.single.blocks.whereType<WmlTable>().single;
    expect(saved.properties.styleLook.firstRow, isFalse);
    expect(saved.properties.styleLook.bandedColumns, isTrue);
  });

  testWidgets(
    'Table Styles applies native shading and follows structural history',
    (tester) async {
      final controller = WordEditorController()
        ..insertTable(
          rows: 4,
          columns: 2,
          focusFirstCell: true,
          cellText: (row, column) => 'Cell ${row + 1}.${column + 1}',
        );
      addTearDown(controller.dispose);
      final table = _table(controller);
      final first = table.rows.first.cells.first;
      final direct = table.rows[1].cells.last..directFillColor = 'DDBBDD';
      await _show(
        tester,
        (context) => showWordTableStyleGallery(context, controller, table),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'Ocean'));
      await tester.pumpAndSettle();
      expect(table.properties.styleId, WordTableStylePreset.ocean.id);
      expect(first.fillColor, 'BCDDF1');
      expect(table.rows[1].cells.first.fillColor, 'ECF6FC');
      expect(table.rows[2].cells.first.fillColor, isNull);
      expect(direct.fillColor, 'DDBBDD');
      controller.insertTableRowAt(table, 0);
      expect(table.rows.first.cells.first.fillColor, 'BCDDF1');
      expect(first.fillColor, 'ECF6FC');
      controller.undo();
      expect(first.fillColor, 'BCDDF1');
      controller.undo();
      expect(table.properties.styleId, isNull);
      expect(first.fillColor, isNull);
      controller.redo();
      expect(first.fillColor, 'BCDDF1');
      final reopened = WordDeserializer().readBytes(controller.saveBytes());
      final saved = reopened.sections.single.blocks
          .whereType<WmlTable>()
          .single;
      expect(saved.properties.styleId, WordTableStylePreset.ocean.id);
      expect(saved.rows.first.cells.first.fillColor, 'BCDDF1');
      expect(saved.rows[1].cells.last.directFillColor, 'DDBBDD');
      expect(
        WordDeserializer().availableTableStylePresets(reopened),
        contains(WordTableStylePreset.ocean),
      );
    },
  );

  testWidgets('Table Styles previews and applies the mapped theme accent', (
    tester,
  ) async {
    final package = OpcPackage.create(OpcPackageKind.word);
    package
        .createPart(
          '/word/theme/theme1.xml',
          'application/vnd.openxmlformats-officedocument.theme+xml',
        )
        .writeText(
          '<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
          '<a:themeElements><a:clrScheme><a:accent2><a:srgbClr val="0000FF"/>'
          '</a:accent2></a:clrScheme></a:themeElements></a:theme>',
        );
    package
        .createPart('/word/settings.xml', OfficeContentTypes.wordSettings)
        .writeText(
          '<w:settings xmlns:w="${OfficeNamespaces.w}">'
          '<w:clrSchemeMapping w:accent1="accent2"/></w:settings>',
        );
    final controller = WordEditorController(
      document: WordDeserializer().read(package),
    )..insertTable(rows: 3, columns: 2, focusFirstCell: true);
    addTearDown(controller.dispose);
    final table = _table(controller);
    final directlyShaded = table.rows.last.cells.last
      ..directFillColor = 'A010A0';
    await _show(
      tester,
      (context) => showWordTableStyleGallery(context, controller, table),
    );
    final choice = find.widgetWithText(OutlinedButton, 'Theme accent 1');
    final previewColors = tester
        .widgetList<Container>(
          find.descendant(of: choice, matching: find.byType(Container)),
        )
        .map((widget) => widget.color);
    expect(
      previewColors,
      containsAll([const Color(0xff9999ff), const Color(0xffd2d2ff)]),
    );
    await tester.tap(choice);
    await tester.pumpAndSettle();
    expect(table.rows.first.cells.first.fillColor, '9999FF');
    expect(table.rows[1].cells.first.fillColor, 'D2D2FF');
    expect(directlyShaded.fillColor, 'A010A0');
    controller.undo();
    expect(table.properties.styleId, isNull);
    controller.redo();
    expect(table.properties.styleId, WordTableStylePreset.accent1.id);
    final reopened = WordDeserializer().readBytes(controller.saveBytes());
    final saved = reopened.sections.single.blocks.whereType<WmlTable>().single;
    expect(saved.rows.first.cells.first.fillColor, '9999FF');
    expect(saved.rows.last.cells.last.fillColor, 'A010A0');
  });

  testWidgets(
    'Table Styles applies a document style and undoes its inherited text',
    (tester) async {
      final package = OpcPackage.create(OpcPackageKind.word);
      package
          .createPart('/word/styles.xml', OfficeContentTypes.wordStyles)
          .writeText(
            '<w:styles xmlns:w="${OfficeNamespaces.w}">'
            '<w:style w:type="table" w:styleId="ProjectGrid"><w:name w:val="Project grid"/>'
            '<w:tblStylePr w:type="firstRow"><w:rPr><w:b/></w:rPr>'
            '<w:tcPr><w:shd w:val="clear" w:fill="DDEEFF"/></w:tcPr>'
            '</w:tblStylePr></w:style></w:styles>',
          );
      package
          .relationshipsFor('/word/document.xml')
          .add(type: RelationshipTypes.styles, target: 'styles.xml');
      package
          .getPart('/word/document.xml')!
          .writeText(
            '<w:document xmlns:w="${OfficeNamespaces.w}"><w:body>'
            '<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w="1500"/></w:tblGrid>'
            '<w:tr><w:tc><w:p><w:r><w:rPr><w:i/></w:rPr><w:t>Heading</w:t></w:r></w:p></w:tc></w:tr>'
            '</w:tbl></w:body></w:document>',
          );
      final controller = WordEditorController(
        document: WordDeserializer().read(package),
      );
      addTearDown(controller.dispose);
      final table = _table(controller);
      final cell = table.rows.single.cells.single;
      final run = (cell.blocks.single as WmlParagraph).inlines.single as WmlRun;
      expect(run.properties.bold, isFalse);
      await _show(
        tester,
        (context) => showWordTableStyleGallery(context, controller, table),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'Project grid'));
      await tester.pumpAndSettle();
      expect(table.properties.styleId, 'ProjectGrid');
      expect(cell.fillColor, 'DDEEFF');
      expect(run.properties.bold, isTrue);
      expect(run.properties.italic, isTrue);
      controller.undo();
      expect(table.properties.styleId, isNull);
      expect(cell.fillColor, isNull);
      expect(run.properties.bold, isFalse);
      expect(run.properties.italic, isTrue);
      controller.redo();
      expect(run.properties.bold, isTrue);
      final saved = WordDeserializer().readBytes(controller.saveBytes());
      final savedCell = saved.sections.single.blocks
          .whereType<WmlTable>()
          .single
          .rows
          .single
          .cells
          .single;
      expect(savedCell.fillColor, 'DDEEFF');
    },
  );

  testWidgets(
    'Cell Layout preserves untouched native borders and cell margins',
    (tester) async {
      final controller = WordEditorController()
        ..insertTable(rows: 1, columns: 2);
      addTearDown(controller.dispose);
      final table = _table(controller);
      const marginXml =
          '<w:tcMar><w:start w:w="120" w:type="dxa"/>'
          '<w:end w:type="nil"/></w:tcMar>';
      final cell = table.rows.single.cells.last
        ..padding = (left: 6, top: null, right: null, bottom: null)
        ..sourceCellMargins = (xml: marginXml, rightToLeft: false)
        ..borderLeft = false
        ..borders = {WmlCellEdge.left: const WmlCellBorder(style: 'none')};
      await _show(
        tester,
        (context) => showWordTableLayoutDialog(
          context,
          controller,
          table,
          rowIndex: 0,
          columnIndex: 1,
        ),
      );
      await tester.ensureVisible(find.text('Apply'));
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(cell.borders[WmlCellEdge.left]?.style, 'none');
      expect(cell.sourceCellMargins!.xml, marginXml);
      final saved = WordDeserializer().readBytes(controller.saveBytes());
      final savedTable = saved.sections.single.blocks
          .whereType<WmlTable>()
          .single;
      final savedCell = savedTable.rows.single.cells.last;
      expect(
        savedCell.sourceCellMargins!.xml,
        contains('<w:end w:type="nil"/>'),
      );
      expect(savedCell.borders[WmlCellEdge.left]?.style, 'none');
    },
  );

  testWidgets(
    'Cell Layout distinguishes inherited spacing from explicit zero',
    (tester) async {
      final controller = WordEditorController()
        ..insertTable(rows: 2, columns: 2, focusFirstCell: true);
      addTearDown(controller.dispose);
      final table = _table(controller);
      final row = table.rows.first;
      controller.applyTableLayout(
        table,
        alignment: WmlJustification.left,
        cellMargin: 4,
        borders: true,
        rightToLeft: false,
        cellSpacing: (points: 10),
      );

      Future<void> setSpacing(String value) async {
        await _show(
          tester,
          (context) => showWordTableLayoutDialog(
            context,
            controller,
            table,
            rowIndex: 0,
            columnIndex: 0,
          ),
        );
        final field = find.widgetWithText(
          TextFormField,
          'Row cell spacing (pt)',
        );
        await tester.ensureVisible(field);
        await tester.enterText(field, value);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
      }

      await setSpacing('0');
      expect(row.cellSpacingTwips, 0);
      expect(WordTable.cellSpacingTwips(table, row: row), 0);
      expect(WordTable.cellSpacingTwips(table, row: table.rows.last), 100);
      final saved = WordDeserializer().readBytes(controller.saveBytes());
      final savedTable = saved.sections.single.blocks
          .whereType<WmlTable>()
          .single;
      expect(savedTable.rows.first.cellSpacingTwips, 0);
      expect(savedTable.rows.last.cellSpacingTwips, isNull);

      await setSpacing('');
      expect(row.cellSpacingTwips, isNull);
      expect(WordTable.cellSpacingTwips(table, row: row), 100);
      controller.undo();
      expect(row.cellSpacingTwips, 0);
      controller.redo();
      expect(row.cellSpacingTwips, isNull);
    },
  );

  testWidgets('Insert Table validates dimensions and creates empty cells', (
    tester,
  ) async {
    final controller = WordEditorController();
    addTearDown(controller.dispose);
    await _show(
      tester,
      (context) => showWordInsertTableDialog(context, controller),
    );
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), '0');
    await tester.tap(find.text('Insert'));
    await tester.pumpAndSettle();
    expect(
      controller.document.sections.first.blocks.whereType<WmlTable>(),
      isEmpty,
    );
    await tester.enterText(fields.at(0), '2');
    await tester.enterText(fields.at(1), '4');
    await tester.enterText(fields.at(2), '60,5');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    final table = _table(controller);
    expect(table.grid, [60.5, 60.5, 60.5, 60.5]);
    expect(table.rows, hasLength(2));
    expect(
      table.rows.first.cells.every(
        (cell) => (cell.blocks.single as WmlParagraph).text.isEmpty,
      ),
      isTrue,
    );
    expect(controller.tableAtCaret?.col, 0);
    controller.undo();
    expect(
      controller.document.sections.first.blocks.whereType<WmlTable>(),
      isEmpty,
    );
  });

  testWidgets('cell context dialog applies a 2 by 3 split with one undo step', (
    tester,
  ) async {
    final controller =
        WordEditorController(
          config: const OfficeSurfaceConfig(showRulers: false),
        )..insertTable(
          rows: 2,
          columns: 2,
          focusFirstCell: true,
          cellText: (row, column) =>
              row == 0 && column == 0 ? 'Keep' : 'Neighbor',
        );
    addTearDown(controller.dispose);
    final table = _table(controller);
    final firstRow = table.rows.first;
    final original = firstRow.cells.first;
    final neighbor = firstRow.cells.last;
    firstRow.height = 60;
    firstRow.heightIsExact = true;
    controller.refresh();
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
    await _editorFrames(tester);
    final canvas = tester.renderObject<RenderWordCanvas>(
      find.byType(WordCanvas),
    );
    final box = controller.documentLaidOut.pages.first.frames.firstWhere(
      (frame) =>
          identical(frame.table, table) &&
          frame.tableRow == 0 &&
          frame.tableCol == 0,
    );
    final click = await tester.startGesture(
      canvas.localToGlobal(
        canvas.windowForPagePoint(0, Offset(box.x + 10, box.y + 8)),
      ),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await click.up();
    await _editorFrames(tester);
    final splitCell = find.text('Split Cell…');
    await tester.ensureVisible(splitCell);
    await tester.tap(splitCell);
    await _editorFrames(tester);
    final rows = find.widgetWithText(TextFormField, 'Rows');
    final columns = find.widgetWithText(TextFormField, 'Columns');
    await tester.enterText(columns, '1');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _editorFrames(tester);
    expect(find.textContaining('creates at least two cells'), findsOneWidget);
    expect(table.rows, hasLength(2));
    await tester.enterText(rows, '2');
    await tester.enterText(columns, '3');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _editorFrames(tester);
    expect(table.rows, hasLength(3));
    expect(table.grid, [32, 32, 32, 96]);
    expect(firstRow.cells.first, same(original));
    expect(firstRow.cells.last, same(neighbor));
    expect(neighbor.vMerge, WmlVMerge.restart);
    expect(table.rows[1].cells.last.vMerge, WmlVMerge.cont);
    expect(table.rows[1].exactHeight, 30);
    expect(controller.tableAtCaret?.row, 0);
    controller.undo();
    expect(table.rows, hasLength(2));
    expect(table.grid, [96, 96]);
    expect(firstRow.cells, [original, neighbor]);
    expect(firstRow.exactHeight, 60);
    expect(neighbor.vMerge, WmlVMerge.none);
    controller.redo();
    expect(table.rows, hasLength(3));
    final saved = WordDeserializer().readBytes(controller.saveBytes());
    final reopened = saved.sections.single.blocks.whereType<WmlTable>().single;
    expect(reopened.rows[1].cells.last.vMerge, WmlVMerge.cont);
    expect(
      WordTree.paragraphs(reopened.rows.first.cells.first.blocks).single.text,
      'Keep',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Draw Table records unequal rows and columns from strokes', (
    tester,
  ) async {
    final controller = WordEditorController();
    addTearDown(controller.dispose);
    await _show(
      tester,
      (context) => showWordDrawTableDialog(context, controller),
    );
    final surface = find.byKey(const ValueKey('word-table-drawing-surface'));
    final origin = tester.getTopLeft(surface);
    Future<void> stroke(Offset from, Offset to) async {
      final gesture = await tester.startGesture(
        origin + from,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveTo(origin + to);
      await gesture.up();
      await tester.pumpAndSettle();
    }

    await stroke(const Offset(20, 20), const Offset(280, 190));
    await stroke(const Offset(100, 20), const Offset(100, 190));
    await stroke(const Offset(20, 75), const Offset(280, 75));
    expect(find.text('2 rows × 2 columns'), findsOneWidget);
    await tester.tap(find.text('Undo stroke'));
    await tester.pumpAndSettle();
    expect(find.text('1 rows × 2 columns'), findsOneWidget);
    await stroke(const Offset(20, 85), const Offset(280, 85));
    await tester.tap(find.text('Insert'));
    await tester.pumpAndSettle();
    final table = _table(controller);
    expect(table.grid, [80, 180]);
    expect(table.rows.map((row) => row.height), [65, 105]);
  });

  testWidgets('right-click cell layout edits its physical row and column', (
    tester,
  ) async {
    const text = 'This text is wider than the cell and needs to be fitted';
    final controller =
        WordEditorController(
          config: const OfficeSurfaceConfig(showRulers: false),
        )..insertTable(
          rows: 2,
          columns: 2,
          focusFirstCell: true,
          cellText: (row, col) => row == 1 && col == 1 ? text : '',
        );
    addTearDown(controller.dispose);
    final table = _table(controller);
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
    await _editorFrames(tester);
    final canvas = tester.renderObject<RenderWordCanvas>(
      find.byType(WordCanvas),
    );
    final cell = controller.documentLaidOut.pages.first.frames.firstWhere(
      (box) =>
          identical(box.table, table) && box.tableRow == 1 && box.tableCol == 1,
    );
    final gesture = await tester.startGesture(
      canvas.localToGlobal(
        canvas.windowForPagePoint(0, Offset(cell.x + 10, cell.y + 8)),
      ),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await _editorFrames(tester);
    expect(find.text('Table Layout…'), findsOneWidget);
    expect(find.text('Table Styles…'), findsOneWidget);
    await tester.tap(find.text('Cell Layout…'));
    await _editorFrames(tester);
    await tester.enterText(find.byType(TextFormField).at(0), '140');
    await tester.enterText(find.byType(TextFormField).at(1), '48');
    await tester.tap(find.text('Exact row height'));
    final background = find.widgetWithText(TextFormField, 'Cell background');
    await tester.ensureVisible(background);
    await tester.enterText(background, '#DDEEFF');
    final wrapping = find.widgetWithText(
      DropdownButtonFormField<String>,
      'Text wrapping',
    );
    await tester.ensureVisible(wrapping);
    await tester.tap(wrapping);
    await _editorFrames(tester);
    await tester.tap(find.text('Keep on one line').last);
    await _editorFrames(tester);
    final fit = find.widgetWithText(
      DropdownButtonFormField<String>,
      'Fit text to cell',
    );
    await tester.ensureVisible(fit);
    await tester.tap(fit);
    await _editorFrames(tester);
    await tester.tap(find.text('Fit text').last);
    await _editorFrames(tester);
    await tester.tap(find.text('Apply'));
    await _editorFrames(tester);
    expect(table.grid, [96, 140]);
    expect(table.rows[0].height, isNull);
    expect(table.rows[1].exactHeight, 48);
    expect(table.rows[1].cells[1].fillColor, 'DDEEFF');
    expect(table.rows[1].cells[1].noWrap, isTrue);
    expect(table.rows[0].cells[0].fillColor, isNull);
    final fittedCell = table.rows[1].cells[1];
    expect(fittedCell.fitsText, isTrue);
    controller.undo();
    expect(fittedCell.nativeFitText, isNull);
    expect(table.grid, [96, 96]);
    expect(table.rows[1].heightIsExact, isFalse);
    expect(table.rows[1].cells[1].fillColor, isNull);
    controller.redo();
    expect(table.rows[1].exactHeight, 48);
    expect(table.rows[1].cells[1].noWrap, isTrue);
    expect(fittedCell.fitsText, isTrue);
    await _editorFrames(tester);
    final line = controller.documentLaidOut.pages.first.lines.singleWhere(
      (line) => identical(line.sourceParagraph, fittedCell.blocks.single),
    );
    expect(line.horizontalScale, lessThan(1));
    final lastGlyph = line.glyphs.last;
    await tester.tapAt(
      canvas.localToGlobal(
        canvas.windowForPagePoint(
          0,
          Offset(
            lastGlyph.x + lastGlyph.advance * 0.95,
            line.y + line.height / 2,
          ),
        ),
      ),
    );
    await _editorFrames(tester);
    expect(controller.caret.logicalIndex, text.length);
    final reopened = WordDeserializer().readBytes(controller.saveBytes());
    final saved = reopened.sections.single.blocks.whereType<WmlTable>().single;
    expect(saved.rows[1].cells[1].fitsText, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('selected paragraphs convert with a validated custom delimiter', (
    tester,
  ) async {
    final original = [
      WmlParagraph(
        inlines: [
          WmlRun(text: 'Name|City', properties: WmlRunProps(bold: true)),
        ],
      ),
      WmlParagraph(inlines: [WmlRun(text: 'Ada|Zürich')]),
    ];
    final controller = WordEditorController()
      ..document = WmlDocument(
        sections: [
          WmlSection(blocks: [...original]),
        ],
      );
    addTearDown(controller.dispose);
    expect(controller.canConvertTextToTable, isFalse);
    controller.selectAll();
    expect(controller.canConvertTextToTable, isTrue);
    await _show(
      tester,
      (context) => showWordTextToTableDialog(context, controller),
    );
    final field = find.widgetWithText(TextFormField, 'Custom delimiter');
    await tester.enterText(field, '||');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Enter one character'), findsOneWidget);
    await tester.enterText(field, '|');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    final table = _table(controller);
    expect(controller.tableAtCaret?.table, same(table));
    expect(table.rows.length, 2);
    expect(table.grid.length, 2);
    expect(
      (table.rows.last.cells.last.blocks.single as WmlParagraph).text,
      'Zürich',
    );
    controller.undo();
    expect(controller.document.sections.single.blocks, original);
    controller.redo();
    expect(_table(controller), same(table));
    final bytes = controller.saveBytes();
    final reopened = WordDeserializer().readBytes(bytes);
    final savedTable = reopened.sections.single.blocks
        .whereType<WmlTable>()
        .single;
    final markedCell =
        savedTable.rows.first.cells.last.blocks.single as WmlParagraph;
    expect(markedCell.text, 'City');
    expect((markedCell.inlines.single as WmlRun).properties.bold, isTrue);
    if (Platform.environment['CRISP_WRITER_CONVERSION_FIXTURE']
        case final path?) {
      File('$path-table.docx').writeAsBytesSync(bytes);
    }
  });

  test('converts a reverse partial selection and keeps surrounding text', () {
    final original = WmlParagraph(inlines: [WmlRun(text: 'Keep A|B after')]);
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(blocks: [original]),
        ],
      ),
    );
    addTearDown(controller.dispose);
    controller.caret
      ..selectionAnchorParagraph = 0
      ..selectionAnchor = 8
      ..paragraphIndex = 0
      ..logicalIndex = 5;
    expect(controller.convertTextToTable(separator: '|'), isTrue);
    final blocks = controller.document.sections.single.blocks;
    expect(blocks.whereType<WmlParagraph>().map((p) => p.text), [
      'Keep ',
      ' after',
    ]);
    expect(
      _table(controller).rows.single.cells.map(
        (cell) => (cell.blocks.single as WmlParagraph).text,
      ),
      ['A', 'B'],
    );
    controller.undo();
    expect(blocks.single, same(original));
  });

  testWidgets('cell menu converts a rich table, saves DOCX and supports undo', (
    tester,
  ) async {
    final controller =
        WordEditorController(
          config: const OfficeSurfaceConfig(showRulers: false),
        )..insertTable(
          rows: 2,
          columns: 2,
          cellText: (row, column) {
            return ['Name', 'City', 'Ada', 'Zürich'][row * 2 + column];
          },
        );
    final table = _table(controller);
    final cellParagraph =
        table.rows.first.cells.first.blocks.single as WmlParagraph;
    (cellParagraph.inlines.single as WmlRun).properties.bold = true;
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
    await _editorFrames(tester);
    final canvas = tester.renderObject<RenderWordCanvas>(
      find.byType(WordCanvas),
    );
    final cell = controller.documentLaidOut.pages.first.frames.firstWhere(
      (box) => identical(box.table, table),
    );
    final gesture = await tester.startGesture(
      canvas.localToGlobal(
        canvas.windowForPagePoint(0, Offset(cell.x + 10, cell.y + 8)),
      ),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await _editorFrames(tester);
    await tester.tap(find.text('Convert Table to Text…'));
    await _editorFrames(tester);
    expect(find.text('Tabs'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _editorFrames(tester);
    final blocks = controller.document.sections.single.blocks;
    expect(blocks.whereType<WmlTable>(), isEmpty);
    expect(blocks.whereType<WmlParagraph>().map((p) => p.text), [
      '',
      'Name\tCity',
      'Ada\tZürich',
    ]);
    controller.undo();
    expect(_table(controller), same(table));
    controller.redo();
    final bytes = controller.saveBytes();
    final reopened = WordDeserializer().readBytes(bytes);
    final rows = reopened.sections.single.blocks.whereType<WmlParagraph>();
    expect(rows.map((row) => row.text), ['', 'Name\tCity', 'Ada\tZürich']);
    expect((rows.elementAt(1).inlines.first as WmlRun).properties.bold, isTrue);
    if (Platform.environment['CRISP_WRITER_CONVERSION_FIXTURE']
        case final path?) {
      File('$path-text.docx').writeAsBytesSync(bytes);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  test(
    'splitting one cell preserves other rows and round-trips through DOCX',
    () {
      final controller = WordEditorController()
        ..insertTable(rows: 2, columns: 2, focusFirstCell: true);
      final table = _table(controller);
      final other = table.rows.last.cells.first;
      controller.splitTableCell();
      expect(table.grid, [48, 48, 96]);
      expect(table.rows.first.cells, hasLength(3));
      expect(table.rows.last.cells, hasLength(2));
      expect(other.gridSpan, 2);
      controller.undo();
      expect(table.grid, [96, 96]);
      expect(other.gridSpan, 1);
      controller.redo();
      final loaded = WordEditorController()..loadBytes(controller.saveBytes());
      expect(_table(loaded).rows.last.cells.first.gridSpan, 2);
      loaded.dispose();
      controller.dispose();
    },
  );

  testWidgets(
    'split dialog subdivides a vertical merge and undoes in one step',
    (tester) async {
      final controller = WordEditorController()
        ..insertTable(
          rows: 2,
          columns: 2,
          focusFirstCell: true,
          cellText: (row, column) => row == 0 && column == 0 ? 'Keep' : '',
        );
      addTearDown(controller.dispose);
      final table = _table(controller);
      WordTable.merge(table, 0, 0, 1, 0);
      final origin = table.rows.first.cells.first;
      final continuation = table.rows.last.cells.first;
      controller.refresh();
      await _show(
        tester,
        (context) => showWordSplitCellDialog(context, controller, table, 1, 0),
      );
      await tester.enterText(find.widgetWithText(TextFormField, 'Rows'), '2');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(table.rows.length, 2);
      expect(table.grid, [48, 48, 96]);
      expect(
        table.rows.map((row) => row.cells.first.vMerge),
        everyElement(WmlVMerge.none),
      );
      expect(controller.tableAtCaret?.row, 0);
      expect(WordTree.paragraphs(origin.blocks).first.text, 'Keep');
      controller.undo();
      expect(table.rows.first.cells.first, same(origin));
      expect(table.rows.last.cells.first, same(continuation));
      expect(table.grid, [96, 96]);
      expect(continuation.vMerge, WmlVMerge.cont);
      controller.redo();
      final reopened = WordDeserializer().readBytes(controller.saveBytes());
      final saved = reopened.sections.single.blocks
          .whereType<WmlTable>()
          .single;
      expect(saved.grid, [48, 48, 96]);
      expect(saved.rows.map((row) => row.cells.length), [3, 3]);
      expect(
        saved.rows.map((row) => row.cells.first.vMerge),
        everyElement(WmlVMerge.none),
      );
    },
  );

  testWidgets('Option+Tab inserts a native DOCX tab and Tab moves cells', (
    tester,
  ) async {
    final focus = FocusNode();
    final controller = WordEditorController()
      ..insertTable(rows: 1, columns: 2, focusFirstCell: true);
    final table = _table(controller);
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
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pump();
    expect(controller.tableAtCaret?.col, 0);
    expect(
      (table.rows.single.cells.first.blocks.single as WmlParagraph).text,
      '\t',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(controller.tableAtCaret?.col, 1);
    final reopened = WordEditorController();
    reopened.loadBytes(controller.saveBytes());
    expect(
      (_table(reopened).rows.single.cells.first.blocks.single as WmlParagraph)
          .text,
      '\t',
    );
    reopened.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
    focus.dispose();
    controller.dispose();
  }, variant: const TargetPlatformVariant({TargetPlatform.macOS}));

  test('editing a split top leaves the bottom and supports undo', () {
    const red = WmlCellBorder(style: 'single', color: 'FF0000', width: 1);
    const blue = WmlCellBorder(style: 'single', color: '0000FF', width: 2);
    const sections = [
      (start: 0, end: 1, border: red),
      (start: 1, end: 2, border: blue),
    ];
    final cell = WmlTableCell(
      gridSpan: 2,
      blocks: [WmlParagraph()],
      borderTop: true,
      borders: const {WmlCellEdge.top: red},
      topBorderSections: sections,
      bottomBorderSections: sections,
    );
    final table = WmlTable(
      grid: [70, 90],
      properties: WmlTableProps(borders: false),
      rows: [
        WmlTableRow(cells: [cell]),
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
    controller.applyTableCellLayout(
      table,
      cell,
      rowHeight: null,
      exactHeight: false,
      allowRowBreak: true,
      updateAppearance: (value) => value.borderTop = false,
    );
    expect(cell.topBorderSections, isEmpty);
    expect(cell.bottomBorderSections, sections);
    controller.undo();
    expect(cell.topBorderSections, sections);
    expect(cell.bottomBorderSections, sections);
    controller.redo();
    expect(cell.topBorderSections, isEmpty);
    expect(cell.bottomBorderSections, sections);
  });

  test(
    'editing a merged cell border replaces its split edge and is undoable',
    () {
      const red = WmlCellBorder(style: 'single', color: 'FF0000', width: 1);
      const blue = WmlCellBorder(style: 'single', color: '0000FF', width: 2);
      final opening = WmlTableCell(
        gridSpan: 2,
        vMerge: WmlVMerge.restart,
        blocks: [WmlParagraph()],
      );
      final terminal = WmlTableCell(
        gridSpan: 2,
        vMerge: WmlVMerge.cont,
        borderBottom: true,
        borders: const {WmlCellEdge.bottom: red},
        bottomBorderSections: const [
          (start: 0, end: 1, border: red),
          (start: 1, end: 2, border: blue),
        ],
      );
      final table = WmlTable(
        grid: [70, 90],
        properties: WmlTableProps(borders: false),
        rows: [
          WmlTableRow(cells: [opening]),
          WmlTableRow(cells: [terminal]),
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
      controller.applyTableCellLayout(
        table,
        opening,
        rowHeight: null,
        exactHeight: false,
        allowRowBreak: true,
        updateAppearance: (cell) => cell
          ..borderBottom = true
          ..borders = const {WmlCellEdge.bottom: blue},
      );
      expect(terminal.bottomBorderSections, isEmpty);
      expect(terminal.borders[WmlCellEdge.bottom], same(blue));
      controller.undo();
      expect(terminal.bottomBorderSections, hasLength(2));
      expect(terminal.borders[WmlCellEdge.bottom], same(red));
      controller.redo();
      expect(terminal.bottomBorderSections, isEmpty);
      expect(terminal.borders[WmlCellEdge.bottom], same(blue));
    },
  );

  test('table and cell layout survive undo, redo, and DOCX round trip', () {
    final controller = WordEditorController()..insertTable(rows: 2, columns: 2);
    final table = _table(controller);
    final cell = table.rows.first.cells.first;
    final paragraph = cell.blocks.single as WmlParagraph;
    controller.applyTableLayout(
      table,
      alignment: WmlJustification.center,
      cellMargin: 7,
      borders: false,
      rightToLeft: true,
      width: 240,
    );
    final section = controller.sectionAtCaret;
    final tableCells = controller.documentLaidOut.pages.first.frames.where(
      (box) => identical(box.table, table),
    );
    expect(
      tableCells.map((box) => box.x).reduce((a, b) => a < b ? a : b),
      closeTo(section.margins.left + (section.columnWidth - 240) / 2, 0.01),
    );
    controller.applyTableCellLayout(
      table,
      cell,
      rowHeight: 60,
      exactHeight: true,
      allowRowBreak: false,
      columnWidth: 150,
      textAlignment: WmlJustification.right,
    );
    expect(table.grid, [150, 120]);
    expect(paragraph.properties.justification, WmlJustification.right);
    controller.undo();
    expect(table.grid, [120, 120]);
    expect(paragraph.properties.justification, WmlJustification.left);
    controller.undo();
    expect(table.properties.cellMargin, 4);
    controller.redo();
    controller.redo();
    final reopened = WordEditorController();
    reopened.loadBytes(controller.saveBytes());
    final loaded = _table(reopened);
    expect(loaded.grid, [150, 120]);
    expect(loaded.properties.cellMargin, 7);
    expect(loaded.properties.alignment, WmlJustification.center);
    expect(loaded.properties.borders, isFalse);
    expect(loaded.properties.rightToLeft, isTrue);
    expect(loaded.rows.first.exactHeight, 60);
    expect(loaded.rows.first.cantSplit, isTrue);
    expect(
      (loaded.rows.first.cells.first.blocks.single as WmlParagraph)
          .properties
          .justification,
      WmlJustification.right,
    );
    reopened.dispose();
    controller.dispose();
  });
}
