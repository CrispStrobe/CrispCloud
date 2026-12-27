import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

final _engine = WordLayoutEngine(font: null, measure: (_, _, _) => 6);

WordEditorController _controller(
  String text, {
  double width = 200,
  bool rtl = false,
}) {
  final document = WmlDocument.empty(text: text);
  document.paragraphs.single.properties.rightToLeft = rtl;
  document.sections.single
    ..pageSize = WmlPageSize(width: width + 20, height: 200)
    ..margins = const WmlPageMargins(left: 10, right: 10, top: 10, bottom: 10);
  final controller = WordEditorController(
    document: document,
    layoutEngine: _engine,
  );
  addTearDown(controller.dispose);
  return controller;
}

List<LaidOutLine> _lines(WordEditorController controller) =>
    controller.laidOut.pages.expand((page) => page.lines).toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(OfficeHostFonts.ensureRegistered);

  void press(WordEditorController controller, {required bool end}) =>
      controller.moveCaretToBoundary(end: end, line: true);

  for (final (name, text, rtl) in [
    ('Latin', 'one two three', false),
    ('Hebrew', 'אחד שתים שלוש', true),
    ('Arabic', 'واحد اثنان ثلاثة', true),
    ('Hebrew with English at its end', 'אחד שתים three', true),
    ('English with Hebrew at its end', 'one two שלוש', false),
  ]) {
    test('Home and End follow the reading direction: $name', () {
      final controller = _controller(text, rtl: rtl);
      controller.caret.logicalIndex = 5;
      controller.caret.collapseSelection();
      press(controller, end: true);
      expect(controller.caret.logicalIndex, text.length);
      press(controller, end: false);
      expect(controller.caret.logicalIndex, 0);
    });

    test('Spaces typed at the end stand after the text: $name', () {
      final controller = _controller('$text  ', rtl: rtl);
      final line = _lines(controller).single;
      final glyphs = line.glyphs;
      final left = glyphs.map((g) => g.x).reduce((a, b) => a < b ? a : b);
      final right = glyphs
          .map((g) => g.x + g.advance)
          .reduce((a, b) => a > b ? a : b);
      for (final spaces in [1, 2]) {
        final index = text.length + spaces;
        final x = rtl ? left - 6 * spaces : right + 6 * spaces;
        expect(CaretEngine.caretX(line, index), closeTo(x, .01));
        expect(
          PaintRunText.caretXOnLine(line, index, paragraph: '$text  '),
          closeTo(x, .01),
        );
        expect(
          PaintRunText.hitLogicalIndexOnLine(line, x, paragraph: '$text  '),
          index,
        );
      }
      // Beyond the last space.
      expect(
        PaintRunText.hitLogicalIndexOnLine(
          line,
          rtl ? left - 60 : right + 60,
          paragraph: '$text  ',
        ),
        text.length + 2,
      );
      controller.caret.logicalIndex = 1;
      press(controller, end: true);
      expect(controller.caret.logicalIndex, text.length + 2);
    });
  }

  for (final (name, text, rtl) in [
    ('Latin', 'seven eight nine', false),
    ('Hebrew', 'שבעים שמונה תשע', true),
  ]) {
    test('End stays on a wrapped line, before its space: $name', () {
      final controller = _controller(text, width: 40, rtl: rtl);
      final lines = _lines(controller);
      expect(lines.length, greaterThan(1));
      controller.caret.logicalIndex = 1;
      controller.caret.collapseSelection();
      press(controller, end: true);
      expect(controller.caret.logicalIndex, text.indexOf(' '));
      expect(
        PaintRunText.hitLogicalIndexOnLine(
          lines.first,
          rtl ? -50 : 500,
          paragraph: text,
        ),
        text.indexOf(' '),
      );
    });
  }

  test('the caret goes through a paragraph of spaces only', () {
    for (final rtl in [false, true]) {
      final controller = _controller('   ', rtl: rtl);
      final line = _lines(controller).single;
      final xs = [for (var i = 0; i < 4; i++) CaretEngine.caretX(line, i)];
      for (var i = 1; i < 4; i++) {
        expect(xs[i] - xs[i - 1], closeTo(rtl ? -6 : 6, .01));
        expect(CaretEngine.hitLogicalIndex(line, xs[i]), i);
      }
      press(controller, end: true);
      expect(controller.caret.logicalIndex, 3);
    }
  });
}
