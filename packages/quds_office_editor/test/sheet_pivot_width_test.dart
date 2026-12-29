import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

void main() {
  testWidgets('a pivot table widens its columns, undone with it', (
    tester,
  ) async {
    final controller = SheetEditorController();
    addTearDown(controller.dispose);
    final sheet = controller.sheet;
    for (final (cell, value) in [
      ('A1', 'A heading that is long'),
      ('B1', 'Count'),
      ('A2', 'Pens'),
      ('B2', 3),
    ]) {
      sheet.cellA1(cell).value = value;
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: QudsSheetEditor(controller: controller)),
      ),
    );
    final before = sheet.columnWidth(3);
    controller.insertPivot(
      source: SmlRange.parse('A1:B2'),
      rowField: 0,
      dataField: 1,
    );
    await tester.pump();
    expect(sheet.columnWidth(3), greaterThan(before + 20));
    expect(sheet.columnWidth(0), before);
    controller.undo();
    await tester.pump();
    expect(sheet.columnWidth(3), before);
    expect(sheet.pivots, isEmpty);

    await tester.pumpWidget(const SizedBox());
    expect(controller.measureColumn, isNull);
  });
}
