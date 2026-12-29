import '../pdf/file/model/pdf_file.dart';
import '../pdf/file/text/pdf_extract.dart';
import '../sheet/formula/formula_eval.dart';
import '../sheet/formula/typed_cell_input.dart';
import '../sheet/model/sml_workbook.dart';
import '../slide/model/pml_presentation.dart';
import '../word/model/wml_document.dart';
import '../word/model/wml_run_edit.dart';
import '../word/model/word_content_controls.dart';
import '../word/model/word_revision.dart';
import 'office_mark_folding.dart';

bool _hasOptionalMarks(String text) => hasOptionalMarks(text);

/// Options shared by find / replace across Word, sheets, and slides.
class OfficeFindOptions {
  /// OfficeFindOptions API.
  const OfficeFindOptions({
    required this.query,
    this.replaceWith = '',
    this.matchCase = false,
    this.matchMarks = false,
    this.wholeWord = false,
    this.wildcards = false,
    this.matchPrefix = false,
    this.matchSuffix = false,
    this.inFormulas = false,
  });

  /// query API.
  final String query;

  /// replaceWith API.
  final String replaceWith;

  /// matchCase API.
  final bool matchCase;

  /// Whether vowel points, accents and vowel signs of Hebrew, Greek, Arabic and
  /// Syriac must be the same. Otherwise a letter is also found with more marks
  /// than [query] has: `שלום` finds `שָׁלוֹם`, `שָׁלוֹם` does not find `שלום`.
  /// Accents on Latin letters always count.
  ///
  /// It also tells typographic signs from those of a keyboard. Otherwise `don't`
  /// finds `don’t`, and a space or hyphen one that does not break. A query
  /// without letters and digits always finds its own signs only.
  final bool matchMarks;

  /// Whether [matchMarks] makes a difference for [query].
  bool get hasOptionalMarks => _hasOptionalMarks(query);

  /// wholeWord API.
  final bool wholeWord;

  /// `*` any run, `?` one character (Office-style).
  final bool wildcards;

  /// matchPrefix API.
  final bool matchPrefix;

  /// matchSuffix API.
  final bool matchSuffix;

  /// Whether cells of a sheet are also found by their formulas, and replacing
  /// changes these. Otherwise a formula is only found by its result, which
  /// cannot be replaced.
  final bool inFormulas;

  /// copyWith API.
  OfficeFindOptions copyWith({
    String? query,
    String? replaceWith,
    bool? matchCase,
    bool? matchMarks,
    bool? wholeWord,
    bool? wildcards,
    bool? matchPrefix,
    bool? matchSuffix,
    bool? inFormulas,
  }) {
    return OfficeFindOptions(
      query: query ?? this.query,
      replaceWith: replaceWith ?? this.replaceWith,
      matchCase: matchCase ?? this.matchCase,
      matchMarks: matchMarks ?? this.matchMarks,
      wholeWord: wholeWord ?? this.wholeWord,
      wildcards: wildcards ?? this.wildcards,
      matchPrefix: matchPrefix ?? this.matchPrefix,
      matchSuffix: matchSuffix ?? this.matchSuffix,
      inFormulas: inFormulas ?? this.inFormulas,
    );
  }
}

/// One hit inside a document, workbook, or deck.
/// Word replacement requires a bound hit returned by [OfficeFind.inWord].
class OfficeFindHit {
  /// OfficeFindHit API.
  const OfficeFindHit({
    required this.kind,
    required this.preview,
    this.paragraphIndex,
    this.start = 0,
    this.end = 0,
    this.sheetName,
    this.a1,
    this.slideIndex,
    this.shapeId,
    this.tableRow,
    this.tableColumn,
    this.pageIndex,
  }) : _wordTarget = null;

  OfficeFindHit._word({
    required this.preview,
    required this.paragraphIndex,
    required this.start,
    required this.end,
    required _WordFindTarget target,
  }) : kind = OpcPackageKindHint.word,
       _wordTarget = target,
       sheetName = null,
       a1 = null,
       slideIndex = null,
       shapeId = null,
       tableRow = null,
       tableColumn = null,
       pageIndex = null;

  // Word replacement requires a hit returned by inWord, with its original
  // document, paragraph and inline shape. An index alone can name another
  // paragraph after an insertion, deletion or reorder.
  final _WordFindTarget? _wordTarget;

  /// kind API.
  final OpcPackageKindHint kind;

  /// preview API.
  final String preview;

  /// paragraphIndex API.
  final int? paragraphIndex;

