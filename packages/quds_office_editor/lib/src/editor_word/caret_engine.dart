import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:quds_office_engine/quds_office_engine.dart';

/// BiDi-aware visual caret plus disjoint selection rectangles.
class CaretEngine {
  /// CaretEngine API.
  CaretEngine();

  /// Index into [WmlDocument.paragraphs].
  int get paragraphIndex => _paragraphIndex;
  set paragraphIndex(int value) {
    if (_paragraphIndex != value) _visualLine = null;
    _paragraphIndex = value;
  }

  int _paragraphIndex = 0;

  /// logicalIndex API.
  int get logicalIndex => _logicalIndex;
  set logicalIndex(int value) {
    if (_logicalIndex != value) _visualLine = null;
    _logicalIndex = value;
  }

  int _logicalIndex = 0;
  LaidOutLine? _visualLine;

  /// Remembers the upstream edge when two visual lines share a source offset.
  void preferVisualLine(LaidOutLine? line) {
    _visualLine =
        line != null &&
            line.paragraphIndex == paragraphIndex &&
            line.glyphs.isNotEmpty &&
            logicalIndex == logicalSpan(line).max &&
            logicalIndex > (line.sourceCaretEnd ?? logicalIndex - 1)
        ? line
        : null;
  }

  /// selectionAnchor API.
  int selectionAnchor = 0;

  /// selectionAnchorParagraph API.
  int selectionAnchorParagraph = 0;

  /// visible API.
  var visible = true;

  /// now API.
  DateTime _lastBlink = DateTime.now();

  /// resetBlink API.
  void resetBlink() {
    visible = true;
    _lastBlink = DateTime.now();
  }

  /// tick API.
  void tick(Duration elapsed) {
    if (DateTime.now().difference(_lastBlink).inMilliseconds >= 500) {
      visible = !visible;
      _lastBlink = DateTime.now();
    }
  }

  /// RegExp API.
  static final RegExp _wordChar = RegExp(r'[\p{L}\p{N}\p{M}]', unicode: true);

  /// isCollapsed API.
  bool get isCollapsed =>
      selectionAnchorParagraph == paragraphIndex &&
      selectionAnchor == logicalIndex;

  /// normalizedRange API.
  ({int startPara, int startIdx, int endPara, int endIdx}) get normalizedRange {
    final bool forward =
        selectionAnchorParagraph < paragraphIndex ||
        (selectionAnchorParagraph == paragraphIndex &&
            selectionAnchor <= logicalIndex);
    if (forward) {
      return (
        startPara: selectionAnchorParagraph,
        startIdx: selectionAnchor,
        endPara: paragraphIndex,
        endIdx: logicalIndex,
      );
    }
    return (
      startPara: paragraphIndex,
      startIdx: logicalIndex,
      endPara: selectionAnchorParagraph,
      endIdx: selectionAnchor,
    );
  }

  /// True for a body selection that includes the entire paragraph story.
  bool coversEntireStory(List<WmlParagraph> paragraphs) {
    if (paragraphs.isEmpty || isCollapsed) return false;
    final range = normalizedRange;
    return range.startPara == 0 &&
        range.startIdx <= 0 &&
        range.endPara == paragraphs.length - 1 &&
        range.endIdx >= paragraphs.last.text.length;
  }

  /// Resolves physical caret endpoints into the table's logical cell grid.
  WordTableCellRange? tableCellRange(
    WmlDocument document,
    List<WmlParagraph> paragraphs, {
    bool spanningOnly = false,
  }) {
    final range = normalizedRange;
    if (spanningOnly &&
        (range.startPara == range.endPara || coversEntireStory(paragraphs))) {
      return null;
    }
    if (range.startPara < 0 || range.endPara >= paragraphs.length) return null;
    final first = paragraphs[range.startPara];
    final last = paragraphs[range.endPara];
    final a = WordTable.locationOfParagraph(document, first);
    final b = identical(first, last)
        ? a
        : WordTable.locationOfParagraph(document, last);
    if (a == null ||
        b == null ||
        !identical(a.table, b.table) ||
        (spanningOnly && a == b)) {
      return null;
    }
    final rect = WordTable.gridRect(a.table, a.row, a.col, b.row, b.col);
    if (rect == null) return null;
    return (table: a.table, r0: rect.r0, g0: rect.g0, r1: rect.r1, g1: rect.g1);
  }

