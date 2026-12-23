import 'dart:convert';

import 'package:quds_office_engine/quds_office_engine.dart';

import 'step_input.dart';
import 'word_header_footer_guard.dart';
import 'word_tracking.dart';

/// Search, review, citation and document-level operations. Text edits are
/// delegated to `replaceText` and `runFormat`, so they keep those operations'
/// guards for fields, notes, surrogate pairs and revision offsets.
const wordReviewOperations = <String, List<String>>{
  'findReplace': [
    'find',
    'replace',
    'regex',
    'matchCase',
    'wholeWord',
    'scope',
    'match',
    'format',
    'limit',
  ],
  'fillPlaceholders': ['data', 'open', 'close', 'allowMissing', 'scope'],
  'replaceUnderHeading': ['heading', 'paragraphs', 'style'],
  'pageBreak': ['paragraph', 'offset'],
  'tableDelete': ['table'],
  'watermark': ['text', 'file', 'width', 'height', 'washout'],
  'trackChanges': ['enabled'],
  'revisionAccept': ['id'],
  'revisionReject': ['id'],
  'documentProperties': [
    'title',
    'subject',
    'creator',
    'keywords',
    'description',
    'category',
    'company',
    'lastModifiedBy',
  ],
  'citationInsert': [
    'paragraph',
    'offset',
    'items',
    'text',
    'citationId',
    'noteIndex',
    'style',
    'locale',
  ],
  'citationUpdate': ['citation', 'items', 'text'],
  'citationDelete': ['citation'],
  'citationUnlink': ['citation'],
  'bibliographyInsert': ['section', 'index', 'text', 'style', 'locale'],
  'bibliographyUpdate': ['bibliography', 'text'],
};

/// Where [WordFind] looks.
enum WordFindScope { body, notes, headers, comments, all }

/// One query for [WordFind.find] and the `findReplace` operation.
final class WordFindQuery {
  WordFindQuery({
    this.find = '',
    this.regex = false,
    this.matchCase = false,
    this.wholeWord = false,
    this.scope = WordFindScope.body,
    this.match = const {},
  }) {
    if (find.length > 1000 || (find.isEmpty && (match.isEmpty || regex))) {
      throw ArgumentError(
        'Provide literal text or a nonempty formatting filter.',
      );
    }
    final unknown = match.keys.toSet().difference(_matchKeys);
    if (unknown.isNotEmpty) {
      throw ArgumentError('Unknown match keys: ${unknown.join(', ')}');
    }
    for (final entry in match.entries) {
      final valid = switch (entry.key) {
        'bold' || 'italic' || 'underline' || 'strike' => entry.value is bool,
        'heading' =>
          entry.value is bool ||
              (entry.value is int &&
                  (entry.value as int) >= 1 &&
                  (entry.value as int) <= 9),
        'size' =>
          entry.value is num &&
              (entry.value as num).isFinite &&
              (entry.value as num) > 0 &&
              (entry.value as num) <= 1638,
        _ =>
          entry.value is String &&
              (entry.value as String).trim().isNotEmpty &&
              (entry.value as String).length <= 256,
      };
      if (!valid) {
        throw ArgumentError('Invalid formatting value for ${entry.key}.');
      }
    }
    final source = regex ? find : RegExp.escape(find);
    try {
      pattern = RegExp(
        wholeWord
            ? r'(?<![\p{L}\p{N}_])(?:' + source + r')(?![\p{L}\p{N}_])'
            : source,
        caseSensitive: matchCase,
        unicode: true,
      );
    } on FormatException catch (error) {
      throw ArgumentError('Invalid regular expression: ${error.message}');
    }
  }

  /// Builds a query from operation or tool arguments.
  factory WordFindQuery.fromArguments(Map<String, Object?> values) {
    final s = StepInput({'op': 'find', ...values});
    final match = values['match'];
    if (match != null && match is! Map) {
      throw ArgumentError('match must be an object');
    }
    return WordFindQuery(
      find: s.string('find', fallback: ''),
      regex: s.boolean('regex', fallback: false),
      matchCase: s.boolean('matchCase', fallback: false),
      wholeWord: s.boolean('wholeWord', fallback: false),
      scope: WordFindScope.values.byName(s.string('scope', fallback: 'body')),
      match: match == null ? const {} : Map<String, Object?>.from(match as Map),
    );
  }

