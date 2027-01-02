import 'dart:typed_data';

import 'package:characters/characters.dart';

// Latin-1 and these common punctuation marks each form one grapheme when
// adjacent only to characters in the same range, except for CRLF.
final _needsSegmentation = RegExp(r'\r\n|[^\u0000-\u00ff\u2010-\u201f\u2026]');

/// UAX #29 grapheme-cluster segmentation used for caret hit-testing.
class GraphemeCluster {
  /// GraphemeCluster API.
  const GraphemeCluster({
    required this.start,
    required this.end,
    required this.text,
  });

  /// start API.
  final int start;

  /// end API.
  final int end;

  /// text API.
  final String text;

  /// length API.
  int get length => end - start;
}

/// Class GraphemeClusters.
abstract final class GraphemeClusters {
  /// Segment Unicode extended grapheme clusters without changing source text.
  /// Offsets remain UTF-16 code-unit indexes, matching Dart strings and Word
  /// ranges. Unicode boundary rules come from the pure-Dart characters package.
  static List<GraphemeCluster> segment(String text) {
    if (text.isEmpty) {
      return const <GraphemeCluster>[];
    }
    final out = <GraphemeCluster>[];
    var start = 0;
    for (final cluster in text.characters) {
      final end = start + cluster.length;
      out.add(GraphemeCluster(start: start, end: end, text: cluster));
      start = end;
    }
    return out;
  }

  /// UTF-16 end offsets without allocating a substring for each grapheme.
  static Iterable<int> endOffsets(String text) =>
      _needsSegmentation.hasMatch(text)
      ? _segmentedEndOffsets(text)
      : Iterable<int>.generate(text.length, (index) => index + 1);

  static Iterable<int> _segmentedEndOffsets(String text) sync* {
    final range = CharacterRange(text);
    while (range.moveNext()) {
      yield text.length - range.stringAfterLength;
    }
  }

  /// UTF-16 offsets at which a grapheme starts.
  static Set<int> startOffsets(String text) {
    final range = CharacterRange(text);
    final starts = <int>{};
    while (range.moveNext()) {
      starts.add(range.stringBeforeLength);
    }
    return starts;
  }

  /// The end of the character that is at [offset] or begins there.
  static int after(String text, int offset) {
    if (offset >= text.length) return text.length;
    final at = offset < 0 ? 0 : offset;
    return text.length - CharacterRange.at(text, at, at + 1).stringAfterLength;
  }

  /// The start of the character that ends at or reaches over [offset].
  static int before(String text, int offset) {
    if (offset <= 0) return 0;
    final at = offset > text.length ? text.length : offset;
    return CharacterRange.at(text, at - 1, at).stringBeforeLength;
  }

  /// Where Backspace at [offset] begins to delete: the last mark or joiner of
  /// a letter, as in Word, or else the whole character. An emoji is one, with
  /// everything that belongs to it.
  static int backspace(String text, int offset) {
    final start = before(text, offset);
    final at = offset > text.length ? text.length : offset;
    if (at - start < 2) return start;
    final unit = text.codeUnitAt(at - 1);
    final last = unit & 0xFC00 == 0xDC00 && at - 2 > start ? at - 2 : at - 1;
    return last > start &&
            _letter.hasMatch(text.substring(start, at)) &&
            _mark.hasMatch(text.substring(last, at))
        ? last
        : start;
  }

  static final _letter = RegExp(r'^[\p{L}\u25CC]', unicode: true);
  static final _mark = RegExp(r'^[\p{M}\u200C-\u200F]$', unicode: true);

  /// Returns the cluster index containing logical UTF-16 [offset].
  static int indexAt(List<GraphemeCluster> clusters, int offset) {
    for (int i = 0; i < clusters.length; i++) {
      if (offset < clusters[i].end) {
        return i;
      }
    }
    return clusters.length;
  }
}

/// Membership index for UTF-16 grapheme boundaries. Common Latin text needs
/// no table. Other text gets one byte per offset, built on the first lookup.
final class GraphemeBoundaries {
  GraphemeBoundaries(this._text);

  final String _text;
  late final Uint8List? _boundaries = _index();

  Uint8List? _index() {
    if (!_needsSegmentation.hasMatch(_text)) return null;
    final boundaries = Uint8List(_text.length + 1);
    final range = CharacterRange(_text);
    while (range.moveNext()) {
      boundaries[_text.length - range.stringAfterLength] = 1;
    }
    return boundaries;
  }

  bool contains(int offset) => offset == _text.length || isStart(offset);

  /// Tests for a cluster start, excluding the end-of-text boundary.
  bool isStart(int offset) {
    if (offset < 0 || offset >= _text.length) return false;
    if (offset == 0) return true;
    final boundaries = _boundaries;
    return boundaries == null || boundaries[offset] != 0;
  }
}
