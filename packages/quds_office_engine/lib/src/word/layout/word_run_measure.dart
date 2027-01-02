part of 'word_layout.dart';

/// Advance of a shaped source cluster, in points, over UTF-16 [start]..[end].
///
/// A measurement covers its input consecutively with nonnegative, finite
/// advances, one extended source grapheme per range. A host that cannot assign
/// individual grapheme advances for a multi-grapheme ligature must decline the
/// run. The line breaker retains its existing source-grapheme break policy.
class WordMeasuredCluster {
  const WordMeasuredCluster({
    required this.start,
    required this.end,
    required this.advance,
  });

  final int start;
  final int end;
  final double advance;
}

/// Measures original logical text in one font/style and bidi embedding level.
///
/// Hosts implement this in their painting layer; the engine has no Flutter or
/// native dependency. [sizePoints] already includes superscript/small-cap scale.
/// Return null to retain the scalar fallback. Metrics describe the whole input
/// context: a line break inside a word may require separate shaping in a more
/// complete backend. This callback does not supply exportable glyph outlines.
typedef WordRunMeasure =
    List<WordMeasuredCluster>? Function(
      String text,
      double sizePoints,
      WmlRunProps props,
      int bidiLevel,
    );

int _sourceCodePoint(String text, int offset) {
  final first = text.codeUnitAt(offset);
  if (first >= 0xd800 && first <= 0xdbff && offset + 1 < text.length) {
    final second = text.codeUnitAt(offset + 1);
    if (second >= 0xdc00 && second <= 0xdfff) {
      return 0x10000 + ((first - 0xd800) << 10) + second - 0xdc00;
    }
  }
  return first;
}

// Validate the complete result before replacing any fallback advances. A host
// returning a partial range or NaN must not corrupt line widths/pagination.
List<double>? _clusterAdvances(
  String text,
  List<WordMeasuredCluster>? measured,
  List<ShapedGlyph> glyphs,
  int glyphStart,
  int glyphEnd, {
  required bool isLabel,
}) {
  if (measured == null || measured.isEmpty || measured.length > text.length) {
    return null;
  }
  final boundaries = GraphemeClusters.endOffsets(text).iterator;
  final advances = List<double>.filled(glyphEnd - glyphStart, 0);
  final sourceStart = glyphs[glyphStart].logicalIndex;
  var glyphIndex = glyphStart;
  var offset = 0;
  var end = 0;
  var total = 0.0;
  for (final cluster in measured) {
    if (cluster.start != end ||
        cluster.end <= cluster.start ||
        cluster.end > text.length ||
        !boundaries.moveNext() ||
        cluster.end != boundaries.current ||
        !cluster.advance.isFinite ||
        cluster.advance < 0 ||
        (cluster.advance != 0 &&
            cluster.end == cluster.start + 1 &&
            text.codeUnitAt(cluster.start) == 0x00ad)) {
      return null;
    }
    total += cluster.advance;
    end = cluster.end;
    // The next cluster starts at the preceding cluster's end. This skips
    // continuations while leaving their advances at zero.
    while (glyphIndex < glyphEnd && offset < cluster.start) {
      glyphIndex++;
      if (glyphIndex == glyphEnd) break;
      // A synthesized label's glyphs share one authored source offset.
      offset = isLabel
          ? offset + (glyphs[glyphIndex - 1].codePoint > 0xffff ? 2 : 1)
          : glyphs[glyphIndex].logicalIndex - sourceStart;
    }
    if (glyphIndex == glyphEnd || offset >= end) {
      // Invisible formatting can have no glyph, but must not own an advance.
      if (cluster.advance != 0) return null;
    } else {
      advances[glyphIndex - glyphStart] = cluster.advance;
    }
  }
  return end == text.length && total.isFinite ? advances : null;
}

ShapedGlyph _withMeasuredAdvance(ShapedGlyph glyph, double advance) =>
    ShapedGlyph(
      codePoint: glyph.codePoint,
      glyphId: glyph.glyphId,
      advance: advance,
      logicalIndex: glyph.logicalIndex,
      level: glyph.level,
      isSpace: glyph.isSpace,
      paintDx: glyph.paintDx,
      paintDy: glyph.paintDy,
      isDiscretionaryHyphen: glyph.isDiscretionaryHyphen,
      sourceLength: glyph.sourceLength,
    );

/// Source formatting ranges for one paragraph layout. Lookups use the same
/// UTF-16 offsets as editing, including the last run's formatting at the end.
class _LayoutRunIndex {
  _LayoutRunIndex(WmlParagraph paragraph) {
    var offset = 0;
    for (final inline in paragraph.inlines.whereType<WmlRun>()) {
      if (inline.paragraphAnchoredPicture != null) continue;
      if (inline.noteRefId case final id? when !inline.noteRefEndnote) {
        (_noteReferences ??= []).add((offset, id));
      }
      offset += inline.text.length;
      _ends.add(offset);
      _runs.add(inline);
      _lastLink = inline.hyperlink ?? _lastLink;
    }
  }

  List<(int, int)>? _noteReferences;
  final _ends = <int>[];
  final _runs = <WmlRun>[];
  final _commentKeys = <WmlRun, String>{};
  WmlHyperlink? _lastLink;
  late final _fallback = WmlRunProps();
  var _lastIndex = 0;