  static const _matchKeys = {
    'bold',
    'italic',
    'underline',
    'strike',
    'font',
    'size',
    'color',
    'highlight',
    'style',
    'paragraphStyle',
    'heading',
  };

  final String find;
  final bool regex;
  final bool matchCase;
  final bool wholeWord;
  final WordFindScope scope;

  /// Formatting every matched character must have: `bold`, `italic`,
  /// `underline`, `strike` (booleans), `font`, `color`, `highlight` (strings),
  /// `size` (points), `style` (character or paragraph style id or name),
  /// `paragraphStyle`, `heading` (level, or true for any heading).
  final Map<String, Object?> match;
  late final RegExp pattern;
}

/// One match: the story selector and paragraph index that `replaceText` and
/// `runFormat` accept, the UTF-16 offsets and the matched text.
final class WordFindMatch {
  const WordFindMatch({
    required this.story,
    required this.paragraph,
    required this.start,
    required this.end,
    required this.text,
    required this.context,
    this.groups = const [],
  });

  final Map<String, Object?> story;
  final int paragraph;
  final int start;
  final int end;
  final String text;
  final String context;
  final List<String?> groups;

  Map<String, Object?> toJson() => {
    ...story,
    'paragraph': paragraph,
    'start': start,
    'end': end,
    'text': text,
    'context': context,
  };
}

/// Text search over a Word document, optionally restricted by formatting.
abstract final class WordFind {
  /// The stories [scope] covers, as (selector, paragraphs).
  static Iterable<(Map<String, Object?>, List<WmlParagraph>)> stories(
    WmlDocument doc,
    WordFindScope scope,
  ) sync* {
    final all = scope == WordFindScope.all;
    if (all || scope == WordFindScope.body) {
      yield (const <String, Object?>{}, doc.paragraphs.toList());
    }
    if (all || scope == WordFindScope.notes) {
      for (final (story, notes) in [
        ('footnote', doc.footnotes),
        ('endnote', doc.endnotes),
      ]) {
        for (final note in notes) {
          if (note.id < 1) continue; // separators
          yield (
            {'story': story, 'note': note.id},
            note.allParagraphs.toList(),
          );
        }
      }
    }
    if (all || scope == WordFindScope.headers) {
      for (final (index, section) in doc.sections.indexed) {
        for (final story in const [
          'header',
          'footer',
          'firstHeader',
          'firstFooter',
          'evenHeader',
          'evenFooter',
        ]) {
          List<WmlParagraph> paragraphs;
          try {
            paragraphs = editableWordHeaderFooterParagraphs(
              doc,
              section,
              story,
            );
          } on Object {
            continue;
          }
          if (paragraphs.isEmpty) continue;
          yield ({'story': story, 'section': index}, paragraphs);
        }
      }
    }
    if (all || scope == WordFindScope.comments) {
      for (final comment in doc.comments) {
        yield (
          {'story': 'comment', 'comment': comment.id},
          comment.paragraphs.toList(),
        );
      }
    }
  }

  /// Every match of [query], in document order, at most [limit].
  static List<WordFindMatch> find(
    WmlDocument doc,
    WordFindQuery query, {
    int limit = 1000,
  }) {
    final result = <WordFindMatch>[];
    // Text deleted as a tracked change is still in the paragraph, but it is
    // no longer part of the document.
    final deleted = <WmlParagraph, List<WmlRevision>>{};
    for (final revision in doc.revisions) {
      if (revision.kind != WmlRevisionKind.delete &&
          revision.kind != WmlRevisionKind.moveFrom) {
        continue;
      }
      final paragraph = WordRevisions.resolveParagraph(doc, revision);
      if (paragraph != null) {
        (deleted[paragraph] ??= []).add(revision);
      }
    }
    for (final (story, paragraphs) in stories(doc, query.scope)) {
      for (final (index, paragraph) in paragraphs.indexed) {
        final gone = deleted[paragraph] ?? const <WmlRevision>[];
        for (final match in _paragraphRanges(doc, paragraph, query)) {
          if (gone.any((r) => r.start < match.end && r.end > match.start)) {
            continue;
          }
          result.add(
            WordFindMatch(
              story: story,
              paragraph: index,
              start: match.start,
              end: match.end,
              text: paragraph.text.substring(match.start, match.end),
              context: _context(paragraph.text, match.start, match.end),
              groups: match.groups,
            ),
          );
          if (result.length >= limit) return result;
        }
      }
    }
    return result;
  }

