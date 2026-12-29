import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

void main() {
  SheetEditorController sheetOf(Map<String, Object> cells, {String? locale}) {
    final book = SmlWorkbook(styles: SmlStyleSheet())..formulaLocale = locale;
    for (final MapEntry(key: ref, :value) in cells.entries) {
      final cell = book.firstSheet.cellA1(ref);
      if (value is String && value.startsWith('=')) {
        cell.formula = value.substring(1);
      } else {
        cell.value = value;
      }
    }
    FormulaEvaluator.recalculate(book);
    final controller = SheetEditorController(workbook: book);
    addTearDown(controller.dispose);
    return controller;
  }

  Map<String, Object?> values(SheetEditorController controller) => {
    for (final cell in controller.sheet.allCells)
      if (cell.hasContent) cell.ref.a1: cell.formula ?? cell.value,
  };

  test('numbers stay numbers, and one undo brings all back', () {
    final controller = sheetOf({
      'A1': 120,
      'A2': 'Room 12',
      'A3': '=A1+92',
      'A4': '0012',
      'B1': 12.5,
    });
    controller.workbook.sheets.add(
      SmlWorksheet(name: 'Two', sheetId: 2)..cellA1('A1').value = '12',
    );
    final before = values(controller);
    expect(
      controller
          .find(const OfficeFindOptions(query: '12'))
          .map((hit) => '${hit.sheetName}!${hit.a1}'),
      [
        'Sheet1!A1',
        'Sheet1!B1',
        'Sheet1!A2',
        'Sheet1!A3',
        'Sheet1!A4',
        'Two!A1',
      ],
    );
    expect(
      controller.replaceAll(
        const OfficeFindOptions(query: '12', replaceWith: '34'),
      ),
      5,
    );
    // The result of a formula is not its own text.
    expect(values(controller), {
      'A1': 340,
      'A2': 'Room 34',
      'A3': 'A1+92',
      'A4': '0034',
      'B1': 34.5,
    });
    expect(controller.sheet.cellA1('A3').value, 432);
    controller.undo();
    expect(values(controller), before);
    expect(controller.workbook.sheets.last.cellA1('A1').value, '12');
    controller.redo();
    expect(controller.sheet.cellA1('A1').value, 340);
  });

  test('dates and amounts are found as shown and as typed', () {
    final controller = sheetOf({'A1': 46384, 'A2': 1234.5}, locale: 'de_DE');
    final styles = controller.workbook.styles!;
    controller.sheet.cellA1('A1').styleIndex = styles.xfFor(
      numFmtCode: 'dd.mm.yyyy',
    );
    controller.sheet.cellA1('A2').styleIndex = styles.xfFor(
      numFmtCode: '#,##0.00 "€"',
    );
    int found(String query) =>
        controller.find(OfficeFindOptions(query: query)).length;
    expect(found('46384'), 0);
    expect(found('.12.2026'), 1);
    expect(found('1.234,50 €'), 1);
    expect(found('1234,5'), 1);
    controller.replaceAll(
      const OfficeFindOptions(query: '.12.2026', replaceWith: '.12.2027'),
    );
    expect(controller.sheet.cellA1('A1').value, 46384 + 365);
  });

  test('signs that kept a number a text can be taken away', () {
    final controller = sheetOf({'A1': '12 pcs', 'A2': 'x007', 'A3': 'pcs'});
    controller.replaceAll(const OfficeFindOptions(query: ' pcs'));
    expect(controller.sheet.cellA1('A1').value, 12);
    controller
      ..replaceAll(const OfficeFindOptions(query: 'pcs'))
      ..replaceAll(const OfficeFindOptions(query: 'x'));
    expect(controller.sheet.cellA1('A3').hasContent, isFalse);
    // This one would lose digits.
    expect(controller.sheet.cellA1('A2').value, '007');
  });

  test('locked cells and hidden sheets keep what they have', () {
    final controller = sheetOf({'A1': 'old', 'A2': 'old'});
    controller.sheet
      ..cellA1('A2').locked = false
      ..protection = SmlSheetProtection();
    controller.workbook.sheets.add(
      SmlWorksheet(name: 'Two', sheetId: 2)
        ..hidden = true
        ..cellA1('A1').value = 'old',
    );
    const options = OfficeFindOptions(query: 'old', replaceWith: 'new');
    expect(controller.find(options), hasLength(2));
    expect(controller.replaceAll(options), 1);
    expect(
      controller.lastValidationError,
      SheetEditorController.protectedMessage,
    );
    expect(values(controller), {'A1': 'old', 'A2': 'new'});
    expect(controller.workbook.sheets.last.cellA1('A1').value, 'old');
  });

  test('replacing one goes on with the next', () {
    final controller = sheetOf({
      'A1': 'a',
      'A2': 'a',
      'A3': '="a"&1',
      'A4': 'a',
    });
    const options = OfficeFindOptions(query: 'a', replaceWith: 'aa');
    controller.find(options);
    controller.replaceCurrent();
    expect(controller.findSession.current!.a1, 'A2');
    controller.findNext();
    // The result of a formula cannot be replaced and is passed over.
    expect(controller.replaceCurrent(), 0);
    expect(controller.findSession.current!.a1, 'A4');
    controller.replaceCurrent();
    expect(controller.findSession.current!.a1, 'A1');
    expect(controller.sheet.cellA1('A2').value, 'a');
  });

  test('replacing in slides can be undone, cell by cell', () {
    final controller = SlideEditorController();
    addTearDown(controller.dispose);
    final slide = controller.slide
      ..notes = 'red'
      ..shapes.addAll([
        PmlShape(id: 2, name: 'Text', text: 'red'),
        PmlShape(
          id: 3,
          name: 'Table',
          table: PmlTable.grid(rows: 1, cols: 2)
            ..rows[0][0].text = 'red'
            ..rows[0][1].text = 'red',
        ),
      ]);
    List<String> texts() => [
      slide.notes,
      slide.shapes[slide.shapes.length - 2].text,
      for (final cell in slide.shapes.last.table!.rows[0]) cell.text,
    ];
    const options = OfficeFindOptions(query: 'red', replaceWith: 'blue');
    final hits = controller.find(options);
    expect(hits, hasLength(4));
    controller.replace(options, only: hits.last);
    expect(texts(), ['red', 'red', 'red', 'blue']);
    controller.undo();
    expect(controller.replaceAll(options), 4);
    expect(texts(), ['blue', 'blue', 'blue', 'blue']);
    controller.undo();
    expect(texts(), ['red', 'red', 'red', 'red']);
  });
}
