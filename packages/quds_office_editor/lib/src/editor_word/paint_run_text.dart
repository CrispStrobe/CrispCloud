import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/painting.dart';
import 'package:quds_office_engine/quds_office_engine.dart';

import '../embed/office_host_fonts.dart';
import 'caret_engine.dart';

/// Rebuilds a logical string for Flutter/HarfBuzz painting.
///
/// The layout engine stores glyphs in visual order and may remap Arabic
/// letters to presentation forms. [TextPainter] must receive the original
/// logical letters plus the run's bidi direction, or the line is drawn
/// reversed and unjoined.
abstract final class PaintRunText {
  static const _maxCachedGeometryUnits = 256;
  static final _fitGeometry = Expando<_RunGlyphGeometry>();

  /// fontFallbacks API.
  static const List<String> fontFallbacks = <String>[
    'Noto Naskh Arabic',
    'Noto Sans Arabic',
    'Tajawal',
    'Liberation Sans',
    'Noto Serif Hebrew',
    'Noto Sans Syriac',
    'Office Editorial Signs',
    'DejaVu Sans',
    'Segoe UI',
    'Tahoma',
    'Arial',
  ];

  /// latinFallbacks API.
  static const List<String> latinFallbacks = <String>[
    'Liberation Sans',
    'DejaVu Sans',
    'Noto Emoji',
    'Calibri',
    'Carlito',
    'Liberation Serif',
    'Times New Roman',
    'Noto Serif',
    'DejaVu Serif',
    'Georgia',
    'Noto Sans Coptic',
    'Office Editorial Signs',
    'serif',
  ];

  /// familyFor API.
  static String familyFor({
    required String text,
    String? runFamily,
    String? themeFamily,
  }) {
    final requested = OfficeTypeface.paintFamily(
      text: text,
      runFamily: runFamily,
      themeFamily: themeFamily,
    );
    // Unloaded names otherwise select different system fonts on each OS (or
    // Ahem in tests). Keep the document's requested face in its model, but
    // paint an explicit bundled fallback until the host registers real bytes.
    final rtl = OfficeTypeface.firstRtlCodePoint(text);
    if ((OfficeHostFonts.registeredFamily(requested) != null &&
            (rtl == null || OfficeHostFonts.covers(requested, rtl))) ||
        OfficeHostFonts.hasPlatformFamily(requested)) {
      return OfficeHostFonts.paintFamily(requested);
    }
    final serif = OfficeTypeface.isSerifFamily(requested);
    return (rtl == null
            ? null
            : OfficeTypeface.scriptFamily(rtl, serif: serif)) ??
        (serif ? 'Liberation Serif' : 'Liberation Sans');
  }

  /// fallbacksFor API.
  static List<String> fallbacksFor(String text, {String? runFamily}) {
    final rtl = OfficeTypeface.firstRtlCodePoint(text);
    final script = rtl == null ? null : OfficeTypeface.scriptFamily(rtl);
    final List<String> base = script == null
        ? latinFallbacks
        : script == fontFallbacks.first
        ? fontFallbacks
        : <String>[script, ...fontFallbacks.where((f) => f != script)];
    if (runFamily == null || runFamily.isEmpty) {
      return base;
    }
    return <String>[
      runFamily,
      ...base.where((String family) => family != runFamily),
    ];
  }

  /// isRtlLevel API.
  static bool isRtlLevel(int level) => level.isOdd;

  /// looksRtl API.
  static bool looksRtl(String text) => OfficeTypeface.isRtlText(text);

  /// directionFor API.
  static TextDirection directionFor({
    required int bidiLevel,
    String text = '',
  }) {
    if (isRtlLevel(bidiLevel) || looksRtl(text)) {
      return TextDirection.rtl;
    }
    return TextDirection.ltr;
  }

