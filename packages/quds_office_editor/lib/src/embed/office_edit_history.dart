part of 'office_controller.dart';

// Notes-pane edits change existing paragraph runs and their ordering. Keeping
// those paragraph objects is essential: revisions and later commands hold them.
class _WordNoteEditSnapshot {
  _WordNoteEditSnapshot(WmlNote note, WmlDocument document)
    : blocks = List<WmlBlock>.of(note.blocks),
      text = WmlClone.plainTextOf(note.blocks),
      parents = <List<WmlBlock>, List<WmlBlock>>{
        for (final block in WordTree.descendants(note.blocks))
          for (final children in WordTree.childLists(block))
            children: List<WmlBlock>.of(children),
      },
      inlines = <WmlParagraph, List<WmlInline>>{
        for (final paragraph in note.allParagraphs)
          paragraph: WmlClone.inlines(paragraph.inlines),
      },
      revisions = WordRevisions.capture(document);

  final List<WmlBlock> blocks;
  final String text;
  final Map<List<WmlBlock>, List<WmlBlock>> parents;
  final Map<WmlParagraph, List<WmlInline>> inlines;
  final WmlRevisionSnapshot revisions;

  void restore(WmlNote note, WmlDocument document) {
    note.blocks
      ..clear()
      ..addAll(blocks);
    for (final entry in parents.entries) {
      entry.key
        ..clear()
        ..addAll(entry.value);
    }
    for (final entry in inlines.entries) {
      entry.key.inlines
        ..clear()
        ..addAll(WmlClone.inlines(entry.value));
    }
    revisions.restore(document);
  }
}

class _HeadingSnap {
  _HeadingSnap({
    required this.properties,
    required this.headingLevel,
    required this.styleId,
    required this.spacingBefore,
    required this.spacingAfter,
    required this.keepTogether,
    required this.inlines,
  });

  /// capture API.
  factory _HeadingSnap.capture(WmlParagraph paragraph) {
    return _HeadingSnap(
      properties: paragraph.properties.copy(),
      headingLevel: paragraph.properties.headingLevel,
      styleId: paragraph.properties.styleId,
      spacingBefore: paragraph.properties.spacingBefore,
      spacingAfter: paragraph.properties.spacingAfter,
      keepTogether: paragraph.properties.keepTogether,
      inlines: WordEditorController._cloneInlines(paragraph),
    );
  }

  /// Full paragraph properties: a style apply also changes alignment,
  /// indents and numbering, which undo must restore.
  final WmlParagraphProps properties;

  /// headingLevel API.
  final int? headingLevel;

  /// styleId API.
  final String? styleId;

  /// spacingBefore API.
  final double spacingBefore;

  /// spacingAfter API.
  final double spacingAfter;

  /// keepTogether API.
  final bool keepTogether;

  /// inlines API.
  final List<WmlInline> inlines;

  /// restore API.
  void restore(WmlParagraph paragraph) {
    paragraph.properties = properties.copy();
    paragraph.properties
      ..headingLevel = headingLevel
      ..styleId = styleId
      ..spacingBefore = spacingBefore
      ..spacingAfter = spacingAfter
      ..keepTogether = keepTogether;
    paragraph.inlines
      ..clear()
      ..addAll(WordEditorController._cloneInlinesFrom(inlines));
  }
}

/// The cells of a sheet with its tables, all pivot tables, and the formulas of
/// other sheets.
/// The filters of a sheet with the values that they hide.
class _FiltersSnap {
  _FiltersSnap(this.sheet)
    : _own = sheet.autoFilter,
      _tables = [...sheet.importedTableFilters],
      _values = [
        for (final filter in sheet.filters)
          (
            filter,
            {
              for (final MapEntry(:key, :value) in filter.hiddenValues.entries)
                key: {...value},
            },
          ),
      ];

  final SmlWorksheet sheet;
  final SmlAutoFilter? _own;
  final List<SmlAutoFilter> _tables;
  final List<(SmlAutoFilter, Map<int, Set<String>>)> _values;

