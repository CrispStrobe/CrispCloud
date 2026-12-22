import 'package:quds_office_engine/quds_office_engine.dart';

/// Content-derived anchors for body paragraphs: `p:` and a hash of the
/// paragraph text, with `-n` for the n-th repeat of the same text. An anchor
/// stays valid while other paragraphs are inserted, deleted or moved, and
/// stops matching when its own paragraph's text changes, so a step never
/// lands on the wrong paragraph after earlier edits.
List<String> wordParagraphAnchors(WmlDocument doc) {
  final seen = <String, int>{};
  return [
    for (final paragraph in doc.paragraphs) _anchor(paragraph.text, seen),
  ];
}

String _anchor(String text, Map<String, int> seen) {
  // FNV-1a over the UTF-16 code units.
  var hash = 0x811c9dc5;
  for (final unit in text.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  final base = 'p:${hash.toRadixString(16).padLeft(8, '0')}';
  final n = seen[base] ?? 0;
  seen[base] = n + 1;
  return n == 0 ? base : '$base-$n';
}

final _anchorPattern = RegExp(r'^p:[0-9a-f]{8}(-[0-9]{1,6})?$');

/// Replaces an anchor in [values]' `paragraph` with the paragraph's current
/// index. Only body paragraphs have anchors.
void resolveWordAnchor(WmlDocument doc, Map<String, Object?> values) {
  final value = values['paragraph'];
  if (value is! String) return;
  if (!_anchorPattern.hasMatch(value)) {
    throw ArgumentError(
      'paragraph must be an index or an anchor such as p:1a2b3c4d',
    );
  }
  final story = values['story'];
  if (story != null && story != 'body') {
    throw ArgumentError('Anchors address body paragraphs only');
  }
  final index = wordParagraphAnchors(doc).indexOf(value);
  if (index < 0) {
    throw ArgumentError(
      'No paragraph has anchor $value any more: its text changed or it was '
      'deleted. Inspect the document again.',
    );
  }
  values['paragraph'] = index;
}