  /// start API.
  final int start;

  /// end API.
  final int end;

  /// sheetName API.
  final String? sheetName;

  /// a1 API.
  final String? a1;

  /// slideIndex API.
  final int? slideIndex;

  /// shapeId API.
  final int? shapeId;

  /// The place in the table of [shapeId], if the hit is in one of its cells.
  final int? tableRow;
  final int? tableColumn;

  /// PDF page index when [kind] is [OpcPackageKindHint.pdf].
  final int? pageIndex;
}

/// Discriminator that does not import OPC.
enum OpcPackageKindHint { word, sheet, slide, pdf }

const _staleWordReplacement =
    'The document changed after finding or preparing replacements. '
    'Find the matches again before replacing them.';

/// Text and typed range structure, independent of mutable inline identities.
/// Rich undo restores cloned runs and boundary tokens with this same shape.
final class _WordParagraphSnapshot {
  _WordParagraphSnapshot(WmlParagraph paragraph, {String? text})
    : text = text ?? paragraph.text,
      wrappers = List.of(paragraph.contentControlWrappers),
      shape = [for (final inline in paragraph.inlines) _inlineShape(inline)];

  final String text;
  final List<WmlContentControlData> wrappers;
  final List<Object> shape;

  bool matches(WmlParagraph paragraph) {
    if (paragraph.text != text ||
        paragraph.inlines.length != shape.length ||
        paragraph.contentControlWrappers.length != wrappers.length) {
      return false;
    }
    for (var index = 0; index < wrappers.length; index++) {
      if (!identical(
        paragraph.contentControlWrappers[index],
        wrappers[index],
      )) {
        return false;
      }
    }
    for (var index = 0; index < shape.length; index++) {
      if (_inlineShape(paragraph.inlines[index]) != shape[index]) return false;
    }
    return true;
  }

  static Object _inlineShape(WmlInline inline) => switch (inline) {
    WmlRun() => (
      WmlRun,
      inline.text.length,
      inline.noteRefId,
      inline.noteRefEndnote,
      inline.fieldInstruction,
      inline.fieldLocked,
      inline.fieldDirty,
    ),
    WmlContentControlBoundary() => (
      WmlContentControlBoundary,
      inline.control,
      inline.start,
    ),
    WmlBookmarkBoundary() => (
      WmlBookmarkBoundary,
      inline.id,
      inline.isStart,
      inline.name,
      inline.sourceXml,
    ),
    WmlNoteMarker() => (WmlNoteMarker, inline.endnote),
    WmlBreak() => (WmlBreak, inline.type),
    WmlOpaqueInline() => (WmlOpaqueInline, inline.content.xml),
    WmlFieldBoundary() => (WmlFieldBoundary, inline.kind, inline.text),
    WmlObject() => (
      WmlObject,
      inline.relationshipId,
      inline.embedded,
      inline.width,
      inline.height,
    ),
  };
}

final class _WordFindTarget {
  _WordFindTarget(this.document, this.paragraph, String text)
    : snapshot = _WordParagraphSnapshot(paragraph, text: text);

  final WmlDocument document;
  final WmlParagraph paragraph;
  final _WordParagraphSnapshot snapshot;
}

/// A validated replacement operation whose paragraph identities stay stable.
///
/// Hosts can capture rich paragraph contents and revision metadata after
/// preparing a plan, then execute it as one undoable command. All affected
/// paragraphs and their typed inline ranges are checked before the first text
/// mutation, including on replay.
class OfficeWordReplacePlan {
  OfficeWordReplacePlan._(this._document, this._replacement, this._edits)
    : _before = <WmlParagraph, _WordParagraphSnapshot>{
        for (final paragraph in _edits.map((edit) => edit.paragraph).toSet())
          paragraph: _WordParagraphSnapshot(paragraph),
      };

  final WmlDocument _document;
  final String _replacement;
  final List<({WmlParagraph paragraph, int start, int end})> _edits;
  final Map<WmlParagraph, _WordParagraphSnapshot> _before;

  /// Distinct live paragraphs affected by this operation.
  Iterable<WmlParagraph> get paragraphs => _before.keys;

  /// Number of distinct, atomic replacement ranges.
  int get count => _edits.length;

