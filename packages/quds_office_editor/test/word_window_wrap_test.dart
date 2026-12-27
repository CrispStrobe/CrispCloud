import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

const _sentence =
    'The committee reviewed the proposal and agreed that the timeline is '
    'realistic, provided that the funding arrives in time.';

WmlParagraph _p(String text) => WmlParagraph(inlines: [WmlRun(text: text)]);

WmlDocument _document() => WmlDocument(
  sections: [
    WmlSection(
      header: [_p('Header')],
      blocks: [
        for (var i = 0; i < 40; i++) _p('$i $_sentence'),
        WmlTable(
          grid: [200, 260],
          rows: [
            WmlTableRow(
              cells: [
                WmlTableCell(blocks: [_p('Left')]),
                WmlTableCell(blocks: [_p('Right')]),
              ],
            ),
          ],
        ),
      ],
    ),
  ],
);

void main() {
  Future<void> show(
    WidgetTester tester,
    WordEditorController controller, {
    bool wraps = true,
    Size size = const Size(360, 640),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QudsWordEditor(
            controller: controller,
            wrapsToWindow: wraps,
            enableLiveProofing: false,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  double rightEdge(WordEditorController controller) =>
      controller.viewport.scale *
      96 /
      72 *
      controller.documentLaidOut.maxPageWidth;

  testWidgets('wraps the text to a narrow window and back', (tester) async {
    final controller = WordEditorController(document: _document());
    addTearDown(controller.dispose);
    controller.viewport.fit = ViewportFit.narrow;
    await show(tester, controller, wraps: false);
    final pages = controller.documentLaidOut.pages.length;
    final pagesScale = controller.viewport.scale;
    expect(pagesScale, lessThan(0.7));

    await show(tester, controller);
    expect(controller.wrapsToWindow, isTrue);
    expect(controller.viewport.scale, 1);
    expect(rightEdge(controller), closeTo(360 - 14 - 16, 1));
    expect(controller.pageCount, greaterThan(pages));
    expect(controller.documentStats.pages, pages);
    expect(controller.document.sections.single.pageSize.width, 595.28);

    // Another window.
    await show(tester, controller, size: const Size(500, 640));
    expect(rightEdge(controller), closeTo(500 - 14 - 16, 1));

    // Larger letters are wrapped once the zoom is chosen.
    controller.setZoomPreservingPage(1.5);
    await tester.pump();
    expect(rightEdge(controller), greaterThan(500));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(rightEdge(controller), closeTo(500 - 14 - 16, 1));

    await show(tester, controller, wraps: false);
    expect(controller.wrapsToWindow, isFalse);
    expect(controller.pageCount, pages);
    expect(controller.viewport.fit, ViewportFit.narrow);
    expect(controller.viewport.scale, closeTo(pagesScale, 0.001));
  });

  testWidgets('keeps the place in the text', (tester) async {
    final controller = WordEditorController(document: _document());
    addTearDown(controller.dispose);
    controller.viewport.fit = ViewportFit.narrow;
    await show(tester, controller, wraps: false);

    int firstInView() {
      final layout = controller.documentLaidOut;
      final scale = controller.viewport.scale * 96 / 72;
      for (final (index, page) in layout.pages.indexed) {
        for (final line in page.lines) {
          final y = layout.pageStackTop(index, scale) + line.y * scale;
          if (y >= controller.viewport.origin.dy - 1) {
            return line.paragraphIndex;
          }
        }
      }
      return -1;
    }

    controller.viewport.origin = const Offset(0, 500);
    controller.refreshView();
    await tester.pump();
    final paragraph = firstInView();
    expect(paragraph, greaterThan(5));
    await show(tester, controller);
    expect(firstInView(), closeTo(paragraph, 1));
    await show(tester, controller, size: const Size(300, 640));
    expect(firstInView(), closeTo(paragraph, 1));
    await show(tester, controller, wraps: false);
    expect(firstInView(), closeTo(paragraph, 1));
  });

  testWidgets('edits, measures and saves the document as on its pages', (
    tester,
  ) async {
    final onPages = WordEditorController(document: _document());
    final wrapped = WordEditorController(document: _document());
    addTearDown(onPages.dispose);
    addTearDown(wrapped.dispose);
    final table = wrapped.document.sections.single.blocks.last as WmlTable;
    await show(tester, wrapped);
    expect(
      wrapped.displayedTableGridWidths(table),
      onPages.displayedTableGridWidths(
        onPages.document.sections.single.blocks.last as WmlTable,
      ),
    );

    Uint8List edit(WordEditorController controller) {
      controller.documentCaret
        ..paragraphIndex = 3
        ..logicalIndex = 1
        ..collapseSelection();
      controller.insertText(' new words');
      controller.insertParagraphBreak();
      return controller.saveBytes();
    }

    final expected = edit(onPages);
    final actual = edit(wrapped);
    await tester.pump();
    String body(Uint8List bytes) => WordDeserializer()
        .read(OfficeRepair.open(bytes))
        .paragraphs
        .map((p) => p.text)
        .join('\n');
    expect(body(actual), body(expected));
    final saved = WordDeserializer()
        .read(OfficeRepair.open(actual))
        .sections
        .single;
    expect(saved.pageSize.width, closeTo(595.28, 0.1));
    expect(saved.header.single.text, 'Header');

    // The view shows what was typed, and undoes it.
    bool shown(String text) => wrapped.documentLaidOut.pages
        .expand((page) => page.lines)
        .any((line) => (line.sourceText ?? '').contains(text));
    expect(shown('new words'), isTrue);
    wrapped
      ..undo()
      ..undo();
    await tester.pump();
    expect(shown('new words'), isFalse);
    expect(rightEdge(wrapped), closeTo(330, 1));
  });

  testWidgets('shows the pages while a header is edited', (tester) async {
    final controller = WordEditorController(document: _document());
    addTearDown(controller.dispose);
    await show(tester, controller);
    controller.beginHeaderFooterEdit(4, footer: false);
    await tester.pump();
    expect(controller.wrapsToWindow, isFalse);
    expect(controller.isEditingHeader, isTrue);
    controller.endHeaderFooterEdit();
    await tester.pump();
    expect(controller.wrapsToWindow, isTrue);
  });

  testWidgets('wraps a document that is opened in the view', (tester) async {
    final controller = WordEditorController(document: _document());
    addTearDown(controller.dispose);
    final bytes = controller.saveBytes();
    await show(tester, controller);
    final other = _document();
    controller.document = other;
    controller.refreshView();
    await tester.pump();
    expect(rightEdge(controller), closeTo(330, 1));

    controller.loadBytes(bytes);
    await tester.pump();
    await tester.pump();
    expect(controller.document, isNot(same(other)));
    expect(controller.wrapsToWindow, isTrue);
    expect(rightEdge(controller), closeTo(330, 1));
  });

  testWidgets('a table that fits its contents is saved as on the pages', (
    tester,
  ) async {
    List<double> saved(WordEditorController controller) {
      final table = controller.document.sections.single.blocks.last as WmlTable;
      controller.autoFitTable(WordTableAutoFit.contents, table: table);
      (table.rows.first.cells.first.blocks.first as WmlParagraph).inlines.add(
        WmlRun(text: ' $_sentence'),
      );
      controller
        ..relayout()
        ..saveBytes();
      return table.grid;
    }

    final onPages = WordEditorController(document: _document());
    final wrapped = WordEditorController(document: _document());
    addTearDown(onPages.dispose);
    addTearDown(wrapped.dispose);
    await show(tester, wrapped);
    final expected = saved(onPages);
    expect(expected.reduce((a, b) => a + b), greaterThan(300));
    expect(saved(wrapped), expected);
  });

  testWidgets('starts at the size of letters set in the system', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final controller = WordEditorController(document: _document());
    addTearDown(controller.dispose);
    await show(tester, controller);
    expect(controller.viewport.scale, 1.5);
    expect(rightEdge(controller), closeTo(330, 1));

    // A zoom that is chosen later stays, also after a look at the pages.
    controller.setZoomPreservingPage(1.2);
    await tester.pump(const Duration(milliseconds: 250));
    await show(tester, controller, wraps: false);
    await show(tester, controller);
    expect(controller.viewport.scale, 1.2);
  });
}