  static Iterable<({int start, int end, List<String?> groups})>
  _paragraphRanges(
    WmlDocument doc,
    WmlParagraph paragraph,
    WordFindQuery query,
  ) sync* {
    final text = paragraph.text;
    if (text.isEmpty || !_paragraphMatchesFilter(doc, paragraph, query.match)) {
      return;
    }
    final runs = _segments(paragraph);
    if (query.find.isEmpty) {
      for (final segment in runs) {
        if (!segment.run.isAtomic &&
            segment.run.text.trim().isNotEmpty &&
            _runMatches(doc, segment.run, query.match)) {
          yield (start: segment.start, end: segment.end, groups: const []);
        }
      }
      return;
    }
    for (final match in query.pattern.allMatches(text)) {
      if (match.end == match.start) continue;
      final covered = runs.where(
        (r) => r.end > match.start && r.start < match.end,
      );
      // Fields, note marks and other atomic results are never split.
      if (covered.any((r) => r.run.isAtomic)) continue;
      if (!covered.every((r) => _runMatches(doc, r.run, query.match))) {
        continue;
      }
      yield (
        start: match.start,
        end: match.end,
        groups: [for (var i = 0; i <= match.groupCount; i++) match[i]],
      );
    }
  }

  static List<({int start, int end, WmlRun run})> _segments(
    WmlParagraph paragraph,
  ) {
    final result = <({int start, int end, WmlRun run})>[];
    var at = 0;
    for (final run in paragraph.inlines.whereType<WmlRun>()) {
      final length = run.text.length;
      if (length > 0) result.add((start: at, end: at + length, run: run));
      at += length;
    }
    return result;
  }

  static bool _paragraphMatchesFilter(
    WmlDocument doc,
    WmlParagraph paragraph,
    Map<String, Object?> match,
  ) {
    final style = WordStyles.ofParagraph(paragraph, document: doc);
    final paragraphStyle = match['paragraphStyle'];
    if (paragraphStyle != null && !_sameStyle(style, paragraphStyle)) {
      return false;
    }
    final heading = match['heading'];
    if (heading != null) {
      final level =
          paragraph.properties.headingLevel ??
          WordToc.headingLevelOf(paragraph);
      if (heading == true && (level == null || level < 1)) return false;
      if (heading == false && level != null && level > 0) return false;
      if (heading is num && level != heading) return false;
    }
    return true;
  }

  static bool _sameStyle(WmlStyle style, Object? wanted) {
    if (wanted is! String) throw ArgumentError('style must be a string');
    final value = wanted.toLowerCase();
    return style.id.toLowerCase() == value || style.name.toLowerCase() == value;
  }

  static bool _runMatches(
    WmlDocument doc,
    WmlRun run,
    Map<String, Object?> match,
  ) {
    final p = run.properties;
    bool flag(String key, bool actual) {
      final wanted = match[key];
      if (wanted == null) return true;
      if (wanted is! bool) throw ArgumentError('match.$key must be a boolean');
      return wanted == actual;
    }

    if (!flag('bold', p.bold) ||
        !flag('italic', p.italic) ||
        !flag('strike', p.strike) ||
        !flag('underline', p.underline != WmlUnderline.none)) {
      return false;
    }
    final font = match['font'];
    if (font is String && p.asciiFont.toLowerCase() != font.toLowerCase()) {
      return false;
    }
    final size = match['size'];
    if (size is num && p.fontSizeHalfPoints != (size * 2).round()) {
      return false;
    }
    String norm(String value) => value.replaceFirst('#', '').toUpperCase();
    final color = match['color'];
    if (color is String && norm(p.color) != norm(color)) return false;
    final highlight = match['highlight'];
    if (highlight is String && norm(p.highlight ?? '') != norm(highlight)) {
      return false;
    }
    final style = match['style'];
    if (style != null) {
      if (style is! String) throw ArgumentError('match.style must be a string');
      final id = p.styleId;
      final character = id == null ? null : WordStyles.byId(id, document: doc);
      if (!(id?.toLowerCase() == style.toLowerCase() ||
          (character != null && _sameStyle(character, style)))) {
        return false;
      }
    }
    return true;
  }

