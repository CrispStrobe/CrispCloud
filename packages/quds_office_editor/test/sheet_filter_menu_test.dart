import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

SheetEditorController _controller(List<List<Object?>> rows) {
  final book = SmlWorkbook();
  for (final (r, row) in rows.indexed) {
    for (final (c, value) in row.indexed) {
      if (value != null) book.firstSheet.cell(SmlCellRef(c, r)).value = value;
    }
  }
  return SheetEditorController(workbook: book);
}

List<String> _column(SheetEditorController c, int col, int rows) => [
  for (var r = 0; r < rows; r++)
    c.sheet.cellOrNull(SmlCellRef(col, r))?.asString ?? '',
];

List<int> _hidden(SheetEditorController c, int rows) => [
  for (var r = 0; r < rows; r++)
    if (c.sheet.rowHeightAt(r) == 0) r,
];

Future<void> _altDown(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  await tester.pumpAndSettle();
}

Future<void> _show(
  WidgetTester tester,
  SheetEditorController controller, {
  OfficeSurfaceConfig config = const OfficeSurfaceConfig(autofocus: true),
}) async {
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.linux),
      home: Scaffold(
        body: QudsSheetEditor(controller: controller, config: config),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

final _menu = find.byKey(const ValueKey('sheet-filter-menu'));

void main() {
  testWidgets('values are chosen, searched and sorted in the menu', (
    tester,
  ) async {
    final c = _controller([
      ['Ort', 'n'],
      ['Köln', 1],
      ['Αθήνα', 2],
      ['Köln', 3],
      [null, 4],
      ['Bonn', 5],
    ]);
    await _show(tester, c);
    c.moveSelectionTo(const SmlCellRef(0, 0));
    c.filterSelection();
    await tester.pumpAndSettle();
    expect(c.sheet.autoFilter!.range.end.a1, 'B6');

    await _altDown(tester);
    expect(_menu, findsOneWidget);
    expect(find.descendant(of: _menu, matching: find.text('Ort')), findsOne);
    expect(find.text('(Blank)'), findsOneWidget);
    await tester.tap(find.text('Köln'));
    await tester.tap(find.text('(Blank)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(_menu, findsNothing);
    expect(_hidden(c, 6), [1, 3, 4]);

    // A search leaves only what it finds, however it is accented.
    await _altDown(tester);
    await tester.enterText(
      find.byKey(const ValueKey('sheet-filter-search')),
      'αθηνα',
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: _menu, matching: find.text('Bonn')),
      findsNothing,
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(_hidden(c, 6), [1, 3, 4, 5]);

    c.undo();
    expect(_hidden(c, 6), [1, 3, 4]);
    c.undo();
    expect(_hidden(c, 6), isEmpty);
    c.redo();
    expect(_hidden(c, 6), [1, 3, 4]);

    await tester.pumpAndSettle();
    await _altDown(tester);
    await tester.tap(find.text('Sort descending'));
    await tester.pumpAndSettle();
    expect(_column(c, 0, 6), ['Ort', 'Αθήνα', 'Köln', 'Köln', 'Bonn', '']);
    expect(_column(c, 1, 6), ['n', '2', '1', '3', '5', '4']);
    expect(_hidden(c, 6), [2, 3, 5]);
    c.clearFilter();
    expect(c.sheet.autoFilter, isNull);
    c.undo();
    expect(_hidden(c, 6), [2, 3, 5]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('each table of a sheet has a filter of its own', (tester) async {
    final c = _controller([
      ['Ort', null, 'Art', null, 'Frei'],
      ['Köln', null, 'x', null, '1'],
      ['Bonn', null, 'y', null, '2'],
      ['Köln', null, 'z', null, '3'],
    ]);
    await _show(tester, c);
    for (final col in [0, 2]) {
      c.moveSelectionTo(SmlCellRef(col, 0));
      c.addTable();
    }
    c.moveSelectionTo(const SmlCellRef(4, 0));
    expect(c.activeFilter, isNull);
    c.filterSelection();
    expect(c.activeFilter!.range.start.a1, 'E1');
    expect(c.sheet.filters, hasLength(3));

    // Each header opens the values of its own table.
    for (final (col, text) in [(0, 'Bonn'), (2, 'x'), (4, '3')]) {
      c.moveSelectionTo(SmlCellRef(col, 0));
      await tester.pumpAndSettle();
      await _altDown(tester);
      expect(find.descendant(of: _menu, matching: find.text(text)), findsOne);
      await tester.tap(find.descendant(of: _menu, matching: find.text(text)));
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(c.activeFilter!.hiddenIn(c.sheet, 0), {text});
    }
    expect(_hidden(c, 4), [1, 2, 3]);
    c.undo();
    expect(_hidden(c, 4), [1, 2]);
    c.undo();
    expect(_hidden(c, 4), [2]);
    c.redo();
    expect(_hidden(c, 4), [1, 2]);

    // Taking one filter away leaves the others.
    c.moveSelectionTo(const SmlCellRef(0, 1));
    c.clearFilter();
    expect(_hidden(c, 4), [1]);
    expect(c.activeFilter, isNull);
    expect(c.sheet.filters, hasLength(2));
    c.undo();
    expect(_hidden(c, 4), [1, 2]);
    expect(c.activeFilter!.hiddenIn(c.sheet, 0), {'Bonn'});
  });

  testWidgets('nothing chosen cannot be applied, and Escape leaves all', (
    tester,
  ) async {
    final c = _controller([
      ['x'],
      ['a'],
      ['b'],
    ]);
    await _show(
      tester,
      c,
      config: const OfficeSurfaceConfig(
        autofocus: true,
        strings: OfficeStrings.german,
      ),
    );
    c.filterSelection();
    await tester.pumpAndSettle();
    await _altDown(tester);
    await tester.tap(find.text('Alles auswählen'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Anwenden'))
          .onPressed,
      isNull,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_menu, findsNothing);
    expect(_hidden(c, 3), isEmpty);
  });

  testWidgets('a cell with a list shows it', (tester) async {
    final c = _controller([
      ['x'],
    ]);
    c.sheet.validations.add(
      SmlDataValidation(
        range: SmlRange.parse('B1:B2'),
        kind: SmlValidationKind.list,
        formula1: '"rot,grün,blau"',
      ),
    );
    await _show(tester, c);
    c.moveSelectionTo(const SmlCellRef(1, 0));
    await tester.pumpAndSettle();
    await _altDown(tester);
    await tester.tap(find.text('grün'));
    await tester.pumpAndSettle();
    expect(c.sheet.cellA1('B1').asString, 'grün');
    c.undo();
    expect(c.sheet.cellOrNull(const SmlCellRef(1, 0))?.asString ?? '', '');
  });

  test('commands leave rows alone that the filter hides', () async {
    final c = _controller([
      ['x'],
      ['a'],
      ['b'],
      ['a'],
    ]);
    addTearDown(c.dispose);
    c
      ..filterSelection()
      ..hideFilterValues(0, {'b'})
      ..moveSelectionTo(const SmlCellRef(0, 1))
      ..moveSelection(0, 1);
    expect(c.selection.focus.a1, 'A4');
    c.moveSelection(0, -1);
    expect(c.selection.focus.a1, 'A2');
    c.moveSelectionTo(const SmlCellRef(0, 3), extend: true);
    await c.copyToClipboard();
    expect((await OfficeClipboard.instance.read()).plain.trim(), 'a\na');
    c.setSelectionFillRgb('FF0000');
    expect(c.sheet.cellA1('A2').fillRgb, 'FF0000');
    expect(c.sheet.cellA1('A3').fillRgb, isNot('FF0000'));
    c.clearSelectedCells();
    expect(_column(c, 0, 4), ['x', '', 'b', '']);
  });

  test('removing duplicates can be undone', () {
    final c = _controller([
      ['x'],
      ['a'],
      ['A'],
      ['b'],
    ]);
    addTearDown(c.dispose);
    expect(c.removeDuplicatesInSelection(), 1);
    expect(_column(c, 0, 4), ['x', 'a', 'b', '']);
    c.undo();
    expect(_column(c, 0, 4), ['x', 'a', 'A', 'b']);
  });

  test('a cell deletes whole characters, and marks one by one', () {
    final c = _controller([
      ['x'],
    ]);
    addTearDown(c.dispose);
    c.beginCellEdit(initial: 'a😀שָׁ', replace: true);
    final editor = c.cellEditor..deleteBackward();
    expect(editor.formulaBar.length, 'a😀שָׁ'.length - 1);
    editor
      ..deleteBackward()
      ..deleteBackward();
    expect(editor.formulaBar, 'a😀');
    editor.moveCaret(-1);
    expect(editor.caretIndex, 1);
    editor.deleteForward();
    expect(editor.formulaBar, 'a');
  });

  test('Backspace in a document takes the last mark', () {
    final c = WordEditorController(document: WmlDocument.empty(text: 'שָׁ'));
    addTearDown(c.dispose);
    c.caret
      ..logicalIndex = 3
      ..collapseSelection();
    c.deleteSelectionOr(backward: true);
    expect(c.document.paragraphs.single.text, hasLength(2));
    c.deleteSelectionOr(backward: true);
    c.deleteSelectionOr(backward: true);
    expect(c.document.paragraphs.single.text, '');
  });
}
