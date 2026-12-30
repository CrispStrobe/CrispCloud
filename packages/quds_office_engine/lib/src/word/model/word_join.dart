import 'dart:math';

import '../../opc/content_types.dart';
import '../../opc/opc_archive.dart';
import '../../opc/package_part.dart';
import '../../opc/relationships.dart';
import '../../visual/office_visual.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../properties/wml_properties.dart';
import 'wml_document.dart';
import 'word_bookmarks.dart';
import 'word_comment.dart';
import 'word_notes.dart';
import 'word_revision.dart';
import 'word_styles.dart';
import 'word_toc.dart';
import 'word_tree.dart';

/// How an appended document starts.
enum WordJoinBreak {
  /// A new section with the appended document's own page setup.
  section,

  /// A page break; the appended text takes the previous page setup.
  page,
}

/// A non-fatal note about a join, such as a style kept from the first file.
final class WordJoinWarning {
  const WordJoinWarning(this.code, this.message);
  final String code;
  final String message;
}

/// Appends whole Word documents to each other and trims what a shortened
/// document no longer references.
///
/// Both documents must come from DOCX packages ([WmlDocument.package]), as
/// list definitions and style definitions live in the package XML.
abstract final class WordJoin {
  /// Moves the body, notes, comments and tracked changes of [source] to the
  /// end of [target]. [source] must not be used afterwards.
  ///
  /// List instances of [source] get new numbering IDs so they keep their own
  /// format and count. Styles [target] lacks are copied; a style both define
  /// differently keeps the definition of [target] (with a warning). Notes,
  /// comments, tracked changes and bookmarks are renumbered where their IDs
  /// or names would collide.
  static List<WordJoinWarning> append(
    WmlDocument target,
    WmlDocument source, {
    WordJoinBreak breakKind = WordJoinBreak.section,
  }) {
    final into = target.package;
    final from = source.package;
    if (into == null || from == null) {
      throw ArgumentError('Joining needs documents read from DOCX packages.');
    }
    final warnings = <WordJoinWarning>[];
    // Capture tracked-change targets before any paragraph moves.
    final revisionTargets = WordRevisions.resolveParagraphs(
      source,
      source.revisions,
    );
    final numbering = _joinNumbering(into, from, target, source, warnings);
    _remapNumbering(source, numbering);
    _joinStyles(into, from, target, source, numbering, warnings);
    _joinNotes(into, target, source);
    _joinComments(target, source);
    _joinBookmarks(target, source, warnings);
    _PartPorter(from, into, warnings).portDocument(source);
    _joinRevisions(target, source, revisionTargets);
    _joinBody(target, source, breakKind);
    final body = <WmlParagraph, int>{
      for (final (index, paragraph) in target.paragraphs.indexed)
        paragraph: index,
    };
    for (final revision in target.revisions) {
      final paragraph = revision.targetParagraph;
      if (paragraph != null && body.containsKey(paragraph)) {
        revision.paragraphIndex = body[paragraph]!;
      }
    }
    return warnings;
  }

  /// Removes notes, comments and tracked changes whose anchors are no
  /// longer in [document], and repairs bookmarks cut in half.
  static void prune(WmlDocument document) {
    final paragraphs = _storyParagraphs(document).toList();
    final footnotes = <int>{};
    final endnotes = <int>{};
    final comments = <int>{};
    for (final paragraph in paragraphs) {
      for (final inline in paragraph.inlines) {
        if (inline is! WmlRun) continue;
        comments.addAll(inline.commentIds);
        final id = inline.noteRefId;
        if (id != null) (inline.noteRefEndnote ? endnotes : footnotes).add(id);
      }
    }
    // Notes referenced only from removed notes go too.
    bool referenced(WmlNote note) =>
        (note.endnote ? endnotes : footnotes).contains(note.id);
    document.footnotes.removeWhere((note) => !referenced(note));
    document.endnotes.removeWhere((note) => !referenced(note));
    final kept = {
      for (final comment in document.comments)
        if (comments.contains(comment.id)) comment.id,
    };
    document.comments.removeWhere(
      (comment) =>
          !kept.contains(comment.id) &&
          !(comment.parentId != null && kept.contains(comment.parentId)),
    );
    final resolved = WordRevisions.resolveParagraphs(
      document,
      document.revisions,
    );
    document.revisions.removeWhere((revision) => resolved[revision] == null);
    final body = <WmlParagraph, int>{
      for (final (index, paragraph) in document.paragraphs.indexed)
        paragraph: index,
    };
    for (final revision in document.revisions) {
      final paragraph = revision.targetParagraph;
      if (paragraph != null && body.containsKey(paragraph)) {
        revision.paragraphIndex = body[paragraph]!;
      }
    }
    _dropUnpairedBookmarks(document);
  }

