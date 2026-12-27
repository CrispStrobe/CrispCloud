part of 'word_layout.dart';

typedef _VerticalMergeOrigin = ({
  int row,
  int col,
  int grid,
  WmlTableCell cell,
});

class _TableSpacing {
  const _TableSpacing({
    required this.half,
    required this.top,
    required this.bottom,
  });

  final double half;
  final double top;
  final double bottom;

  double get vertical => top + bottom;

  (double, double) horizontal(int cell, int count) =>
      (cell == 0 ? 2 * half : half, cell == count - 1 ? 2 * half : half);
}

class _TallCellContent {
  _TallCellContent(
    this.lines,
    this.frames,
    this.frameAnchors,
    this.visualAnchors,
    this.bottom,
  );
  final List<LaidOutLine> lines;
  final List<LaidOutBox> frames;
  final List<MapEntry<WmlFrame, ({double y, int paragraphIndex})>> frameAnchors;
  final List<MapEntry<WmlVisual, double>> visualAnchors;
  final double bottom;

  // Walk backward through indivisible content to find the greatest safe
  // boundary. Space between paragraphs is a legal boundary, too.
  late final _unsplittable = <(double, double)>[
    for (final line in lines) (line.y, line.y + line.height),
    for (final frame in frames)
      if (frame.visual != null || frame.equation != null)
        (frame.y, frame.y + frame.height),
  ]..sort((a, b) => b.$1.compareTo(a.$1));

  double cut(double start, double available) {
    var end = math.min(bottom, start + available);
    for (final (top, bottom) in _unsplittable) {
      if (top < end - 0.01 && bottom > end + 0.01) {
        end = top;
        if (end <= start + 0.01) return start;
      }
    }
    return math.max(start, end);
  }
}

typedef _TallCellSlice = ({_TallCellContent content, double start, double end});

typedef _ShapedSplitRow = ({
  WmlTable table,
  List<WmlParagraph> paragraphs,
  List<_TallCellContent> cells,
  _TallCellContent wholeRow,
  _NoteStory story,
  List<LaidOutBox> outerFrames,
  double top,
});

typedef _SplitRowContinuation = ({
  _ShapedSplitRow shaped,
  List<double> offsets,
  List<_TallCellContent>? independentCells,
  double remainingHeight,
});

_ShapedSplitRow _shapeSplitTableRow(
  WordLayoutEngine owner,
  WmlTable table,
  int rowIndex,
  List<double> columns,
  WmlSection section,
  double width, {
  required _TableSpacing spacing,
  required WmlTableCellInsets rowInsets,
  required WordTableBorderCascade borderCascade,
  required Set<int> hiddenCells,
}) {
  final rowTable = WmlTable(
    grid: columns,
    rows: [table.rows[rowIndex]],
    // The outer table has already resolved its physical position and width.
    properties:
        table.properties.preferredWidthPercent == null &&
            table.properties.leadingIndent == null
        ? table.properties
        : (table.properties.copy()
            ..leadingIndent = null
            ..preferredWidthPercent =
                table.properties.preferredWidthPercent == null ? null : 100),
  );
  final storyDocument = WmlDocument(
    proofingLanguage: owner._layoutDoc?.proofingLanguage,
    autoHyphenation: owner._layoutDoc?.autoHyphenation ?? false,
    defaultTabStop: owner._layoutDoc?.defaultTabStop,
    sourceNoSpaceRaiseLower: owner._layoutDoc?.sourceNoSpaceRaiseLower ?? false,
    sections: [
      WmlSection(
        blocks: [rowTable],
        pageSize: WmlPageSize(width: width, height: 10000000),
        margins: const WmlPageMargins(
          top: 0,
          bottom: 0,
          left: 0,
          right: 0,
          header: 0,
          footer: 0,
        ),
      ),
    ],
  );
  final deferredFrames = <WmlFrame, ({double y, int paragraphIndex})>{};
  final deferredVisuals = <WmlVisual, double>{};
  final cells = <_TallCellContent>[];
  final rowEngine =
      WordLayoutEngine(
          font: owner.font,
          fonts: owner.fonts,
          measure: owner.measure,
          measureRun: owner.measureRun,
          measureFont: owner.measureFont,
          fallbackWidthFactor: owner.fallbackWidthFactor,
          fitsNarrowPages: owner.fitsNarrowPages,
        )
        .._deferredContainedFrames = deferredFrames
        .._deferredContainedVisuals = deferredVisuals
        .._captureTallCells = (
          table: rowTable,
          cells: cells,
          spacing: spacing,
          rowInsets: rowInsets,
          borderCascade: borderCascade,
          sourceRow: rowIndex,
          hiddenCells: hiddenCells,
        )
        .._inheritedNoteNumbering = owner._noteNumbering
        .._containedPhysicalSection = owner._containedPhysicalSection ?? section
        .._containedTableDepth = math.max(0, owner._containedTableDepth - 1)
        // The temporary table adds its own margin while shaping. Retain only
        // its ancestors here, just as for the inherited nesting depth.
        .._containedVerticalInsets =
            owner._containedVerticalInsets -
            table.properties.cellInsets.vertical;
  final laid = rowEngine._layoutTransient(storyDocument);
  final paragraphs = storyDocument.paragraphs.toList();
  final lines = laid.pages.single.lines;
  final frames = laid.pages.single.frames;
  final top = frames.map((f) => f.y).reduce(math.min) - spacing.top;
  final bottom =
      frames.map((f) => f.y + f.height).reduce(math.max) + spacing.bottom;
  final story = _NoteStory(lines, frames, bottom, respectKeepLines: true);
  final wholeRow = _TallCellContent(
    lines,
    frames,
    deferredFrames.entries.toList(),
    deferredVisuals.entries.toList(),
    bottom,
  );
  return (
    table: rowTable,
    paragraphs: paragraphs,
    cells: cells,
    wholeRow: wholeRow,
    story: story,
    outerFrames: frames.where((frame) => frame.table == rowTable).toList(),
    top: top,
  );
}

