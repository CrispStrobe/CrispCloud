import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

void main() {
  test('opens a workbook at its authored zoom, position and selection', () {
    final sheet = SmlWorksheet(name: 'Budget', sheetId: 1)
      ..viewZoomPercent = 125
      ..viewTopLeft = const SmlCellRef(0, 12)
      ..viewSelection = const SmlCellRef(3, 38)
      ..importedDefaultRowHeightPx = 18;
    sheet.cellA1('D39').value = 123;
    final bytes = SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet]));
    final controller = SheetEditorController.fromBytes(bytes);
    addTearDown(controller.dispose);
    expect(controller.viewport.scale, 1.25);
    expect(controller.viewport.origin, const Offset(0, 270));
    expect(controller.activeCell.a1, 'D39');
    expect(num.tryParse(controller.formulaBarText), 123);
    expect(controller.sheet.rowHeightAt(4), 18);
  });

  test('opens the active tab at its scrolled frozen pane', () {
    final first = SmlWorksheet(name: 'First', sheetId: 1)
      ..viewTabSelected = true;
    final second = SmlWorksheet(name: 'Second', sheetId: 2)
      ..viewTabSelected = true
      ..freezeRows = 2
      ..freezeCols = 1
      ..importedFrozenPaneTopLeft = const SmlCellRef(4, 133)
      ..viewSelection = const SmlCellRef(6, 139)
      ..viewZoomPercent = 125
      ..importedDefaultRowHeightPx = 18;
    final source = SheetSerializer().write(
      SmlWorkbook(sheets: [first, second]),
    );
    final book = source.getPart('/xl/workbook.xml')!;
    book.writeText(
      book.readText().replaceFirst(
        '<sheets>',
        '<bookViews><workbookView activeTab="1"/></bookViews><sheets>',
      ),
    );
    final controller = SheetEditorController.fromBytes(source.save());
    addTearDown(controller.dispose);
    expect(controller.activeSheetIndex, 1);
    expect(controller.sheet.freezeRows, 2);
    expect(controller.sheet.freezeCols, 1);
    expect(controller.activeCell.a1, 'G140');
    expect(
      controller.viewport.origin,
      Offset(
        (controller.sheet.columnLeft(4) - controller.sheet.columnLeft(1)) *
            1.25,
        (133 - 2) * 18 * 1.25,
      ),
    );
  });

  testWidgets('the sheet editor gives the active cell an editable fx bar', (
    tester,
  ) async {
    final controller = SheetEditorController(
      workbook: SmlWorkbook(
        sheets: <SmlWorksheet>[
          SmlWorksheet(name: 'Sheet1', sheetId: 1)..cellA1('A1').value = 5,
        ],
      ),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 600,
            child: QudsSheetEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();
    final cell = controller.activeCell;

    expect(find.text('fx'), findsOneWidget);
    final bar = find.byKey(const ValueKey<String>('sheet-formula-input'));
    expect(bar, findsOneWidget);
    final field = tester.widget<EditableText>(bar);
    expect(field.controller.text, controller.formulaBarText);

    await tester.tap(bar);
    await tester.pump();
    expect(field.focusNode.hasPrimaryFocus, isTrue);
    tester.testTextInput.enterText('=2+3');
    await tester.pump();
    expect(controller.formulaBarText, '=2+3');
    // The draft belongs to the formula bar until it is committed.
    expect(controller.sheet.cell(cell).formula, isNot('=2+3'));

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(controller.sheet.cell(cell).formula, '=2+3');
    expect(tester.takeException(), isNull);
  });
}
