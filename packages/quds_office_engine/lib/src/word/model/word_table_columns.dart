part of 'word_table.dart';

bool _usesGridColumnEdits(WmlTable table) =>
    WordTable.hasRowOmissions(table) ||
    table.rows.any(
      (row) => row.cells.any(
        (cell) => cell.gridSpan > 1 || cell.vMerge != WmlVMerge.none,
      ),
    );

void _insertGridColumn(
  WmlTable table,
  int index, {
  required bool copyFollowingColumn,
}) {
  final columns = table.grid.length;
  final at = index.clamp(0, columns);
  final source = (copyFollowingColumn ? at : at - 1).clamp(0, columns - 1);
  table.grid.insert(at, table.grid[source]);
  for (final row in table.rows) {
    if (source < row.gridBefore) {
      row.gridBefore++;
      continue;
    }
    if (source >= columns - row.gridAfter) {
      row.gridAfter++;
      continue;
    }
    final cellIndex = WordTable.cellIndexAtGrid(row, source - row.gridBefore)!;
    final start = row.gridBefore + WordTable.gridStart(row, cellIndex);
    final cell = row.cells[cellIndex];
    if (at > start && at < start + cell.gridSpan) {
      int expand(int edge) => edge > source - start ? edge + 1 : edge;
      _changeCellSpan(cell, cell.gridSpan + 1, expand);
    } else {
      final inserted = WmlClone.cellOf(
        cell,
        blocks: [_blankSplitParagraph(cell)],
        copyControls: false,
      )..vMerge = WmlVMerge.none;
      final slot = source - start;
      int copyEdge(int edge) => edge <= slot ? 0 : 1;
      _changeCellSpan(inserted, 1, copyEdge);
      row.cells.insert(at <= start ? cellIndex : cellIndex + 1, inserted);
    }
  }
}

void _deleteGridColumns(WmlTable table, int from, int to) {
  final columns = table.grid.length;
  int overlap(int start, int end) =>
      math.max(0, math.min(to, end) - math.max(from, start));

  table.grid.removeRange(from, to);
  for (final row in table.rows) {
    final before = row.gridBefore;
    final after = row.gridAfter;
    var start = before;
    var cellIndex = 0;
    while (cellIndex < row.cells.length) {
      final cell = row.cells[cellIndex];
      final end = start + cell.gridSpan;
      final removed = overlap(start, end);
      if (removed == cell.gridSpan) {
        row.cells.removeAt(cellIndex);
      } else {
        if (removed > 0) {
          final cellStart = start;
          int shrink(int edge) => edge - overlap(cellStart, cellStart + edge);
          _changeCellSpan(cell, cell.gridSpan - removed, shrink);
        }
        cellIndex++;
      }
      start = end;
    }
    row
      ..gridBefore = before - overlap(0, before)
      ..gridAfter = after - overlap(columns - after, columns);
  }
}

void _changeCellSpan(WmlTableCell cell, int span, int Function(int) mapEdge) {
  List<WordTableBorderSection> remap(List<WordTableBorderSection> sections) => [
    for (final section in sections)
      if (mapEdge(section.start) < mapEdge(section.end))
        (
          start: mapEdge(section.start),
          end: mapEdge(section.end),
          border: section.border,
        ),
  ];

  final top = remap(cell.topBorderSections);
  final bottom = remap(cell.bottomBorderSections);
  cell
    ..gridSpan = span
    // Existing preferred widths describe the old span. The grid now governs
    // this cell, including when its columns are percentage-width weights.
    ..width = null
    ..sourceWidthXml = null
    ..sourceWidthPoints = null;

  for (final (edge, sections) in [
    (WmlCellEdge.top, top),
    (WmlCellEdge.bottom, bottom),
  ]) {
    final only = sections.singleOrNull;
    if (only != null && only.start == 0 && only.end == span) {
      _setSplitEdge(cell, edge, sections, 0, span);
    } else if (edge == WmlCellEdge.top) {
      cell.topBorderSections = sections;
    } else {
      cell.bottomBorderSections = sections;
    }
  }
}
