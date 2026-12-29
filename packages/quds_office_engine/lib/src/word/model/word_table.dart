import 'dart:math' as math;

import 'package:intl/intl.dart';

import '../../office/office_collation.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../properties/wml_properties.dart';
import 'wml_clone.dart';
import 'wml_document.dart';
import 'word_tree.dart';

part 'word_table_sort.dart';
part 'word_table_cell_split.dart';
part 'word_table_columns.dart';
part 'word_table_clipboard.dart';
part 'word_table_join.dart';

/// Enum WordTableAutoFit.
enum WordTableAutoFit { contents, window, fixed }

/// Heading to add to the second table of a split.
enum WordTableSplitHeading { none, copy, styledBlank, blank }

/// Resolves cell padding shared by each row before direct cell overrides.
class WordTableRowInsets {
  WordTableRowInsets(this.table, {WmlTableCellInsets? defaults})
    : _defaults = defaults ?? table.properties.cellInsets;

  final WmlTable table;
  final WmlTableCellInsets _defaults;
  late final int _columns = WordTable.columnCount(table, includeOmitted: true);
  late final bool _usesColumns = table.properties.styleCellMargins.keys.any(
    (region) => const {
      'band1Vert',
      'band2Vert',
      'firstCol',
      'lastCol',
      'nwCell',
      'neCell',
      'swCell',
      'seCell',
    }.contains(region),
  );

  WmlTableCellInsets at(int rowIndex) {
    final row = table.rows[rowIndex];
    final rtl = table.properties.rightToLeft;
    final margins = table.properties.styleCellMargins;
    if (margins.isEmpty) {
      return row.resolveCellInsets(_defaults, rightToLeft: rtl);
    }

    final regions = <String>{};
    if (margins.length > 1 || !margins.containsKey('base')) {
      var column = WordTable.omittedBefore(row);
      for (final cell in row.cells) {
        final span = WordTable.spanOf(cell);
        regions.addAll(
          WordTable.styleRegions(
            table,
            rowIndex,
            column,
            span,
            _usesColumns ? _columns : column + span,
          ),
        );
        // Row-only conditions are the same for every cell.
        if (!_usesColumns) break;
        column += span;
      }
    }
    const precedence = [
      'band1Horz',
      'band2Horz',
      'band1Vert',
      'band2Vert',
      'firstCol',
      'lastCol',
      'firstRow',
      'lastRow',
      'nwCell',
      'neCell',
      'swCell',
      'seCell',
    ];
    final edges = {
      ...?margins['base'],
      for (final region in precedence)
        if (regions.contains(region)) ...?margins[region],
    };
    final inherited = edges.isEmpty
        ? _defaults
        : WmlTableCellInsets(
            left: edges[rtl ? 'end' : 'start'] ?? _defaults.left,
            top: edges['top'] ?? _defaults.top,
            right: edges[rtl ? 'start' : 'end'] ?? _defaults.right,
            bottom: edges['bottom'] ?? _defaults.bottom,
          );
    return row.resolveCellInsets(inherited, rightToLeft: rtl);
  }
}

/// Locate and mutate Word tables (insert / delete rows and columns).
abstract final class WordTable {
  /// Effective native spacing after applying the row, table and style settings.
  static int cellSpacingTwips(WmlTable table, {WmlTableRow? row}) =>
      row?.cellSpacingTwips ??
      row?.tableSpacingExceptionTwips ??
      table.properties.cellSpacingTwips ??
      table.properties.styleCellSpacingTwips ??
      0;

  /// Word stores the inset on one side of a cell. The spacing control
  /// presents the distance across two adjoining insets.
  static double? cellSpacingPoints(int? twips) =>
      twips == null ? null : twipsToPoints(twips) * 2;

  static int? pointsToCellSpacingTwips(double? points) =>
      points == null ? null : pointsToTwips(points / 2);

  static const maxCellSpacingPoints = 3276.7;

  /// Applicable regions, from lowest to highest Word style precedence.
  static Iterable<String> styleRegions(
    WmlTable table,
    int row,
    int gridColumn,
    int span,
    int columns, {
    WmlTableStyleLook? styleLook,
    bool? rightToLeft,
  }) sync* {
    final props = table.properties;
    final look = styleLook ?? props.styleLook;
    final firstRow = row == 0 && look.firstRow;
    final lastRow = row == table.rows.length - 1 && look.lastRow;
    final firstColumn = gridColumn == 0 && look.firstColumn;
    final lastColumn = gridColumn + span >= columns && look.lastColumn;
    final rowOffset = row - (look.firstRow ? 1 : 0);
    final colOffset = gridColumn - (look.firstColumn ? 1 : 0);
    final rowBandSize = props.styleRowBandSize ?? 1;
    final colBandSize = props.styleColumnBandSize ?? 1;
    yield 'wholeTable';
    if (look.bandedRows && rowBandSize > 0 && !firstRow && !lastRow) {
      yield (rowOffset ~/ rowBandSize).isEven ? 'band1Horz' : 'band2Horz';
    }
    if (look.bandedColumns && colBandSize > 0 && !firstColumn && !lastColumn) {
      yield (colOffset ~/ colBandSize).isEven ? 'band1Vert' : 'band2Vert';
    }
    if (firstColumn) yield 'firstCol';
    if (lastColumn) yield 'lastCol';
    if (firstRow) yield 'firstRow';
    if (lastRow) yield 'lastRow';
    final rtl = rightToLeft ?? props.rightToLeft;
    final left = rtl ? lastColumn : firstColumn;
    final right = rtl ? firstColumn : lastColumn;
    if (firstRow && left) yield 'nwCell';
    if (firstRow && right) yield 'neCell';
    if (lastRow && left) yield 'swCell';
    if (lastRow && right) yield 'seCell';
  }

  static String? conditionalFill(
    WmlTable table,
    int row,
    int gridColumn,
    int span,
    int columns,
  ) {
    final fills = table.properties.styleFills;
    if (fills.isEmpty) return null;
    var fill = fills['base'];
    for (final region in styleRegions(table, row, gridColumn, span, columns)) {
      if (fills.containsKey(region)) fill = fills[region];
    }
    return fill;
  }

  static String? cellFill(
    WmlTable table,
    WmlTableCell cell,
    int row,
    int gridColumn,
    int columns,
  ) =>
      cell.directFillColor ??
      conditionalFill(table, row, gridColumn, spanOf(cell), columns) ??
      table.properties.fillColor;

  static void refreshCellStyleFills(WmlTable table) {
    final columns = columnCount(table, includeOmitted: true);
    for (final (row, record) in table.rows.indexed) {
      var column = omittedBefore(record);
      for (final cell in record.cells) {
        final span = spanOf(cell);
        cell.importedStyleFill = conditionalFill(
          table,
          row,
          column,
          span,
          columns,
        );
        column += span;
      }
    }
  }