  void restore() {
    sheet
      ..autoFilter = _own
      ..importedTableFilters.clear()
      ..importedTableFilters.addAll(_tables);
    for (final (filter, values) in _values) {
      filter.hiddenValues
        ..clear()
        ..addAll({
          for (final MapEntry(:key, :value) in values.entries) key: {...value},
        });
    }
  }
}

class _TablesSnap {
  _TablesSnap._(
    this.sheet,
    this.grid,
    this.tables,
    this.filters,
    this.hiddenRows,
    this.others,
  );

  factory _TablesSnap.capture(
    SmlWorkbook book,
    SmlWorksheet sheet,
    bool everySheet,
  ) => _TablesSnap._(
    sheet,
    _SheetGridSnap.capture(sheet),
    [
      for (final table in sheet.tables)
        (table: table, state: table.copy()..hadFilter = table.hadFilter),
    ],
    _FiltersSnap(sheet),
    {...sheet.hiddenRows},
    [
      for (final tab in book.sheets) _pivots(tab),
      if (everySheet)
        for (final tab in book.sheets) ...[
          if (!identical(tab, sheet))
            for (final cell in tab.allCells)
              if (cell.formula != null) _formula(cell),
          for (final rule in tab.activeValidations)
            () {
              final (first, second) = (rule.formula1, rule.formula2);
              return () => rule
                ..formula1 = first
                ..formula2 = second;
            }(),
          for (final rule in tab.conditionalFormats)
            () {
              final (first, second) = (rule.formula, rule.formula2);
              return () => rule
                ..formula = first
                ..formula2 = second;
            }(),
        ],
    ],
  );

  static void Function() _pivots(SmlWorksheet tab) {
    final all = [for (final pivot in tab.pivots) (pivot, pivot.copy())];
    return () => tab.pivots
      ..clear()
      ..addAll([for (final (pivot, state) in all) pivot..assign(state)]);
  }

  static void Function() _formula(SmlCell cell) {
    final formula = cell.formula!;
    return () => cell.moveFormula(formula);
  }

  final SmlWorksheet sheet;
  final _SheetGridSnap grid;
  final List<({SmlTable table, SmlTable state})> tables;
  final _FiltersSnap filters;
  final Set<int> hiddenRows;
  final List<void Function()> others;

  void restore() {
    grid.restore(sheet);
    sheet.tables
      ..clear()
      ..addAll([for (final (:table, :state) in tables) table..assign(state)]);
    sheet
      ..hiddenRows.clear()
      ..hiddenRows.addAll(hiddenRows);
    filters.restore();
    for (final restore in others) {
      restore();
    }
  }
}

class _SheetGridSnap {
  _SheetGridSnap._({
    required this.rows,
    required this.cells,
    required this.widths,
    required this.heights,
    required this.authoredHeights,
    required this.merges,
  });

  /// capture API.
  factory _SheetGridSnap.capture(SmlWorksheet sheet) {
    return _SheetGridSnap._(
      rows: [
        for (final row in sheet.rows.values)
          (index: row.index, layout: row.nativeLayout),
      ],
      cells: <({SmlCell target, SmlCell state})>[
        for (final SmlCell cell in sheet.allCells)
          (target: cell, state: cell.copy()),
      ],
      widths: sheet.captureColumns(),
      heights: {
        for (final row in sheet.rowHeights.keys)
          row: sheet.captureRowHeight(row),
      },
      authoredHeights: sheet.captureAuthoredRowHeights(),
      merges: <SmlMerge>[
        for (final SmlMerge merge in sheet.merges) merge.copy(),
      ],
    );
  }

  // Empty rows are part of the grid even when they contain no cells.
  final List<({int index, SmlNativeRowLayout? layout})> rows;

  // Other history commands retain these cell objects. Copy their data without
  // replacing their identities when a grid edit is undone or redone.
  final List<({SmlCell target, SmlCell state})> cells;

  /// widths API.
  final Map<int, SmlColumnSnapshot> widths;

  /// heights API.
  final Map<int, SmlRowHeightSnapshot> heights;
  final Map<int, String> authoredHeights;