  void _validate() {
    final live = _document.paragraphs.toSet();
    for (final entry in _before.entries) {
      if (!live.contains(entry.key) || !entry.value.matches(entry.key)) {
        throw StateError(_staleWordReplacement);
      }
    }
    for (final edit in _edits) {
      final range = WmlRunEdit.normalizeRange(
        edit.paragraph,
        edit.start,
        edit.end,
      );
      if (range.start != edit.start || range.end != edit.end) {
        throw StateError(_staleWordReplacement);
      }
      WordContentControls.assertCanEdit(edit.paragraph, edit.start, edit.end);
    }
  }

  /// Applies preflighted replacements from right to left in each paragraph.
  int apply() {
    _validate();
    for (final edit in _edits) {
      WordRevisions.rebaseEdit(
        _document,
        edit.paragraph,
        start: edit.start,
        end: edit.end,
        insertedLength: _replacement.length,
      );
      WmlRunEdit.replaceRange(
        edit.paragraph,
        edit.start,
        edit.end,
        _replacement,
      );
    }
    return count;
  }
}

/// Model-level find and replace. Hosts drive caret / selection from hits.
abstract final class OfficeFind {
  /// Whether [text] has [query] somewhere, in any case and however its Hebrew,
  /// Greek, Arabic or Syriac words are marked: for the search in a list.
  static bool contains(String text, String query) =>
      _FindMatcher(OfficeFindOptions(query: query)).contains(text);

  /// inWord API.
  static List<OfficeFindHit> inWord(
    WmlDocument document,
    OfficeFindOptions options,
  ) {
    if (options.query.isEmpty) {
      return const <OfficeFindHit>[];
    }
    final matcher = _FindMatcher(options);
    final List<OfficeFindHit> hits = <OfficeFindHit>[];
    var index = 0;
    for (final paragraph in document.paragraphs) {
      final String text = paragraph.text;
      _WordFindTarget? target;
      for (final (int start, int end) in matcher.spans(text)) {
        hits.add(
          OfficeFindHit._word(
            preview: text,
            paragraphIndex: index,
            start: start,
            end: end,
            target: target ??= _WordFindTarget(document, paragraph, text),
          ),
        );
      }
      index++;
    }
    return hits;
  }

  /// replaceWord API.
  static int replaceWord(
    WmlDocument document,
    OfficeFindOptions options, {
    OfficeFindHit? only,
  }) {
    return prepareWordReplace(document, options, only: only).apply();
  }

  /// Collects and validates every replacement before any live text changes.
  static OfficeWordReplacePlan prepareWordReplace(
    WmlDocument document,
    OfficeFindOptions options, {
    OfficeFindHit? only,
  }) {
    final List<WmlParagraph> paras = document.paragraphs.toList();
    if (only != null) {
      final target = only._wordTarget;
      final index = only.paragraphIndex;
      if (target == null ||
          !identical(target.document, document) ||
          index == null ||
          index < 0 ||
          index >= paras.length ||
          !identical(paras[index], target.paragraph) ||
          !target.snapshot.matches(target.paragraph)) {
        throw StateError(_staleWordReplacement);
      }
    }
    final edits = <({WmlParagraph paragraph, int start, int end})>[];
    if (options.query.isNotEmpty) {
      final matcher = _FindMatcher(options);
      for (var index = 0; index < paras.length; index++) {
        if (only != null && only.paragraphIndex != index) continue;
        final paragraph = paras[index];
        final ranges = <({int start, int end})>{};
        for (final (start, end) in matcher.spans(paragraph.text)) {
          if (only != null && (only.start != start || only.end != end)) {
            continue;
          }
          ranges.add(WmlRunEdit.normalizeRange(paragraph, start, end));
        }
        final ordered = ranges.toList()
          ..sort((a, b) => b.start.compareTo(a.start));
        int? nextStart;
        for (final range in ordered) {
          if (nextStart != null && range.end > nextStart) {
            throw UnsupportedError(
              'Replacement matches overlap an atomic '
              'field or note reference. Replace that object as one range.',
            );
          }
          edits.add((paragraph: paragraph, start: range.start, end: range.end));
          nextStart = range.start;
        }
      }
    }
    final plan = OfficeWordReplacePlan._(document, options.replaceWith, edits);
    plan._validate();
    return plan;
  }

