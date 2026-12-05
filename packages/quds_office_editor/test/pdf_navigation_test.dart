import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

const _crop = PdfBox(llx: 100, lly: 200, urx: 700, ury: 1000);

PdfViewerController _controller() => PdfViewerController(
  lists: [
    for (final (index, rotation) in [0, 90, 180, 270].indexed)
      PdfDisplayList(
        page: PdfPageInfo(
          index: index,
          mediaBox: _crop,
          cropBox: _crop,
          rotate: rotation,
        ),
      ),
  ],
);

Uint8List _linkDocument() {
  final document = PdfDocument();
  final canvas = PdfCanvas(600, 800);
  canvas.showLatin(x: 80, y: 120, fontSize: 24, text: 'Jump', color: '1565C0');
  canvas.endText();
  document.addPage(
    PdfPage(
      width: 600,
      height: 800,
      content: canvas.toStream(),
      links: const [
        PdfLinkAnnot(
          x: 80,
          y: 95,
          width: 65,
          height: 36,
          destPage: 1,
          destX: 230,
          destY: 400,
        ),
        PdfLinkAnnot(
          x: 80,
          y: 180,
          width: 65,
          height: 36,
          destPage: 1,
          destX: 230,
          destY: 400,
        ),
      ],
    ),
  );
  for (var index = 0; index < 2; index++) {
    document.addPage(PdfPage(width: 600, height: 800, content: Uint8List(0)));
  }
  return document.save();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final horizontal in [false, true]) {
    test(
      'XYZ resolves cropped and rotated page coordinates (horizontal: $horizontal)',
      () {
        final controller = _controller();
        addTearDown(controller.dispose);
        controller.applyOptions(PdfViewerOptions(swipeHorizontal: horizontal));
        controller.viewport.extent = const Size(350, 280);
        controller.goToDestination(
          const PdfDestination(pageIndex: 1, left: 400, top: 700, zoom: 1.5),
        );
        expect(controller.pageIndex, 1);
        expect(controller.viewport.scale, 1.5);
        final paper = horizontal
            ? Offset(PdfPageLayout.stackStart(controller.lists, 1, 1.5), 24)
            : Offset(36, PdfPageLayout.stackTop(controller.lists, 1, 1.5));
        expect(controller.viewport.origin, paper + const Offset(1000, 600));
      },
    );
  }

  test('XYZ with null coordinates and zero zoom retains the current view', () {
    final controller = _controller();
    addTearDown(controller.dispose);
    controller.viewport.extent = const Size(350, 280);
    controller.viewport.origin = const Offset(105, 263);
    controller.viewport.scale = 1.25;
    controller.goToDestination(const PdfDestination(pageIndex: 0, zoom: 0));
    expect(controller.viewport.origin.dx, closeTo(105, 1e-8));
    expect(controller.viewport.origin.dy, closeTo(263, 1e-8));
    expect(controller.viewport.scale, 1.25);
    expect(controller.canGoBack, isFalse);
  });

  test(
    'different crop origins preserve XYZ null operands in PDF user space',
    () {
      const otherCrop = PdfBox(llx: 40, lly: 250, urx: 640, ury: 1050);
      final controller = PdfViewerController(
        lists: [
          PdfDisplayList(
            page: const PdfPageInfo(index: 0, mediaBox: _crop, cropBox: _crop),
          ),
          PdfDisplayList(
            page: const PdfPageInfo(
              index: 1,
              mediaBox: otherCrop,
              cropBox: otherCrop,
            ),
          ),
        ],
      );
      addTearDown(controller.dispose);
      controller.viewport.extent = const Size(350, 280);
      controller.goToDestination(
        const PdfDestination(pageIndex: 0, left: 300, top: 800),
      );
      controller.goToDestination(const PdfDestination(pageIndex: 1));
      expect(controller.viewport.origin.dx, closeTo(36 + 260 * 4 / 3, 1e-8));
      final top = PdfPageLayout.stackTop(controller.lists, 1, 1);
      expect(controller.viewport.origin.dy, closeTo(top + 250 * 4 / 3, 1e-8));
    },
  );

  test(
    'page, width, height, and rotated rectangle fits use the destination page',
    () {
      final controller = _controller();
      addTearDown(controller.dispose);
      controller.viewport.extent = const Size(614, 448);
      controller.goToDestination(
        const PdfDestination(pageIndex: 0, mode: PdfDestinationMode.fit),
      );
      expect(controller.viewport.scale, closeTo(400 / 800 * 3 / 4, 1e-8));
      controller.goToDestination(
        const PdfDestination(
          pageIndex: 1,
          mode: PdfDestinationMode.fitH,
          top: 700,
        ),
      );
      expect(controller.viewport.scale, closeTo(528 / 800 * 3 / 4, 1e-8));
      controller.goToDestination(
        const PdfDestination(
          pageIndex: 1,
          mode: PdfDestinationMode.fitV,
          left: 300,
        ),
      );
      expect(controller.viewport.scale, closeTo(400 / 600 * 3 / 4, 1e-8));
      const fitRect = PdfDestination(
        pageIndex: 1,
        mode: PdfDestinationMode.fitR,
        left: 200,
        top: 700,
        right: 400,
        bottom: 400,
      );
      expect(
        PdfPageLayout.destinationRect(controller.lists[1].page, fitRect),
        const Rect.fromLTRB(200, 100, 500, 300),
      );
      controller.goToDestination(fitRect);
      expect(controller.viewport.scale, closeTo(528 / 300 * 3 / 4, 1e-8));
      final double pageTop = PdfPageLayout.stackTop(
        controller.lists,
        1,
        controller.viewport.scale,
      );
      expect(controller.viewport.origin, Offset(352, pageTop + 128));
    },
  );

  test(
    'history restores exact page, pan and zoom and discards a replaced branch',
    () {
      final controller = _controller();
      addTearDown(controller.dispose);
      controller.viewport.extent = const Size(350, 280);
      controller.viewport.scale = 1.4;
      controller.viewport.origin = const Offset(70, 125);
      controller.viewportChanged();
      expect(controller.canGoBack, isFalse);
      controller.goToOutline(
        PdfOutlineNode(
          title: 'Rotated chapter',
          destination: const PdfDestination(
            pageIndex: 1,
            left: 400,
            top: 700,
            zoom: 1.75,
          ),
        ),
      );
      final Offset next = controller.viewport.origin;
      expect(controller.canGoBack, isTrue);
      expect(controller.canGoForward, isFalse);
      controller.goBack();
      expect(controller.pageIndex, 0);
      expect(controller.viewport.scale, 1.4);
      expect(controller.viewport.origin, const Offset(70, 125));
      expect(controller.canGoForward, isTrue);
      controller.goForward();
      expect(controller.pageIndex, 1);
      expect(controller.viewport.scale, 1.75);
      expect(controller.viewport.origin, next);
      controller.goBack();
      controller.goToPage(2);
      expect(controller.canGoForward, isFalse);
    },
  );

  test(
    'default page, scroll snapping, and no-op moves do not grow history',
    () {
      final controller = _controller();
      addTearDown(controller.dispose);
      controller.viewport.extent = const Size(350, 280);
      controller.applyOptions(
        const PdfViewerOptions(pageSnap: true, defaultPage: 1),
        jumpToDefaultPage: true,
      );
      controller.goToPage(1);
      final double page2Top = PdfPageLayout.stackTop(controller.lists, 2, 1);
      controller.viewport.origin = Offset(0, page2Top - 8);
      controller.snapToNearestPage();
      expect(controller.pageIndex, 2);
      expect(controller.canGoBack, isFalse);
      controller.goToPage(0);
      controller.goBack();
      expect(controller.pageIndex, 2);
      expect(controller.canGoBack, isFalse);
    },
  );

  test('history restores the page anchor after the viewport is resized', () {
    final controller = _controller();
    addTearDown(controller.dispose);
    controller.viewport.extent = const Size(1000, 280);
    controller.viewport.origin = const Offset(80, 125);
    controller.goToPage(1);
    controller.viewport.extent = const Size(700, 280);
    controller.goBack();
    expect(controller.pageIndex, 0);
    // The old left edge was centered at 93. The new page begins at the gutter.
    expect(controller.viewport.origin, const Offset(23, 125));
  });

  test(
    'history is bounded and clears when another document is installed',
    () async {
      final controller = _controller();
      addTearDown(controller.dispose);
      controller.viewport.extent = const Size(350, 280);
      for (var index = 0; index < 100; index++) {
        controller.goToPage(index.isEven ? 1 : 0);
      }
      var visits = 0;
      while (controller.canGoBack) {
        controller.goBack();
        visits++;
      }
      expect(visits, 64);
      expect(controller.canGoForward, isTrue);
      await controller.loadBytesAsync(_linkDocument());
      expect(controller.pageCount, 3);
      expect(controller.canGoBack, isFalse);
      expect(controller.canGoForward, isFalse);
    },
  );

  test('bookmark URLs use the existing safe-launch option', () {
    final controller = _controller();
    addTearDown(controller.dispose);
    final opened = <String>[];
    controller.onOpenUri = opened.add;
    controller.goToOutline(
      PdfOutlineNode(title: 'Site', uri: 'https://example.com'),
    );
    controller.goToOutline(
      PdfOutlineNode(title: 'Local path', uri: 'file:///a'),
    );
    controller.applyOptions(
      const PdfViewerOptions(preventLinkNavigation: true),
    );
    controller.goToOutline(
      PdfOutlineNode(title: 'Blocked', uri: 'https://example.com'),
    );
    expect(opened, ['https://example.com']);
    expect(controller.canGoBack, isFalse);
  });

  testWidgets(
    'a link over selectable text follows its target after pointer-up',
    (tester) async {
      final controller = PdfViewerController.fromBytes(
        _linkDocument(),
        config: const OfficeSurfaceConfig(
          mode: OfficeInteractionMode.selecting,
        ),
      );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: QudsPdfViewer(
            controller: controller,
            options: const PdfViewerOptions(fitPolicy: PdfFitPolicy.none),
          ),
        ),
      );
      final canvas = find.byType(PdfCanvasView);
      final Offset origin = tester.getTopLeft(canvas);
      final PdfTextRun run = controller.lists.first.runs.first;
      final Offset link =
          origin + Offset(36 + (run.x + 8) * 4 / 3, 24 + (run.y + 8) * 4 / 3);
      expect(tester.getRect(canvas).contains(link), isTrue);
      final gesture = await tester.startGesture(
        link,
        kind: PointerDeviceKind.mouse,
      );
      expect(controller.pageIndex, 0);
      expect(controller.selection?.isCollapsed, isTrue);
      await gesture.up();
      await tester.pump();
      expect(controller.pageIndex, 1);
      expect(controller.selection, isNull);
      expect(controller.canGoBack, isTrue);
      controller.goBack();
      await tester.pump();
      expect(controller.pageIndex, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );

  testWidgets('cancel and drag on a link rectangle do not activate it', (
    tester,
  ) async {
    final controller = PdfViewerController.fromBytes(_linkDocument());
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: QudsPdfViewer(
          controller: controller,
          options: const PdfViewerOptions(
            fitPolicy: PdfFitPolicy.none,
            pageFling: false,
          ),
        ),
      ),
    );
    final Offset link =
        tester.getTopLeft(find.byType(PdfCanvasView)) +
        const Offset(36 + 95 * 4 / 3, 24 + 190 * 4 / 3);
    final cancel = await tester.startGesture(
      link,
      kind: PointerDeviceKind.mouse,
    );
    expect(controller.pageIndex, 0);
    await cancel.cancel();
    await tester.pump();
    expect(controller.canGoBack, isFalse);
    final drag = await tester.startGesture(link, kind: PointerDeviceKind.mouse);
    await drag.moveBy(const Offset(0, -55));
    await drag.up();
    await tester.pump();
    expect(controller.pageIndex, 0);
    expect(controller.canGoBack, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
}
