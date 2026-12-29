import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

void main() {
  Future<(SheetEditorController, Offset)> pump(
    WidgetTester tester, {
    void Function(SmlWorksheet sheet)? fill,
  }) async {
    final book = SmlWorkbook();
    fill?.call(book.firstSheet);
    final controller = SheetEditorController(workbook: book);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: QudsSheetEditor(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();
    return (controller, tester.getTopLeft(find.byType(SheetGrid)));
  }

  Future<void> tap(WidgetTester tester, Offset at, {int button = 1}) async {
    await tester.tapAt(
      at,
      kind: PointerDeviceKind.mouse,
      buttons: button == 2 ? kSecondaryButton : kPrimaryButton,
    );
    await tester.pump(const Duration(milliseconds: 20));
  }

  testWidgets('double-clicking an edge fits the column to its text', (
    tester,
  ) async {
    final (controller, origin) = await pump(
      tester,
      fill: (sheet) {
        sheet.cellA1('A1').value = 'A text much wider than its column';
        sheet.cellA1('A2').value = 'short';
      },
    );
    final sheet = controller.sheet;
    final before = sheet.columnWidth(0);
    final edge = origin + Offset(28 + before, 28 + 10);
    await tap(tester, edge);
    expect(sheet.columnWidth(0), before);
    await tap(tester, edge);
    await tester.pumpAndSettle();
    expect(sheet.columnWidth(0), greaterThan(before * 2));
    controller.undo();
    expect(sheet.columnWidth(0), before);
  });

  testWidgets('wide numbers are shortened, and formatted ones are hidden', (
    tester,
  ) async {
    final (controller, _) = await pump(
      tester,
      fill: (sheet) => sheet
        ..setColumnWidth(0, 100)
        ..cellA1('A1').value = 123456789012345,
    );
    Set<String> texts() =>
        tester.renderObject<RenderSheetGrid>(find.byType(SheetGrid)).cellTexts;
    expect(texts(), contains(matches(r'^1\.2\d*E\+14$')));
    expect(texts(), isNot(contains(contains('#'))));

    final cell = controller.sheet.cellA1('A1');
    cell.styleIndex = (controller.workbook.styles ??= SmlStyleSheet()).xfFor(
      numFmtCode: '0',
    );
    controller.refresh();
    await tester.pumpAndSettle();
    expect(texts(), contains(matches(r'^#{3,}$')));
  });

  testWidgets('the menu of a column header hides and shows columns', (
    tester,
  ) async {
    final (controller, origin) = await pump(
      tester,
      fill: (sheet) => sheet.cellA1('A1').value = 'a',
    );
    final sheet = controller.sheet;
    final width = sheet.columnWidth(0);
    await tap(tester, origin + Offset(28 + width * 1.5, 38), button: 2);
    await tester.pumpAndSettle();
    expect(find.text('Insert row'), findsNothing);
    expect(find.text('Show hidden columns'), findsNothing);
    await tester.tap(find.text('Hide columns'));
    await tester.pumpAndSettle();
    expect(sheet.isColumnHidden(1), isTrue);

    // The next column has moved to its place.
    await tap(tester, origin + Offset(28 + width * 1.5, 28 + 20 + 10));
    expect(controller.selection.focus.a1, 'C1');

    controller.selection
      ..selectColumn(0)
      ..extendColumnsTo(2);
    controller.refresh();
    await tester.pumpAndSettle();
    await tap(tester, origin + Offset(28 + width * 0.5, 38), button: 2);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show hidden columns'));
    await tester.pumpAndSettle();
    expect(sheet.isColumnHidden(1), isFalse);
  });
}
