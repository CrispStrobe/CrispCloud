part of 'word_table.dart';

typedef _CellSplitGrid = ({
  List<double> widths,
  List<int> formerEdges,
  List<int> targetEdges,
});

typedef _CellSplitPlan = ({
  _CellSplitGrid grid,
  int firstRow,
  int firstColumn,
  List<int> rowEdges,
  List<int> groupEdges,
});

({int firstRow, int firstColumn, int lastRow})? _cellSplitTarget(
  WmlTable table,
  int row,
  int col,
) {
  if (row < 0 ||
      row >= table.rows.length ||
      col < 0 ||
      col >= table.rows[row].cells.length ||
      !WordTable.supportsGridAddressing(table)) {
    return null;
  }
  final origin = WordTable._mergeOrigin(table, row, col);
  final last = WordTable._mergeEndRow(table, origin.row, origin.col);
  final start = WordTable.gridStart(table.rows[origin.row], origin.col);
  for (var index = origin.row; index <= last; index++) {
    final source = table.rows[index];
    final column = WordTable.cellIndexAtGrid(source, start)!;
    if (source.cells[column].contentControlWrappers.isNotEmpty) return null;
  }
  return (firstRow: origin.row, firstColumn: origin.col, lastRow: last);
}

_CellSplitPlan? _planCellSplit(
  WmlTable table,
  int row,
  int col,
  int rows,
  int columns,
) {
  if (rows < 1 ||
      rows > 50 ||
      columns < 1 ||
      columns > 64 ||
      (rows == 1 && columns == 1)) {
    return null;
  }
  final target = _cellSplitTarget(table, row, col);
  if (target == null) return null;
  final sourceRows = target.lastRow - target.firstRow + 1;
  final totalRows = math.max(rows, sourceRows);
  // Reuse the authored rows where possible. If more are needed, subdivide
  // each original row separately so neighboring cells keep their footprint.
  List<int> edges(int count) => [
    for (var i = 0; i <= count; i++) (i * totalRows / count).round(),
  ];
  final rowEdges = edges(sourceRows);
  for (var index = 0; index < sourceRows; index++) {
    final height = table.rows[target.firstRow + index].height;
    final count = rowEdges[index + 1] - rowEdges[index];
    if (count > 1 &&
        height != null &&
        (!(height * 20).isFinite ||
            (height > 0 && pointsToTwips(height) < count))) {
      return null;
    }
  }
  final grid = _cellSplitColumns(
    table,
    target.firstRow,
    target.firstColumn,
    columns,
  );
  return grid == null
      ? null
      : (
          grid: grid,
          firstRow: target.firstRow,
          firstColumn: target.firstColumn,
          rowEdges: rowEdges,
          groupEdges: edges(rows),
        );
}

_CellSplitGrid? _cellSplitColumns(
  WmlTable table,
  int row,
  int col,
  int columns,
) {
  final sourceRow = table.rows[row];
  final sourceCell = sourceRow.cells[col];
  final start = WordTable.gridStart(sourceRow, col);
  final end = start + WordTable.spanOf(sourceCell);
  final former = <double>[0];
  final count = WordTable.columnCount(table);
  for (var index = 0; index < count; index++) {
    final width = index < table.grid.length ? table.grid[index] : 96.0;
    final next = former.last + width;
    if (!width.isFinite ||
        width <= 0 ||
        !next.isFinite ||
        next <= former.last) {
      return null;
    }
    former.add(next);
  }
  final left = former[start];
  final targetWidth = former[end] - left;
  final target = <double>[left];
  final edges = former.toSet();
  for (var index = 1; index < columns; index++) {
    final cut = left + targetWidth * (index / columns);
    final neighbor = former
        .skip(start + 1)
        .take(end - start - 1)
        .where((edge) => (cut - edge).abs() < 0.0000001)
        .firstOrNull;
    final edge = neighbor ?? cut;
    if (edge <= target.last || edge >= former[end]) return null;
    edges.add(edge);
    target.add(edge);
  }
  target.add(former[end]);
  if (sourceCell.padding == null) {
    final padding = WordTableRowInsets(table).at(row).horizontal;
    for (var index = 1; index < target.length; index++) {
      if (target[index] - target[index - 1] <= padding) return null;
    }
  }
  if (edges.length - 1 > 64 && edges.length > former.length) return null;
  final ordered = edges.toList()..sort();
  final indices = {for (final (index, edge) in ordered.indexed) edge: index};
  final widths = [
    for (var index = 1; index < ordered.length; index++)
      ordered[index] - ordered[index - 1],
  ];
  if (widths.any(
    (width) => !(width * 20).isFinite || pointsToTwips(width) == 0,
  )) {
    return null;
  }
  return (
    widths: widths,
    formerEdges: former.map((edge) => indices[edge]!).toList(),
    targetEdges: target.map((edge) => indices[edge]!).toList(),
  );
}