  /// Bookmark endpoints whose partner was removed with a deleted block.
  static void _dropUnpairedBookmarks(WmlDocument document) {
    for (final story in _stories(document)) {
      final starts = <String>{};
      final ends = <String>{};
      for (final paragraph in story) {
        for (final inline in paragraph.inlines) {
          if (inline is! WmlBookmarkBoundary) continue;
          (inline.isStart ? starts : ends).add(inline.id);
        }
      }
      final unpaired = starts.difference(ends).union(ends.difference(starts));
      if (unpaired.isEmpty) continue;
      for (final paragraph in story) {
        paragraph.inlines.removeWhere(
          (inline) =>
              inline is WmlBookmarkBoundary && unpaired.contains(inline.id),
        );
      }
    }
  }

  // ---------------------------------------------------------------- body

  static void _joinBody(
    WmlDocument target,
    WmlDocument source,
    WordJoinBreak breakKind,
  ) {
    final sections = source.sections;
    if (sections.isEmpty) return;
    if (breakKind == WordJoinBreak.page) {
      final first = sections.first;
      final blocks = first.blocks;
      if (blocks.isNotEmpty) {
        final head = blocks.first;
        if (head is WmlParagraph) {
          head.properties.pageBreakBefore = true;
        } else {
          blocks.insert(
            0,
            WmlParagraph(inlines: [WmlBreak(WmlBreakType.page)]),
          );
        }
        target.sections.last.blocks.addAll(blocks);
      }
      target.sections.addAll(sections.skip(1));
    } else {
      final first = sections.first;
      if (first.breakKind == WmlSectionBreakKind.continuous) {
        first.breakKind = WmlSectionBreakKind.nextPage;
      }
      target.sections.addAll(sections);
    }
    // A section must not end in a table.
    for (final section in target.sections) {
      if (section.blocks.isEmpty || section.blocks.last is WmlTable) {
        section.blocks.add(WmlParagraph());
      }
    }
  }

  // ------------------------------------------------------------ numbering

  /// Copies every list definition of [from] into [into] under new IDs and
  /// returns the old → new `numId` map.
  static Map<int, int> _joinNumbering(
    OpcPackage into,
    OpcPackage from,
    WmlDocument target,
    WmlDocument source,
    List<WordJoinWarning> warnings,
  ) {
    final sourcePart = _relatedPart(from, RelationshipTypes.numbering);
    if (sourcePart == null) return const {};
    final sourceRoot = XmlDocument.parse(sourcePart.readText()).root;
    if (sourceRoot == null) return const {};
    final targetPart = _relatedPart(
      into,
      RelationshipTypes.numbering,
      create: (
        'numbering.xml',
        OfficeContentTypes.wordNumbering,
        '<w:numbering xmlns:w="${OfficeNamespaces.w}"/>',
      ),
    )!;
    final document = XmlDocument.parse(targetPart.readText());
    final root = document.root!;
    int? id(XmlElement node, String name) =>
        int.tryParse(node.getAttribute(name) ?? '');
    final usedNums = <int>{
      // The serializer adds default bullet and number lists as 1 and 2.
      1,
      2,
      for (final node in root.childrenNamed('num')) ?id(node, 'numId'),
      for (final paragraph in _storyParagraphs(target))
        ?paragraph.properties.numId,
      for (final style in target.styles) ?style.numId,
    };
    final usedAbstracts = <int>{
      1,
      2,
      for (final node in root.childrenNamed('abstractNum'))
        ?id(node, 'abstractNumId'),
    };
    if (sourceRoot.childrenNamed('numPicBullet').isNotEmpty) {
      warnings.add(
        const WordJoinWarning(
          'picture_bullets',
          'Picture bullets of an appended document are shown as plain '
              'bullets.',
        ),
      );
    }
    int next(Set<int> used) {
      var value = 1;
      while (used.contains(value)) {
        value++;
      }
      used.add(value);
      return value;
    }

    final random = Random();
    final abstracts = <int, int>{};
    final firstNum = root.children.indexWhere(
      (node) => node is XmlElement && node.localName == 'num',
    );
    var insertAt = firstNum < 0 ? _numberingEnd(root) : firstNum;
    for (final node in sourceRoot.childrenNamed('abstractNum')) {
      final old = id(node, 'abstractNumId');
      if (old == null) continue;
      final fresh = next(usedAbstracts);
      abstracts[old] = fresh;
      final copy = _selfContained(node.copy(), sourceRoot);
      _setW(copy, 'abstractNumId', '$fresh');
      // Word identifies a list by nsid; a copied list is a different list.
      copy
          .firstChild('nsid', namespaceUri: OfficeNamespaces.w)
          ?.setAttribute(
            'val',
            random
                .nextInt(0x7FFFFFFF)
                .toRadixString(16)
                .toUpperCase()
                .padLeft(8, '0'),
            prefix: 'w',
            namespaceUri: OfficeNamespaces.w,
          );
      for (final level in copy.childrenNamed('lvl')) {
        level.children.removeWhere(
          (child) => child is XmlElement && child.localName == 'lvlPicBulletId',
        );
      }
      root.children.insert(insertAt++, copy..parent = root);
    }
    final nums = <int, int>{};
    for (final node in sourceRoot.childrenNamed('num')) {
      final old = id(node, 'numId');
      if (old == null) continue;
      final fresh = next(usedNums);
      nums[old] = fresh;
      final copy = _selfContained(node.copy(), sourceRoot);
      _setW(copy, 'numId', '$fresh');
      final abstract = copy.firstChild('abstractNumId');
      final oldAbstract = abstract == null ? null : id(abstract, 'val');
      if (abstract != null && abstracts[oldAbstract] != null) {
        _setW(abstract, 'val', '${abstracts[oldAbstract]}');
      }
      root.children.insert(_numberingEnd(root), copy..parent = root);
    }
    targetPart.writeText(document.toXmlString());
    return nums;
  }

