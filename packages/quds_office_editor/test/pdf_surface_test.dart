import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

void main() {
  testWidgets('QudsPdfViewer opens writer bytes', (WidgetTester tester) async {
    final PdfDocument doc = PdfDocument(title: 'Viewer');
    final PdfCanvas canvas = PdfCanvas(300, 400)
      ..rect(10, 10, 40, 20)
      ..fill();
    doc.addPage(PdfPage(width: 300, height: 400, content: canvas.toStream()));
    final PdfViewerController controller = PdfViewerController.fromBytes(
      doc.save(),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: QudsPdfViewer(controller: controller),
      ),
    );
    expect(controller.pageCount, 1);
    expect(find.byType(PdfCanvasView), findsOneWidget);
    controller.dispose();
  });

  testWidgets('viewer interprets visible pages as it navigates', (
    tester,
  ) async {
    final doc = PdfDocument();
    for (var index = 0; index < 12; index++) {
      final canvas = PdfCanvas(300, 400);
      canvas.showLatin(
        x: 10,
        y: 20,
        fontSize: 12,
        text: 'Page $index',
        color: '1565C0',
      );
      canvas.endText();
      doc.addPage(PdfPage(width: 300, height: 400, content: canvas.toStream()));
    }
    final controller = PdfViewerController.fromBytes(doc.save());
    final pages = controller.lists.cast<DeferredPdfDisplayList>();
    expect(pages.every((list) => !list.isResolved), isTrue);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: QudsPdfViewer(controller: controller),
      ),
    );
    expect(pages[0].isResolved, isTrue);
    expect(pages[5].isResolved, isFalse);
    expect(pages[10].isResolved, isFalse);
    controller.goToPage(10);
    await tester.pump();
    expect(pages[10].isResolved, isTrue);
    expect(pages[10].plainText, 'Page 10');
    expect(pages[5].isResolved, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  test('changing a thumbnail source does not interpret unseen PDF pages', () {
    final doc = PdfDocument();
    for (var index = 0; index < 2; index++) {
      final canvas = PdfCanvas(300, 400)..fillRect(5, 5, 10, 10, '1565C0');
      doc.addPage(PdfPage(width: 300, height: 400, content: canvas.toStream()));
    }
    final pages = PdfFile.open(
      doc.save(),
    ).deferredDisplayLists().cast<DeferredPdfDisplayList>();
    final thumb = RenderPdfPageThumb(
      list: pages.first,
      selected: false,
      annots: const [],
    );
    addTearDown(thumb.dispose);
    thumb.list = pages.last;
    expect(pages.every((page) => !page.isResolved), isTrue);
  });

  testWidgets('constrained thumbnails fit the page and avoid link tints', (
    tester,
  ) async {
    final document = PdfDocument();
    final canvas = PdfCanvas(100, 100)..fillRect(20, 70, 60, 25, 'C80000');
    document.addPage(
      PdfPage(width: 100, height: 100, content: canvas.toStream()),
    );
    final file = PdfFile.open(document.save());
    final link = PdfAnnot(
      id: 1,
      subtype: 'Link',
      rect: const PdfRect(x: 0, y: 0, width: 100, height: 100),
      color: 0xff00ff00,
    );
    final key = GlobalKey();
    await tester.pumpWidget(
      Center(
        child: RepaintBoundary(
          key: key,
          child: SizedBox(
            width: 100,
            height: 40,
            child: PdfPageThumb(list: file.displayList(0), annots: [link]),
          ),
        ),
      ),
    );
    final raster = await tester.runAsync(() async {
      final image =
          await (key.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage();
      try {
        return await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      } finally {
        image.dispose();
      }
    });
    List<int> pixel(int x, int y) => [
      for (var index = 0; index < 4; index++)
        raster!.getUint8((y * 100 + x) * 4 + index),
    ];
    expect(pixel(50, 33), [200, 0, 0, 255]);
    expect(pixel(50, 10), [255, 255, 255, 255]);
    expect(pixel(15, 33), [255, 255, 255, 255]);
  });

  test('editor highlight then save grows the package', () {
    final PdfDocument doc = PdfDocument();
    final PdfCanvas canvas = PdfCanvas(300, 400);
    canvas.showLatin(x: 10, y: 20, fontSize: 12, text: 'Hi', color: '1565C0');
    canvas.endText();
    doc.addPage(PdfPage(width: 300, height: 400, content: canvas.toStream()));
    final PdfEditorController editor = PdfEditorController.fromBytes(
      doc.save(),
    );
    editor.selectPage(0);
    editor.highlightSelection();
    final int before = editor.file!.originalBytes.length;
    expect(editor.saveBytes().length, greaterThan(before));
    editor.undo();
    expect(editor.file!.annotsOn(0), isEmpty);
    editor.dispose();
  });

  test('setScale zooms about the view center and clamps', () {
    final PdfDocument doc = PdfDocument();
    final PdfCanvas canvas = PdfCanvas(300, 400)
      ..rect(10, 10, 40, 20)
      ..fill();
    doc.addPage(PdfPage(width: 300, height: 400, content: canvas.toStream()));
    final PdfEditorController editor = PdfEditorController.fromBytes(
      doc.save(),
    );
    editor.viewport.extent = const Size(400, 300);
    editor.viewport.origin = const Offset(0, 200);
    editor.setScale(2, animate: false);
    expect(editor.viewport.scale, 2);
    expect(editor.viewport.origin.dy, greaterThan(200));
    editor.setScale(0.1, animate: false);
    expect(editor.viewport.scale, VirtualViewport.minScale);
    editor.setScale(10, animate: false);
    expect(editor.viewport.scale, VirtualViewport.maxScale);
    editor.zoomBy(1, animate: false);
    expect(editor.viewport.scale, VirtualViewport.maxScale);
    editor.dispose();
  });

  testWidgets('viewer canvas picks up controller scale', (
    WidgetTester tester,
  ) async {
    final PdfDocument doc = PdfDocument();
    final PdfCanvas canvas = PdfCanvas(300, 400)
      ..rect(10, 10, 40, 20)
      ..fill();
    doc.addPage(PdfPage(width: 300, height: 400, content: canvas.toStream()));
    final PdfViewerController controller = PdfViewerController.fromBytes(
      doc.save(),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: QudsPdfViewer(controller: controller),
      ),
    );
    controller.setScale(2, animate: false);
    await tester.pump();
    final PdfCanvasView view = tester.widget(find.byType(PdfCanvasView));
    expect(view.scale, 2);
    expect(controller.viewport.scale, 2);
    controller.dispose();
  });

  testWidgets('clicking a URI link asks the host to open it', (
    WidgetTester tester,
  ) async {
    final PdfDocument doc = PdfDocument();
    final PdfCanvas canvas = PdfCanvas(300, 400)
      ..rect(10, 10, 40, 20)
      ..fill();
    canvas.showLatin(
      x: 40,
      y: 66,
      fontSize: 12,
      text: 'Sample notes',
      color: '1565C0',
    );
    canvas.endText();
    doc.addPage(
      PdfPage(
        width: 300,
        height: 400,
        content: canvas.toStream(),
        links: const <PdfLinkAnnot>[
          PdfLinkAnnot(
            x: 40,
            y: 50,
            width: 140,
            height: 24,
            uri: 'https://quds.office/samples/widgets',
          ),
        ],
      ),
    );
    final PdfViewerController controller = PdfViewerController.fromBytes(
      doc.save(),
    );
    String? opened;
    controller.onOpenUri = (String uri) => opened = uri;
    expect(controller.lists.single.runs, isNotEmpty);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 420,
          height: 640,
          child: QudsPdfViewer(controller: controller),
        ),
      ),
    );
    await tester.pump();
    final Finder viewFinder = find.byType(PdfCanvasView);
    final Offset origin = tester.getTopLeft(viewFinder);
    final Size view = tester.getSize(viewFinder);
    const double scale = 96 / 72;
    const double pageW = 300 * scale;
    final double viewW = view.width - 14;
    final double left = viewW > pageW + 72 ? (viewW - pageW) / 2 : 36;
    await tester.tapAt(origin + Offset(left + 110 * scale, 24 + 62 * scale));
    await tester.pump();
    expect(opened, 'https://quds.office/samples/widgets');
    controller.dispose();
  });

  test('PDF context menu splits viewer and editor commands', () {
    final PdfDocument doc = PdfDocument();
    final PdfCanvas canvas = PdfCanvas(300, 400);
    canvas.showLatin(
      x: 40,
      y: 66,
      fontSize: 12,
      text: 'Notes',
      color: '000000',
    );
    canvas.endText();
    doc.addPage(PdfPage(width: 300, height: 400, content: canvas.toStream()));
    final bytes = doc.save();
    final PdfViewerController viewer = PdfViewerController.fromBytes(bytes);
    final List<String> viewIds = OfficeContextMenu.pdf(
      controller: viewer,
      hit: const PdfContextHit(globalPosition: Offset.zero, pageIndex: 0),
    ).map((OfficeContextAction action) => action.id).toList();
    expect(
      viewIds,
      containsAll(<String>['copy', 'zoomIn', 'fitPage', 'nextPage']),
    );
    expect(viewIds, isNot(contains('highlight')));
    viewer.dispose();

    final PdfEditorController editor = PdfEditorController.fromBytes(bytes);
    final List<String> editIds = OfficeContextMenu.pdf(
      controller: editor,
      hit: const PdfContextHit(globalPosition: Offset.zero, pageIndex: 0),
    ).map((OfficeContextAction action) => action.id).toList();
    expect(
      editIds,
      containsAll(<String>['highlight', 'strikethrough', 'rotatePage', 'undo']),
    );
    editor.dispose();
  });

  testWidgets('right-click on a PDF page opens the context menu', (
    WidgetTester tester,
  ) async {
    final PdfDocument doc = PdfDocument();
    final PdfCanvas canvas = PdfCanvas(300, 400)
      ..rect(10, 10, 40, 20)
      ..fill();
    doc.addPage(PdfPage(width: 300, height: 400, content: canvas.toStream()));
    final PdfViewerController controller = PdfViewerController.fromBytes(
      doc.save(),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 800,
          height: 600,
          child: QudsPdfViewer(controller: controller),
        ),
      ),
    );
    await tester.pump();
    final Finder viewFinder = find.byType(PdfCanvasView);
    final Offset origin = tester.getTopLeft(viewFinder);
    await tester.tapAt(
      origin + const Offset(80, 80),
      buttons: kSecondaryMouseButton,
    );
    await tester.pump();
    expect(find.text('Zoom in'), findsOneWidget);
    expect(find.text('Fit page'), findsOneWidget);
    expect(find.text('Highlight'), findsNothing);
    controller.dispose();
  });

  test('goToPage scrolls the stack and thumbs can be hit', () {
    final PdfDocument doc = PdfDocument();
    for (int i = 0; i < 3; i++) {
      final PdfCanvas canvas = PdfCanvas(300, 400)
        ..rect(10, 10, 40, 20)
        ..fill();
      doc.addPage(PdfPage(width: 300, height: 400, content: canvas.toStream()));
    }
    final PdfEditorController editor = PdfEditorController.fromBytes(
      doc.save(),
    );
    editor.viewport.extent = const Size(400, 300);
    editor.goToPage(2);
    expect(editor.pageIndex, 2);
    expect(editor.viewport.origin.dy, greaterThan(400));
    editor.viewport.origin = Offset.zero;
    editor.viewport.extent = const Size(400, 200);
    editor.adoptVisiblePage();
    expect(editor.pageIndex, 0);
    editor.dispose();
  });

  test('text selection copies a run slice and word bounds', () {
    const PdfTextRun run = PdfTextRun(
      text: 'Hello PDF',
      x: 10,
      y: 20,
      width: 90,
      height: 12,
    );
    final PdfDisplayList list = PdfDisplayList(
      page: const PdfPageInfo(
        index: 0,
        mediaBox: PdfBox(llx: 0, lly: 0, urx: 300, ury: 400),
        cropBox: PdfBox(llx: 0, lly: 0, urx: 300, ury: 400),
      ),
      runs: <PdfTextRun>[run],
    );
    final PdfTextSelection range = PdfTextSelection(
      anchor: const PdfTextHit(page: 0, run: 0, offset: 0),
      extent: const PdfTextHit(page: 0, run: 0, offset: 5),
    );
    expect(range.plainText(<PdfDisplayList>[list]), 'Hello');
    expect(range.boxes(<PdfDisplayList>[list]), isNotEmpty);
    expect(PdfTextSelection.offsetAt(run, 10), 0);
    expect(PdfTextSelection.offsetAt(run, 100), 9);
    expect(
      PdfTextSelection.word(
        const PdfTextHit(page: 0, run: 0, offset: 7),
        run,
      ).plainText(<PdfDisplayList>[list]),
      'PDF',
    );
  });

  test('RTL selection starts at the right edge and grows left', () {
    const PdfTextRun word = PdfTextRun(
      text: 'تقرير',
      x: 10,
      y: 20,
      width: 100,
      height: 12,
    );
    expect(PdfTextSelection.offsetAt(word, 108), 0);
    expect(PdfTextSelection.offsetAt(word, 12), 5);
    final Rect head = PdfTextSelection.sliceRect(word, 0, 1);
    expect(head.right, closeTo(110, 0.01));
    expect(head.left, greaterThan(80));

    const PdfTextRun left = PdfTextRun(
      text: 'ر',
      x: 20,
      y: 20,
      width: 12,
      height: 12,
    );
    const PdfTextRun mid = PdfTextRun(
      text: 'ق',
      x: 50,
      y: 20,
      width: 12,
      height: 12,
    );
    const PdfTextRun right = PdfTextRun(
      text: 'ت',
      x: 80,
      y: 20,
      width: 12,
      height: 12,
    );
    const PdfTextRun below = PdfTextRun(
      text: 'A',
      x: 20,
      y: 48,
      width: 12,
      height: 12,
    );
    final PdfDisplayList arabic = PdfDisplayList(
      page: const PdfPageInfo(
        index: 0,
        mediaBox: PdfBox(llx: 0, lly: 0, urx: 300, ury: 400),
        cropBox: PdfBox(llx: 0, lly: 0, urx: 300, ury: 400),
      ),
      runs: <PdfTextRun>[left, mid, right, below],
    );
    final PdfTextSelection drag = PdfTextSelection(
      anchor: const PdfTextHit(page: 0, run: 2, offset: 0),
      extent: const PdfTextHit(page: 0, run: 0, offset: 1),
    );
    final List<({int page, Rect rect})> boxes = drag.boxes(<PdfDisplayList>[
      arabic,
    ]);
    expect(boxes, hasLength(3));
    expect(
      boxes.any((({int page, Rect rect}) box) => box.rect.top > 40),
      isFalse,
    );
    final double rightEdge = boxes
        .map((({int page, Rect rect}) box) => box.rect.right)
        .reduce((double a, double b) => a > b ? a : b);
    expect(rightEdge, closeTo(92, 0.01));
    const PdfTextRun nextLine = PdfTextRun(
      text: 'س',
      x: 50,
      y: 34,
      width: 12,
      height: 16,
    );
    final PdfDisplayList tight = PdfDisplayList(
      page: arabic.page,
      runs: <PdfTextRun>[left, mid, right, nextLine],
    );
    final List<({int page, Rect rect})> oneLine = drag.boxes(<PdfDisplayList>[
      tight,
    ]);
    expect(oneLine, hasLength(3));
    expect(
      oneLine.any((({int page, Rect rect}) box) => box.rect.top > 30),
      isFalse,
    );
  });

  test('select page highlights every run, not the endpoint x-band', () {
    const PdfTextRun title = PdfTextRun(
      text: 'Title',
      x: 40,
      y: 20,
      width: 40,
      height: 14,
    );
    const PdfTextRun body = PdfTextRun(
      text: 'Body text that used to be missed',
      x: 40,
      y: 48,
      width: 220,
      height: 12,
    );
    const PdfTextRun foot = PdfTextRun(
      text: 'End',
      x: 40,
      y: 80,
      width: 24,
      height: 12,
    );
    final PdfDisplayList page = PdfDisplayList(
      page: const PdfPageInfo(
        index: 0,
        mediaBox: PdfBox(llx: 0, lly: 0, urx: 300, ury: 400),
        cropBox: PdfBox(llx: 0, lly: 0, urx: 300, ury: 400),
      ),
      runs: <PdfTextRun>[title, body, foot],
    );
    final PdfTextSelection all = PdfTextSelection(
      anchor: const PdfTextHit(page: 0, run: 0, offset: 0),
      extent: PdfTextHit(page: 0, run: 2, offset: foot.text.length),
    );
    final List<({int page, Rect rect})> boxes = all.boxes(<PdfDisplayList>[
      page,
    ]);
    expect(boxes, hasLength(3));
    expect(boxes.every((({int page, Rect rect}) box) => box.page == 0), isTrue);
    expect(boxes[1].rect.width, greaterThan(200));
  });

  test('page-limited selection keeps whole-document drag geometry', () {
    const box = PdfBox(llx: 0, lly: 0, urx: 300, ury: 400);
    final pages = List.generate(
      4,
      (i) => PdfDisplayList(
        page: PdfPageInfo(index: i, mediaBox: box, cropBox: box),
        runs: const [
          PdfTextRun(text: 'alpha', x: 10, y: 12, width: 50, height: 12),
          PdfTextRun(text: 'beta', x: 10, y: 24, width: 40, height: 12),
        ],
      ),
    );
    for (final selection in const [
      PdfTextSelection(
        anchor: PdfTextHit(page: 3, run: 1, offset: 2),
        extent: PdfTextHit(page: 1, run: 0, offset: 2),
      ),
      PdfTextSelection(
        anchor: PdfTextHit(page: 1, run: 0, offset: 0),
        extent: PdfTextHit(page: 3, run: 1, offset: 4),
      ),
      PdfTextSelection(
        anchor: PdfTextHit(page: 2, run: 0, offset: 1),
        extent: PdfTextHit(page: 2, run: 0, offset: 4),
      ),
    ]) {
      final all = selection.boxes(pages);
      expect(all, isNotEmpty);
      for (var page = 0; page < pages.length; page++) {
        expect(
          selection.boxes(pages, page: page),
          all.where((box) => box.page == page).toList(),
        );
      }
    }
  });

  test('find and select all leave offscreen picture pages deferred', () {
    final doc = PdfDocument();
    for (var index = 0; index < 3; index++) {
      final canvas = PdfCanvas(300, 400)
        ..drawImage('Scan', 12, 40, 280, 300)
        ..showLatin(
          x: 10,
          y: 20,
          fontSize: 12,
          text: 'Scan page $index',
          color: '1565C0',
        );
      doc.addPage(
        PdfPage(
          width: 300,
          height: 400,
          content: canvas.toStream(),
          images: [
            PdfEmbeddedImage(
              name: 'Scan',
              width: 1,
              height: 1,
              bytes: Uint8List.fromList([0, index * 50, 25]),
            ),
          ],
        ),
      );
    }
    final controller = PdfEditorController.fromBytes(doc.save());
    addTearDown(controller.dispose);
    final pages = controller.lists.cast<DeferredPdfDisplayList>();
    final marks = controller.find('page 2');
    expect(marks.single.page, 2);
    expect(marks.single.rects, isNotEmpty);
    expect(pages.every((page) => !page.isResolved), isTrue);
    controller.selectAll();
    expect(controller.copySelection(), contains('Scan page 1'));
    expect(pages.every((page) => !page.isResolved), isTrue);
    expect(controller.find('scan page').map((mark) => mark.page), [0, 1, 2]);
    final beforePaint = controller.find('page 1').single.rects;
    expect(pages[1].ops, isNotEmpty);
    expect(controller.find('page 1').single.rects, beforePaint);
    controller.deletePageAt(0);
    expect(controller.find('page 0'), isEmpty);
    expect(controller.find('page 1').single.page, 0);
  });

  test('find maps supplementary characters and text across line breaks', () {
    const box = PdfBox(llx: 0, lly: 0, urx: 300, ury: 400);
    final list = PdfDisplayList(
      page: const PdfPageInfo(index: 0, mediaBox: box, cropBox: box),
      runs: const [
        PdfTextRun(text: 'a😀B', x: 10, y: 10, width: 40, height: 12),
        PdfTextRun(
          text: 'Cat',
          x: 10,
          y: 24,
          width: 30,
          height: 12,
          breakBefore: true,
        ),
      ],
    );
    final session = PdfFind();
    expect(session.find([list], '😀').single.rects, [
      const Rect.fromLTWH(20, 10, 20, 12),
    ]);
    final crossing = session.find([list], 'b\ncat').single;
    expect(crossing.firstRun, 0);
    expect(crossing.lastRun, 1);
    expect(crossing.rects, [
      const Rect.fromLTWH(40, 10, 10, 12),
      const Rect.fromLTWH(10, 24, 30, 12),
    ]);
    expect(session.find([list], 'cat').single.preview, 'a😀b cat');
  });

  test('find ignores case, marks and ligatures in all scripts', () {
    const box = PdfBox(llx: 0, lly: 0, urx: 300, ury: 400);
    PdfDisplayList page(List<String> runs) => PdfDisplayList(
      page: const PdfPageInfo(index: 0, mediaBox: box, cropBox: box),
      runs: [
        for (final (i, text) in runs.indexed)
          PdfTextRun(text: text, x: 10 + i * 50, y: 10, width: 50, height: 12),
      ],
    );
    for (final (runs, query, found) in [
      (['אמר בְּרֵאשִׁית בָּרָא'], 'בראשית', 1),
      (['אמר בראשית ברא'], 'בְּרֵאשִׁית', 1),
      // A point in a run of its own, and letters with their points
      (['ש', '\u05B8', 'לום'], 'שלום', 1),
      (['\uFB2Aלום'], 'שלום', 1),
      (['Ἐ', 'ν', ' ', 'ἀ', 'ρ', 'χ', 'ῇ'], 'εν αρχη', 1),
      (['λόγος ΛΟΓΟΣ λο\u0301γου'], 'ΛΌΓΟΣ', 2),
      (['مُحَمَّد'], 'محمد', 1),
      (['Über ÜBER uber'], 'über', 2),
      (['ﬁnden, eﬃzient, Aſt'], 'finden', 1),
      (['ﬁnden, eﬃzient, Aſt'], 'effizient', 1),
      (['ﬁnden, eﬃzient, Aſt'], 'ast', 1),
      // Typographic signs are found with those of a keyboard.
      (['don’t z.\u00A0B. „so“ כל־העם'], "don't", 1),
      (['don’t z.\u00A0B. „so“ כל־העם'], 'z. B. "so"', 1),
      (['don’t z.\u00A0B. „so“ כל־העם'], 'כל-העם', 1),
      // Latin accents count.
      (['schon scho\u0308n'], 'schon', 1),
      (['schon schön'], 'schon', 1),
    ]) {
      expect(
        PdfFind.search([page(runs)], query),
        hasLength(found),
        reason: '$query in $runs',
      );
    }
    // The marks of a word are part of the hit.
    expect(
      PdfFind.search([
        page(['אָב']),
      ], 'אב').single.rects.single.width,
      50,
    );
  });

  testWidgets('viewer keeps search results stable when navigating hits', (
    tester,
  ) async {
    const box = PdfBox(llx: 0, lly: 0, urx: 300, ury: 400);
    final controller = PdfViewerController(
      lists: List.generate(
        4,
        (page) => PdfDisplayList(
          page: PdfPageInfo(index: page, mediaBox: box, cropBox: box),
          runs: [
            if (page != 1)
              const PdfTextRun(
                text: 'sample sample',
                x: 10,
                y: 20,
                width: 120,
                height: 12,
              ),
          ],
        ),
      ),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: QudsPdfViewer(controller: controller),
      ),
    );
    final snapshot = controller.find('sample') as PdfFindResults;
    final canvas = find.byType(PdfCanvasView);
    await tester.pump();
    expect(tester.widget<PdfCanvasView>(canvas).findMarks, same(snapshot));
    expect(snapshot.indicesOnPage(0), [0, 1]);
    expect(snapshot.indicesOnPage(1), isEmpty);
    expect(snapshot.indicesOnPage(2), [2, 3]);
    expect(snapshot.indicesOnPage(3), [4, 5]);
    expect(snapshot.indicesOnPage(4), isEmpty);
    expect(controller.findPrevious()?.page, 3);
    await tester.pump();
    expect(tester.widget<PdfCanvasView>(canvas).findIndex, 5);
    expect(tester.widget<PdfCanvasView>(canvas).findMarks, same(snapshot));

    controller.find('nomatch');
    await tester.pump();
    expect(tester.widget<PdfCanvasView>(canvas).findMarks, isEmpty);
    expect(tester.widget<PdfCanvasView>(canvas).findIndex, -1);
    expect(snapshot.indicesOnPage(3), [4, 5]);
    expect(() => snapshot.clear(), throwsUnsupportedError);
  });

  test('find highlights the matching span on its page only', () {
    const PdfTextRun other = PdfTextRun(
      text: 'alpha',
      x: 10,
      y: 10,
      width: 40,
      height: 12,
    );
    const PdfTextRun hello = PdfTextRun(
      text: 'Hel',
      x: 10,
      y: 30,
      width: 24,
      height: 12,
    );
    const PdfTextRun lo = PdfTextRun(
      text: 'lo world',
      x: 34,
      y: 30,
      width: 70,
      height: 12,
    );
    final PdfPageInfo info = const PdfPageInfo(
      index: 0,
      mediaBox: PdfBox(llx: 0, lly: 0, urx: 300, ury: 400),
      cropBox: PdfBox(llx: 0, lly: 0, urx: 300, ury: 400),
    );
    final List<PdfFindMark> hits = PdfFind.search(<PdfDisplayList>[
      PdfDisplayList(page: info, runs: <PdfTextRun>[other]),
      PdfDisplayList(page: info, runs: <PdfTextRun>[hello, lo]),
    ], 'hello');
    expect(hits, hasLength(1));
    expect(hits.single.page, 1);
    expect(hits.single.rects, isNotEmpty);
    expect(PdfFind.fold('الإغلاق'), PdfFind.fold('الاغلاق'));
    expect(
      PdfFind.search(<PdfDisplayList>[
        PdfDisplayList(
          page: info,
          runs: const <PdfTextRun>[
            PdfTextRun(text: 'الاغلاق', x: 10, y: 10, width: 60, height: 14),
          ],
        ),
      ], 'الإغلاق'),
      hasLength(1),
    );
  });
}
