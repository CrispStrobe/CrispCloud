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

  /// Case-fold, take off the marks of Hebrew, Greek, Arabic and Syriac, and map
  /// presentation forms and ligatures to their letters, and typographic signs to
  /// those of a keyboard.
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
  // Whether the letter before keeps its marks, as the Latin ones do.
  var keepsMarks = false;
  for (final cp in text.runes) {
    final end = offset + (cp > 0xFFFF ? 2 : 1);
    if (cp >= 0x0300 && cp <= 0x036F) {
      if (keepsMarks) {
        buffer?.writeCharCode(cp);
        record?.call(offset, end, 1);
      }
    } else if (!_isMark(cp) && cp != 0x0640 && cp != 0x200C && cp != 0x200D) {
      final letters = cp < 0x80 ? null : _folded[cp] ??= _foldLetters(cp);
      if (letters != null) {
        buffer?.write(letters);
        record?.call(offset, end, letters.length);
      } else {
        buffer?.writeCharCode(cp >= 0x41 && cp <= 0x5A ? cp + 0x20 : cp);
        record?.call(offset, end, 1);
      }
      keepsMarks = letters == null || !hasOptionalMarks(letters);
    }
    offset = end;
  }
}

final _folded = <int, String>{};

/// The character [cp] as the search compares it: a small letter without
/// Hebrew, Greek, Arabic or Syriac marks, and ligatures as their letters.
String _foldLetters(int cp) {
  final ligature = _ligatures[cp];
  if (ligature != null) return ligature;
  if (_isLamAlef(cp)) return '\u0644\u0627';
  final nominal = ArabicShaper.nominal(cp);
  final letter = String.fromCharCode(nominal == 0x0649 ? 0x064A : nominal);
  final lower = withPlainSigns(withoutOptionalMarks(letter)).toLowerCase();
  // The final sigma is a sigma. İ would become two characters.
  return switch (lower) {
    'ς' => 'σ',
    _ => lower.length == letter.length ? lower : letter,
  };
}

/// Printed forms that a search types as letters, with the long s.
const _ligatures = {
  0x017F: 's',
  0xFB00: 'ff',
  0xFB01: 'fi',
  0xFB02: 'fl',
  0xFB03: 'ffi',
  0xFB04: 'ffl',
  0xFB05: 'st',
  0xFB06: 'st',
};

bool _isMark(int cp) {
  return (cp >= 0x0591 && cp <= 0x05BD) ||
      cp == 0x05BF ||
      cp == 0x05C1 ||
      cp == 0x05C2 ||
      cp == 0x05C4 ||
      cp == 0x05C5 ||
      cp == 0x05C7 ||
      cp == 0xFB1E ||
      (cp >= 0x0610 && cp <= 0x061A) ||
      (cp >= 0x064B && cp <= 0x065F) ||
      cp == 0x0670 ||
      (cp >= 0x06D6 && cp <= 0x06ED) ||
      cp == 0x0711 ||
      (cp >= 0x0730 && cp <= 0x074A) ||
      (cp >= 0x08CA && cp <= 0x08FF);
}

/// The ligatures of lam with an alef, with or without hamza or madda.
bool _isLamAlef(int cp) => cp >= 0xFEF5 && cp <= 0xFEFC;