  /// Smallest logical substring containing the selected grapheme clusters.
  ///
  /// Offsets use UTF-16, but a slice never cuts a surrogate pair, combining
  /// sequence, flag or emoji ZWJ sequence. Paint runs use [runText] instead:
  /// their style ownership must not expand into a differently styled mark.
  static String logicalSlice(String paragraph, Iterable<int> logicalIndices) {
    if (paragraph.isEmpty) {
      return '';
    }
    var start = paragraph.length;
    var end = 0;
    for (final int i in logicalIndices) {
      if (i < 0 || i >= paragraph.length) {
        continue;
      }
      if (i < start) {
        start = i;
      }
      end = math.max(end, i + 1);
    }
    if (start >= end) {
      return '';
    }
    for (final cluster in GraphemeClusters.segment(paragraph)) {
      if (cluster.start <= start && start < cluster.end) {
        start = cluster.start;
      }
      if (cluster.start < end && end <= cluster.end) {
        return paragraph.substring(start, cluster.end);
      }
    }
    return paragraph.substring(start, end);
  }

  /// Justified lines paint each word at [LaidOutGlyph.x]; caret/hit must too.
  static bool splitsWordsForPaint(LaidOutLine line) {
    return (line.justification == WmlJustification.justify ||
            line.justification == WmlJustification.distributed) &&
        line.justificationRatio != 0;
  }

  static bool _isTab(LaidOutGlyph glyph) => glyph.glyph.codePoint == 0x09;

  /// samePaintRun API.
  static bool samePaintRun(LaidOutGlyph a, LaidOutGlyph b) {
    if (_isTab(a) ||
        _isTab(b) ||
        a.glyph.isDiscretionaryHyphen ||
        b.glyph.isDiscretionaryHyphen) {
      return false;
    }
    if (a.displayText != b.displayText ||
        (a.displayText != null &&
            (a.glyph.logicalIndex != b.glyph.logicalIndex ||
                a.sourceEnd != b.sourceEnd))) {
      return false;
    }
    return a.color == b.color &&
        a.fontSize == b.fontSize &&
        a.bold == b.bold &&
        a.italic == b.italic &&
        a.kerning == b.kerning &&
        a.strike == b.strike &&
        a.underline == b.underline &&
        a.highlight == b.highlight &&
        a.fontFamily == b.fontFamily &&
        a.vertAlign == b.vertAlign &&
        a.positionHalfPoints == b.positionHalfPoints &&
        listEquals(a.commentIds, b.commentIds) &&
        // Equal parity does not imply one logical run: nested embeddings can
        // share a direction while referring to disjoint source intervals.
        a.glyph.level == b.glyph.level;
  }

  /// Runs painted as a single [TextPainter] (word-split when justified).
  static Iterable<List<LaidOutGlyph>> paintSegments(LaidOutLine line) sync* {
    var start = 0;
    final bool splitWords = splitsWordsForPaint(line);
    while (start < line.glyphs.length) {
      final LaidOutGlyph first = line.glyphs[start];
      var end = start + 1;
      while (end < line.glyphs.length &&
          samePaintRun(first, line.glyphs[end])) {
        end++;
      }
      if (!splitWords) {
        yield line.glyphs.sublist(start, end);
        start = end;
        continue;
      }
      var i = start;
      while (i < end) {
        if (line.glyphs[i].glyph.isSpace) {
          yield <LaidOutGlyph>[line.glyphs[i]];
          i++;
          continue;
        }
        var j = i + 1;
        while (j < end && !line.glyphs[j].glyph.isSpace) {
          j++;
        }
        yield line.glyphs.sublist(i, j);
        i = j;
      }
      start = end;
    }
  }