  /// collapseSelection API.
  void collapseSelection() {
    selectionAnchorParagraph = paragraphIndex;
    selectionAnchor = logicalIndex;
    resetBlink();
  }

  /// moveLogical API.
  void moveLogical(int delta, int max) {
    logicalIndex = (logicalIndex + delta).clamp(0, max);
    collapseSelection();
  }

  /// Selects the word that contains [index], or the nearest token.
  void selectWord(String text, int index) {
    final ({int start, int end}) span = wordBounds(text, index);
    selectionAnchorParagraph = paragraphIndex;
    selectionAnchor = span.start;
    logicalIndex = span.end;
    resetBlink();
  }

  /// Selects the whole paragraph.
  void selectParagraph(String text) {
    selectionAnchorParagraph = paragraphIndex;
    selectionAnchor = 0;
    logicalIndex = text.length;
    resetBlink();
  }

  static ({int start, int end}) wordBounds(String text, int index) {
    if (text.isEmpty) {
      return (start: 0, end: 0);
    }
    var i = index.clamp(0, text.length);
    if (i == text.length) {
      i = text.length - 1;
    }
    if (!_isWordChar(text, i) && i > 0 && _isWordChar(text, i - 1)) {
      i--;
    }
    var start = i;
    var end = i + 1;
    if (_isWordChar(text, i)) {
      while (start > 0 && _isWordChar(text, start - 1)) {
        start--;
      }
      while (end < text.length && _isWordChar(text, end)) {
        end++;
      }
    } else if (_isSpace(text, i)) {
      while (start > 0 && _isSpace(text, start - 1)) {
        start--;
      }
      while (end < text.length && _isSpace(text, end)) {
        end++;
      }
    } else {
      while (start > 0 &&
          !_isWordChar(text, start - 1) &&
          !_isSpace(text, start - 1)) {
        start--;
      }
      while (end < text.length &&
          !_isWordChar(text, end) &&
          !_isSpace(text, end)) {
        end++;
      }
    }
    return (start: start, end: end);
  }

  /// Line between `\n` characters that contains [index].
  static ({int start, int end}) paragraphBounds(String text, int index) {
    if (text.isEmpty) {
      return (start: 0, end: 0);
    }
    final int i = index.clamp(0, text.length);
    var start = i;
    while (start > 0 && text[start - 1] != '\n') {
      start--;
    }
    var end = i;
    while (end < text.length && text[end] != '\n') {
      end++;
    }
    return (start: start, end: end);
  }

  /// coversIndex API.
  bool coversIndex(int paragraph, int index) {
    if (isCollapsed) {
      return false;
    }
    final ({int startPara, int startIdx, int endPara, int endIdx}) range =
        normalizedRange;
    if (paragraph < range.startPara || paragraph > range.endPara) {
      return false;
    }
    if (paragraph == range.startPara && index < range.startIdx) {
      return false;
    }
    if (paragraph == range.endPara && index > range.endIdx) {
      return false;
    }
    return true;
  }

  /// coversParagraph API.
  bool coversParagraph(int index) {
    final int a = selectionAnchorParagraph < paragraphIndex
        ? selectionAnchorParagraph
        : paragraphIndex;
    final int b = selectionAnchorParagraph > paragraphIndex
        ? selectionAnchorParagraph
        : paragraphIndex;
    if (a == b && selectionAnchor == logicalIndex) {
      return false;
    }
    return index >= a && index <= b;
  }

  static bool _isWordChar(String text, int index) {
    if (index < 0 || index >= text.length) {
      return false;
    }
    return _wordChar.hasMatch(text[index]);
  }

  static bool _isSpace(String text, int index) {
    if (index < 0 || index >= text.length) {
      return false;
    }
    return text[index].trim().isEmpty;
  }

  /// moveVisual API.
  void moveVisual(BrokenLine line, bool right) {
    final double x = logicalToVisualX(line, logicalIndex);
    final double next = right ? x + 1 : x - 1;
    logicalIndex = visualXToLogical(line, next);
    collapseSelection();
  }