  static String _context(String text, int start, int end) {
    final from = (start - 40).clamp(0, text.length);
    final to = (end + 40).clamp(0, text.length);
    return '${from > 0 ? '…' : ''}${text.substring(from, to)}'
        '${to < text.length ? '…' : ''}';
  }

  /// [replacement] with `$0`–`$9` and `${name}` from a regex match; `$$` is `$`.
  static String expand(String replacement, List<String?> groups) {
    if (!replacement.contains(r'$')) return replacement;
    return replacement.replaceAllMapped(RegExp(r'\$(\$|\d)'), (m) {
      if (m[1] == r'$') return r'$';
      final index = int.parse(m[1]!);
      return index < groups.length ? groups[index] ?? '' : '';
    });
  }
}

/// Applies one review operation, or returns false for another family.
bool applyWordReviewStep(
  WmlDocument doc,
  Map<String, Object?> values, {
  OfficeMacroAssetResolver? resolveAsset,
}) {
  final s = StepInput(values);
  final op = s.string('op');
  final fields = wordReviewOperations[op];
  if (fields == null) return false;
  s.fields(fields);
  switch (op) {
    case 'findReplace':
      _findReplace(doc, s, values, resolveAsset);
    case 'fillPlaceholders':
      _fillPlaceholders(doc, s, values, resolveAsset);
    case 'replaceUnderHeading':
      _replaceUnderHeading(doc, s, values, resolveAsset);
    case 'pageBreak':
      final paragraph = s.integer('paragraph');
      final target = s.item('paragraph', doc.paragraphs);
      final length = target.text.length;
      final offset = s.integer('offset', fallback: 0, max: length);
      var breakAt = paragraph;
      if (offset > 0) {
        if (offset == length) {
          applyNestedWordStep(doc, {
            'op': 'paragraphInsert',
            'section': _sectionOf(doc, target),
            'index': _indexInSection(doc, target) + 1,
            'text': '',
          });
        } else {
          applyNestedWordStep(doc, {
            'op': 'paragraphSplit',
            'paragraph': paragraph,
            'offset': offset,
          });
        }
        breakAt = paragraph + 1;
      }
      applyNestedWordStep(doc, {
        'op': 'paragraphFormat',
        'paragraph': breakAt,
        'pageBreakBefore': true,
      });
    case 'tableDelete':
      final table = s.item('table', [
        for (final section in doc.sections)
          ...WordTree.descendants(section.blocks).whereType<WmlTable>(),
      ]);
      final found = WordTree.locate(doc, table);
      if (found == null) throw ArgumentError('Table is not in a story');
      final parent = found.parent;
      final at = found.index;
      parent.removeAt(at);
      // A cell, and the end of a section, must keep a paragraph.
      if (parent.isEmpty || (at == parent.length && parent.last is WmlTable)) {
        parent.add(WmlParagraph());
      }
    case 'watermark':
      final text = values['text'];
      if (text != null && (text is! String || text.length > 200)) {
        throw ArgumentError('text must be a string of at most 200 characters');
      }
      if (s.has('file')) {
        _imageWatermark(doc, s, resolveAsset);
        if (text != null) doc.watermark = (text as String).trim();
      } else {
        doc.watermark = (text as String?)?.trim() ?? '';
        if (doc.watermark.isEmpty) {
          // Removing the watermark removes picture watermarks too.
          for (final section in doc.sections) {
            _removeImageWatermark(section);
          }
        }
      }
    case 'trackChanges':
      doc.trackRevisions = s.boolean('enabled');
    case 'revisionAccept' || 'revisionReject':
      final accept = op == 'revisionAccept';
      if (!s.has('id') || values['id'] == null) {
        accept ? WordRevisions.acceptAll(doc) : WordRevisions.rejectAll(doc);
      } else {
        final id = s.integer('id');
        final revision = doc.revisions.where((r) => r.id == id).firstOrNull;
        if (revision == null) throw ArgumentError('Unknown revision id: $id');
        accept
            ? WordRevisions.accept(doc, revision)
            : WordRevisions.reject(doc, revision);
      }
    case 'documentProperties':
      final p = doc.properties;
      String text(String key) {
        final value = s.string(key);
        if (value.length > 4000) throw ArgumentError('$key is too long');
        return value;
      }

      if (s.has('title')) p.title = text('title');
      if (s.has('subject')) p.subject = text('subject');
      if (s.has('creator')) p.creator = text('creator');
      if (s.has('keywords')) p.keywords = text('keywords');
      if (s.has('description')) p.description = text('description');
      if (s.has('category')) p.category = text('category');
      if (s.has('company')) p.company = text('company');
      if (s.has('lastModifiedBy')) p.lastModifiedBy = text('lastModifiedBy');
    case 'citationInsert':
      _ensureZoteroPreferences(doc, s);
      final paragraph = s.item('paragraph', doc.paragraphs);
      final offset = s.integer(
        'offset',
        fallback: paragraph.text.length,
        max: paragraph.text.length,
      );
      WordZotero.insertCitation(
        paragraph,
        _citation(s, values, existingIds: _citationIds(doc)),
        index: offset,
      );
    case 'citationUpdate':
      final field = _field(doc, s, ZoteroFieldKind.citation, 'citation');
      final current = field.citation!;
      final citation = _citation(s, {
        'citationId': current.toJson()['citationID'],
        if (!s.has('items')) 'items': current.toJson()['citationItems'],
        ...values,
      }, existingIds: const {});
      WordZotero.updateCitation(field, citation);
    case 'citationDelete':
      WordZotero.delete(_field(doc, s, ZoteroFieldKind.citation, 'citation'));
    case 'citationUnlink':
      WordZotero.unlink(_field(doc, s, ZoteroFieldKind.citation, 'citation'));
    case 'bibliographyInsert':
      _ensureZoteroPreferences(doc, s);
      final section = s.item('section', doc.sections, fallback: 0);
      final at = s.integer(
        'index',
        fallback: section.blocks.length,
        max: section.blocks.length,
      );
      section.blocks.insert(
        at,
        WordZotero.bibliography(text: _bibliographyText(s)),
      );
    case 'bibliographyUpdate':
      WordZotero.updateBibliography(
        _field(doc, s, ZoteroFieldKind.bibliography, 'bibliography'),
        text: _bibliographyText(s),
      );
  }
  return true;
}