  /// Where a `w:num` goes: before `w:numIdMacAtCleanup`, or at the end.
  static int _numberingEnd(XmlElement root) {
    final cleanup = root.children.indexWhere(
      (node) => node is XmlElement && node.localName == 'numIdMacAtCleanup',
    );
    return cleanup < 0 ? root.children.length : cleanup;
  }

  static void _remapNumbering(WmlDocument source, Map<int, int> numbering) {
    if (numbering.isEmpty) return;
    for (final paragraph in _storyParagraphs(source)) {
      final id = paragraph.properties.numId;
      if (id != null && numbering[id] != null) {
        paragraph.properties.numId = numbering[id];
      }
    }
    source.styles = [
      for (final style in source.styles)
        style.numId != null && numbering[style.numId] != null
            ? _withNumId(style, numbering[style.numId]!)
            : style,
    ];
  }

  static WmlStyle _withNumId(WmlStyle style, int numId) => WmlStyle(
    id: style.id,
    name: style.name,
    nameAr: style.nameAr,
    headingLevel: style.headingLevel,
    justification: style.justification,
    bold: style.bold,
    italic: style.italic,
    fontSizePoints: style.fontSizePoints,
    color: style.color,
    spacingBefore: style.spacingBefore,
    spacingAfter: style.spacingAfter,
    font: style.font,
    csFont: style.csFont,
    basedOn: style.basedOn,
    numId: numId,
    ilvl: style.ilvl,
    indent: style.indent,
  );

  // --------------------------------------------------------------- styles

