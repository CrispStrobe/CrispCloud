import '../cos/pdf_cos.dart';
import '../interp/pdf_display_list.dart';
import '../model/pdf_annot.dart';
import '../model/pdf_extra.dart';
import '../model/pdf_file.dart';

/// Text helpers for an opened [PdfFile].
abstract final class PdfExtract {
  /// pageText API.
  static String pageText(PdfFile file, int pageIndex) {
    final PdfDisplayList list = file.displayList(pageIndex);
    if (file.redactions.isEmpty) {
      return list.plainText;
    }
    final StringBuffer buf = StringBuffer();
    for (final PdfTextRun run in list.runs) {
      if (_hidden(file, pageIndex, run.x, run.y, run.width, run.height)) {
        continue;
      }
      if (buf.isNotEmpty && run.breakBefore) {
        buf.write('\n');
      }
      buf.write(run.text);
    }
    return buf.toString();
  }

  static bool _hidden(
    PdfFile file,
    int page,
    double x,
    double y,
    double w,
    double h,
  ) {
    for (final PdfRedactRect r in file.redactions) {
      if (r.pageIndex != page) {
        continue;
      }
      final bool overlap =
          x < r.rect.x + r.rect.width &&
          x + w > r.rect.x &&
          y < r.rect.y + r.rect.height &&
          y + h > r.rect.y;
      if (overlap) {
        return true;
      }
    }
    return false;
  }

  /// documentText API.
  static String documentText(PdfFile file) {
    final StringBuffer buf = StringBuffer();
    for (int i = 0; i < file.pageCount; i++) {
      final String text = pageText(file, i);
      if (text.isEmpty) {
        continue;
      }
      if (buf.isNotEmpty) {
        buf.write('\n');
      }
      buf.write(text);
    }
    return buf.toString();
  }

  /// Extracts text in the authored tag order, with uncovered visible text
  /// appended in physical page and stream order.
  static String readingOrder(
    PdfFile file, {
    List<PdfDisplayList>? lists,
    int? pageIndex,
  }) => readingBlocks(
    file,
    lists: lists,
    pageIndex: pageIndex,
  ).map((block) => block.text).where((text) => text.isNotEmpty).join('\n');

  /// Ordered, navigable text and alternatives for a document or one page.
  ///
  /// The optional [lists] reuse current interpretations (for example with
  /// layer toggles applied). Their page indices must match the source PDF.
  static List<PdfReadingBlock> readingBlocks(
    PdfFile file, {
    List<PdfDisplayList>? lists,
    int? pageIndex,
    bool includeUnmapped = true,
  }) {
    if (pageIndex != null && (pageIndex < 0 || pageIndex >= file.pageCount)) {
      return const [];
    }
    return _TaggedReading(
      structure: file.structTree,
      pageCount: file.pageCount,
      language: file.info.language,
      redactions: file.redactions,
      readPage: file.displayList,
      lists: lists,
      requestedPage: pageIndex,
    ).read(includeUnmapped);
  }

  /// Extracts reading blocks from prepared page runs without the source
  /// PDF, image buffers, or drawing commands. Missing pages have no text.
  static List<PdfReadingBlock> readingBlocksFromLists({
    required PdfStructNode? structure,
    required List<PdfDisplayList> lists,
    required int pageCount,
    String language = '',
    List<PdfRedactRect> redactions = const [],
    int? pageIndex,
    bool includeUnmapped = true,
  }) {
    if (pageIndex != null && (pageIndex < 0 || pageIndex >= pageCount)) {
      return const [];
    }
    return _TaggedReading(
      structure: structure,
      pageCount: pageCount,
      language: language,
      redactions: redactions,
      lists: lists,
      requestedPage: pageIndex,
    ).read(includeUnmapped);
  }

  /// paragraphs API.
  static List<String> paragraphs(PdfFile file) {
    return <String>[
      for (int i = 0; i < file.pageCount; i++)
        ...pageText(
          file,
          i,
        ).split(RegExp(r'\n+')).where((String line) => line.trim().isNotEmpty),
    ];
  }
}

/// Identifies selectable text by its original display-list position.
final class PdfReadingSpan {
  const PdfReadingSpan(this.pageIndex, this.runIndex, this.run);

  final int pageIndex;
  final int runIndex;
  final PdfTextRun run;

  (int, int) get _position => (pageIndex, runIndex);
}

/// A tagged paragraph, heading, or replacement, or uncovered page text.
final class PdfReadingBlock {
  PdfReadingBlock({
    required this.text,
    required this.role,
    required this.language,
    required this.pageIndex,
    required List<PdfReadingSpan> spans,
    this.isFallback = false,
    this.isReplacement = false,
  }) : spans = List.unmodifiable(spans);