  /// The movable groups in their new order. A null result means the keys,
  /// header boundary or table geometry make this sort unavailable.
  static List<List<WmlTableRow>>? sortedRowGroups(
    WmlTable table,
    List<WordTableSortKey> keys, {
    required int headerRows,
    String locale = 'en',
    bool caseSensitive = false,
  }) => _sortedTableRowGroups(
    table,
    keys,
    headerRows: headerRows,
    locale: locale,
    caseSensitive: caseSensitive,
  );

  /// True for the explicit table setting or an unbroken native Word chain.
  static bool keepsTogether(WmlTable table) =>
      table.properties.keepTogether || nativeKeepChainParagraphs(table) != null;

  /// Recognizes the native whole-table encoding after an external DOCX save.
  /// Require row protection and an unambiguous end inside the table. Return
  /// only the links that must be cleared if the user turns the option off.
  static List<WmlParagraph>? nativeKeepChainParagraphs(WmlTable table) {
    final rows = table.rows;
    if (rows.length < 2 || rows.any((row) => !row.cantSplit)) return null;
    final links = <WmlParagraph>[];
    for (final (index, row) in rows.indexed) {
      final linked = index < rows.length - 1;
      for (final cell in row.cells) {
        if (cell.vMerge == WmlVMerge.cont) continue;
        for (final paragraph in WordTree.paragraphs(cell.blocks)) {
          if (paragraph.properties.keepWithNext != linked) return null;
          if (linked) links.add(paragraph);
        }
      }
    }
    return links.isEmpty ? null : links;
  }

  /// Only the contiguous header rows at the start of a table repeat.
  static int headerRowCount(WmlTable table) =>
      table.rows.takeWhile((row) => row.repeatHeader).length;

  /// A split before [row] keeps each vertical merge within one table.
  static bool canSplitAt(WmlTable table, int row) =>
      row > 0 &&
      row < table.rows.length &&
      !_isFloatingForStructure(table) &&
      !table.rows[row].cells.any((cell) => cell.vMerge == WmlVMerge.cont) &&
      (!hasRowOmissions(table) ||
          table.grid.length == columnCount(table, includeOmitted: true)) &&
      _supportsTableGrid(table, allowOmissions: true);

  /// The original source rows for a heading that can be copied as a unit.
  static Iterable<WmlTableRow> splitHeadingSource(WmlTable table, int row) {
    final count = math.max(1, headerRowCount(table));
    if (count > row ||
        count >= table.rows.length ||
        table.rows[count].cells.any((cell) => cell.vMerge == WmlVMerge.cont)) {
      return const [];
    }
    return table.rows.take(count);
  }

  static List<WordTableSplitHeading> splitHeadingChoices(
    WmlTable table,
    int row,
  ) {
    if (!canSplitAt(table, row)) return const [];
    final source = splitHeadingSource(table, row);
    return [
      WordTableSplitHeading.none,
      if (source.isNotEmpty &&
          source.every((row) => row.cells.every(_canCopyHeadingCell)))
        WordTableSplitHeading.copy,
      if (source.isNotEmpty) WordTableSplitHeading.styledBlank,
      WordTableSplitHeading.blank,
    ];
  }

  static bool _canCopyHeadingCell(WmlTableCell cell) =>
      cell.contentControlWrappers.isEmpty &&
      cell.blocks.every(
        (block) =>
            block is WmlParagraph &&
            canConvertParagraph(block) &&
            block.properties.noteId == null &&
            (block.properties.numId == null ||
                block.properties.numberingSuppressed) &&
            !block.properties.endnoteRef &&
            !block.properties.pageBreakBefore &&
            !block.properties.columnBreakBefore &&
            !(block.properties.sourcePropertiesXml?.contains('sectPr') ??
                false) &&
            !(block.properties.sourcePropertiesXml?.contains('pPrChange') ??
                false) &&
            block.inlines.whereType<WmlRun>().every(
              (run) =>
                  run.noteRefId == null &&
                  run.fieldInstruction == null &&
                  !run.properties.hasEmptyFormattingRevision &&
                  !(run.properties.sourcePropertiesXml?.contains('rPrChange') ??
                      false),
            ),
      );

  /// Builds independent heading rows, leaving every original row untouched.
  static List<WmlTableRow>? splitHeadings(
    WmlTable table,
    int row,
    WordTableSplitHeading heading,
  ) {
    if (!splitHeadingChoices(table, row).contains(heading)) return null;
    switch (heading) {
      case WordTableSplitHeading.none:
        return [];
      case WordTableSplitHeading.blank:
        return [
          WmlTableRow(
            repeatHeader: true,
            cells: [
              for (var index = 0; index < columnCount(table); index++)
                emptyCell()..width = table.grid.elementAtOrNull(index),
            ],
          ),
        ];
      case WordTableSplitHeading.copy:
      case WordTableSplitHeading.styledBlank:
        return [
          for (final original in splitHeadingSource(table, row))
            WmlClone.rowOf(
              original,
              cells: heading == WordTableSplitHeading.copy
                  ? null
                  : [
                      for (final cell in original.cells)
                        WmlClone.cellOf(
                          cell,
                          blocks: [
                            _blankSplitParagraph(cell)
                              ..properties.numberingSuppressed = true,
                          ],
                          copyControls: false,
                        ),
                    ],
            )..repeatHeader = true,
        ];
    }
  }

  /// Whether both tables can share one native grid and table-property set.
  static bool canJoin(WmlTable first, WmlTable second) =>
      joinPlan(first, second) != null;

  /// Uses the union of both grids' boundaries without changing row widths.
  static WordTableJoinPlan? joinPlan(WmlTable first, WmlTable second) {
    if (identical(first, second) ||
        _isFloatingForStructure(first) ||
        _isFloatingForStructure(second) ||
        !_sameJoinProperties(first.properties, second.properties) ||
        first.grid.isEmpty ||
        second.grid.isEmpty ||
        first.grid.length != columnCount(first, includeOmitted: true) ||
        second.grid.length != columnCount(second, includeOmitted: true) ||
        !first.grid.every((width) => width.isFinite && width > 0) ||
        !second.grid.every((width) => width.isFinite && width > 0) ||
        !_supportsTableGrid(first, allowOmissions: true) ||
        !_supportsTableGrid(second, allowOmissions: true)) {
      return null;
    }
    if (first.properties.preferredWidthPercent ==
            second.properties.preferredWidthPercent &&
        first.grid.length == second.grid.length &&
        first.grid.indexed.every(
          (entry) => entry.$2 == second.grid[entry.$1],
        )) {
      return WordTableJoinPlan._(first.grid);
    }
    if (first.properties.reflowsToContents ||
        _hasJoinSensitiveFormulas(first) ||
        _hasJoinSensitiveFormulas(second)) {
      return null;
    }
    return _commonJoinGrid(first, second);
  }