  /// merges API.
  final List<SmlMerge> merges;

  /// restore API.
  void restore(SmlWorksheet sheet) {
    sheet.rows.clear();
    for (final row in rows) {
      sheet.rows[row.index] = SmlRow(row.index, nativeLayout: row.layout);
    }
    for (final ({SmlCell target, SmlCell state}) entry in cells) {
      final SmlCell cell = entry.state;
      final SmlCell target = entry.target;
      target
        ..ref = cell.ref
        ..assign(cell);
      sheet.row(cell.ref.row).cells[cell.ref.col] = target;
    }
    sheet.restoreColumns(widths);
    sheet.restoreRowHeights(heights, authoredAttributes: authoredHeights);
    sheet.merges
      ..clear()
      ..addAll(merges.map((SmlMerge merge) => merge.copy()));
  }
}

// Only this command may cross an otherwise read-only protection boundary.
// Ordinary document commands remain blocked until protection is undone.
/// A native Zotero operation pinned to one editor document and selection.
/// Commands operate on [session] until [apply] commits the complete result.
final class WordZoteroTransaction {
  WordZoteroTransaction._(
    this._controller,
    this.session, {
    bool Function()? isCurrent,
  }) : _hostIsCurrent = isCurrent,
       _target = _capture(_controller);

  final WordEditorController _controller;
  final WordZoteroCitingSession session;
  final bool Function()? _hostIsCurrent;
  final Object _target;
  bool _applied = false;
  Offset? _contextOrigin;
  Offset? _revealedOrigin;
  double? _contextScale;

  /// Context for an explicit Field.select callback, checked against the
  /// original document and host target. No staged content is published.
  WordZoteroFieldSelectionContext? get selectedFieldContext {
    assertCurrent();
    return session.selectedFieldContext;
  }

  /// Only this operation's currently presented context. An older prompt must
  /// not adopt the selected field of a newer operation in the same editor.
  WordZoteroFieldSelectionContext? get presentedFieldContext =>
      identical(_controller._zoteroContextOwner, this)
      ? _controller.zoteroFieldContext
      : null;

  /// Drives a native callback and presents its selected source field without
  /// moving the user's caret, selection, Notes target, focus or undo history.
  /// Hosts still handle Document.displayAlert themselves. Always call
  /// [clearFieldContext] in the host's finally/disposal path as well.
  Object? handle(String command, List<Object?> arguments) {
    try {
      assertCurrent();
      final response = session.handle(command, arguments);
      if (command == 'Field.select') {
        _controller._presentZoteroFieldContext(this);
      } else if (identical(_controller._zoteroContextOwner, this) &&
          (command == 'Field.delete' ||
              command == 'Field.removeCode' ||
              command == 'Document.insertField' ||
              command == 'Document.insertText' ||
              command == 'Document.importDocument' ||
              command == 'Document.exportDocument' ||
              command == 'Document.complete')) {
        if (session.selectedFieldContext == null) clearFieldContext();
      }
      return response;
    } on Object {
      clearFieldContext();
      rethrow;
    }
  }

  /// Discards only this operation's presentation. A newer operation's context
  /// and a viewport subsequently moved by the user are left alone.
  void clearFieldContext({bool notify = true}) =>
      _controller._clearZoteroFieldContext(this, notify: notify);

