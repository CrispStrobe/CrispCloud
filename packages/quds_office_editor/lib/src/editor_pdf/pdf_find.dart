import 'dart:collection';
import 'dart:ui' show Rect;

import 'package:quds_office_engine/quds_office_engine.dart';

import 'pdf_text_selection.dart';

/// One search hit: page-local highlight boxes for the matching span.
class PdfFindMark {
  /// PdfFindMark API.
  const PdfFindMark({
    required this.page,
    required this.rects,
    this.firstRun,
    this.lastRun,
    this.preview = '',
  });

  /// Zero-based page.
  final int page;

  /// Matching slices in unrotated crop top-left space.
  final List<Rect> rects;

  /// Inclusive run bounds for conservative redaction review.
  final int? firstRun;
  final int? lastRun;

  /// Short excerpt around the match.
  final String preview;
}

/// A stable snapshot of search hits in page order.
final class PdfFindResults extends UnmodifiableListView<PdfFindMark> {
  /// Snapshots [marks], which must be sorted by ascending page index.
  PdfFindResults.ordered(Iterable<PdfFindMark> marks)
    : super(List<PdfFindMark>.of(marks)) {
    assert(_inPageOrder());
  }

  bool _inPageOrder() {
    for (var i = 1; i < length; i++) {
      if (this[i - 1].page > this[i].page) return false;
    }
    return true;
  }

  /// Indices of hits on [page], in their original navigation order.
  Iterable<int> indicesOnPage(int page) sync* {
    var first = 0;
    var end = length;
    while (first < end) {
      final mid = first + ((end - first) >> 1);
      if (this[mid].page < page) {
        first = mid + 1;
      } else {
        end = mid;
      }
    }
    for (
      var index = first;
      index < length && this[index].page == page;
      index++
    ) {
      yield index;
    }
  }
}

/// Display-list search. Matches the text the viewer can select, including a
/// span that crosses several runs, and folds Arabic presentation forms.
final class PdfFind {
  /// Creates a search session that reuses folded text for the viewer's pages.
  PdfFind();

  // Weak keys release the text when a page replaces or drops its runs.
  final _pageText = Expando<String>();

  /// Every match of [query] in [lists], in reading order.
  static List<PdfFindMark> search(List<PdfDisplayList> lists, String query) =>
      PdfFind().find(lists, query);

  /// Every match of [query] in [lists], in reading order.
  List<PdfFindMark> find(List<PdfDisplayList> lists, String query) {
    final String needle = fold(query);
    if (needle.isEmpty) {
      return const <PdfFindMark>[];
    }
    final List<PdfFindMark> hits = <PdfFindMark>[];
    for (int page = 0; page < lists.length; page++) {
      final list = lists[page];
      final List<PdfTextRun> runs = list.selectableRuns;
      if (runs.isEmpty) {
        continue;
      }
      final String folded = _foldedPage(list, runs);
      _Haystack? hay;
      var from = 0;
      while (from <= folded.length - needle.length) {
        final int at = folded.indexOf(needle, from);
        if (at < 0) {
          break;
        }
        final int end = at + needle.length;
        hay ??= _Haystack(folded, _positions(runs));
        final List<Rect> rects = hay.rects(runs, at, end);
        if (rects.isNotEmpty) {
          hits.add(
            PdfFindMark(
              page: page,
              rects: rects,
              firstRun: hay.map[at].run,
              lastRun: hay.map[end - 1].run,
              preview: hay.excerpt(at, end),
            ),
          );
        }
        from = at + needle.length;
      }
    }
    return hits;
  }

  String _foldedPage(PdfDisplayList list, List<PdfTextRun> runs) {
    // Callers can supply ordinary display lists with mutable run lists.
    if (list is! DeferredPdfDisplayList) {
      return _foldRuns(runs);
    }
    return _pageText[runs] ??= _foldRuns(runs);
  }

  /// Case-fold and map Arabic presentation forms to isolated letters.
  static String fold(String text) {
    final buffer = StringBuffer();
    _writeFolded(text, buffer);
    return buffer.toString();
  }
}

typedef _SourcePosition = ({int run, int start, int end});