  static bool _isFloatingForStructure(WmlTable table) =>
      table.properties.floating ||
      (table.properties.sourcePropertiesXml?.contains('tblpPr') ?? false);

  static bool _sameJoinProperties(WmlTableProps a, WmlTableProps b) {
    final aInsets = a.cellInsets;
    final bInsets = b.cellInsets;
    return a.alignment == b.alignment &&
        a.cellMargin == b.cellMargin &&
        aInsets.left == bInsets.left &&
        aInsets.top == bInsets.top &&
        aInsets.right == bInsets.right &&
        aInsets.bottom == bInsets.bottom &&
        a.rightToLeft == b.rightToLeft &&
        a.borders == b.borders &&
        a.separateCellBorders == b.separateCellBorders &&
        a.borderColor == b.borderColor &&
        a.borderWidth == b.borderWidth &&
        a.borderStyle == b.borderStyle &&
        a.fillColor == b.fillColor &&
        a.fixedLayout == b.fixedLayout &&
        a.contentAutoFit == b.contentAutoFit &&
        a.keepTogether == b.keepTogether &&
        a.leadingIndent == b.leadingIndent &&
        a.cellSpacingTwips == b.cellSpacingTwips &&
        a.title == b.title &&
        a.description == b.description &&
        a.styleId == b.styleId &&
        a.styleLook.nativeMask == b.styleLook.nativeMask &&
        a.styleRowBandSize == b.styleRowBandSize &&
        a.styleColumnBandSize == b.styleColumnBandSize &&
        _sameJoinWidthProperties(a, b);
  }

  /// Whether this table has one independent paragraph per cell.
  static bool canConvertToText(WmlTable table) =>
      table.rows.isNotEmpty &&
      !hasRowOmissions(table) &&
      table.rows.first.cells.isNotEmpty &&
      table.rows.every(
        (row) =>
            row.cells.length == table.rows.first.cells.length &&
            row.cells.every(
              (cell) =>
                  spanOf(cell) == 1 &&
                  cell.vMerge == WmlVMerge.none &&
                  cell.blocks.length == 1 &&
                  cell.blocks.single is WmlParagraph &&
                  canConvertParagraph(cell.blocks.single as WmlParagraph),
            ),
      );

  static bool canConvertParagraph(WmlParagraph paragraph) {
    final props = paragraph.properties;
    return paragraph.contentControlWrappers.isEmpty &&
        props.fieldInstruction == null &&
        !props.fieldBegin &&
        !props.fieldSeparate &&
        !props.fieldEnd &&
        !props.pageNumberField &&
        props.bookmarkName == null &&
        props.sourceBookmarkName == null &&
        paragraph.inlines.every(
          (inline) => inline is WmlRun && inline.commentIds.isEmpty,
        );
  }

  static bool isTextSeparator(String? separator) =>
      separator == null ||
      (separator.runes.length == 1 && separator != '\n' && separator != '\r');

  /// Converts cells in logical order. A null separator keeps each cell as
  /// a separate paragraph. A delimiter combines each row into one paragraph.
  static List<WmlParagraph>? toText(WmlTable table, {String? separator}) {
    if (!canConvertToText(table) || !isTextSeparator(separator)) {
      return null;
    }
    return [
      for (final row in table.rows)
        if (separator == null)
          for (final cell in row.cells)
            WmlClone.paragraph(cell.blocks.single as WmlParagraph)
        else
          WmlParagraph(
            properties: (row.cells.first.blocks.single as WmlParagraph)
                .properties
                .copy(),
            inlines: [
              for (final (index, cell) in row.cells.indexed) ...[
                if (index != 0) WmlRun(text: separator),
                ...WmlClone.inlines(
                  (cell.blocks.single as WmlParagraph).inlines,
                ),
              ],
            ],
          ),
    ];
  }

  /// Treats each paragraph as one row and pads uneven rows with empty cells.
  static WmlTable? fromText(
    List<WmlParagraph> paragraphs, {
    required double width,
    String? separator,
  }) {
    if (paragraphs.isEmpty ||
        !width.isFinite ||
        width <= 0 ||
        !isTextSeparator(separator) ||
        !paragraphs.every(canConvertParagraph)) {
      return null;
    }
    final contents = [
      for (final paragraph in paragraphs)
        if (separator == null)
          [WmlClone.paragraph(paragraph)]
        else
          _splitParagraph(paragraph, separator),
    ];
    final columns = contents.fold(
      1,
      (count, row) => row.length > count ? row.length : count,
    );
    final columnWidth = width / columns;
    return WmlTable(
      grid: List.filled(columns, columnWidth, growable: true),
      rows: [
        for (final row in contents)
          WmlTableRow(
            cells: [
              for (int column = 0; column < columns; column++)
                WmlTableCell(
                  width: columnWidth,
                  blocks: [
                    if (column < row.length) row[column] else WmlParagraph(),
                  ],
                ),
            ],
          ),
      ],
    );
  }

  static List<WmlParagraph> _splitParagraph(
    WmlParagraph paragraph,
    String separator,
  ) {
    WmlParagraph newCell() =>
        WmlParagraph(properties: paragraph.properties.copy());
    final cells = [newCell()];
    for (final run in paragraph.inlines.cast<WmlRun>()) {
      if (run.isAtomic || !run.text.contains(separator)) {
        cells.last.inlines.addAll(WmlClone.inlines([run]));
        continue;
      }
      for (final (index, part) in run.text.split(separator).indexed) {
        if (index > 0) cells.add(newCell());
        if (part.isNotEmpty) {
          final copy = WmlClone.inlines([run]).single as WmlRun;
          cells.last.inlines.add(copy..text = part);
        }
      }
    }
    return cells;
  }

  /// emptyCell API.
  static WmlTableCell emptyCell() {
    return WmlTableCell(
      blocks: <WmlBlock>[
        WmlParagraph(inlines: <WmlInline>[WmlRun()]),
      ],
    );
  }

