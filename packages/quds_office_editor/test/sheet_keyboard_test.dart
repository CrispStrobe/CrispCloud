import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

SheetEditorController _controller(
  Map<String, Object> cells, {
  String locale = 'en_US',
}) {
  final book = SmlWorkbook();
  for (final MapEntry(:key, :value) in cells.entries) {
    final cell = book.firstSheet.cellA1(key)..value = value;
    if (value is num) cell.type = SmlCellType.number;
  }
  final controller = SheetEditorController(
    workbook: book,
    formulaLocale: locale,
  );
  addTearDown(controller.dispose);
  return controller;
}

void _select(SheetEditorController controller, String range) {
  final parts = range.split(':');
  controller.selection.selectCell(SmlCellRef.parse(parts.first));
  controller.selection.extendTo(SmlCellRef.parse(parts.last));
}

void main() {
  test('F4 fixes the reference at the caret', () {
    String? cycled(String formula, int caret) =>
        FormulaRefShift.cycle(formula, caret)?.formula;
    var text = '=A1+Lists!B2:C3';
    final seen = <String>[];
    for (var i = 0; i < 4; i++) {
      text = cycled(text, 2)!;
      seen.add(text.split('+').first);
    }
    expect(seen, [r'=$A$1', r'=A$1', r'=$A1', '=A1']);
    final range = FormulaRefShift.cycle(text, text.length)!;
    expect(range.formula, r'=A1+Lists!$B$2:$C$3');
    expect(range.caret, range.formula.length);
    expect(cycled('=LOG10(5)', 6), isNull);
    expect(cycled('="A1"', 4), isNull);
  });

  test('totals find the numbers above, before or in the selection', () {
    final controller = _controller({
      'A1': 'Head',
      'A2': 1,
      'A3': 2,
      'B2': 5,
      'B3': 6,
      'D1': 'text',
    });
    final sheet = controller.sheet;
    controller.moveSelectionTo(SmlCellRef.parse('A4'));
    controller.insertTotals();
    expect(controller.cellEditor.formulaBar, '=SUM(A2:A3)');
    controller.cancelCellEdit();
    controller.moveSelectionTo(SmlCellRef.parse('C3'));
    controller.insertTotals('MAX');
    expect(controller.cellEditor.formulaBar, '=MAX(A3:B3)');
    controller.cancelCellEdit();
    controller.moveSelectionTo(SmlCellRef.parse('F9'));
    controller.insertTotals();
    expect(controller.cellEditor.formulaBar, '=SUM()');
    expect(controller.cellEditor.caretIndex, 5);
    controller.cancelCellEdit();

    _select(controller, 'A2:B4');
    controller.insertTotals();
    expect(sheet.cellA1('A4').formula, '=SUM(A2:A3)');
    expect(sheet.cellA1('B4').value, 11);
    controller.undo();
    expect(sheet.cellA1('A4').formula, isNull);
    expect(sheet.cellA1('B4').formula, isNull);

    // The full selection gets its totals below, unless something is there.
    _select(controller, 'A2:B3');
    controller.insertTotals();
    expect(sheet.cellA1('A4').value, 3);
    _select(controller, 'A2:B3');
    controller.insertTotals('MIN');
    expect(controller.lastValidationError, isNotNull);
    expect(sheet.cellA1('A4').formula, '=SUM(A2:A3)');
  });

  test('Ctrl+Enter writes into all selected cells', () {
    final controller = _controller({'A1': 2, 'A2': 3, 'A3': 4});
    final sheet = controller.sheet;
    _select(controller, 'B1:B3');
    controller.beginCellEdit(initial: '=A1*10', replace: true);
    controller.commitEditToSelection();
    expect(
      [
        for (final cell in ['B1', 'B2', 'B3']) sheet.cellA1(cell).value,
      ],
      [20, 30, 40],
    );
    controller.undo();
    expect(sheet.cellA1('B1').value, isNull);
    expect(sheet.cellA1('B3').value, isNull);
  });

  test("today's date is written as in the region", () {
    for (final (locale, text) in [
      ('de_DE', '28.12.2026'),
      ('en_US', '12/28/2026'),
      ('ar_EG', null),
      ('fa_IR', null),
      ('he_IL', '28.12.2026'),
    ]) {
      final controller = _controller({}, locale: locale);
      controller.insertNow(now: DateTime(2026, 12, 28, 14, 30));
      if (text != null) expect(controller.cellEditor.formulaBar, text);
      controller.commitCellEdit();
      expect(controller.sheet.cellA1('A1').value, 46384, reason: locale);
      controller.moveSelectionTo(SmlCellRef.parse('A2'));
      controller.insertNow(time: true, now: DateTime(2026, 12, 28, 14, 30));
      controller.commitCellEdit();
      expect(
        controller.sheet.cellA1('A2').value,
        closeTo(14.5 / 24, 1e-9),
        reason: locale,
      );
    }
  });

  test('Delete leaves locked cells of a protected sheet alone', () {
    final controller = _controller({'A1': 'locked', 'A2': 'open'});
    final sheet = controller.sheet;
    sheet.cellA1('A2').locked = false;
    sheet.protection = SmlSheetProtection();
    controller.clearSelectedCells();
    expect(sheet.cellA1('A1').value, 'locked');
    expect(controller.lastValidationError, isNotNull);
    controller.moveSelectionTo(SmlCellRef.parse('A2'));
    controller.clearSelectedCells();
    expect(sheet.cellA1('A2').value, isNull);
  });

  testWidgets('Enter and Tab stay in a selection', (tester) async {
    final controller = _controller({});
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QudsSheetEditor(controller: controller, focusNode: focus),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    controller.sheet.hiddenRows.add(2);
    _select(controller, 'C4:B2');
    // Where the selection began, not its corner.
    expect(controller.activeCell.a1, 'C4');
    final seen = <String>[];
    for (var i = 0; i < 4; i++) {
      controller.beginCellEdit(initial: '$i', replace: true);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      seen.add(controller.activeCell.a1);
    }
    expect(seen, ['B2', 'B4', 'C2', 'C4']);
    expect(controller.selection.range.maxRow, 3);
    expect(controller.sheet.cellA1('C4').value, 0);
    expect(controller.sheet.cellA1('B2').value, 1);
    expect(controller.sheet.cellA1('C2').value, 3);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    expect(controller.activeCell.a1, 'B2');
    // An arrow key leaves the selection from the active cell.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    expect(controller.selection.range.isSingleCell, isTrue);
    expect(controller.activeCell.a1, 'B4');
  });

  testWidgets('Enter after Tab goes to the start of the next row', (
    tester,
  ) async {
    final controller = _controller({'B9': 1});
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QudsSheetEditor(controller: controller, focusNode: focus),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }

    controller.moveSelectionTo(SmlCellRef.parse('B2'));
    await press(LogicalKeyboardKey.tab);
    await press(LogicalKeyboardKey.tab);
    expect(controller.activeCell.a1, 'D2');
    await press(LogicalKeyboardKey.enter);
    expect(controller.activeCell.a1, 'B3');
    await press(LogicalKeyboardKey.enter);
    expect(controller.activeCell.a1, 'B4');
    // Going elsewhere forgets the start.
    await press(LogicalKeyboardKey.tab);
    controller.moveSelectionTo(SmlCellRef.parse('F6'));
    await press(LogicalKeyboardKey.enter);
    expect(controller.activeCell.a1, 'F7');

    controller.moveSelectionTo(SmlCellRef.parse('B10'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await press(LogicalKeyboardKey.equal);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    expect(controller.cellEditor.formulaBar, '=SUM(B9)');
    await press(LogicalKeyboardKey.enter);
    expect(controller.sheet.cellA1('B10').value, 1);
  });
}
