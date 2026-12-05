import 'dart:collection';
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

class _CountingDocument extends WmlDocument {
  _CountingDocument(List<WmlParagraph> paragraphs)
    : super(sections: [WmlSection(blocks: paragraphs)]);

  var paragraphScans = 0;

  @override
  Iterable<WmlParagraph> get paragraphs {
    paragraphScans++;
    return super.paragraphs;
  }
}

class _CountingList<T> extends ListBase<T> {
  final entries = <T>[];
  var reads = 0;

  @override
  int get length => entries.length;

  @override
  set length(int value) => entries.length = value;

  @override
  T operator [](int index) {
    reads++;
    return entries[index];
  }

  @override
  void operator []=(int index, T value) => entries[index] = value;
}

class _TrackedPicture extends OfficeVisual {
  _TrackedPicture({super.height = 64})
    : super(kind: OfficeVisualKind.picture, width: 120);

  var reads = 0;

  @override
  Uint8List? get imageBytes {
    reads++;
    return super.imageBytes;
  }
}

Future<void> _scroll(
  WidgetTester tester,
  Finder target,
  Offset delta, {
  PointerDeviceKind kind = PointerDeviceKind.mouse,
}) async {
  tester.binding.handlePointerEvent(
    PointerScrollEvent(
      position: tester.getCenter(target),
      scrollDelta: delta,
      kind: kind,
    ),
  );
  await tester.pump();
}

