import 'package:quds_office_engine/quds_office_engine.dart';

import 'step_input.dart';
import 'word_tracking.dart';

/// Filling content controls (Word's form and template fields).
const wordContentControlOperations = <String, List<String>>{
  'contentControlText': ['control', 'tag', 'alias', 'text'],
};

/// One content control in body order: inline (a span of a paragraph) or a
/// block around paragraphs and tables.
typedef WordControl = ({
  WmlContentControlData data,
  WmlParagraph? paragraph,
  int start,
  int end,
  WmlContentControlBlock? block,
});

/// Content controls of the body, in reading order, as `inspect` lists them.
List<WordControl> wordContentControls(WmlDocument doc) {
  final result = <WordControl>[];
  for (final section in doc.sections) {
    for (final block in WordTree.descendants(section.blocks)) {
      if (block is WmlContentControlBlock) {
        result.add((
          data: block.control,
          paragraph: null,
          start: 0,
          end: 0,
          block: block,
        ));
      } else if (block is WmlParagraph) {
        for (final span in WordContentControls.spans(block)) {
          result.add((
            data: span.control,
            paragraph: block,
            start: span.start,
            end: span.end,
            block: null,
          ));
        }
      }
    }
  }
  return result;
}

/// The kind of a control from its `w:sdtPr`.
String wordContentControlKind(WmlContentControlData data) {
  final xml = data.xml;
  bool has(String name) => RegExp('<(?:\\w+:)?$name\\b').hasMatch(xml);
  if (has('checkbox')) return 'checkbox';
  if (has('picture')) return 'picture';
  if (has('dropDownList')) return 'dropDownList';
  if (has('comboBox')) return 'comboBox';
  if (has('date')) return 'date';
  if (has('richText')) return 'richText';
  if (has('docPartObj') || has('docPartList')) return 'buildingBlock';
  if (has('group')) return 'group';
  return has('text') ? 'text' : 'richText';
}

/// Whether the control still shows its placeholder text.
bool wordContentControlShowsPlaceholder(WmlContentControlData data) =>
    RegExp(r'<(?:\w+:)?showingPlcHdr\b').hasMatch(data.xml);

/// Text of a control.
String wordContentControlText(WordControl control) {
  if (control.paragraph != null) {
    return control.paragraph!.text.substring(control.start, control.end);
  }
  return [
    for (final p in WordTree.paragraphs(control.block!.blocks)) p.text,
  ].join('\n');
}

/// Applies a [wordContentControlOperations] step; false for other ops.
bool applyWordContentControlStep(WmlDocument doc, Map<String, Object?> values) {
  if (values['op'] != 'contentControlText') return false;
  final s = StepInput(values)
    ..fields(wordContentControlOperations.values.first);
  final text = s.string('text');
  if (text.length > 100000) throw ArgumentError('text is too long');
  final all = wordContentControls(doc);
  final List<WordControl> targets;
  if (s.has('control')) {
    targets = [s.item('control', all)];
  } else if (s.has('tag') || s.has('alias')) {
    final tag = s.has('tag') ? s.string('tag') : null;
    final alias = s.has('alias') ? s.string('alias') : null;
    // Every control with this tag is filled, like Word's data binding.
    targets = [
      for (final c in all)
        if ((tag == null || c.data.tag == tag) &&
            (alias == null || c.data.alias == alias))
          c,
    ];
    if (targets.isEmpty) {
      throw ArgumentError('No content control has this tag or title');
    }
  } else {
    throw ArgumentError('Name the control by index, tag or alias');
  }
  for (final target in targets) {
    final kind = wordContentControlKind(target.data);
    if (const {
      'checkbox',
      'picture',
      'group',
      'buildingBlock',
    }.contains(kind)) {
      throw UnsupportedError('A $kind content control does not take text');
    }
  }
  final paragraphs = doc.paragraphs.toList();
  // Inline controls last-first, so earlier offsets in a paragraph hold.
  final ordered = [...targets]
    ..sort((x, y) {
      final px = paragraphs.indexOf(x.paragraph ?? _first(x.block!));
      final py = paragraphs.indexOf(y.paragraph ?? _first(y.block!));
      return px != py ? py.compareTo(px) : y.start.compareTo(x.start);
    });
  for (final target in ordered) {
    if (target.paragraph case final paragraph?) {
      _fillSpan(doc, paragraph, target.data, text.replaceAll('\n', ' '));
    } else {
      final block = target.block!;
      final inside = WordTree.paragraphs(block.blocks).toList();
      if (inside.isEmpty) {
        block.blocks.add(WmlParagraph());
        inside.add(block.blocks.last as WmlParagraph);
      }
      final first = inside.first;
      final index = doc.paragraphs.toList().indexOf(first);
      for (final extra in inside.skip(1).toList().reversed) {
        applyNestedWordStep(doc, {
          'op': 'paragraphDelete',
          'paragraph': doc.paragraphs.toList().indexOf(extra),
        });
      }
      _fillParagraph(doc, first, index, text.replaceAll('\n', ' '));
      final data = _withoutPlaceholder(block.control);
      if (!identical(data, block.control)) {
        final found = WordTree.locate(doc, block)!;
        found.parent[found.index] = WmlContentControlBlock(
          control: data,
          blocks: block.blocks,
        );
      }
    }
  }
  return true;
}