void _findReplace(
  WmlDocument doc,
  StepInput s,
  Map<String, Object?> values,
  OfficeMacroAssetResolver? resolveAsset,
) {
  final query = WordFindQuery.fromArguments({
    for (final key in const [
      'find',
      'regex',
      'matchCase',
      'wholeWord',
      'scope',
      'match',
    ])
      if (values.containsKey(key)) key: values[key],
  });
  if (query.find.isEmpty) {
    throw ArgumentError('Find and replace requires text.');
  }
  final replace = s.has('replace') ? s.string('replace') : null;
  final format = values['format'];
  if (format != null && format is! Map) {
    throw ArgumentError('format must be an object of runFormat arguments');
  }
  final formatting = format == null
      ? const <String, Object?>{}
      : Map<String, Object?>.from(format as Map);
  const reserved = {
    'paragraph',
    'start',
    'end',
    'story',
    'section',
    'note',
    'comment',
    'table',
    'row',
    'column',
  };
  if (formatting.keys.any(reserved.contains)) {
    throw ArgumentError('format must not select a paragraph or story');
  }
  if (replace == null && formatting.isEmpty) {
    throw ArgumentError('findReplace needs replace, format or both');
  }
  final limit = s.integer('limit', fallback: 10000, min: 1, max: 100000);
  final matches = WordFind.find(doc, query, limit: limit);
  // Last match first, so earlier offsets stay valid.
  for (final match in matches.reversed) {
    final story = match.story;
    var end = match.end;
    if (replace != null) {
      final text = query.regex
          ? WordFind.expand(replace, match.groups)
          : replace;
      applyNestedWordStep(doc, {
        'op': 'replaceText',
        ...story,
        'paragraph': match.paragraph,
        'start': match.start,
        'end': match.end,
        'text': text,
      }, resolveAsset: resolveAsset);
      end = match.start + text.length;
    }
    if (formatting.isNotEmpty && end > match.start) {
      applyNestedWordStep(doc, {
        'op': 'runFormat',
        ...story,
        'paragraph': match.paragraph,
        'start': match.start,
        'end': end,
        ...formatting,
      }, resolveAsset: resolveAsset);
    }
  }
}