  /// selectionRects API.
  List<Rect> selectionRects(
    BrokenLine line,
    double y,
    double height, {
    int? paragraph,
  }) {
    final ({int from, int to})? span = _selectionSpan(paragraph: paragraph);
    if (span == null) {
      return const <Rect>[];
    }
    return rangeRects(line, y, height, span.from, span.to);
  }

  /// Selection boxes from laid-out glyph X (matches justified ink).
  ///
  /// With [lastOfParagraph], a selection that continues past the end of the
  /// paragraph also covers its paragraph mark: Word shows that as a small
  /// block (about a space wide) after the last glyph, on the left for a
  /// right-to-left paragraph.
  List<Rect> selectionRectsOnLine(
    LaidOutLine line,
    double y,
    double height, {
    int? paragraph,
    bool lastOfParagraph = false,
    bool rtl = false,
  }) {
    final ({int from, int to})? span = _selectionSpan(
      paragraph: paragraph ?? line.paragraphIndex,
    );
    if (span == null) {
      return const <Rect>[];
    }
    return selectionBandOnLine(
      line,
      y,
      height,
      span.from,
      span.to,
      paragraphMark: lastOfParagraph,
      rtl: rtl,
    );
  }

  /// Width of the paragraph-mark block for text of [fontSize] points.
  static double paragraphMarkWidth(double fontSize) =>
      (fontSize * 0.28).clamp(2.5, 12.0).toDouble();

  /// Word-like selection band for `[from, to)` on [line].
  ///
  /// Every piece spans the line's full box ([y], [height]) so runs of
  /// different sizes share one even band, and consecutive lines meet
  /// without gaps. Horizontally it covers the selected glyphs only (never
  /// out to the margin); with [paragraphMark] and a selection that runs
  /// past the line's last character, the paragraph mark is added as a
  /// block of [paragraphMarkWidth] at the visual end of the line.
  static List<Rect> selectionBandOnLine(
    LaidOutLine line,
    double y,
    double height,
    int from,
    int to, {
    bool paragraphMark = false,
    bool rtl = false,
  }) {
    if (from >= to) {
      return const <Rect>[];
    }
    if (line.glyphs.isEmpty) {
      // An empty paragraph: only its mark can be selected.
      if (!paragraphMark || from > 0) {
        return const <Rect>[];
      }
      final double width = paragraphMarkWidth(height / 1.15);
      return <Rect>[
        Rect.fromLTWH(rtl ? line.x - width : line.x, y, width, height),
      ];
    }
    final List<Rect> rects = rangeRectsOnLine(line, y, height, from, to);
    if (!paragraphMark) {
      return rects;
    }
    var lineEnd = 0;
    var left = double.infinity;
    var right = double.negativeInfinity;
    var size = 0.0;
    for (final LaidOutGlyph g in line.glyphs) {
      if (g.logicalEnd > lineEnd) {
        lineEnd = g.logicalEnd;
        size = g.fontSize;
      }
      final double pen = g.x - g.paintDx;
      left = math.min(left, pen);
      right = math.max(right, pen + g.advance);
    }
    if (to <= lineEnd || from > lineEnd) {
      return rects;
    }
    final double width = paragraphMarkWidth(size > 0 ? size : height / 1.15);
    return _mergeAdjacent(<Rect>[
      ...rects,
      Rect.fromLTWH(rtl ? left - width : right, y, width, height),
    ]);
  }

  static List<Rect> _mergeAdjacent(List<Rect> rects) {
    if (rects.length < 2) {
      return rects;
    }
    final List<Rect> sorted = List<Rect>.of(rects)
      ..sort((Rect a, Rect b) => a.left.compareTo(b.left));
    final List<Rect> merged = <Rect>[sorted.first];
    for (final Rect r in sorted.skip(1)) {
      final Rect last = merged.last;
      // Sub-pixel gaps come from kerning/justification rounding; drawn as
      // two translucent rects they would leave a visible seam.
      if (r.left <= last.right + 0.5) {
        merged[merged.length - 1] = Rect.fromLTRB(
          last.left,
          math.min(last.top, r.top),
          math.max(last.right, r.right),
          math.max(last.bottom, r.bottom),
        );
      } else {
        merged.add(r);
      }
    }
    return merged;
  }