  /// emptyCellLike API.
  static WmlTableCell emptyCellLike(WmlTableCell? source) {
    if (source == null) {
      return emptyCell();
    }
    final List<WmlBlock> blocks = <WmlBlock>[];
    for (final WmlBlock block in source.blocks) {
      if (block is WmlParagraph) {
        blocks.add(
          WmlParagraph(
            properties: block.properties.copy(),
            inlines: <WmlInline>[
              for (final WmlInline inline in block.inlines)
                if (inline is WmlRun)
                  WmlRun(properties: inline.properties.copy()),
            ],
          ),
        );
      }
    }
    if (blocks.isEmpty) {
      blocks.add(WmlParagraph(inlines: <WmlInline>[WmlRun()]));
    }
    return WmlTableCell(
      width: source.width,
      fillColor: source.directFillColor,
      importedStyleFill: source.importedStyleFill,
      verticalAlignment: source.verticalAlignment,
      noWrap: source.noWrap,
      padding: source.padding,
      sourceCellMargins: source.sourceCellMargins,
      borderTop: source.borderTop,
      borderBottom: source.borderBottom,
      borderLeft: source.borderLeft,
      borderRight: source.borderRight,
      borders: Map.of(source.borders),
      nativeTextDirection: source.nativeTextDirection,
      nativeFitText: source.nativeFitText,
      nativeShadingXml: source.nativeShadingXml,
      sourceFillColor: source.sourceFillColor,
      blocks: blocks,
    );
  }

  static ({WmlTable table, int row, int col})? locationOfParagraph(
    WmlDocument document,
    WmlParagraph paragraph,
  ) {
    for (final WmlSection section in document.sections) {
      final ({WmlTable table, int row, int col})? found = _locateInBlocks(
        section.blocks,
        paragraph,
      );
      if (found != null) {
        return found;
      }
    }
    for (final note in [...document.footnotes, ...document.endnotes]) {
      final found = _locateInBlocks(note.blocks, paragraph);
      if (found != null) return found;
    }
    return null;
  }

  static ({WmlTable table, int row, int col})? locationOfIndex(
    WmlDocument document,
    int paragraphIndex,
  ) {
    final List<WmlParagraph> paras = document.paragraphs.toList();
    if (paragraphIndex < 0 || paragraphIndex >= paras.length) {
      return null;
    }
    return locationOfParagraph(document, paras[paragraphIndex]);
  }

  static ({WmlTable table, int row, int col})? _locateInBlocks(
    List<WmlBlock> blocks,
    WmlParagraph paragraph,
  ) {
    for (final WmlBlock block in blocks) {
      if (block is WmlContentControlBlock) {
        final nested = _locateInBlocks(block.blocks, paragraph);
        if (nested != null) return nested;
      }
      if (block is WmlFrame) {
        final ({WmlTable table, int row, int col})? nested = _locateInBlocks(
          block.blocks,
          paragraph,
        );
        if (nested != null) {
          return nested;
        }
      }
      if (block is WmlTable) {
        for (int r = 0; r < block.rows.length; r++) {
          for (int c = 0; c < block.rows[r].cells.length; c++) {
            final ({WmlTable table, int row, int col})? nested =
                _locateInBlocks(block.rows[r].cells[c].blocks, paragraph);
            if (nested != null) {
              return nested;
            }
            if (_containsDirect(block.rows[r].cells[c].blocks, paragraph)) {
              return (table: block, row: r, col: c);
            }
          }
        }
      }
    }
    return null;
  }

  static bool _containsDirect(List<WmlBlock> blocks, WmlParagraph paragraph) {
    return WordTree.paragraphs(blocks).any((p) => identical(p, paragraph));
  }

  /// spanOf API.
  static int spanOf(WmlTableCell cell) => cell.gridSpan < 1 ? 1 : cell.gridSpan;

  /// gridStart API.
  static int gridStart(WmlTableRow row, int cellIndex) {
    var col = 0;
    for (int i = 0; i < cellIndex && i < row.cells.length; i++) {
      col += spanOf(row.cells[i]);
    }
    return col;
  }

  /// cellIndexAtGrid API.
  static int? cellIndexAtGrid(WmlTableRow row, int gridCol) {
    var col = 0;
    for (int i = 0; i < row.cells.length; i++) {
      final int span = spanOf(row.cells[i]);
      if (gridCol >= col && gridCol < col + span) {
        return i;
      }
      col += span;
    }
    return null;
  }

  /// Whether logical addressing can safely resolve every modeled grid slot.
  ///
  /// Omitted row cells are retained as native metadata, but are not synthesized
  /// here. Ragged rows, nonpositive spans and orphaned or mismatched vertical
  /// continuations are rejected instead of guessing a cell owner.
  static bool supportsGridAddressing(WmlTable table) =>
      _supportsTableGrid(table, allowOmissions: false);

  static bool _supportsTableGrid(
    WmlTable table, {
    required bool allowOmissions,
  }) {
    final columns = columnCount(table, includeOmitted: allowOmissions);
    if (columns == 0 || table.rows.isEmpty) return false;
    var previous = <int, int>{};
    for (final row in table.rows) {
      if (row.cells.isEmpty ||
          row.gridBefore < 0 ||
          row.gridAfter < 0 ||
          (!allowOmissions && (row.gridBefore != 0 || row.gridAfter != 0))) {
        return false;
      }
      var grid = row.gridBefore;
      final current = <int, int>{};
      for (final cell in row.cells) {
        final span = cell.gridSpan;
        if (span < 1 ||
            (cell.vMerge == WmlVMerge.cont && previous[grid] != span)) {
          return false;
        }
        if (cell.vMerge != WmlVMerge.none) current[grid] = span;
        grid += span;
      }
      if (grid + row.gridAfter != columns) return false;
      previous = current;
    }
    return true;
  }

  /// Native row omissions have no editable cell at the omitted positions.
  static bool hasRowOmissions(WmlTable table) =>
      table.rows.any((row) => row.gridBefore != 0 || row.gridAfter != 0);

  static void _assertNoRowOmissions(WmlTable table) {
    if (hasRowOmissions(table)) {
      throw UnsupportedError(
        'Table structure and sizing edits with omitted row cells are unsupported',
      );
    }
  }

  /// Resolve a logical slot to the visible cell that owns its merged region.
  ///
  /// The returned row/column are physical indexes. All horizontal slots and
  /// vertical continuation rows in a merge resolve to the same master cell.
  /// Out-of-range positions return `null`; unsupported topology is an error.
  static ({int row, int col, WmlTableCell cell})? cellAtGrid(
    WmlTable table,
    int row,
    int gridColumn,
  ) {
    if (!supportsGridAddressing(table)) {
      throw ArgumentError('Table does not have a supported rectangular grid');
    }
    if (row < 0 || row >= table.rows.length || gridColumn < 0) return null;
    final col = cellIndexAtGrid(table.rows[row], gridColumn);
    if (col == null) return null;
    final origin = _mergeOrigin(table, row, col);
    return (
      row: origin.row,
      col: origin.col,
      cell: table.rows[origin.row].cells[origin.col],
    );
  }

