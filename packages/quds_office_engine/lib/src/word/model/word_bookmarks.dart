import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import 'wml_clone.dart';
import 'wml_document.dart';
import 'word_toc.dart';
import 'word_tree.dart';

/// A paired bookmark with the exact text selected by its native endpoints.
final class WmlBookmarkRange {
  WmlBookmarkRange({
    required this.start,
    required this.end,
    required this.startParagraph,
    required this.endParagraph,
    required this.startOffset,
    required this.endOffset,
    required this.text,
    required Iterable<WmlParagraph> paragraphs,
  }) : paragraphs = List<WmlParagraph>.unmodifiable(paragraphs);

  final WmlBookmarkBoundary start;
  final WmlBookmarkBoundary end;
  final WmlParagraph startParagraph;
  final WmlParagraph endParagraph;
  final int startOffset;
  final int endOffset;
  final String text;
  final List<WmlParagraph> paragraphs;
  String get name => start.name!;
}

/// Bookmark pairing, source preservation and generated-name/ID ownership.
abstract final class WordBookmarks {
  /// Deep-copies complete editable ranges for insertion into [destination].
  ///
  /// Colliding IDs and names are remapped only in the returned copy. Names
  /// allocated here use at most 40 ASCII letters, digits or underscores and
  /// start with a letter or underscore. Noncolliding native identities keep
  /// their source spelling. The whole destination reserves identities,
  /// including independent stories and preserved opaque XML.
  ///
  /// Range order, native attributes and paragraph aliases are retained. REF
  /// instructions and hyperlink targets continue to refer to their original
  /// names; this operation does not retarget references. Partial ranges and
  /// bookmarks inside opaque XML or preserved TOC caches require a separate
  /// editing operation and are rejected before either input is changed.
  ///
  /// Use [WmlClone] directly for history snapshots or identity-preserving
  /// replacement. This method is specifically for duplicate-producing copies.
  static List<WmlBlock> copyForInsertion(
    WmlDocument destination,
    Iterable<WmlBlock> blocks,
  ) {
    final source = blocks.toList();
    if (_opaqueMarkersIn(source).isNotEmpty) {
      throw UnsupportedError(
        'Copying bookmarks inside opaque XML requires an explicit native edit.',
      );
    }
    for (final toc in WordTree.descendants(source).whereType<WmlToc>()) {
      final native = WordToc.nativeParagraphs(toc);
      if (native?.any(
            (paragraph) => paragraph.inlines.any(
              (inline) => inline is WmlBookmarkBoundary,
            ),
          ) ??
          false) {
        throw UnsupportedError(
          'Copying bookmarks inside a preserved TOC cache is not supported.',
        );
      }
    }
    final copies = source.map(WmlClone.block).toList();
    final fragment = WmlDocument(sections: [WmlSection(blocks: copies)]);
    // Pair and validate the entire fragment before allocating any identities.
    // This also rejects duplicate IDs across textbox stories in the same part.
    final native = ranges(fragment);
    final generated = generatedIds(fragment);
    if (native.isEmpty && generated.isEmpty) return copies;

    final destinationGenerated = generatedIds(destination);
    final destinationNative = ranges(destination);
    final destinationOpaque = _opaqueMarkers(destination).toList();
    final usedIds = <String>{
      ...destinationNative.map((range) => canonicalId(range.start.id)),
      ...destinationOpaque.map((marker) => canonicalId(marker.id)),
      ...destinationGenerated.values,
    };
    final usedNames = <String>{
      ...destinationNative.map((range) => range.name.toLowerCase()),
      for (final marker in destinationOpaque)
        if (marker.isStart) marker.name!.toLowerCase(),
      ...destinationGenerated.keys.map((name) => name.toLowerCase()),
    };
    // Reserve later incoming identities before changing earlier collisions.
    // A copied Alpha must not steal a distinct incoming Alpha_copy bookmark.
    final reservedIds = <String>{
      ...usedIds,
      ...native.map((range) => canonicalId(range.start.id)),
    };
    final reservedNames = <String>{
      ...usedNames,
      ...native.map((range) => range.name.toLowerCase()),
      ...generated.keys.map((name) => name.toLowerCase()),
    };
    var nextId = 1;
    String allocateId(String original) {
      if (usedIds.add(canonicalId(original))) return original;
      while (reservedIds.contains('$nextId')) {
        nextId++;
      }
      final result = '${nextId++}';
      reservedIds.add(result);
      usedIds.add(result);
      return result;
    }

    String allocateName(String original) {
      if (usedNames.add(original.toLowerCase())) return original;
      var base = original.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');
      if (base.isEmpty) base = 'Bookmark';
      if (!RegExp(r'^[A-Za-z_]').hasMatch(base)) base = 'Bookmark_$base';
      for (var number = 1; ; number++) {
        final suffix = number == 1 ? '_copy' : '_copy$number';
        final length = base.length.clamp(0, 40 - suffix.length);
        final name = '${base.substring(0, length)}$suffix';
        if (reservedNames.add(name.toLowerCase())) {
          usedNames.add(name.toLowerCase());
          return name;
        }
      }
    }

    final byStart = Map<WmlBookmarkBoundary, WmlBookmarkRange>.identity();
    for (final range in native) {
      byStart[range.start] = range;
    }
    final replacements =
        Map<WmlBookmarkBoundary, WmlBookmarkBoundary>.identity();
    final names = <String, String>{};
    final paragraphs = _stories(fragment).expand((story) => story).toList();
    // Starts determine allocation order, even when ranges overlap and their
    // ends occur in a different order.
    for (final paragraph in paragraphs) {
      for (final start in paragraph.inlines.whereType<WmlBookmarkBoundary>()) {
        if (!start.isStart) continue;
        final range = byStart[start]!;
        final id = allocateId(start.id);
        final name = allocateName(range.name);
        names[range.name] = name;
        replacements[start] = _copiedBoundary(start, id: id, name: name);
        replacements[range.end] = _copiedBoundary(
          range.end,
          // If no collision exists, retain each endpoint's native spelling.
          id: id == start.id ? range.end.id : id,
        );
      }
    }
    for (final paragraph in paragraphs) {
      final generatedName = WordBookmarks.generatedName(paragraph);
      for (var index = 0; index < paragraph.inlines.length; index++) {
        final replacement = replacements[paragraph.inlines[index]];
        if (replacement != null) paragraph.inlines[index] = replacement;
      }
      final properties = paragraph.properties;
      if (generatedName != null) {
        properties.bookmarkName = allocateName(generatedName);
      } else if (names.containsKey(properties.bookmarkName)) {
        properties.bookmarkName = names[properties.bookmarkName];
      }
      if (names.containsKey(properties.sourceBookmarkName)) {
        properties.sourceBookmarkName = names[properties.sourceBookmarkName];
      }
    }
    generatedIds(fragment);
    return copies;
  }

