import 'package:flutter/foundation.dart';
import 'package:quds_office_engine/quds_office_engine.dart';

/// Which sections receive a Page Layout edit.
enum WordPageLayoutScope { currentSection, wholeDocument }

/// A layout constraint that must be corrected before changing the document.
enum WordPageLayoutIssue {
  paperSize,
  margins,
  bodySize,
  headerFooterDistance,
  columnCount,
  columnSpace,
  columnWidth,
}

/// An immutable draft of the section settings supported by the Word engine.
///
/// All lengths are in points. Unmodeled imported section properties, story
/// contents, and section links are deliberately outside this value object.
final class WordPageLayoutSettings {
  /// Largest explicit column count the DOCX reader accepts.
  static const maxColumns = 45;

  const WordPageLayoutSettings({
    this.pageSize = const WmlPageSize(),
    this.margins = const WmlPageMargins(),
    this.columnCount = 1,
    this.columnSpace = 36,
    this.textColumns = const [],
    this.columnSeparator = false,
    this.sectionStart = WmlSectionBreakKind.nextPage,
    this.differentFirstPage = false,
    this.differentOddEven = false,
    this.lineNumbers = false,
  });

  factory WordPageLayoutSettings.fromSection(WmlSection section) =>
      WordPageLayoutSettings(
        pageSize: section.pageSize,
        margins: section.margins,
        columnCount: section.columnCount,
        columnSpace: section.columnSpace,
        textColumns: List.unmodifiable(section.explicitColumns),
        columnSeparator: section.columnSep,
        sectionStart: section.breakKind,
        differentFirstPage: section.differentFirstPage,
        differentOddEven: section.differentOddEven,
        lineNumbers: section.lineNumbers,
      );

  final WmlPageSize pageSize;
  final WmlPageMargins margins;
  final int columnCount;
  final double columnSpace;
  final List<WmlTextColumn> textColumns;
  final bool columnSeparator;
  final WmlSectionBreakKind sectionStart;
  final bool differentFirstPage;

  /// DOCX stores this as one setting for the entire document.
  final bool differentOddEven;
  final bool lineNumbers;

  double get contentWidth => pageSize.width - margins.left - margins.right;
  double get contentHeight => pageSize.height - margins.top - margins.bottom;
  double get columnWidth =>
      (contentWidth - columnSpace * (columnCount - 1)) / columnCount;

  /// Visible widths and the gap following each column, in points.
  List<({double width, double gapAfter})> get columnDimensions {
    if (textColumns.isEmpty) {
      return [
        for (var index = 0; index < columnCount; index++)
          (
            width: columnWidth,
            gapAfter: index + 1 < columnCount ? columnSpace : 0.0,
          ),
      ];
    }
    final unit =
        contentWidth /
        textColumns.fold(0, (total, column) => total + column.relativeWidth);
    return [
      for (final (index, column) in textColumns.indexed)
        (
          width:
              column.relativeWidth * unit -
              column.startIndent -
              column.endIndent,
          gapAfter: index + 1 < textColumns.length
              ? column.endIndent + textColumns[index + 1].startIndent
              : 0.0,
        ),
    ];
  }

  /// Set physical widths and gaps, leaving the last column to fill the body.
  /// A draft that cannot fit returns null.
  WordPageLayoutSettings? withCustomColumnWidths(
    List<double> widths,
    List<double> gaps,
  ) {
    if (columnCount < 2 ||
        columnCount > maxColumns ||
        widths.length != columnCount - 1 ||
        gaps.length != widths.length ||
        !contentWidth.isFinite ||
        contentWidth <= 0 ||
        widths.any((width) => !width.isFinite || width < 12) ||
        gaps.any((gap) => !gap.isFinite || gap < 0)) {
      return null;
    }
    final usedWidth = widths.fold(0.0, (sum, width) => sum + width);
    final gapWidth = gaps.fold(0.0, (sum, gap) => sum + gap);
    final lastWidth = contentWidth - usedWidth - gapWidth;
    if (lastWidth < 12) return null;

    // Use exact twip shares where possible, within LibreOffice's 16-bit range.
    // Otherwise round cumulative edges so error cannot accumulate.
    bool isWholeTwip(double points) {
      final twips = points * 20;
      return (twips - twips.roundToDouble()).abs() < 1e-8;
    }

    const maxShare = 65535;
    final total =
        contentWidth * 20 <= maxShare &&
            [contentWidth, ...widths, ...gaps].every(isWholeTwip)
        ? (contentWidth * 20).round()
        : maxShare;
    final allGaps = [...gaps, 0.0];
    final minimumShares = [
      for (final gap in allGaps)
        ((12 + gap) / contentWidth * total - 1e-8).ceil(),
    ];
    var reserved = minimumShares.fold(0, (sum, minimum) => sum + minimum);
    if (reserved > total) return null;
    var edge = 0.0;
    var share = 0;
    final columns = <WmlTextColumn>[];
    for (final (index, width) in [...widths, lastWidth].indexed) {
      final gap = allGaps[index];
      edge += width + gap;
      final minimum = minimumShares[index];
      reserved -= minimum;
      final nextShare = index < widths.length
          ? (edge / contentWidth * total).round().clamp(
              share + minimum,
              total - reserved,
            )
          : total;
      columns.add((
        relativeWidth: nextShare - share,
        startIndent: 0,
        endIndent: gap,
      ));
      share = nextShare;
    }
    return copyWith(
      columnSpace: gapWidth / gaps.length,
      textColumns: List.unmodifiable(columns),
    );
  }

