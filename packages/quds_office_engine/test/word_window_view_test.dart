import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _sentence =
    'The committee reviewed the proposal and agreed that the timeline is '
    'realistic, provided that the funding arrives in time.';

WmlParagraph _p(String text, {WmlParagraphProps? properties}) => WmlParagraph(
  properties: properties,
  inlines: [WmlRun(text: text)],
);

OfficeVisual _picture(double width, double height, {double offsetX = 0}) =>
    OfficeVisual(
      kind: OfficeVisualKind.picture,
      imageBytes: Uint8List(0),
      width: width,
      height: height,
      offsetX: offsetX,
    );

WordLayoutEngine _engine() =>
    WordLayoutEngine(font: null, fitsNarrowPages: true);

void main() {
  test('wraps every line and object to the width of the window', () {
    final far = _picture(200, 100, offsetX: 380)
      ..picture.wrap = PictureWrap.inFront;
    final document = WmlDocument(
      sections: [
        WmlSection(
          columnCount: 2,
          header: [_p('Header')],
          blocks: [
            _p(_sentence * 3),
            _p(
              _sentence,
              properties: WmlParagraphProps(
                indent: const WmlIndent(left: 200, right: 60, hanging: 18),
              ),
            ),
            WmlTable(
              grid: [200, 260],
              rows: [
                WmlTableRow(
                  cells: [
                    WmlTableCell(blocks: [_p(_sentence)]),
                    WmlTableCell(blocks: [_p(_sentence)]),
                  ],
                ),
              ],
            ),
            WmlVisual(visual: _picture(400, 200)),
            WmlVisual(visual: far),
            WmlFrame(x: 300, y: 40, width: 200, height: 60)
              ..blocks = [_p('Text box')],
          ],
        ),
        WmlSection(
          breakKind: WmlSectionBreakKind.oddPage,
          blocks: [_p(_sentence)],
        ),
      ],
    );
    final widths = document.sections.map((s) => s.pageSize.width).toList();

    final view = WordWindowView().of(document, 250);
    final laid = _engine().layout(view, updateFields: false);

    expect(laid.pages.every((page) => page.width == 250), isTrue);
    expect(laid.pages.every((page) => page.header.isEmpty), isTrue);
    for (final page in laid.pages) {
      for (final line in page.lines) {
        expect(line.x, greaterThanOrEqualTo(0));
        expect(line.x + line.width, lessThanOrEqualTo(250.01));
        expect(line.boxWidth, greaterThan(60));
      }
      for (final box in page.frames) {
        expect(box.x, greaterThanOrEqualTo(-0.01));
        expect(box.x + box.width, lessThanOrEqualTo(250.01));
      }
    }
    final picture = laid.pages
        .expand((page) => page.frames)
        .firstWhere((box) => box.visual?.width == 400);
    expect(picture.width / picture.height, closeTo(2, 0.001));
    expect(document.sections.map((s) => s.pageSize.width), widths);
    expect(document.sections.first.columnCount, 2);
    expect(far.offsetX, 380);
  });

  test('text boxes stand between the paragraphs', () {
    WmlFrame box(int i) =>
        WmlFrame(x: 100, y: 90, width: 220, height: 40)
          ..blocks = [_p('Box $i $_sentence')];
    final document = WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            for (var i = 0; i < 12; i++) ...[
              box(i),
              _p('$i $_sentence $_sentence'),
            ],
          ],
        ),
      ],
    );
    final view = WordWindowView();
    final engine = _engine();
    final laid = engine.layout(view.of(document, 250), updateFields: false);
    expect(laid.pages.length, greaterThan(1));
    for (final page in laid.pages) {
      for (final (index, line) in page.lines.indexed.skip(1)) {
        final above = page.lines[index - 1];
        expect(line.y, greaterThanOrEqualTo(above.y + above.height - 0.01));
      }
      for (final frame in page.frames) {
        final texts = page.lines.where(
          (line) =>
              line.y + line.height > frame.y + 0.01 &&
              line.y < frame.y + frame.height - 0.01,
        );
        expect(texts, isNotEmpty);
        expect(
          texts.every((line) => line.sourceText!.startsWith('Box')),
          isTrue,
        );
      }
    }
    expect(laid.pages.expand((page) => page.frames).length, 12);

    final edited = document.sections.single.blocks[11] as WmlParagraph;
    (edited.inlines.single as WmlRun).text += ' $_sentence';
    expect(
      wordLayoutFingerprint(
        engine.layout(
          view.of(document, 250),
          updateFields: false,
          reuse: laid,
          dirtyParagraphs: {edited},
        ),
      ),
      wordLayoutFingerprint(
        _engine().layout(
          WordWindowView().of(document, 250),
          updateFields: false,
        ),
      ),
    );
  });

  test('breaks words and tabs that are wider than the window', () {
    final document = WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            _p('Donaudampfschifffahrtsgesellschaftskapitänsmütze' * 2),
            _p(
              'Chapter one\t12',
              properties: WmlParagraphProps(
                tabs: const [
                  WmlTabStop(position: 451, alignment: WmlTabAlignment.right),
                ],
              ),
            ),
            _p(
              'Name:\tyours\tmine',
              properties: WmlParagraphProps(
                tabs: const [WmlTabStop(position: 300)],
              ),
            ),
          ],
        ),
      ],
    );
    final laid = _engine().layout(
      WordWindowView().of(document, 250),
      updateFields: false,
    );
    final lines = laid.pages.expand((page) => page.lines).toList();
    for (final line in lines) {
      expect(line.x + line.width, lessThanOrEqualTo(238.01));
    }
    final chapter = lines.singleWhere(
      (line) => line.sourceText!.startsWith('Chapter'),
    );
    expect(chapter.x + chapter.width, closeTo(238, 0.01));
  });

  test('is no wider than the pages of the document', () {
    final document = WmlDocument(
      sections: [
        WmlSection(blocks: [_p(_sentence)]),
      ],
    );
    final view = WordWindowView().of(document, 5000);
    expect(
      view.sections.single.pageSize.width,
      document.sections.single.pageSize.width,
    );
  });

  test('a later edit is laid out in the same view as from scratch', () {
    final document = WmlDocument(
      sections: [
        WmlSection(blocks: [for (var i = 0; i < 60; i++) _p('$i $_sentence')]),
      ],
    );
    final view = WordWindowView();
    final engine = _engine();
    final before = engine.layout(view.of(document, 250), updateFields: false);
    final edited = document.sections.single.blocks[30] as WmlParagraph;
    (edited.inlines.single as WmlRun).text += ' $_sentence';
    document.sections.single.blocks.insert(31, _p('A new paragraph'));

    WordIncrementalLayoutStats.incremental = 0;
    final after = engine.layout(
      view.of(document, 250),
      updateFields: false,
      reuse: before,
      dirtyParagraphs: {edited},
    );
    expect(WordIncrementalLayoutStats.incremental, 1);
    expect(
      wordLayoutFingerprint(after),
      wordLayoutFingerprint(
        _engine().layout(
          WordWindowView().of(document, 250),
          updateFields: false,
        ),
      ),
    );

    // Another width lays everything out again.
    final wider = engine.layout(
      view.of(document, 300),
      updateFields: false,
      reuse: after,
      dirtyParagraphs: {edited},
    );
    expect(wider.pages.every((page) => page.width == 300), isTrue);
    expect(wider.pages.length, lessThan(after.pages.length));
  });
}
