import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  SheetEditorController sales() {
    final sheet = SmlWorksheet(name: 'Sales', sheetId: 1);
    for (final (row, values) in [
      ['City', 'Bread', 'Milk'],
      ['Bonn', 3, 5],
      ['Cairo', 7, 4],
      ['Rome', 2, 9],
    ].indexed) {
      for (final (col, value) in values.indexed) {
        sheet.cell(SmlCellRef(col, row))
          ..value = value is num ? value.toDouble() : value
          ..type = value is num ? SmlCellType.number : SmlCellType.string;
      }
    }
    final controller = SheetEditorController(
      workbook: SmlWorkbook(sheets: [sheet]),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  List<String> series(SheetEditorController controller) => [
    for (final item
        in controller.selectedDrawing!.visual.importedBarChart!.series)
      item.name,
  ];

  test('one selected cell makes a chart of all around it, beside it', () {
    final controller = sales();
    controller.selection.selectCell(const SmlCellRef(1, 2));
    expect(controller.insertChart(SheetChartShape.columns), isTrue);
    expect(series(controller), ['Bread', 'Milk']);
    expect(controller.selectedDrawing!.col, greaterThan(2));
    controller.undo();
    expect(controller.sheet.drawings, isEmpty);
    controller.redo();
    expect(series(controller), ['Bread', 'Milk']);
  });

  test('cells without numbers make no chart', () {
    final controller = sales();
    controller.selection.selectCell(const SmlCellRef(8, 8));
    expect(controller.insertChart(SheetChartShape.columns), isFalse);
    expect(controller.sheet.drawings, isEmpty);
  });

  test('changes of a chart are undone and done again with all series', () {
    final controller = sales();
    controller.selection.selectCell(const SmlCellRef(0, 0));
    controller.insertChart(SheetChartShape.columns);
    final drawing = controller.selectedDrawing!;
    String saved() => SheetDrawingIo.chartXml(
      controller.workbook,
      controller.sheet,
      drawing,
    ).xml;
    final before = saved();
    controller.mutateSelectedDrawing(
      (visual) => visual.kind = OfficeVisualKind.chartLine,
    );
    final line = saved();
    expect(line, contains('lineChart'));
    expect('<c:ser>'.allMatches(line), hasLength(2));
    controller.mutateSelectedDrawing(
      (visual) => visual.chart.showLegend = false,
    );
    expect(saved(), isNot(contains('<c:legend>')));
    controller
      ..undo()
      ..undo();
    expect(saved(), before);
    expect(series(controller), ['Bread', 'Milk']);
    controller.redo();
    expect(saved(), line);
  });

  test('a chart follows cells that are cleared, filled and brought back', () {
    final controller = sales();
    controller.selection.selectCell(const SmlCellRef(0, 0));
    controller.insertChart(SheetChartShape.lines);
    List<double> bread() => [
      for (final point
          in controller
              .sheet
              .drawings
              .single
              .visual
              .importedLineChart!
              .series
              .first
              .points)
        point.value,
    ];
    expect(bread(), [3, 7, 2]);
    controller
      ..moveSelectionTo(const SmlCellRef(1, 2))
      ..clearSelectedCells();
    expect(bread(), [3, 2]);
    controller
      ..beginCellEdit(initial: '5', replace: true)
      ..commitCellEdit();
    expect(bread(), [3, 5, 2]);
    controller
      ..undo()
      ..undo();
    expect(bread(), [3, 7, 2]);
  });

  test('a chart takes another shape, and its own again', () {
    final controller = sales();
    controller.selection.selectCell(const SmlCellRef(0, 0));
    controller.insertChart(SheetChartShape.stackedColumns);
    SheetChartShape? shape() =>
        SheetChartShape.of(controller.selectedDrawing!.visual);
    controller.changeChartShape(SheetChartShape.points);
    expect(shape(), SheetChartShape.points);
    controller.changeChartShape(SheetChartShape.columnsWithLine);
    expect(shape(), SheetChartShape.columnsWithLine);
    controller
      ..undo()
      ..undo();
    expect(shape(), SheetChartShape.stackedColumns);
    expect(series(controller), ['Bread', 'Milk']);
    controller.redo();
    expect(shape(), SheetChartShape.points);
  });

  testWidgets('a filtered row is not in the chart that the grid paints', (
    tester,
  ) async {
    Future<Uint8List> painted(List<int> rows, {int? hidden}) async {
      final sheet = SmlWorksheet(name: 'Sales', sheetId: 1);
      for (final (index, value) in rows.indexed) {
        sheet.cell(SmlCellRef(0, 60 + index))
          ..value = 'Row'
          ..type = SmlCellType.string;
        sheet.cell(SmlCellRef(1, 60 + index))
          ..value = value.toDouble()
          ..type = SmlCellType.number;
      }
      final book = SmlWorkbook(sheets: [sheet]);
      SheetCharts.insert(
        book,
        sheet,
        SmlRange.parse('A61:B${60 + rows.length}'),
        shape: SheetChartShape.columns,
        col: 0,
        row: 0,
      );
      if (hidden != null) sheet.hiddenRows.add(60 + hidden);
      final key = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: RepaintBoundary(
            key: key,
            child: SheetGrid(
              sheet: sheet,
              workbook: book,
              selection: SelectionMatrix(
                anchor: const SmlCellRef(20, 20),
                focus: const SmlCellRef(20, 20),
              ),
              config: const OfficeSurfaceConfig(
                mode: OfficeInteractionMode.viewing,
                showFormulaBar: false,
              ),
              viewport: VirtualViewport(),
            ),
          ),
        ),
      );
      await tester.pump();
      return (await tester.runAsync(() async {
        final image = await tester
            .renderObject<RenderRepaintBoundary>(find.byKey(key))
            .toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data!.buffer.asUint8List();
      }))!;
    }

    final expected = await painted([3, 2, 6]);
    expect(await painted([3, 9, 2, 6], hidden: 1), expected);
    expect(await painted([3, 9, 2, 6]), isNot(expected));
  });
}
