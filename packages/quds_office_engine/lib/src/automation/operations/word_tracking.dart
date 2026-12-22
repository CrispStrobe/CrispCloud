import 'package:quds_office_engine/quds_office_engine.dart';

import 'step_input.dart';
import 'word_content_control_steps.dart';
import 'word_document_steps.dart';
import 'word_review_steps.dart';
import 'word_steps.dart';

/// Arguments for Word change tracking: `track` records the step as a
/// tracked change (`true`) or makes it directly (`false`); without it the
/// document's own Track Changes setting decides. `author` names the change.
const wordTrackingFields = <String>['track', 'author'];

/// Operations that run directly in either mode.
const _notRecorded = {
  'recordAiOrigin',
  'commentAdd',
  'commentReply',
  'revisionAccept',
  'revisionReject',
  'trackChanges',
  'documentProperties',
  'watermark',
  'protection',
};

/// Composite operations whose inner steps follow the tracking choice.
const _composite = {
  'findReplace',
  'fillPlaceholders',
  'replaceUnderHeading',
  'contentControlText',
};

/// Paragraph-property operations recorded as one paragraph format change.
const _paragraphFormatting = {
  'paragraphFormat',
  'paragraphStyle',
  'paragraphShading',
  'heading',
  'applyStyle',
  'lineSpacing',
  'paragraphSpaceBefore',
  'tabStop',
  'clearTabStops',
};

/// Operations that can be recorded as tracked changes.
const wordTrackableOperations = {
  'replaceText',
  'runFormat',
  'paragraphInsert',
  'paragraphDelete',
  ..._paragraphFormatting,
  ..._composite,
};

final class _Tracking {
  _Tracking(this.author) : date = _now();
  final String author;
  final String date;

  static String _now() {
    final now = DateTime.now().toUtc().toIso8601String();
    return '${now.substring(0, 19)}Z';
  }
}

_Tracking? _active;

/// Whether the step being applied is recorded as a tracked change.
bool get wordTrackingActive => _active != null;

/// Applies one Word step, tracked or direct as its `track` argument, or the
/// document's Track Changes setting, asks.
void applyWordStep(
  WmlDocument doc,
  Map<String, Object?> values, {
  OfficeMacroAssetResolver? resolveAsset,
}) {
  final op = values['op'];
  final hasCommentAuthor = op == 'commentAdd' || op == 'commentReply';
  final track = values['track'];
  final author = hasCommentAuthor ? null : values['author'];
  if (track != null && track is! bool) {
    throw ArgumentError('track must be true or false');
  }
  if (author != null &&
      (author is! String || author.trim().isEmpty || author.length > 255)) {
    throw ArgumentError('author must be a name of 1–255 characters');
  }
  final clean = Map<String, Object?>.of(values)..remove('track');
  if (!hasCommentAuthor) clean.remove('author');
  final tracked = (track as bool?) ?? doc.trackRevisions;
  final previous = _active;
  try {
    if (!tracked || _notRecorded.contains(op)) {
      _active = null;
      applyStep(doc, clean, resolveAsset: resolveAsset);
    } else {
      _active = _Tracking((author as String?)?.trim() ?? 'CrispOffice');
      _tracked(doc, clean, resolveAsset);
    }
  } finally {
    _active = previous;
  }
}

/// A step run from inside a composite operation, with the same tracking.
void applyNestedWordStep(
  WmlDocument doc,
  Map<String, Object?> values, {
  OfficeMacroAssetResolver? resolveAsset,
}) {
  if (_active == null) {
    applyStep(doc, values, resolveAsset: resolveAsset);
  } else {
    _tracked(doc, values, resolveAsset);
  }
}

