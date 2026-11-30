import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

Future<void> _withModifier(
  WidgetTester tester,
  LogicalKeyboardKey modifier,
  LogicalKeyboardKey key,
) async {
  await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(modifier);
  await tester.pump();
}

void main() {
  testWidgets(
    'macOS Option navigates Unicode words and Shift extends the selection',
    (tester) async {
      final word = WordEditorController(
        document: WmlDocument.empty(text: 'first café second'),
      );
      final focus = FocusNode();
      addTearDown(word.dispose);
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: QudsWordEditor(
            controller: word,
            focusNode: focus,
            enableLiveProofing: false,
          ),
        ),
      );
      focus.requestFocus();
      await tester.pump();

      await _withModifier(
        tester,
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.arrowRight,
      );
      expect(word.caret.logicalIndex, 5);
      await _withModifier(
        tester,
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.arrowRight,
      );
      expect(word.caret.logicalIndex, 10);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await _withModifier(
        tester,
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.arrowLeft,
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(word.caret.logicalIndex, 6);
      expect(word.caret.selectionAnchor, 10);

      word.input.performSelector('moveWordLeft:');
      expect(word.caret.logicalIndex, 0);
      expect(word.caret.isCollapsed, isTrue);
      await _withModifier(
        tester,
        LogicalKeyboardKey.metaLeft,
        LogicalKeyboardKey.arrowRight,
      );
      expect(word.caret.logicalIndex, 'first café second'.length);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('Return creates one caret line per empty paragraph', (
    tester,
  ) async {
    final document = WmlDocument.empty(text: 'Alpha');
    document.paragraphs.single.properties.spacingAfter = 0;
    final word = WordEditorController(document: document);
    final focus = FocusNode();
    addTearDown(word.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: QudsWordEditor(
          controller: word,
          focusNode: focus,
          enableLiveProofing: false,
        ),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    word.caret
      ..logicalIndex = 5
      ..collapseSelection();
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
    }
    final paragraphs = document.paragraphs.toList();
    expect(paragraphs.map((p) => p.text), ['Alpha', '', '']);
    expect(word.caret.paragraphIndex, 2);
    expect(word.caret.logicalIndex, 0);
    final lines = word.documentLaidOut.pages.single.lines;
    expect(lines.map((line) => line.sourceParagraph), paragraphs);
    expect(lines[1].y, closeTo(lines[0].y + lines[0].height, 0.01));
    expect(lines[2].y, closeTo(lines[1].y + lines[1].height, 0.01));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(word.caret.paragraphIndex, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Shift+Return makes an inline break with DOCX round trip', (
    tester,
  ) async {
    final word = WordEditorController(
      document: WmlDocument.empty(text: 'AlphaBeta'),
    );
    final focus = FocusNode();
    addTearDown(word.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: QudsWordEditor(
          controller: word,
          focusNode: focus,
          enableLiveProofing: false,
        ),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    word.caret
      ..logicalIndex = 5
      ..collapseSelection();
    await _withModifier(
      tester,
      LogicalKeyboardKey.shiftLeft,
      LogicalKeyboardKey.enter,
    );
    expect(word.document.paragraphs.single.text, 'Alpha\nBeta');
    expect(word.documentLaidOut.pages.single.lines, hasLength(2));
    expect(word.caret.logicalIndex, 6);
    final reopened = WordDeserializer().read(
      OpcPackage.openBytes(word.saveBytes()),
    );
    expect(reopened.paragraphs.single.text, 'Alpha\nBeta');
    word.undo();
    expect(word.document.paragraphs.single.text, 'AlphaBeta');
    word.caret.logicalIndex = 'AlphaBeta'.length;
    word.caret.collapseSelection();
    await _withModifier(
      tester,
      LogicalKeyboardKey.shiftLeft,
      LogicalKeyboardKey.enter,
    );
    final lines = word.documentLaidOut.pages.single.lines;
    expect(lines, hasLength(2));
    expect(lines.last.emptyCaretOffset, 10);
    expect(word.caret.isOnLine(lines.last, lastOfParagraph: true), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('formatting marks paint empty paragraphs without editing', (
    tester,
  ) async {
    final document = WmlDocument.empty();
    final layout = WordLayoutEngine(font: null).layout(document);
    String documentXml() => WordSerializer()
        .write(document)
        .getPart('/word/document.xml')!
        .readText();
    final before = documentXml();
    const boundaryKey = ValueKey('formatting-marks');
    Future<ByteData> capture(bool visible) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: RepaintBoundary(
            key: boundaryKey,
            child: WordCanvas(
              document: document,
              laidOut: layout,
              caret: CaretEngine(),
              config: OfficeSurfaceConfig(
                showRulers: false,
                showFormattingMarks: visible,
              ),
            ),
          ),
        ),
      );
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(boundaryKey),
      );
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          return (await image.toByteData())!;
        } finally {
          image.dispose();
        }
      }))!;
    }

    final off = await capture(false);
    final on = await capture(true);
    expect(
      on.buffer.asUint8List(),
      isNot(orderedEquals(off.buffer.asUint8List())),
    );
    expect(
      (await capture(false)).buffer.asUint8List(),
      orderedEquals(off.buffer.asUint8List()),
    );
    expect(documentXml(), before);
  });
}
