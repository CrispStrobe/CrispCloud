import 'dart:collection';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

class _CountingPages extends ListBase<PdfDisplayList> {
  _CountingPages(this._pages);

  final List<PdfDisplayList> _pages;
  var reads = 0;

  @override
  int get length => _pages.length;

  @override
  set length(int value) => _pages.length = value;

  @override
  PdfDisplayList operator [](int index) {
    reads++;
    return _pages[index];
  }

  @override
  void operator []=(int index, PdfDisplayList value) => _pages[index] = value;
}

class _TextReadPage extends PdfDisplayList {
  _TextReadPage(int index, PdfBox box)
    : super(
        page: PdfPageInfo(index: index, mediaBox: box, cropBox: box),
        runs: const [
          PdfTextRun(text: 'Sample', x: 15, y: 30, width: 60, height: 12),
        ],
      );

  var textReads = 0;

  @override
  List<PdfTextRun> get selectableRuns {
    textReads++;
    return super.selectableRuns;
  }
}

class _PaintProbe extends SingleChildRenderObjectWidget {
  const _PaintProbe({required this.onPaint, required super.child});

  final VoidCallback onPaint;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _ProbeRender(onPaint);
}

class _ProbeRender extends RenderProxyBox {
  _ProbeRender(this.onPaint);

  final VoidCallback onPaint;

  @override
  void paint(PaintingContext context, Offset offset) {
    onPaint();
    super.paint(context, offset);
  }
}

List<PdfDisplayList> _pages(int count) {
  final doc = PdfDocument();
  for (var index = 0; index < count; index++) {
    final width = index.isEven ? 300.0 : 360.0;
    final height = index.isEven ? 400.0 : 330.0;
    doc.addPage(
      PdfPage(
        width: width,
        height: height,
        content: (PdfCanvas(
          width,
          height,
        )..fillRect(15, 15, 25, 30, '1565C0')).toStream(),
      ),
    );
  }
  return PdfFile.open(doc.save()).displayLists();
}

Future<void> _scroll(
  WidgetTester tester,
  Offset delta, {
  PointerDeviceKind kind = PointerDeviceKind.mouse,
}) async {
  tester.binding.handlePointerEvent(
    PointerScrollEvent(
      position: tester.getCenter(find.byType(PdfCanvasView)),
      scrollDelta: delta,
      kind: kind,
    ),
  );
  await tester.pump();
}

Future<void> _waitForRaster(WidgetTester tester, bool Function() ready) async {
  await tester.runAsync(() async {
    final end = DateTime.now().add(const Duration(seconds: 10));
    while (!ready() && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 12));
      await tester.pump(const Duration(milliseconds: 16));
    }
  });
  expect(ready(), isTrue);
}