  /// The cells with the text of [options], as they are shown or as someone would
  /// type them, row by row. Hidden sheets are left out.
  static List<OfficeFindHit> inWorkbook(
    SmlWorkbook workbook,
    OfficeFindOptions options,
  ) {
    if (options.query.isEmpty) return const [];
    final matcher = _FindMatcher(options);
    final hits = <OfficeFindHit>[];
    for (final sheet in workbook.sheets) {
      if (sheet.hidden) continue;
      for (final cell in _inOrder(sheet)) {
        for (final text in _cellTexts(workbook, cell, options)) {
          final span = matcher.spans(text).firstOrNull;
          if (span == null) continue;
          hits.add(
            OfficeFindHit(
              kind: OpcPackageKindHint.sheet,
              preview: text,
              sheetName: sheet.name,
              a1: cell.ref.a1,
              start: span.$1,
              end: span.$2,
            ),
          );
          break;
        }
      }
    }
    return hits;
  }

  static List<SmlCell> _inOrder(SmlWorksheet sheet) =>
      [
        for (final cell in sheet.allCells)
          if (cell.hasContent) cell,
      ]..sort(
        (a, b) => a.ref.row != b.ref.row
            ? a.ref.row - b.ref.row
            : a.ref.col - b.ref.col,
      );

  static Iterable<String> _cellTexts(
    SmlWorkbook workbook,
    SmlCell cell,
    OfficeFindOptions options,
  ) sync* {
    final formula = cell.formula ?? '';
    if (formula.isNotEmpty && options.inFormulas) yield _formulaText(formula);
    final value = cell.value;
    if (value == null) return;
    if (value is String) {
      yield value;
      return;
    }
    yield workbook.styles?.format(
          value,
          cell.styleIndex,
          locale: workbook.formulaLocale,
          uses1904Dates: workbook.uses1904Dates,
        ) ??
        cell.asString;
    if (formula.isEmpty) yield typedCellText(workbook, cell);
  }

  static String _formulaText(String formula) =>
      formula.startsWith('=') ? formula : '=$formula';

  /// What [replaceWorkbook] would write, as someone would type it. Results of
  /// formulas are left out, and so are texts that a number format adds.
  static List<({SmlWorksheet sheet, SmlCell cell, String text})>
  workbookReplacements(
    SmlWorkbook workbook,
    OfficeFindOptions options, {
    OfficeFindHit? only,
  }) {
    if (options.query.isEmpty) return const [];
    final matcher = _FindMatcher(options);
    final edits = <({SmlWorksheet sheet, SmlCell cell, String text})>[];
    for (final sheet in workbook.sheets) {
      if (sheet.hidden || only != null && only.sheetName != sheet.name) {
        continue;
      }
      for (final cell in _inOrder(sheet)) {
        if (only != null && only.a1 != cell.ref.a1) continue;
        final formula = cell.formula ?? '';
        final value = cell.value;
        if (formula.isNotEmpty) {
          final text = _formulaText(formula);
          if (options.inFormulas && matcher.contains(text)) {
            edits.add((
              sheet: sheet,
              cell: cell,
              text: matcher.replaceAll(text),
            ));
          }
          continue;
        }
        // The cells that a formula fills belong to it.
        if (value == null || cell.spillAnchor != null) continue;
        final typed = typedCellText(workbook, cell);
        final source = value is String ? value : typed;
        if (!matcher.contains(source)) continue;
        final next = matcher.replaceAll(source);
        // Text that looks like a number or a formula stays text, and so does
        // what would lose digits as a number.
        final marked =
            value is String && typed != value ||
            workbook.styles?.numberFormatCodeAt(cell.styleIndex) != '@' &&
                RegExp(r'^\s*0\d+\s*$|^\s*\d{16,}\s*$').hasMatch(next);
        edits.add((
          sheet: sheet,
          cell: cell,
          text: marked && next.isNotEmpty ? "'$next" : next,
        ));
      }
    }
    return edits;
  }

  /// Replaces in the cells that [inWorkbook] finds, and reads them again as if
  /// they were typed. Returns how many cells changed.
  static int replaceWorkbook(
    SmlWorkbook workbook,
    OfficeFindOptions options, {
    OfficeFindHit? only,
  }) {
    final edits = workbookReplacements(workbook, options, only: only);
    for (final (:sheet, :cell, :text) in edits) {
      FormulaEvaluator.applyInput(workbook, sheet, cell, text);
    }
    return edits.length;
  }

