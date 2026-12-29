import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

void main() {
  test('a list from another sheet offers and takes its cells', () {
    final book = SmlWorkbook(
      sheets: [
        SmlWorksheet(name: 'Data', sheetId: 1),
        SmlWorksheet(name: 'Lists', sheetId: 2),
      ],
    );
    for (final (row, value) in ['Berlin', 'Wien', 2.5].indexed) {
      book.sheets.last.cell(SmlCellRef(0, row)).value = value;
    }
    book.firstSheet.validations.add(
      SmlDataValidation(
        range: SmlRange.parse('A1:A5'),
        kind: SmlValidationKind.list,
        formula1: r'Lists!$A$1:$A$3',
      ),
    );
    final controller = SheetEditorController(
      workbook: book,
      formulaLocale: 'de_DE',
    );
    addTearDown(controller.dispose);
    const cell = SmlCellRef(0, 1);
    final items = controller.validationItems(cell);
    expect(items.take(2), ['Berlin', 'Wien']);
    controller.moveSelectionTo(cell);
    for (final item in items) {
      controller.applyValidationChoice(item);
      expect(controller.lastValidationError, isNull, reason: item);
    }
    expect(controller.sheet.cellA1('A2').value, 2.5);
    controller.applyValidationChoice('Paris');
    expect(controller.lastValidationError, isNotNull);
    expect(controller.sheet.cellA1('A2').value, 2.5);
  });
}
