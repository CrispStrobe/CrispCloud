// Engine-level equivalence of incremental relayout: after direct model edits
// declared through `dirtyParagraphs`, the result equals a fresh engine's full
// layout (wordLayoutFingerprint). The editor package's
// word_incremental_layout_equivalence_test.dart covers real edit paths.
import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

WmlParagraph _p(String text, {WmlRunProps? props}) => WmlParagraph(
  inlines: <WmlInline>[WmlRun(text: text, properties: props ?? WmlRunProps())],
);

String _text(int i) => switch (i % 3) {
  0 =>
    'Die Gemeinde hat einen neuen Haushaltsplan beschlossen, der die '
        'Sanierung der Schulen vorsieht ($i).',
  1 => 'Short line $i.',
  _ =>
    'The committee reviewed the proposal and agreed that the timeline is '
            'realistic, provided that the funding arrives in time ($i). ' *
        2,
};

WmlTable _table(int rows) => WmlTable(
  rows: <WmlTableRow>[
    for (int r = 0; r < rows; r++)
      WmlTableRow(
        cells: <WmlTableCell>[
          for (int c = 0; c < 2; c++)
            WmlTableCell(blocks: <WmlBlock>[_p('Cell $r/$c ${_text(r)}')]),
        ],
      ),
  ],
);

WmlDocument _document() => WmlDocument(
  sections: <WmlSection>[
    WmlSection(
      blocks: <WmlBlock>[
        for (int i = 0; i < 60; i++) _p(_text(i)),
        _table(20),
        for (int i = 0; i < 20; i++) _p(_text(i + 1)),
      ],
      footer: <WmlParagraph>[_p('Page ')..properties.pageNumberField = true],
    ),
    WmlSection(
      blocks: <WmlBlock>[for (int i = 0; i < 40; i++) _p(_text(i))],
      columnCount: 2,
      breakKind: WmlSectionBreakKind.continuous,
    ),
    WmlSection(
      blocks: <WmlBlock>[for (int i = 0; i < 20; i++) _p(_text(i + 2))],
      breakKind: WmlSectionBreakKind.oddPage,
    ),
  ],
);