  /// columnCount API.
  static int columnCount(WmlTable table, {bool includeOmitted = false}) {
    var max = table.grid.length;
    for (final WmlTableRow row in table.rows) {
      var cols = includeOmitted ? omittedBefore(row) + omittedAfter(row) : 0;
      for (final WmlTableCell cell in row.cells) {
        cols += spanOf(cell);
      }
      if (cols > max) {
        max = cols;
      }
    }
    return max;
  }

  static int omittedBefore(WmlTableRow row) =>
      row.gridBefore < 0 ? 0 : row.gridBefore;

  static int omittedAfter(WmlTableRow row) =>
      row.gridAfter < 0 ? 0 : row.gridAfter;

  /// Accepts a cell in a supported rectangular grid, including merged cells.
  static bool canConfigureCellSplit(WmlTable table, int row, int col) =>
      _cellSplitTarget(table, row, col) != null;

  /// Whether these dimensions can preserve the surrounding grid.
  static bool canSplitCell(
    WmlTable table,
    int row,
    int col, {
    int rows = 1,
    int columns = 2,
  }) => _planCellSplit(table, row, col, rows, columns) != null;

  /// Subdivides a cell, keeping its content in the first logical cell.
  static void splitCell(
    WmlTable table,
    int row,
    int col, {
    int rows = 1,
    int columns = 2,
  }) {
    final plan = _planCellSplit(table, row, col, rows, columns);
    if (plan != null) _applyCellSplit(table, plan);
  }

  static ({int r0, int g0, int r1, int g1})? gridRect(
    WmlTable table,
    int rowA,
    int colA,
    int rowB,
    int colB,
  ) {
    if (rowA < 0 ||
        rowB < 0 ||
        rowA >= table.rows.length ||
        rowB >= table.rows.length) {
      return null;
    }
    final WmlTableRow row0 = table.rows[rowA];
    final WmlTableRow row1 = table.rows[rowB];
    if (colA < 0 ||
        colB < 0 ||
        colA >= row0.cells.length ||
        colB >= row1.cells.length) {
      return null;
    }
    final int r0 = rowA < rowB ? rowA : rowB;
    final int r1 = rowA > rowB ? rowA : rowB;
    final int a0 = omittedBefore(row0) + gridStart(row0, colA);
    final int a1 = a0 + spanOf(row0.cells[colA]) - 1;
    final int b0 = omittedBefore(row1) + gridStart(row1, colB);
    final int b1 = b0 + spanOf(row1.cells[colB]) - 1;
    return (r0: r0, g0: a0 < b0 ? a0 : b0, r1: r1, g1: a1 > b1 ? a1 : b1);
  }

  /// Visible cell owners whose slots intersect the logical rectangle.
  ///
  /// A vertical continuation selects its owner, and an omitted slot contributes
  /// no cell. Each owner is returned once in the order its slots are visited.
  static List<WmlTableCell> cellsInGridRect(
    WmlTable table,
    int firstRow,
    int firstColumn,
    int lastRow,
    int lastColumn,
  ) {
    if (firstRow < 0 ||
        lastRow < firstRow ||
        lastRow >= table.rows.length ||
        firstColumn < 0 ||
        lastColumn < firstColumn ||
        lastColumn >= columnCount(table, includeOmitted: true) ||
        !_supportsTableGrid(table, allowOmissions: true)) {
      return const [];
    }
    var previous = <int, WmlTableCell>{};
    final selected = <WmlTableCell>{};
    for (var index = 0; index <= lastRow; index++) {
      final current = <int, WmlTableCell>{};
      for (final (column, cell) in _cellsOnGrid(table.rows[index])) {
        final owner = cell.vMerge == WmlVMerge.cont ? previous[column]! : cell;
        if (cell.vMerge != WmlVMerge.none) current[column] = owner;
        if (index >= firstRow &&
            column <= lastColumn &&
            column + cell.gridSpan > firstColumn) {
          selected.add(owner);
        }
      }
      previous = current;
    }
    return selected.toList();
  }

  static bool _coversExactly(WmlTableRow row, int g0, int g1) {
    var col = 0;
    var covered = 0;
    for (final WmlTableCell cell in row.cells) {
      final int span = spanOf(cell);
      final int start = col;
      final int end = col + span - 1;
      if (end >= g0 && start <= g1) {
        if (start < g0 || end > g1) {
          return false;
        }
        covered += span;
      }
      col += span;
    }
    return covered == g1 - g0 + 1;
  }

  static int _cellsInRect(WmlTable table, int r0, int g0, int r1, int g1) {
    var count = 0;
    for (int r = r0; r <= r1; r++) {
      var col = 0;
      for (final WmlTableCell cell in table.rows[r].cells) {
        final int span = spanOf(cell);
        if (col >= g0 &&
            col + span - 1 <= g1 &&
            cell.vMerge != WmlVMerge.cont) {
          count++;
        }
        col += span;
      }
    }
    return count;
  }

  /// canMerge API.
  static bool canMerge(WmlTable table, int r0, int g0, int r1, int g1) {
    if (!supportsGridAddressing(table)) return false;
    if (r1 < r0 || g1 < g0) {
      return false;
    }
    if (r0 < 0 || r1 >= table.rows.length) {
      return false;
    }
    if (_cellsInRect(table, r0, g0, r1, g1) < 2) {
      return false;
    }
    for (int r = r0; r <= r1; r++) {
      if (!_coversExactly(table.rows[r], g0, g1)) {
        return false;
      }
      final row = table.rows[r];
      for (var c = 0; c < row.cells.length; c++) {
        final start = gridStart(row, c);
        if (start < g0 || start > g1) continue;
        final origin = _mergeOrigin(table, r, c);
        final end = _mergeEndRow(table, origin.row, origin.col);
        if (origin.row < r0 || end > r1) return false;
      }
    }
    return true;
  }

  static void _appendCellContent(WmlTableCell dest, WmlTableCell source) {
    // Merging moves the complete ordered cell story, including pictures,
    // nested tables, frames, equations, and apparently empty anchor paragraphs.
    // Keep node identity so earlier edits can still be undone after unmerging.
    dest.blocks.addAll(source.blocks);
    source.blocks.clear();
  }