void _tracked(
  WmlDocument doc,
  Map<String, Object?> values,
  OfficeMacroAssetResolver? resolveAsset,
) {
  final op = values['op'];
  switch (op) {
    case 'replaceText':
      _replace(doc, values, resolveAsset);
    case 'runFormat':
      _runFormat(doc, values, resolveAsset);
    case 'paragraphInsert':
      final s = StepInput(values);
      final section = s.item('section', doc.sections, fallback: 0);
      final at = s.integer(
        'index',
        fallback: section.blocks.length,
        max: section.blocks.length,
      );
      applyStep(doc, values, resolveAsset: resolveAsset);
      final paragraph = section.blocks[at] as WmlParagraph;
      if (paragraph.text.isNotEmpty) {
        _record(
          doc,
          WmlRevisionKind.insert,
          paragraph,
          0,
          paragraph.text.length,
        );
      }
    case 'paragraphMove':
      _move(doc, values);
    case 'paragraphDelete':
      // The paragraph stays until the deletion is accepted.
      final paragraph = selectWordParagraph(doc, values);
      if (paragraph.text.isEmpty) {
        throw ArgumentError(
          'An empty paragraph cannot be deleted as a tracked change; pass '
          '"track": false',
        );
      }
      StepInput(values).fields(const ['op', 'paragraph']);
      _record(doc, WmlRevisionKind.delete, paragraph, 0, paragraph.text.length);
    case final String name when _paragraphFormatting.contains(name):
      final paragraph = selectWordParagraph(doc, values);
      final before = _propertiesXml(
        WordSerializer().paragraphPropertiesXml(paragraph.properties),
        'pPr',
      );
      applyStep(doc, values, resolveAsset: resolveAsset);
      final hasChange = _revisionsOf(
        doc,
        paragraph,
      ).any((r) => r.kind == WmlRevisionKind.paragraphFormat);
      // Word keeps one paragraph property change: the oldest formatting.
      if (!hasChange) {
        _record(
          doc,
          WmlRevisionKind.paragraphFormat,
          paragraph,
          0,
          paragraph.text.length,
          previousXml: before,
        );
      }
    case final String name when _composite.contains(name):
      if (!applyWordReviewStep(doc, values, resolveAsset: resolveAsset)) {
        applyWordContentControlStep(doc, values);
      }
    default:
      throw ArgumentError(
        '$op cannot be recorded as a tracked change. Pass "track": false to '
        'make it directly, or turn tracking off with trackChanges.',
      );
  }
}

void _replace(
  WmlDocument doc,
  Map<String, Object?> values,
  OfficeMacroAssetResolver? resolveAsset,
) {
  final paragraph = selectWordParagraph(doc, values);
  final s = StepInput(values);
  final length = paragraph.text.length;
  final start = s.integer('start', fallback: 0, max: length);
  final end = s.integer('end', fallback: length, min: start, max: length);
  final text = s.string('text');
  final removed = paragraph.text.substring(start, end);
  if (text.isNotEmpty) {
    // The new text goes after the deleted text, as Word shows a replacement.
    applyStep(doc, {
      ...values,
      'start': end,
      'end': end,
      'text': text,
    }, resolveAsset: resolveAsset);
  } else {
    // Still validate the range: atomic fields and surrogate pairs.
    applyStep(doc, {
      ...values,
      'start': start,
      'end': start,
      'text': '',
    }, resolveAsset: resolveAsset);
  }
  if (removed.isNotEmpty) {
    _record(doc, WmlRevisionKind.delete, paragraph, start, end);
  }
  if (text.isNotEmpty) {
    _record(doc, WmlRevisionKind.insert, paragraph, end, end + text.length);
  }
}

