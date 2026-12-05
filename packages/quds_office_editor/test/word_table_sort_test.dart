import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

WmlParagraph _paragraph(String value) =>
    WmlParagraph(inlines: [WmlRun(text: value)]);
WmlTable _table(List<List<String>> rows, {bool header = false}) => WmlTable(
  grid: [120, 90],
  rows: [
    for (final (i, row) in rows.indexed)
      WmlTableRow(
        repeatHeader: header && i == 0,
        cells: [
          for (final value in row) WmlTableCell(blocks: [_paragraph(value)]),
        ],
      ),
  ],
);

WmlTable _activeTable(WmlDocument document) =>
    document.sections.single.blocks.whereType<WmlTable>().single;

List<String> _names(WmlTable table) => [
  for (final row in table.rows)
    (row.cells.first.blocks.first as WmlParagraph).text,
];

WordEditorController _editor(WmlTable table) => WordEditorController(
  config: const OfficeSurfaceConfig(showRulers: false),
  document: WmlDocument(
    sections: [
      WmlSection(blocks: [table]),
    ],
  ),
);

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

void main() {
  setUpAll(OfficeHostFonts.ensureRegistered);
  const key = (column: 0, kind: WordTableSortKind.text, descending: false);

  test(
    'sort preserves row identities, bookmarks, revisions and caret through undo',
    () {
      final table = _table([
        ['Item', 'Units'],
        ['Zulu', '9'],
        ['Amber', '3'],
      ], header: true);
      final controller = _editor(table);
      addTearDown(controller.dispose);
      final row = table.rows[2];
      final paragraph = row.cells.first.blocks.single as WmlParagraph;
      final start = WmlBookmarkBoundary(id: '17', isStart: true, name: 'Amber');
      final end = WmlBookmarkBoundary(id: '17', isStart: false);
      paragraph.inlines.insert(0, start);
      paragraph.inlines.add(end);
      final revision = WmlRevision(
        id: 8,
        kind: WmlRevisionKind.insert,
        paragraphIndex: 4,
        start: 0,
        end: 5,
        text: 'Amber',
      );
      controller.document.revisions.add(revision);
      controller.documentCaret
        ..paragraphIndex = 4
        ..logicalIndex = 2
        ..collapseSelection();

      expect(
        controller.sortTableRows(table, [key], headerRows: 1),
        WordTableSortOutcome.applied,
      );
      final sorted = _activeTable(controller.document);
      expect(_names(sorted), ['Item', 'Amber', 'Zulu']);
      expect(sorted.rows[1], same(row));
      expect(sorted.grid, table.grid);
      expect(WordTable.headerRowCount(sorted), 1);
      expect(WordBookmarks.pairedEnds(controller.document)[end], same(start));
      expect(
        WordRevisions.resolveParagraph(controller.document, revision),
        same(paragraph),
      );
      expect(controller.documentCaret.paragraphIndex, 2);
      expect(controller.documentCaret.logicalIndex, 2);
      controller.undo();
      expect(_activeTable(controller.document), same(table));
      expect(controller.documentCaret.paragraphIndex, 4);
      controller.redo();
      expect(_activeTable(controller.document), same(sorted));
      expect(
        controller.sortTableRows(sorted, [key], headerRows: 1),
        WordTableSortOutcome.unchanged,
      );
      controller.undo();
      expect(_activeTable(controller.document), same(table));
    },
  );

  test('sort rejects cross-row bookmark and comment ranges atomically', () {
    final table = _table([
      ['Zulu', '9'],
      ['Amber', '3'],
    ]);
    final controller = _editor(table);
    addTearDown(controller.dispose);
    final first = table.rows.first.cells.first.blocks.single as WmlParagraph;
    final last = table.rows.last.cells.first.blocks.single as WmlParagraph;
    first.inlines.insert(
      0,
      WmlBookmarkBoundary(id: '27', isStart: true, name: 'Span'),
    );
    last.inlines.add(WmlBookmarkBoundary(id: '27', isStart: false));
    expect(
      controller.sortTableRows(table, [key], headerRows: 0),
      WordTableSortOutcome.protectedRange,
    );
    first.inlines.removeAt(0);
    last.inlines.removeLast();
    (first.inlines.single as WmlRun).commentIds.add(3);
    (last.inlines.single as WmlRun).commentIds.add(3);
    expect(
      controller.sortTableRows(table, [key], headerRows: 0),
      WordTableSortOutcome.protectedRange,
    );
    expect(_activeTable(controller.document), same(table));
    expect(_names(table), ['Zulu', 'Amber']);
    expect(controller.canUndo, isFalse);
  });

  test(
    'sort protects field and content-control boundaries and tracked moves',
    () {
      final table = _table([
        ['Zulu', '9'],
        ['Amber', '3'],
      ]);
      final controller = _editor(table);
      addTearDown(controller.dispose);
      final first = table.rows.first.cells.first.blocks.single as WmlParagraph;
      final last = table.rows.last.cells.first.blocks.single as WmlParagraph;
      void expectProtected() {
        expect(
          controller.sortTableRows(table, [key], headerRows: 0),
          WordTableSortOutcome.protectedRange,
        );
        expect(controller.canUndo, isFalse);
      }

      first.inlines.insert(
        0,
        WmlFieldBoundary(kind: WmlFieldBoundaryKind.begin),
      );
      last.inlines.add(WmlFieldBoundary(kind: WmlFieldBoundaryKind.end));
      expectProtected();
      first.inlines.removeAt(0);
      last.inlines.removeLast();
      final control = WmlContentControlData(
        xml: '<w:sdt/>',
        sourcePartUri: '/word/document.xml',
        relationships: [],
      );
      first.inlines.insert(
        0,
        WmlContentControlBoundary(control: control, start: true),
      );
      last.inlines.add(
        WmlContentControlBoundary(control: control, start: false),
      );
      expectProtected();
      first.inlines.removeAt(0);
      last.inlines.removeLast();
      controller.document.revisions.add(
        WmlRevision(
          id: 31,
          kind: WmlRevisionKind.moveFrom,
          paragraphIndex: 0,
          start: 0,
          end: 4,
          text: 'Zulu',
          targetParagraph: first,
        ),
      );
      expectProtected();
      expect(_names(_activeTable(controller.document)), ['Zulu', 'Amber']);
    },
  );

  testWidgets('cell menu defaults to its column and applies a numeric sort', (
    tester,
  ) async {
    final table = _table([
      ['Item', 'Units'],
      ['Pears', '10'],
      ['Apples', '2'],
      ['Plums', '2'],
      ['Other', 'n/a'],
      ['Uncounted', ''],
    ], header: true);
    final controller = _editor(table);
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
    await _frames(tester);
    await tester.tap(find.text('Sort Table Rows…'));
    await _frames(tester);
    expect(find.text('Column 2'), findsOneWidget);
    final type = find
        .widgetWithText(DropdownButtonFormField<String>, 'Type')
        .first;
    await tester.tap(type);
    await _frames(tester);
    await tester.tap(find.text('Number').last);
    await _frames(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _frames(tester);

    final sorted = _activeTable(controller.document);
    final expected = ['Item', 'Apples', 'Plums', 'Pears', 'Other', 'Uncounted'];
    expect(_names(sorted), expected);
    expect(sorted.rows[1], same(table.rows[2]));
    final bytes = controller.saveBytes();
    final reopened = _activeTable(WordDeserializer().readBytes(bytes));
    expect(_names(reopened), expected);
    expect(WordTable.headerRowCount(reopened), 1);
    if (Platform.environment['CRISP_WRITER_TABLE_SORT_FIXTURE']
        case final path?) {
      File(path).writeAsBytesSync(bytes);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