  /// merge API.
  static void merge(WmlTable table, int r0, int g0, int r1, int g1) {
    if (!canMerge(table, r0, g0, r1, g1)) {
      return;
    }
    final int span = g1 - g0 + 1;
    WmlTableCell? master;
    for (int r = r0; r <= r1; r++) {
      final WmlTableRow row = table.rows[r];
      WmlTableCell? first;
      final List<WmlBlock> continuedBlocks = <WmlBlock>[];
      final List<int> drop = <int>[];
      var col = 0;
      for (int i = 0; i < row.cells.length; i++) {
        final WmlTableCell cell = row.cells[i];
        final int cellSpan = spanOf(cell);
        if (col >= g0 && col + cellSpan - 1 <= g1) {
          if (cell.vMerge == WmlVMerge.cont) {
            // Continuation stories are hidden, including their mandatory empty
            // paragraph. Keep their nodes in the continued row rather than
            // making them new visible paragraphs in the merged master.
            continuedBlocks.addAll(cell.blocks);
            cell.blocks.clear();
          }
          if (first == null) {
            first = cell;
          } else {
            _appendCellContent(first, cell);
            drop.add(i);
          }
        }
        col += cellSpan;
      }
      if (first == null) {
        continue;
      }
      if (span != spanOf(first)) {
        first
          ..width = g1 < table.grid.length
              ? table.grid.sublist(g0, g1 + 1).fold<double>(0, (a, b) => a + b)
              : null
          ..sourceWidthXml = null
          ..sourceWidthPoints = null;
      }
      first.gridSpan = span;
      first.vMerge = r1 > r0
          ? (r == r0 ? WmlVMerge.restart : WmlVMerge.cont)
          : WmlVMerge.none;
      if (r == r0) {
        master = first;
      } else if (master != null) {
        _appendCellContent(master, first);
        first.blocks
          ..clear()
          ..addAll(
            continuedBlocks.isEmpty
                ? [
                    WmlParagraph(inlines: <WmlInline>[WmlRun()]),
                  ]
                : continuedBlocks,
          );
      }
      for (int i = drop.length - 1; i >= 0; i--) {
        row.cells.removeAt(drop[i]);
      }
    }
  }

  /// canUnmerge API.
  static bool canUnmerge(WmlTable table, int row, int col) {
    if (!supportsGridAddressing(table)) return false;
    if (row < 0 || row >= table.rows.length) {
      return false;
    }
    if (col < 0 || col >= table.rows[row].cells.length) {
      return false;
    }
    final WmlTableCell cell = table.rows[row].cells[col];
    return spanOf(cell) > 1 || cell.vMerge != WmlVMerge.none;
  }

  static ({int row, int col}) _mergeOrigin(WmlTable table, int row, int col) {
    var r0 = row;
    var c0 = col;
    WmlTableCell cell = table.rows[row].cells[col];
    if (cell.vMerge == WmlVMerge.cont) {
      final int g = gridStart(table.rows[row], col);
      for (int r = row - 1; r >= 0; r--) {
        final int? i = cellIndexAtGrid(table.rows[r], g);
        if (i == null) {
          break;
        }
        r0 = r;
        c0 = i;
        cell = table.rows[r].cells[i];
        if (cell.vMerge != WmlVMerge.cont) {
          break;
        }
      }
    }
    return (row: r0, col: c0);
  }

  static int _mergeEndRow(WmlTable table, int row, int col) {
    final head = table.rows[row].cells[col];
    if (head.vMerge != WmlVMerge.restart) return row;
    final grid = gridStart(table.rows[row], col);
    var end = row;
    for (var r = row + 1; r < table.rows.length; r++) {
      final c = cellIndexAtGrid(table.rows[r], grid);
      if (c == null || table.rows[r].cells[c].vMerge != WmlVMerge.cont) break;
      end = r;
    }
    return end;
  }

  /// unmerge API.
  static void unmerge(WmlTable table, int row, int col) {
    if (!canUnmerge(table, row, col)) {
      return;
    }
    final ({int row, int col}) origin = _mergeOrigin(table, row, col);
    final WmlTableCell head = table.rows[origin.row].cells[origin.col];
    final int g0 = gridStart(table.rows[origin.row], origin.col);
    final int span = spanOf(head);
    final r1 = _mergeEndRow(table, origin.row, origin.col);
    for (int r = origin.row; r <= r1; r++) {
      final int? i = cellIndexAtGrid(table.rows[r], g0);
      if (i == null) {
        continue;
      }
      final WmlTableCell cell = table.rows[r].cells[i];
      final originalWidth = cell.width;
      cell
        ..vMerge = WmlVMerge.none
        ..gridSpan = 1;
      if (span > 1) {
        cell
          ..width = g0 < table.grid.length
              ? table.grid[g0]
              : originalWidth == null
              ? null
              : originalWidth / span
          ..sourceWidthXml = null
          ..sourceWidthPoints = null;
      }
      for (int k = 1; k < span; k++) {
        table.rows[r].cells.insert(i + k, emptyCellLike(cell));
        table.rows[r].cells[i + k]
          ..width = g0 + k < table.grid.length
              ? table.grid[g0 + k]
              : originalWidth == null
              ? null
              : originalWidth / span
          ..gridSpan = 1
          ..vMerge = WmlVMerge.none;
      }
    }
  }

  /// gridWidth API.
  static double gridWidth(WmlTable table) {
    var total = 0.0;
    for (final double width in table.grid) {
      total += width;
    }
    return total;
  }

  /// Row edits can retain a validated grid with omitted edge cells.
  static bool canEditRows(WmlTable table) =>
      !hasRowOmissions(table) ||
      _supportsTableGrid(table, allowOmissions: true);

  /// Insert a blank row, using the adjacent row's footprint on omitted grids.
  static void insertRow(
    WmlTable table,
    int index, {
    bool copyFollowingRow = false,
  }) {
    if (!canEditRows(table)) {
      throw UnsupportedError('Cannot insert a row on an invalid table grid');
    }
    final at = index.clamp(0, table.rows.length);
    if (hasRowOmissions(table)) {
      final sourceIndex = (copyFollowingRow ? at : at - 1).clamp(
        0,
        table.rows.length - 1,
      );
      final source = table.rows[sourceIndex];
      final continuing = <(int, int)>{
        if (at < table.rows.length)
          for (final (column, cell) in _cellsOnGrid(table.rows[at]))
            if (cell.vMerge == WmlVMerge.cont) (column, cell.gridSpan),
      };
      table.rows.insert(
        at,
        WmlTableRow(
          gridBefore: source.gridBefore,
          gridAfter: source.gridAfter,
          cantSplit: source.cantSplit,
          cellSpacingTwips: source.cellSpacingTwips,
          tableSpacingExceptionTwips: source.tableSpacingExceptionTwips,
          tableMarginException: source.tableMarginException,
          repeatHeader: at < headerRowCount(table),
          cells: [
            for (final (column, cell) in _cellsOnGrid(source))
              WmlClone.cellOf(
                  cell,
                  blocks: [_blankSplitParagraph(cell)],
                  copyControls: false,
                )
                ..vMerge = continuing.contains((column, cell.gridSpan))
                    ? WmlVMerge.cont
                    : WmlVMerge.none,
          ],
        ),
      );
      return;
    }

    final int cols = columnCount(table);
    if (cols <= 0) {
      table.grid.add(120);
    }
    final int width = cols <= 0 ? 1 : cols;
    final int source = at > 0 ? at - 1 : 0;
    final WmlTableRow? like = table.rows.isEmpty
        ? null
        : table.rows[source.clamp(0, table.rows.length - 1)];
    table.rows.insert(
      at,
      WmlTableRow(
        cantSplit: like?.cantSplit ?? false,
        cellSpacingTwips: like?.cellSpacingTwips,
        tableSpacingExceptionTwips: like?.tableSpacingExceptionTwips,
        tableMarginException: like?.tableMarginException,
        repeatHeader: at < headerRowCount(table),
        cells: <WmlTableCell>[
          for (int c = 0; c < width; c++)
            emptyCellLike(
              like != null && c < like.cells.length ? like.cells[c] : null,
            ),
        ],
      ),
    );
  }