  ({int from, int to})? _selectionSpan({int? paragraph}) {
    final int linePara = paragraph ?? paragraphIndex;
    final int aPara = selectionAnchorParagraph;
    final int bPara = paragraphIndex;
    final int aIdx = selectionAnchor;
    final int bIdx = logicalIndex;
    final bool forward = aPara < bPara || (aPara == bPara && aIdx <= bIdx);
    final int startPara = forward ? aPara : bPara;
    final int endPara = forward ? bPara : aPara;
    final int startIdx = forward ? aIdx : bIdx;
    final int endIdx = forward ? bIdx : aIdx;
    if (startPara == endPara && startIdx == endIdx) {
      return null;
    }
    if (linePara < startPara || linePara > endPara) {
      return null;
    }
    if (startPara == endPara) {
      return (from: startIdx, to: endIdx);
    }
    if (linePara == startPara) {
      return (from: startIdx, to: 1 << 20);
    }
    if (linePara == endPara) {
      return (from: 0, to: endIdx);
    }
    return (from: 0, to: 1 << 20);
  }

  /// rangeRects API.
  static List<Rect> rangeRects(
    BrokenLine line,
    double y,
    double height,
    int from,
    int to,
  ) {
    if (from >= to) {
      return const <Rect>[];
    }
    if (line.glyphs.isEmpty) {
      return <Rect>[Rect.fromLTWH(0, y, 8, height)];
    }
    final List<Rect> rects = <Rect>[];
    var x = 0.0;
    double? runStart;
    for (final ShapedGlyph g in line.glyphs) {
      final end =
          g.logicalIndex + (g.sourceLength ?? (g.codePoint > 0xffff ? 2 : 1));
      final bool inside = g.isDiscretionaryHyphen && g.sourceLength == 0
          ? from < g.logicalIndex && g.logicalIndex <= to
          : g.logicalIndex < to && end > from;
      if (inside) {
        runStart ??= x;
      } else if (runStart != null) {
        rects.add(Rect.fromLTWH(runStart, y, x - runStart, height));
        runStart = null;
      }
      x += g.advance;
    }
    if (runStart != null) {
      rects.add(Rect.fromLTWH(runStart, y, x - runStart, height));
    }
    return rects;
  }

  /// Absolute-page selection boxes using [LaidOutGlyph.x].
  static List<Rect> rangeRectsOnLine(
    LaidOutLine line,
    double y,
    double height,
    int from,
    int to,
  ) {
    if (from >= to) {
      return const <Rect>[];
    }
    if (line.glyphs.isEmpty) {
      return <Rect>[Rect.fromLTWH(line.x, y, 8, height)];
    }
    final List<Rect> rects = <Rect>[];
    double? runStart;
    var runEnd = 0.0;
    for (final LaidOutGlyph g in line.glyphs) {
      final bool inside =
          g.glyph.isDiscretionaryHyphen && g.glyph.sourceLength == 0
          ? from < g.glyph.logicalIndex && g.glyph.logicalIndex <= to
          : g.glyph.logicalIndex < to && g.logicalEnd > from;
      // Measure on the pen position: [LaidOutGlyph.x] includes the glyph's
      // paint offset (kerning, mark attachment), which would open gaps and
      // overlaps between neighbouring boxes.
      final double pen = g.x - g.paintDx;
      if (inside) {
        runStart = runStart == null ? pen : math.min(runStart, pen);
        runEnd = math.max(runEnd, pen + g.advance);
      } else if (runStart != null) {
        rects.add(Rect.fromLTRB(runStart, y, runEnd, y + height));
        runStart = null;
        runEnd = 0.0;
      }
    }
    if (runStart != null) {
      rects.add(Rect.fromLTRB(runStart, y, runEnd, y + height));
    }
    return _mergeAdjacent(rects);
  }

  /// caretRect API.
  Rect caretRect(BrokenLine line, double y, double height) {
    final double x = logicalToVisualX(line, logicalIndex);
    return Rect.fromLTWH(x, y, 1.0, height);
  }

