// SPDX-License-Identifier: MPL-2.0

part of 'legacy_word_document.dart';

/// Which reader produced a [LegacyWordText].
enum LegacyWordTextSource {
  /// The structured Word 97+ model ([parseLegacyWordDocument] with
  /// `recover: true`): all stories, fields resolved to their results.
  structured,

  /// The FIB/CLX piece table of an intact compound file, used when the
  /// structured model could not be built (or for Word 6/95 main text).
  pieceTable,

  /// Main text recovered from a damaged compound directory
  /// ([recoverLegacyWordText]).
  damagedContainer,

  /// Word for DOS, Windows Write, or Word for Windows 1.x/2.x.
  earlyWord,

  /// WordPerfect 5.x.
  wordPerfect,
}

/// Content that a [LegacyWordText] could not include.
enum LegacyWordTextLimitation {
  /// The structured model could not be built; text came from the piece
  /// table, so hidden text, deleted revisions and field codes of nested or
  /// damaged fields may be present, and story boundaries are not marked.
  structureNotRecovered,

  /// Only the main text was read (no headers, notes, comments, text boxes).
  mainTextOnly,

  /// Footnotes, endnotes or other embedded stories the format stores inside
  /// formatting codes were skipped.
  embeddedStoriesOmitted,

  /// Characters whose legacy character set has no mapping were dropped.
  unmappedCharacters,

  /// Embedded pictures or objects stored in the text were skipped.
  objectsOmitted,

  /// Some 8-bit Word 6/95 text did not name a character set this package
  /// decodes: its font could not be resolved, has the system-dependent
  /// default charset, or has an unrecognised charset. It was decoded in the
  /// code page of the document language or, for an unrecognised charset, as
  /// Windows-1252, and may be wrong.
  characterSetAssumed,
}

/// Searchable text of a legacy word-processing file and how it was read.
class LegacyWordText {
  const LegacyWordText({
    required this.text,
    required this.kind,
    required this.source,
    this.warnings = const [],
    this.limitations = const [],
  });

  /// Main text first, then headers/footers, notes, comments and text boxes
  /// (each story separated by a blank line). Paragraphs end with `\n`, cells
  /// and tabs become `\t`, optional (soft) hyphens are removed.
  final String text;

  /// The detected file format.
  final LegacyWordFileKind kind;
  final LegacyWordTextSource source;

  /// Warnings of the structured model when [source] is
  /// [LegacyWordTextSource.structured].
  final List<LegacyWordWarning> warnings;
  final List<LegacyWordTextLimitation> limitations;
}

