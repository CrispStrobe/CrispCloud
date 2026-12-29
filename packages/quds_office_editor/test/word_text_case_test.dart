import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

WordEditorController _word(List<List<WmlInline>> paragraphs) =>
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

List<String> _texts(WordEditorController controller) => [
  for (final paragraph in controller.document.paragraphs) paragraph.text,
];

void _select(WordEditorController controller, int from, int to) =>
    controller.caret
      ..selectionAnchorParagraph = 0
      ..selectionAnchor = from
      ..paragraphIndex = 0
      ..logicalIndex = to;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the cycle brings Greek accents back', () {
    final controller = _word([
      [WmlRun(text: 'ὁ λόγος ἦν')],
    ]);
    addTearDown(controller.dispose);
    _select(controller, 0, 10);
    final seen = <String>[];
    for (var i = 0; i < 4; i++) {
      controller.cycleTextCase();
      seen.addAll(_texts(controller));
    }
    expect(seen, ['Ὁ Λόγος Ἦν', 'Ο ΛΟΓΟΣ ΗΝ', 'ὁ λόγος ἦν', 'Ὁ Λόγος Ἦν']);
    for (var i = 0; i < 4; i++) {
      controller.commands.undo();
    }
    expect(_texts(controller), ['ὁ λόγος ἦν']);
  });

  test('a text that was changed in between is not brought back', () {
    final controller = _word([
      [WmlRun(text: 'λόγος')],
    ]);
    addTearDown(controller.dispose);
    _select(controller, 0, 5);
    controller.setTextCase(OfficeTextCase.upper);
    controller.caret
      ..logicalIndex = 5
      ..collapseSelection();
    controller.typeText('Ν', delete: 1);
    _select(controller, 0, 5);
    controller.setTextCase(OfficeTextCase.lower);
    expect(_texts(controller), ['λογον']);
  });

  test('the word at the caret, formats and other paragraphs stay', () {
    final controller = _word([
      [
        WmlRun(text: 'die stra'),
        WmlRun(text: 'ße', properties: WmlRunProps(bold: true)),
        WmlRun(text: ' lang'),
      ],
      [WmlRun(text: 'ende')],
    ]);
    addTearDown(controller.dispose);
    controller.caret
      ..logicalIndex = 6
      ..collapseSelection();
    controller.setTextCase(OfficeTextCase.upper);
    expect(_texts(controller), ['die STRAẞE lang', 'ende']);
    final runs = controller.document.paragraphs.first.inlines.cast<WmlRun>();
    expect(
      [
        for (final run in runs)
          if (run.properties.bold) run.text,
      ],
      ['ẞE'],
    );
    controller.commands.undo();
    expect(_texts(controller).first, 'die straße lang');
    controller.commands.redo();
    expect(_texts(controller).first, 'die STRAẞE lang');
  });

  test('several paragraphs, and sentences', () {
    final controller = _word([
      [WmlRun(text: 'EIN HAUS. EIN BAUM')],
      [WmlRun(text: 'NOCH EINS')],
    ]);
    addTearDown(controller.dispose);
    controller.caret
      ..selectionAnchorParagraph = 0
      ..selectionAnchor = 0
      ..paragraphIndex = 1
      ..logicalIndex = 9;
    controller.setTextCase(OfficeTextCase.sentence);
    expect(_texts(controller), ['Ein haus. Ein baum', 'Noch eins']);
  });

  test('scripts without capitals and tracked changes are left alone', () {
    final controller = _word([
      [WmlRun(text: 'שלום مرحبا')],
    ]);
    addTearDown(controller.dispose);
    _select(controller, 0, 10);
    controller.cycleTextCase();
    expect(controller.commands.canUndo, isFalse);
    controller.document.trackRevisions = true;
    expect(controller.canChangeTextCase, isFalse);
  });
}
