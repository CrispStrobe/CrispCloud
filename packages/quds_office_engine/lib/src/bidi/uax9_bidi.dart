import 'bidi_class_data.dart';

/// Unicode bidirectional classes (UAX #9).
enum BidiClass {
  l,
  r,
  al,
  en,
  es,
  et,
  an,
  cs,
  nsm,
  bn,
  b,
  s,
  ws,
  on,
  lre,
  rle,
  lro,
  rlo,
  pdf,
  lri,
  rli,
  fsi,
  pdi,
}

/// One directional run after UAX #9 reordering.
class BidiRun {
  /// BidiRun API.
  BidiRun({
    required this.text,
    required this.level,
    required this.logicalStart,
    required this.logicalEnd,
    required this.visualStart,
  });

  /// text API.
  final String text;

  /// level API.
  final int level;

  /// logicalStart API.
  final int logicalStart;

  /// logicalEnd API.
  final int logicalEnd;

  /// visualStart API.
  final int visualStart;

  /// isRtl API.
  bool get isRtl => level.isOdd;
}

/// Result of running the Unicode Bidirectional Algorithm on a paragraph.
class BidiParagraph {
  /// BidiParagraph API.
  BidiParagraph({
    required this.baseLevel,
    required this.levels,
    required this.visualToLogical,
    required this.logicalToVisual,
    required this.runs,
    required this.original,
  });

  /// baseLevel API.
  final int baseLevel;

  /// levels API.
  final List<int> levels;

  /// visualToLogical API.
  final List<int> visualToLogical;

  /// logicalToVisual API.
  final List<int> logicalToVisual;

  /// runs API.
  final List<BidiRun> runs;

  /// original API.
  final String original;

  /// isRtl API.
  bool get isRtl => baseLevel.isOdd;
}

/// Full UAX #9 implementation for a single paragraph.
abstract final class Uax9Bidi {
  /// classify API.
  static BidiClass classify(int codePoint) => _classify(codePoint);

  /// Directional marks and embeds that must not paint (no .notdef boxes).
  ///
  /// `intl` DateFormat / BidiFormatter wrap LTR dates with LRE/PDF or LRI/PDI.
  static bool isInvisibleFormat(int codePoint) {
    return codePoint == 0x061C ||
        codePoint == 0x200B ||
        codePoint == 0x200C ||
        codePoint == 0x200D ||
        codePoint == 0x200E ||
        codePoint == 0x200F ||
        (codePoint >= 0x202A && codePoint <= 0x202E) ||
        (codePoint >= 0x2060 && codePoint <= 0x2064) ||
        (codePoint >= 0x2066 && codePoint <= 0x206F) ||
        codePoint == 0xFEFF;
  }

  /// reorder API.
  static BidiParagraph reorder(String text, {int? baseLevel}) {
    if (text.isEmpty) {
      return BidiParagraph(
        baseLevel: baseLevel ?? 0,
        levels: const <int>[],
        visualToLogical: const <int>[],
        logicalToVisual: const <int>[],
        runs: const <BidiRun>[],
        original: text,
      );
    }
    final List<int> cps = text.runes.toList();
    final (paragraphLevel, levels) = _resolveLevels(cps, baseLevel);
    final List<int> visual = visualOrder(levels);
    final List<int> logicalToVisual = List<int>.filled(cps.length, 0);
    for (int v = 0; v < visual.length; v++) {
      logicalToVisual[visual[v]] = v;
    }
    return BidiParagraph(
      baseLevel: paragraphLevel,
      levels: levels,
      visualToLogical: visual,
      logicalToVisual: logicalToVisual,
      runs: _runs(text, cps, levels, visual),
      original: text,
    );
  }

  /// Logical embedding levels for a caller that reorders its own lines.
  static List<int> embeddingLevels(List<int> codePoints, {int? baseLevel}) =>
      _resolveLevels(codePoints, baseLevel).$2;