  /// The engine requires a usable body and at least 12 pt for each column.
  WordPageLayoutIssue? get validationIssue {
    if (!pageSize.width.isFinite ||
        !pageSize.height.isFinite ||
        pageSize.width <= 0 ||
        pageSize.height <= 0) {
      return WordPageLayoutIssue.paperSize;
    }
    if (<double>[
      margins.top,
      margins.bottom,
      margins.left,
      margins.right,
    ].any((value) => !value.isFinite || value < 0)) {
      return WordPageLayoutIssue.margins;
    }
    if (contentWidth < 12 || contentHeight < 12) {
      return WordPageLayoutIssue.bodySize;
    }
    if (<double>[margins.header, margins.footer].any(
      (value) => !value.isFinite || value < 0 || value >= pageSize.height,
    )) {
      return WordPageLayoutIssue.headerFooterDistance;
    }
    if (columnCount < 1 ||
        columnCount > maxColumns ||
        (textColumns.isNotEmpty &&
            (columnCount < 2 || textColumns.length != columnCount))) {
      return WordPageLayoutIssue.columnCount;
    }
    if (!columnSpace.isFinite || columnSpace < 0) {
      return WordPageLayoutIssue.columnSpace;
    }
    if (textColumns.isNotEmpty &&
        (textColumns.any(
              (column) =>
                  column.relativeWidth <= 0 ||
                  !column.startIndent.isFinite ||
                  !column.endIndent.isFinite ||
                  column.startIndent < 0 ||
                  column.endIndent < 0,
            ) ||
            textColumns.first.startIndent > .1 ||
            textColumns.last.endIndent > .1)) {
      return WordPageLayoutIssue.columnSpace;
    }
    if (columnDimensions.any((column) => column.width + 1e-8 < 12)) {
      return WordPageLayoutIssue.columnWidth;
    }
    return null;
  }

  WordPageLayoutSettings copyWith({
    WmlPageSize? pageSize,
    WmlPageMargins? margins,
    int? columnCount,
    double? columnSpace,
    List<WmlTextColumn>? textColumns,
    bool? columnSeparator,
    WmlSectionBreakKind? sectionStart,
    bool? differentFirstPage,
    bool? differentOddEven,
    bool? lineNumbers,
  }) => WordPageLayoutSettings(
    pageSize: pageSize ?? this.pageSize,
    margins: margins ?? this.margins,
    columnCount: columnCount ?? this.columnCount,
    columnSpace: columnSpace ?? this.columnSpace,
    textColumns:
        textColumns ??
        ((columnCount != null && columnCount != this.columnCount) ||
                (columnSpace != null && columnSpace != this.columnSpace)
            ? const []
            : this.textColumns),
    columnSeparator: columnSeparator ?? this.columnSeparator,
    sectionStart: sectionStart ?? this.sectionStart,
    differentFirstPage: differentFirstPage ?? this.differentFirstPage,
    differentOddEven: differentOddEven ?? this.differentOddEven,
    lineNumbers: lineNumbers ?? this.lineNumbers,
  );

  /// Compare exact model values, without the looser preset-matching tolerance.
  bool matches(WordPageLayoutSettings other) =>
      samePaper(other) &&
      sameMargins(other) &&
      columnCount == other.columnCount &&
      columnSpace == other.columnSpace &&
      listEquals(textColumns, other.textColumns) &&
      columnSeparator == other.columnSeparator &&
      sectionStart == other.sectionStart &&
      differentFirstPage == other.differentFirstPage &&
      differentOddEven == other.differentOddEven &&
      lineNumbers == other.lineNumbers;

  bool samePaper(WordPageLayoutSettings other) =>
      pageSize.width == other.pageSize.width &&
      pageSize.height == other.pageSize.height;

  bool sameMargins(WordPageLayoutSettings other) =>
      margins.top == other.margins.top &&
      margins.bottom == other.margins.bottom &&
      margins.left == other.margins.left &&
      margins.right == other.margins.right &&
      margins.header == other.margins.header &&
      margins.footer == other.margins.footer;

  /// Restore modeled values without replacing section identity or contents.
  void applyTo(WmlSection section) {
    section
      ..pageSize = pageSize
      ..margins = margins
      ..columnCount = columnCount
      ..columnSpace = columnSpace
      ..textColumns = textColumns
      ..columnSep = columnSeparator
      ..breakKind = sectionStart
      ..differentFirstPage = differentFirstPage
      ..differentOddEven = differentOddEven
      ..lineNumbers = lineNumbers;
  }
}

/// A detached Page Layout draft tied to the document and section it came from.
///
/// Obtain this from `WordEditorController.capturePageLayout`. Keeping the
/// snapshot lets a modal host reject edits if a native File command replaces
/// the document, another edit changes its revision, or a host replaces sections.
final class WordPageLayoutTarget {
  WordPageLayoutTarget({
    required this.document,
    required this.section,
    required this.contentRevision,
    required this.settings,
    required List<WmlSection> sections,
    required List<WordPageLayoutSettings> sectionSettings,
  }) : sections = List<WmlSection>.unmodifiable(sections),
       sectionSettings = List<WordPageLayoutSettings>.unmodifiable(
         sectionSettings,
       );

  final WmlDocument document;
  final WmlSection section;
  final int contentRevision;
  final WordPageLayoutSettings settings;
  final List<WmlSection> sections;
  final List<WordPageLayoutSettings> sectionSettings;
}