  void _revealFieldContext(WordZoteroFieldSelectionContext context) {
    final ranges = context.sourceRanges;
    if (ranges.isEmpty) return;
    final viewport = _controller.viewport;
    final extent = viewport.extent;
    final scale = viewport.scale * 96 / 72;
    if (extent.isEmpty ||
        !extent.width.isFinite ||
        !extent.height.isFinite ||
        !scale.isFinite ||
        scale <= 0) {
      return;
    }
    final layout = _controller.documentLaidOut;
    if (layout.pages.isEmpty) return;
    // Match RenderWordCanvas's paged content and page-left geometry. A reveal
    // changes only the viewport; no layout pass is guaranteed to clamp it.
    final sideGutter = VirtualViewport.pageGutter(extent.width);
    const scrollBar = 14.0;
    const pageGap = 24.0;
    final pageWidth =
        layout.pages.fold<double>(
          layout.pageSize.width,
          (width, page) => math.max(width, page.width),
        ) *
        scale;
    final viewWidth = math.max(0.0, extent.width - scrollBar);
    if (viewWidth <= 0) return;
    final pageLeft = viewWidth > pageWidth + sideGutter * 2
        ? (viewWidth - pageWidth) / 2
        : sideGutter;
    final content = Size(
      pageWidth + sideGutter * 2 + scrollBar,
      layout.pages.fold<double>(
        pageGap,
        (height, page) => height + page.height * scale + pageGap,
      ),
    );
    // A later select may follow deliberate scrolling or zooming while the
    // prompt was open. Return to that newer view, not the first reveal's view.
    if (_contextOrigin != null &&
        (viewport.origin != _revealedOrigin ||
            viewport.scale != _contextScale)) {
      _contextOrigin = viewport.origin;
      _contextScale = viewport.scale;
    }
    for (final range in ranges) {
      for (final page in layout.pages) {
        for (final line in [...page.lines, ...page.notes]) {
          if (!identical(line.sourceParagraph, range.paragraph)) continue;
          final bounds = _fieldContextBounds(page, line, range);
          if (bounds == null) continue;
          final left = pageLeft + bounds.left * scale;
          final right = pageLeft + bounds.right * scale;
          final top =
              layout.pageStackTop(page.index, scale) + bounds.top * scale;
          final padding = math.min(24.0, viewWidth / 4);
          var nextX = viewport.origin.dx;
          if (right - left > viewWidth) {
            // An oversized result cannot fit at this zoom. Show its leading
            // edge, respecting the original paragraph's writing direction.
            nextX = range.paragraph.properties.bidiBaseLevel == 1
                ? right - viewWidth + padding
                : left - padding;
          } else if (left < nextX) {
            nextX = left - padding;
          } else if (right > nextX + viewWidth) {
            nextX = right - viewWidth + padding;
          }
          _contextOrigin ??= viewport.origin;
          _contextScale ??= viewport.scale;
          viewport.origin = Offset(nextX, top - 48);
          viewport.clampTo(content: content, view: extent);
          // Remember the actual legal origin so a later layout clamp cannot
          // be mistaken for deliberate user scrolling during cleanup.
          _revealedOrigin = viewport.origin;
          return;
        }
      }
    }
  }

