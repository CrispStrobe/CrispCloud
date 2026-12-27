part of 'word_layout.dart';

/// A shaped note story in local coordinates. Cut points never split a text
/// line or picture; table borders are clipped at a continuation boundary.
class _NoteStory {
  _NoteStory(
    this.lines,
    this.frames,
    this.height, {
    this.respectKeepLines = false,
  }) : _widowControlledParagraphs = _groupWidowControlledLines(lines);
  final List<LaidOutLine> lines;
  final List<LaidOutBox> frames;
  final double height;
  final bool respectKeepLines;
  final List<List<LaidOutLine>> _widowControlledParagraphs;

  late final List<({double top, double bottom})> _keepLineSpans =
      _groupKeepLines();

  List<({double top, double bottom})> _groupKeepLines() {
    final spans = <WmlParagraph, ({double top, double bottom})>{};
    for (final line in lines) {
      final paragraph = line.sourceParagraph;
      if (paragraph == null || !paragraph.properties.keepTogether) continue;
      final previous = spans[paragraph];
      final bottom = line.y + line.height;
      spans[paragraph] = previous == null
          ? (top: line.y, bottom: bottom)
          : (
              top: math.min(previous.top, line.y),
              bottom: math.max(previous.bottom, bottom),
            );
    }
    return spans.values.toList();
  }

  late final List<({double top, double bottom})> _keepPictureSpans = [
    for (final box in frames)
      if (box.isParagraphAnchoredPicture && box.paragraphIndex != null)
        if (_openingLines[box.paragraphIndex] case final line?)
          (
            top: math.min(box.y, line.y),
            bottom: math.max(box.y + box.height, line.y + line.height),
          ),
  ];

  late final Map<int, LaidOutLine> _openingLines = {
    for (final line in lines)
      if (line.isParagraphStart) line.paragraphIndex: line,
  };

  static List<List<LaidOutLine>> _groupWidowControlledLines(
    List<LaidOutLine> lines,
  ) {
    if (lines.length < 2) return const [];
    final first = lines.first.sourceParagraph;
    if (lines.every((line) => identical(line.sourceParagraph, first))) {
      return first != null && first.properties.widowControl != false
          ? [lines]
          : const [];
    }
    final groups = <WmlParagraph, List<LaidOutLine>>{};
    for (final line in lines) {
      final paragraph = line.sourceParagraph;
      if (paragraph != null && paragraph.properties.widowControl != false) {
        groups.putIfAbsent(paragraph, () => []).add(line);
      }
    }
    return groups.values.where((group) => group.length > 1).toList();
  }