  WmlRun? at(int offset) {
    if (_runs.isEmpty) return null;
    if (offset >= _ends.last) return _runs.last;
    final current = _lastIndex;
    if (offset < _ends[current] &&
        (current == 0 || offset >= _ends[current - 1])) {
      return _runs[current];
    }
    var low = 0;
    var high = _ends.length - 1;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (offset < _ends[mid]) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }
    _lastIndex = low;
    return _runs[low];
  }

  WmlRunProps propsAt(int offset) => at(offset)?.properties ?? _fallback;

  List<int> hyphenationOffsets(
    String text,
    String? fallbackLanguage, {
    int sourceOffset = 0,
  }) {
    final language =
        _runs.firstOrNull?.properties.proofingLanguage ?? fallbackLanguage;
    // In a uniform paragraph, every word has one language. Only mixed runs
    // need to resolve source offsets and reject words crossing a boundary.
    final mixed = _runs.any(
      (run) =>
          (run.properties.proofingLanguage ?? fallbackLanguage) != language,
    );
    return OfficeHyphenator.breakOffsets(
      text,
      language: mixed ? fallbackLanguage : language,
      languageAt: mixed
          ? (offset) =>
                propsAt(offset + sourceOffset).proofingLanguage ??
                fallbackLanguage
          : null,
      // Word can use a later German syllable boundary beside an authored one.
      allowGermanSoftHyphenAlternatives: true,
    );
  }

  WmlHyperlink? linkAt(int offset, WmlRun? run) =>
      _ends.isNotEmpty && offset >= _ends.last ? _lastLink : run?.hyperlink;

  List<int> footnoteIds(Iterable<int> offsets) {
    final references = _noteReferences;
    if (references == null) return const [];
    if (references.length == 1) {
      final (offset, id) = references.single;
      return [if (offsets.contains(offset)) id];
    }
    final positions = offsets.toSet();
    return [
      for (final (offset, id) in references)
        if (positions.contains(offset)) id,
    ];
  }

  String commentKey(WmlRun? run) => run == null || run.commentIds.isEmpty
      ? ''
      : _commentKeys.putIfAbsent(run, () => run.commentIds.join(','));
}

List<ShapedGlyph> _measureWordRuns({
  required List<ShapedGlyph> glyphs,
  required String text,
  required _LayoutRunIndex runIndex,
  required Map<int, ({String text, int end, double scale, bool note})> labels,
  required Set<int> pictures,
  required WordRunMeasure measure,
  double Function(ShapedGlyph glyph)? fallbackAdvance,
}) {
  final result = List<ShapedGlyph>.of(glyphs);
  void restoreAdvance(int index) {
    final glyph = glyphs[index];
    final advance = fallbackAdvance?.call(glyph);
    if (advance != null && advance != glyph.advance) {
      result[index] = _withMeasuredAdvance(glyph, advance);
    }
  }

  bool separator(ShapedGlyph glyph) =>
      glyph.isDiscretionaryHyphen ||
      glyph.codePoint == 0x09 ||
      glyph.codePoint == 0x0a ||
      glyph.codePoint == 0x0d ||
      pictures.contains(glyph.logicalIndex);
  String familyOf(ShapedGlyph glyph, WmlRunProps props) =>
      OfficeTypeface.familyForRun(
        props,
        glyph.codePoint == 0 && !labels.containsKey(glyph.logicalIndex)
            ? _sourceCodePoint(text, glyph.logicalIndex)
            : glyph.codePoint,
      );
  Object styleKey(WmlRun? run, WmlRunProps props) => (
    props.fontSizeHalfPoints,
    props.kerningHalfPoints,
    props.bold,
    props.italic,
    props.color,
    props.underline,
    props.strike,
    WmlHighlight.toRgb(props.highlight) ?? props.highlight,
    props.vertAlign,
    props.positionHalfPoints,
    runIndex.commentKey(run),
  );

  var start = 0;
  while (start < glyphs.length) {
    final first = glyphs[start];
    if (separator(first)) {
      if (fallbackAdvance != null) restoreAdvance(start);
      start++;
      continue;
    }
    final label = labels[first.logicalIndex];
    final run = runIndex.at(first.logicalIndex);
    final props = run?.properties ?? runIndex._fallback;
    late final family = familyOf(first, props);
    Object? style;
    var end = start + 1;
    while (end < glyphs.length && !separator(glyphs[end])) {
      final next = glyphs[end];
      if (label != null) {
        if (next.logicalIndex != first.logicalIndex) break;
      } else {
        if (next.level != first.level ||
            labels.containsKey(next.logicalIndex)) {
          break;
        }
        final nextRun = runIndex.at(next.logicalIndex);
        final nextProps = nextRun?.properties ?? runIndex._fallback;
        // A single source run shares paint formatting. Its glyphs can still
        // select different script fonts, even at the same embedding level.
        if (familyOf(next, nextProps) != family ||
            (!identical(nextRun, run) &&
                styleKey(nextRun, nextProps) !=
                    (style ??= styleKey(run, props)))) {
          break;
        }
      }
      end++;
    }
    final String runText;
    if (label != null) {
      runText = label.text;
    } else {
      final last = glyphs[end - 1];
      final sourceEnd =
          last.logicalIndex +
          (_sourceCodePoint(text, last.logicalIndex) > 0xffff ? 2 : 1);
      runText = text.substring(first.logicalIndex, sourceEnd);
    }
    List<double>? advances;
    if (runText.isNotEmpty) {
      final measured = measure(
        runText,
        props.fontSizePoints * props.vertAlign.fontScale * (label?.scale ?? 1),
        props,
        first.level,
      );
      advances = _clusterAdvances(
        runText,
        measured,
        glyphs,
        start,
        end,
        isLabel: label != null,
      );
    }
    if (advances != null) {
      for (var i = start; i < end; i++) {
        final advance = advances[i - start];
        if (!identical(glyphs[i].advance, advance)) {
          result[i] = _withMeasuredAdvance(glyphs[i], advance);
        }
      }
    } else if (fallbackAdvance != null) {
      for (var i = start; i < end; i++) {
        restoreAdvance(i);
      }
    }
    start = end;
  }
  return result;
}
