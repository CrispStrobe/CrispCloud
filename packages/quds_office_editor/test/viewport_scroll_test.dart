import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

class _CountingWorksheet extends SmlWorksheet {
  _CountingWorksheet() : super(name: 'Data', sheetId: 1);

  var extentScans = 0;

  @override
  Iterable<SmlCell> get allCells {
    extentScans++;
    return super.allCells;
  }
}

Future<void> _scroll(WidgetTester tester, Finder target, Offset delta) async {
  tester.binding.handlePointerEvent(
    PointerScrollEvent(position: tester.getCenter(target), scrollDelta: delta),
  );
  await tester.pump();
}

void main() {
  for (final rtl in [false, true]) {
    testWidgets('Excel reuses moving panes across small pans (RTL: $rtl)', (
      tester,
    ) async {
      final sheet = SmlWorksheet(name: 'Data', sheetId: 1)
        ..rightToLeft = rtl
        ..freezeRows = 1
        ..freezeCols = 1;
      for (var row = 0; row < 70; row++) {
        for (var col = 0; col < 20; col++) {
          sheet.cell(SmlCellRef(col, row)).value = 'cell $col $row';
        }
      }
      final viewport = VirtualViewport();
      final surface = GlobalKey();
      var labels = 0;
      Widget grid() => MaterialApp(
        home: RepaintBoundary(
          key: surface,
          child: SheetGrid(
            sheet: sheet,
            selection: SelectionMatrix(),
            viewport: viewport,
            cellLabel: (cell) {
              labels++;
              return cell.asString;
            },
          ),
        ),
      );
      Future<ByteData?> pixels() => tester.runAsync(() async {
        final boundary =
            surface.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final image = await boundary.toImage();
        try {
          return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        } finally {
          image.dispose();
        }
      });
      await tester.pumpWidget(grid());
      final initial = labels;
      expect(initial, greaterThan(0));
      final target = find.byType(SheetGrid);
      await _scroll(tester, target, const Offset(9, 26));
      await _scroll(tester, target, const Offset(9, 26));
      expect(viewport.origin.dy, 52);
      expect(labels, initial);
      final cachedPixels = (await pixels())!.buffer.asUint8List();
      await tester.pumpWidget(grid());
      final freshPixels = (await pixels())!.buffer.asUint8List();
      expect(cachedPixels, orderedEquals(freshPixels));
      await _scroll(tester, target, const Offset(0, 450));
      expect(labels, greaterThan(initial));
      final afterPan = labels;
      sheet.cell(SmlCellRef(1, 30)).value = 'updated';
      await tester.pumpWidget(grid());
      expect(labels, greaterThan(afterPan));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Excel panning reuses extents until a model update', (
    tester,
  ) async {
    final sheet = _CountingWorksheet();
    for (var row = 0; row < 2000; row++) {
      sheet.cell(SmlCellRef(0, row)).value = row;
      sheet.setRowHeight(row, row.isEven ? 26 : 34);
    }
    final controller = SheetEditorController(
      workbook: SmlWorkbook(sheets: [sheet]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(home: QudsSheetEditor(controller: controller)),
    );
    await tester.pump();
    final target = find.byType(SheetGrid);
    var notifications = 0;
    controller.addListener(() => notifications++);
    final initialScans = sheet.extentScans;
    for (var i = 0; i < 12; i++) {
      await _scroll(tester, target, const Offset(0, 15));
    }
    expect(controller.viewport.origin.dy, 180);
    expect(notifications, 0);
    expect(sheet.extentScans, initialScans);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await _scroll(tester, target, const Offset(0, -15));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(controller.viewport.scale, greaterThan(1));
    expect(notifications, 1);

    final scansBeforeEdit = sheet.extentScans;
    sheet.setRowHeight(1, 50);
    controller.refresh();
    await tester.pump();
    expect(sheet.extentScans, greaterThan(scansBeforeEdit));
    final scansAfterEdit = sheet.extentScans;
    await _scroll(tester, target, const Offset(0, 15));
    expect(sheet.extentScans, scansAfterEdit);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Word reuses proofing ink during scrolling and caret blink', (
    tester,
  ) async {
    final document = WmlDocument.empty(text: 'A short sentence with a typo.');
    final layout = WordLayoutEngine(font: null).layout(document);
    final viewport = VirtualViewport();
    final finding = OfficeProofingFinding(
      documentId: 'test',
      blockId: 'paragraph',
      revision: 1,
      providerId: 'test',
      start: 24,
      end: 28,
      originalText: 'typo',
      ruleId: 'spelling',
      message: 'Test mark',
      category: OfficeProofingCategory.spelling,
    );
    var lookups = 0;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: WordCanvas(
          document: document,
          laidOut: layout,
          caret: CaretEngine(),
          viewport: viewport,
          config: const OfficeSurfaceConfig(showRulers: false),
          onViewportChanged: () {},
          proofingLookup: (_) {
            lookups++;
            return [finding];
          },
        ),
      ),
    );
    final target = find.byType(WordCanvas);
    final render = tester.renderObject<RenderWordCanvas>(target);
    final initialLookups = lookups;
    expect(initialLookups, greaterThan(0));
    for (var i = 0; i < 12; i++) {
      await _scroll(tester, target, const Offset(0, 10));
    }
    expect(viewport.origin.dy, 120);
    expect(lookups, initialLookups);
    render.repaintCaret();
    await tester.pump();
    expect(lookups, initialLookups);
    render.markNeedsPaint();
    await tester.pump();
    expect(lookups, greaterThan(initialLookups));
  });
}