  /// Measures each paint run and places it after the previous one.
  ///
  /// Run origins stay sequential (so mixed styles never overlap). Within a
  /// run, each glyph box comes from [TextPainter] selection boxes / caret
  /// offsets so the caret lands on real ink edges, not proportional shares.
  static void fitLine(
    LaidOutLine line,
    String paragraph, {
    String? themeFamily,
    // If supplied, returns an already laid-out painter owned by the caller.
    TextPainter Function(String text, LaidOutGlyph first)? reusePainter,
    // Enable only when a borrowed painter keeps the same layout for its
    // lifetime. Selection positions then depend only on the source offset.
    bool reusePainterGeometry = false,
  }) {
    // Fitted lines already use the host shaper's advances at the cell scale.
    if (line.glyphs.isEmpty || line.horizontalScale != 1) {
      return;
    }
    final double origin = line.x;
    final double previousWidth = line.width;
    var x = line.x;
    var start = 0;
    while (start < line.glyphs.length) {
      final LaidOutGlyph first = line.glyphs[start];
      var end = start + 1;
      while (end < line.glyphs.length &&
          samePaintRun(first, line.glyphs[end])) {
        end++;
      }
      final List<LaidOutGlyph> run = line.glyphs.sublist(start, end);
      final String text = runText(paragraph, run);
      if (text.isEmpty || run.every(_isTab)) {
        for (final LaidOutGlyph glyph in run) {
          glyph.x = x + glyph.paintDx;
          x += glyph.advance;
        }
        start = end;
        continue;
      }
      final cached = reusePainter?.call(text, first);
      final painter =
          cached ??
          painterFor(text: text, first: first, themeFamily: themeFamily);
      try {
        if (cached == null) painter.layout();
        final geometry =
            cached != null &&
                reusePainterGeometry &&
                text.length <= _maxCachedGeometryUnits
            ? _fitGeometry[cached] ??= _RunGlyphGeometry(text.length + 1)
            : null;
        _placeRun(run, painter, text, paragraph, x, geometry);
        x += painter.width;
      } finally {
        if (cached == null) painter.dispose();
      }
      start = end;
    }
    line.width = (x - line.x).clamp(0, double.infinity);
    _realignAfterFit(line, origin, previousWidth);
    line.applyJustification(targetWidth: previousWidth);
  }

  static void _realignAfterFit(
    LaidOutLine line,
    double origin,
    double previousWidth,
  ) {
    final double dx = switch (line.justification) {
      WmlJustification.right =>
        (origin + previousWidth) - (line.x + line.width),
      WmlJustification.center => (previousWidth - line.width) / 2,
      WmlJustification.left ||
      WmlJustification.justify ||
      WmlJustification.distributed => 0,
    };
    if (dx == 0) {
      return;
    }
    line.x += dx;
    for (final LaidOutGlyph glyph in line.glyphs) {
      glyph.x += dx;
    }
  }