  static (int, List<int>) _resolveLevels(List<int> codePoints, int? baseLevel) {
    if (codePoints.isEmpty) return (baseLevel ?? 0, const <int>[]);
    final List<BidiClass> types = codePoints.map(_classify).toList();
    final int paragraphLevel = baseLevel ?? _paragraphLevel(types);
    final List<int> levels = List<int>.filled(
      codePoints.length,
      paragraphLevel,
    );
    final List<BidiClass> working = List<BidiClass>.from(types);
    _resolveExplicit(working, levels, paragraphLevel);
    _resolveWeak(working, paragraphLevel);
    _resolveBrackets(codePoints, types, working, levels);
    _resolveNeutrals(working, levels, paragraphLevel);
    _resolveImplicit(working, levels);
    _resetWhitespace(types, levels, paragraphLevel);
    return (paragraphLevel, levels);
  }

  /// Base direction from the first strong character.
  static int paragraphLevel(String text) =>
      _paragraphLevel(text.runes.map(_classify));

  static int _paragraphLevel(Iterable<BidiClass> types) {
    for (final BidiClass t in types) {
      if (t == BidiClass.l) {
        return 0;
      }
      if (t == BidiClass.r || t == BidiClass.al) {
        return 1;
      }
    }
    return 0;
  }

  static void _resolveExplicit(
    List<BidiClass> types,
    List<int> levels,
    int paragraphLevel,
  ) {
    final List<_Embed> stack = <_Embed>[_Embed(paragraphLevel, false, false)];
    var overflowIsolate = 0;
    var overflowEmbed = 0;
    var validIsolate = 0;
    for (int i = 0; i < types.length; i++) {
      final BidiClass t = types[i];
      switch (t) {
        case BidiClass.rle:
        case BidiClass.lre:
        case BidiClass.rlo:
        case BidiClass.lro:
        case BidiClass.lri:
        case BidiClass.rli:
        case BidiClass.fsi:
          final bool rtl =
              t == BidiClass.rle ||
              t == BidiClass.rlo ||
              t == BidiClass.rli ||
              (t == BidiClass.fsi && _fsiRtl(types, i));
          final int newLevel = rtl
              ? (stack.last.level + 1) | 1
              : (stack.last.level + 2) & ~1;
          final bool isolate =
              t == BidiClass.lri || t == BidiClass.rli || t == BidiClass.fsi;
          if (newLevel <= 125 && overflowIsolate == 0 && overflowEmbed == 0) {
            stack.add(
              _Embed(
                newLevel,
                t == BidiClass.rlo || t == BidiClass.lro,
                isolate,
              ),
            );
            if (isolate) {
              validIsolate++;
            }
            levels[i] = stack[stack.length - 2].level;
          } else if (isolate) {
            overflowIsolate++;
            levels[i] = stack.last.level;
          } else {
            if (overflowIsolate == 0) {
              overflowEmbed++;
            }
            levels[i] = stack.last.level;
          }
          types[i] = BidiClass.bn;
        case BidiClass.pdf:
          levels[i] = stack.last.level;
          types[i] = BidiClass.bn;
          if (overflowIsolate > 0) {
            break;
          }
          if (overflowEmbed > 0) {
            overflowEmbed--;
          } else if (!stack.last.isolate && stack.length >= 2) {
            stack.removeLast();
          }
        case BidiClass.pdi:
          if (overflowIsolate > 0) {
            overflowIsolate--;
          } else if (validIsolate > 0) {
            overflowEmbed = 0;
            while (stack.isNotEmpty && !stack.last.isolate) {
              stack.removeLast();
            }
            if (stack.isNotEmpty) {
              stack.removeLast();
            }
            validIsolate--;
          }
          levels[i] = stack.last.level;
          types[i] = BidiClass.bn;
        case BidiClass.b:
          levels[i] = paragraphLevel;
        default:
          levels[i] = stack.last.level;
          if (stack.last.override) {
            types[i] = stack.last.level.isOdd ? BidiClass.r : BidiClass.l;
          }
      }
    }
  }