  /// Visual X of the insertion point on a laid-out line.
  ///
  /// RTL runs store glyphs in visual order (last logical letter on the
  /// left). The caret after the last typed letter belongs at the left of
  /// that glyph, not at the visual end of the line.
  static double caretX(
    LaidOutLine line,
    int logicalIndex, {
    bool paragraphRtl = false,
    double? contentRight,
  }) {
    if (line.glyphs.isEmpty) {
      if (line.trailingGlyphs.isNotEmpty) {
        double advance = 0;
        for (final glyph in line.trailingGlyphs) {
          if (glyph.glyph.logicalIndex < logicalIndex) {
            advance += glyph.advance;
          }
        }
        if (paragraphRtl || line.trailsLeft) {
          final double right = contentRight ?? (line.x + line.width);
          return right - advance;
        }
        return line.x + advance;
      }
      if (line.emptyCaretOffset != null) return line.x;
      if (paragraphRtl) {
        final double right = contentRight ?? (line.x + line.width);
        return right > line.x ? right : line.x;
      }
      return line.x;
    }
    // A break owns both of its source boundaries, even when an adjacent
    // presentation label ends at the same offset. Check breaks before labels.
    for (final glyph in line.glyphs) {
      if (glyph.glyph.isDiscretionaryHyphen &&
          logicalIndex >= glyph.glyph.logicalIndex &&
          logicalIndex <= glyph.logicalEnd) {
        final after = logicalIndex >= glyph.logicalEnd;
        return after == glyph.glyph.level.isEven
            ? glyph.x + glyph.advance
            : glyph.x;
      }
    }
    for (final glyph in line.glyphs) {
      if (glyph.glyph.isDiscretionaryHyphen ||
          glyph.displayText == null ||
          logicalIndex < glyph.glyph.logicalIndex ||
          logicalIndex > glyph.logicalEnd) {
        continue;
      }
      final group = line.glyphs.where(
        (g) =>
            g.displayText != null &&
            g.glyph.logicalIndex == glyph.glyph.logicalIndex,
      );
      final left = group.map((g) => g.x).reduce(math.min);
      final right = group.map((g) => g.x + g.advance).reduce(math.max);
      // Zero-source labels have one insertion point after their visible ink.
      final after =
          logicalIndex > glyph.glyph.logicalIndex ||
          glyph.logicalEnd == glyph.glyph.logicalIndex;
      return after == glyph.glyph.level.isEven ? right : left;
    }
    for (final LaidOutGlyph glyph in line.glyphs) {
      if (glyph.glyph.logicalIndex != logicalIndex) {
        continue;
      }
      return glyph.glyph.level.isOdd ? glyph.x + glyph.advance : glyph.x;
    }
    LaidOutGlyph? before;
    for (final LaidOutGlyph glyph in line.glyphs) {
      if (glyph.glyph.logicalIndex >= logicalIndex) {
        continue;
      }
      if (before == null ||
          glyph.glyph.logicalIndex > before.glyph.logicalIndex) {
        before = glyph;
      }
    }
    if (before != null) {
      var spaces = 0.0;
      for (final glyph in line.trailingGlyphs) {
        if (glyph.glyph.logicalIndex < logicalIndex) spaces += glyph.advance;
      }
      if (spaces > 0) {
        return line.trailsLeft
            ? line.glyphs.map((glyph) => glyph.x).reduce(math.min) - spaces
            : line.glyphs
                      .map((glyph) => glyph.x + glyph.advance)
                      .reduce(math.max) +
                  spaces;
      }
      return before.glyph.level.isOdd ? before.x : before.x + before.advance;
    }
    if (paragraphRtl) {
      final double right = contentRight ?? (line.x + line.width);
      return right > line.x ? right : line.x;
    }
    return line.x;
  }

  /// Next logical index one visual step on [line], or null at the edge.
  static int? visualNeighbor(
    LaidOutLine line,
    int logicalIndex, {
    required bool toRight,
  }) {
    final List<({double x, int index})> stops = visualStops(line);
    if (stops.isEmpty) {
      return null;
    }
    var at = -1;
    for (int i = 0; i < stops.length; i++) {
      if (stops[i].index == logicalIndex) {
        at = i;
        break;
      }
    }
    if (at >= 0) {
      final int next = toRight ? at + 1 : at - 1;
      if (next < 0 || next >= stops.length) {
        return null;
      }
      return stops[next].index;
    }
    final double x = caretX(line, logicalIndex);
    if (toRight) {
      for (final ({double x, int index}) stop in stops) {
        if (stop.x > x + 0.25) {
          return stop.index;
        }
      }
      return null;
    }
    for (int i = stops.length - 1; i >= 0; i--) {
      if (stops[i].x < x - 0.25) {
        return stops[i].index;
      }
    }
    return null;
  }