String _foldRuns(List<PdfTextRun> runs) {
  final folded = StringBuffer();
  for (final run in runs) {
    if (folded.isNotEmpty && run.breakBefore) {
      folded.writeCharCode(0x0A);
    }
    _writeFolded(run.text, folded);
  }
  return folded.toString();
}

/// Build a UTF-16 position map only for pages with a hit in this query.
List<_SourcePosition> _positions(List<PdfTextRun> runs) {
  final map = <_SourcePosition>[];
  for (var index = 0; index < runs.length; index++) {
    final run = runs[index];
    if (map.isNotEmpty && run.breakBefore) {
      map.add((run: index, start: 0, end: 1));
    }
    _writeFolded(run.text, null, (start, end, length) {
      final position = (run: index, start: start, end: end);
      for (var i = 0; i < length; i++) {
        map.add(position);
      }
    });
  }
  return map;
}

class _Haystack {
  _Haystack(this.folded, this.map);

  final String folded;

  /// Folded UTF-16 index to source run and code-unit range.
  final List<_SourcePosition> map;

  List<Rect> rects(List<PdfTextRun> runs, int from, int to) {
    if (map.isEmpty || from >= to || runs.isEmpty) {
      return const <Rect>[];
    }
    final int start = from.clamp(0, map.length - 1);
    final int last = (to - 1).clamp(0, map.length - 1);
    final List<Rect> out = <Rect>[];
    var run = map[start].run;
    var a = map[start].start;
    var b = map[start].end;
    for (int i = start + 1; i <= last; i++) {
      final at = map[i];
      if (at.run == run) {
        if (at.end > b) {
          b = at.end;
        }
        continue;
      }
      out.add(PdfTextSelection.sliceRect(runs[run], a, b));
      run = at.run;
      a = at.start;
      b = at.end;
    }
    if (run >= 0 && run < runs.length) {
      out.add(PdfTextSelection.sliceRect(runs[run], a, b));
    }
    return out;
  }

  String excerpt(int from, int to) {
    if (folded.isEmpty) {
      return '';
    }
    final int a = from.clamp(0, folded.length);
    final int b = to.clamp(a, folded.length);
    final int left = (a - 18).clamp(0, folded.length);
    final int right = (b + 18).clamp(0, folded.length);
    return folded.substring(left, right).replaceAll('\n', ' ');
  }
}

void _writeFolded(
  String text,
  StringBuffer? buffer, [
  void Function(int start, int end, int length)? record,
]) {
  var offset = 0;
  for (final cp in text.runes) {
    final end = offset + (cp > 0xFFFF ? 2 : 1);
    if (!_isMark(cp) && cp != 0x0640 && cp != 0x200C && cp != 0x200D) {
      final alef = _lamAlef(cp);
      if (alef >= 0) {
        buffer?.writeCharCode(0x0644);
        buffer?.writeCharCode(_foldLetter(alef));
        record?.call(offset, end, 2);
      } else {
        final letter = _foldLetter(cp);
        buffer?.writeCharCode(letter);
        record?.call(offset, end, letter > 0xFFFF ? 2 : 1);
      }
    }
    offset = end;
  }
}

int _foldLetter(int cp) {
  var base = ArabicShaper.nominal(cp);
  base = switch (base) {
    0x0622 || 0x0623 || 0x0625 || 0x0671 => 0x0627,
    0x0649 => 0x064A,
    _ => base,
  };
  if (base >= 0x41 && base <= 0x5A) {
    return base + 0x20;
  }
  return base;
}

bool _isMark(int cp) {
  return (cp >= 0x064B && cp <= 0x065F) ||
      cp == 0x0670 ||
      (cp >= 0x06D6 && cp <= 0x06ED) ||
      (cp >= 0x08D3 && cp <= 0x08FF);
}

/// Lam-Alef ligature → the alef it combines with, or -1.
int _lamAlef(int cp) {
  return switch (cp) {
    0xFEF5 || 0xFEF6 => 0x0622,
    0xFEF7 || 0xFEF8 => 0x0623,
    0xFEF9 || 0xFEFA => 0x0625,
    0xFEFB || 0xFEFC => 0x0627,
    _ => -1,
  };
}
