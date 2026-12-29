import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

SheetEditorController _controller([Map<String, Object> cells = const {}]) {
  final book = SmlWorkbook();
  for (final MapEntry(:key, :value) in cells.entries) {
    book.firstSheet.cellA1(key).value = value;
  }
  final controller = SheetEditorController(workbook: book);
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('all selected rows go, and formulas follow', () {
    final controller = _controller({'A1': 1, 'A2': 2, 'A3': 3, 'A4': 4});
    final sheet = controller.sheet;
    sheet.cellA1('B4').formula = 'A4+A1';
    controller.selection
      ..selectCell(const SmlCellRef(0, 1))
      ..extendTo(const SmlCellRef(0, 2));
    controller.deleteSheetRows();
    expect(sheet.cellA1('A2').value, 4);
    expect(sheet.cellA1('B2').formula, 'A2+A1');
    controller.undo();
    expect(sheet.cellA1('A3').value, 3);
    expect(sheet.cellA1('B4').formula, 'A4+A1');
  });

  test('redo keeps what was typed after inserting', () {
    final controller = _controller({'A1': 'a', 'A2': 'b'});
    controller.selection.selectCell(const SmlCellRef(0, 1));
    controller.insertSheetRows(after: false);
    controller
      ..beginCellEdit(initial: 'new', replace: true)
      ..commitCellEdit();
    expect(controller.sheet.cellA1('A2').asString, 'new');
    controller
      ..undo()
      ..undo();
    expect(controller.sheet.cellA1('A2').value, 'b');
    controller
      ..redo()
      ..redo();
    expect(controller.sheet.cellA1('A2').asString, 'new');
    expect(controller.sheet.cellA1('A3').value, 'b');
  });

  test('hidden columns are skipped, shown again and undone', () {
    final controller = _controller({'A1': 'a', 'B1': 'b', 'C1': 'c'});
    final sheet = controller.sheet;
    final width = sheet.columnLeft(3);
    controller.selection.selectCell(const SmlCellRef(1, 0));
    controller.setColumnsHidden(true);
    expect(sheet.isColumnHidden(1), isTrue);
    expect(sheet.columnLeft(3), lessThan(width));
    controller.selection.selectCell(const SmlCellRef(0, 0));
    controller.moveSelection(1, 0);
    expect(controller.selection.focus.col, 2);
    controller.selection
      ..selectCell(const SmlCellRef(0, 0))
      ..extendTo(const SmlCellRef(2, 0));
    expect(controller.hasHidden(rows: false), isTrue);
    controller.setColumnsHidden(false);
    expect(sheet.isColumnHidden(1), isFalse);
    expect(sheet.columnLeft(3), width);
    controller.undo();
    expect(sheet.isColumnHidden(1), isTrue);
  });

  test('protection keeps hidden columns hidden unless the file allows it', () {
    final controller = _controller({'A1': 'a', 'B1': 'b', 'C1': 'c'});
    final sheet = controller.sheet;
    sheet.setColumnHidden(1, hidden: true);
    controller.selection
      ..selectCell(const SmlCellRef(0, 0))
      ..extendTo(const SmlCellRef(2, 0));
    sheet.protection = SmlSheetProtection();
    controller.setColumnsHidden(false);
    expect(sheet.isColumnHidden(1), isTrue);
    expect(controller.lastValidationError, isNotNull);
    sheet.protection = SmlSheetProtection(
      nativeAttributes: const {'formatColumns': '0', 'deleteColumns': '0'},
    );
    controller.setColumnsHidden(false);
    expect(sheet.isColumnHidden(1), isFalse);
    // Locked cells stay even where deleting columns is allowed.
    controller.deleteSheetCols();
    expect(sheet.cellA1('A1').value, 'a');
    for (final ref in ['A1', 'B1', 'C1']) {
      sheet.cellA1(ref).locked = false;
    }
    controller.deleteSheetCols();
    expect(sheet.cellA1('A1').value, isNull);
  });
}