  final String text;
  final String role;
  final String language;
  final int? pageIndex;
  final List<PdfReadingSpan> spans;
  final bool isFallback;

  /// Structure ActualText, alternate text, or an object reference label.
  final bool isReplacement;

  /// Reading text associated with a single physical page.
  String textOnPage(int page) {
    if (spans.isEmpty) return pageIndex == page ? text : '';
    if (spans.every((span) => span.pageIndex == page)) return text;
    return _selectedText(
      (span) => span.pageIndex == page ? (0, span.run.text.length) : null,
    );
  }

  /// Extracts the selected slices, whose offsets are UTF-16 code units.
  ///
  /// A whole replacement applies only when all of its source spans are fully
  /// selected. A partial selection keeps its source characters. A literal
  /// empty replacement suppresses source text in reading-order copy.
  String selectedText(
    (int, int)? Function(int pageIndex, int runIndex) range,
  ) => _selectedText((span) => range(span.pageIndex, span.runIndex));

  String _selectedText((int, int)? Function(PdfReadingSpan) range) {
    if (spans.isEmpty || isReplacement && text.isEmpty) return '';
    final excerpts = <(PdfReadingSpan, String)>[];
    var complete = true;
    for (final span in spans) {
      final match = range(span);
      final source = span.run.text;
      if (match == null || match.$1 >= match.$2) {
        complete = false;
        continue;
      }
      final start = match.$1.clamp(0, source.length);
      final end = match.$2.clamp(start, source.length);
      if (start != 0 || end != source.length) complete = false;
      if (start == end) continue;
      excerpts.add((
        span,
        source.substring(
          _scalarBoundary(source, start, -1),
          _scalarBoundary(source, end, 1),
        ),
      ));
    }
    if (complete) return text;
    return _joinSpans(excerpts, inferGaps: !isFallback);
  }

  static int _scalarBoundary(String text, int offset, int direction) {
    if (offset > 0 && offset < text.length) {
      final previous = text.codeUnitAt(offset - 1);
      final next = text.codeUnitAt(offset);
      if (previous >= 0xd800 &&
          previous <= 0xdbff &&
          next >= 0xdc00 &&
          next <= 0xdfff) {
        return offset + direction;
      }
    }
    return offset;
  }
}

typedef _MarkedKey = (int, PdfCosRef?);
typedef _SpanText = (PdfReadingSpan, String);

final _space = RegExp(r'\s');

String _joinSpans(Iterable<_SpanText> spans, {required bool inferGaps}) {
  final out = StringBuffer();
  _SpanText? previous;
  for (final (span, text) in spans) {
    if (text.isEmpty) continue;
    if (previous case final before?) {
      if (_separator(before, (span, text), inferGaps: inferGaps)
          case final separator?) {
        out.write(separator);
      }
    }
    out.write(text);
    previous = (span, text);
  }
  return out.toString();
}

String? _separator(
  _SpanText before,
  _SpanText after, {
  required bool inferGaps,
}) {
  final (left, first) = before;
  final (right, second) = after;
  if (left.pageIndex != right.pageIndex) return '\n';
  final a = left.run;
  final b = right.run;
  if (b.breakBefore && (!inferGaps || left.runIndex + 1 == right.runIndex)) {
    return '\n';
  }
  if (!inferGaps ||
      _space.hasMatch(first[first.length - 1]) ||
      _space.hasMatch(second[0])) {
    return null;
  }
  final height = a.height < b.height ? a.height : b.height;
  if (height <= 0) return null;
  final centerDistance = (a.y + a.height / 2 - b.y - b.height / 2).abs();
  if (centerDistance > height * .8) return '\n';
  final gap = a.x <= b.x ? b.x - a.x - a.width : a.x - b.x - b.width;
  return gap > height * .24 ? ' ' : null;
}

final class _PageText {
  _PageText(this.index, this.runs, this.redactions);

  final int index;
  final List<PdfTextRun> runs;
  final List<PdfRedactRect> redactions;
  late final spans = [
    for (final (position, run) in runs.indexed)
      PdfReadingSpan(index, position, run),
  ];
  late final hidden = {
    for (final span in spans)
      if (redactions.any((entry) => _intersects(span.run, entry.rect)))
        span.runIndex,
  };
  late final _marked = _indexMarks();
  late final _annotations = _indexAnnotations();