  /// Whether column changes can preserve the table's modeled grid.
  static bool canEditColumns(WmlTable table) =>
      !_usesGridColumnEdits(table) ||
      (table.grid.isNotEmpty &&
          table.grid.length == columnCount(table, includeOmitted: true) &&
          table.grid.every((width) => width.isFinite && width > 0) &&
          _supportsTableGrid(table, allowOmissions: true) &&
          !_hasJoinSensitiveFormulas(table));

  /// Whether a new column fits the supported grid.
  static bool canInsertColumn(WmlTable table) =>
      canEditColumns(table) &&
      (!_usesGridColumnEdits(table) || table.grid.length < 64);

  /// Tests a complete interval before deleting any row topology.
  static bool canDeleteColumns(WmlTable table, int from, int to) {
    final columns = columnCount(table, includeOmitted: true);
    return from >= 0 &&
        to > from &&
        to <= columns &&
        to - from < columns &&
        canEditColumns(table) &&
        (!_usesGridColumnEdits(table) ||
            table.rows.every(
              (row) => from > row.gridBefore || to < columns - row.gridAfter,
            ));
  }

  /// Inserts at a logical grid boundary. The adjacent slot supplies formatting.
  static void insertColumn(
    WmlTable table,
    int index, {
    bool copyFollowingColumn = false,
  }) {
    if (!canInsertColumn(table)) {
      throw UnsupportedError('Cannot insert a column on this table grid');
    }
    if (_usesGridColumnEdits(table)) {
      _insertGridColumn(table, index, copyFollowingColumn: copyFollowingColumn);
      return;
    }
    final int cols = columnCount(table);
    final int at = index.clamp(0, cols);
    final int source = at > 0 ? at - 1 : 0;
    final double width = table.grid.isEmpty
        ? 120
        : table.grid[source.clamp(0, table.grid.length - 1)];
    if (table.grid.length < cols) {
      while (table.grid.length < cols) {
        table.grid.add(width);
      }
    }
    table.grid.insert(at.clamp(0, table.grid.length), width);
    for (final WmlTableRow row in table.rows) {
      while (row.cells.length < cols) {
        row.cells.add(emptyCell());
      }
      final WmlTableCell? like = row.cells.isEmpty
          ? null
          : row.cells[source.clamp(0, row.cells.length - 1)];
      row.cells.insert(at.clamp(0, row.cells.length), emptyCellLike(like));
    }
  }

  static void autoFit(
    WmlTable table,
    WordTableAutoFit mode, {
    double contentWidth = 451,
    double? Function(WmlBlock)? measureBlock,
  }) {
    switch (mode) {
      case WordTableAutoFit.contents:
        autoFitContents(
          table,
          contentWidth: contentWidth,
          measureBlock: measureBlock,
        );
      case WordTableAutoFit.window:
        autoFitWindow(table, contentWidth);
      case WordTableAutoFit.fixed:
        autoFitFixed(table);
    }
    table.properties.fixedLayout = mode == WordTableAutoFit.fixed;
    if (mode != WordTableAutoFit.contents) {
      table.properties.contentAutoFit = false;
    }
  }

  /// Materializes the content widths on the existing logical grid.
  static void autoFitContents(
    WmlTable table, {
    double contentWidth = double.infinity,
    double? Function(WmlBlock)? measureBlock,
  }) {
    final fitted = contentFitGrid(
      table,
      contentWidth: contentWidth,
      measureBlock: measureBlock,
    );
    if (fitted.isNotEmpty) applyContentFitGrid(table, fitted);
  }

  /// Measures a content-fit grid without changing the table.
  static List<double> contentFitGrid(
    WmlTable table, {
    required double contentWidth,
    double? Function(WmlBlock)? measureBlock,
  }) {
    _assertNoRowOmissions(table);
    final columns = columnCount(table);
    if (columns == 0 || contentWidth <= 0 || contentWidth.isNaN) {
      return const [];
    }
    final minimum = List<double>.filled(columns, 36);
    final preferred = List<double>.filled(columns, 36);
    final spans =
        <({int start, int count, double minimum, double preferred})>[];
    final rowInsets = WordTableRowInsets(table);
    for (final (rowIndex, row) in table.rows.indexed) {
      var column = 0;
      final spacing = twipsToPoints(
        cellSpacingTwips(table, row: row).clamp(0, 32767),
      );
      final insets = rowInsets.at(rowIndex);
      for (final (index, cell) in row.cells.indexed) {
        final count = spanOf(cell);
        final horizontalInsets =
            cell
                .resolveInsets(
                  insets,
                  rightToLeft: table.properties.rightToLeft,
                )
                .horizontal +
            spacing *
                (2 +
                    (index == 0 ? 1 : 0) +
                    (index == row.cells.length - 1 ? 1 : 0));
        var width = 0.0;
        if (cell.vMerge != WmlVMerge.cont) {
          for (final block in WordTree.visibleBlocks(cell.blocks)) {
            final measured =
                measureBlock?.call(block) ?? _estimateAutoFitBlock(block);
            if (measured.isFinite) width = math.max(width, measured);
          }
        }
        final floor = horizontalInsets + 1;
        final desired = horizontalInsets + math.max(1, width);
        if (count == 1) {
          minimum[column] = math.max(minimum[column], floor);
          preferred[column] = math.max(preferred[column], desired);
        } else {
          spans.add((
            start: column,
            count: count,
            minimum: floor,
            preferred: desired,
          ));
        }
        column += count;
      }
    }

    spans.sort((a, b) {
      final order = a.count.compareTo(b.count);
      return order == 0 ? a.start.compareTo(b.start) : order;
    });
    void satisfy(List<double> widths, int start, int count, double required) {
      var deficit = required;
      for (var c = start; c < start + count; c++) {
        deficit -= widths[c];
      }
      if (deficit <= 0) return;
      final share = deficit / count;
      for (var c = start; c < start + count; c++) {
        widths[c] += share;
      }
    }

    for (final span in spans) {
      satisfy(minimum, span.start, span.count, span.minimum);
      satisfy(preferred, span.start, span.count, span.preferred);
    }
    for (var c = 0; c < columns; c++) {
      preferred[c] = math.max(preferred[c], minimum[c]);
    }
    final total = preferred.fold(0.0, (sum, width) => sum + width);
    if (total > contentWidth) {
      final base = minimum.fold(0.0, (sum, width) => sum + width);
      if (base < contentWidth) {
        final scale = (contentWidth - base) / (total - base);
        for (var c = 0; c < columns; c++) {
          preferred[c] = minimum[c] + (preferred[c] - minimum[c]) * scale;
        }
      } else {
        for (var c = 0; c < columns; c++) {
          preferred[c] = minimum[c] * contentWidth / base;
        }
      }
    }
    return preferred;
  }