  static void _joinStyles(
    OpcPackage into,
    OpcPackage from,
    WmlDocument target,
    WmlDocument source,
    Map<int, int> numbering,
    List<WordJoinWarning> warnings,
  ) {
    final sourcePart = _relatedPart(from, RelationshipTypes.styles);
    if (sourcePart == null) return;
    final sourceRoot = XmlDocument.parse(sourcePart.readText()).root;
    if (sourceRoot == null) return;
    final targetPart = _relatedPart(
      into,
      RelationshipTypes.styles,
      create: (
        'styles.xml',
        OfficeContentTypes.wordStyles,
        '<w:styles xmlns:w="${OfficeNamespaces.w}"/>',
      ),
    )!;
    final document = XmlDocument.parse(targetPart.readText());
    final root = document.root!;
    String? styleId(XmlElement node) =>
        node.getAttribute('styleId', namespaceUri: OfficeNamespaces.w);
    final existing = <String, XmlElement>{
      for (final node in root.childrenNamed('style'))
        if (styleId(node) case final String id) id: node,
    };
    final sourceStyles = {for (final style in source.styles) style.id: style};
    final targetStyles = {for (final style in target.styles) style.id: style};
    final differing = <String>[];
    var changed = false;
    for (final node in sourceRoot.childrenNamed('style')) {
      final id = styleId(node);
      if (id == null) continue;
      // Compare as written: both may share a template's list IDs.
      final original = _canonical(node);
      final copy = _selfContained(node.copy(), sourceRoot);
      for (final numId in _descendants(copy).where(
        (element) =>
            element.localName == 'numId' &&
            element.parent?.localName == 'numPr',
      )) {
        final old = int.tryParse(
          numId.getAttribute('val', namespaceUri: OfficeNamespaces.w) ?? '',
        );
        if (old != null && numbering[old] != null) {
          _setW(numId, 'val', '${numbering[old]}');
        }
      }
      final present = existing[id];
      if (present != null) {
        if (_canonical(present) != original) differing.add(id);
        continue;
      }
      root.addChild(copy);
      existing[id] = copy;
      changed = true;
      // The model entry keeps the copied XML when the target is saved.
      final style = sourceStyles[id];
      if (style != null && !targetStyles.containsKey(id)) {
        target.styles.add(style);
        target.importedStyles[id] = style;
        targetStyles[id] = style;
      }
    }
    final defaults = [
      for (final node in [root, sourceRoot])
        node.firstChild('docDefaults', namespaceUri: OfficeNamespaces.w),
    ];
    if (defaults.every((node) => node != null) &&
        _canonical(defaults.first!) != _canonical(defaults.last!)) {
      warnings.add(
        const WordJoinWarning(
          'document_defaults',
          'The appended document has other default fonts or spacing; its '
              'text now uses those of the first document.',
        ),
      );
    }
    if (differing.isNotEmpty) {
      warnings.add(
        WordJoinWarning(
          'style_conflict',
          'Both documents define the style${differing.length == 1 ? '' : 's'} '
              '${differing.take(20).join(', ')}'
              '${differing.length > 20 ? ' and ${differing.length - 20} more' : ''}'
              ' differently; the first document\'s definition is used.',
        ),
      );
    }
    if (changed) targetPart.writeText(document.toXmlString());
  }

  /// The element as text without the revision-save IDs Word adds.
  static String _canonical(XmlElement element) {
    final copy = element.copy();
    void strip(XmlElement node) {
      node.attributes.removeWhere(
        (attribute) =>
            attribute.prefix == 'xmlns' ||
            (attribute.prefix.isEmpty && attribute.localName == 'xmlns') ||
            attribute.localName.startsWith('rsid'),
      );
      node.children.removeWhere(
        (child) => child is XmlElement && child.localName == 'rsid',
      );
      for (final child in node.childElements) {
        strip(child);
      }
    }

    strip(copy);
    return XmlDocument(root: copy).toXmlString(declaration: false);
  }

  // ---------------------------------------------------------------- notes

  static void _joinNotes(
    OpcPackage into,
    WmlDocument target,
    WmlDocument source,
  ) {
    for (final endnote in [false, true]) {
      final incoming = endnote ? source.endnotes : source.footnotes;
      if (incoming.isEmpty) continue;
      final existing = endnote ? target.endnotes : target.footnotes;
      final used = <int>{
        for (final note in existing) note.id,
        // Separator definitions stay in the package part and own their IDs.
        ..._noteIdsInPart(into, endnote: endnote),
      };
      var next = 1;
      final map = <int, int>{};
      for (final note in incoming) {
        while (used.contains(next)) {
          next++;
        }
        map[note.id] = next;
        used.add(next);
        note.id = next;
      }
      for (final paragraph in _storyParagraphs(source)) {
        final properties = paragraph.properties;
        if (properties.noteId != null &&
            properties.endnoteRef == endnote &&
            map[properties.noteId] != null) {
          properties.noteId = map[properties.noteId];
        }
        for (final inline in paragraph.inlines) {
          if (inline is WmlRun &&
              inline.noteRefId != null &&
              inline.noteRefEndnote == endnote &&
              map[inline.noteRefId] != null) {
            inline.noteRefId = map[inline.noteRefId];
          }
        }
      }
      existing.addAll(incoming);
      incoming.clear();
    }
  }

