import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

WordEditorController _word(List<List<WmlRun>> paragraphs) =>
    WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              for (final runs in paragraphs) WmlParagraph(inlines: [...runs]),
            ],
          ),
        ],
      ),
    );

String _text(WordEditorController controller, [int paragraph = 0]) =>
    controller.document.paragraphs.elementAt(paragraph).text;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('typeText in Word', () {
    test('inserts at the caret and replaces what a dead key left', () {
      final controller = _word([
        [WmlRun(text: 'λογος')],
      ]);
      addTearDown(controller.dispose);
      controller.caret
        ..logicalIndex = 2
        ..collapseSelection();
      expect(controller.textBeforeCaret, 'λο');
      controller.typeText('ό', delete: 1);
      expect(_text(controller), 'λόγος');
      expect(controller.caret.logicalIndex, 2);
      expect(controller.caret.isCollapsed, isTrue);
      controller.commands.undo();
      expect(_text(controller), 'λογος');
    });

    test('keeps the formatting of the letter it replaces', () {
      final controller = _word([
        [
          WmlRun(text: 'αβ'),
          WmlRun(text: 'γ', properties: WmlRunProps(bold: true)),
        ],
      ]);
      addTearDown(controller.dispose);
      controller.caret
        ..logicalIndex = 3
        ..collapseSelection();
      controller.typeText('δε', delete: 1);
      expect(_text(controller), 'αβδε');
      final last = controller.document.paragraphs.first.inlines
          .whereType<WmlRun>()
          .last;
      expect(last.text, 'δε');
      expect(last.properties.bold, isTrue);
    });

    test('replaces a selection and ignores the characters to delete', () {
      final controller = _word([
        [WmlRun(text: 'abcdef')],
      ]);
      addTearDown(controller.dispose);
      controller.caret
        ..selectionAnchor = 2
        ..logicalIndex = 4;
      expect(controller.textBeforeCaret, '');
      controller.typeText('ש', delete: 5);
      expect(_text(controller), 'abשef');
    });

    test('takes nothing in a read-only document', () {
      final controller = WordEditorController(
        config: const OfficeSurfaceConfig(mode: OfficeInteractionMode.viewing),
      );
      addTearDown(controller.dispose);
      expect(controller.textBeforeCaret, isNull);
      controller.typeText('א');
      expect(_text(controller), isEmpty);
      expect(controller.captureTextScope(), isNull);
    });
  });

  group('applyTextChanges', () {
    test('a paragraph scope cannot silently include other paragraphs', () {
      final controller = _word([
        [WmlRun(text: 'abc')],
        [WmlRun(text: 'def')],
      ]);
      addTearDown(controller.dispose);
      controller.caret
        ..paragraphIndex = 1
        ..logicalIndex = 2
        ..collapseSelection();
      final scope = controller.captureTextScope(currentParagraphOnly: true)!;
      expect(scope.texts, ['def']);
      expect(scope.ranges, [(start: 0, end: 3)]);
      controller.caret.selectionAnchorParagraph = 0;
      expect(controller.captureTextScope(currentParagraphOnly: true), isNull);
      expect(controller.captureTextScope()!.texts, ['abc', 'def']);
    });


    test('adds marks across runs in one undo step', () {
      final controller = _word([
        [
          WmlRun(text: 'של', properties: WmlRunProps(bold: true)),
          WmlRun(text: 'ום'),
        ],
        [WmlRun(text: 'plain')],
      ]);
      addTearDown(controller.dispose);
      controller.caret
        ..logicalIndex = 4
        ..collapseSelection();
      final scope = controller.captureTextScope()!;
      expect(scope.isSelection, isFalse);
      expect(scope.texts, ['שלום', 'plain']);
      final count = controller.applyTextChanges(scope, [
        [
          (start: 1, end: 1, text: '\u05c1\u05b8'),
          (start: 2, end: 2, text: ''),
          (start: 3, end: 3, text: '\u05b9'),
        ],
        [],
      ]);
      expect(count, 3);
      expect(_text(controller), 'שָׁלוֹם'.replaceAll('שָׁ', 'ש\u05c1\u05b8'));
      expect(
        controller.document.paragraphs.first.inlines.whereType<WmlRun>().map(
          (run) => (run.text, run.properties.bold),
        ),
        [('ש\u05c1\u05b8ל', true), ('ו\u05b9ם', false)],
      );
      expect(controller.caret.logicalIndex, 7);
      controller.commands.undo();
      expect(_text(controller), 'שלום');
      controller.commands.redo();
      expect(_text(controller), 'ש\u05c1\u05b8לו\u05b9ם');
    });

    test('a change over two runs leaves its text in the first', () {
      final controller = _word([
        [
          WmlRun(text: 'xα'),
          WmlRun(text: '\u0301y', properties: WmlRunProps(italic: true)),
        ],
      ]);
      addTearDown(controller.dispose);
      final scope = controller.captureTextScope()!;
      controller.applyTextChanges(scope, [
        [(start: 1, end: 3, text: 'ά')],
      ]);
      expect(
        controller.document.paragraphs.first.inlines.whereType<WmlRun>().map(
          (run) => run.text,
        ),
        ['xά', 'y'],
      );
    });

    test('covers only the selection but shows the whole paragraph', () {
      final controller = _word([
        [WmlRun(text: 'ἐν ἀρχῇ ἦν')],
      ]);
      addTearDown(controller.dispose);
      controller.caret
        ..selectionAnchor = 3
        ..logicalIndex = 7;
      final scope = controller.captureTextScope()!;
      expect(scope.isSelection, isTrue);
      expect(scope.texts, ['ἐν ἀρχῇ ἦν']);
      expect(scope.ranges, [(start: 3, end: 7)]);
    });

    test('refuses a text that changed meanwhile, and tracked changes', () {
      final controller = _word([
        [WmlRun(text: 'abc')],
      ]);
      addTearDown(controller.dispose);
      final scope = controller.captureTextScope()!;
      controller.typeText('x');
      expect(
        controller.applyTextChanges(scope, [
          [(start: 0, end: 1, text: 'z')],
        ]),
        isNull,
      );
      controller.document.trackRevisions = true;
      expect(controller.captureTextScope(), isNull);
    });
  });

  test('typing starts and continues a cell', () {
    final controller = SheetEditorController();
    addTearDown(controller.dispose);
    expect(controller.textBeforeCaret, '');
    controller.typeText('ب');
    expect(controller.cellEditor.editing, isTrue);
    expect(controller.textBeforeCaret, 'ب');
    controller.typeText('بِ', delete: 1);
    expect(controller.cellEditor.formulaBar, 'بِ');
  });

  test('typing goes into a selected shape', () {
    final controller = SlideEditorController();
    addTearDown(controller.dispose);
    controller.selected = null;
    expect(controller.textBeforeCaret, isNull);
    controller.slide.shapes.add(PmlShape(id: 2, name: 'Title', text: 'Deck'));
    controller.selected = controller.slide.shapes.first;
    expect(controller.textBeforeCaret, '');
    controller.typeText('ܐ');
    expect(controller.textEditor.formulaBar, 'ܐ');
    expect(controller.textEditor.bridge.value.selection, isA<TextSelection>());
  });
}
