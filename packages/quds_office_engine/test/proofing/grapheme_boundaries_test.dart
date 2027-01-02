import 'package:characters/characters.dart';
import 'package:quds_office_engine/src/bidi/grapheme_clusters.dart';
import 'package:test/test.dart';

void main() {
  test('cluster start lookup agrees with segmentation and excludes the end', () {
    for (final text in ['', 'Aé — B', 'A\r\nB', 'e\u0301👩‍💻عَ']) {
      final starts = GraphemeClusters.startOffsets(text);
      final boundaries = GraphemeBoundaries(text);
      expect(boundaries.isStart(-1), isFalse);
      for (var i = 0; i <= text.length; i++) {
        expect(boundaries.isStart(i), starts.contains(i), reason: '$text at $i');
      }
      expect(boundaries.contains(text.length), isTrue);
    }
  });

  test('Latin fast path agrees with Unicode segmentation for every pair', () {
    final units = [
      for (var code = 0; code <= 0xff; code++) code,
      for (var code = 0x2010; code <= 0x201f; code++) code,
      0x2026,
    ];
    for (final left in units) {
      for (final right in units) {
        final text = String.fromCharCodes([left, right]);
        final expected = text.characters.length == 2;
        if (GraphemeBoundaries(text).contains(1) != expected) {
          fail(
            'Boundary mismatch between U+${left.toRadixString(16)} '
            'and U+${right.toRadixString(16)}.',
          );
        }
        final ends = GraphemeClusters.endOffsets(text).toList();
        if (ends.length != (expected ? 2 : 1) ||
            ends.first != (expected ? 1 : 2) ||
            ends.last != 2) {
          fail(
            'Grapheme endpoints mismatch for U+${left.toRadixString(16)} '
            'and U+${right.toRadixString(16)}.',
          );
        }
      }
    }
  });

  test('mixed text retains exact UTF-16 endpoints', () {
    for (final text in [
      '',
      'A\r\nB',
      'Cafe\u0301 und \u0600١\u0651',
      '👨‍👩‍👧‍👦 🇩🇪 🧑🏾‍💻',
      'مُحَمَّدٌ',
      'संस्कृतम्',
      String.fromCharCodes([0x61, 0xd83d, 0x61, 0xde00]),
    ]) {
      final expected = <int>{0};
      var end = 0;
      for (final cluster in text.characters) {
        end += cluster.length;
        expected.add(end);
      }
      final boundaries = GraphemeBoundaries(text);
      expect(GraphemeClusters.endOffsets(text), expected.skip(1));
      for (var offset = -1; offset <= text.length + 1; offset++) {
        expect(boundaries.contains(offset), expected.contains(offset));
      }
    }
  });
}