  /// inPresentation API.
  static List<OfficeFindHit> inPresentation(
    PmlPresentation presentation,
    OfficeFindOptions options,
  ) {
    if (options.query.isEmpty) {
      return const <OfficeFindHit>[];
    }
    final matcher = _FindMatcher(options);
    final List<OfficeFindHit> hits = <OfficeFindHit>[];
    for (int s = 0; s < presentation.slides.length; s++) {
      final PmlSlide slide = presentation.slides[s];
      void add(String text, {int? shape, int? row, int? column}) {
        final span = matcher.spans(text).firstOrNull;
        if (span == null) return;
        hits.add(
          OfficeFindHit(
            kind: OpcPackageKindHint.slide,
            preview: text,
            slideIndex: s,
            shapeId: shape,
            tableRow: row,
            tableColumn: column,
            start: span.$1,
            end: span.$2,
          ),
        );
      }

      add(slide.notes);
      for (final PmlShape shape in slide.shapes) {
        add(shape.text, shape: shape.id);
        for (final (r, row) in (shape.table?.rows ?? const []).indexed) {
          for (final (c, cell) in row.indexed) {
            add(cell.text, shape: shape.id, row: r, column: c);
          }
        }
      }
    }
    return hits;
  }

  /// replacePresentation API.
  static int replacePresentation(
    PmlPresentation presentation,
    OfficeFindOptions options, {
    OfficeFindHit? only,
  }) {
    if (options.query.isEmpty) {
      return 0;
    }
    final matcher = _FindMatcher(options);
    var count = 0;
    for (int s = 0; s < presentation.slides.length; s++) {
      if (only != null && only.slideIndex != s) {
        continue;
      }
      final PmlSlide slide = presentation.slides[s];
      if (only == null || only.shapeId == null) {
        if (matcher.contains(slide.notes)) {
          slide.notes = matcher.replaceAll(slide.notes);
          count++;
        }
      }
      for (final PmlShape shape in slide.shapes) {
        if (only != null && only.shapeId != null && only.shapeId != shape.id) {
          continue;
        }
        if (only?.tableRow == null && matcher.contains(shape.text)) {
          shape.text = matcher.replaceAll(shape.text);
          count++;
        }
        final PmlTable? table = shape.table;
        if (table == null) {
          continue;
        }
        if (only != null && only.tableRow == null) continue;
        for (final (r, row) in table.rows.indexed) {
          for (final (c, cell) in row.indexed) {
            if (only != null && (only.tableRow != r || only.tableColumn != c)) {
              continue;
            }
            if (matcher.contains(cell.text)) {
              cell.text = matcher.replaceAll(cell.text);
              count++;
            }
          }
        }
      }
    }
    return count;
  }

  /// inPdf API.
  static List<OfficeFindHit> inPdf(PdfFile file, OfficeFindOptions options) {
    if (options.query.isEmpty) {
      return const <OfficeFindHit>[];
    }
    final matcher = _FindMatcher(options);
    final List<OfficeFindHit> hits = <OfficeFindHit>[];
    for (int i = 0; i < file.pageCount; i++) {
      final String text = PdfExtract.pageText(file, i);
      for (final (int start, int end) in matcher.spans(text)) {
        hits.add(
          OfficeFindHit(
            kind: OpcPackageKindHint.pdf,
            preview: text,
            pageIndex: i,
            start: start,
            end: end,
          ),
        );
      }
    }
    return hits;
  }
}

final class _FindMatcher {
  _FindMatcher(this.options);

  final OfficeFindOptions options;

  /// Whether typographic signs count as those of a keyboard.
  late final bool _plainSigns =
      !options.matchMarks &&
      _sign.hasMatch(withPlainSigns(options.query)) &&
      _wordAfter.hasMatch(options.query);
  static final _sign = RegExp('[\'" -]');

  late final String _query = _plain(options.query);

  String _plain(String text) => _plainSigns ? withPlainSigns(text) : text;

  /// Small letters that keep their places. İ would become two characters.
  static String _lower(String text) {
    final lower = text.toLowerCase();
    if (lower.length == text.length) return lower;
    return [
      for (final rune in text.runes)
        if (String.fromCharCode(rune) case final sign)
          sign.toLowerCase().length == sign.length ? sign.toLowerCase() : sign,
    ].join();
  }

  late final _needle = options.matchCase ? _query : _lower(_query);
  late final _pattern =
      options.wildcards || options.matchPrefix || options.matchSuffix
      ? _compilePattern()
      : null;
  late final _caseInsensitiveReplacement = RegExp(
    RegExp.escape(options.query),
    caseSensitive: false,
  );

  /// The letters of the query, if their marks may differ.
  late final _folded = _foldQuery();

  FoldedText? _foldQuery() {
    if (options.matchMarks || !options.hasOptionalMarks) return null;
    final folded = FoldedText(_query, ignoreCase: !options.matchCase);
    // A pattern cannot tell which letters its marks belong to.
    final exact =
        folded.hasMarks &&
        (options.wildcards || options.matchPrefix || options.matchSuffix);
    return exact ? null : folded;
  }