int _sectionOf(WmlDocument doc, WmlParagraph paragraph) {
  for (final (index, section) in doc.sections.indexed) {
    if (section.blocks.contains(paragraph)) return index;
  }
  throw ArgumentError('A page break needs a top-level body paragraph');
}

int _indexInSection(WmlDocument doc, WmlParagraph paragraph) =>
    doc.sections[_sectionOf(doc, paragraph)].blocks.indexOf(paragraph);

Set<String> _citationIds(WmlDocument doc) => {
  for (final field in WordZotero.fields(doc))
    if (field.citation?.toJson()['citationID'] case final String id) id,
};

ZoteroCitation _citation(
  StepInput s,
  Map<String, Object?> values, {
  required Set<String> existingIds,
}) {
  final items = values['items'];
  if (items is! List || items.isEmpty || items.length > 1000) {
    throw ArgumentError(
      'items must list 1–1000 citation items: {id or uris, itemData, '
      'locator, label, prefix, suffix}',
    );
  }
  final text = s.string('text');
  if (text.length > 10000) throw ArgumentError('text is too long');
  var id = values['citationId'];
  if (id != null && id is! String) {
    throw ArgumentError('citationId must be a string');
  }
  if (id == null) {
    final random = DateTime.now().microsecondsSinceEpoch;
    var n = 0;
    do {
      id = (random + n++).toRadixString(36).toUpperCase();
    } while (existingIds.contains(id));
  }
  try {
    return ZoteroCitation(
      citationId: id as String,
      items: [
        for (final item in items)
          if (item is Map)
            _citationItem(Map<String, dynamic>.from(item))
          else
            throw ArgumentError('Every citation item must be an object'),
      ],
      plainCitation: text,
      noteIndex: s.integer('noteIndex', fallback: 0, max: 100000),
    );
  } on FormatException catch (error) {
    throw ArgumentError(error.message);
  }
}

ZoteroCitationItem _citationItem(Map<String, dynamic> item) {
  final uris = item['uris'];
  final data = item['itemData'];
  if (item['id'] == null && uris is List && uris.isNotEmpty && data is Map) {
    return ZoteroCitationItem.fromCsl(
      itemData: Map<String, dynamic>.from(data),
      uris: uris.cast<String>(),
      locator: item['locator'] as String?,
      label: item['label'] as String?,
      prefix: item['prefix'] as String?,
      suffix: item['suffix'] as String?,
      suppressAuthor: item['suppress-author'] == true,
      authorOnly: item['author-only'] == true,
    );
  }
  return ZoteroCitationItem.fromJson(item);
}

WmlZoteroField _field(
  WmlDocument doc,
  StepInput s,
  ZoteroFieldKind kind,
  String key,
) {
  final fields = WordZotero.fields(doc).where((f) => f.kind == kind).toList();
  final field = s.item(key, fields);
  if (!field.isValid) {
    throw ArgumentError('This $key field has unreadable Zotero data');
  }
  return field;
}

String _bibliographyText(StepInput s) {
  final text = s.string('text');
  if (text.length > 200000) throw ArgumentError('text is too long');
  return text;
}