// Shape a row once even when it needs multiple columns or pages. Keep
// complete lines and place notes on the page carrying their reference.
({double y, int pageIndex, _SplitRowContinuation? continuation})
_layoutSplitTableRow(
  WordLayoutEngine owner,
  WmlTable table,
  int rowIndex,
  List<double> columns,
  WmlSection section,
  List<LaidOutPage> pages,
  List<LaidOutLine> current,
  List<LaidOutBox> currentFrames,
  int pageIndex,
  double y,
  int paragraphIndex,
  double x,
  double width,
  ({double y, int pageIndex, double x}) Function() advanceArea, {
  required bool Function() areaHasContent,
  required double Function() areaTop,
  required double availableWidth,
  required _TableSpacing spacing,
  required WmlTableCellInsets rowInsets,
  required WordTableBorderCascade borderCascade,
  required Set<int> hiddenCells,
  required double Function(double top, double bodyHeight) repeatHeader,
  required double Function(int page) areaBottom,
  required bool trackContinuation,
  _SplitRowContinuation? resume,
  bool balancing = false,
}) {
  final shaped =
      resume?.shaped ??
      _shapeSplitTableRow(
        owner,
        table,
        rowIndex,
        columns,
        section,
        width,
        spacing: spacing,
        rowInsets: rowInsets,
        borderCascade: borderCascade,
        hiddenCells: hiddenCells,
      );
  final (
    table: rowTable,
    :paragraphs,
    :cells,
    :wholeRow,
    :story,
    :outerFrames,
    :top,
  ) = shaped;
  final bottom = wholeRow.bottom;

  // Keep aligned line positions when all cells share a legal cut. When
  // staggered baselines make that impossible, each cell keeps its own offset.
  var independent = resume?.independentCells != null;
  var sources = resume?.independentCells ?? [wholeRow];
  var starts = resume?.offsets ?? [top];
  _SplitRowContinuation? continuation;
  var cursor = y;
  var page = pageIndex;
  var tableX = x;
  var headerLineStart = current.length;
  var headerFrameStart = currentFrames.length;
  cursor = repeatHeader(cursor, 12);
  var repeated = cursor > y;
  final emittedFrames = <WmlFrame>{};
  final emittedVisuals = <WmlVisual>{};

  List<_TallCellSlice> slicesFor(
    double available, {
    required bool allowParagraphFallback,
  }) => [
    for (var c = 0; c < sources.length; c++)
      (
        content: sources[c],
        start: starts[c],
        end: independent
            ? sources[c].cut(starts[c], available)
            : story.cut(
                starts[c],
                available,
                allowParagraphFallback: allowParagraphFallback,
              ),
      ),
  ];

  double sliceHeight(List<_TallCellSlice> slices) => slices.fold<double>(
    0,
    (height, slice) => math.max(height, slice.end - slice.start),
  );

  bool containsAnchor(double anchor, _TallCellSlice slice) =>
      anchor >= slice.start - 0.01 &&
      (anchor < slice.end - 0.01 ||
          (slice.end >= slice.content.bottom - 0.01 &&
              anchor <= slice.end + 0.01));

  Iterable<LaidOutLine> linesThrough(_TallCellSlice slice) =>
      slice.content.lines.where(
        (line) =>
            line.y >= slice.start - 0.01 &&
            line.y + line.height <= slice.end + 0.01,
      );

  Iterable<MapEntry<WmlFrame, ({double y, int paragraphIndex})>> framesThrough(
    _TallCellSlice slice,
  ) => slice.content.frameAnchors.where(
    (entry) =>
        !emittedFrames.contains(entry.key) &&
        containsAnchor(entry.value.y, slice),
  );

  Iterable<MapEntry<WmlVisual, double>> visualsThrough(_TallCellSlice slice) =>
      slice.content.visualAnchors.where(
        (entry) =>
            !emittedVisuals.contains(entry.key) &&
            containsAnchor(entry.value, slice),
      );

  final noteRuns = <int, _LayoutRunIndex>{};
  Set<int> notesThrough(List<_TallCellSlice> slices) => {
    for (final slice in slices) ...{
      for (final line in linesThrough(slice))
        ...noteRuns
            .putIfAbsent(
              line.paragraphIndex,
              () => _LayoutRunIndex(paragraphs[line.paragraphIndex]),
            )
            .footnoteIds(line.glyphs.map((g) => g.glyph.logicalIndex)),
      for (final entry in framesThrough(slice))
        for (final paragraph in WordTree.paragraphs(entry.key.blocks))
          for (final run in paragraph.inlines.whereType<WmlRun>())
            if (run.noteRefId != null && !run.noteRefEndnote) run.noteRefId!,
    },
  };

  void addBox(LaidOutBox copy) {
    // TOC hit boxes point at the global heading. Only source-paragraph
    // indices need the row offset when its shaped content returns to the body.
    if (copy.paragraphIndex != null && copy.kind != LaidOutBoxKind.tocEntry) {
      copy.paragraphIndex = copy.paragraphIndex! + paragraphIndex;
    }
    if (copy.paragraphEnd != null) {
      copy.paragraphEnd = copy.paragraphEnd! + paragraphIndex;
    }
    if (copy.table == rowTable) {
      copy.table = table;
      copy.tableAvailableWidth = availableWidth;
      copy.tableRow = rowIndex;
      if (copy.tableCol case final col?) {
        final cell = table.rows[rowIndex].cells[col];
        if (cell.vMerge != WmlVMerge.cont) {
          copy.fillColor = WordTable.cellFill(
            table,
            cell,
            rowIndex,
            copy.tableGridCol ?? col,
            columns.length,
          );
        }
      }
      final geometry = copy.tableRowGeometry;
      if (geometry != null) {
        copy.tableRowGeometry = (
          row: rowIndex,
          y: geometry.y,
          height: geometry.height,
        );
      }
    }
    currentFrames.add(copy);
  }

  void nextArea() {
    final next = advanceArea();
    if (trackContinuation && next.pageIndex != page) {
      // The next page can replay just this unpainted part of the shaped row.
      var remainingHeight = 0.0;
      for (final (index, content) in sources.indexed) {
        remainingHeight = math.max(
          remainingHeight,
          content.bottom - starts[index],
        );
      }
      continuation = (
        shaped: shaped,
        offsets: starts,
        independentCells: independent ? sources : null,
        remainingHeight: remainingHeight,
      );
    }
    page = next.pageIndex;
    tableX = next.x;
    headerLineStart = current.length;
    headerFrameStart = currentFrames.length;
    cursor = repeatHeader(next.y, 12);
    repeated = cursor > next.y;
  }

  bool hasRemaining() => Iterable<int>.generate(
    sources.length,
  ).any((i) => starts[i] < sources[i].bottom - 0.01);

  while (hasRemaining()) {
    final available = areaBottom(page) - cursor;
    final freshArea =
        !areaHasContent() &&
        owner._noteReserve(page) == 0 &&
        cursor <= areaTop() + 0.01;
    var budget = available;
    var slices = slicesFor(budget, allowParagraphFallback: freshArea);
    var ids = balancing ? const <int>{} : notesThrough(slices);
    var height = sliceHeight(slices);
    var occupiedBottom = cursor + height;
    while (height > 0.01) {
      final minimum = owner._minimumNotes(ids, section, page);
      if (minimum == 0) break;
      occupiedBottom = WordLayoutEngine._occupiedBodyBottom(
        cursor + height,
        current,
        currentFrames,
      );
      if (occupiedBottom + minimum <= cursor + available + .01) break;
      // A late reference can need room already used by an earlier column.
      // Cut before the reference so its note stays on the page carrying it.
      budget = occupiedBottom > cursor + height + .01
          ? math.min(height, budget) - minimum
          : math.min(budget, available - minimum);
      slices = slicesFor(budget, allowParagraphFallback: freshArea);
      ids = notesThrough(slices);
      height = sliceHeight(slices);
      occupiedBottom = cursor + height;
    }

    if (height <= 0.01) {
      if (balancing) throw const _ColumnTrialOverflow();
      if (repeated) {
        current.removeRange(headerLineStart, current.length);
        currentFrames.removeRange(headerFrameStart, currentFrames.length);
        cursor = areaTop();
        repeated = false;
        continue;
      }
      if (freshArea && current.isEmpty && currentFrames.isEmpty) {
        if (independent || cells.isEmpty) {
          throw StateError('A table line and its note cannot fit the page');
        }
        final start = starts.single;
        // The source table's explicit minimum row height can extend below
        // its cell content. Retain that space in one continuation lane.
        var tallest = 0;
        for (var c = 1; c < cells.length; c++) {
          if (cells[c].bottom > cells[tallest].bottom) tallest = c;
        }
        final cell = cells[tallest];
        sources = [...cells];
        sources[tallest] = _TallCellContent(
          cell.lines,
          cell.frames,
          cell.frameAnchors,
          cell.visualAnchors,
          bottom,
        );
        starts = [for (final cell in cells) math.min(start, cell.bottom)];
        independent = true;
        continue;
      }
      nextArea();
      continue;
    }

    if (ids.isNotEmpty) owner._reserveNotes(ids, section, page, occupiedBottom);
    if (independent) {
      // Outer cell fills and borders share one physical row height even when
      // their text and nested table content use different offsets.
      final first = starts.every((start) => start <= top + 0.01);
      final last = slices.every(
        (slice) => slice.end >= slice.content.bottom - 0.01,
      );
      for (final frame in outerFrames) {
        final copy = _noteBox(
          frame,
          tableX,
          cursor - top,
          top,
          bottom,
          isNoteContent: false,
        );
        final topGap = first ? spacing.top : 0.0;
        final bottomGap = last ? spacing.bottom : 0.0;
        copy.y = cursor + topGap;
        copy.height = math.max(0, height - topGap - bottomGap);
        copy.strokeTop = copy.strokeTop && first;
        copy.strokeBottom = copy.strokeBottom && last;
        if (!first) copy._topBorderPartition = null;
        if (!last) copy._bottomBorderPartition = null;
        if (copy.tableRowGeometry case final geometry?) {
          copy.tableRowGeometry = (
            row: geometry.row,
            y: cursor,
            height: height,
          );
        }
        addBox(copy);
      }
    }

    for (final slice in slices) {
      if (slice.end > slice.start + 0.01) {
        final dy = cursor - slice.start;
        for (final line in linesThrough(slice)) {
          current.add(
            _noteLine(
              line,
              tableX,
              dy,
              page,
              paragraphs[line.paragraphIndex].text,
              paragraphIndex: paragraphIndex + line.paragraphIndex,
            ),
          );
        }
        for (final frame in slice.content.frames) {
          if (!_noteBoxOverlaps(frame, slice.start, slice.end)) continue;
          addBox(
            _noteBox(
              frame,
              tableX,
              dy,
              slice.start,
              slice.end,
              isNoteContent: false,
            ),
          );
        }
      }
      // Anchored frames retain their page or margin placement and paint
      // only on the page carrying their original anchor.
      for (final entry in framesThrough(slice)) {
        owner._layoutFrameContents(
          entry.key,
          section,
          pages,
          current,
          currentFrames,
          page,
          paragraphIndex + entry.value.paragraphIndex,
        );
        emittedFrames.add(entry.key);
      }
      for (final entry in visualsThrough(slice)) {
        owner._layoutVisual(
          entry.key.visual,
          section,
          pages,
          current,
          currentFrames,
          page,
          cursor,
          allowBreak: false,
        );
        emittedVisuals.add(entry.key);
      }
    }
    cursor += height;
    starts = [for (final slice in slices) slice.end];
    if (hasRemaining()) nextArea();
  }
  return (y: cursor, pageIndex: page, continuation: continuation);
}