void main() {
  testWidgets('painting a wide selection reads only nearby text', (
    tester,
  ) async {
    const box = PdfBox(llx: 0, lly: 0, urx: 300, ury: 400);
    final pages = List.generate(120, (i) => _TextReadPage(i, box));
    final selection = const PdfTextSelection(
      anchor: PdfTextHit(page: 0, run: 0, offset: 0),
      extent: PdfTextHit(page: 119, run: 0, offset: 6),
    );
    final viewport = VirtualViewport(
      origin: Offset(0, PdfPageLayout.stackTop(pages, 40, 1)),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: PdfCanvasView(
          lists: pages,
          viewport: viewport,
          scale: 1,
          config: const OfficeSurfaceConfig(),
          selection: selection,
        ),
      ),
    );
    expect(pages[40].textReads, 1);
    expect(pages[20].textReads, 0);
    expect(pages[90].textReads, 0);

    await _scroll(
      tester,
      const Offset(0, 40),
      kind: PointerDeviceKind.trackpad,
    );
    expect(pages[40].textReads, 1);
    await _scroll(
      tester,
      const Offset(0, 6000),
      kind: PointerDeviceKind.trackpad,
    );
    expect(pages.skip(45).take(20).any((page) => page.textReads > 0), isTrue);
    expect(pages[20].textReads, 0);
    expect(pages[90].textReads, 0);
  });

  for (final horizontal in [false, true]) {
    testWidgets(
      'large PDF scroll reads only nearby pages (horizontal: $horizontal)',
      (tester) async {
        final sample = _pages(2);
        final pages = _CountingPages([
          for (var index = 0; index < 4096; index++) sample[index % 2],
        ]);
        const start = 2500;
        final offset = horizontal
            ? PdfPageLayout.stackStart(pages, start, 1)
            : PdfPageLayout.stackTop(pages, start, 1);
        final viewport = VirtualViewport(
          origin: horizontal ? Offset(offset, 0) : Offset(0, offset),
        );
        final drawn = <int>[];
        var parentPaints = 0;
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: RepaintBoundary(
              child: _PaintProbe(
                onPaint: () => parentPaints++,
                child: PdfCanvasView(
                  lists: pages,
                  viewport: viewport,
                  scale: 1,
                  config: const OfficeSurfaceConfig(),
                  swipeHorizontal: horizontal,
                  onDraw: (_, _, page) => drawn.add(page),
                ),
              ),
            ),
          ),
        );
        expect(drawn, contains(start));
        final initial = viewport.origin;
        final initialPaints = parentPaints;
        pages.reads = 0;
        drawn.clear();
        for (var event = 0; event < 8; event++) {
          await _scroll(
            tester,
            const Offset(0, 40),
            kind: PointerDeviceKind.trackpad,
          );
        }

        expect(
          viewport.origin,
          initial + (horizontal ? const Offset(320, 0) : const Offset(0, 320)),
        );
        expect(drawn, isNotEmpty);
        expect(drawn, everyElement(inInclusiveRange(start - 1, start + 3)));
        // The unindexed surface used to inspect all 4096 entries per frame.
        expect(pages.reads, lessThan(150));
        expect(parentPaints, initialPaints);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'PDF distributes coarse wheels over frames and preserves precision',
    (tester) async {
      final viewport = VirtualViewport();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: PdfCanvasView(
            lists: _pages(4),
            viewport: viewport,
            scale: 1,
            config: const OfficeSurfaceConfig(),
          ),
        ),
      );

      await _scroll(tester, const Offset(0, 96));
      final first = viewport.origin.dy;
      expect(first, allOf(greaterThan(0), lessThan(96)));
      await tester.pump(const Duration(milliseconds: 16));
      expect(viewport.origin.dy, allOf(greaterThan(first), lessThan(96)));
      for (var frame = 0; frame < 16; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(viewport.origin.dy, closeTo(96, 0.001));

      await _scroll(
        tester,
        const Offset(0, 64),
        kind: PointerDeviceKind.trackpad,
      );
      expect(viewport.origin.dy, closeTo(160, 0.001));

      await _scroll(tester, const Offset(0, 96));
      viewport.origin = const Offset(0, 300);
      await tester.pump(const Duration(milliseconds: 16));
      expect(viewport.origin.dy, 300);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'PDF wheel detents limit the first jump and settle within 100 ms',
    (tester) async {
      final viewport = VirtualViewport();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: PdfCanvasView(
            lists: _pages(4),
            viewport: viewport,
            scale: 1,
            config: const OfficeSurfaceConfig(),
          ),
        ),
      );

      await _scroll(tester, const Offset(0, 40));
      var last = viewport.origin.dy;
      expect(last, inExclusiveRange(0, 14));
      for (var frame = 0; frame < 6; frame++) {
        await tester.pump(const Duration(microseconds: 16667));
        final next = viewport.origin.dy;
        expect(next - last, inInclusiveRange(0, 14));
        last = next;
      }
      expect(last, closeTo(40, 0.001));
      await _scroll(
        tester,
        const Offset(0, 1.25),
        kind: PointerDeviceKind.trackpad,
      );
      expect(viewport.origin.dy, closeTo(41.25, 0.001));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('PDF viewer publishes a wheel page change to embed chrome', (
    tester,
  ) async {
    final lists = _pages(4);
    final controller = PdfViewerController(lists: lists);
    addTearDown(controller.dispose);
    final changed = <(int, int)>[];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: QudsPdfViewer(
          controller: controller,
          options: const PdfViewerOptions(fitPolicy: PdfFitPolicy.none),
          toolbarBuilder: (_, viewer) => Text('Toolbar ${viewer.pageIndex}'),
          statusBarBuilder: (_, viewer) => Text('Status ${viewer.pageIndex}'),
          onPageChanged: (page, count) => changed.add((page, count)),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Toolbar 0'), findsOneWidget);
    expect(find.text('Status 0'), findsOneWidget);
    expect(changed, [(0, 4)]);
    await _scroll(
      tester,
      Offset(
        0,
        PdfPageLayout.stackTop(lists, 1, 1) - controller.viewport.origin.dy,
      ),
      kind: PointerDeviceKind.trackpad,
    );
    await tester.pump();

    expect(changed, [(0, 4), (1, 4)]);
    expect(find.text('Toolbar 1'), findsOneWidget);
    expect(find.text('Status 1'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a burst of precise scroll events publishes one change', (
    tester,
  ) async {
    final viewport = VirtualViewport();
    var changed = 0;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: PdfCanvasView(
          lists: _pages(4),
          viewport: viewport,
          scale: 1,
          config: const OfficeSurfaceConfig(),
          onChanged: () => changed++,
        ),
      ),
    );
    final center = tester.getCenter(find.byType(PdfCanvasView));
    for (var event = 0; event < 12; event++) {
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(0, 3.25),
          kind: PointerDeviceKind.trackpad,
        ),
      );
    }
    await tester.pump();
    expect(viewport.origin.dy, 39);
    expect(changed, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('PDF rasters are reused nearby and evicted across long scrolls', (
    tester,
  ) async {
    final viewport = VirtualViewport();
    final lists = _pages(15);
    final renders = <int>[];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 400,
            height: 190,
            child: PdfCanvasView(
              lists: lists,
              viewport: viewport,
              scale: 1,
              config: const OfficeSurfaceConfig(),
              onRender: renders.add,
            ),
          ),
        ),
      ),
    );

    Future<void> scrollTo(int page) => _scroll(
      tester,
      Offset(
        0,
        PdfPageLayout.stackTop(lists, page, 1) + 108 - viewport.origin.dy,
      ),
      kind: PointerDeviceKind.trackpad,
    );

    await _waitForRaster(tester, () => renders.contains(0));
    await scrollTo(1);
    await _waitForRaster(tester, () => renders.contains(1));
    await scrollTo(0);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 25));
      await tester.pump();
    });
    expect(renders, [0, 1]);

    for (var page = 2; page < lists.length; page++) {
      await scrollTo(page);
      await _waitForRaster(tester, () => renders.contains(page));
    }
    await scrollTo(0);
    await _waitForRaster(tester, () => renders.last == 0);
    expect(renders.where((page) => page == 0), hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'an opaque full-page PDF scan retains its decoded image on zoom',
    (tester) async {
      const side = 32;
      final pixels = Uint8List(side * side * 3);
      for (var index = 0; index < pixels.length; index += 3) {
        pixels[index] = 170;
        pixels[index + 1] = 45;
        pixels[index + 2] = 105;
      }
      final document = PdfDocument()
        ..addPage(
          PdfPage(
            width: 360,
            height: 480,
            content: (PdfCanvas(
              360,
              480,
            )..drawImage('Scan', 0, 0, 360, 480)).toStream(),
            images: [
              PdfEmbeddedImage(
                name: 'Scan',
                width: side,
                height: side,
                bytes: pixels,
              ),
            ],
          ),
        );
      final lists = PdfFile.open(document.save()).displayLists();
      final rendered = <int>[];
      final key = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: RepaintBoundary(
            key: key,
            child: PdfCanvasView(
              lists: lists,
              viewport: VirtualViewport(scale: 0.75),
              scale: 0.75,
              config: const OfficeSurfaceConfig(),
              onRender: rendered.add,
            ),
          ),
        ),
      );
      await _waitForRaster(tester, () => rendered.contains(0));
      tester.renderObject<RenderPdfCanvas>(find.byType(PdfCanvasView)).scale =
          1.5;
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 230));
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final painted = await boundary.toImage();
        try {
          final bytes = (await painted.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final center =
              ((painted.height ~/ 2) * painted.width + painted.width ~/ 2) * 4;
          expect(
            [
              bytes.getUint8(center),
              bytes.getUint8(center + 1),
              bytes.getUint8(center + 2),
              bytes.getUint8(center + 3),
            ],
            [170, 45, 105, 255],
          );
        } finally {
          painted.dispose();
        }
      });
      await tester.pump();
      expect(rendered, [0]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('a page raster waits for decoded PDF images', (tester) async {
    const side = 256;
    final image = Uint8List(side * side * 3);
    for (var y = 0; y < side; y++) {
      for (var x = 0; x < side; x++) {
        final index = (y * side + x) * 3;
        image[index] = x;
        image[index + 1] = y;
        image[index + 2] = 60;
      }
    }
    final document = PdfDocument();
    final canvas = PdfCanvas(300, 400)..drawImage('Im1', 18, 30, 250, 250);
    document.addPage(
      PdfPage(
        width: 300,
        height: 400,
        content: canvas.toStream(),
        images: [
          PdfEmbeddedImage(
            name: 'Im1',
            width: side,
            height: side,
            bytes: image,
          ),
        ],
      ),
    );
    final rasterKey = GlobalKey();
    final lists = PdfFile.open(document.save()).displayLists();
    var rendered = false;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: rasterKey,
          child: PdfCanvasView(
            lists: lists,
            viewport: VirtualViewport(scale: 0.75),
            scale: 0.75,
            config: const OfficeSurfaceConfig(),
            showScrollIndicators: false,
            onRender: (page) => rendered = page == 0,
          ),
        ),
      ),
    );

    await _waitForRaster(tester, () => rendered);
    await tester.pump();
    final boundary =
        rasterKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final result = (await tester.runAsync(() async {
      final raster = await boundary.toImage();
      try {
        final bytes = (await raster.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final pageLeft = PdfPageLayout.crossStart(
          300,
          raster.width.toDouble(),
          inset: PdfPageLayout.gutter,
          showScrollIndicators: false,
        );
        final offset = (179 * raster.width + pageLeft.floor() + 143) * 4;
        return [
          bytes.getUint8(offset),
          bytes.getUint8(offset + 1),
          bytes.getUint8(offset + 2),
        ];
      } finally {
        raster.dispose();
      }
    }))!;
    expect(result[0], closeTo(128, 4));
    expect(result[1], closeTo(128, 4));
    expect(result[2], closeTo(60, 2));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
