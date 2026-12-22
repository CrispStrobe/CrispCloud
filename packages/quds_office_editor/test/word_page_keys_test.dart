import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

Future<WordEditorController> _open(
  WidgetTester tester, {
  int lines = 150,
}) async {
  final controller = WordEditorController(
    document: WmlDocument.empty(text: 'Line 0'),
  );
  addTearDown(controller.dispose);
  controller.caret
    ..logicalIndex = 6
    ..collapseSelection();
  for (var i = 1; i < lines; i++) {
    controller
      ..insertParagraphBreak()
      ..insertText('Line $i');
  }
  final focus = FocusNode();
  addTearDown(focus.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: QudsWordEditor(
          controller: controller,
          focusNode: focus,
          enableLiveProofing: false,
        ),
      ),
    ),
  );
  focus.requestFocus();
  await tester.pump();
  return controller;
}

Future<void> _key(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool control = false,
  bool shift = false,
}) async {
  if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

/// The blinking caret never settles, so wait for the clipboard instead.
Future<void> _settle(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

/// The caret line's top and bottom within the visible area.
(double, double) _caretOnScreen(WordEditorController controller) {
  final layout = controller.documentLaidOut;
  final scale = controller.viewport.scale * 96 / 72;
  final at = layout.bodyLineLocationsOf(controller.caret.paragraphIndex).first;
  final top =
      layout.pageStackTop(at.position.page, scale) +
      at.line.y * scale -
      controller.viewport.origin.dy;
  return (top, top + at.line.height * scale);
}

void _expectVisible(WordEditorController controller) {
  final (top, bottom) = _caretOnScreen(controller);
  expect(top, greaterThanOrEqualTo(0));
  expect(bottom, lessThanOrEqualTo(controller.viewport.extent.height));
}

void main() {
  testWidgets('Page Down and Page Up move by one screen and back', (
    tester,
  ) async {
    final controller = await _open(tester);
    await _key(tester, LogicalKeyboardKey.home, control: true);
    expect(controller.caret.paragraphIndex, 0);
    final seen = <int>[0];
    while (seen.last < 149 && seen.length < 60) {
      await _key(tester, LogicalKeyboardKey.pageDown);
      expect(controller.caret.paragraphIndex, greaterThan(seen.last));
      expect(controller.caret.isCollapsed, isTrue);
      _expectVisible(controller);
      seen.add(controller.caret.paragraphIndex);
    }
    expect(seen.last, 149);
    expect(seen.length, inInclusiveRange(5, 40));
    while (seen.last > 0 && seen.length < 120) {
      await _key(tester, LogicalKeyboardKey.pageUp);
      expect(controller.caret.paragraphIndex, lessThan(seen.last));
      _expectVisible(controller);
      seen.add(controller.caret.paragraphIndex);
    }
    expect(seen.last, 0);
  });

  testWidgets('Shift+Page Down selects', (tester) async {
    final controller = await _open(tester);
    await _key(tester, LogicalKeyboardKey.home, control: true);
    await _key(tester, LogicalKeyboardKey.pageDown, shift: true);
    final range = controller.caret.normalizedRange;
    expect((range.startPara, range.startIdx), (0, 0));
    expect(range.endPara, greaterThan(3));
  });

  testWidgets('Ctrl+Page Down and Ctrl+Page Up go to page starts', (
    tester,
  ) async {
    final controller = await _open(tester);
    await _key(tester, LogicalKeyboardKey.home, control: true);
    int firstOf(int page) =>
        controller.documentLaidOut.pages[page].lines.first.paragraphIndex;
    await _key(tester, LogicalKeyboardKey.pageDown, control: true);
    expect(controller.caret.paragraphIndex, firstOf(1));
    expect(controller.caret.logicalIndex, 0);
    _expectVisible(controller);
    await _key(tester, LogicalKeyboardKey.pageDown, control: true);
    expect(controller.caret.paragraphIndex, firstOf(2));
    await _key(tester, LogicalKeyboardKey.pageUp, control: true);
    expect(controller.caret.paragraphIndex, firstOf(1));
  });

  testWidgets('arrow keys keep the caret visible', (tester) async {
    final controller = await _open(tester);
    await _key(tester, LogicalKeyboardKey.home, control: true);
    for (var i = 0; i < 60; i++) {
      await _key(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(controller.caret.paragraphIndex, 60);
    _expectVisible(controller);
    for (var i = 0; i < 60; i++) {
      await _key(tester, LogicalKeyboardKey.arrowUp);
    }
    expect(controller.caret.paragraphIndex, 0);
    _expectVisible(controller);
  });

  testWidgets('Insert and Delete work as clipboard keys', (tester) async {
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String;
        }
        return call.method == 'Clipboard.getData' ? {'text': clipboard} : null;
      },
    );
    final controller = await _open(tester, lines: 1);
    String text() => controller.document.paragraphs.first.text;
    await _key(tester, LogicalKeyboardKey.home, shift: true);
    await _key(tester, LogicalKeyboardKey.delete, shift: true);
    await _settle(tester);
    expect(text(), isEmpty);
    await _key(tester, LogicalKeyboardKey.insert, shift: true);
    await _settle(tester);
    expect(text(), 'Line 0');
    await _key(tester, LogicalKeyboardKey.home, shift: true);
    await _key(tester, LogicalKeyboardKey.insert, control: true);
    await _settle(tester);
    expect(text(), 'Line 0');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
