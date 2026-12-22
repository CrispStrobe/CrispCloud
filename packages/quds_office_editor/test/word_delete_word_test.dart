import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

Future<WordEditorController> _open(WidgetTester tester, String text) async {
  final controller = WordEditorController(
    document: WmlDocument.empty(text: text),
  );
  addTearDown(controller.dispose);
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
  expect(controller.input.isAttached, isTrue);
  return controller;
}

Future<void> _chord(
  WidgetTester tester,
  LogicalKeyboardKey modifier,
  LogicalKeyboardKey key,
) async {
  await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(modifier);
  await tester.pump();
}

void _caretAt(WordEditorController controller, int index) => controller.caret
  ..logicalIndex = index
  ..collapseSelection();

void main() {
  for (final (platform, modifier) in [
    (TargetPlatform.windows, LogicalKeyboardKey.controlLeft),
    (TargetPlatform.macOS, LogicalKeyboardKey.altLeft),
  ]) {
    testWidgets('word deletion in both directions', (tester) async {
      final controller = await _open(tester, 'Hello world foo bar');
      String text() => controller.document.paragraphs.first.text;
      _caretAt(controller, 19);
      await _chord(tester, modifier, LogicalKeyboardKey.backspace);
      expect(text(), 'Hello world foo ');
      await _chord(tester, modifier, LogicalKeyboardKey.backspace);
      expect(text(), 'Hello world ');
      expect(controller.caret.logicalIndex, 12);
      _caretAt(controller, 0);
      await _chord(tester, modifier, LogicalKeyboardKey.delete);
      expect(text(), ' world ');
      expect(controller.caret.logicalIndex, 0);
      controller.undo();
      expect(text(), 'Hello world ');
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets('platform word selectors delete a word', (tester) async {
    final controller = await _open(tester, 'one two three');
    _caretAt(controller, 4);
    controller.input.performSelector('deleteWordForward:');
    expect(controller.document.paragraphs.first.text, 'one  three');
    controller.input.performSelector('deleteWordBackward:');
    expect(controller.document.paragraphs.first.text, ' three');
  });

  testWidgets('typing works again after the platform closes the connection', (
    tester,
  ) async {
    final controller = await _open(tester, 'a');
    _caretAt(controller, 1);
    tester.testTextInput.closeConnection();
    await tester.pump();
    expect(controller.input.isAttached, isFalse);
    controller.insertText('b');
    controller.input.attach(multiline: true);
    expect(controller.input.isAttached, isTrue);
    expect(controller.document.paragraphs.first.text, 'ab');
  });

  testWidgets('a late close leaves a newer text field connected', (
    tester,
  ) async {
    final controller = await _open(tester, 'a');
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: TextField(autofocus: true))),
    );
    await tester.pump();
    controller.input.connectionClosed();
    tester.testTextInput.enterText('still connected');
    await tester.pump();
    expect(find.text('still connected'), findsOneWidget);
  });
}