void _applyCellSplit(WmlTable table, _CellSplitPlan plan) {
  final grid = plan.grid;
  final first = plan.firstRow;
  final originalRowCount = plan.rowEdges.length - 1;
  final origin = table.rows[first].cells[plan.firstColumn];
  final template = _blankSplitCell(origin);
  final startColumn = grid.targetEdges.first;
  _refineTableRows(table.rows, grid.formerEdges);
  table.grid
    ..clear()
    ..addAll(grid.widths);

  final widths = [
    for (var i = 1; i < grid.targetEdges.length; i++)
      grid.widths
          .getRange(grid.targetEdges[i - 1], grid.targetEdges[i])
          .fold<double>(0, (a, b) => a + b),
  ];
  final replacement = <WmlTableRow>[];
  var group = 0;
  for (var index = 0; index < originalRowCount; index++) {
    final row = table.rows[first + index];
    final original = List<WmlTableCell>.of(row.cells);
    final targetColumn = WordTable.cellIndexAtGrid(row, startColumn)!;
    final source = original[targetColumn];
    final firstPart = plan.rowEdges[index];
    final count = plan.rowEdges[index + 1] - firstPart;
    final twips = count == 1 || row.height == null
        ? null
        : pointsToTwips(row.height!);
    final sourceTop = source.topBorderSections;
    final sourceBottom = source.bottomBorderSections;
    final contentStyle = _blankSplitCell(source);
    if (!identical(source, origin)) {
      _inheritSplitFormatting(contentStyle, template);
    }
    for (var part = 0; part < count; part++) {
      final slot = firstPart + part;
      if (slot == plan.groupEdges[group + 1]) group++;
      final opens = slot == plan.groupEdges[group];
      final closes = slot + 1 == plan.groupEdges[group + 1];
      final merge = opens
          ? closes
                ? WmlVMerge.none
                : WmlVMerge.restart
          : WmlVMerge.cont;
      final height = twips == null
          ? row.height
          : twipsToPoints(
              (((part + 1) / count) * twips).round() -
                  ((part / count) * twips).round(),
            );
      final cells = <WmlTableCell>[];
      for (final (column, oldCell) in original.indexed) {
        if (column == targetColumn) {
          for (var i = 0; i < widths.length; i++) {
            final cell = part == 0 && i == 0
                ? source
                : WordTable.emptyCellLike(contentStyle);
            if (identical(cell, source) &&
                !identical(source, origin) &&
                opens) {
              _inheritSplitFormatting(cell, template);
            }
            final start = grid.targetEdges[i] - startColumn;
            final end = grid.targetEdges[i + 1] - startColumn;
            cell
              ..gridSpan = end - start
              ..vMerge = merge;
            if (widths.length > 1) {
              cell
                ..width = widths[i]
                ..sourceWidthXml = null
                ..sourceWidthPoints = null;
            } else if (!identical(cell, source)) {
              cell
                ..sourceWidthXml = source.sourceWidthXml
                ..sourceWidthPoints = source.sourceWidthPoints;
            }
            _setSplitEdge(cell, WmlCellEdge.top, sourceTop, start, end);
            _setSplitEdge(cell, WmlCellEdge.bottom, sourceBottom, start, end);
            cells.add(cell);
          }
        } else if (part == 0) {
          if (count > 1 && oldCell.vMerge == WmlVMerge.none) {
            oldCell.vMerge = WmlVMerge.restart;
          }
          cells.add(oldCell);
        } else {
          cells.add(_splitNeighborContinuation(oldCell));
        }
      }
      if (part == 0) {
        row.height = height;
        if (widths.length > 1) {
          row.cells.replaceRange(0, original.length, cells);
        }
        replacement.add(row);
      } else {
        replacement.add(
          WmlTableRow(
            cells: cells,
            height: height,
            heightIsExact: row.heightIsExact,
            cellSpacingTwips: row.cellSpacingTwips,
            tableSpacingExceptionTwips: row.tableSpacingExceptionTwips,
            tableMarginException: row.tableMarginException,
            cantSplit: row.cantSplit,
            repeatHeader: row.repeatHeader,
          ),
        );
      }
    }
  }
  if (replacement.length != originalRowCount) {
    table.rows.replaceRange(first, first + originalRowCount, replacement);
  }
}

