import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

SheetEditorController _sheet() {
  final controller = SheetEditorController(
    workbook: SmlWorkbook(
      sheets: [
        SmlWorksheet(name: 'Data', sheetId: 1),
        SmlWorksheet(name: 'More', sheetId: 2),
      ],
    ),
  );
  addTearDown(controller.dispose);
  for (final (row, cells) in [
    ['Item', 'Price', 'Count'],
    ['Pens', '2', '10'],
    ['Books', '12', '3'],
  ].indexed) {
    for (final (col, text) in cells.indexed) {
      _type(controller, SmlCellRef(col, row).a1, text);
    }
  }
  return controller;
}

void _type(SheetEditorController controller, String cell, String text) {
  controller
    ..selection.selectCell(SmlCellRef.parse(cell))
    ..beginCellEdit(initial: text, replace: true)
    ..commitPendingEdits();
}

Object? _value(SheetEditorController controller, String cell) =>
    controller.sheet.cellOrNull(SmlCellRef.parse(cell))?.value;

String? _formula(SheetEditorController controller, String cell) =>
    controller.sheet.cellOrNull(SmlCellRef.parse(cell))?.formula;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a table takes the block of cells around the active one', () {
    final controller = _sheet();
    controller.selection.selectCell(SmlCellRef.parse('B2'));
    final table = controller.addTable(baseName: 'Tabelle')!;
    expect(table.name, 'Tabelle1');
    expect(table.range.end.a1, 'C3');
    expect(table.headerRow, isTrue);
    expect(controller.sheet.autoFilter!.range.end.a1, 'C3');
    expect(controller.activeTable, same(table));

    expect(controller.addTable(range: SmlRange.parse('C3:D9')), isNull);
    expect(
      controller.lastValidationError,
      SheetEditorController.tableOverlapMessage,
    );
    controller.undo();
    expect(controller.sheet.tables, isEmpty);
    expect(controller.sheet.autoFilter, isNull);
    controller.redo();
    expect(controller.sheet.tables.single, same(table));
  });

  test('a table grows with what is typed below and beside it', () {
    final controller = _sheet();
    final table = controller.addTable(range: SmlRange.parse('A1:C3'))!;
    _type(controller, 'D2', '=[@Price]*[@Count]');
    expect(table.range.end.a1, 'D3');
    expect(_value(controller, 'D1'), 'Column4');
    expect(_value(controller, 'D2'), 20);
    // The first formula of a column is for all of its rows.
    expect(_value(controller, 'D3'), 36);
    controller.undo();
    expect(_value(controller, 'D3'), isNull);
    expect(_value(controller, 'D2'), 20);
    controller.redo();
    expect(_formula(controller, 'D3'), '=[@Price]*[@Count]');

    _type(controller, 'F1', '=SUM(${table.name}[Count])');
    expect(_value(controller, 'F1'), 13);
    _type(controller, 'A4', 'Bags');
    expect(table.range.end.a1, 'D4');
    expect(controller.sheet.autoFilter!.range.end.a1, 'D4');
    expect(_formula(controller, 'D4'), '=[@Price]*[@Count]');
    _type(controller, 'C4', '5');
    expect(_value(controller, 'F1'), 18);
    controller
      ..undo()
      ..undo();
    expect(table.range.end.a1, 'D3');
    expect(_value(controller, 'A4'), isNull);
    expect(_formula(controller, 'D4'), isNull);
    controller.redo();
    expect(table.range.end.a1, 'D4');
    expect(_formula(controller, 'D4'), '=[@Price]*[@Count]');

    // What is there already has a meaning of its own.
    controller.undo();
    _type(controller, 'B5', 'Note');
    _type(controller, 'B4', 'x');
    expect(table.range.end.a1, 'D4');
    _type(controller, 'C5', 'y');
    expect(table.range.end.a1, 'D4');
  });

  test('totals come and go', () {
    final controller = _sheet();
    final table = controller.addTable(range: SmlRange.parse('A1:C3'))!;
    expect(controller.setTableTotals(table, true, label: 'Summe'), isTrue);
    expect(table.range.end.a1, 'C4');
    expect(_value(controller, 'A4'), 'Summe');
    expect(_value(controller, 'C4'), 13);
    _type(controller, 'A5', 'below');
    expect(table.range.end.a1, 'C4');
    controller.setTableTotals(table, false);
    expect(table.range.end.a1, 'C3');
    expect(_value(controller, 'C4'), isNull);
    _type(controller, 'B4', '1');
    controller.undo();
    controller.undo();
    expect(table.totalsRow, isTrue);
    expect(_value(controller, 'C4'), 13);
    controller
      ..undo()
      ..undo();
    expect(table.totalsRow, isFalse);
    _type(controller, 'B4', 'x');
    expect(table.range.end.a1, 'C4');
    controller.undo();
    controller.sheet.cell(SmlCellRef.parse('B4')).value = 1;
    expect(controller.setTableTotals(table, true), isFalse);
    expect(
      controller.lastValidationError,
      SheetEditorController.tableNoRoomMessage,
    );
  });

  test('formulas follow a new name, and plain cells', () {
    final controller = _sheet();
    final table = controller.addTable(range: SmlRange.parse('A1:C3'))!;
    controller.setActiveSheet(1);
    _type(controller, 'A1', '=SUM(Table1[Count])');
    controller.setActiveSheet(0);
    bool rename(String name) =>
        controller.changeTable(table, (copy) => copy..name = name);
    expect(rename('A1'), isFalse);
    expect(rename('Items'), isTrue);
    final cell = controller.workbook.sheets[1].cell(SmlCellRef.parse('A1'));
    expect(cell.formula, '=SUM(Items[Count])');
    expect(cell.value, 13);
    controller.removeTable(table);
    expect(controller.sheet.tables, isEmpty);
    expect(controller.sheet.autoFilter, isNull);
    expect(cell.formula, r"=SUM('Data'!$C$2:$C$3)");
    expect(cell.value, 13);
    controller.undo();
    expect(cell.formula, '=SUM(Items[Count])');
    controller.undo();
    expect(cell.formula, '=SUM(Table1[Count])');
    expect(table.name, 'Table1');
  });

  test('sparklines are drawn beside rows and below a column', () {
    final controller = _sheet();
    controller.selection
      ..selectCell(SmlCellRef.parse('A1'))
      ..extendTo(SmlCellRef.parse('C3'));
    expect(controller.addSparklines(SmlSparklineKind.column), isTrue);
    final lines = controller.sheet.sparklines;
    expect([for (final line in lines) line.anchor.a1], ['D2', 'D3']);
    expect(lines.first.kind, SmlSparklineKind.column);
    controller.selection
      ..selectCell(SmlCellRef.parse('B2'))
      ..extendTo(SmlCellRef.parse('B3'));
    expect(controller.addSparklines(), isTrue);
    expect(lines.last.anchor.a1, 'B4');
    expect(controller.hasSelectedSparklines, isFalse);
    controller.selection
      ..selectCell(SmlCellRef.parse('D1'))
      ..extendTo(SmlCellRef.parse('D9'));
    controller.removeSparklines();
    expect(lines.single.anchor.a1, 'B4');
    controller.undo();
    expect(lines, hasLength(3));
    expect(controller.addSparklines(), isFalse);
    expect(
      controller.lastValidationError,
      SheetEditorController.noNumbersMessage,
    );
  });

  test('a table that is filtered or sorted leaves its totals alone', () {
    final controller = _sheet();
    final table = controller.addTable(range: SmlRange.parse('A1:C3'))!;
    _type(controller, 'A4', 'Bags');
    _type(controller, 'C4', '7');
    controller.setTableTotals(table, true);
    controller.selection.selectCell(SmlCellRef.parse('A2'));
    controller.sortSelection();
    expect(
      [
        for (final row in [2, 3, 4, 5]) _value(controller, 'A$row'),
      ],
      ['Bags', 'Books', 'Pens', 'Total'],
    );
    controller.hideFilterValues(0, {'Books'});
    expect(_value(controller, 'C5'), 17);
    controller.removeTable(table);
    expect(controller.sheet.rowHeightAt(2), greaterThan(0));
    controller.undo();
    expect(controller.sheet.rowHeightAt(2), 0);
    expect(controller.sheet.autoFilter!.hiddenIn(controller.sheet, 0), {
      'Books',
    });
  });

  test('a pivot table follows its table, and all of it can be undone', () {
    final controller = _sheet();
    final table = controller.addTable(range: SmlRange.parse('A1:C3'))!;
    final pivot = controller.insertPivot(
      source: table.filterRange,
      rowField: 0,
      dataField: 2,
    )!;
    expect(pivot.sourceName, 'Table1');
    expect(pivot.range!.start.a1, 'E1');
    expect(_value(controller, 'F4'), 13);
    controller.selection.selectCell(SmlCellRef.parse('F2'));
    expect(controller.activePivot, same(pivot));

    _type(controller, 'A4', 'Bags');
    _type(controller, 'C4', '5');
    expect(controller.refreshPivots(), isTrue);
    expect(_value(controller, 'F5'), 18);
    controller.undo();
    expect(_value(controller, 'F4'), 13);
    expect(pivot.range!.end.a1, 'F4');
    controller.redo();

    expect(
      controller.changePivot(
        pivot,
        (copy) => copy..function = SmlPivotFunction.max,
      ),
      isTrue,
    );
    expect(_value(controller, 'F5'), 10);
    controller.changeTable(table, (copy) => copy..name = 'Items');
    expect(pivot.sourceName, 'Items');
    controller.removeTable(table);
    expect(pivot.sourceName, isNull);
    expect(pivot.source.end.a1, 'C4');
    controller
      ..undo()
      ..undo();
    expect(pivot.sourceName, 'Table1');

    controller.removePivot(pivot);
    expect(_value(controller, 'E1'), isNull);
    expect(controller.sheet.pivots, isEmpty);
    expect(controller.refreshPivots(), isFalse);
    controller
      ..undo()
      ..undo();
    expect(controller.sheet.pivots.single, same(pivot));
    expect(_value(controller, 'F5'), 18);

    controller.sheet.cell(SmlCellRef.parse('E6')).value = 'mine';
    _type(controller, 'A5', 'Zips');
    expect(controller.refreshPivots(), isFalse);
    expect(
      controller.lastValidationError,
      SheetEditorController.occupiedMessage,
    );
    expect(_value(controller, 'E6'), 'mine');
  });

  test('a table grows with what is pasted below it', () async {
    final controller = _sheet();
    final table = controller.addTable(range: SmlRange.parse('A1:C3'))!;
    _type(controller, 'D2', '=[@Price]*[@Count]');
    controller.selection.selectCell(SmlCellRef.parse('A4'));
    await OfficeClipboard.instance.write(
      OfficeClipboardPayload.fromPlain('Bags\t30\t2\nMaps\t7\t4'),
    );
    await controller.pasteFromClipboard();
    expect(table.range.end.a1, 'D5');
    expect(_value(controller, 'D4'), 60);
    expect(_value(controller, 'D5'), 28);
    controller.undo();
    expect(table.range.end.a1, 'D3');
    expect(_value(controller, 'A5'), isNull);
    expect(_formula(controller, 'D5'), isNull);
    controller.redo();
    expect(table.range.end.a1, 'D5');

    // Something wider is not a part of the table.
    controller.selection.selectCell(SmlCellRef.parse('C6'));
    await OfficeClipboard.instance.write(
      OfficeClipboardPayload.fromPlain('1\t2\t3'),
    );
    await controller.pasteFromClipboard();
    expect(table.range.end.a1, 'D5');
  });
}