  static Set<int> _noteIdsInPart(OpcPackage package, {required bool endnote}) {
    final part = _relatedPart(
      package,
      endnote ? RelationshipTypes.endnotes : RelationshipTypes.footnotes,
    );
    if (part == null) return const {};
    final root = XmlDocument.parse(part.readText()).root;
    if (root == null) return const {};
    return {
      for (final node in root.childrenNamed(endnote ? 'endnote' : 'footnote'))
        if (int.tryParse(
              node.getAttribute('id', namespaceUri: OfficeNamespaces.w) ?? '',
            )
            case final int id)
          id,
    };
  }

  // ------------------------------------------------------------- comments

  static void _joinComments(WmlDocument target, WmlDocument source) {
    if (source.comments.isEmpty) return;
    var next = WordComment.nextId(target);
    if (next < 0) next = 0;
    final map = <int, int>{};
    for (final comment in source.comments) {
      map[comment.id] = next++;
    }
    final paragraphIds = <String>{
      for (final comment in target.comments)
        ?comment.paragraphId?.toUpperCase(),
    };
    final random = Random();
    for (final comment in source.comments) {
      comment.id = map[comment.id]!;
      if (comment.parentId != null) comment.parentId = map[comment.parentId];
      final paragraphId = comment.paragraphId;
      if (paragraphId != null && !paragraphIds.add(paragraphId.toUpperCase())) {
        String fresh;
        do {
          fresh = random
              .nextInt(0x7FFFFFFF)
              .toRadixString(16)
              .toUpperCase()
              .padLeft(8, '0');
        } while (!paragraphIds.add(fresh));
        comment.paragraphId = fresh;
      }
    }
    for (final paragraph in _storyParagraphs(source)) {
      for (final inline in paragraph.inlines) {
        if (inline is WmlRun && inline.commentIds.isNotEmpty) {
          inline.commentIds = [
            for (final id in inline.commentIds) map[id] ?? id,
          ];
        }
      }
    }
    target.comments.addAll(source.comments);
    source.comments.clear();
  }

  // ------------------------------------------------------------ bookmarks

  static void _joinBookmarks(
    WmlDocument target,
    WmlDocument source,
    List<WordJoinWarning> warnings,
  ) {
    // Names and IDs the target uses, and those allocated so far.
    final taken = <String>{};
    final names = <String>{};
    final ids = <String>{};
    for (final paragraph in _storyParagraphs(target)) {
      final generated = paragraph.properties.bookmarkName;
      if (generated != null) taken.add(generated.toLowerCase());
      for (final inline in paragraph.inlines) {
        if (inline is! WmlBookmarkBoundary) continue;
        ids.add(_canonicalId(inline.id));
        if (inline.isStart && inline.name != null) {
          taken.add(inline.name!.toLowerCase());
        }
      }
    }
    final paragraphs = _storyParagraphs(source).toList();
    names.addAll(taken);
    for (final paragraph in paragraphs) {
      final generated = paragraph.properties.bookmarkName;
      if (generated != null) names.add(generated.toLowerCase());
      for (final inline in paragraph.inlines) {
        if (inline is WmlBookmarkBoundary && inline.isStart) {
          names.add(inline.name?.toLowerCase() ?? '');
        }
      }
    }
    final renamed = <String, String>{};
    String rename(String original) => renamed.putIfAbsent(original, () {
      var base = original.replaceAll(RegExp('[^A-Za-z0-9_]'), '_');
      if (base.isEmpty || !RegExp('^[A-Za-z_]').hasMatch(base)) {
        base = 'Bookmark_$base';
      }
      for (var number = 2; ; number++) {
        final suffix = '_$number';
        final name =
            '${base.substring(0, min(base.length, 40 - suffix.length))}'
            '$suffix';
        if (names.add(name.toLowerCase())) return name;
      }
    });
    final idMap = <String, String>{};
    var nextId = 1;
    String freshId(String original) {
      final canonical = _canonicalId(original);
      if (!ids.contains(canonical)) return original;
      while (ids.contains('$nextId')) {
        nextId++;
      }
      return '${nextId++}';
    }

    // Starts decide names and IDs; ends follow the ID of their start.
    for (final paragraph in paragraphs) {
      final generated = paragraph.properties.bookmarkName;
      if (generated != null && taken.contains(generated.toLowerCase())) {
        rename(generated);
      }
      for (final inline in paragraph.inlines) {
        if (inline is! WmlBookmarkBoundary || !inline.isStart) continue;
        final name = inline.name;
        if (name != null && taken.contains(name.toLowerCase())) rename(name);
        idMap[_canonicalId(inline.id)] ??= freshId(inline.id);
      }
    }
    ids.addAll(idMap.values.map(_canonicalId));
    if (renamed.isEmpty &&
        idMap.entries.every((e) => _canonicalId(e.value) == e.key)) {
      return;
    }
    for (final paragraph in paragraphs) {
      final properties = paragraph.properties;
      if (renamed[properties.bookmarkName] case final name?) {
        properties.bookmarkName = name;
      }
      if (renamed[properties.sourceBookmarkName] case final name?) {
        properties.sourceBookmarkName = name;
      }
      for (var index = 0; index < paragraph.inlines.length; index++) {
        final inline = paragraph.inlines[index];
        if (inline is WmlBookmarkBoundary) {
          final id = idMap[_canonicalId(inline.id)] ?? inline.id;
          final name = inline.isStart
              ? (renamed[inline.name] ?? inline.name)
              : null;
          if (id != inline.id || name != inline.name) {
            paragraph.inlines[index] = _boundary(inline, id, name);
          }
        } else if (inline is WmlRun) {
          final anchor = inline.hyperlink?.anchor;
          if (anchor != null && renamed[anchor] != null) {
            inline.hyperlink = WmlHyperlink(anchor: renamed[anchor]);
          }
          final field = inline.fieldInstruction;
          if (field != null) {
            inline.fieldInstruction = _retarget(field, renamed);
          }
        }
      }
    }
    if (renamed.isNotEmpty) {
      final shown = renamed.entries
          .take(10)
          .map((entry) => '${entry.key} → ${entry.value}')
          .join(', ');
      final more = renamed.length > 10
          ? ' and ${renamed.length - 10} more'
          : '';
      warnings.add(
        WordJoinWarning(
          'bookmarks_renamed',
          'Bookmarks of an appended document were renamed: $shown$more.',
        ),
      );
    }
  }