void main() {
  late WmlDocument document;
  late WordLayoutEngine engine;
  late LaidOutDocument laid;

  setUp(() {
    WordIncrementalLayoutStats.reset();
    document = _document();
    engine = WordLayoutEngine(font: null);
    laid = engine.layout(document, updateFields: false);
  });

  void relayout(Iterable<WmlParagraph> dirty) {
    laid = engine.layout(
      document,
      updateFields: false,
      reuse: laid,
      dirtyParagraphs: Set<WmlParagraph>.identity()..addAll(dirty),
    );
    final String full = wordLayoutFingerprint(
      WordLayoutEngine(font: null).layout(document, updateFields: false),
    );
    expect(wordLayoutFingerprint(laid), full);
  }

  WmlRun runOf(WmlParagraph p) => p.inlines.whereType<WmlRun>().first;

  test('body line lookup follows incremental paragraph numbering', () {
    void check(LaidOutDocument layout, int index) {
      final expected = [
        for (final page in layout.pages)
          for (final line in page.lines)
            if (line.paragraphIndex == index) (page: page, line: line),
      ];
      final locations = layout.bodyLineLocationsOf(index).toList();
      expect(
        locations.map(
          (entry) => (
            page: layout.pages[entry.position.page],
            line: layout.bodyLineAtOffset(entry.position, 0),
          ),
        ),
        expected,
      );
      expect(locations.map((entry) => entry.lastOfParagraph), [
        for (var i = 0; i < expected.length; i++) i == expected.length - 1,
      ]);
      expect(layout.bodyLinesOf(index), expected);
      expect(layout.firstBodyLine(index), expected.firstOrNull);
      if (expected.isEmpty) {
        expect(layout.lastBodyLine(index), isNull);
        return;
      }
      final selectionEnd = expected
          .map((location) => location.line)
          .reduce(
            (before, after) =>
                after.pageIndex > before.pageIndex ||
                    (after.pageIndex == before.pageIndex &&
                        after.y > before.y + 0.01)
                ? after
                : before,
          );
      expect(layout.lastBodyLine(index), same(selectionEnd));
      for (final location in expected) {
        expect(
          layout.hasBodyLineAfter(location.page, location.line),
          expected.any(
            (other) =>
                other.page.index > location.page.index ||
                (identical(other.page, location.page) &&
                    other.line.y > location.line.y + 0.01),
          ),
        );
      }
    }

    final previous = laid;
    for (final index in [0, 20, 21, 90, 400]) {
      check(previous, index);
    }
    final inserted = _p('A paragraph that continues across pages. ' * 200);
    document.sections.first.blocks.insert(20, inserted);
    relayout([inserted]);
    final locations = laid.bodyLinesOf(20).toList();
    expect(locations.last.page.index, greaterThan(locations.first.page.index));
    for (final index in [0, 20, 21, 90, 400]) {
      check(previous, index);
      check(laid, index);
    }
  });

  test('body line offsets cross empty pages in either direction', () {
    final first = laid.pages.first.lines.first;
    final second = laid.pages.first.lines[1];
    final third = laid.pages.first.lines[2];
    final layout = LaidOutDocument(
      pages: [
        for (final (index, lines) in [
          [first],
          <LaidOutLine>[],
          [second, third],
        ].indexed)
          LaidOutPage(index: index, width: 300, height: 400, lines: lines),
      ],
      pageSize: const WmlPageSize(width: 300, height: 400),
    );
    expect(layout.bodyLineAtOffset((page: 0, line: 0), 1), same(second));
    expect(layout.bodyLineAtOffset((page: 0, line: 0), 2), same(third));
    expect(layout.bodyLineAtOffset((page: 2, line: 1), -2), same(first));
    expect(layout.bodyLineAtOffset((page: 2, line: 0), -1), same(first));
    expect(layout.bodyLineAtOffset((page: 2, line: 1), 1), isNull);
    expect(layout.bodyLineAtOffset((page: 0, line: 0), -1), isNull);
  });

  test('typing converges after the edited paragraph', () {
    final WmlParagraph p = document.sections[0].blocks[10] as WmlParagraph;
    for (final String ch in 'abc'.split('')) {
      runOf(p).text += ch;
      relayout(<WmlParagraph>[p]);
    }
    expect(WordIncrementalLayoutStats.incremental, 3);
    expect(WordIncrementalLayoutStats.converged, 3);
    expect(WordIncrementalLayoutStats.blocksLaidOut, lessThan(15));
  });

  test('later table text and empty paragraphs are checked before reuse', () {
    final blocks = document.sections.first.blocks;
    final edited = blocks[10] as WmlParagraph;
    final table = blocks.whereType<WmlTable>().single;
    table.rows.first.cells.first.blocks.insert(0, _p(''));
    final lastCell = table.rows.last.cells.last.blocks;
    lastCell.add(_p(''));
    laid = engine.layout(document, updateFields: false);

    runOf(edited).text = 'Short line 11.';
    final cellRun = runOf(lastCell.first as WmlParagraph);
    cellRun.text = cellRun.text.replaceFirst('Cell', 'Data');
    relayout([edited]);

    runOf(edited).text = 'Short line 12.';
    lastCell.removeLast();
    relayout([edited]);
    expect(WordIncrementalLayoutStats.incremental, 2);
  });

  test('an undeclared text edit in a later control still reflows', () {
    final first = _p('First edit');
    final wrapped = _p('Original text in the control');
    document = WmlDocument(
      sections: [
        WmlSection(blocks: [_p('Before'), first, _p('After')]),
        WmlSection(
          blocks: [
            _p('Second section'),
            WmlContentControlBlock(
              control: WmlContentControlData(
                xml: '<w:sdtPr/>',
                sourcePartUri: '/word/document.xml',
                relationships: const [],
              ),
              blocks: [wrapped],
            ),
            _p('End'),
          ],
        ),
      ],
    );
    laid = engine.layout(document, updateFields: false);

    runOf(first).text += '!';
    runOf(wrapped).text = 'Updated text in the control';
    relayout([first]);

    expect(WordIncrementalLayoutStats.incremental, 1);
    expect(
      laid.pages.expand((page) => page.lines).map((line) => line.text),
      contains('Updated text in the control'),
    );
  });

  test('incremental layout detects an equal-text paragraph replacement', () {
    final blocks = document.sections.first.blocks;
    final original = blocks[10] as WmlParagraph;
    final replacement = _p(
      original.text,
      props: WmlRunProps(fontSizeHalfPoints: 48),
    );
    blocks[10] = replacement;
    relayout([]);

    expect(WordIncrementalLayoutStats.incremental, 1);
    final sources = laid.pages
        .expand((page) => page.lines)
        .map((line) => line.sourceParagraph);
    expect(sources, contains(same(replacement)));
    expect(sources, isNot(contains(same(original))));
  });

  test(
    'changing contextual spacing and style invalidates the adjacent gap',
    () {
      final first = document.sections.first.blocks[10] as WmlParagraph;
      final second = document.sections.first.blocks[11] as WmlParagraph;
      first.properties
        ..contextualSpacing = true
        ..spacingAfter = 12;
      second.properties.spacingBefore = 10;
      relayout([first, second]);
      first.properties.styleId = 'BodyText';
      relayout([first]);
      second.properties.styleId = 'BodyText';
      relayout([second]);
    },
  );

  test('growing and shrinking a paragraph shifts pages both ways', () {
    final WmlParagraph p = document.sections[0].blocks[5] as WmlParagraph;
    final String before = runOf(p).text;
    runOf(p).text = '$before ${'lange Zeile ' * 120}';
    relayout(<WmlParagraph>[p]);
    runOf(p).text = before;
    relayout(<WmlParagraph>[p]);
    expect(WordIncrementalLayoutStats.incremental, 2);
    // Paragraphs that only moved on their page are translated; those that
    // cross a page boundary reuse their line breaks.
    expect(
      WordIncrementalLayoutStats.breaksReused +
          WordIncrementalLayoutStats.blocksTranslated,
      greaterThan(100),
    );
  });

  test('inserting and removing paragraphs renumbers reused lines', () {
    final List<WmlBlock> blocks = document.sections[0].blocks;
    final WmlParagraph inserted = _p('Inserted paragraph');
    blocks.insert(20, inserted);
    relayout(<WmlParagraph>[inserted]);
    blocks.remove(inserted);
    relayout(const <WmlParagraph>[]);
    final WmlParagraph empty = _p('');
    blocks.insert(3, empty);
    relayout(<WmlParagraph>[empty]);
    runOf(empty).text = 'x';
    relayout(<WmlParagraph>[empty]);
  });

  test('edits in a table cell, in columns and in a later section', () {
    final WmlTable table = document.sections[0].blocks[60] as WmlTable;
    final WmlParagraph cell =
        table.rows[3].cells[1].blocks.first as WmlParagraph;
    runOf(cell).text += ' mehr Text in der Zelle' * 6;
    relayout(<WmlParagraph>[cell]);
    final WmlParagraph column = document.sections[1].blocks[7] as WmlParagraph;
    runOf(column).text += ' Spalte' * 30;
    relayout(<WmlParagraph>[column]);
    final WmlParagraph last = document.sections[2].blocks[3] as WmlParagraph;
    runOf(last).text = 'kurz';
    relayout(<WmlParagraph>[last]);
  });

  test('property changes inside the declared paragraphs', () {
    final WmlParagraph p = document.sections[0].blocks[30] as WmlParagraph;
    p.properties.spacingAfter = 30;
    relayout(<WmlParagraph>[p]);
    runOf(p).properties.fontSizeHalfPoints = 40;
    relayout(<WmlParagraph>[p]);
    p.properties.pageBreakBefore = true;
    relayout(<WmlParagraph>[p]);
  });

  test('missing state, footnotes and the switch fall back', () {
    final WmlParagraph p = document.sections[0].blocks[1] as WmlParagraph;
    laid.discardIncrementalState();
    runOf(p).text += 'x';
    relayout(<WmlParagraph>[p]);
    expect(WordIncrementalLayoutStats.fallbacks, 1);
    WordLayoutEngine.incrementalLayout = false;
    addTearDown(() => WordLayoutEngine.incrementalLayout = true);
    runOf(p).text += 'y';
    relayout(<WmlParagraph>[p]);
    expect(WordIncrementalLayoutStats.incremental, 0);
  });
  for (final emptyBetween in [false, true]) {
    test('removing a wrapping frame discards older breaks '
        '(empty intermediate: $emptyBetween)', () {
      final WmlParagraph target = _p('Old cached glyphs.');
      final List<WmlBlock> blocks = <WmlBlock>[
        _p('First unchanged paragraph.'),
        _p('Second unchanged paragraph.'),
        target,
      ];
      document = WmlDocument(
        sections: <WmlSection>[WmlSection(blocks: blocks)],
      );
      engine = WordLayoutEngine(font: null);
      laid = engine.layout(document, updateFields: false);

      if (emptyBetween) {
        runOf(target).text = '';
        laid = engine.layout(document, updateFields: false);
      }
      final WmlFrame frame = WmlFrame(
        width: 80,
        height: 40,
        wrap: WmlFrameWrap.square,
      );
      blocks.insert(0, frame);
      runOf(target).text = 'New content while the frame wraps.';
      laid = engine.layout(document, updateFields: false);

      // Removing the frame dirties the first remaining block and leaves
      // this target clean. Its old unwrapped cache must not supply glyphs.
      blocks.remove(frame);
      relayout(const <WmlParagraph>[]);
      expect(WordIncrementalLayoutStats.incremental, 1);
      expect(
        laid.pages
            .expand((page) => page.lines)
            .where((line) => identical(line.sourceParagraph, target)),
        isNotEmpty,
      );
    });
  }

  test(
    'foreign engine reuse remeasures every section with current metrics',
    () {
      document = WmlDocument(
        sections: <WmlSection>[
          WmlSection(blocks: <WmlBlock>[_p(_text(0) * 4)]),
          WmlSection(blocks: <WmlBlock>[_p(_text(2) * 3)]),
        ],
      );
      final firstEngine = WordLayoutEngine(
        font: null,
        fallbackWidthFactor: 0.35,
      );
      final previous = firstEngine.layout(document, updateFields: false);
      final secondEngine = WordLayoutEngine(
        font: null,
        fallbackWidthFactor: 0.9,
      );
      final actual = secondEngine.layout(
        document,
        updateFields: false,
        // Even the ordinary fallback must discard the foreign first section.
        fromSectionIndex: 1,
        reuse: previous,
        dirtyParagraphs: <WmlParagraph>{},
      );
      final expected = WordLayoutEngine(
        font: null,
        fallbackWidthFactor: 0.9,
      ).layout(document, updateFields: false);
      expect(wordLayoutFingerprint(actual), wordLayoutFingerprint(expected));
      expect(actual.pages.first, isNot(same(previous.pages.first)));
      expect(WordIncrementalLayoutStats.incremental, 0);
      expect(WordIncrementalLayoutStats.fallbacks, 1);
    },
  );
}
