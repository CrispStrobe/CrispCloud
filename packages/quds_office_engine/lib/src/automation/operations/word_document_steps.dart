import 'package:quds_office_engine/quds_office_engine.dart';

import 'step_input.dart';
import 'word_review_steps.dart';

/// Equations, document protection and mail merge.
const wordDocumentOperations = <String, List<String>>{
  'equationInsert': ['section', 'index', 'linear', 'inline'],
  'equationDelete': ['equation'],
  'protection': ['mode'],
  'mailMerge': ['records', 'separator', 'open', 'close', 'allowMissing'],
  'paragraphMove': ['paragraph', 'before'],
};

/// The paragraph `paragraphMove` moves and where it goes: the block list and
/// index it is inserted at once the paragraph has been taken out.
(WmlParagraph, List<WmlBlock>, int Function()) wordMoveTarget(
  WmlDocument doc,
  Map<String, Object?> values,
) {
  final s = StepInput(values)..fields(wordDocumentOperations['paragraphMove']!);
  final paragraphs = doc.paragraphs.toList();
  final source = s.item('paragraph', paragraphs);
  final before = s.integer('before', max: paragraphs.length);
  final from = WordTree.locate(doc, source);
  if (from == null) {
    throw UnsupportedError('Only body and table paragraphs can be moved');
  }
  final anchor = before == paragraphs.length
      ? paragraphs.last
      : paragraphs[before];
  if (identical(anchor, source) && before != paragraphs.length) {
    throw ArgumentError('The paragraph is already there');
  }
  final at = WordTree.locate(doc, anchor);
  if (at == null) {
    throw UnsupportedError('A paragraph cannot be moved there');
  }
  final after = before == paragraphs.length;
  return (
    source,
    at.parent,
    () => at.parent.indexWhere((b) => identical(b, anchor)) + (after ? 1 : 0),
  );
}

/// Most records one combined mail merge writes.
const wordMailMergeMaxRecords = 5000;

/// Display equations in body order, as `inspect` lists them.
List<WmlEquation> wordEquations(WmlDocument doc) => [
  for (final section in doc.sections)
    ...WordTree.descendants(section.blocks).whereType<WmlEquation>(),
];

/// Applies one of [wordDocumentOperations]; false when [values] is another op.
bool applyWordDocumentStep(WmlDocument doc, Map<String, Object?> values) {
  final s = StepInput(values);
  switch (values['op']) {
    case 'paragraphMove':
      final (source, target, index) = wordMoveTarget(doc, values);
      final from = WordTree.locate(doc, source)!;
      from.parent.removeAt(from.index);
      target.insert(index(), source);
      return true;
    case 'equationInsert':
      s.fields(wordDocumentOperations['equationInsert']!);
      final section = s.item('section', doc.sections, fallback: 0);
      final at = s.integer(
        'index',
        fallback: section.blocks.length,
        max: section.blocks.length,
      );
      final linear = s.string('linear');
      if (linear.trim().isEmpty || linear.length > 4000) {
        throw ArgumentError('linear must be 1–4000 characters of math');
      }
      final root = OmmlLinear.parse(linear);
      section.blocks.insert(
        at,
        WmlEquation(
          math: OmmlEquation(
            root: root,
            display: s.boolean('inline', fallback: false)
                ? OmmlDisplay.inline
                : OmmlDisplay.display,
            linearText: linear,
          ),
        ),
      );
    case 'equationDelete':
      s.fields(wordDocumentOperations['equationDelete']!);
      final equation = s.item('equation', wordEquations(doc));
      final found = WordTree.locate(doc, equation)!;
      found.parent.removeAt(found.index);
      if (found.parent.isEmpty) found.parent.add(WmlParagraph());
    case 'protection':
      s.fields(wordDocumentOperations['protection']!);
      final mode = _choice(s, 'mode', [
        for (final m in WmlRestrictMode.values) m.name,
      ]);
      if (doc.protectionHasPassword) {
        throw UnsupportedError(
          'The document is protected with a password; remove it in Word',
        );
      }
      doc
        ..restrictEditing = mode != 'none'
        ..restrictMode = WmlRestrictMode.values.byName(mode);
    case 'mailMerge':
      s.fields(wordDocumentOperations['mailMerge']!);
      _mailMerge(doc, s, values);
    default:
      return false;
  }
  return true;
}