WmlParagraph _first(WmlContentControlBlock block) =>
    WordTree.paragraphs(block.blocks).firstOrNull ?? WmlParagraph();

/// Filled text loses the grey placeholder style.
void _plainRuns(WmlParagraph paragraph, int start, int end) {
  var offset = 0;
  for (final run in paragraph.inlines.whereType<WmlRun>()) {
    final runEnd = offset + run.text.length;
    if (runEnd > start &&
        offset < end &&
        run.properties.styleId == 'PlaceholderText') {
      run.properties.styleId = null;
    }
    offset = runEnd;
  }
}

/// The control data without `w:showingPlcHdr`, or [data] itself.
WmlContentControlData _withoutPlaceholder(WmlContentControlData data) {
  if (!wordContentControlShowsPlaceholder(data)) return data;
  return WmlContentControlData(
    xml: data.xml.replaceAll(RegExp(r'<(?:\w+:)?showingPlcHdr\b[^>]*/>'), ''),
    sourcePartUri: data.sourcePartUri,
    relationships: data.relationships,
    alias: data.alias,
    tag: data.tag,
    id: data.id,
  );
}

void _clearPlaceholder(List<WmlInline> inlines, WmlContentControlData data) {
  final replacement = _withoutPlaceholder(data);
  if (identical(replacement, data)) return;
  for (var i = 0; i < inlines.length; i++) {
    final inline = inlines[i];
    if (inline is WmlContentControlBoundary &&
        identical(inline.control, data)) {
      inlines[i] = WmlContentControlBoundary(
        control: replacement,
        start: inline.start,
      );
    }
  }
}

/// Replaces the content between [control]'s own boundaries in [paragraph]:
/// by offsets alone, nested and neighbouring empty controls at the same
/// position would be ambiguous. Tracked, the old content stays as a
/// deletion before the new text.
void _fillSpan(
  WmlDocument doc,
  WmlParagraph paragraph,
  WmlContentControlData control,
  String text,
) {
  final inlines = paragraph.inlines;
  final open = inlines.indexWhere(
    (i) =>
        i is WmlContentControlBoundary &&
        i.start &&
        identical(i.control, control),
  );
  final close = inlines.indexWhere(
    (i) =>
        i is WmlContentControlBoundary &&
        !i.start &&
        identical(i.control, control),
  );
  if (open < 0 || close <= open) {
    throw StateError('The content control has no boundaries');
  }
  if (!WordContentControls.hasContent(control)) {
    throw UnsupportedError('This content control has no content slot');
  }
  final inside = inlines.sublist(open + 1, close);
  if (inside.any((i) => i is! WmlRun && i is! WmlContentControlBoundary)) {
    throw UnsupportedError(
      'The content control holds fields, pictures or other objects',
    );
  }
  final offset = _textBefore(paragraph, open);
  final removed = inside.whereType<WmlRun>().fold<int>(
    0,
    (n, run) => n + run.text.length,
  );
  final template = inside.whereType<WmlRun>().firstOrNull;
  final properties = template?.properties.copy() ?? WmlRunProps();
  if (properties.styleId == 'PlaceholderText') properties.styleId = null;
  final run = WmlRun(text: text, properties: properties);
  final tracked = wordTrackingActive;
  if (tracked && inside.any((i) => i is WmlContentControlBoundary)) {
    throw UnsupportedError(
      'This content control holds nested controls, whose text cannot be '
      'deleted as a tracked change; pass "track": false',
    );
  }
  if (tracked) {
    inlines.insert(close, run);
  } else {
    inlines
      ..removeRange(open + 1, close)
      ..insert(open + 1, run);
  }
  _clearPlaceholder(inlines, control);
  if (tracked) {
    final end = offset + removed;
    recordWordTextRevision(doc, paragraph, offset, end, inserted: false);
    recordWordTextRevision(
      doc,
      paragraph,
      end,
      end + text.length,
      inserted: true,
    );
  }
}

/// A whole paragraph inside a block control gets [text].
void _fillParagraph(
  WmlDocument doc,
  WmlParagraph paragraph,
  int index,
  String text,
) {
  applyNestedWordStep(doc, {
    'op': 'replaceText',
    'paragraph': index,
    'start': 0,
    'end': paragraph.text.length,
    'text': text,
  });
  _plainRuns(paragraph, 0, paragraph.text.length);
}

int _textBefore(WmlParagraph paragraph, int inlineIndex) {
  final copy = WmlParagraph(
    properties: paragraph.properties,
    inlines: paragraph.inlines.sublist(0, inlineIndex),
  );
  return copy.text.length;
}