void main() {
  for (final word in [true, false]) {
    testWidgets('offscreen pictures wait for the viewport (Word: $word)', (
      tester,
    ) async {
      final viewport = VirtualViewport();
      final visible = _TrackedPicture();
      final offscreen = _TrackedPicture();
      final document = WmlDocument.empty(text: 'Previews');
      final layout = WordLayoutEngine(font: null).layout(document);
      layout.pages.first.frames.addAll([
        for (final (picture, top) in [(visible, 80.0), (offscreen, 600.0)])
          LaidOutBox(
            x: 80,
            y: top,
            width: picture.width,
            height: picture.height,
            kind: LaidOutBoxKind.picture,
            visual: picture,
          ),
      ]);
      final sheet = SmlWorksheet(name: 'Pictures', sheetId: 1)
        ..drawings.addAll([
          SmlDrawing(visual: visible, col: 1, row: 2),
          SmlDrawing(visual: offscreen, col: 1, row: 35),
        ]);
      sheet.cell(const SmlCellRef(1, 100)).value = 'Last row';
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: word
              ? WordCanvas(
                  document: document,
                  laidOut: layout,
                  caret: CaretEngine(),
                  viewport: viewport,
                  onViewportChanged: () {},
                )
              : SheetGrid(
                  sheet: sheet,
                  selection: SelectionMatrix(),
                  viewport: viewport,
                ),
        ),
      );
      expect(visible.reads, greaterThan(0));
      expect(offscreen.reads, 0);
      await _scroll(
        tester,
        find.byType(word ? WordCanvas : SheetGrid),
        const Offset(0, 420),
        kind: PointerDeviceKind.trackpad,
      );
      expect(offscreen.reads, greaterThan(0));
    });
  }

  testWidgets('Excel only visits pictures near each scrolling pane', (
    tester,
  ) async {
    final drawings = _CountingList<SmlDrawing>();
    final sheet = SmlWorksheet(
      name: 'Pictures',
      sheetId: 1,
      freezeRows: 2,
      freezeCols: 2,
      drawings: drawings,
    );
    final tall = _TrackedPicture(height: 1400);
    final frozen = _TrackedPicture();
    final moving = _TrackedPicture();
    drawings.entries.addAll([
      for (var row = 3200; row >= 200; row -= 2)
        SmlDrawing(visual: _TrackedPicture(), col: row % 4, row: row),
      SmlDrawing(visual: tall, col: 3, row: 2),
      SmlDrawing(visual: frozen, col: 0, row: 0),
      SmlDrawing(visual: moving, col: 1, row: 80),
    ]);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SheetGrid(
          sheet: sheet,
          selection: SelectionMatrix(),
          viewport: VirtualViewport(),
        ),
      ),
    );
    final target = find.byType(SheetGrid);
    drawings.reads = 0;
    frozen.reads = 0;
    tall.reads = 0;
    for (var i = 0; i < 8; i++) {
      await _scroll(
        tester,
        target,
        const Offset(0, 170),
        kind: PointerDeviceKind.trackpad,
      );
    }
    expect(drawings.reads, lessThan(100));
    expect(tall.reads, greaterThan(0));
    expect(frozen.reads, greaterThan(0));
    expect(moving.reads, greaterThan(0));

    final inserted = _TrackedPicture();
    drawings.entries.add(SmlDrawing(visual: inserted, col: 2, row: 80));
    tester.renderObject<RenderSheetGrid>(target).markNeedsPaint();
    await tester.pump();
    expect(inserted.reads, greaterThan(0));
  });

  testWidgets('Word reuses Find highlights while panning a selection', (
    tester,
  ) async {
    final document = WmlDocument.empty(text: 'Match in a selected paragraph');
    final viewport = VirtualViewport();
    final hits = _CountingList<OfficeFindHit>();
    hits.entries.addAll([
      for (var paragraph = 0; paragraph < 2000; paragraph++)
        OfficeFindHit(
          kind: OpcPackageKindHint.word,
          preview: 'Match',
          paragraphIndex: paragraph,
          end: 5,
        ),
    ]);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: WordCanvas(
          document: document,
          laidOut: WordLayoutEngine(font: null).layout(document),
          caret: CaretEngine()
            ..selectParagraph('Match in a selected paragraph'),
          viewport: viewport,
          onViewportChanged: () {},
          findHits: hits,
        ),
      ),
    );
    final target = find.byType(WordCanvas);
    expect(hits.reads, 2000);
    for (var i = 0; i < 6; i++) {
      await _scroll(
        tester,
        target,
        const Offset(0, 8),
        kind: PointerDeviceKind.trackpad,
      );
    }
    expect(viewport.origin.dy, greaterThan(0));
    expect(hits.reads, 2000);
    hits.entries.removeAt(0);
    tester.renderObject<RenderWordCanvas>(target).markNeedsPaint();
    await tester.pump();
    expect(hits.reads, 3999);
  });

  for (final word in [true, false]) {
    testWidgets(
      'macOS trackpad continues naturally after release (Word: $word)',
      (tester) async {
        final viewport = VirtualViewport();
        final sheet = SmlWorksheet(name: 'Data', sheetId: 1);
        sheet.cell(const SmlCellRef(0, 100)).value = 'Last row';
        final document = WmlDocument.empty(text: 'Trackpad gesture');
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: word
                ? WordCanvas(
                    document: document,
                    laidOut: WordLayoutEngine(font: null).layout(document),
                    caret: CaretEngine(),
                    viewport: viewport,
                  )
                : SheetGrid(
                    sheet: sheet,
                    selection: SelectionMatrix(),
                    viewport: viewport,
                  ),
          ),
        );
        final position = tester.getCenter(
          find.byType(word ? WordCanvas : SheetGrid),
        );
        Future<void> pan({
          required int start,
          required int releaseDelay,
        }) async {
          final gesture = await tester.createGesture(
            kind: PointerDeviceKind.trackpad,
          );
          await gesture.panZoomStart(
            position,
            timeStamp: Duration(milliseconds: start),
          );
          for (var i = 1; i <= 4; i++) {
            await gesture.panZoomUpdate(
              position,
              pan: Offset(0, -16.0 * i),
              timeStamp: Duration(milliseconds: start + 12 * i),
            );
          }
          await gesture.panZoomEnd(
            timeStamp: Duration(milliseconds: start + 48 + releaseDelay),
          );
        }

        await pan(start: 100, releaseDelay: 4);
        expect(viewport.origin.dy, 64);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        final first = viewport.origin.dy;
        await tester.pump(const Duration(milliseconds: 16));
        final second = viewport.origin.dy;
        expect(first, greaterThan(64));
        expect(second, greaterThan(first));
        expect(second - first, lessThan(first - 64));

        tester.binding.handlePointerEvent(
          PointerScrollInertiaCancelEvent(
            position: position,
            kind: PointerDeviceKind.trackpad,
          ),
        );
        await tester.pump(const Duration(milliseconds: 120));
        expect(viewport.origin.dy, second);

        await pan(start: 400, releaseDelay: 90);
        await tester.pump(const Duration(milliseconds: 120));
        expect(viewport.origin.dy, closeTo(second + 64, 0.001));
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('coarse wheel motion advances across frames (Word: $word)', (
      tester,
    ) async {
      final viewport = VirtualViewport();
      final selection = SelectionMatrix();
      final sheet = SmlWorksheet(name: 'Data', sheetId: 1);
      sheet.cell(const SmlCellRef(0, 100)).value = 'Last row';
      final document = WmlDocument.empty(text: 'Motion');
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: word
              ? WordCanvas(
                  document: document,
                  laidOut: WordLayoutEngine(font: null).layout(document),
                  caret: CaretEngine(),
                  viewport: viewport,
                )
              : SheetGrid(
                  sheet: sheet,
                  selection: selection,
                  viewport: viewport,
                ),
        ),
      );
      final target = find.byType(word ? WordCanvas : SheetGrid);
      await _scroll(tester, target, const Offset(0, 96));
      final first = viewport.origin.dy;
      expect(first, allOf(greaterThan(0), lessThan(96)));
      await tester.pump(const Duration(milliseconds: 16));
      expect(viewport.origin.dy, allOf(greaterThan(first), lessThan(96)));
      await _scroll(tester, target, const Offset(0, 48));
      for (var i = 0; i < 14; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(viewport.origin.dy, closeTo(144, 0.001));
      await _scroll(
        tester,
        target,
        const Offset(0, 64),
        kind: PointerDeviceKind.trackpad,
      );
      expect(viewport.origin.dy, closeTo(208, 0.001));
      await _scroll(tester, target, const Offset(0, -400));
      for (var i = 0; i < 14; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(viewport.origin.dy, 0);
      await _scroll(tester, target, const Offset(0, 96));
      // A programmatic jump supersedes any unpainted wheel motion.
      viewport.origin = const Offset(0, 300);
      await tester.pump(const Duration(milliseconds: 16));
      expect(viewport.origin.dy, 300);
      expect(tester.takeException(), isNull);
    });
  }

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
      final labelRows = <int>{};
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
              labelRows.add(cell.ref.row);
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
      for (var i = 0; i < 2; i++) {
        await _scroll(
          tester,
          target,
          const Offset(9, 26),
          kind: PointerDeviceKind.trackpad,
        );
      }
      expect(viewport.origin.dy, 52);
      expect(labels, initial);
      final cachedPixels = (await pixels())!.buffer.asUint8List();
      await tester.pumpWidget(grid());
      final freshPixels = (await pixels())!.buffer.asUint8List();
      expect(cachedPixels, orderedEquals(freshPixels));
      final rowsBeforeBoundary = Set<int>.of(labelRows);
      labelRows.clear();
      await _scroll(
        tester,
        target,
        const Offset(0, 450),
        kind: PointerDeviceKind.trackpad,
      );
      expect(labels, greaterThan(initial));
      expect(labelRows, isNotEmpty);
      expect(labelRows.intersection(rowsBeforeBoundary), isEmpty);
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
    sheet.conditionalFormats.add(
      SmlConditionalRule(
        range: SmlRange(const SmlCellRef(0, 0), const SmlCellRef(0, 1999)),
        kind: SmlConditionalKind.dataBar,
      ),
    );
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

  testWidgets(
    'Word crosses reviewed pages without walking the document again',
    (tester) async {
      final paragraphs = [
        for (var i = 0; i < 220; i++)
          WmlParagraph(inlines: [WmlRun(text: 'Reviewed paragraph $i')]),
      ];
      final document = _CountingDocument(paragraphs);
      document.revisions.add(
        WmlRevision(
          id: 1,
          kind: WmlRevisionKind.insert,
          paragraphIndex: 0,
          start: 0,
          end: 8,
          text: 'Reviewed',
          targetParagraph: paragraphs.first,
        ),
      );
      final laidOut = WordLayoutEngine(font: null).layout(document);
      final viewport = VirtualViewport();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: WordCanvas(
            document: document,
            laidOut: laidOut,
            caret: CaretEngine(),
            viewport: viewport,
            config: const OfficeSurfaceConfig(showRulers: true),
            onViewportChanged: () {},
          ),
        ),
      );
      final target = find.byType(WordCanvas);
      final render = tester.renderObject<RenderWordCanvas>(target);
      final scans = document.paragraphScans;
      for (var i = 0; i < 6; i++) {
        await _scroll(
          tester,
          target,
          const Offset(0, 500),
          kind: PointerDeviceKind.trackpad,
        );
      }
      expect(render.debugCachedTextPageIndices.length, greaterThan(2));
      expect(document.paragraphScans, scans);
      render.markNeedsPaint();
      await tester.pump();
      expect(document.paragraphScans, greaterThan(scans));
    },
  );

  testWidgets('Excel indexes comments across newly visible row bands', (
    tester,
  ) async {
    final comments = _CountingList<SmlComment>();
    final sheet = SmlWorksheet(name: 'Notes', sheetId: 1, comments: comments);
    for (var row = 0; row < 180; row++) {
      final ref = SmlCellRef(0, row);
      sheet.cell(ref).value = 'Row $row';
      comments.entries.add(SmlComment(ref: ref, text: 'Note'));
    }
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SheetGrid(
          sheet: sheet,
          selection: SelectionMatrix(),
          viewport: VirtualViewport(),
        ),
      ),
    );
    final target = find.byType(SheetGrid);
    expect(comments.reads, comments.length);
    for (var i = 0; i < 8; i++) {
      await _scroll(
        tester,
        target,
        const Offset(0, 85),
        kind: PointerDeviceKind.trackpad,
      );
    }
    expect(comments.reads, comments.length);
    comments.entries.removeAt(40);
    tester.renderObject<RenderSheetGrid>(target).markNeedsPaint();
    await tester.pump();
    expect(comments.reads, 180 + comments.length);
  });

  testWidgets('Word reuses clipped proofing ink inside table cells', (
    tester,
  ) async {
    final paragraph = WmlParagraph(inlines: [WmlRun(text: 'Revieew')]);
    final document = WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            WmlTable(
              grid: [120],
              rows: [
                WmlTableRow(
                  cells: [
                    WmlTableCell(blocks: [paragraph]),
                  ],
                ),
              ],
            ),
          ],
        ),
      ],
    );
    final layout = WordLayoutEngine(font: null).layout(document);
    expect(layout.pages.first.frames, isNotEmpty);
    final finding = OfficeProofingFinding(
      documentId: 'doc',
      blockId: 'cell',
      revision: 1,
      providerId: 'test',
      start: 0,
      end: 7,
      originalText: 'Revieew',
      ruleId: 'spell',
      message: 'Review',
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
          viewport: VirtualViewport(),
          onViewportChanged: () {},
          proofingLookup: (_) {
            lookups++;
            return [finding];
          },
        ),
      ),
    );
    final target = find.byType(WordCanvas);
    final initial = lookups;
    expect(initial, greaterThan(0));
    for (var i = 0; i < 4; i++) {
      await _scroll(
        tester,
        target,
        const Offset(0, 30),
        kind: PointerDeviceKind.trackpad,
      );
    }
    expect(lookups, initial);
    tester.renderObject<RenderWordCanvas>(target).markNeedsPaint();
    await tester.pump();
    expect(lookups, greaterThan(initial));
  });
}
