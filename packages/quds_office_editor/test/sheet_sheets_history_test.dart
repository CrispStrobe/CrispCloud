import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  SheetEditorController open() {
    final controller = SheetEditorController(
      workbook: SmlWorkbook(
        sheets: [
          for (final (index, name) in ['A', 'B', 'C'].indexed)
            SmlWorksheet(name: name, sheetId: index + 1)
              ..cellA1('A1').value = index,
        ],
      ),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  String names(SheetEditorController controller) =>
      controller.workbook.sheets.map((sheet) => sheet.name).join();

  test('changes in cells and of sheets are undone in turn', () {
    final controller = open()..setActiveSheet(1);
    controller
      ..beginCellEdit(initial: 'typed', replace: true)
      // What is still being typed belongs to the sheet that goes.
      ..deleteSheet(1);
    expect(names(controller), 'AC');
    expect(controller.sheet.name, 'C');
    controller.setSelectionFontBold(true);
    controller
      ..undo()
      ..undo();
    expect(names(controller), 'ABC');
    expect(controller.sheet.name, 'B');
    expect(controller.sheet.cellA1('A1').value, 'typed');
    controller.undo();
    expect(controller.sheet.cellA1('A1').value, 1);
    controller
      ..redo()
      ..redo()
      ..redo();
    expect(names(controller), 'AC');
    expect(controller.sheet.cellA1('A1').fontBold, isTrue);
  });

  test('deleting another sheet leaves the view where it is', () {
    final controller = open()..setActiveSheet(2);
    controller.selection.selectCell(SmlCellRef.parse('B2'));
    controller.deleteSheet(0);
    expect(controller.sheet.name, 'C');
    expect(controller.activeSheetIndex, 1);
    expect(controller.selection.focus.a1, 'B2');
    controller.moveSheet(1, 0);
    expect(names(controller), 'CB');
    expect(controller.selection.focus.a1, 'B2');
  });

  test('hidden sheets are passed over, and one always stays', () {
    final controller = open()..setSheetHidden(1, true);
    controller.showNextSheet();
    expect(controller.sheet.name, 'C');
    controller.showNextSheet();
    expect(controller.sheet.name, 'C');
    controller.showNextSheet(previous: true);
    expect(controller.sheet.name, 'A');
    controller.setSheetHidden(0, true);
    expect(controller.sheet.name, 'C');
    controller
      ..setSheetHidden(2, true)
      ..deleteSheet(2);
    expect(names(controller), 'ABC');
    expect(controller.sheet.hidden, isFalse);
    controller
      ..undo()
      ..undo();
    expect(controller.workbook.sheets.any((sheet) => sheet.hidden), isFalse);
  });
}