  static bool _fsiRtl(List<BidiClass> types, int start) {
    var depth = 1;
    for (int i = start + 1; i < types.length; i++) {
      final BidiClass t = types[i];
      if (t == BidiClass.lri || t == BidiClass.rli || t == BidiClass.fsi) {
        depth++;
      } else if (t == BidiClass.pdi) {
        depth--;
        if (depth == 0) {
          break;
        }
      } else if (depth == 1) {
        if (t == BidiClass.l) {
          return false;
        }
        if (t == BidiClass.r || t == BidiClass.al) {
          return true;
        }
      }
    }
    return false;
  }

  static void _resolveWeak(List<BidiClass> types, int paragraphLevel) {
    // W1 NSM
    BidiClass prev = BidiClass.on;
    for (int i = 0; i < types.length; i++) {
      if (types[i] == BidiClass.nsm) {
        types[i] = prev;
      } else if (types[i] != BidiClass.bn) {
        prev = types[i];
      }
    }
    // W2 EN → AN after AL
    BidiClass lastStrong = BidiClass.on;
    for (int i = 0; i < types.length; i++) {
      final BidiClass t = types[i];
      if (t == BidiClass.al || t == BidiClass.r || t == BidiClass.l) {
        lastStrong = t;
      } else if (t == BidiClass.en && lastStrong == BidiClass.al) {
        types[i] = BidiClass.an;
      }
    }
    // W3 AL → R
    for (int i = 0; i < types.length; i++) {
      if (types[i] == BidiClass.al) {
        types[i] = BidiClass.r;
      }
    }
    // W4 ES/CS between numbers
    for (int i = 1; i < types.length - 1; i++) {
      if (types[i] != BidiClass.es && types[i] != BidiClass.cs) {
        continue;
      }
      final BidiClass left = _nonBn(types, i, -1);
      final BidiClass right = _nonBn(types, i, 1);
      if (types[i] == BidiClass.es &&
          left == BidiClass.en &&
          right == BidiClass.en) {
        types[i] = BidiClass.en;
      } else if (types[i] == BidiClass.cs &&
          left == right &&
          (left == BidiClass.en || left == BidiClass.an)) {
        types[i] = left;
      }
    }
    // W5 ET adjacent to EN
    for (int i = 0; i < types.length; i++) {
      if (types[i] != BidiClass.et) {
        continue;
      }
      if (_nonBn(types, i, -1) == BidiClass.en ||
          _nonBn(types, i, 1) == BidiClass.en) {
        types[i] = BidiClass.en;
      }
    }
    // W6 remaining ES/ET/CS → ON
    for (int i = 0; i < types.length; i++) {
      if (types[i] == BidiClass.es ||
          types[i] == BidiClass.et ||
          types[i] == BidiClass.cs) {
        types[i] = BidiClass.on;
      }
    }
    // W7 starts with the direction at the paragraph boundary. Without it,
    // leading European numbers act like RTL runs around neutral separators.
    lastStrong = paragraphLevel.isOdd ? BidiClass.r : BidiClass.l;
    for (int i = 0; i < types.length; i++) {
      if (types[i] == BidiClass.l || types[i] == BidiClass.r) {
        lastStrong = types[i];
      } else if (types[i] == BidiClass.en && lastStrong == BidiClass.l) {
        types[i] = BidiClass.l;
      }
    }
  }

  static BidiClass _nonBn(List<BidiClass> types, int i, int dir) {
    int j = i + dir;
    while (j >= 0 && j < types.length) {
      if (types[j] != BidiClass.bn) {
        return types[j];
      }
      j += dir;
    }
    return BidiClass.on;
  }