WmlTableCell _splitNeighborContinuation(WmlTableCell cell) {
  final covered = cell.vMerge == WmlVMerge.cont;
  return WmlTableCell(
    gridSpan: cell.gridSpan,
    width: cell.width,
    sourceWidthXml: cell.sourceWidthXml,
    sourceWidthPoints: cell.sourceWidthPoints,
    padding: cell.padding,
    sourceCellMargins: cell.sourceCellMargins,
    vMerge: WmlVMerge.cont,
    borderLeft: covered ? cell.borderLeft : null,
    borderRight: covered ? cell.borderRight : null,
    borderBottom: covered ? cell.borderBottom : null,
    borders: covered
        ? {
            for (final entry in cell.borders.entries)
              if (entry.key != WmlCellEdge.top) entry.key: entry.value,
          }
        : const {},
    bottomBorderSections: covered ? cell.bottomBorderSections : const [],
    blocks: [WmlParagraph()],
  );
}

void _inheritSplitFormatting(WmlTableCell cell, WmlTableCell owner) {
  cell
    ..fillColor ??= owner.fillColor
    ..importedStyleFill ??= owner.importedStyleFill
    ..verticalAlignment ??= owner.verticalAlignment
    ..noWrap ??= owner.noWrap
    ..nativeTextDirection ??= owner.nativeTextDirection
    ..nativeFitText ??= owner.nativeFitText
    ..width ??= owner.width;
  if (cell.padding == null) {
    cell
      ..padding = owner.padding
      ..sourceCellMargins = owner.sourceCellMargins;
  }
  final borders = Map<WmlCellEdge, WmlCellBorder>.of(cell.borders);
  void inherit(WmlCellEdge edge, bool? direct, void Function() apply) {
    if (direct != null || borders.containsKey(edge)) return;
    apply();
    if (owner.borders[edge] case final border?) borders[edge] = border;
  }

  inherit(
    WmlCellEdge.top,
    cell.borderTop,
    () => cell.borderTop = owner.borderTop,
  );
  inherit(
    WmlCellEdge.bottom,
    cell.borderBottom,
    () => cell.borderBottom = owner.borderBottom,
  );
  inherit(
    WmlCellEdge.left,
    cell.borderLeft,
    () => cell.borderLeft = owner.borderLeft,
  );
  inherit(
    WmlCellEdge.right,
    cell.borderRight,
    () => cell.borderRight = owner.borderRight,
  );
  cell.borders = borders;
}

void _setSplitEdge(
  WmlTableCell cell,
  WmlCellEdge edge,
  List<WordTableBorderSection> sections,
  int start,
  int end,
) {
  var clipped = [
    for (final section in sections)
      if (section.start < end && section.end > start)
        (
          start: math.max(section.start, start) - start,
          end: math.min(section.end, end) - start,
          border: section.border,
        ),
  ];
  if (clipped.length == 1) {
    if (clipped.single.border case final border?) {
      final visible = border.style != 'nil' && border.style != 'none';
      if (edge == WmlCellEdge.top) {
        cell.borderTop = visible;
      } else {
        cell.borderBottom = visible;
      }
      cell.borders = {...cell.borders, edge: border};
    }
    clipped = [];
  }
  if (edge == WmlCellEdge.top) {
    cell.topBorderSections = clipped;
  } else {
    cell.bottomBorderSections = clipped;
  }
}

WmlTableCell _blankSplitCell(WmlTableCell source) =>
    WordTable.emptyCellLike(source)..blocks = [_blankSplitParagraph(source)];

WmlParagraph _blankSplitParagraph(WmlTableCell source) {
  final paragraph = source.blocks.whereType<WmlParagraph>().firstOrNull;
  final run = paragraph?.inlines
      .whereType<WmlRun>()
      .firstOrNull
      ?.properties
      .copy();
  if (run != null) {
    run
      ..sourcePropertiesXml = null
      ..hasEmptyFormattingRevision = false;
  }
  final props = paragraph?.properties;
  // Carry visual defaults without copying fields, bookmarks, revisions,
  // list numbering or other document identities into empty cells.
  return WmlParagraph(
    properties: props == null
        ? null
        : WmlParagraphProps(
            styleId: props.styleId,
            justification: props.justification,
            explicitJustification: props.explicitJustification,
            rightToLeft: props.rightToLeft,
            proofingLanguage: props.proofingLanguage,
          ),
    inlines: [WmlRun(properties: run)],
  );
}