  /// Insertion points on [line] in left-to-right visual order.
  static List<({double x, int index})> visualStops(LaidOutLine line) {
    if (line.glyphs.isEmpty) {
      return const <({double x, int index})>[];
    }
    final Set<int> seen = <int>{};
    final List<({double x, int index})> stops = <({double x, int index})>[];
    void add(int index) {
      if (!seen.add(index)) {
        return;
      }
      stops.add((x: caretX(line, index), index: index));
    }

    for (final LaidOutGlyph glyph in line.glyphs) {
      if (glyph.advance <= 0) {
        continue;
      }
      add(glyph.glyph.logicalIndex);
    }
    var end = 0;
    for (final LaidOutGlyph glyph in line.glyphs) {
      final int after = glyph.logicalEnd;
      if (after > end) {
        end = after;
      }
    }
    if (line.trailingGlyphs.isNotEmpty) {
      end = lineEnd(line);
      for (final LaidOutGlyph glyph in line.trailingGlyphs) {
        if (glyph.advance > 0 && glyph.glyph.logicalIndex < end) {
          add(glyph.glyph.logicalIndex);
        }
      }
    }
    add(end);
    stops.sort((({double x, int index}) a, ({double x, int index}) b) {
      final int byX = a.x.compareTo(b.x);
      return byX != 0 ? byX : a.index.compareTo(b.index);
    });
    return stops;
  }

  /// The last insertion point that belongs to [line]. Spaces typed at the end
  /// of a paragraph count, but not the one a wrapped line is broken at: what
  /// follows it is on the next line.
  static int lineEnd(LaidOutLine line) {
    final end = logicalSpan(line).max;
    return math.max(end, line.sourceCaretEnd ?? end);
  }

  /// The insertion point nearest to [x] among the spaces at the end of [line],
  /// or null if [x] is not beyond the text on that side.
  static int? hitTrailingSpace(LaidOutLine line, double x) {
    if (line.trailingGlyphs.isEmpty) return null;
    if (line.glyphs.isNotEmpty) {
      final beyond = line.trailsLeft
          ? line.glyphs.every((glyph) => x < glyph.x)
          : line.glyphs.every((glyph) => x > glyph.x + glyph.advance);
      if (!beyond) return null;
    }
    final end = lineEnd(line);
    var best = line.trailingGlyphs.first.glyph.logicalIndex;
    var distance = double.infinity;
    for (final index in [
      for (final glyph in line.trailingGlyphs)
        if (glyph.glyph.logicalIndex < end) glyph.glyph.logicalIndex,
      end,
    ]) {
      final away = (caretX(line, index) - x).abs();
      if (away < distance) {
        distance = away;
        best = index;
      }
    }
    return best;
  }

  /// Logical index for a click on [line] at page X [x].
  static int hitLogicalIndex(LaidOutLine line, double x) {
    if (hitTrailingSpace(line, x) case final index?) return index;
    if (line.glyphs.isEmpty) return line.emptyCaretOffset ?? 0;
    for (final glyph in line.glyphs) {
      if (glyph.glyph.isDiscretionaryHyphen || glyph.displayText == null) {
        continue;
      }
      final group = line.glyphs.where(
        (g) =>
            g.displayText != null &&
            g.glyph.logicalIndex == glyph.glyph.logicalIndex,
      );
      final left = group.map((g) => g.x).reduce(math.min);
      final right = group.map((g) => g.x + g.advance).reduce(math.max);
      if (x >= left && x <= right) {
        final leftHalf = x <= (left + right) / 2;
        return leftHalf == glyph.glyph.level.isEven
            ? glyph.glyph.logicalIndex
            : glyph.logicalEnd;
      }
    }
    for (final LaidOutGlyph glyph in line.glyphs) {
      if (x < glyph.x || x > glyph.x + glyph.advance) {
        continue;
      }
      final bool leftHalf = x <= glyph.x + glyph.advance / 2;
      if (glyph.glyph.level.isOdd) {
        return leftHalf ? glyph.logicalEnd : glyph.glyph.logicalIndex;
      }
      return leftHalf ? glyph.glyph.logicalIndex : glyph.logicalEnd;
    }
    if (x < line.glyphs.first.x) {
      final LaidOutGlyph first = line.glyphs.first;
      return first.glyph.level.isOdd
          ? first.logicalEnd
          : first.glyph.logicalIndex;
    }
    final LaidOutGlyph last = line.glyphs.last;
    return last.glyph.level.isOdd ? last.glyph.logicalIndex : last.logicalEnd;
  }