  /// N0: both brackets of a pair take one direction. The embedding direction
  /// wins when the pair holds any text of it. Otherwise the text before the
  /// pair decides whether the brackets go with their opposite content.
  static void _resolveBrackets(
    List<int> codePoints,
    List<BidiClass> original,
    List<BidiClass> types,
    List<int> levels,
  ) {
    BidiClass? strong(int i) => switch (types[i]) {
      BidiClass.l => BidiClass.l,
      BidiClass.r || BidiClass.an || BidiClass.en => BidiClass.r,
      _ => null,
    };
    var start = 0;
    while (start < types.length) {
      var end = start + 1;
      while (end < types.length && levels[end] == levels[start]) {
        end++;
      }
      final embedding = levels[start].isOdd ? BidiClass.r : BidiClass.l;
      final open = <(int closing, int index)>[];
      final pairs = <(int, int)>[];
      for (var i = start; i < end; i++) {
        if (types[i] != BidiClass.on) continue;
        // The angle brackets U+2329/232A equal U+3008/3009.
        final cp = switch (codePoints[i]) {
          0x2329 => 0x3008,
          0x232a => 0x3009,
          final other => other,
        };
        final closing = bidiBrackets[cp];
        if (closing != null) {
          if (open.length == 63) break;
          open.add((closing, i));
          continue;
        }
        final match = open.lastIndexWhere((entry) => entry.$1 == cp);
        if (match >= 0) {
          pairs.add((open[match].$2, i));
          open.length = match;
        }
      }
      pairs.sort((a, b) => a.$1.compareTo(b.$1));
      for (final (from, to) in pairs) {
        BidiClass? direction;
        for (var i = from + 1; i < to; i++) {
          final found = strong(i);
          if (found == null) continue;
          direction = found;
          if (found == embedding) break;
        }
        if (direction == null) continue;
        if (direction != embedding) {
          var before = from - 1;
          while (before >= start && strong(before) == null) {
            before--;
          }
          if (before < start || strong(before) != direction) {
            direction = embedding;
          }
        }
        for (final bracket in [from, to]) {
          types[bracket] = direction;
          for (
            var i = bracket + 1;
            i < end &&
                (original[i] == BidiClass.nsm || types[i] == BidiClass.bn);
            i++
          ) {
            if (original[i] == BidiClass.nsm) types[i] = direction;
          }
        }
      }
      start = end;
    }
  }

  static void _resolveNeutrals(
    List<BidiClass> types,
    List<int> levels,
    int paragraphLevel,
  ) {
    for (int i = 0; i < types.length; i++) {
      if (!_isNeutral(types[i])) {
        continue;
      }
      final BidiClass left = _sosEos(types, levels, i, -1, paragraphLevel);
      final BidiClass right = _sosEos(types, levels, i, 1, paragraphLevel);
      if (left == right && (left == BidiClass.l || left == BidiClass.r)) {
        types[i] = left;
      } else {
        types[i] = levels[i].isOdd ? BidiClass.r : BidiClass.l;
      }
    }
  }

  static BidiClass _sosEos(
    List<BidiClass> types,
    List<int> levels,
    int i,
    int dir,
    int paragraphLevel,
  ) {
    int j = i + dir;
    final int runLevel = levels[i];
    while (j >= 0 && j < types.length) {
      if (levels[j] != runLevel) {
        break;
      }
      if (!_isNeutral(types[j]) && types[j] != BidiClass.bn) {
        if (types[j] == BidiClass.an || types[j] == BidiClass.en) {
          return BidiClass.r;
        }
        return types[j];
      }
      j += dir;
    }
    return runLevel.isOdd ? BidiClass.r : BidiClass.l;
  }

  static bool _isNeutral(BidiClass t) =>
      t == BidiClass.b ||
      t == BidiClass.s ||
      t == BidiClass.ws ||
      t == BidiClass.on ||
      t == BidiClass.bn;

  static void _resolveImplicit(List<BidiClass> types, List<int> levels) {
    for (int i = 0; i < types.length; i++) {
      final BidiClass t = types[i];
      if (levels[i].isEven) {
        if (t == BidiClass.r) {
          levels[i] += 1;
        } else if (t == BidiClass.an || t == BidiClass.en) {
          levels[i] += 2;
        }
      } else {
        if (t == BidiClass.l || t == BidiClass.an || t == BidiClass.en) {
          levels[i] += 1;
        }
      }
    }
  }

  static void _resetWhitespace(
    List<BidiClass> original,
    List<int> levels,
    int paragraphLevel,
  ) {
    for (int i = levels.length - 1; i >= 0; i--) {
      final BidiClass t = original[i];
      if (t == BidiClass.b || t == BidiClass.s) {
        levels[i] = paragraphLevel;
        for (int j = i - 1; j >= 0; j--) {
          if (original[j] == BidiClass.ws || original[j] == BidiClass.bn) {
            levels[j] = paragraphLevel;
          } else {
            break;
          }
        }
      }
    }
  }

