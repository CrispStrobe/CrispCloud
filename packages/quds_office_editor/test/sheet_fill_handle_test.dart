import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

SheetEditorController _controller(Map<String, Object?> cells) {
  final book = SmlWorkbook();
  for (final MapEntry(:key, :value) in cells.entries) {
    final cell = book.firstSheet.cellA1(key);
    value is String && value.startsWith('=')
        ? cell.formula = value
        : cell.value = value;
  }
  FormulaEvaluator.recalculate(book);
  final controller = SheetEditorController(workbook: book);
  addTearDown(controller.dispose);
  return controller;
}

void _select(SheetEditorController controller, String range) {
  final area = SmlRange.parse(range);
  controller.selection
    ..selectCell(area.start)
    ..extendTo(area.end);
  controller.refresh();
}

List<Object?> _values(SheetEditorController controller, List<String> cells) => [
  for (final cell in cells)
    controller.sheet.cellOrNull(SmlCellRef.parse(cell))?.value,
];

SmlRange _range(String text) => SmlRange.parse(text);

void main() {
  test('cells are continued to every side as one step', () {
    final c = _controller({
      'B2': 1,
      'B3': 2,
      'C2': '=B2*10',
      'C3': '=B3*10',
      'B6': 'old',
    });
    c.fillFrom(_range('B2:C3'), _range('B2:C6'));
    expect(_values(c, ['B4', 'B5', 'B6']), [3, 4, 5]);
    expect(c.sheet.cellA1('C6').formula, '=B6*10');
    expect(c.sheet.cellA1('C6').value, 50);
    expect(c.selection.range.end.a1, 'C6');
    c.undo();
    expect(_values(c, ['B4', 'B6']), [null, 'old']);

    c.fillFrom(_range('B2:B3'), _range('B1:B3'));
    expect(_values(c, ['B1']), [0]);
    c.fillFrom(_range('B2'), _range('A2:B2'));
    expect(_values(c, ['A2']), [1]);
    c.fillFrom(_range('B2'), _range('B2:D2'), mode: SmlFillMode.series);
    expect(_values(c, ['C2', 'D2']), [2, 3]);
  });

  test('rows that a filter hides are passed over', () {
    final c = _controller({
      'A1': 'h',
      'A2': 'x',
      'A3': 'y',
      'A4': 'x',
      'B2': 1,
    });
    _select(c, 'A1:A4');
    c.filterSelection(hide: {'y'});
    expect(c.sheet.autoFilter!.isRowHidden(c.sheet, 2), isTrue);
    c.fillFrom(_range('B2'), _range('B2:B4'), mode: SmlFillMode.series);
    expect(_values(c, ['B3', 'B4']), [null, 2]);
  });

  test('locked cells keep what they have', () {
    final c = _controller({'A1': 1, 'A2': 2, 'A4': 'keep'});
    c.sheet.cellA1('A3').locked = false;
    c.protectSheet();
    c.fillFrom(_range('A1:A2'), _range('A1:A4'));
    expect(_values(c, ['A3', 'A4']), [3, 'keep']);
    expect(c.lastValidationError, SheetEditorController.protectedMessage);
  });

  test('the command fills the empty cells of the selection', () {
    final c = _controller({'A1': 'Monday', 'B1': 5, 'C1': 1, 'C2': 3});
    _select(c, 'A1:C4');
    c.fillSeries();
    expect(_values(c, ['A2', 'A4']), ['Tuesday', 'Thursday']);
    expect(_values(c, ['B2', 'B4']), [6, 8]);
    expect(_values(c, ['C3', 'C4']), [5, 7]);
    _select(c, 'B1:E1');
    c.sheet.cellA1('C1').value = null;
    c.fillSeries();
    expect(_values(c, ['C1', 'D1', 'E1']), [6, 7, 8]);
  });

  for (final rtl in [false, true]) {
    testWidgets('the corner of the selection fills${rtl ? ' in RTL' : ''}', (
      tester,
    ) async {
      final c = _controller({'A1': 1, 'A2': 2, 'B1': 7});
      c.sheet.rightToLeft = rtl;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: QudsSheetEditor(controller: c)),
        ),
      );
      await tester.pumpAndSettle();
      final grid = tester.renderObject<RenderSheetGrid>(
        find.byWidgetPredicate((widget) => widget is SheetGrid),
      );
      _select(c, 'A1:A2');
      await tester.pump();
      Offset corner() => grid.localToGlobal(grid.fillHandle!.center);
      final width = c.sheet.columnWidth(0) * c.viewport.scale;
      final height = c.sheet.rowHeightAt(1) * c.viewport.scale;

      final drag = await tester.startGesture(
        corner(),
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveBy(Offset(rtl ? 5 : -5, height - 4));
      await drag.moveBy(Offset(0, height * 2));
      await tester.pump();
      // Nothing is written while it is dragged.
      expect(_values(c, ['A3']), [null]);
      await drag.up();
      await tester.pumpAndSettle();
      expect(_values(c, ['A3', 'A4', 'A5']), [3, 4, 5]);
      expect(c.selection.range.end.a1, 'A5');

      // Across, a single number is copied, and with Ctrl it is counted up.
      c.moveSelectionTo(SmlCellRef.parse('B1'));
      await tester.pump();
      for (final (control, expected) in [
        (false, [7, 7]),
        (true, [8, 9]),
      ]) {
        c.moveSelectionTo(SmlCellRef.parse('B1'));
        await tester.pump(const Duration(milliseconds: 500));
        if (control) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        }
        final across = await tester.startGesture(
          corner(),
          kind: PointerDeviceKind.mouse,
        );
        await across.moveBy(Offset((rtl ? -1 : 1) * width, -4));
        await across.moveBy(Offset((rtl ? -1 : 1) * width * 0.7, 0));
        await across.up();
        if (control) {
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        }
        await tester.pumpAndSettle();
        expect(_values(c, ['C1', 'D1']), expected, reason: 'Ctrl: $control');
      }
    });
  }

  testWidgets('two taps on the corner fill beside the neighbor', (
    tester,
  ) async {
    final c = _controller({
      for (var row = 1; row <= 40; row++) 'A$row': row,
      'B1': '=A1*2',
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: QudsSheetEditor(controller: c)),
      ),
    );
    c.moveSelectionTo(SmlCellRef.parse('B1'));
    await tester.pumpAndSettle();
    final grid = tester.renderObject<RenderSheetGrid>(
      find.byWidgetPredicate((widget) => widget is SheetGrid),
    );
    // The corner stays in sight if the end of the selection is hidden.
    final corner = grid.fillHandle;
    c.sheet.setColumnHidden(2, hidden: true);
    c.sheet.hiddenRows.add(1);
    _select(c, 'B1:C2');
    await tester.pump();
    expect(grid.fillHandle, corner);
    c.sheet.hiddenRows.clear();
    c.moveSelectionTo(SmlCellRef.parse('B1'));
    await tester.pump();

    final at = grid.localToGlobal(grid.fillHandle!.center);
    await tester.tapAt(at, kind: PointerDeviceKind.mouse);
    await tester.tapAt(at, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(_values(c, ['B2', 'B40', 'B41']), [4, 80, null]);
  });
}
