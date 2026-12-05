part of 'word_table.dart';

/// Inclusive rectangle in the table's logical grid.
typedef WordTableCellRange = ({WmlTable table, int r0, int g0, int r1, int g1});

/// Creates and matches editable table fragments without changing the source.
abstract final class WordTableClipboard {
  static WmlTable? copy(WordTableCellRange range) {
    final (table: table, :r0, :g0, :r1, :g1) = range;
    final columns = WordTable.columnCount(table, includeOmitted: true);
    if (r0 < 0 ||
        r1 < r0 ||
        r1 >= table.rows.length ||
        g0 < 0 ||
        g1 < g0 ||
        g1 >= columns ||
        g1 - g0 >= 64 ||
        !_validGrid(table)) {
      return null;
    }
    final rows = <WmlTableRow>[];
    var previous = <int, WmlTableCell>{};
    for (var index = 0; index <= r1; index++) {
      final row = table.rows[index];
      final owners = <int, WmlTableCell>{};
      final cells = <WmlTableCell>[];
      final nextContinuations = <int>{
        if (index < r1)
          for (final (column, cell) in WordTable._cellsOnGrid(
            table.rows[index + 1],
          ))
            if (cell.vMerge == WmlVMerge.cont) column,
      };
      for (final (column, cell) in WordTable._cellsOnGrid(row)) {
        final owner = cell.vMerge == WmlVMerge.cont ? previous[column]! : cell;
        if (cell.vMerge != WmlVMerge.none) owners[column] = owner;
        final start = math.max(g0, column);
        final end = math.min(g1 + 1, column + cell.gridSpan);
        if (index < r0 || start >= end) continue;

        // A selected continuation needs a local owner in the new table.
        final promoted = index == r0 && cell.vMerge == WmlVMerge.cont;
        final source = promoted ? owner : cell;
        final clone = WmlClone.cellOf(source);
        if (clone.vMerge == WmlVMerge.restart &&
            !nextContinuations.contains(column)) {
          clone.vMerge = WmlVMerge.none;
        }
        if (end - start != cell.gridSpan) {
          clone
            ..gridSpan = end - start
            ..width = null
            ..sourceWidthXml = null
            ..sourceWidthPoints = null;
          _setSplitEdge(
            clone,
            WmlCellEdge.top,
            source.topBorderSections,
            start - column,
            end - column,
          );
          _setSplitEdge(
            clone,
            WmlCellEdge.bottom,
            source.bottomBorderSections,
            start - column,
            end - column,
          );
        }
        cells.add(clone);
      }
      previous = owners;
      if (index < r0) continue;
      final width = g1 - g0 + 1;
      final clipped = cells.isEmpty
          ? WmlClone.rowOf(
              row,
              cells: [
                for (var column = 0; column < width; column++)
                  WordTable.emptyCell(),
              ],
            )
          : WmlClone.rowOf(row, cells: cells);
      clipped
        ..gridBefore = cells.isEmpty
            ? 0
            : (row.gridBefore - g0).clamp(0, width - 1)
        ..gridAfter = cells.isEmpty
            ? 0
            : (g1 + 1 - (columns - row.gridAfter)).clamp(0, width - 1);
      rows.add(clipped);
    }
    return WmlTable(
      grid: [
        for (var col = g0; col <= g1; col++)
          table.grid.elementAtOrNull(col) ?? 96,
      ],
      rows: rows,
      properties: table.properties.copy()..floating = false,
    );
  }

  /// Matches copied cells to destination slots. Missing source slots stay
  /// untouched. A paste may replace a complete merge with the same footprint.
  static List<({WmlTableCell source, WmlTableCell target})>? match(
    WmlTable source,
    WmlTable target,
    int row,
    int column,
  ) {
    final width = WordTable.columnCount(source, includeOmitted: true);
    if (row < 0 ||
        column < 0 ||
        row + source.rows.length > target.rows.length ||
        column + width > WordTable.columnCount(target, includeOmitted: true) ||
        !_validGrid(source) ||
        !_validGrid(target)) {
      return null;
    }
    final matches = <({WmlTableCell source, WmlTableCell target})>[];
    for (final (offset, sourceRow) in source.rows.indexed) {
      final targetRow = target.rows[row + offset];
      final targets = {
        for (final (slot, cell) in WordTable._cellsOnGrid(targetRow))
          slot: cell,
      };
      for (final (slot, cell) in WordTable._cellsOnGrid(sourceRow)) {
        final targetCell = targets[column + slot];
        if (targetCell == null ||
            targetCell.gridSpan != cell.gridSpan ||
            targetCell.vMerge != cell.vMerge) {
          return null;
        }
        matches.add((source: cell, target: targetCell));
      }
    }
    final end = row + source.rows.length;
    if (end < target.rows.length) {
      final last = {
        for (final (slot, cell) in WordTable._cellsOnGrid(source.rows.last))
          if (cell.vMerge != WmlVMerge.none) column + slot,
      };
      for (final (slot, cell) in WordTable._cellsOnGrid(target.rows[end])) {
        if (cell.vMerge == WmlVMerge.cont && last.contains(slot)) return null;
      }
    }
    return matches;
  }

  /// Displays the logical slots as rows of cells for system TSV.
  static List<List<String>> textRows(WmlTable table) {
    final width = WordTable.columnCount(table, includeOmitted: true);
    return [for (final row in table.rows) _rowText(row, width)];
  }

  static List<String> _rowText(WmlTableRow row, int width) {
    final fields = List.filled(width, '');
    for (final (column, cell) in WordTable._cellsOnGrid(row)) {
      if (cell.vMerge != WmlVMerge.cont) {
        fields[column] = WmlClone.plainTextOf(cell.blocks);
      }
    }
    return fields;
  }

  /// Makes ordinary paragraphs using the destination cell's visual defaults.
  static List<WmlBlock> plainContent(WmlTableCell destination, String text) => [
    for (final line
        in text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n'))
      _blankSplitParagraph(destination)
        ..inlines.whereType<WmlRun>().single.text = line,
  ];

  static bool _validGrid(WmlTable table) =>
      table.grid.every((width) => width.isFinite && width > 0) &&
      WordTable._supportsTableGrid(table, allowOmissions: true);
}