  Map<_MarkedKey, List<PdfReadingSpan>> _indexMarks() {
    final marked = <_MarkedKey, List<PdfReadingSpan>>{};
    for (final span in spans) {
      final run = span.run;
      if (run.markedContent == null && run.additionalMarkedContent.isEmpty) {
        continue;
      }
      final keys = <_MarkedKey>{};
      for (final branch in [
        run.markedContent,
        ...run.additionalMarkedContent,
      ]) {
        var mark = branch;
        for (var depth = 0; mark != null && depth < 64; depth++) {
          final current = mark;
          if (current.stream case final stream?) {
            keys.add((current.mcid, stream));
          }
          if (current.inPageContent) keys.add((current.mcid, null));
          mark = current.parent;
        }
      }
      for (final key in keys) {
        (marked[key] ??= []).add(span);
      }
    }
    return marked;
  }

  Map<PdfCosRef, List<PdfReadingSpan>> _indexAnnotations() {
    final annotations = <PdfCosRef, List<PdfReadingSpan>>{};
    for (final span in spans) {
      if (span.run.annotation case final ref?) {
        (annotations[ref] ??= []).add(span);
      }
    }
    return annotations;
  }

  List<PdfReadingSpan> match(PdfStructNode node) {
    final stream = node.streamObjectId;
    final id = node.mcid;
    if (id != null) {
      return _marked[(
            id,
            stream == null
                ? null
                : PdfCosRef(stream, node.streamGeneration ?? 0),
          )] ??
          const [];
    }
    final object = node.objectId;
    return node.role == 'OBJR' && object != null
        ? _annotations[PdfCosRef(object, node.objectGeneration ?? 0)] ??
              const []
        : const [];
  }

  static bool _intersects(PdfTextRun run, PdfRect rect) =>
      run.x < rect.x + rect.width &&
      run.x + run.width > rect.x &&
      run.y < rect.y + rect.height &&
      run.y + run.height > rect.y;
}

final class _ReadingChunk {
  _ReadingChunk({
    required this.group,
    required this.role,
    required this.language,
    required this.page,
    required this.spans,
    this.replacement,
    this.fallback = false,
  });

  final PdfStructNode? group;
  final String role;
  final String language;
  final int? page;
  final List<PdfReadingSpan> spans;
  final String? replacement;
  final bool fallback;

  PdfReadingBlock freeze() => PdfReadingBlock(
    text:
        replacement ??
        _joinSpans(
          spans.map((span) => (span, span.run.text)),
          inferGaps: !fallback,
        ),
    role: role,
    language: language,
    pageIndex: page,
    spans: spans,
    isReplacement: replacement != null,
    isFallback: fallback,
  );
}

final class _TaggedReading {
  _TaggedReading({
    required this.structure,
    required this.pageCount,
    required this.language,
    required List<PdfRedactRect> redactions,
    required List<PdfDisplayList>? lists,
    this.readPage,
    this.requestedPage,
  }) : _provided = {
         for (final list in lists ?? <PdfDisplayList>[]) list.page.index: list,
       } {
    for (final mask in redactions) {
      (_redactions[mask.pageIndex] ??= []).add(mask);
    }
  }

  final PdfStructNode? structure;
  final int pageCount;
  final String language;
  final PdfDisplayList Function(int)? readPage;
  final int? requestedPage;
  final Map<int, PdfDisplayList> _provided;
  final _pages = <int, _PageText>{};
  final _redactions = <int, List<PdfRedactRect>>{};
  final _used = <(int, int)>{};
  final _referencedObjects = <(int?, int, int)>{};
  final _chunks = <_ReadingChunk>[];

  static const _inline = {
    'Span',
    'Link',
    'Annot',
    'Quote',
    'Reference',
    'Note',
    'BibEntry',
    'Code',
    'Em',
    'Strong',
    'Ruby',
    'RB',
    'RT',
    'RP',
    'Warichu',
    'WT',
    'WP',
  };

  List<PdfReadingBlock> read(bool includeUnmapped) {
    if (structure case final root?) _walk(root);
    if (includeUnmapped) {
      final first = requestedPage ?? 0;
      final end = requestedPage == null ? pageCount : first + 1;
      for (var index = first; index < end; index++) {
        final page = _page(index);
        if (page == null) continue;
        final spans = [
          for (final span in page.spans)
            if (_available(span)) span,
        ];
        if (spans.isNotEmpty) {
          _chunks.add(
            _ReadingChunk(
              group: null,
              role: 'Unmapped',
              language: language,
              page: index,
              spans: spans,
              fallback: true,
            ),
          );
        }
      }
    }
    return List.unmodifiable(_chunks.map((chunk) => chunk.freeze()));
  }