void _mailMerge(WmlDocument doc, StepInput s, Map<String, Object?> values) {
  final records = values['records'];
  if (records is! List ||
      records.isEmpty ||
      records.length > wordMailMergeMaxRecords) {
    throw ArgumentError(
      'records must be a list of 1–$wordMailMergeMaxRecords objects',
    );
  }
  for (final record in records) {
    if (record is! Map) throw ArgumentError('Each record must be an object');
  }
  final separator = _choice(s, 'separator', const ['page', 'none'], 'page');
  if (records.length == 1) {
    // One record fills the document in place: every story, any layout.
    final data = _record(records.single as Map);
    WordMailMerge.merge(doc, data);
    applyWordReviewStep(doc, {
      'op': 'fillPlaceholders',
      'data': data,
      'open': ?values['open'],
      'close': ?values['close'],
      'allowMissing': ?values['allowMissing'],
      'scope': 'all',
    });
    return;
  }
  if (doc.sections.length != 1) {
    throw ArgumentError(
      'A combined mail merge needs a single-section template; merge into '
      'one file per record instead',
    );
  }
  final section = doc.sections.single;
  final body = List<WmlBlock>.of(section.blocks);
  for (final paragraph in WordTree.descendants(
    body,
  ).whereType<WmlParagraph>()) {
    for (final inline in paragraph.inlines) {
      if (inline is WmlNoteMarker ||
          (inline is WmlRun &&
              (inline.noteRefId != null || inline.commentIds.isNotEmpty))) {
        throw ArgumentError(
          'Notes and comments cannot be repeated in one document; merge '
          'into one file per record instead',
        );
      }
    }
  }
  // Copies come from an untouched clone: the first record fills the originals.
  final pristine = [for (final block in body) WmlClone.block(block)];
  section.blocks.clear();
  for (final (i, record) in records.indexed) {
    if (i > 0 && separator == 'page') {
      section.blocks.add(WmlParagraph(inlines: [WmlBreak(WmlBreakType.page)]));
    }
    final copy = [
      for (final block in body)
        i == 0 ? block : WmlClone.block(pristine[body.indexOf(block)]),
    ];
    if (i > 0) _dropBookmarks(copy);
    final scratch = WmlDocument(sections: [WmlSection(blocks: copy)]);
    final data = _record(record as Map);
    WordMailMerge.merge(scratch, data);
    applyWordReviewStep(scratch, {
      'op': 'fillPlaceholders',
      'data': data,
      'open': ?values['open'],
      'close': ?values['close'],
      'allowMissing': ?values['allowMissing'],
      'scope': 'body',
    });
    section.blocks.addAll(scratch.sections.single.blocks);
  }
}

/// Bookmark names must be unique, so repeated copies keep none.
void _dropBookmarks(List<WmlBlock> blocks) {
  for (final paragraph in WordTree.descendants(
    blocks,
  ).whereType<WmlParagraph>()) {
    paragraph.inlines.removeWhere((i) => i is WmlBookmarkBoundary);
  }
}

String _choice(
  StepInput s,
  String key,
  List<String> options, [
  String? fallback,
]) {
  final value = s.string(key, fallback: fallback);
  if (!options.contains(value)) {
    throw ArgumentError('$key must be one of ${options.join(', ')}');
  }
  return value;
}

Map<String, String> _record(Map<Object?, Object?> record) => {
  for (final MapEntry(:key, :value) in record.entries)
    '$key': value == null ? '' : '$value',
};