/// A tracked move: the paragraph stays where it was as "moved from" and a
/// copy appears at the target as "moved to"; accepting keeps the copy.
void _move(WmlDocument doc, Map<String, Object?> values) {
  final (source, target, index) = wordMoveTarget(doc, values);
  if (source.text.isEmpty) {
    throw ArgumentError(
      'An empty paragraph cannot be moved as a tracked change; pass '
      '"track": false',
    );
  }
  final copy = WmlClone.block(source) as WmlParagraph;
  target.insert(index(), copy);
  final tracking = _active!;
  final name = 'move${DateTime.now().microsecondsSinceEpoch % 100000000}';
  final setting = doc.trackRevisions;
  for (final (kind, paragraph) in [
    (WmlRevisionKind.moveFrom, source),
    (WmlRevisionKind.moveTo, copy),
  ]) {
    final revision = WordRevisions.record(
      doc,
      kind: kind,
      paragraphIndex: -1,
      paragraph: paragraph,
      start: 0,
      end: paragraph.text.length,
      text: paragraph.text,
      author: tracking.author,
      moveName: name,
      moveStory: '/word/document.xml',
    );
    revision.dateIso = tracking.date;
    final range = kind == WmlRevisionKind.moveFrom ? 'moveFrom' : 'moveTo';
    final id = 1000000 + revision.id;
    final w = 'xmlns:w="${OfficeNamespaces.w}"';
    revision
      ..moveStartXml =
          '<w:${range}RangeStart $w w:id="$id" w:name="$name" '
          'w:author="${_attribute(tracking.author)}" w:date="${tracking.date}"/>'
      ..moveEndXml = '<w:${range}RangeEnd $w w:id="$id"/>';
  }
  doc.trackRevisions = setting;
}

String _attribute(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

void _runFormat(
  WmlDocument doc,
  Map<String, Object?> values,
  OfficeMacroAssetResolver? resolveAsset,
) {
  final paragraph = selectWordParagraph(doc, values);
  final s = StepInput(values);
  final length = paragraph.text.length;
  final start = s.integer('start', fallback: 0, max: length);
  final end = s.integer('end', fallback: length, min: start, max: length);
  final serializer = WordSerializer();
  final segments = <(int, int, String)>[];
  var at = 0;
  for (final run in paragraph.inlines.whereType<WmlRun>()) {
    final runEnd = at + run.text.length;
    final from = at < start ? start : at;
    final to = runEnd > end ? end : runEnd;
    if (to > from) {
      segments.add((
        from,
        to,
        _propertiesXml(serializer.runPropertiesXml(run.properties), 'rPr'),
      ));
    }
    at = runEnd;
  }
  applyStep(doc, values, resolveAsset: resolveAsset);
  final existing = _revisionsOf(
    doc,
    paragraph,
  ).where((r) => r.kind == WmlRevisionKind.runFormat).toList();
  for (final (from, to, xml) in segments) {
    // Keep the oldest formatting where a change is already recorded.
    if (existing.any((r) => r.start < to && r.end > from)) continue;
    _record(
      doc,
      WmlRevisionKind.runFormat,
      paragraph,
      from,
      to,
      previousXml: xml,
    );
  }
}

Iterable<WmlRevision> _revisionsOf(WmlDocument doc, WmlParagraph paragraph) =>
    doc.revisions.where(
      (r) => identical(WordRevisions.resolveParagraph(doc, r), paragraph),
    );

/// Records an insertion or deletion of [paragraph]'s text from [start] to
/// [end] when the current step is tracked; for steps that edit runs
/// themselves.
void recordWordTextRevision(
  WmlDocument doc,
  WmlParagraph paragraph,
  int start,
  int end, {
  required bool inserted,
}) {
  if (_active == null || start >= end) return;
  _record(
    doc,
    inserted ? WmlRevisionKind.insert : WmlRevisionKind.delete,
    paragraph,
    start,
    end,
  );
}

void _record(
  WmlDocument doc,
  WmlRevisionKind kind,
  WmlParagraph paragraph,
  int start,
  int end, {
  String? previousXml,
}) {
  final tracking = _active!;
  final setting = doc.trackRevisions;
  final revision = WordRevisions.record(
    doc,
    kind: kind,
    paragraphIndex: -1,
    paragraph: paragraph,
    start: start,
    end: end,
    text: paragraph.text.substring(start, end),
    author: tracking.author,
    previousPropertiesXml: previousXml,
  );
  revision.dateIso = tracking.date;
  // Recording a change does not switch the document's own setting.
  doc.trackRevisions = setting;
}

String _propertiesXml(String xml, String name) {
  final trimmed = xml.trim();
  final namespace = 'xmlns:w="${OfficeNamespaces.w}"';
  if (trimmed.isEmpty) return '<w:$name $namespace/>';
  if (trimmed.contains('xmlns:w=')) return trimmed;
  return trimmed.replaceFirst('<w:$name', '<w:$name $namespace');
}