  static WmlBookmarkBoundary _copiedBoundary(
    WmlBookmarkBoundary marker, {
    required String id,
    String? name,
  }) {
    var source = marker.sourceXml;
    if (source != null && (id != marker.id || name != marker.name)) {
      final element = XmlDocument.parse(source).root!;
      element.setAttribute('id', id, namespaceUri: OfficeNamespaces.w);
      if (marker.isStart) {
        element.setAttribute('name', name!, namespaceUri: OfficeNamespaces.w);
      }
      source = XmlDocument(root: element).toXmlString(declaration: false);
    }
    final result = WmlBookmarkBoundary(
      id: id,
      isStart: marker.isStart,
      name: name,
      sourceXml: source,
    );
    validateSource(result);
    return result;
  }

  /// Import-time repair of unpaired endpoints, matching how Word reads
  /// them: a start without an end extends to the end of its story, unless a
  /// complete range already owns its name. An end without a start is ignored.
  /// Returns the number of repairs.
  static int repairUnpaired(WmlDocument document) {
    // Frame anchors appear in story lists as synthetic paragraphs that are
    // never written; only close ranges in paragraphs the model owns.
    late final real = Set<WmlParagraph>.identity()
      ..addAll(document.paragraphs)
      ..addAll(
        WordTree.paragraphs([
          for (final note in [...document.footnotes, ...document.endnotes])
            ...note.blocks,
        ]),
      )
      ..addAll([
        for (final section in document.sections) ...[
          ...section.header,
          ...section.footer,
          ...section.firstHeader,
          ...section.firstFooter,
          ...section.evenHeader,
          ...section.evenFooter,
        ],
        for (final comment in document.comments) ...comment.paragraphs,
      ]);
    var repairs = 0;
    for (final story in _stories(document)) {
      final open = <String, (WmlParagraph, WmlBookmarkBoundary)>{};
      final completeNames = <String>{};
      for (final paragraph in story) {
        paragraph.inlines.removeWhere((inline) {
          if (inline is! WmlBookmarkBoundary) return false;
          final id = canonicalId(inline.id);
          if (inline.isStart) {
            open[id] = (paragraph, inline);
            return false;
          }
          final start = open.remove(id)?.$2;
          if (start != null) {
            final name = start.name;
            if (name != null) completeNames.add(name);
            return false;
          }
          repairs++;
          return true;
        });
      }
      if (open.isEmpty) continue;
      final last = story.lastWhere(real.contains, orElse: () => WmlParagraph());
      if (!real.contains(last)) continue;
      final discarded = Map<WmlParagraph, Set<WmlBookmarkBoundary>>.identity();
      for (final (paragraph, start) in open.values) {
        if (completeNames.contains(start.name)) {
          (discarded[paragraph] ??= Set<WmlBookmarkBoundary>.identity()).add(
            start,
          );
        } else {
          last.inlines.add(WmlBookmarkBoundary(id: start.id, isStart: false));
        }
        repairs++;
      }
      for (final MapEntry(key: paragraph, value: starts) in discarded.entries) {
        paragraph.inlines.removeWhere(starts.contains);
        final properties = paragraph.properties;
        if (starts.any(
          (start) => start.name == properties.sourceBookmarkName,
        )) {
          final name = paragraph.inlines
              .whereType<WmlBookmarkBoundary>()
              .where((marker) => marker.isStart)
              .firstOrNull
              ?.name;
          properties
            ..bookmarkName = name
            ..sourceBookmarkName = name;
        }
      }
    }
    return repairs;
  }