  static String _retarget(String instruction, Map<String, String> renamed) =>
      instruction.replaceAllMapped(
        RegExp(r'\b(REF|PAGEREF|NOTEREF)(\s+)([A-Za-z_][\w]*)'),
        (match) => '${match[1]}${match[2]}${renamed[match[3]!] ?? match[3]}',
      );

  static WmlBookmarkBoundary _boundary(
    WmlBookmarkBoundary marker,
    String id,
    String? name,
  ) {
    var source = marker.sourceXml;
    if (source != null) {
      final element = XmlDocument.parse(source).root!;
      _setW(element, 'id', id);
      if (marker.isStart && name != null) _setW(element, 'name', name);
      source = XmlDocument(root: element).toXmlString(declaration: false);
    }
    return WmlBookmarkBoundary(
      id: id,
      isStart: marker.isStart,
      name: marker.isStart ? name : null,
      sourceXml: source,
    );
  }

  static String _canonicalId(String id) {
    try {
      return WordBookmarks.canonicalId(id);
    } on StateError {
      return id;
    }
  }

  // ------------------------------------------------------------ revisions

  static void _joinRevisions(
    WmlDocument target,
    WmlDocument source,
    Map<WmlRevision, WmlParagraph?> targets,
  ) {
    if (source.revisions.isEmpty) return;
    var next = 1;
    for (final revision in target.revisions) {
      if (revision.id >= next) next = revision.id + 1;
    }
    for (final revision in source.revisions) {
      final paragraph = targets[revision];
      if (paragraph == null) continue;
      target.revisions.add(
        WmlRevision(
          id: next++,
          kind: revision.kind,
          paragraphIndex: -1,
          start: revision.start,
          end: revision.end,
          text: revision.text,
          author: revision.author,
          dateIso: revision.dateIso,
          accepted: revision.accepted,
          targetParagraph: paragraph,
          conflict: revision.conflict,
          previousPropertiesXml: revision.previousPropertiesXml,
          propertyChangeXml: revision.propertyChangeXml,
          moveName: revision.moveName,
          moveStory: revision.moveStory,
          moveStartXml: revision.moveStartXml,
          moveEndXml: revision.moveEndXml,
          nativeWrapper: revision.nativeWrapper,
          nativeAncestors: revision.nativeAncestors,
          emptyFormattingAnchor: revision.emptyFormattingAnchor,
        ),
      );
    }
    source.revisions.clear();
  }

  // -------------------------------------------------------------- helpers

  /// Every paragraph of every story: body (with tables, frames and TOCs),
  /// headers and footers, notes and comments.
  static Iterable<WmlParagraph> _storyParagraphs(WmlDocument document) =>
      _stories(document).expand((story) => story);

