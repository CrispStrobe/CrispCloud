import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  SheetEditorController protected([Map<String, String> allowed = const {}]) {
    final book = SmlWorkbook(styles: SmlStyleSheet());
    final sheet = book.firstSheet;
    for (final (row, value) in ['Name', 'b', 'a', 'b'].indexed) {
      sheet.cell(SmlCellRef(0, row))
        ..value = value
        ..locked = false;
    }
    sheet
      ..cellA1('C1').value = 'locked'
      ..autoFilter = SmlAutoFilter(range: SmlRange.parse('A1:A4'))
      ..comments.add(SmlComment(ref: SmlCellRef.parse('A1'), text: 'note'))
      ..drawings.add(
        SmlDrawing(
          visual: OfficeVisual(kind: OfficeVisualKind.chartBar, title: 'x'),
          col: 4,
          row: 1,
        ),
      )
      ..protection = SmlSheetProtection(nativeAttributes: allowed);
    final controller = SheetEditorController(workbook: book);
    addTearDown(controller.dispose);
    controller.selection
      ..selectCell(SmlCellRef.parse('A1'))
      ..extendTo(SmlCellRef.parse('A4'));
    return controller;
  }

  void refused(SheetEditorController controller, void Function() change) {
    final revision = controller.contentRevision;
    controller.lastValidationError = null;
    change();
    expect(
      controller.lastValidationError,
      SheetEditorController.protectedMessage,
    );
    expect(controller.contentRevision, revision);
  }

  test('a protected sheet refuses what its file does not allow', () {
    final controller = protected({'objects': '1'});
    controller.selectDrawing(0);
    for (final change in <void Function()>[
      () => controller.setSelectionFontBold(true),
      () => controller.setSelectionFillRgb('FF0000'),
      () => controller.setSelectionFontRgb('FF0000'),
      controller.clearSelectionFormatting,
      controller.mergeAndCenter,
      controller.sortSelection,
      () => controller.hideFilterValues(0, {'a'}),
      controller.clearFilter,
      controller.removeDuplicatesInSelection,
      () => controller.addConditionalFormat(
        SmlConditionalRule(
          kind: SmlConditionalKind.duplicate,
          range: SmlRange.parse('A1:A4'),
        ),
      ),
      controller.addTable,
      () => controller.setCellComment('new'),
      controller.deleteSelectedDrawing,
      () => controller.addDrawing(
        SmlDrawing(
          visual: OfficeVisual(kind: OfficeVisualKind.chartBar, title: 'y'),
          col: 1,
          row: 1,
        ),
      ),
    ]) {
      refused(controller, change);
    }
  });

  test('a protected sheet lets through what its file allows', () {
    final controller = protected({
      'formatCells': '0',
      'sort': '0',
      'autoFilter': '0',
    });
    controller.setSelectionFontBold(true);
    expect(controller.sheet.cellA1('A2').fontBold, isTrue);
    controller.sortSelection();
    expect(controller.sheet.cellA1('A2').value, 'a');
    controller.hideFilterValues(0, {'a'});
    expect(controller.sheet.autoFilter!.isRowHidden(controller.sheet, 1), true);
    controller.setCellComment('new');
    expect(controller.sheet.comments.single.text, 'new');
    expect(controller.lastValidationError, isNull);
    // Locked cells cannot be sorted all the same.
    refused(
      controller,
      () => controller.sortSelection(range: SmlRange.parse('A1:C4')),
    );
  });

  test('pasted cells take neither format nor lock of others', () async {
    final controller = protected();
    controller.sheet.cellA1('C1').fontBold = true;
    controller.selection.selectCell(SmlCellRef.parse('C1'));
    await controller.copyToClipboard();
    controller.selection.selectCell(SmlCellRef.parse('A2'));
    await controller.pasteFromClipboard();
    final cell = controller.sheet.cellA1('A2');
    expect(cell.value, 'locked');
    expect((cell.fontBold, cell.locked), (false, false));
  });

  test('a picture on a sheet can be undone', () {
    final controller = SheetEditorController();
    addTearDown(controller.dispose);
    final drawing = SmlDrawing(
      visual: OfficeVisual(kind: OfficeVisualKind.chartBar, title: 'x'),
      col: 1,
      row: 1,
    );
    controller.addDrawing(drawing);
    expect(controller.isDirty, isTrue);
    expect(controller.selectedDrawing, drawing);
    controller.undo();
    expect(controller.sheet.drawings, isEmpty);
    controller.redo();
    expect(controller.sheet.drawings.single, drawing);
  });
}