  /// Bookmark endpoints in the main story of [blocks], in document order.
  ///
  /// Textbox stories inside removed frames are excluded: removing a frame
  /// removes both halves of every range in its own story.
  static List<WmlBookmarkBoundary> boundariesInBlocks(
    Iterable<WmlBlock> blocks,
  ) => boundariesIn(_blockStories(blocks).first);

  /// Bookmark endpoints in [paragraphs], in order.
  static List<WmlBookmarkBoundary> boundariesIn(
    Iterable<WmlParagraph> paragraphs,
  ) => <WmlBookmarkBoundary>[
    for (final paragraph in paragraphs)
      ...paragraph.inlines.whereType<WmlBookmarkBoundary>(),
  ];

  /// Word's rule for a deletion that removed whole paragraphs carrying
  /// bookmark endpoints ([removed], in document order, collected before the
  /// edit): a range lying entirely inside the deletion is gone; a range with
  /// only one endpoint inside keeps its name and is clamped to the remaining
  /// content, i.e. the lost endpoint moves to the deletion point.
  ///
  /// [anchor] is the surviving paragraph at the deletion point, in the same
  /// story; the clamped endpoints are inserted at its start ([atStart], the
  /// paragraph after the deletion) or appended at its end (the paragraph the
  /// deletion started in, already trimmed), or at inline [index] when given
  /// (a joined paragraph). Call it once the removed paragraphs have left the
  /// story. An endpoint whose partner is also
  /// gone, or that cannot be matched, is dropped. Returns the number of
  /// endpoints reinserted.
  static int clampRemoved(
    WmlDocument document,
    List<WmlBookmarkBoundary> removed, {
    required WmlParagraph? anchor,
    required bool atStart,
    int? index,
  }) {
    if (removed.isEmpty || anchor == null) return 0;
    final story = _stories(document)
        .where((paragraphs) => paragraphs.any((p) => identical(p, anchor)))
        .firstOrNull;
    if (story == null) return 0;
    String? idOf(WmlBookmarkBoundary marker) {
      try {
        return canonicalId(marker.id);
      } on StateError {
        return null;
      }
    }

    final starts = <String>{};
    final ends = <String>{};
    for (final marker in boundariesIn(story)) {
      final id = idOf(marker);
      if (id == null) continue;
      (marker.isStart ? starts : ends).add(id);
    }
    final kept = <WmlBookmarkBoundary>[];
    for (final marker in removed) {
      final id = idOf(marker);
      if (id == null) continue;
      final present = marker.isStart ? starts : ends;
      final partner = marker.isStart ? ends : starts;
      if (present.contains(id) || !partner.contains(id)) continue;
      present.add(id);
      kept.add(marker);
    }
    if (kept.isEmpty) return 0;
    if (index != null) {
      anchor.inlines.insertAll(index.clamp(0, anchor.inlines.length), kept);
    } else if (atStart) {
      anchor.inlines.insertAll(0, kept);
    } else {
      anchor.inlines.addAll(kept);
    }
    return kept.length;
  }