void _fillPlaceholders(
  WmlDocument doc,
  StepInput s,
  Map<String, Object?> values,
  OfficeMacroAssetResolver? resolveAsset,
) {
  final data = values['data'];
  if (data is! Map || data.isEmpty || data.length > 10000) {
    throw ArgumentError('data must map 1–10000 placeholder names to values');
  }
  final open = s.string('open', fallback: '{{');
  final close = s.string('close', fallback: '}}');
  if (open.isEmpty || close.isEmpty || open.length > 10 || close.length > 10) {
    throw ArgumentError('open and close must be 1–10 characters');
  }
  final scope = s.string('scope', fallback: 'all');
  for (final MapEntry(:key, :value) in data.entries) {
    if (key is! String ||
        !RegExp(r'^[\p{L}\p{N}_.\- ]{1,100}$', unicode: true).hasMatch(key)) {
      throw ArgumentError('Invalid placeholder name: $key');
    }
    if (value != null && value is! String && value is! num && value is! bool) {
      throw ArgumentError(
        'Placeholder $key must be a string, number or boolean',
      );
    }
    final query = WordFindQuery(
      find:
          '${RegExp.escape(open)}\\s*${RegExp.escape(key)}\\s*${RegExp.escape(close)}',
      regex: true,
      matchCase: true,
      scope: WordFindScope.values.byName(scope),
    );
    final matches = WordFind.find(doc, query, limit: 100000);
    final text = value?.toString() ?? '';
    for (final match in matches.reversed) {
      applyNestedWordStep(doc, {
        'op': 'replaceText',
        ...match.story,
        'paragraph': match.paragraph,
        'start': match.start,
        'end': match.end,
        'text': text,
      }, resolveAsset: resolveAsset);
    }
  }
  if (!s.boolean('allowMissing', fallback: false)) {
    final left = WordFind.find(
      doc,
      WordFindQuery(
        find:
            '${RegExp.escape(open)}\\s*[\\p{L}\\p{N}_.\\- ]{1,100}?\\s*${RegExp.escape(close)}',
        regex: true,
        scope: WordFindScope.values.byName(scope),
      ),
      limit: 20,
    );
    if (left.isNotEmpty) {
      throw ArgumentError(
        'Placeholders without data: ${{for (final m in left) m.text}.join(', ')}',
      );
    }
  }
}

void _replaceUnderHeading(
  WmlDocument doc,
  StepInput s,
  Map<String, Object?> values,
  OfficeMacroAssetResolver? resolveAsset,
) {
  final body = doc.paragraphs.toList();
  final selector = values['heading'];
  int? level(WmlParagraph p) =>
      p.properties.headingLevel ?? WordToc.headingLevelOf(p);
  final int index;
  if (selector is int) {
    index = s.integer('heading', max: body.length - 1);
  } else if (selector is String) {
    final wanted = selector.trim().toLowerCase();
    final found = [
      for (final (i, p) in body.indexed)
        if ((level(p) ?? 0) > 0 && p.text.trim().toLowerCase() == wanted) i,
    ];
    if (found.isEmpty) throw ArgumentError('No heading titled "$selector"');
    if (found.length > 1) {
      throw ArgumentError(
        'Several headings are titled "$selector"; use an index',
      );
    }
    index = found.single;
  } else {
    throw ArgumentError('heading must be a paragraph index or heading text');
  }
  final heading = body[index];
  final headingLevel = level(heading);
  if (headingLevel == null || headingLevel < 1) {
    throw ArgumentError('Paragraph $index is not a heading');
  }
  final texts = values['paragraphs'];
  if (texts is! List ||
      texts.length > 10000 ||
      texts.any((t) => t is! String)) {
    throw ArgumentError('paragraphs must be a list of strings');
  }
  final section = _sectionOf(doc, heading);
  final blocks = doc.sections[section].blocks;
  final start = blocks.indexOf(heading) + 1;
  var end = start;
  while (end < blocks.length) {
    final block = blocks[end];
    if (block is WmlParagraph &&
        (level(block) ?? 0) > 0 &&
        level(block)! <= headingLevel) {
      break;
    }
    end++;
  }
  // Remove from the end so the remaining indexes stay valid.
  for (var i = end - 1; i >= start; i--) {
    final block = blocks[i];
    if (block is WmlParagraph) {
      final at = doc.paragraphs.toList().indexOf(block);
      if (wordTrackingActive && block.text.isEmpty) {
        // An empty paragraph has nothing to mark as deleted.
        continue;
      }
      if (at < 0) {
        blocks.removeAt(i);
      } else {
        applyNestedWordStep(doc, {'op': 'paragraphDelete', 'paragraph': at});
      }
    } else if (wordTrackingActive) {
      throw ArgumentError(
        'A table or other object under the heading cannot be deleted as a '
        'tracked change; pass "track": false',
      );
    } else if (block is WmlTable) {
      final tables = [
        for (final section in doc.sections)
          ...WordTree.descendants(section.blocks).whereType<WmlTable>(),
      ];
      applyWordReviewStep(doc, {
        'op': 'tableDelete',
        'table': tables.indexOf(block),
      });
    } else {
      blocks.removeAt(i);
    }
  }
  final at = blocks.indexOf(heading) + 1;
  for (final (offset, text) in texts.cast<String>().indexed) {
    applyNestedWordStep(doc, {
      'op': 'paragraphInsert',
      'section': section,
      'index': at + offset,
      'text': text,
      if (s.has('style')) 'style': s.string('style'),
    }, resolveAsset: resolveAsset);
  }
}

