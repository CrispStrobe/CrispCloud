import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

WordEditorController _invoice({int rows = 9}) {
  final table = WmlTable(
    grid: [66, 66, 66],
    rows: [
      for (var row = 0; row < rows; row++)
        WmlTableRow(
          height: 38,
          heightIsExact: true,
          repeatHeader: row == 0,
          cells: [
            for (final column in ['A', 'B', 'C'])
              WmlTableCell(
                blocks: [
                  WmlParagraph(inlines: [WmlRun(text: '$column$row')]),
                ],
              ),
          ],
        ),
    ],
  );
  return WordEditorController(
    document: WmlDocument(
      sections: [
        WmlSection(
          pageSize: const WmlPageSize(width: 255, height: 176),
          margins: const WmlPageMargins(
            left: 20,
            right: 20,
            top: 16,
            bottom: 16,
          ),
          blocks: [
            table,
            WmlParagraph(inlines: [WmlRun(text: 'After invoice')]),
          ],
        ),
      ],
    ),
  );
}

WmlTable _table(WordEditorController controller) =>
    controller.document.sections.single.blocks.whereType<WmlTable>().single;

Future<RenderWordCanvas> _mount(
  WidgetTester tester,
  WordEditorController controller,
  Key key, {
  double height = 600,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topCenter,
          child: RepaintBoundary(
            key: key,
            child: SizedBox(
              height: height,
              child: QudsWordEditor(
                controller: controller,
                enableLiveProofing: false,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return tester.renderObject<RenderWordCanvas>(find.byType(WordCanvas));
}

Offset _cellPoint(
  RenderWordCanvas canvas,
  int row,
  int column, {
  bool repeated = false,
  bool sampleInk = false,
}) {
  for (final page in canvas.laidOut.pages) {
    for (final box in page.frames) {
      if (box.kind == LaidOutBoxKind.tableCell &&
          box.tableRow == row &&
          box.tableCol == column &&
          box.isRepeatedTableHeader == repeated &&
          box.height > 0) {
        return canvas.localToGlobal(
          canvas.windowForPagePoint(
            page.index,
            Offset(
              box.x + (sampleInk ? box.width * .7 : 12),
              box.y + (sampleInk ? 24 : 9),
            ),
          ),
        );
      }
    }
  }
  throw StateError('Missing cell $row, $column');
}

Future<List<int>> _samples(
  WidgetTester tester,
  Key key,
  List<Offset> points,
) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return [
        for (final point in points)
          rgba.getUint32(
            (boundary.globalToLocal(point).dy.floor() * image.width +
                    boundary.globalToLocal(point).dx.floor()) *
                4,
          ),
      ];
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  testWidgets(
    'a reverse pointer selection paints and copies only the chosen cells across pages',
    (tester) async {
      final key = GlobalKey();
      final controller = _invoice();
      final table = _table(controller);
      final clipboard = OfficeClipboard.instance;
      clipboard.useSystem = false;
      addTearDown(() {
        controller.dispose();
        clipboard.clear();
        clipboard.useSystem = true;
      });
      final canvas = await _mount(tester, controller, key);
      final points = [
        _cellPoint(canvas, 1, 0, sampleInk: true),
        _cellPoint(canvas, 1, 1, sampleInk: true),
        _cellPoint(canvas, 2, 2, sampleInk: true),
        _cellPoint(canvas, 4, 1, sampleInk: true),
        _cellPoint(canvas, 4, 2, sampleInk: true),
        _cellPoint(canvas, 0, 1, repeated: true, sampleInk: true),
      ];
      final before = await _samples(tester, key, points);

      final drag = await tester.startGesture(
        _cellPoint(canvas, 4, 1),
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveTo(_cellPoint(canvas, 3, 1));
      await drag.moveTo(_cellPoint(canvas, 3, 1) + const Offset(0, -4));
      await tester.pump();
      expect(controller.tableCellRange?.r0, 3);
      await drag.moveTo(_cellPoint(canvas, 0, 1, repeated: true));
      await tester.pump();
      expect(controller.tableCellRange?.r0, 3);
      final secondPageTop = canvas
          .localToGlobal(canvas.windowForPagePoint(1, Offset.zero))
          .dy;
      await drag.moveTo(Offset(_cellPoint(canvas, 3, 1).dx, secondPageTop - 5));
      await tester.pump();
      expect(controller.tableCellRange?.r0, 3);
      await drag.moveTo(_cellPoint(canvas, 1, 1));
      await drag.up();
      await tester.pump();
      expect(controller.tableCellRange, (
        table: table,
        r0: 1,
        g0: 1,
        r1: 4,
        g1: 1,
      ));

      final after = await _samples(tester, key, points);
      for (final index in [0, 2, 4, 5]) {
        expect(after[index], before[index], reason: 'Unselected pixel $index');
      }
      for (final index in [1, 3]) {
        expect(
          after[index],
          isNot(before[index]),
          reason: 'Selected pixel $index',
        );
      }
      await controller.copyToClipboard();
      expect(clipboard.local?.plain, 'B1\nB2\nB3\nB4');
      expect(clipboard.local?.wordCellRange, isTrue);

      final target = controller.tableCellLayoutTargets(
        table,
        row: 3,
        column: 1,
      );
      expect(target, [
        for (var row = 1; row <= 4; row++) table.rows[row].cells[1],
      ]);
      controller.applyTableCellAppearance(
        table,
        target,
        updateAppearance: (cell) => cell.fillColor = '228844',
      );
      expect(table.rows[1].cells[1].fillColor, '228844');
      expect(table.rows[4].cells[1].fillColor, '228844');
      expect(table.rows[2].cells.last.fillColor, isNull);
      controller.undo();
      expect(target.map((cell) => cell.fillColor), everyElement(isNull));
      controller.redo();
      final docx = controller.saveBytes();
      final odt = OdtDocumentWriter.writeBytes(controller.document);
      final reopened = [
        WordDeserializer().readBytes(docx),
        (await tester.runAsync(() => OdtDocumentReader.readBytes(odt)))!,
      ];
      for (final document in reopened) {
        final result = document.sections.single.blocks
            .whereType<WmlTable>()
            .single;
        for (final (row, value) in result.rows.indexed) {
          for (final (column, cell) in value.cells.indexed) {
            expect(
              cell.fillColor,
              row >= 1 && row <= 4 && column == 1 ? '228844' : null,
            );
          }
        }
      }
      if (Platform.environment['CRISP_WRITER_CROSS_PAGE_SELECTION_FIXTURE']
          case final prefix?) {
        File('$prefix.docx').writeAsBytesSync(docx);
        File('$prefix.odt').writeAsBytesSync(odt);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('a merged cell copied across pages has one editable owner', (
    tester,
  ) async {
    final controller = _invoice();
    final table = _table(controller);
    final owner = table.rows[2].cells[1]..vMerge = WmlVMerge.restart;
    for (final row in [3, 4]) {
      table.rows[row].cells[1]
        ..vMerge = WmlVMerge.cont
        ..blocks = [WmlParagraph()];
    }
    controller.relayout();
    final clipboard = OfficeClipboard.instance;
    clipboard.useSystem = false;
    addTearDown(() {
      controller.dispose();
      clipboard.clear();
      clipboard.useSystem = true;
    });
    final canvas = await _mount(tester, controller, GlobalKey());
    final start = _cellPoint(canvas, 1, 0);
    final end = _cellPoint(canvas, 4, 2);
    final drag = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveTo(end - const Offset(0, 4));
    await drag.moveTo(end);
    await drag.up();
    await tester.pump();

    expect(controller.tableCellRange, (
      table: table,
      r0: 1,
      g0: 0,
      r1: 4,
      g1: 2,
    ));
    final targets = controller.tableCellLayoutTargets(table, row: 3, column: 1);
    expect(targets.where((cell) => identical(cell, owner)), hasLength(1));
    expect(targets, hasLength(10));
    await controller.copyToClipboard();
    expect(
      clipboard.local?.plain,
      'A1\tB1\tC1\nA2\tB2\tC2\nA3\t\tC3\nA4\t\tC4',
    );
    final fragment = clipboard.local?.wordBlocks.single as WmlTable;
    expect(fragment.rows.map((row) => row.cells[1].vMerge), [
      WmlVMerge.none,
      WmlVMerge.restart,
      WmlVMerge.cont,
      WmlVMerge.cont,
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'holding a selection at the viewport edge scrolls across pages until release',
    (tester) async {
      final controller = _invoice(rows: 14);
      addTearDown(controller.dispose);
      final canvas = await _mount(tester, controller, GlobalKey(), height: 330);
      final start = _cellPoint(canvas, 1, 1);
      final bottom = canvas.localToGlobal(Offset(0, canvas.size.height)).dy;
      final drag = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveTo(Offset(start.dx, bottom - 8));
      await drag.moveTo(Offset(start.dx, bottom + 12));
      for (var frame = 0; frame < 60; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(controller.viewport.origin.dy, greaterThan(250));
      expect(controller.tableCellRange?.r0, 1);
      expect(controller.tableCellRange?.r1, greaterThan(4));

      await drag.moveTo(Offset(start.dx, -18));
      final high = controller.viewport.origin.dy;
      for (var frame = 0; frame < 12; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(controller.viewport.origin.dy, lessThan(high));
      await drag.up();
      final stopped = controller.viewport.origin;
      await tester.pump(const Duration(milliseconds: 250));
      expect(controller.viewport.origin, stopped);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