  /// Native ranges are joined by ID, not by a nesting stack: Word permits
  /// overlapping bookmarks whose end order differs from their start order.
  static List<WmlBookmarkRange> ranges(WmlDocument document) {
    final result = <WmlBookmarkRange>[];
    final owners = Map<WmlParagraph, WmlParagraph>.identity();
    for (final story in _stories(document, owners: owners)) {
      final open = <String, _OpenBookmark>{};
      final ids = <String>{};
      final names = <String>{};
      for (var index = 0; index < story.length; index++) {
        final paragraph = story[index];
        if (index > 0) {
          for (final bookmark in open.values) {
            bookmark.text.write('\n');
          }
        }
        var offset = 0;
        for (final inline in paragraph.inlines) {
          if (inline is WmlBookmarkBoundary) {
            validateSource(inline);
            final id = canonicalId(inline.id);
            if (inline.isStart) {
              final name = inline.name;
              if (name == null || name.isEmpty) {
                throw StateError('Bookmark $id has no name.');
              }
              if (!ids.add(id) || !names.add(name)) {
                throw StateError(
                  'Duplicate bookmark id or name ($id, $name). Copying native '
                  'ranges into the same story requires remapping their endpoints.',
                );
              }
              open[id] = _OpenBookmark(
                inline,
                owners[paragraph] ?? paragraph,
                index,
                offset,
              );
            } else {
              final start = open.remove(id);
              if (start == null) {
                throw StateError(
                  'Bookmark end $id has no matching start in its story.',
                );
              }
              result.add(
                WmlBookmarkRange(
                  start: start.marker,
                  end: inline,
                  startParagraph: start.paragraph,
                  endParagraph: owners[paragraph] ?? paragraph,
                  startOffset: start.offset,
                  endOffset: offset,
                  text: start.text.toString(),
                  paragraphs: story
                      .sublist(start.index, index + 1)
                      .map((item) => owners[item] ?? item),
                ),
              );
            }
          } else if (inline is WmlRun) {
            for (final bookmark in open.values) {
              bookmark.text.write(inline.text);
            }
            offset += inline.text.length;
          }
        }
      }
      if (open.isNotEmpty) {
        throw StateError(
          'Bookmark start ${open.keys.join(', ')} has no matching end in its story.',
        );
      }
    }
    return result;
  }

  static WmlBookmarkRange? byName(WmlDocument document, String name) =>
      ranges(document).where((range) => range.name == name).firstOrNull;

  /// Resolves complete, unambiguous endpoints without repairing the model.
  ///
  /// Native ends carry an ID, not a name. Exporters can use the paired start
  /// when a target format requires that name. An unrelated malformed range
  /// must not prevent a valid pair from resolving; ambiguous, reversed and
  /// cross-story pairs remain unresolved. Body tables share their body story.
  static Map<WmlBookmarkBoundary, WmlBookmarkBoundary> pairedEnds(
    WmlDocument document,
  ) => pairedEndsForStories(_stories(document));

  /// Resolves endpoints in the exact stories admitted by an exporter.
  ///
  /// Some formats retain otherwise hidden merged-cell content as an isolated
  /// story, or omit a source-only TOC cache. Pair only the supplied paragraphs
  /// without changing their endpoint identities or borrowing another story.
  static Map<WmlBookmarkBoundary, WmlBookmarkBoundary> pairedEndsForStories(
    Iterable<Iterable<WmlParagraph>> stories,
  ) {
    final result = Map<WmlBookmarkBoundary, WmlBookmarkBoundary>.identity();
    for (final story in stories) {
      final starts = <String, ({WmlBookmarkBoundary marker, int index})?>{};
      final ends = <String, ({WmlBookmarkBoundary marker, int index})?>{};
      final names = <String, int>{};
      var index = 0;
      for (final paragraph in story) {
        for (final marker
            in paragraph.inlines.whereType<WmlBookmarkBoundary>()) {
          // Export still preserves a named start with an invalid source ID.
          // Reserve its name before ID parsing so an unrelated valid range
          // cannot infer an end against that competing emitted start.
          final name = marker.name;
          if (marker.isStart && name != null) {
            names[name] = (names[name] ?? 0) + 1;
          }
          final String id;
          try {
            id = canonicalId(marker.id);
          } on StateError {
            continue;
          }
          final owners = marker.isStart ? starts : ends;
          owners[id] = owners.containsKey(id)
              ? null
              : (marker: marker, index: index);
          index++;
        }
      }
      for (final entry in ends.entries) {
        final end = entry.value;
        final start = starts[entry.key];
        if (start == null || end == null || start.index >= end.index) continue;
        final name = start.marker.name;
        final endName = end.marker.name;
        if (name == null ||
            name.isEmpty ||
            names[name] != 1 ||
            (endName != null && endName.isNotEmpty && endName != name)) {
          continue;
        }
        result[end.marker] = start.marker;
      }
    }
    return result;
  }

