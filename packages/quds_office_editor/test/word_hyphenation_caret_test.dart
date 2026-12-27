import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

WmlDocument _document(
  String text, {
  required double width,
  bool automatic = false,
  bool rtl = false,
}) {
  final document = WmlDocument.empty(text: text)
    ..proofingLanguage = 'de-DE'
    ..autoHyphenation = automatic;
  document.paragraphs.single.properties.rightToLeft = rtl;
  document.sections.single
    ..pageSize = WmlPageSize(width: width + 20, height: 200)
    ..margins = const WmlPageMargins(left: 10, right: 10, top: 10, bottom: 10);
  return document;
}

List<LaidOutLine> _lines(WmlDocument document) => WordLayoutEngine(
  font: null,
  measure: (cp, size, props) => cp == 0x2d ? 3 : 6,
).layout(document).pages.expand((page) => page.lines).toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(OfficeHostFonts.ensureRegistered);

  test('End keeps the upstream line when a wrap shares its logical offset', () {
    final controller = WordEditorController(
      document: _document('ab\u00adcd', width: 15),
      layoutEngine: WordLayoutEngine(
        font: null,
        measure: (cp, size, props) => cp == 0x2d ? 3 : 6,
      ),
    );
    addTearDown(controller.dispose);
    final lines = controller.laidOut.pages
        .expand((page) => page.lines)
        .toList();
    final first = lines.first;
    final second = lines[1];
    final boundary = CaretEngine.logicalSpan(first).max;
    expect(CaretEngine.logicalSpan(second).min, boundary);
    controller.caret.logicalIndex = 1;
    controller.caret.collapseSelection();

    controller.moveCaretToBoundary(end: true, line: true);
    expect(controller.caret.logicalIndex, boundary);
    expect(controller.caret.isOnLine(first, lastOfParagraph: false), isTrue);
    expect(controller.caret.isOnLine(second, lastOfParagraph: false), isFalse);
    controller.moveCaretToBoundary(end: true, line: true);
    expect(controller.caret.logicalIndex, boundary);

    controller.moveCaretVisual(toRight: true);
    expect(controller.caret.logicalIndex, boundary);
    expect(controller.caret.isOnLine(first, lastOfParagraph: false), isFalse);
    expect(controller.caret.isOnLine(second, lastOfParagraph: false), isTrue);
  });

  test('caret owns the trimmed spaces before a hard line break', () {
    const text = 'Heading 2027 \nDetails';
    final lines = _lines(_document(text, width: 140));
    expect(lines, hasLength(2));
    final breakOffset = text.indexOf('\n');
    final caret = CaretEngine();
    for (final offset in [breakOffset - 1, breakOffset]) {
      caret.logicalIndex = offset;
      expect(caret.isOnLine(lines.first, lastOfParagraph: false), isTrue);
      expect(caret.isOnLine(lines.last, lastOfParagraph: true), isFalse);
      final paintedEnd =
          lines.first.glyphs.last.x + lines.first.glyphs.last.advance;
      final advance = lines.first.trailingGlyphs.fold<double>(
        0,
        (sum, glyph) => sum + glyph.advance,
      );
      expect(
        CaretEngine.caretX(lines.first, offset),
        closeTo(
          offset == breakOffset ? paintedEnd + advance : paintedEnd,
          0.01,
        ),
      );
    }
    caret.logicalIndex = breakOffset + 1;
    expect(caret.isOnLine(lines.first, lastOfParagraph: false), isFalse);
    expect(caret.isOnLine(lines.last, lastOfParagraph: true), isTrue);
  });

  test('caret advances visibly through trailing spaces at paragraph end', () {
    const text = 'Heading  ';
    final line = _lines(_document(text, width: 140)).single;
    expect(line.trailingGlyphs, hasLength(2));
    final start = line.glyphs.last.x + line.glyphs.last.advance;
    final first = line.trailingGlyphs.first.advance;
    final second = line.trailingGlyphs.last.advance;
    expect(CaretEngine.caretX(line, text.length - 2), closeTo(start, 0.01));
    expect(
      CaretEngine.caretX(line, text.length - 1),
      closeTo(start + first, 0.01),
    );
    expect(
      CaretEngine.caretX(line, text.length),
      closeTo(start + first + second, 0.01),
    );
    expect(
      PaintRunText.caretXOnLine(line, text.length, paragraph: text),
      closeTo(start + first + second, 0.01),
    );
  });

  for (final rtl in [false, true]) {
    test('manual hyphen respects ${rtl ? 'RTL' : 'LTR'} source boundaries', () {
      final source = rtl ? 'אב\u00adגד' : 'ab\u00adcd';
      final document = _document(source, width: 15, rtl: rtl);
      final lines = _lines(document);
      expect(lines, hasLength(2));
      expect(lines.map((line) => line.text).join(), source);
      final line = lines.first;
      PaintRunText.fitLine(line, source);
      final hyphen = line.glyphs.singleWhere(
        (glyph) => glyph.glyph.isDiscretionaryHyphen,
      );
      expect(hyphen.displayText, '-');
      expect(hyphen.glyph.level.isOdd, rtl);
      expect(hyphen.glyph.logicalIndex, 2);
      expect(hyphen.logicalEnd, 3);
      final left = hyphen.x;
      final right = left + hyphen.advance;

      for (final (fraction, expected) in [
        (0.1, rtl ? 3 : 2),
        (0.9, rtl ? 2 : 3),
      ]) {
        final x = left + hyphen.advance * fraction;
        expect(
          PaintRunText.hitLogicalIndexOnLine(line, x, paragraph: source),
          expected,
        );
        expect(CaretEngine.hitLogicalIndex(line, x), expected);
      }
      // The nearest-run fallback must preserve the same source direction
      // when the pointer is just outside the painted end of the line.
      final outside = rtl ? left - 2 : right + 2;
      expect(
        PaintRunText.hitLogicalIndexOnLine(line, outside, paragraph: source),
        3,
      );
      expect(CaretEngine.hitLogicalIndex(line, outside), 3);
      for (final (index, x) in [
        (2, rtl ? right : left),
        (3, rtl ? left : right),
      ]) {
        expect(
          PaintRunText.caretXOnLine(line, index, paragraph: source),
          closeTo(x, .01),
        );
        expect(CaretEngine.caretX(line, index), closeTo(x, .01));
      }
      expect(document.paragraphs.single.text, source);
    });
  }

  for (final paragraphRtl in [false, true]) {
    test(
      'automatic hyphen owns its ending caret in an ${paragraphRtl ? 'RTL' : 'LTR'} paragraph',
      () {
        const source = 'Silben';
        final document = _document(
          source,
          width: 22,
          automatic: true,
          rtl: paragraphRtl,
        );
        final lines = _lines(document);
        expect(lines, hasLength(2));
        expect(lines.map((line) => line.text).join(), source);
        final line = lines.first;
        PaintRunText.fitLine(line, source);
        final hyphen = line.glyphs.singleWhere(
          (glyph) => glyph.glyph.isDiscretionaryHyphen,
        );
        expect(hyphen.glyph.level.isEven, isTrue);
        expect(hyphen.glyph.logicalIndex, 3);
        expect(hyphen.logicalEnd, 3);
        final endX = hyphen.x + hyphen.advance;
        expect(
          PaintRunText.caretXOnLine(line, 3, paragraph: source),
          closeTo(endX, .01),
        );
        expect(CaretEngine.caretX(line, 3), closeTo(endX, .01));
        final stop = CaretEngine.visualStops(
          line,
        ).singleWhere((stop) => stop.index == 3);
        expect(stop.x, closeTo(endX, .01));
        expect(CaretEngine.logicalSpan(line), (min: 0, max: 3));
        for (final fraction in [0.1, 0.9]) {
          final x = hyphen.x + hyphen.advance * fraction;
          expect(
            PaintRunText.hitLogicalIndexOnLine(line, x, paragraph: source),
            3,
          );
          expect(CaretEngine.hitLogicalIndex(line, x), 3);
        }
        expect(document.paragraphs.single.text, source);
      },
    );
  }

  for (final paragraphRtl in [false, true]) {
    test(
      'automatic hyphen owns the boundary after a presentation label in an ${paragraphRtl ? 'RTL' : 'LTR'} paragraph',
      () {
        const source = 'Silben';
        final document = _document(
          source,
          width: 22,
          automatic: true,
          rtl: paragraphRtl,
        );
        document.paragraphs.single.inlines
          ..clear()
          ..addAll([
            WmlRun(text: 'Sil', properties: WmlRunProps(smallCaps: true)),
            WmlRun(text: 'ben'),
          ]);
        final line = _lines(document).first;
        PaintRunText.fitLine(line, source);
        final hyphen = line.glyphs.singleWhere(
          (glyph) => glyph.glyph.isDiscretionaryHyphen,
        );
        expect(
          line.glyphs.any(
            (glyph) =>
                glyph.displayText != null && !glyph.glyph.isDiscretionaryHyphen,
          ),
          isTrue,
        );
        final endX = hyphen.glyph.level.isEven
            ? hyphen.x + hyphen.advance
            : hyphen.x;
        expect(
          PaintRunText.caretXOnLine(line, 3, paragraph: source),
          closeTo(endX, .01),
        );
        expect(CaretEngine.caretX(line, 3), closeTo(endX, .01));
        expect(
          CaretEngine.visualStops(
            line,
          ).singleWhere((stop) => stop.index == 3).x,
          closeTo(endX, .01),
        );
        expect(document.paragraphs.single.text, source);
      },
    );
  }
}