/// Alt title that marks a picture watermark, so it can be found and removed.
const wordWatermarkTitle = 'Watermark';

/// A picture behind the text of every page, centred on the page and washed
/// out like Word's picture watermark.
void _imageWatermark(
  WmlDocument doc,
  StepInput s,
  OfficeMacroAssetResolver? resolveAsset,
) {
  final bytes = readPicture(s, resolveAsset);
  final washout = s.boolean('washout', fallback: true);
  for (final section in doc.sections) {
    _removeImageWatermark(section);
    final usable = section.contentWidth;
    final width = s.number('width', fallback: usable * 0.8, min: 1);
    final height = s.number('height', fallback: width * 0.5, min: 1);
    final visual = OfficeVisual(
      kind: OfficeVisualKind.picture,
      title: wordWatermarkTitle,
      imageBytes: bytes,
      width: width,
      height: height,
    );
    visual.picture
      ..wrap = PictureWrap.behind
      ..horizontalReference = PictureHorizontalReference.margin
      ..horizontalAlignment = PictureHorizontalAlignment.center
      ..verticalReference = PictureVerticalReference.margin
      ..verticalAlignment = PictureVerticalAlignment.center
      ..altTitle = wordWatermarkTitle
      ..lockAspect = !s.has('height');
    if (washout) {
      // Close to Word's Washout, as far as the picture model reaches.
      visual.picture
        ..brightness = 0.5
        ..contrast = 0.5;
    }
    section.headerVisuals.add(WmlVisual(visual: visual));
  }
}

void _removeImageWatermark(WmlSection section) {
  section.headerVisuals.removeWhere(
    (v) => v.visual.picture.altTitle == wordWatermarkTitle,
  );
  // A header that held only the watermark was kept verbatim on import, and
  // would otherwise be written back with the picture.
  final preserved = section.preservedStories['header'];
  if (preserved != null &&
      preserved.xml.contains('title="$wordWatermarkTitle"') &&
      RegExp(r'<(?:\w+:)?drawing\b').allMatches(preserved.xml).length == 1 &&
      !RegExp(r'<(?:\w+:)?t(?:\s[^>]*)?>[^<]*\S').hasMatch(preserved.xml)) {
    section.preservedStories.remove('header');
  }
}

/// Zotero keeps the citation style and field type per document. A document
/// that never had Zotero citations gets them here, so Zotero (and editable
/// ODT export) can refresh the fields; existing preferences are kept.
void _ensureZoteroPreferences(WmlDocument doc, StepInput s) {
  final style = s.string('style', fallback: 'apa');
  final locale = s.string('locale', fallback: 'en-US');
  if (!RegExp(r'^[A-Za-z0-9._:/-]{1,200}$').hasMatch(style) ||
      !RegExp(r'^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*$').hasMatch(locale)) {
    throw ArgumentError('style must be a CSL style id; locale like en-US');
  }
  if ((doc.zoteroDocumentData ?? '').isNotEmpty ||
      WordZoteroDocumentData.read(doc).isNotEmpty) {
    return;
  }
  doc.zoteroDocumentData = jsonEncode({
    'dataVersion': 4,
    'sessionID': 'CrispOffice',
    'style': {
      'styleID': style.contains('/')
          ? style
          : 'http://www.zotero.org/styles/$style',
      'locale': locale,
      'hasBibliography': true,
      'bibliographyStyleHasBeenSet': false,
    },
    'prefs': {'fieldType': 'Field', 'noteType': 0},
  });
}