  static final _formulaBookmarkName = RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,39}$');

  static String? _formulaName(String? name) =>
      name != null && _formulaBookmarkName.hasMatch(name)
      ? name.toUpperCase()
      : null;

  /// Resolve complete bookmarks spanning one table's first and last cell
  /// paragraphs. Native markers around a table are relocated to these
  /// paragraphs on import. Partial ranges do not name the whole grid.
  static Map<String, WmlTable> formulaTables(WmlDocument document) {
    final owners = <WmlParagraph, WmlTable>{};
    final first = <WmlTable, WmlParagraph>{};
    final last = <WmlTable, WmlParagraph>{};
    void visit(Iterable<WmlBlock> blocks, WmlTable? table) {
      for (final block in blocks) {
        if (block is WmlParagraph && table != null) {
          owners[block] = table;
          first.putIfAbsent(table, () => block);
          last[table] = block;
        }
        final inside = switch (block) {
          WmlTable() => block,
          WmlFrame() => null,
          _ => table,
        };
        for (final children in WordTree.childLists(block)) {
          visit(children, inside);
        }
        if (block is WmlTable && table != null && first[block] != null) {
          // A nested table contributes to the enclosing bounds, but its
          // markers retain the nested table as their nearest owner.
          first.putIfAbsent(table, () => first[block]!);
          last[table] = last[block]!;
        }
      }
    }

    for (final section in document.sections) {
      visit(section.blocks, null);
    }
    for (final note in [...document.footnotes, ...document.endnotes]) {
      visit(note.blocks, null);
    }

    final targets = <String, WmlTable>{};
    final seen = <String>{};
    final ambiguous = <String>{};
    void reserve(String name) {
      if (!seen.add(name)) ambiguous.add(name);
    }

    for (final story in _stories(document)) {
      final pairs = pairedEndsForStories([story]);
      final starts = <WmlBookmarkBoundary, WmlTable>{};
      for (final paragraph in story) {
        if (_formulaName(generatedName(paragraph)) case final name?) {
          reserve(name);
        }
        final owner = owners[paragraph];
        final inlines = paragraph.inlines;
        final firstContent = inlines.indexWhere(
          (inline) => inline is! WmlBookmarkBoundary,
        );
        final lastContent = inlines.lastIndexWhere(
          (inline) => inline is! WmlBookmarkBoundary,
        );
        for (final (index, inline) in inlines.indexed) {
          if (inline is! WmlBookmarkBoundary) continue;
          if (inline.isStart) {
            if (_formulaName(inline.name) case final name?) {
              reserve(name);
              if (owner != null &&
                  identical(first[owner], paragraph) &&
                  (firstContent < 0 || index < firstContent)) {
                starts[inline] = owner;
              }
            }
          } else if (owner != null &&
              identical(last[owner], paragraph) &&
              index > lastContent) {
            final start = pairs[inline];
            if (start != null &&
                identical(starts[start], owner) &&
                _canNameWholeTable(start)) {
              targets[start.name!.toUpperCase()] = owner;
            }
          }
        }
      }
    }
    targets.removeWhere((name, _) => ambiguous.contains(name));
    return targets;
  }

  static bool _canNameWholeTable(WmlBookmarkBoundary start) {
    if (start.sourceXml case final xml?) {
      try {
        final source = XmlDocument.parse(xml).root;
        return source != null &&
            source.getAttribute('colFirst', namespaceUri: OfficeNamespaces.w) ==
                null &&
            source.getAttribute('colLast', namespaceUri: OfficeNamespaces.w) ==
                null;
      } on FormatException {
        return false;
      }
    }
    return true;
  }

  /// Indexes plain, single-paragraph bookmark text for formula references.
  /// Names are case-insensitive. Ambiguous names and bookmarks containing
  /// fields are excluded so a formula cannot read a stale field result.
  static Map<String, String> plainFormulaText(WmlDocument document) {
    final values = <String, String>{};
    final seen = <String>{};
    final ambiguous = <String>{};
    void reserve(String name) {
      if (!seen.add(name)) ambiguous.add(name);
    }

    for (final story in _stories(document)) {
      final ends = pairedEndsForStories([story]);
      for (final paragraph in story) {
        final generated = _formulaName(generatedName(paragraph));
        if (generated != null) reserve(generated);
        final inlines = paragraph.inlines;
        if (generated == null &&
            !inlines.any((inline) => inline is WmlBookmarkBoundary)) {
          continue;
        }
        late final text = paragraph.text;
        final plain =
            paragraph.properties.fieldInstruction == null &&
            inlines.every(
              (inline) =>
                  inline is WmlBookmarkBoundary ||
                  (inline is WmlRun &&
                      inline.fieldInstruction == null &&
                      inline.inlineVisual == null &&
                      inline.noteRefId == null),
            );
        if (generated != null && plain && text.length <= 256) {
          values[generated] = text;
        }
        final starts = <WmlBookmarkBoundary, int>{};
        var offset = 0;
        for (final inline in inlines) {
          if (inline is WmlRun) {
            offset += inline.text.length;
          } else if (inline is WmlBookmarkBoundary) {
            if (inline.isStart) {
              if (_formulaName(inline.name) case final name?) {
                reserve(name);
                if (plain) starts[inline] = offset;
              }
            } else if (ends[inline] case final start?) {
              final begin = starts[start];
              if (begin != null && offset - begin <= 256) {
                values[start.name!.toUpperCase()] = text.substring(
                  begin,
                  offset,
                );
              }
            }
          }
        }
      }
    }
    values.removeWhere((name, _) => ambiguous.contains(name));
    return values;
  }

  static Set<String> nativeNames(WmlDocument document) => {
    ...ranges(document).map((range) => range.name),
    for (final marker in _opaqueMarkers(document))
      if (marker.isStart) marker.name!,
  };

  static WmlParagraph? paragraphByName(WmlDocument document, String name) {
    final native = byName(document, name);
    if (native != null) return native.startParagraph;
    return _stories(document)
        .expand((story) => story)
        .where((paragraph) => generatedName(paragraph) == name)
        .firstOrNull;
  }

  static String? textByName(WmlDocument document, String name) {
    final native = byName(document, name);
    if (native != null) return native.text;
    return _stories(document)
        .expand((story) => story)
        .where((paragraph) => generatedName(paragraph) == name)
        .firstOrNull
        ?.text;
  }

  /// Paragraph-scoped bookmarks created through the existing editing API.
  static String? generatedName(WmlParagraph paragraph) {
    final name = paragraph.properties.bookmarkName;
    if (name == null ||
        name.isEmpty ||
        name == paragraph.properties.sourceBookmarkName) {
      return null;
    }
    // A compatibility alias can also be supplied by callers that construct a
    // paragraph from native inlines. The exact endpoint owns that bookmark;
    // emitting a paragraph-wide pair would duplicate and expand its range.
    if (paragraph.inlines.whereType<WmlBookmarkBoundary>().any(
      (boundary) => boundary.isStart && boundary.name == name,
    )) {
      return null;
    }
    return name;
  }

  /// Detect live references in any document story before deleting headings
  /// with generated navigation bookmarks.
  static bool mayReferenceAny(WmlDocument document, Set<String> names) {
    if (names.isEmpty) return false;
    final anchors = names.map((name) => name.toLowerCase()).toSet();
    for (final paragraph in _stories(document).expand((story) => story)) {
      if (paragraph.properties.fieldInstruction != null) return true;
      for (final inline in paragraph.inlines) {
        if (inline is WmlFieldBoundary) return true;
        if (inline is WmlRun &&
            (inline.fieldInstruction != null ||
                anchors.contains(inline.hyperlink?.anchor?.toLowerCase()))) {
          return true;
        }
      }
    }
    return false;
  }

  /// Validate all ranges before package mutation and allocate deterministic
  /// free IDs for generated bookmarks. Imported IDs are never rewritten.
  static Map<String, String> generatedIds(WmlDocument document) {
    final native = ranges(document);
    _validatePartIdentities(document);
    final ids = native.map((range) => canonicalId(range.start.id)).toSet();
    final names = native.map((range) => range.name).toSet();
    // Opaque source XML is not editable range text, but still owns its native
    // identities. Reserving them prevents generated headings from silently
    // colliding with preserved custom XML and other unmodeled containers.
    for (final marker in _opaqueMarkers(document)) {
      ids.add(canonicalId(marker.id));
      if (marker.isStart) names.add(marker.name!);
    }
    final result = <String, String>{};
    var next = 1;
    for (final paragraph in _stories(document).expand((story) => story)) {
      final name = generatedName(paragraph);
      if (name == null) continue;
      if (!names.add(name)) {
        throw StateError('Generated bookmark name already exists: $name');
      }
      while (ids.contains('$next')) {
        next++;
      }
      final id = '${next++}';
      ids.add(id);
      result[name] = id;
    }
    return result;
  }

  static Iterable<WmlBookmarkBoundary> _opaqueMarkers(
    WmlDocument document,
  ) sync* {
    for (final blocks in [
      for (final section in document.sections) section.blocks,
      for (final note in [...document.footnotes, ...document.endnotes])
        note.blocks,
    ]) {
      yield* _opaqueMarkersIn(blocks);
    }
  }

  static Iterable<WmlBookmarkBoundary> _opaqueMarkersIn(
    Iterable<WmlBlock> blocks,
  ) sync* {
    Iterable<WmlBookmarkBoundary> visit(XmlElement element) sync* {
      if (element.namespaceUri == OfficeNamespaces.w &&
          (element.localName == 'bookmarkStart' ||
              element.localName == 'bookmarkEnd')) {
        final marker = WmlBookmarkBoundary(
          id:
              element.getAttribute('id', namespaceUri: OfficeNamespaces.w) ??
              '',
          isStart: element.localName == 'bookmarkStart',
          name: element.getAttribute('name', namespaceUri: OfficeNamespaces.w),
        );
        validateSource(marker);
        yield marker;
      }
      for (final child in element.childElements) {
        yield* visit(child);
      }
    }

    for (final block in WordTree.descendants(
      blocks,
    ).whereType<WmlOpaqueBlock>()) {
      final source = XmlDocument.parse(block.xml).root;
      if (source != null) yield* visit(source);
    }
  }

  /// Notes and textboxes own separate text stories, but their IDs still share
  /// one physical XML part. Independent header/footer parts have their own IDs.
  static void _validatePartIdentities(WmlDocument document) {
    void part(
      Iterable<Iterable<WmlParagraph>> stories,
      Iterable<WmlBookmarkBoundary> opaque,
      String context,
    ) {
      final ids = <String>{};
      final names = <String>{};
      for (final marker in [
        for (final story in stories)
          for (final paragraph in story)
            ...paragraph.inlines.whereType<WmlBookmarkBoundary>(),
        ...opaque,
      ]) {
        validateSource(marker);
        if (marker.isStart &&
            (!ids.add(canonicalId(marker.id)) || !names.add(marker.name!))) {
          throw StateError(
            'Duplicate bookmark id or name (${marker.id}, ${marker.name}) in $context.',
          );
        }
      }
    }

    final body = document.sections.expand((section) => section.blocks).toList();
    part(_blockStories(body), _opaqueMarkersIn(body), 'document part');
    for (final notes in [document.footnotes, document.endnotes]) {
      part(
        notes.expand((note) => _blockStories(note.blocks)),
        notes.expand((note) => _opaqueMarkersIn(note.blocks)),
        'note part',
      );
    }
    part(
      document.comments.map((comment) => comment.paragraphs),
      const <WmlBookmarkBoundary>[],
      'comments part',
    );
    for (final section in document.sections) {
      for (final story in [
        section.header,
        section.footer,
        section.firstHeader,
        section.firstFooter,
        section.evenHeader,
        section.evenFooter,
      ]) {
        part([story], const <WmlBookmarkBoundary>[], 'header/footer part');
      }
    }
  }

  /// Compare decimal IDs by value while retaining their source spelling.
  static String canonicalId(String value) {
    final length = value.length;
    final sign = length == 0 ? 0 : value.codeUnitAt(0);
    final digits = sign == 0x2B || sign == 0x2D ? 1 : 0;
    var firstSignificant = digits;
    while (firstSignificant < length &&
        value.codeUnitAt(firstSignificant) == 0x30) {
      firstSignificant++;
    }
    var end = firstSignificant;
    while (end < length) {
      final digit = value.codeUnitAt(end);
      if (digit < 0x30 || digit > 0x39) break;
      end++;
    }
    if (digits == length || end != length) {
      throw StateError('Bookmark id is not a native decimal number: $value');
    }
    if (firstSignificant == length) return '0';
    // Most IDs already have the canonical spelling. Reuse their strings and
    // keep the comparison exact even for IDs larger than a machine integer.
    if (sign == 0x2D) {
      return firstSignificant == 1
          ? value
          : '-${value.substring(firstSignificant)}';
    }
    return firstSignificant == 0 ? value : value.substring(firstSignificant);
  }

  /// Checks the endpoint and returns its parsed source when it has one.
  /// A caller-supplied source must describe the same range as the endpoint.
  static XmlElement? validateSource(WmlBookmarkBoundary boundary) {
    canonicalId(boundary.id);
    if (boundary.isStart && (boundary.name == null || boundary.name!.isEmpty)) {
      throw StateError('A bookmark start requires a name.');
    }
    if (boundary.sourceXml == null) return null;
    final element = XmlDocument.parse(boundary.sourceXml!).root;
    final kind = boundary.isStart ? 'bookmarkStart' : 'bookmarkEnd';
    if (element == null ||
        element.localName != kind ||
        element.namespaceUri != OfficeNamespaces.w ||
        element.getAttribute('id', namespaceUri: OfficeNamespaces.w) !=
            boundary.id ||
        (boundary.isStart &&
            element.getAttribute('name', namespaceUri: OfficeNamespaces.w) !=
                boundary.name) ||
        element.childElements.isNotEmpty ||
        element.text.trim().isNotEmpty) {
      throw StateError(
        'Bookmark endpoint metadata does not match its source XML.',
      );
    }
    return element;
  }

  static Iterable<List<WmlParagraph>> _stories(
    WmlDocument doc, {
    Map<WmlParagraph, WmlParagraph>? owners,
  }) sync* {
    yield* _blockStories(
      doc.sections.expand((section) => section.blocks),
      owners: owners,
    );
    for (final section in doc.sections) {
      yield section.header;
      yield section.footer;
      yield section.firstHeader;
      yield section.firstFooter;
      yield section.evenHeader;
      yield section.evenFooter;
    }
    for (final note in [...doc.footnotes, ...doc.endnotes]) {
      yield* _blockStories(note.blocks, owners: owners);
    }
    for (final comment in doc.comments) {
      yield comment.paragraphs;
    }
  }

  static Iterable<List<WmlParagraph>> _blockStories(
    Iterable<WmlBlock> blocks, {
    Map<WmlParagraph, WmlParagraph>? owners,
  }) sync* {
    final paragraphs = <WmlParagraph>[];
    final frames = <WmlFrame>[];
    void visit(Iterable<WmlBlock> items) {
      for (final block in items) {
        if (block is WmlFrame) {
          // A frame block writes one native anchor paragraph in this story.
          // Its paragraph break participates in a surrounding REF range; the
          // textbox's own text and endpoints belong to a separate story.
          paragraphs.add(WmlParagraph());
          frames.add(block);
        } else if (block is WmlParagraph) {
          paragraphs.add(block);
        } else if (block is WmlToc) {
          final native = WordToc.nativeParagraphs(block);
          if (native == null) {
            paragraphs.add(block.titleParagraph);
            paragraphs.addAll(block.itemParagraphs);
          } else {
            for (var index = 0; index < native.length; index++) {
              final source = block.sourcePresentation!.paragraphs[index];
              owners?[native[index]] = source.title
                  ? block.titleParagraph
                  : source.entryIndex == null
                  ? source.paragraph
                  : block.itemParagraphs[source.entryIndex!];
            }
            paragraphs.addAll(native);
          }
        } else {
          for (final children in WordTree.childLists(block)) {
            visit(children);
          }
        }
      }
    }

    visit(blocks);
    yield paragraphs;
    for (final frame in frames) {
      yield* _blockStories(frame.blocks, owners: owners);
    }
  }
}

final class _OpenBookmark {
  _OpenBookmark(this.marker, this.paragraph, this.index, this.offset);
  final WmlBookmarkBoundary marker;
  final WmlParagraph paragraph;
  final int index;
  final int offset;
  final StringBuffer text = StringBuffer();
}