  /// Records a measured grid and its cell widths for document exchange.
  static void applyContentFitGrid(WmlTable table, List<double> fitted) {
    table.grid
      ..clear()
      ..addAll(fitted);
    autoFitFixed(table);
  }

  static double _estimateAutoFitBlock(WmlBlock block) => switch (block) {
    WmlParagraph() =>
      block.text
          .split(RegExp(r'[\r\n]'))
          .fold(0.0, (width, line) => math.max(width, line.length * 6.2)),
    WmlTable() => gridWidth(block),
    WmlFrame() => block.width,
    WmlVisual() => block.visual.width,
    _ => 0,
  };

  static void autoFitWindow(WmlTable table, double contentWidth) {
    _assertNoRowOmissions(table);
    final columns = columnCount(table);
    if (columns == 0 || !contentWidth.isFinite || contentWidth <= 0) return;
    final weights = <double>[
      for (var c = 0; c < columns; c++)
        if (c < table.grid.length &&
            table.grid[c].isFinite &&
            table.grid[c] > 0)
          table.grid[c]
        else
          contentWidth / columns,
    ];
    final total = weights.fold(0.0, (sum, width) => sum + width);
    final floor = math.min(24.0, contentWidth / columns);
    final shares = [for (final width in weights) width / total * contentWidth];
    if (shares.any((width) => width < floor)) {
      final extra = shares.fold(
        0.0,
        (sum, width) => sum + math.max(0, width - floor),
      );
      final scale = extra == 0 ? 0.0 : (contentWidth - floor * columns) / extra;
      for (var c = 0; c < columns; c++) {
        shares[c] = floor + math.max(0, shares[c] - floor) * scale;
      }
    }
    table.grid
      ..clear()
      ..addAll(shares);
    autoFitFixed(table);
  }

  /// autoFitFixed API.
  static void autoFitFixed(WmlTable table) {
    _assertNoRowOmissions(table);
    final int cols = columnCount(table);
    while (table.grid.length < cols) {
      table.grid.add(120);
    }
    for (final WmlTableRow row in table.rows) {
      var column = 0;
      for (final cell in row.cells) {
        final end = column + spanOf(cell);
        var width = 0.0;
        while (column < end) {
          width += table.grid[column++];
        }
        cell.width = width;
      }
    }
  }

  /// constrainToWidth API.
  static void constrainToWidth(WmlTable table, double maxWidth) {
    _assertNoRowOmissions(table);
    if (gridWidth(table) > maxWidth + 0.5) {
      autoFitWindow(table, maxWidth);
    }
  }

  /// Deletes a row while leaving at least one row in the table.
  static void deleteRow(WmlTable table, int index) =>
      deleteRows(table, index, 1);

  /// Deletes contiguous rows and repairs the surviving merge continuations.
  static void deleteRows(WmlTable table, int index, int count) {
    if (!canEditRows(table)) {
      throw UnsupportedError('Cannot delete rows on an invalid table grid');
    }
    if (table.rows.length <= 1 ||
        index < 0 ||
        index >= table.rows.length ||
        count < 1) {
      return;
    }
    final available = table.rows.length - index;
    final removed = count.clamp(1, index == 0 ? available - 1 : available);
    final end = index + removed;
    if (hasRowOmissions(table) && end < table.rows.length) {
      final removedStarts = <(int, int)>{
        for (var r = index; r < end; r++)
          for (final (column, cell) in _cellsOnGrid(table.rows[r]))
            if (cell.vMerge == WmlVMerge.restart) (column, cell.gridSpan),
      };
      for (final (column, cell) in _cellsOnGrid(table.rows[end])) {
        if (cell.vMerge == WmlVMerge.cont &&
            removedStarts.contains((column, cell.gridSpan))) {
          cell.vMerge = WmlVMerge.restart;
        }
      }
    }
    table.rows.removeRange(index, end);
  }

  static Iterable<(int, WmlTableCell)> _cellsOnGrid(WmlTableRow row) sync* {
    var position = row.gridBefore;
    for (final cell in row.cells) {
      yield (position, cell);
      position += spanOf(cell);
    }
  }

  /// Deletes one logical column.
  static void deleteColumn(WmlTable table, int index) {
    final columns = columnCount(table, includeOmitted: true);
    if (columns <= 1 || index < 0 || index >= columns) return;
    deleteColumns(table, index, index + 1);
  }

  /// Deletes the half-open logical interval while preserving every row.
  static void deleteColumns(WmlTable table, int from, int to) {
    if (!canDeleteColumns(table, from, to)) {
      throw UnsupportedError('Cannot delete these columns from the table grid');
    }
    if (_usesGridColumnEdits(table)) {
      _deleteGridColumns(table, from, to);
      return;
    }
    if (from < table.grid.length) {
      table.grid.removeRange(from, math.min(to, table.grid.length));
    }
    for (final row in table.rows) {
      if (from < row.cells.length) {
        row.cells.removeRange(from, math.min(to, row.cells.length));
      }
    }
  }

  /// snapshot API.
  static WmlTable snapshot(WmlTable table) => WmlClone.table(table);

  /// restore API.
  static void restore(WmlTable table, WmlTable snap) {
    // Restored objects must not alias the reusable snapshot. Subsequent edits
    // otherwise mutate the very state a later restore is meant to recover.
    final WmlTable restored = WmlClone.table(snap);
    table.grid
      ..clear()
      ..addAll(restored.grid);
    table.properties = restored.properties;
    table.rows
      ..clear()
      ..addAll(restored.rows);
  }
}