  _PageText? _page(int? index) {
    if (index == null || index < 0 || index >= pageCount) return null;
    final cached = _pages[index];
    if (cached != null) return cached;
    final list = _provided.remove(index) ?? readPage?.call(index);
    if (list == null) return null;
    return _pages[index] = _PageText(
      index,
      list.runs,
      _redactions[index] ?? const [],
    );
  }

  bool _available(PdfReadingSpan span) =>
      !span.run.artifact &&
      !_pages[span.pageIndex]!.hidden.contains(span.runIndex) &&
      !_used.contains(span._position);

  List<PdfReadingSpan> _matches(PdfStructNode node) => !node.hasUnresolvedPage
      ? _page(node.pageIndex)?.match(node) ?? const []
      : const [];

  void _scope(PdfStructNode node, void Function(PdfReadingSpan) add) {
    for (final span in _matches(node)) {
      add(span);
    }
    for (final kid in node.kids) {
      _scope(kid, add);
    }
  }

  void _walk(PdfStructNode node, [PdfStructNode? group]) {
    if (node.role == 'Artifact') {
      _scope(node, (span) => _used.add(span._position));
      return;
    }
    final leaf = node.role == 'MCR' || node.role == 'OBJR';
    final activeGroup = group != null && (leaf || _inline.contains(node.role))
        ? group
        : node;
    if (!node.hasUnresolvedPage && (node.hasActualText || node.hasAlt)) {
      final found = <(int, int), PdfReadingSpan>{};
      _scope(node, (span) => found[span._position] = span);
      final spans = found.values.where((span) => !span.run.artifact).toList();
      final belongs =
          requestedPage == null ||
          (spans.isEmpty
              ? node.pageIndex == requestedPage
              : spans.every((span) => span.pageIndex == requestedPage));
      final obscured = spans.isEmpty
          ? (node.pageIndex == null
                ? _redactions.isNotEmpty
                : _redactions.containsKey(node.pageIndex))
          : spans.any(
              (span) => _pages[span.pageIndex]!.hidden.contains(span.runIndex),
            );
      final unused = spans.every((span) => !_used.contains(span._position));
      if (belongs &&
          !obscured &&
          unused &&
          (node.hasActualText || spans.isEmpty && node.alt.isNotEmpty)) {
        _used.addAll(spans.map((span) => span._position));
        _chunks.add(
          _ReadingChunk(
            group: activeGroup,
            role: leaf ? activeGroup.role : node.role,
            language: _language(node),
            page: spans.firstOrNull?.pageIndex ?? node.pageIndex,
            spans: spans,
            replacement: node.hasActualText ? node.actualText : node.alt,
          ),
        );
        return;
      }
    }
    if (leaf || node.mcid != null) _appendLeaf(node, activeGroup);
    for (final kid in node.kids) {
      _walk(kid, activeGroup);
    }
  }

  String _language(PdfStructNode node) =>
      node.language.isNotEmpty ? node.language : language;

  void _appendLeaf(PdfStructNode node, PdfStructNode group) {
    final page = node.pageIndex;
    if (node.hasUnresolvedPage ||
        (requestedPage != null && page != requestedPage)) {
      return;
    }
    final matches = _matches(node);
    final spans = [...matches.where(_available)];
    final role = identical(node, group) ? node.role : group.role;
    final language = _language(node);
    if (spans.isEmpty) {
      final object = node.objectId;
      if (matches.isEmpty &&
          node.role == 'OBJR' &&
          object != null &&
          node.objectText.isNotEmpty &&
          !_redactions.containsKey(page) &&
          !(page == null && _redactions.isNotEmpty) &&
          _referencedObjects.add((page, object, node.objectGeneration ?? 0))) {
        var hasText = false;
        _scope(group, (_) => hasText = true);
        if (hasText) return;
        _chunks.add(
          _ReadingChunk(
            group: group,
            role: role,
            language: language,
            page: page,
            spans: const [],
            replacement: node.objectText,
          ),
        );
      }
      return;
    }
    _used.addAll(spans.map((span) => span._position));
    final last = _chunks.lastOrNull;
    if (last != null &&
        identical(last.group, group) &&
        last.page == page &&
        last.language == language &&
        last.replacement == null) {
      last.spans.addAll(spans);
    } else {
      _chunks.add(
        _ReadingChunk(
          group: group,
          role: role,
          language: language,
          page: page,
          spans: spans,
        ),
      );
    }
  }
}