  static Iterable<List<WmlParagraph>> _stories(WmlDocument document) sync* {
    yield [
      for (final section in document.sections) ...[
        ...WordTree.paragraphs(section.blocks),
        for (final toc in WordTree.descendants(
          section.blocks,
        ).whereType<WmlToc>())
          ...?_tocSource(toc),
      ],
    ];
    for (final section in document.sections) {
      yield section.header;
      yield section.footer;
      yield section.firstHeader;
      yield section.firstFooter;
      yield section.evenHeader;
      yield section.evenFooter;
    }
    for (final note in [...document.footnotes, ...document.endnotes]) {
      yield note.allParagraphs.toList();
    }
    for (final comment in document.comments) {
      yield comment.paragraphs;
    }
  }

  static List<WmlParagraph>? _tocSource(WmlToc toc) {
    try {
      return WordToc.nativeParagraphs(toc);
    } on Object {
      return null;
    }
  }

  /// The part [package]'s main document relates to with [type], created
  /// from [create] (name, content type, XML) when it is missing.
  static PackagePart? _relatedPart(
    OpcPackage package,
    String type, {
    (String, String, String)? create,
  }) {
    final office = package.packageRelationships.firstByType(
      RelationshipTypes.officeDocument,
    );
    final main = office == null
        ? '/word/document.xml'
        : package.packageRelationships.resolve(office);
    final relationships = package.relationshipsFor(main);
    final relationship = relationships.firstByType(type);
    if (relationship != null) {
      if (relationship.targetMode == RelationshipTargetMode.external) {
        return null;
      }
      final part = package.getPart(relationships.resolve(relationship));
      if (part != null || create == null) return part;
    }
    if (create == null) return null;
    final (name, contentType, xml) = create;
    final uri = OpcUris.resolve(main, name);
    final part =
        package.getPart(uri) ??
        (package.createPart(uri, contentType)..writeText(xml));
    if (relationship == null) {
      relationships.add(type: type, target: OpcUris.relativize(main, uri));
    }
    return part;
  }

  static void _setW(XmlElement element, String name, String value) => element
      .setAttribute(name, value, prefix: 'w', namespaceUri: OfficeNamespaces.w);

  static Iterable<XmlElement> _descendants(XmlElement element) sync* {
    for (final child in element.childElements) {
      yield child;
      yield* _descendants(child);
    }
  }

  /// Declares on [copy] every namespace prefix it uses that [scope] (the
  /// root it was copied from) declared, so it stays valid in another part.
  static XmlElement _selfContained(XmlElement copy, XmlElement scope) {
    final declared = <String, String>{
      for (final attribute in scope.attributes)
        if (attribute.prefix == 'xmlns') attribute.localName: attribute.value,
    };
    final used = <String>{};
    void collect(XmlElement node) {
      if (node.prefix.isNotEmpty) used.add(node.prefix);
      for (final attribute in node.attributes) {
        if (attribute.prefix.isNotEmpty &&
            attribute.prefix != 'xmlns' &&
            attribute.prefix != 'xml') {
          used.add(attribute.prefix);
        }
      }
      for (final child in node.childElements) {
        collect(child);
      }
    }

    collect(copy);
    final present = {
      for (final attribute in copy.attributes)
        if (attribute.prefix == 'xmlns') attribute.localName,
    };
    for (final prefix in used) {
      final uri =
          declared[prefix] ?? (prefix == 'w' ? OfficeNamespaces.w : null);
      if (uri == null || present.contains(prefix)) continue;
      copy.setAttribute(prefix, uri, prefix: 'xmlns');
    }
    return copy;
  }
}

/// Copies package parts that preserved XML of an appended document refers
/// to, renaming a part when the target already has different bytes there.
final class _PartPorter {
  _PartPorter(this.from, this.into, this.warnings);

  final OpcPackage from;
  final OpcPackage into;
  final List<WordJoinWarning> warnings;
  final _copied = <String, String>{};
  var _failed = false;