  /// Inclusive logical range covered by [line] (min index … end after last).
  static ({int min, int max}) logicalSpan(LaidOutLine line) {
    if (line.glyphs.isEmpty) {
      if (line.trailingGlyphs.isNotEmpty) {
        return (
          min: line.trailingGlyphs.first.glyph.logicalIndex,
          max: line.trailingGlyphs.last.logicalEnd,
        );
      }
      final offset = line.emptyCaretOffset ?? 0;
      return (min: offset, max: offset);
    }
    var min = line.glyphs.first.glyph.logicalIndex;
    var max = line.glyphs.first.logicalEnd;
    for (final LaidOutGlyph glyph in line.glyphs) {
      if (glyph.glyph.logicalIndex < min) {
        min = glyph.glyph.logicalIndex;
      }
      final int end = glyph.logicalEnd;
      if (end > max) {
        max = end;
      }
    }
    return (min: min, max: max);
  }

  /// True when this caret should be painted on [line].
  ///
  /// Uses source offsets so RTL order and trimmed trailing whitespace match.
  bool isOnLine(LaidOutLine line, {required bool lastOfParagraph}) {
    if (line.paragraphIndex != paragraphIndex) {
      return false;
    }
    if (_visualLine case final preferred?) {
      return identical(line, preferred);
    }
    if (line.glyphs.isEmpty) {
      if (line.trailingGlyphs.isNotEmpty) {
        final first = line.trailingGlyphs.first.glyph.logicalIndex;
        final last = math.max(
          line.trailingGlyphs.last.logicalEnd,
          line.sourceCaretEnd ?? 0,
        );
        return logicalIndex >= first && logicalIndex <= last;
      }
      return line.emptyCaretOffset == null
          ? lastOfParagraph
          : line.emptyCaretOffset == logicalIndex;
    }
    final (:int min, :int max) = logicalSpan(line);
    final visibleEnd = lastOfParagraph ? max : max - 1;
    final end = math.max(visibleEnd, line.sourceCaretEnd ?? visibleEnd);
    return logicalIndex >= min && logicalIndex <= end;
  }

  /// Direction hook: true when the insertion point writes RTL.
  bool rtlAtCaret(
    BrokenLine line, {
    bool? paragraphRtl,
    String nearbyText = '',
  }) {
    return resolveRtl(
      line: line,
      logicalIndex: logicalIndex,
      paragraphRtl: paragraphRtl,
      nearbyText: nearbyText,
    );
  }

  /// Same as [rtlAtCaret] using a laid-out Word line (glyph levels).
  bool rtlAtLaidOut(
    LaidOutLine line, {
    bool? paragraphRtl,
    String nearbyText = '',
  }) {
    if (line.glyphs.isNotEmpty) {
      for (final LaidOutGlyph g in line.glyphs) {
        if (g.glyph.logicalIndex == logicalIndex) {
          return g.glyph.level.isOdd;
        }
      }
      if (logicalIndex > 0) {
        for (final LaidOutGlyph g in line.glyphs) {
          if (g.glyph.logicalIndex == logicalIndex - 1) {
            return g.glyph.level.isOdd;
          }
        }
      }
      return line.glyphs.last.glyph.level.isOdd;
    }
    return resolveRtl(
      logicalIndex: logicalIndex,
      paragraphRtl: paragraphRtl,
      nearbyText: nearbyText,
    );
  }

  /// Word-style writing direction at [logicalIndex].
  static bool resolveRtl({
    BrokenLine? line,
    int logicalIndex = 0,
    bool? paragraphRtl,
    String nearbyText = '',
  }) {
    if (line != null && line.glyphs.isNotEmpty) {
      for (final ShapedGlyph g in line.glyphs) {
        if (g.logicalIndex == logicalIndex) {
          return g.level.isOdd;
        }
      }
      if (logicalIndex > 0) {
        for (final ShapedGlyph g in line.glyphs) {
          if (g.logicalIndex == logicalIndex - 1) {
            return g.level.isOdd;
          }
        }
      }
      return line.glyphs.last.level.isOdd;
    }
    final bool? fromText = strongRtlAt(nearbyText, logicalIndex);
    if (fromText != null) {
      return fromText;
    }
    return paragraphRtl ?? false;
  }