  Rect? _fieldContextBounds(
    LaidOutPage page,
    LaidOutLine line,
    WordZoteroFieldSelectionRange range,
  ) {
    final displayRanges = WordProofingGeometry.displayRanges(
      line,
      range.start,
      range.end,
    );
    if (displayRanges.isEmpty) return null;
    final boxes = <Rect>[];
    if (line.glyphs.isNotEmpty) {
      // Offscreen pages may not have their Flutter metrics yet. Measure as
      // the canvas will paint, then restore every fitted value so the reveal
      // cannot alter incremental layout or an existing renderer fit cache.
      final originalX = line.x;
      final originalWidth = line.width;
      final positions = [
        for (final glyph in line.glyphs) (x: glyph.x, advance: glyph.advance),
      ];
      try {
        PaintRunText.fitLine(
          line,
          line.sourceText ?? range.paragraph.text,
          themeFamily: _controller.config.theme.fontFamily,
        );
        for (final display in displayRanges) {
          if (display.isCollapsed) {
            final span = CaretEngine.logicalSpan(line);
            if (display.start < span.min || display.start > span.max) continue;
            final x = PaintRunText.caretXOnLine(
              line,
              display.start,
              paragraph: line.sourceText ?? range.paragraph.text,
              themeFamily: _controller.config.theme.fontFamily,
              paragraphRtl: range.paragraph.properties.bidiBaseLevel == 1,
            );
            boxes.add(Rect.fromLTWH(x, line.y, 1, line.height));
          } else {
            boxes.addAll(
              CaretEngine.rangeRectsOnLine(
                line,
                line.y,
                line.height,
                display.start,
                display.end,
              ),
            );
          }
        }
      } finally {
        line
          ..x = originalX
          ..width = originalWidth;
        for (var i = 0; i < line.glyphs.length; i++) {
          line.glyphs[i]
            ..x = positions[i].x
            ..advance = positions[i].advance;
        }
      }
    } else if (line.overlayText?.isNotEmpty == true) {
      final text = line.overlayText!;
      final painter = PaintRunText.plain(
        text: text,
        fontSize: line.overlaySize,
        color: _controller.config.theme.documentText,
        themeFamily: _controller.config.theme.fontFamily,
        bold: line.overlayBold,
      )..layout();
      try {
        var x = line.x;
        if (line.tocLeader) {
          final sections = _controller.document.sections;
          final marginRight =
              page.sectionIndex >= 0 && page.sectionIndex < sections.length
              ? sections[page.sectionIndex].margins.right
              : 72.0;
          x = line.boxWidth > 0
              ? line.boxX + line.boxWidth - painter.width
              : WordToc.pageNumberX(
                  pageWidth: page.width,
                  marginRight: marginRight,
                  numberWidth: painter.width,
                );
        } else if (line.justification == WmlJustification.right) {
          x =
              (line.width > 1 ? line.x + line.width : page.width) -
              painter.width;
        } else if (line.justification == WmlJustification.center) {
          x += (line.width - painter.width) / 2;
        }
        for (final display in displayRanges) {
          if (display.start > text.length) continue;
          if (display.isCollapsed) {
            final caret = painter.getOffsetForCaret(
              TextPosition(offset: display.start),
              Rect.zero,
            );
            boxes.add(Rect.fromLTWH(x + caret.dx, line.y, 1, painter.height));
          } else {
            boxes.addAll(
              painter
                  .getBoxesForSelection(
                    TextSelection(
                      baseOffset: display.start,
                      extentOffset: display.end.clamp(0, text.length),
                    ),
                  )
                  .map((box) => box.toRect().shift(Offset(x, line.y))),
            );
          }
        }
      } finally {
        painter.dispose();
      }
    } else if (range.start == range.end && range.paragraph.text.isEmpty) {
      boxes.add(Rect.fromLTWH(line.x, line.y, 1, line.height));
    }
    if (boxes.isEmpty) return null;
    var bounds = boxes.first;
    for (final box in boxes.skip(1)) {
      bounds = bounds.expandToInclude(box);
    }
    if (line.paragraphIndex < 0 && line.boxWidth > 0) {
      bounds = bounds.intersect(
        Rect.fromLTWH(line.boxX, line.y, line.boxWidth, line.height),
      );
    }
    return bounds.isEmpty ? null : bounds;
  }

  void _restoreContextViewport() {
    if (!_controller.isDisposed &&
        !_applied &&
        (_hostIsCurrent?.call() ?? true) &&
        _target == _capture(_controller) &&
        identical(_controller.document, session.document) &&
        _contextOrigin != null &&
        _controller.viewport.origin == _revealedOrigin &&
        _controller.viewport.scale == _contextScale) {
      try {
        session.assertUnchanged();
        _controller.viewport.origin = _contextOrigin!;
      } on StateError {
        // A direct host model edit can bypass the editor's revision counter.
        // It must not cause this stale operation to move the new document view.
      }
    }
    _contextOrigin = null;
    _revealedOrigin = null;
    _contextScale = null;
  }

  static Object _capture(WordEditorController controller) => (
    document: controller.document,
    revision: controller.contentRevision,
    caret: controller.caret,
    paragraph: controller.caret.paragraphIndex,
    offset: controller.caret.logicalIndex,
    anchorParagraph: controller.caret.selectionAnchorParagraph,
    anchorOffset: controller.caret.selectionAnchor,
    composing: controller.input.composing,
    note: controller.noteEditingTarget,
    headerFooter: controller.isEditingHeaderFooter,
    footer: controller.isEditingFooter,
    headerFooterVariant: controller.editingHeaderFooterVariant,
    section: controller.isEditingHeaderFooter
        ? controller.editingSectionIndex
        : null,
    comment: controller.isEditingComment ? controller.selectedComment : null,
    frame: controller.selectedFrame,
    editingFrame: controller.editingFrame,
    table: controller.selectedTable,
    tableBand: controller.selectedTableBand,
    visual: controller.selectedVisual,
    equation: controller.selectedEquation,
  );