/// Lenient text extraction for search and preview: reads every legacy
/// word-processing format this package knows and degrades instead of
/// refusing whenever text can still be read safely.
///
/// * Word 97–2003 (and Word 98 Mac): the structured model in recover mode,
///   so a damaged picture, drawing, style reference or text-box table costs
///   only that feature ([LegacyWordText.warnings]). If the model cannot be
///   built, the bounded piece-table reader supplies the text of all stories,
///   and finally [recoverLegacyWordText] is tried for damaged containers.
/// * Word 6/95: main text through the existing bounded profile.
/// * Word for DOS, Windows Write and Word for Windows 1.x/2.x: the text
///   between the header and the formatting pages.
/// * WordPerfect 5.x: document text and header/footer text.
///
/// Text marked hidden is included when [includeHiddenText] is true (the
/// default, as search indexes include it); field instructions never are.
///
/// Every size limit of the underlying readers still applies. Throws
/// [LegacyWordEncryptedException] for encrypted or password-protected files,
/// [LegacyWordUnsupportedFormatException] for a recognised but unsupported
/// legacy format or variant, [LegacyWordNotCompoundException] for other
/// formats (RTF, HTML, ZIP …; see its `kind`), and [FormatException] when no
/// text can be read.
LegacyWordText extractLegacyWordDocumentText(
  Uint8List bytes, {
  bool includeHiddenText = true,
}) {
  final kind = sniffLegacyWordFile(bytes);
  switch (kind) {
    case LegacyWordFileKind.wordForDos:
      return _earlyWordText(bytes);
    case LegacyWordFileKind.wordPerfect:
      return _wordPerfectText(bytes);
    case LegacyWordFileKind.compound:
      break;
    default:
      throw LegacyWordNotCompoundException(kind);
  }
  final FormatException failure;
  try {
    final document = parseLegacyWordDocument(bytes, recover: true);
    return LegacyWordText(
      text: legacyWordDocumentText(
        document,
        includeHiddenText: includeHiddenText,
      ),
      kind: kind,
      source: LegacyWordTextSource.structured,
      warnings: document.warnings,
    );
  } on LegacyWordEncryptedException {
    rethrow;
  } on FormatException catch (error) {
    failure = error;
  } on CfbfException catch (error) {
    failure = FormatException(error.message);
  }
  try {
    final (text, allStories, encoding) = _pieceTableText(
      bytes,
      allStories: true,
    );
    return LegacyWordText(
      text: _searchText(text),
      kind: kind,
      source: LegacyWordTextSource.pieceTable,
      limitations: [
        LegacyWordTextLimitation.structureNotRecovered,
        if (!allStories) LegacyWordTextLimitation.mainTextOnly,
        ...encoding,
      ],
    );
  } on LegacyWordEncryptedException {
    rethrow;
  } on FormatException {
    // Fall through to damaged-container recovery.
  } on CfbfException {
    // Fall through to damaged-container recovery.
  }
  final recovered = recoverLegacyWordText(bytes);
  if (recovered == null) throw failure;
  return LegacyWordText(
    text: _searchText(recovered),
    kind: kind,
    source: LegacyWordTextSource.damagedContainer,
    limitations: const [
      LegacyWordTextLimitation.structureNotRecovered,
      LegacyWordTextLimitation.mainTextOnly,
    ],
  );
}

/// Text of every story of [document] in reading order: the main text, then
/// headers/footers, notes, comments and text boxes in model order, each
/// separated by a blank line. Separator and continuation-notice stories
/// (layout decoration) are skipped. Unlike [LegacyWordDocument.plainText],
/// hidden runs are included when [includeHiddenText] is true, and optional
/// hyphens are removed.
String legacyWordDocumentText(
  LegacyWordDocument document, {
  bool includeHiddenText = true,
}) {
  final output = StringBuffer();
  void content(List<LegacyWordBlock> values, int depth) {
    if (depth > 63) {
      throw const FormatException('Word tables are nested too deeply.');
    }
    for (var index = 0; index < values.length; index++) {
      if (index != 0) output.write('\n');
      switch (values[index]) {
        case LegacyWordParagraph(:final runs):
          for (final run in runs) {
            if (includeHiddenText || !run.style.hidden) output.write(run.text);
          }
        case LegacyWordTable(:final rows):
          for (var row = 0; row < rows.length; row++) {
            if (row != 0) output.write('\n');
            for (var cell = 0; cell < rows[row].cells.length; cell++) {
              if (cell != 0) output.write('\t');
              content(rows[row].cells[cell].blocks, depth + 1);
            }
          }
      }
    }
  }

  content(document.blocks, 0);
  for (final story in document.stories) {
    switch (story.kind) {
      case LegacyWordStoryKind.footnoteSeparator:
      case LegacyWordStoryKind.footnoteContinuationSeparator:
      case LegacyWordStoryKind.footnoteContinuationNotice:
      case LegacyWordStoryKind.endnoteSeparator:
      case LegacyWordStoryKind.endnoteContinuationSeparator:
      case LegacyWordStoryKind.endnoteContinuationNotice:
        continue;
      default:
        output.write('\n\n');
        content(story.blocks, 0);
    }
  }
  return _searchText(output.toString());
}

/// Removes optional hyphens (invisible break opportunities that would split
/// words for a search index) and trailing whitespace.
String _searchText(String text) => text.replaceAll('­', '').trimRight();