  factory _NoteStory.shape(
    WmlNote note,
    WmlSection section,
    WordLayoutEngine owner,
  ) {
    final List<WmlBlock> blocks = note.blocks.map(WmlClone.block).toList();
    final originals = WordTree.paragraphs(note.blocks).toList();
    final copies = WordTree.paragraphs(blocks).toList();
    final originalOf = <WmlParagraph, WmlParagraph>{};
    final offsetsOf = <WmlParagraph, List<int?>>{};
    final label = owner._noteNumbering?.labelFor(note) ?? '${note.id}';
    var hasMarker = false;
    for (var index = 0; index < copies.length; index++) {
      final paragraph = copies[index];
      originalOf[paragraph] = originals[index];
      List<(int, int)>? displayRanges;
      var offset = 0;
      for (var i = 0; i < paragraph.inlines.length; i++) {
        final inline = paragraph.inlines[i];
        if (inline is WmlNoteMarker) {
          hasMarker = true;
          final end = offset + label.length;
          if (end > offset) {
            (displayRanges ??= []).add((offset, end));
            offset = end;
          }
          paragraph.inlines[i] = WmlRun(
            text: label,
            properties: inline.properties.copy(),
          );
        } else if (inline is WmlRun) {
          offset += inline.text.length;
        }
      }
      // Include the end-of-paragraph position used by caret hit testing.
      offsetsOf[paragraph] = _NoteProofingOffsets(
        offset + 1,
        displayRanges ?? const [],
      );
    }
    if (note.addReference && !hasMarker) {
      if (blocks.isEmpty || blocks.first is! WmlParagraph) {
        blocks.insert(0, WmlParagraph());
      }
      final WmlParagraph first = blocks.first as WmlParagraph;
      final bool separator =
          label.isNotEmpty &&
          note.addReferenceSpace &&
          !_startsWithWhitespace(first);
      final prefix = label.length + (separator ? 1 : 0);
      offsetsOf[first] = _NoteProofingOffsets(
        (offsetsOf[first]?.length ?? 1) + prefix,
        prefix > 0 ? [(0, prefix)] : const [],
      );
      first.inlines.insertAll(0, [
        WmlRun(
          text: label,
          properties: WmlRunProps(
            styleId: note.endnote ? 'EndnoteReference' : 'FootnoteReference',
            vertAlign: WmlVertAlign.superscript,
          ),
        ),
        if (separator) WmlRun(text: ' '),
      ]);
    }
    // Make oversized drawings fit a continuation page without clipping.
    // Retain the legacy content safety band (paragraph spacing and the
    // block-picture inset) in addition to the modeled separator reservation.
    final separatorHeight = note.endnote ? 0.0 : owner._footnoteSeparatorHeight;
    final availableHeight =
        section.contentHeight - math.max(48, separatorHeight + 40);
    if (!note.endnote && separatorHeight >= section.contentHeight) {
      throw StateError('Footnote separator leaves no room for note content');
    }
    final WmlDocument story = WmlDocument(
      proofingLanguage: owner._layoutDoc?.proofingLanguage,
      autoHyphenation: owner._layoutDoc?.autoHyphenation ?? false,
      defaultTabStop: owner._layoutDoc?.defaultTabStop,
      sourceNoSpaceRaiseLower:
          owner._layoutDoc?.sourceNoSpaceRaiseLower ?? false,
      sections: <WmlSection>[
        WmlSection(
          blocks: blocks,
          pageSize: WmlPageSize(width: section.contentWidth, height: 10000000),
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
    for (final WmlVisual visual in story.visuals) {
      if (availableHeight <= 0) {
        throw StateError('Note page leaves no room for picture content');
      }
      final double scale = math.min(
        1,
        math.min(
          section.contentWidth / math.max(1, visual.visual.width),
          availableHeight / math.max(1, visual.visual.height),
        ),
      );
      visual.visual.width *= scale;
      visual.visual.height *= scale;
    }
    final storyEngine = WordLayoutEngine(
      font: owner.font,
      fonts: owner.fonts,
      measure: owner.measure,
      measureRun: owner.measureRun,
      measureFont: owner.measureFont,
      fallbackWidthFactor: owner.fallbackWidthFactor,
      fitsNarrowPages: owner.fitsNarrowPages,
    ).._containedPhysicalSection = section;
    final LaidOutDocument laid = storyEngine._layoutTransient(story);
    owner._noteLaidOut();
    // Most transient lines already carry their source paragraph and text.
    late final paragraphs = story.paragraphs.toList();
    final List<LaidOutLine> lines = <LaidOutLine>[];
    final List<LaidOutBox> frames = <LaidOutBox>[];
    var height = 0.0;
    // Explicit page breaks in a note are just continuation boundaries.
    for (final LaidOutPage page in laid.pages) {
      var bottom = 0.0;
      for (final LaidOutLine line in page.lines) {
        final String source =
            line.sourceText ?? paragraphs[line.paragraphIndex].text;
        final cloned = line.sourceParagraph ?? paragraphs[line.paragraphIndex];
        lines.add(
          _noteLine(
            line,
            0,
            height,
            0,
            source,
            sourceParagraph: originalOf[cloned],
            proofingOffsets: offsetsOf[cloned],
            // Transfer unshifted glyphs out of the discarded transient layout.
            reuseGlyphs: height == 0,
          ),
        );
        bottom = math.max(bottom, line.y + line.height);
      }
      for (final LaidOutBox box in page.frames) {
        frames.add(_noteBox(box, 0, height, 0, double.infinity));
        bottom = math.max(bottom, box.y + box.height);
      }
      height += bottom;
    }
    // A short note reserves its measured height. Padding it to a fixed
    // minimum could leave an invisible remainder on a continuation page.
    return _NoteStory(lines, frames, height > 0 ? height : 14);
  }

  static final _leadingWhitespace = RegExp(r'^\s');

  static bool _startsWithWhitespace(WmlParagraph paragraph) {
    for (final inline in paragraph.inlines) {
      if (inline is WmlRun && inline.text.isNotEmpty) {
        return _leadingWhitespace.hasMatch(inline.text);
      }
    }
    return false;
  }

  late final List<double> _cutBoundaries = _buildCutBoundaries();

  List<double> _buildCutBoundaries() {
    if (frames.isEmpty &&
        (lines.isEmpty ||
            (lines.length == 1 &&
                lines.single.y + lines.single.height == height))) {
      return [height];
    }
    final boundaries = <double>{
      height,
      for (final line in lines) line.y + line.height,
      for (final box in frames) box.y + box.height,
    }.toList()..sort();
    final spans = <({double top, double bottom})>[
      for (final line in lines) (top: line.y, bottom: line.y + line.height),
      for (final box in frames)
        if (box.visual != null) (top: box.y, bottom: box.y + box.height),
    ]..sort((a, b) => a.top.compareTo(b.top));

    // At each possible cut, track the lowest bottom among lines and images
    // that started before it. Borders can still be clipped at a cut.
    var span = 0;
    var bottom = double.negativeInfinity;
    final cuts = <double>[];
    for (final end in boundaries) {
      while (span < spans.length && spans[span].top < end - 0.01) {
        bottom = math.max(bottom, spans[span].bottom);
        span++;
      }
      if (bottom <= end + 0.01) cuts.add(end);
    }
    return cuts;
  }

  double cut(
    double start,
    double available, {
    bool allowParagraphFallback = true,
  }) {
    final limit = math.min(height, start + available) + 0.01;
    final cuts = _cutBoundaries;
    var low = 0;
    var high = cuts.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (cuts[mid] <= limit) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }

    // Prefer a boundary honoring paragraph pagination. A fresh page can
    // use the latest fitting cut if an indivisible paragraph is too tall.
    final lastFitting = low == 0 ? start : cuts[low - 1];
    if (lastFitting <= start + 0.01) return start;
    for (var i = low - 1; i >= 0 && cuts[i] > start + 0.01; i--) {
      final end = cuts[i];
      if (respectKeepLines &&
          (_keepLineSpans.any(
                (span) => span.top < end - 0.01 && span.bottom > end + 0.01,
              ) ||
              _keepPictureSpans.any(
                (span) => span.top < end - 0.01 && span.bottom > end + 0.01,
              ))) {
        continue;
      }
      if (!_widowControlledParagraphs.any(
        (paragraph) => _leavesSingleLine(paragraph, start, end),
      )) {
        return end;
      }
    }
    return allowParagraphFallback ? lastFitting : start;
  }

  static bool _leavesSingleLine(
    List<LaidOutLine> paragraph,
    double start,
    double end,
  ) {
    final last = paragraph.last;
    if (end < paragraph.first.y || end >= last.y + last.height - 0.01) {
      return false;
    }
    var before = 0;
    var after = 0;
    for (final line in paragraph) {
      if (line.y < start - 0.01) continue;
      if (line.y + line.height <= end + 0.01) {
        before++;
      } else {
        after++;
      }
      if (before > 1 && after > 1) return false;
    }
    return before > 0 && after > 0 && (before == 1 || after == 1);
  }

  late final double firstHeight = _firstCut();

  double _firstCut() {
    for (final end in _cutBoundaries) {
      // Parallel table cells or a picture can span an earlier line bottom.
      // Reserve through the first boundary that can actually be painted.
      if (end > 0.01) return end;
    }
    return height;
  }
}

/// A logical note offset differs from its source offset only where layout
/// inserted a reference label. Store those ranges instead of one int per
/// character, keeping the same indexed offsets for editing and proofing.
class _NoteProofingOffsets extends ListBase<int?> {
  _NoteProofingOffsets(this.length, this._displayRanges);

  @override
  final int length;
  final List<(int, int)> _displayRanges;

  @override
  int? operator [](int index) {
    RangeError.checkValidIndex(index, this, 'index', length);
    var source = index;
    for (var i = 0; i < _displayRanges.length; i++) {
      final (start, end) = _displayRanges[i];
      if (index < start) break;
      if (index < end) return null;
      source -= end - start;
    }
    return source;
  }

  @override
  void operator []=(int index, int? value) =>
      throw UnsupportedError('Note proofing offsets are read-only');

  @override
  set length(int value) =>
      throw UnsupportedError('Note proofing offsets are read-only');
}

// Keep the sum in placement order, with the separator added by the caller.
class _NotePageReservation {
  _NotePageReservation();

  _NotePageReservation.fromSlices(List<_NoteSlice> existing) {
    for (final slice in existing) {
      add(slice);
    }
  }

  final slices = <_NoteSlice>[];
  double _height = 0;
  double get height => _height;

  void add(_NoteSlice slice) {
    slices.add(slice);
    _height += slice.height;
  }
}

class _NoteSlice {
  _NoteSlice(this.story, this.start, this.end, this.section, this.sectionIndex);
  final _NoteStory story;
  final double start, end;
  final WmlSection section;
  final int sectionIndex;
  double get height => end - start;

  void paintInto(LaidOutPage page, double y) {
    final double dx = section.margins.left;
    final double dy = y - start;
    for (final LaidOutLine line in story.lines) {
      if (line.y < start - 0.01 || line.y + line.height > end + 0.01) continue;
      page.notes.add(_noteLine(line, dx, dy, page.index, line.sourceText!));
    }
    for (final LaidOutBox frame in story.frames) {
      if (!_noteBoxOverlaps(frame, start, end)) continue;
      page.frames.add(_noteBox(frame, dx, dy, start, end));
    }
  }
}

LaidOutLine _noteLine(
  LaidOutLine line,
  double dx,
  double dy,
  int page,
  String? source, {
  int paragraphIndex = -1,
  WmlParagraph? sourceParagraph,
  List<int?>? proofingOffsets,
  bool reuseGlyphs = false,
  bool isRepeatedTableHeader = false,
}) => LaidOutLine(
  glyphs: reuseGlyphs && dx == 0 && dy == 0
      ? line.glyphs
      : <LaidOutGlyph>[
          for (final LaidOutGlyph g in line.glyphs)
            LaidOutGlyph(
              glyph: g.glyph,
              displayText: g.displayText,
              displayOffset: g.displayOffset,
              sourceEnd: g.sourceEnd,
              actualText: g.actualText,
              x: g.x + dx,
              y: g.y + dy,
              color: g.color,
              fontSize: g.fontSize,
              bold: g.bold,
              underline: g.underline,
              italic: g.italic,
              kerning: g.kerning,
              strike: g.strike,
              highlight: g.highlight,
              fontFamily: g.fontFamily,
              vertAlign: g.vertAlign,
              positionHalfPoints: g.positionHalfPoints,
              hyperlink: g.hyperlink,
              commentIds: g.commentIds,
              advance: g.advance,
              paintDx: g.paintDx,
              paintDy: g.paintDy,
            ).._baselineShift = g._baselineShift,
        ],
  x: line.x + dx,
  y: line.y + dy,
  width: line.width,
  horizontalScale: line.horizontalScale,
  height: line.height,
  pageIndex: page,
  paragraphIndex: paragraphIndex,
  justification: line.justification,
  listLabel: line.listLabel,
  listMarkerX: line.listMarkerX + dx,
  isParagraphStart: line.isParagraphStart,
  isFooter: line.isFooter,
  overlayText: line.overlayText,
  overlayColor: line.overlayColor,
  overlaySize: line.overlaySize,
  overlayBold: line.overlayBold,
  overlayBaseline: line.overlayBaseline,
  tocTargetParagraph: line.tocTargetParagraph,
  tocLeader: line.tocLeader,
  hyperlink: line.hyperlink,
  sourceText: source,
  sourceParagraph: sourceParagraph ?? line.sourceParagraph,
  emptyCaretOffset: line.emptyCaretOffset,
  proofingOffsets: proofingOffsets ?? line.proofingOffsets,
  boxX: line.boxX + dx,
  boxWidth: line.boxWidth,
  justificationRatio: line.justificationRatio,
  isRepeatedTableHeader: isRepeatedTableHeader,
);

bool _noteBoxOverlaps(LaidOutBox box, double start, double end) {
  if (box.height > 0 && box.y + box.height > start && box.y < end) return true;
  final row = box.tableRowGeometry;
  // Hidden merge continuations retain physical rows for selection handles.
  return row != null &&
      row.height > 0 &&
      row.y + row.height > start &&
      row.y < end;
}

LaidOutBox _noteBox(
  LaidOutBox b,
  double dx,
  double dy,
  double start,
  double end, {
  bool isNoteContent = true,
  bool isRepeatedTableHeader = false,
}) {
  final double top = math.max(start, b.y);
  final double bottom = math.min(end, b.y + b.height);
  final row = b.tableRowGeometry;
  final rowTop = row == null ? 0.0 : math.max(start, row.y);
  final rowBottom = row == null ? 0.0 : math.min(end, row.y + row.height);
  final copy = LaidOutBox(
    x: b.x + dx,
    y: top + dy,
    width: b.width,
    height: math.max(0, bottom - top),
    fillColor: b.fillColor,
    strokeColor: b.strokeColor,
    strokeWidth: b.strokeWidth,
    cellBorders: b.cellBorders,
    strokePattern: b.strokePattern,
    kind: b.kind,
    visual: b.visual,
    equation: b.equation,
    omml: b.omml,
    table: b.table,
    tableRow: b.tableRow,
    tableCol: b.tableCol,
    tableGridCol: b.tableGridCol,
    tableAvailableWidth: b.tableAvailableWidth,
    tableCellInsetLeft: b.tableCellInsetLeft,
    tableCellInsetRight: b.tableCellInsetRight,
    // Keep a zero-height record when this visible merge fragment has no
    // physical origin row in the slice. Falling back to its master tableRow
    // would invent that earlier row on a later note or tall-row page.
    tableRowGeometry: row == null
        ? null
        : (
            row: row.row,
            y: rowTop + dy,
            height: math.max(0, rowBottom - rowTop),
          ),
    frame: b.frame,
    strokeTop: b.strokeTop && b.y >= start,
    strokeBottom: b.strokeBottom && b.y + b.height <= end,
    strokeLeft: b.strokeLeft,
    strokeRight: b.strokeRight,
    paragraphIndex: b.paragraphIndex,
    paragraphEnd: b.paragraphEnd,
    isNoteContent: isNoteContent,
    isRepeatedTableHeader: isRepeatedTableHeader,
    isParagraphAnchoredPicture: b.isParagraphAnchoredPicture,
    pictureHorizontalOffsetOrigin: b.pictureHorizontalOffsetOrigin,
    pictureColumnOffset: b.pictureColumnOffset,
    pictureDocxHorizontalOffset: b.pictureDocxHorizontalOffset,
  );
  if (b.y >= start) copy._topBorderPartition = b._topBorderPartition;
  if (b.y + b.height <= end) {
    copy._bottomBorderPartition = b._bottomBorderPartition;
  }
  if (b._partialCellBorders case final spans?) {
    final clipped = <_CellBorderSpan>[];
    for (final span in spans) {
      switch (span.side) {
        case WmlCellEdge.top:
          if (b.y >= start) clipped.add(span);
        case WmlCellEdge.bottom:
          if (b.y + b.height <= end) clipped.add(span);
        case WmlCellEdge.left || WmlCellEdge.right:
          final spanTop = math.max(top, b.y + span.start);
          final spanBottom = math.min(bottom, b.y + span.end);
          if (spanBottom > spanTop) {
            clipped.add((
              side: span.side,
              start: spanTop - top,
              end: spanBottom - top,
              ink: span.ink,
            ));
          }
      }
    }
    if (clipped.isNotEmpty) copy._partialCellBorders = clipped;
  }
  return copy;
}