  Iterable<(int, int)> _foldedSpans(String text, FoldedText query) sync* {
    if (!hasOptionalMarks(text)) return;
    final folded = FoldedText(_plain(text), ignoreCase: !options.matchCase);
    if (_pattern case final pattern?) {
      for (final match in pattern.allMatches(folded.letters)) {
        if (match.end == match.start) continue;
        yield (folded.placeOf(match.start), folded.placeOf(match.end));
      }
      return;
    }
    var from = 0;
    while (true) {
      final at = folded.letters.indexOf(query.letters, from);
      if (at < 0) return;
      final end = at + query.letters.length;
      final span = (folded.placeOf(at), folded.placeOf(end));
      if (folded.hasMarksOf(query, at) &&
          (!options.wholeWord || _isWholeWord(text, span.$1, span.$2))) {
        yield span;
        from = end;
      } else {
        from = at + 1;
      }
    }
  }

  Iterable<(int, int)> spans(String text) sync* {
    if (_folded case final query?) {
      yield* _foldedSpans(text, query);
      return;
    }
    final pattern = _pattern;
    if (pattern != null) {
      for (final match in pattern.allMatches(_plain(text))) {
        yield (match.start, match.end);
      }
      return;
    }
    final plain = _plain(text);
    final haystack = options.matchCase ? plain : _lower(plain);
    final limit = haystack.length - _needle.length;
    var from = 0;
    while (from <= limit) {
      final at = haystack.indexOf(_needle, from);
      if (at < 0) break;
      final end = at + _needle.length;
      if (!options.wholeWord || _isWholeWord(text, at, end)) yield (at, end);
      from = end;
    }
  }

  RegExp _compilePattern() {
    final query = _folded?.letters ?? _query;
    final body = options.wildcards
        ? _wildcardPattern(query)
        : RegExp.escape(query);
    final String pattern;
    if (options.wholeWord) {
      pattern = '(?<![\\p{L}\\p{M}\\p{N}_])$body(?![\\p{L}\\p{M}\\p{N}_])';
    } else if (options.matchPrefix) {
      pattern = '(?<![\\p{L}\\p{M}\\p{N}_])$body';
    } else if (options.matchSuffix) {
      pattern = '$body(?![\\p{L}\\p{M}\\p{N}_])';
    } else {
      pattern = body;
    }
    return RegExp(pattern, caseSensitive: options.matchCase, unicode: true);
  }

  static String _wildcardPattern(String query) {
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < query.length; i++) {
      final String ch = query[i];
      if (ch == '*') {
        // Token-scoped, like Office filename / Navigation-pane wildcards.
        buffer.write('[^\\s]*');
      } else if (ch == '?') {
        buffer.write(r'\S');
      } else {
        buffer.write(RegExp.escape(ch));
      }
    }
    return buffer.toString();
  }

  bool contains(String text) {
    if (_folded != null) return spans(text).isNotEmpty;
    final pattern = _pattern;
    if (pattern != null) return pattern.hasMatch(_plain(text));
    if (options.wholeWord) return spans(text).isNotEmpty;
    final plain = _plain(text);
    final haystack = options.matchCase ? plain : _lower(plain);
    return haystack.contains(_needle);
  }

  String replaceAll(String text) {
    if (_folded == null &&
        !_plainSigns &&
        !options.matchCase &&
        !options.wholeWord &&
        !options.wildcards &&
        !options.matchPrefix &&
        !options.matchSuffix) {
      return text.replaceAll(_caseInsensitiveReplacement, options.replaceWith);
    }
    final StringBuffer buffer = StringBuffer();
    var cursor = 0;
    for (final (int start, int end) in spans(text)) {
      buffer
        ..write(text.substring(cursor, start))
        ..write(options.replaceWith);
      cursor = end;
    }
    buffer.write(text.substring(cursor));
    return buffer.toString();
  }

  static final _wordBefore = RegExp(r'[\p{L}\p{M}\p{N}_]$', unicode: true);
  static final _wordAfter = RegExp(r'[\p{L}\p{M}\p{N}_]', unicode: true);

  static bool _isWholeWord(String text, int start, int end) =>
      // The last letter before may take two places.
      !_wordBefore.hasMatch(text.substring(start < 2 ? 0 : start - 2, start)) &&
      _wordAfter.matchAsPrefix(text, end) == null;
}