  /// Creates an unlaid-out painter owned by the caller.
  ///
  /// Call [TextPainter.dispose] after measuring, painting or hit testing.
  static TextPainter painterFor({
    required String text,
    required LaidOutGlyph first,
    String? themeFamily,
    Color? color,
    TextDecoration? decoration,
    TextDecorationStyle? decorationStyle,
    double? decorationThickness,
    Paint? foreground,
  }) {
    return TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: first.fontSize,
          fontFamily: familyFor(
            text: text,
            runFamily: first.fontFamily,
            themeFamily: themeFamily,
          ),
          fontFamilyFallback: fallbacksFor(text, runFamily: first.fontFamily),
          fontWeight: first.bold ? FontWeight.bold : FontWeight.normal,
          fontStyle: first.italic ? FontStyle.italic : FontStyle.normal,
          fontFeatures: first.kerning
              ? null
              : const [ui.FontFeature.disable('kern')],
          color: foreground == null ? color : null,
          foreground: foreground,
          decoration: decoration,
          decorationStyle: decorationStyle,
          decorationThickness: decorationThickness,
          height: 1.0,
        ),
      ),
      textDirection: directionFor(bidiLevel: first.glyph.level, text: text),
      maxLines: 1,
    );
  }

  /// Keep native font underline metrics, with gaps around descender ink.
  /// Glyphs themselves are painted exactly once, preserving their antialiasing.
  static void paintUnderlined(
    Canvas canvas,
    Offset offset, {
    required TextPainter decorated,
    required String text,
    required LaidOutGlyph first,
    String? themeFamily,
    Color? color,
  }) {
    final plain = painterFor(
      text: text,
      first: first,
      themeFamily: themeFamily,
      color: color,
    );
    try {
      plain.layout();
      final baseline = plain.computeDistanceToActualBaseline(
        TextBaseline.alphabetic,
      );
      final band = Rect.fromLTRB(
        offset.dx - first.fontSize,
        offset.dy + baseline,
        offset.dx + decorated.width + first.fontSize,
        offset.dy + decorated.height + first.fontSize,
      );
      canvas.save();
      try {
        canvas.clipRect(band);
        canvas.saveLayer(band, Paint());
        try {
          decorated.paint(canvas, offset);
          for (final style in [PaintingStyle.fill, PaintingStyle.stroke]) {
            final mask = painterFor(
              text: text,
              first: first,
              themeFamily: themeFamily,
              foreground: Paint()
                ..blendMode = BlendMode.clear
                ..style = style
                ..strokeWidth = first.fontSize * 0.04,
            );
            try {
              mask.layout();
              mask.paint(canvas, offset);
            } finally {
              mask.dispose();
            }
          }
        } finally {
          canvas.restore();
        }
      } finally {
        canvas.restore();
      }
      plain.paint(canvas, offset);
    } finally {
      plain.dispose();
    }
  }

  static final Map<String, double> _advanceCache = <String, double>{};
  static int _advanceFontRevision = -1;

  /// Forgets measured widths, e.g. after new fonts finish loading.
  static void clearAdvanceCache() => _advanceCache.clear();

  /// Width of one [codePoint] painted in [props] at [sizePoints], using the
  /// same font selection as [painterFor]. This scalar fallback cannot include
  /// kerning or contextual shaping; pre-wrap measurement should shape runs.
  static double advanceOf(
    int codePoint,
    double sizePoints,
    WmlRunProps props, {
    String? themeFamily,
  }) {
    // A family requested before its bytes finish loading was measured with a
    // fallback. Never reuse those widths once registration changes resolution.
    if (_advanceFontRevision != OfficeHostFonts.registrationRevision) {
      _advanceCache.clear();
      _advanceFontRevision = OfficeHostFonts.registrationRevision;
    }
    final String text = String.fromCharCode(codePoint);
    final String runFamily = OfficeTypeface.familyForRun(props, codePoint);
    final String key =
        '$runFamily|$themeFamily|$sizePoints|${props.bold}|${props.italic}|'
        '$codePoint';
    final double? cached = _advanceCache[key];
    if (cached != null) {
      return cached;
    }
    final TextPainter painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: sizePoints,
          fontFamily: familyFor(
            text: text,
            runFamily: runFamily,
            themeFamily: themeFamily,
          ),
          fontFamilyFallback: fallbacksFor(text, runFamily: runFamily),
          fontWeight: props.bold ? FontWeight.bold : FontWeight.normal,
          fontStyle: props.italic ? FontStyle.italic : FontStyle.normal,
          height: 1.0,
        ),
      ),
      textDirection: looksRtl(text) ? TextDirection.rtl : TextDirection.ltr,
      maxLines: 1,
    );
    final double width;
    try {
      painter.layout();
      width = painter.width;
    } finally {
      painter.dispose();
    }
    if (_advanceCache.length >= 20000) {
      _advanceCache.clear();
    }
    _advanceCache[key] = width;
    return width;
  }

  /// runText API.
  static String runText(String paragraph, List<LaidOutGlyph> run) {
    // A selected break paints a hyphen while retaining its source ownership:
    // automatic breaks own no text; manual breaks own U+00AD, not '-'.
    // These glyphs form individual paint runs (see samePaintRun).
    if (run.isNotEmpty && run.first.glyph.isDiscretionaryHyphen) {
      return String.fromCharCode(run.first.glyph.codePoint);
    }
    if (run.isNotEmpty && run.first.displayText != null) {
      return run.first.displayText!;
    }
    if (paragraph.isEmpty || run.isEmpty) {
      return '';
    }
    final contiguousEnd = _contiguousEnd(paragraph, run);
    if (contiguousEnd != null) {
      return paragraph.substring(run.first.glyph.logicalIndex, contiguousEnd);
    }
    final List<int> indices = <int>[
      for (final LaidOutGlyph glyph in run)
        if (glyph.glyph.logicalIndex >= 0 &&
            glyph.glyph.logicalIndex < paragraph.length)
          _scalarStart(paragraph, glyph.glyph.logicalIndex),
    ]..sort();
    if (indices.isEmpty) {
      return '';
    }
    final start = indices.first;
    final end = indices.last + _utf16Len(paragraph, indices.last);
    // The breaker omits invisible format controls and unselected soft
    // hyphens. Preserve those gaps regardless of length: they affect shaping
    // and their UTF-16 offsets still belong to this logical source span.
    // Any omitted visible scalar instead belongs to another run; do not
    // borrow it merely because the gap is short.
    var next = start;
    var hasOnlyInvisibleGaps = true;
    for (final index in indices) {
      while (next < index) {
        final codePoint = paragraph.codeUnitAt(next);
        if (codePoint != 0x00ad && !Uax9Bidi.isInvisibleFormat(codePoint)) {
          hasOnlyInvisibleGaps = false;
          break;
        }
        next++;
      }
      if (!hasOnlyInvisibleGaps) break;
      next = math.max(next, index + _utf16Len(paragraph, index));
    }
    // Every authored mark has its own source glyph. Extending past the final
    // scalar would draw a following, differently styled mark a second time.
    if (hasOnlyInvisibleGaps) {
      return paragraph.substring(start, end.clamp(0, paragraph.length));
    }
    final StringBuffer buffer = StringBuffer();
    var last = -1;
    for (final int i in indices) {
      if (i == last) {
        continue;
      }
      buffer.write(paragraph.substring(i, i + _utf16Len(paragraph, i)));
      last = i;
    }
    return buffer.toString();
  }

  // Most LTR runs own consecutive source scalars in paint order. Runs
  // containing gaps, reordering or unusual indices use the general path.
  static int? _contiguousEnd(String paragraph, List<LaidOutGlyph> run) {
    var end = run.first.glyph.logicalIndex;
    if (end < 0 ||
        end >= paragraph.length ||
        _scalarStart(paragraph, end) != end) {
      return null;
    }
    for (final glyph in run) {
      if (glyph.glyph.logicalIndex != end || end >= paragraph.length) {
        return null;
      }
      end += _utf16Len(paragraph, end);
    }
    return end;
  }

  /// Page X where [painter] should be painted for [run].
  static double runPaintOrigin(
    List<LaidOutGlyph> run,
    TextPainter painter,
    String text,
    String paragraph, {
    double horizontalScale = 1,
  }) {
    if (run.isEmpty) {
      return 0;
    }
    final LaidOutGlyph first = run.first;
    if (text.isEmpty) {
      return first.x;
    }
    final int base = _runTextBase(paragraph, run, text);
    final int offset = first.displayText != null
        ? first.displayOffset
        : (first.glyph.logicalIndex - base).clamp(0, text.length);
    final int extent = math.min(text.length, offset + _utf16Len(text, offset));
    final List<ui.TextBox> boxes = extent > offset
        ? painter.getBoxesForSelection(
            TextSelection(baseOffset: offset, extentOffset: extent),
          )
        : const <ui.TextBox>[];
    if (boxes.isNotEmpty) {
      var left = boxes.first.left;
      for (final ui.TextBox box in boxes) {
        left = math.min(left, box.left);
      }
      return first.x - left * horizontalScale;
    }
    // A mark has no box of its own; take its left edge as [_placeRun] does. At
    // the end of right-to-left text that is not where its caret stands.
    final double left = math.min(
      caretDx(painter, offset),
      caretDx(painter, extent),
    );
    return first.x - left * horizontalScale;
  }

  static void _placeRun(
    List<LaidOutGlyph> run,
    TextPainter painter,
    String text,
    String paragraph,
    double originX,
    _RunGlyphGeometry? geometry,
  ) {
    final double width = painter.width;
    if (text.isEmpty || width <= 0) {
      _placeRunProportional(run, width, originX);
      return;
    }
    final int base = _runTextBase(paragraph, run, text);
    for (final LaidOutGlyph glyph in run) {
      final int li = glyph.glyph.logicalIndex;
      final int offset = glyph.displayText != null
          ? glyph.displayOffset
          : (li - base).clamp(0, text.length);
      final int extent = math.min(
        text.length,
        offset + _utf16Len(text, offset),
      );
      final (left, advance) =
          geometry?.at(painter, offset, extent) ??
          _glyphFitGeometry(painter, offset, extent);
      glyph.x = originX + left;
      glyph.advance = advance;
    }
  }

  static (double, double) _glyphFitGeometry(
    TextPainter painter,
    int start,
    int end,
  ) {
    if (end > start) {
      final boxes = painter.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: end),
      );
      if (boxes.isNotEmpty) {
        var left = boxes.first.left;
        var right = boxes.first.right;
        for (var i = 1; i < boxes.length; i++) {
          final box = boxes[i];
          left = math.min(left, box.left);
          right = math.max(right, box.right);
        }
        return (left, math.max(0, right - left));
      }
    }
    final x0 = caretDx(painter, start);
    final x1 = caretDx(painter, end);
    return (math.min(x0, x1), (x0 - x1).abs());
  }

  static void _placeRunProportional(
    List<LaidOutGlyph> run,
    double width,
    double originX,
  ) {
    var weight = 0.0;
    for (final LaidOutGlyph glyph in run) {
      weight += glyph.glyph.advance;
    }
    if (weight <= 0) {
      weight = run.length.toDouble();
    }
    var x = originX;
    for (int i = 0; i < run.length; i++) {
      final LaidOutGlyph glyph = run[i];
      final double share = i == run.length - 1
          ? originX + width - x
          : width * (glyph.glyph.advance / weight);
      glyph.x = x + glyph.paintDx;
      glyph.advance = share.clamp(0, width);
      x += glyph.advance;
    }
  }

  static int _runTextBase(
    String paragraph,
    List<LaidOutGlyph> run,
    String text,
  ) {
    if (paragraph.isEmpty || run.isEmpty || text.isEmpty) {
      return 0;
    }
    if (run.first.glyph.isDiscretionaryHyphen) {
      return run.first.glyph.logicalIndex;
    }
    var min = run.first.glyph.logicalIndex;
    for (final LaidOutGlyph glyph in run) {
      if (glyph.glyph.logicalIndex < min) {
        min = glyph.glyph.logicalIndex;
      }
    }
    if (min >= 0 && min < paragraph.length && paragraph.startsWith(text, min)) {
      return min;
    }
    final int at = paragraph.indexOf(text);
    return at >= 0 ? at : min;
  }

  static int _utf16Len(String text, int offset) {
    if (offset < 0 || offset >= text.length) {
      return 0;
    }
    final int cu = text.codeUnitAt(offset);
    if (cu >= 0xD800 &&
        cu <= 0xDBFF &&
        offset + 1 < text.length &&
        _isLowSurrogate(text.codeUnitAt(offset + 1))) {
      return 2;
    }
    return 1;
  }

  static int _scalarStart(String text, int offset) {
    if (offset > 0 && _isLowSurrogate(text.codeUnitAt(offset))) {
      final previous = text.codeUnitAt(offset - 1);
      if (previous >= 0xD800 && previous <= 0xDBFF) return offset - 1;
    }
    return offset;
  }

  static bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

  /// Page X of the insertion point using the same [TextPainter] as ink.
  static double caretXOnLine(
    LaidOutLine line,
    int logicalIndex, {
    required String paragraph,
    String? themeFamily,
    bool paragraphRtl = false,
    double? contentRight,
  }) {
    if (line.glyphs.isEmpty) {
      return CaretEngine.caretX(
        line,
        logicalIndex,
        paragraphRtl: paragraphRtl,
        contentRight: contentRight,
      );
    }
    final double? fromPainter = _caretXFromPainters(
      line,
      logicalIndex,
      paragraph: paragraph,
      themeFamily: themeFamily,
    );
    if (fromPainter != null) {
      return fromPainter;
    }
    return CaretEngine.caretX(
      line,
      logicalIndex,
      paragraphRtl: paragraphRtl,
      contentRight: contentRight,
    );
  }

  static double? _caretXFromPainters(
    LaidOutLine line,
    int logicalIndex, {
    required String paragraph,
    String? themeFamily,
  }) {
    // A discretionary break owns its boundary before any adjacent label,
    // including callers that construct glyphs without displayText metadata.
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
    final List<List<LaidOutGlyph>> segments = paintSegments(
      line,
    ).toList(growable: false);
    for (int s = 0; s < segments.length; s++) {
      final List<LaidOutGlyph> run = segments[s];
      final LaidOutGlyph first = run.first;
      final (:int min, :int max) = _runSpan(run);
      final bool lastRun = s == segments.length - 1;
      final bool emptyDisplay = first.displayText != null && min == max;
      final bool inRun =
          logicalIndex >= min &&
          (logicalIndex < max ||
              (logicalIndex == max && (lastRun || emptyDisplay)));
      if (!inRun) {
        continue;
      }
      if (logicalIndex == max && !lastRun && !emptyDisplay) {
        continue;
      }
      if (run.length == 1 && first.glyph.isSpace) {
        return logicalIndex <= first.glyph.logicalIndex
            ? first.x
            : first.x + first.advance;
      }
      final String text = runText(paragraph, run);
      if (text.isEmpty) {
        continue;
      }
      final TextPainter painter = painterFor(
        text: text,
        first: first,
        themeFamily: themeFamily,
      );
      try {
        painter.layout();
        final int base = _runTextBase(paragraph, run, text);
        final int offset = first.displayText != null
            ? (logicalIndex <= min && !emptyDisplay ? 0 : text.length)
            : (logicalIndex - base).clamp(0, text.length);
        final scale = line.horizontalScale;
        final double origin = runPaintOrigin(
          run,
          painter,
          text,
          paragraph,
          horizontalScale: scale,
        );
        return origin + caretDx(painter, offset) * scale;
      } finally {
        painter.dispose();
      }
    }
    return null;
  }

  /// Logical index for a click using shaped run painters.
  static int hitLogicalIndexOnLine(
    LaidOutLine line,
    double x, {
    required String paragraph,
    String? themeFamily,
  }) {
    if (line.glyphs.isEmpty) return CaretEngine.hitLogicalIndex(line, x);
    if (CaretEngine.hitTrailingSpace(line, x) case final index?) return index;
    int? bestIndex;
    var bestDist = double.infinity;
    for (final List<LaidOutGlyph> run in paintSegments(line)) {
      final LaidOutGlyph first = run.first;
      if (run.length == 1 && first.glyph.isSpace) {
        final double left = first.x;
        final double right = first.x + first.advance;
        if (x >= left && x <= right) {
          return x <= left + first.advance / 2
              ? first.glyph.logicalIndex
              : first.glyph.logicalIndex + 1;
        }
        final double dist = x < left ? left - x : x - right;
        if (dist < bestDist) {
          bestDist = dist;
          bestIndex = null;
        }
        continue;
      }
      final String text = runText(paragraph, run);
      if (text.isEmpty) {
        continue;
      }
      final TextPainter painter = painterFor(
        text: text,
        first: first,
        themeFamily: themeFamily,
      );
      try {
        painter.layout();
        final scale = line.horizontalScale;
        final double left = runPaintOrigin(
          run,
          painter,
          text,
          paragraph,
          horizontalScale: scale,
        );
        final double right = left + painter.width * scale;
        final bool contains = x >= left && x <= right;
        final double dist = contains ? 0 : (x < left ? left - x : x - right);
        if (!contains && dist >= bestDist) continue;
        final int index;
        if (first.glyph.isDiscretionaryHyphen || first.displayText != null) {
          index = _displayHit(first, x <= (left + right) / 2);
        } else {
          final double localX = ((x - left) / scale).clamp(0.0, painter.width);
          final int local = hitIndex(painter, Offset(localX, 0), text.length);
          final int base = _runTextBase(paragraph, run, text);
          index = (base + local).clamp(0, paragraph.length);
        }
        if (contains) return index;
        bestDist = dist;
        bestIndex = index;
      } finally {
        painter.dispose();
      }
    }
    return bestIndex ?? CaretEngine.hitLogicalIndex(line, x);
  }

  static ({int min, int max}) _runSpan(List<LaidOutGlyph> run) {
    var min = run.first.glyph.logicalIndex;
    var max = run.first.logicalEnd;
    for (final LaidOutGlyph glyph in run) {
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

  static int _displayHit(LaidOutGlyph glyph, bool leftHalf) =>
      leftHalf == glyph.glyph.level.isEven
      ? glyph.glyph.logicalIndex
      : glyph.logicalEnd;

  /// Creates a plain painter owned by the caller; dispose it after use.
  static TextPainter plain({
    required String text,
    required double fontSize,
    required Color color,
    String? themeFamily,
    int? maxLines = 1,
    TextAlign? align,
    bool? rtl,
    bool bold = false,
    double height = 1.0,
  }) {
    final bool useRtl = rtl ?? looksRtl(text);
    return TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: fontSize,
          height: height,
          fontWeight: bold ? FontWeight.bold : FontWeight.normal,
          fontFamily: familyFor(text: text, themeFamily: themeFamily),
          fontFamilyFallback: fallbacksFor(text),
          color: color,
        ),
      ),
      textDirection: useRtl ? TextDirection.rtl : TextDirection.ltr,
      textAlign: align ?? (useRtl ? TextAlign.right : TextAlign.left),
      maxLines: maxLines,
    );
  }

  /// hitIndex API.
  static int hitIndex(TextPainter painter, Offset local, int textLength) {
    if (textLength <= 0) {
      return 0;
    }
    return painter.getPositionForOffset(local).offset.clamp(0, textLength);
  }

  /// caretDx API.
  static double caretDx(TextPainter painter, int index) {
    return painter.getOffsetForCaret(TextPosition(offset: index), Rect.zero).dx;
  }
}