  /// UAX #9 L4: mirrored glyph for [codePoint] when resolved level is odd.
  ///
  /// Parentheses and similar pairs must flip after RTL reordering; otherwise
  /// Arabic like `الإيراد (شيكل)` paints as `الإيراد )شيكل(`.
  static int mirrored(int codePoint) => _mirrors[codePoint] ?? codePoint;

  static const Map<int, int> _mirrors = <int, int>{
    0x0028: 0x0029, // ( )
    0x0029: 0x0028,
    0x003C: 0x003E, // < >
    0x003E: 0x003C,
    0x005B: 0x005D, // [ ]
    0x005D: 0x005B,
    0x007B: 0x007D, // { }
    0x007D: 0x007B,
    0x00AB: 0x00BB, // « »
    0x00BB: 0x00AB,
    0x2039: 0x203A, // ‹ ›
    0x203A: 0x2039,
    0x2264: 0x2265, // ≤ ≥
    0x2265: 0x2264,
  };

  /// UAX #9 L2: visual-to-logical indices for one line's resolved levels.
  static List<int> visualOrder(List<int> levels) {
    final List<int> order = <int>[for (int i = 0; i < levels.length; i++) i];
    var maxLevel = 0;
    var minOdd = 125;
    for (final int level in levels) {
      if (level > maxLevel) {
        maxLevel = level;
      }
      if (level.isOdd && level < minOdd) {
        minOdd = level;
      }
    }
    for (int level = maxLevel; level >= minOdd; level--) {
      int i = 0;
      while (i < order.length) {
        if (levels[order[i]] >= level) {
          int j = i;
          while (j < order.length && levels[order[j]] >= level) {
            j++;
          }
          _reverseRange(order, i, j - 1);
          i = j;
        } else {
          i++;
        }
      }
    }
    return order;
  }

  static void _reverseRange(List<int> list, int from, int to) {
    while (from < to) {
      final int tmp = list[from];
      list[from] = list[to];
      list[to] = tmp;
      from++;
      to--;
    }
  }

  static List<BidiRun> _runs(
    String text,
    List<int> cps,
    List<int> levels,
    List<int> visual,
  ) {
    if (visual.isEmpty) {
      return const <BidiRun>[];
    }
    // Map code-point index → UTF-16 offset.
    final List<int> offsets = <int>[0];
    var utf16 = 0;
    for (final int cp in cps) {
      utf16 += cp > 0xFFFF ? 2 : 1;
      offsets.add(utf16);
    }
    final List<BidiRun> runs = <BidiRun>[];
    int runStart = 0;
    for (int v = 1; v <= visual.length; v++) {
      final bool boundary =
          v == visual.length ||
          levels[visual[v]] != levels[visual[runStart]] ||
          visual[v] !=
              visual[v - 1] + (levels[visual[runStart]].isOdd ? -1 : 1);
      if (!boundary) {
        continue;
      }
      final List<int> slice = visual.sublist(runStart, v);
      final int minLog = slice.reduce((int a, int b) => a < b ? a : b);
      final int maxLog = slice.reduce((int a, int b) => a > b ? a : b);
      runs.add(
        BidiRun(
          text: text.substring(offsets[minLog], offsets[maxLog + 1]),
          level: levels[visual[runStart]],
          logicalStart: offsets[minLog],
          logicalEnd: offsets[maxLog + 1],
          visualStart: runStart,
        ),
      );
      runStart = v;
    }
    return runs;
  }

  static BidiClass _classify(int cp) {
    var low = 0;
    var high = bidiClassRuns.length - 1;
    while (low < high) {
      final middle = (low + high + 1) >> 1;
      if (bidiClassRuns[middle] >> 5 <= cp) {
        low = middle;
      } else {
        high = middle - 1;
      }
    }
    return BidiClass.values[bidiClassRuns[low] & 0x1f];
  }
}

class _Embed {
  const _Embed(this.level, this.override, this.isolate);

  /// level API.
  final int level;
  final bool override;

  /// isolate API.
  final bool isolate;
}