  /// First strong character around [index], or `null` when none.
  static bool? strongRtlAt(String text, int index) {
    if (text.isEmpty) {
      return null;
    }
    final int i = index.clamp(0, text.length);
    for (int k = i - 1; k >= 0; k--) {
      final bool? dir = _strongDir(text.codeUnitAt(k));
      if (dir != null) {
        return dir;
      }
    }
    for (int k = i; k < text.length; k++) {
      final bool? dir = _strongDir(text.codeUnitAt(k));
      if (dir != null) {
        return dir;
      }
    }
    return null;
  }

  static bool? _strongDir(int cp) {
    if (OfficeTypeface.isRtlCodePoint(cp)) {
      return true;
    }
    if ((cp >= 0x41 && cp <= 0x5A) ||
        (cp >= 0x61 && cp <= 0x7A) ||
        (cp >= 0x00C0 && cp <= 0x024F)) {
      return false;
    }
    return null;
  }

  /// Device UI language writes RTL (Arabic, Hebrew, …).
  static bool deviceRtl({Locale? locale}) {
    if (locale != null) {
      return _localeWritesRtl(locale);
    }
    final PlatformDispatcher dispatcher = PlatformDispatcher.instance;
    if (_localeWritesRtl(dispatcher.locale)) {
      return true;
    }
    if (!kIsWeb) {
      final String tag = Platform.localeName.toLowerCase().replaceAll('-', '_');
      final String lang = tag.split(RegExp(r'[_.]')).first;
      if (_langWritesRtl(lang)) {
        return true;
      }
    }
    return false;
  }

  static bool _localeWritesRtl(Locale locale) {
    final String script = (locale.scriptCode ?? '').toLowerCase();
    if (script == 'arab' || script == 'hebr') {
      return true;
    }
    return _langWritesRtl(locale.languageCode.toLowerCase());
  }

  static bool _langWritesRtl(String lang) {
    return lang == 'ar' ||
        lang == 'he' ||
        lang == 'fa' ||
        lang == 'ur' ||
        lang == 'yi' ||
        lang == 'ps' ||
        lang == 'iw' ||
        lang == 'ku' ||
        lang == 'sd';
  }

  /// Soft Office-style stem; optional RTL direction flag.
  ///
  /// LTR: thin rounded bar only. RTL: same bar plus a left-pointing
  /// flag at the top, matching Word's writing-direction caret.
  static Path flaggedPath(Rect stem, {required bool rtl}) {
    final double w = stem.width.clamp(0.95, 1.35);
    final Rect bar = Rect.fromCenter(
      center: Offset(stem.center.dx, stem.center.dy),
      width: w,
      height: stem.height,
    );
    final Radius round = Radius.circular(w * 0.55);
    final Path path = Path()..addRRect(RRect.fromRectAndRadius(bar, round));
    if (!rtl) {
      return path;
    }
    final double flagLen = (stem.height * 0.34).clamp(4.5, 7.5);
    final double flagH = flagLen * 0.95;
    final double midX = bar.center.dx;
    final double top = bar.top;
    path
      ..moveTo(midX + w * 0.15, top)
      ..lineTo(midX - flagLen, top + flagH * 0.08)
      ..lineTo(midX + w * 0.05, top + flagH)
      ..close();
    return path;
  }

  /// Soft fill; [rtl] true draws the direction flag.
  ///
  /// Callers should pass writing direction (paragraph / surface / BiDi at
  /// caret). Falls back to [deviceRtl] only when [rtl] is omitted.
  static void paintFlagged(
    Canvas canvas, {
    required Rect stem,
    required Color color,
    bool? rtl,
  }) {
    final bool showFlag = rtl ?? deviceRtl();
    final double alpha = (color.a * 0.78).clamp(0.45, 0.9);
    canvas.drawPath(
      flaggedPath(stem, rtl: showFlag),
      Paint()
        ..color = color.withValues(alpha: alpha)
        ..isAntiAlias = true
        ..style = PaintingStyle.fill,
    );
  }
}