/// Positions relative to one laid-out painter, independent of the line origin.
final class _RunGlyphGeometry {
  _RunGlyphGeometry(int offsets)
    : _positions = Float64List(offsets * 2),
      _measured = Uint8List(offsets);

  final Float64List _positions;
  final Uint8List _measured;

  (double, double) at(TextPainter painter, int start, int end) {
    if (start < 0 || start >= _measured.length) {
      return PaintRunText._glyphFitGeometry(painter, start, end);
    }
    final slot = start * 2;
    if (_measured[start] == 0) {
      final (left, advance) = PaintRunText._glyphFitGeometry(
        painter,
        start,
        end,
      );
      _positions[slot] = left;
      _positions[slot + 1] = advance;
      _measured[start] = 1;
    }
    return (_positions[slot], _positions[slot + 1]);
  }
}

/// Flutter's closest decoration for Word's underline styles.
TextDecorationStyle underlineStyleFor(WmlUnderline underline) =>
    switch (underline) {
      WmlUnderline.double => TextDecorationStyle.double,
      WmlUnderline.dotted ||
      WmlUnderline.dottedHeavy => TextDecorationStyle.dotted,
      WmlUnderline.wavy ||
      WmlUnderline.wavyHeavy ||
      WmlUnderline.wavyDouble => TextDecorationStyle.wavy,
      WmlUnderline.dash ||
      WmlUnderline.dashedHeavy ||
      WmlUnderline.dashLong ||
      WmlUnderline.dashLongHeavy ||
      WmlUnderline.dotDash ||
      WmlUnderline.dashDotHeavy ||
      WmlUnderline.dotDotDash ||
      WmlUnderline.dashDotDotHeavy => TextDecorationStyle.dashed,
      _ => TextDecorationStyle.solid,
    };