  /// Run before every protocol command, after host prompts, and before apply.
  void assertCurrent() {
    if (_applied ||
        _controller.isDisposed ||
        !(_hostIsCurrent?.call() ?? true) ||
        !_controller.config.allowsMutation ||
        _controller.document.trackRevisions ||
        _controller.document.restrictEditing ||
        _target != _capture(_controller)) {
      throw StateError(
        'The document or insertion point changed while Zotero was open. Close the Zotero dialog and try again.',
      );
    }
  }

  void apply() {
    assertCurrent();
    clearFieldContext();
    _controller._applyZoteroTransaction(session);
    _applied = true;
  }
}

/// Keeps original object identities so older and newer undo commands continue
/// to address the same paragraphs, note objects and block containers.
final class _ZoteroDocumentSnapshot {
  _ZoteroDocumentSnapshot._({
    required this.paragraphs,
    required this.blocks,
    required this.footnotes,
    required this.endnotes,
    required this.data,
    required this.numbering,
  });

  factory _ZoteroDocumentSnapshot.capture(WmlDocument document) {
    final blocks = <List<WmlBlock>, List<WmlBlock>>{};
    final paragraphs =
        <
          WmlParagraph,
          ({List<WmlInline> inlines, WmlParagraphProps properties})
        >{};
    void visit(List<WmlBlock> list) {
      blocks[list] = List<WmlBlock>.of(list);
      for (final block in list) {
        if (block is WmlParagraph) {
          paragraphs[block] = (
            inlines: WmlClone.inlines(block.inlines),
            properties: block.properties.copy(),
          );
        }
        for (final children in WordTree.childLists(block)) {
          visit(children);
        }
      }
    }

    for (final section in document.sections) {
      visit(section.blocks);
    }
    for (final note in [...document.footnotes, ...document.endnotes]) {
      visit(note.blocks);
    }
    return _ZoteroDocumentSnapshot._(
      paragraphs: paragraphs,
      blocks: blocks,
      footnotes: List<WmlNote>.of(document.footnotes),
      endnotes: List<WmlNote>.of(document.endnotes),
      data: WordZoteroTransfer.isTransferDocument(document)
          ? document.zoteroDocumentData
          : WordZoteroDocumentData.read(document),
      numbering: WordListNumberingSnapshot.capture(document),
    );
  }

  final Map<
    WmlParagraph,
    ({List<WmlInline> inlines, WmlParagraphProps properties})
  >
  paragraphs;
  final Map<List<WmlBlock>, List<WmlBlock>> blocks;
  final List<WmlNote> footnotes;
  final List<WmlNote> endnotes;
  final String? data;
  final WordListNumberingSnapshot numbering;

  void assertRestorable(WmlDocument document) {
    for (final entry in blocks.entries) {
      _assertRestorableList(entry.key, entry.value);
    }
    for (final entry in paragraphs.entries) {
      _assertRestorableList(entry.key.inlines, entry.value.inlines);
    }
    _assertRestorableList(document.footnotes, footnotes);
    _assertRestorableList(document.endnotes, endnotes);
  }

  static void _assertRestorableList<T>(List<T> target, Iterable<T> values) {
    try {
      // No content changes: reject fixed/unmodifiable containers and retain
      // the runtime element type when checking covariant owners.
      target.length = target.length;
      final probe = target.sublist(0, 0);
      for (final value in values) {
        probe.add(value);
      }
    } on UnsupportedError {
      throw UnsupportedError(
        'Zotero edits require mutable document containers.',
      );
    } on TypeError {
      throw UnsupportedError(
        'Zotero edits require compatible document containers.',
      );
    }
  }