  void portDocument(WmlDocument document) {
    for (final section in document.sections) {
      _blocks(section.blocks);
      for (final entry in section.preservedStories.entries.toList()) {
        section.preservedStories[entry.key] = _block(entry.value);
      }
      for (final story in [
        section.header,
        section.footer,
        section.firstHeader,
        section.firstFooter,
        section.evenHeader,
        section.evenFooter,
      ]) {
        story.forEach(_paragraph);
      }
      for (final visuals in [
        section.headerVisuals,
        section.footerVisuals,
        section.firstHeaderVisuals,
        section.firstFooterVisuals,
        section.evenHeaderVisuals,
        section.evenFooterVisuals,
      ]) {
        visuals.forEach(_visual);
      }
    }
    for (final note in [...document.footnotes, ...document.endnotes]) {
      _blocks(note.blocks);
    }
    if (_failed) {
      warnings.add(
        const WordJoinWarning(
          'embedded_content',
          'Some embedded content of an appended document could not be '
              'copied.',
        ),
      );
    }
  }

  void _blocks(List<WmlBlock> blocks) {
    for (var index = 0; index < blocks.length; index++) {
      final block = blocks[index];
      if (block is WmlOpaqueBlock) {
        blocks[index] = _block(block);
      } else if (block is WmlVisual) {
        _visual(block);
      } else if (block is WmlParagraph) {
        _paragraph(block);
      } else {
        for (final children in WordTree.childLists(block)) {
          _blocks(children);
        }
      }
    }
  }

  void _paragraph(WmlParagraph paragraph) {
    final inlines = paragraph.inlines;
    for (var index = 0; index < inlines.length; index++) {
      final inline = inlines[index];
      if (inline is WmlOpaqueInline) {
        inlines[index] = WmlOpaqueInline(
          content: _block(inline.content),
          runPropertiesXml: inline.runPropertiesXml,
        );
      } else if (inline is WmlRun) {
        if (inline.inlineVisual case final visual?) _visual(visual);
      }
    }
  }

  void _visual(WmlVisual visual) {
    final object = visual.visual.object;
    if (object == null) return;
    visual.visual.object = OfficeVisualObject(
      _block(object.content),
      object.preview,
      width: object.width,
      height: object.height,
      picture: object.picture,
      offsetX: object.offsetX,
      offsetY: object.offsetY,
    );
  }

  WmlOpaqueBlock _block(WmlOpaqueBlock block) {
    var changed = false;
    final relationships = <WmlOpaqueRelationship>[];
    for (final relationship in block.relationships) {
      if (relationship.targetMode == RelationshipTargetMode.external) {
        relationships.add(relationship);
        continue;
      }
      final target = _part(relationship.target);
      if (target != relationship.target) changed = true;
      relationships.add(
        WmlOpaqueRelationship(
          id: relationship.id,
          type: relationship.type,
          target: target,
          targetMode: relationship.targetMode,
          contentType: relationship.contentType,
          sha256: relationship.sha256,
        ),
      );
    }
    final anchor = block.headerAnchor;
    if (anchor != null) _paragraph(anchor);
    if (!changed) return block;
    return WmlOpaqueBlock(
      xml: block.xml,
      sourcePartUri: block.sourcePartUri,
      relationships: relationships,
      headerAnchor: anchor,
    );
  }

  /// The URI in [into] that holds a copy of part [uri] of [from].
  String _part(String uri) {
    final known = _copied[uri];
    if (known != null) return known;
    final source = from.getPart(uri);
    if (source == null) {
      _failed = true;
      return _copied[uri] = uri;
    }
    var target = uri;
    final existing = into.getPart(uri);
    if (existing != null) {
      if (existing.contentType == source.contentType &&
          _same(existing.bytesView, source.bytesView)) {
        return _copied[uri] = uri;
      }
      final dot = uri.lastIndexOf('.');
      final slash = uri.lastIndexOf('/');
      final stem = dot > slash ? uri.substring(0, dot) : uri;
      final extension = dot > slash ? uri.substring(dot) : '';
      for (var number = 2; ; number++) {
        target = '${stem}_joined$number$extension';
        if (into.getPart(target) == null) break;
      }
    }
    _copied[uri] = target;
    into.createPart(target, source.contentType, source.bytesView);
    // The copy keeps its own relationships, with their IDs, to copies of
    // their targets.
    final sourceRelationships = from.relationshipsFor(uri);
    final targetRelationships = into.relationshipsFor(target);
    for (final relationship in sourceRelationships.items) {
      final external =
          relationship.targetMode == RelationshipTargetMode.external;
      final resolved = external
          ? relationship.target
          : _part(sourceRelationships.resolve(relationship));
      targetRelationships.add(
        id: relationship.id,
        type: relationship.type,
        target: external ? resolved : OpcUris.relativize(target, resolved),
        targetMode: relationship.targetMode,
      );
    }
    return target;
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