  void restore(WmlDocument document) {
    for (final entry in blocks.entries) {
      entry.key.clear();
      // Owners may retain a covariant List<WmlParagraph>. Adding each saved
      // value preserves that valid element type without an Iterable cast.
      for (final block in entry.value) {
        entry.key.add(block);
      }
    }
    for (final entry in paragraphs.entries) {
      entry.key.properties = entry.value.properties.copy();
      entry.key.inlines.clear();
      for (final inline in WmlClone.inlines(entry.value.inlines)) {
        entry.key.inlines.add(inline);
      }
    }
    document.footnotes.clear();
    for (final note in footnotes) {
      document.footnotes.add(note);
    }
    document.endnotes.clear();
    for (final note in endnotes) {
      document.endnotes.add(note);
    }
    document.zoteroDocumentData = data;
    numbering.restore(document);
  }
}

class _WordProtectionCommand extends _CallbackCommand {
  _WordProtectionCommand({required super.executeFn, required super.undoFn});
}

typedef _RecordWordPasteText =
    void Function(WmlParagraph paragraph, int start, int end);

class _WordPasteRange {
  _WordPasteRange(this.paragraph, this.start, this.end, this.source);

  final WmlParagraph paragraph;
  final int start;
  final int end;
  final List<WmlInline> source;
}

class _WordPasteFormatting {
  _WordPasteFormatting(
    this.document,
    this.destination,
    this.ranges,
    this.revision,
  );

  final WmlDocument document;
  final WmlRunProps destination;
  final List<_WordPasteRange> ranges;
  int revision;
  OfficePasteMode mode = OfficePasteMode.keepSource;
}

class _CallbackCommand implements OfficeCommand {
  _CallbackCommand({required this.executeFn, required this.undoFn});

  /// Function API.
  final void Function() executeFn;

  /// Function API.
  final void Function() undoFn;

  @override
  /// execute API.
  void execute() => executeFn();

  @override
  /// undo API.
  void undo() => undoFn();

  @override
  /// invert API.
  OfficeCommand invert() =>
      _CallbackCommand(executeFn: undoFn, undoFn: executeFn);
}

/// Engine values of lines paint-fitted in place ([LaidOutLine.x], width and
/// each glyph's x and advance — everything fitting changes), so a fitted
/// layout can still seed an incremental relayout.
final class _FittedLines {
  _FittedLines._(this.lines, this.values);

  static final Expando<_FittedLines> _byLayout = Expando<_FittedLines>(
    'fitted lines',
  );

  final List<LaidOutLine> lines;
  final Float64List values;

  static _FittedLines? of(LaidOutDocument laid) => _byLayout[laid];

  static void capture(LaidOutDocument laid) {
    final List<LaidOutLine> lines = <LaidOutLine>[
      for (final LaidOutPage page in laid.pages) ...<LaidOutLine>[
        ...page.lines,
        ...page.header,
        ...page.footer,
      ],
    ];
    var n = 0;
    for (final LaidOutLine line in lines) {
      n += 2 + 2 * line.glyphs.length;
    }
    final Float64List values = Float64List(n);
    var i = 0;
    for (final LaidOutLine line in lines) {
      values[i++] = line.x;
      values[i++] = line.width;
      for (final LaidOutGlyph glyph in line.glyphs) {
        values[i++] = glyph.x;
        values[i++] = glyph.advance;
      }
    }
    _byLayout[laid] = _FittedLines._(lines, values);
  }

  /// Puts the engine values back; [laid] is then engine output again.
  static void restore(LaidOutDocument laid) {
    final _FittedLines? fitted = _byLayout[laid];
    if (fitted == null) return;
    _byLayout[laid] = null;
    var i = 0;
    final Float64List values = fitted.values;
    for (final LaidOutLine line in fitted.lines) {
      line.x = values[i++];
      line.width = values[i++];
      for (final LaidOutGlyph glyph in line.glyphs) {
        glyph.x = values[i++];
        glyph.advance = values[i++];
      }
    }
  }
}
