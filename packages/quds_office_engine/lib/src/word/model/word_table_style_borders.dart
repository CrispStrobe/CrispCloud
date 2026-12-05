import 'wml_document.dart';
import 'word_table.dart';

typedef _StyleCell = ({int start, int end, Set<String> regions});

/// Projects active style regions onto the physical sides of native cells.
/// DOCX retains the authored style declarations. Layout and ODT export
/// consume this projection independently.
final class WordTableBorderCascade {
  WordTableBorderCascade(this.table);

  final WmlTable table;
  late final int _columns = WordTable.columnCount(table, includeOmitted: true);
  bool get active => table.properties.styleRegionBorders.isNotEmpty;

  late final _rows = [
    for (final (row, record) in table.rows.indexed) _row(row, record),
  ];
  final _resolved = <(int, int), Map<WmlCellEdge, WmlCellBorder>>{};

  List<_StyleCell> _row(int row, WmlTableRow record) {
    var start = WordTable.omittedBefore(record);
    final cells = <_StyleCell>[];
    for (final cell in record.cells) {
      final span = WordTable.spanOf(cell);
      final regions = WordTable.styleRegions(
        table,
        row,
        start,
        span,
        _columns,
      ).where(table.properties.styleRegionBorders.containsKey).toSet();
      cells.add((start: start, end: start + span, regions: regions));
      start += span;
    }
    return cells;
  }

  Set<String> _horizontalNeighbor(int row, int column, _StyleCell cell) {
    if (row < 0 || row >= _rows.length) return const {};
    final neighbors = _rows[row];
    if (column < neighbors.length) {
      final aligned = neighbors[column];
      if (aligned.start <= cell.start && aligned.end >= cell.end) {
        return aligned.regions;
      }
    }
    final lo = _firstOverlapping(neighbors, cell.start);
    if (lo == neighbors.length || neighbors[lo].start > cell.start) {
      return const {};
    }
    final first = neighbors[lo];
    if (first.end >= cell.end) return first.regions;
    var common = first.regions;
    for (var i = lo + 1; i < neighbors.length; i++) {
      final neighbor = neighbors[i];
      common = common.intersection(neighbor.regions);
      if (common.isEmpty || neighbor.end >= cell.end) return common;
    }
    return const {};
  }

  static int _firstOverlapping(List<_StyleCell> neighbors, int start) {
    var lo = 0;
    var hi = neighbors.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (neighbors[mid].end <= start) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  WmlCellBorder? _border(
    Set<String> current,
    Set<String> adjacent,
    String outer,
    String inner,
  ) {
    ({String style, String? color, double? width})? result;
    for (final region in current) {
      final declarations = table.properties.styleRegionBorders[region]!;
      result =
          declarations[adjacent.contains(region) ? inner : outer] ?? result;
    }
    return result == null
        ? null
        : WmlCellBorder(
            style: result.style,
            color: result.color,
            width: result.width,
          );
  }

  /// Overrides for a spanning horizontal edge, in logical grid coordinates.
  /// Uniform edges continue to use [at], including when serialized to ODT.
  List<WordTableBorderSection> horizontalSections(
    int row,
    int column, {
    required bool top,
  }) {
    if (!active) return const [];
    final cell = table.rows[row].cells[column];
    if (WordTable.spanOf(cell) < 2) return const [];
    final edge = top ? WmlCellEdge.top : WmlCellEdge.bottom;
    final direct = top ? cell.borderTop : cell.borderBottom;
    if (direct != null && cell.borders[edge]?.style != 'none') return const [];
    final current = _rows[row][column];
    if (current.regions.isEmpty) return const [];
    final adjacentRow = row + (top ? -1 : 1);
    if (adjacentRow < 0 || adjacentRow >= _rows.length) return const [];
    final neighbors = _rows[adjacentRow];
    final first = _firstOverlapping(neighbors, current.start);
    if (first == neighbors.length) return const [];
    final adjacent = neighbors[first];
    if (adjacent.start >= current.end ||
        (adjacent.start <= current.start && adjacent.end >= current.end)) {
      return const [];
    }
    final outer = top ? 'top' : 'bottom';
    final parts = <WordTableBorderSection>[];
    bool same(WmlCellBorder? a, WmlCellBorder? b) =>
        (a?.style, a?.color, a?.width) == (b?.style, b?.color, b?.width);

    void add(int start, int end, Set<String> regions) {
      if (start >= end) return;
      final border = _border(current.regions, regions, outer, 'insideH');
      if (parts.isNotEmpty && same(parts.last.border, border)) {
        start = parts.removeLast().start;
      }
      parts.add((start: start, end: end, border: border));
    }

    var cursor = current.start;
    for (var i = first; i < neighbors.length && cursor < current.end; i++) {
      final neighbor = neighbors[i];
      if (neighbor.start >= current.end) break;
      add(cursor, neighbor.start, const {});
      final start = neighbor.start > cursor ? neighbor.start : cursor;
      final end = neighbor.end < current.end ? neighbor.end : current.end;
      add(start, end, neighbor.regions);
      cursor = end;
    }
    add(cursor, current.end, const {});
    if (parts.length == 1 && same(parts.single.border, at(row, column)[edge])) {
      return const [];
    }
    return [
      for (final part in parts)
        (
          start: part.start - current.start,
          end: part.end - current.start,
          border: part.border,
        ),
    ];
  }

  Map<WmlCellEdge, WmlCellBorder> at(int row, int column) {
    if (!active) return const {};
    return _resolved.putIfAbsent((row, column), () {
      final rowCells = _rows[row];
      final current = rowCells[column];
      if (current.regions.isEmpty) return const {};
      final cell = table.rows[row].cells[column];
      final rtl = table.properties.rightToLeft;
      Set<String> beside(int index) => index < 0 || index >= rowCells.length
          ? const {}
          : rowCells[index].regions;
      final results = <WmlCellEdge, WmlCellBorder>{};
      for (final (edge, flag, adjacent, outer, inner) in [
        (
          WmlCellEdge.top,
          cell.borderTop,
          _horizontalNeighbor(row - 1, column, current),
          'top',
          'insideH',
        ),
        (
          WmlCellEdge.bottom,
          cell.borderBottom,
          _horizontalNeighbor(row + 1, column, current),
          'bottom',
          'insideH',
        ),
        (
          WmlCellEdge.left,
          cell.borderLeft,
          beside(column + (rtl ? 1 : -1)),
          rtl ? 'end' : 'start',
          'insideV',
        ),
        (
          WmlCellEdge.right,
          cell.borderRight,
          beside(column + (rtl ? -1 : 1)),
          rtl ? 'start' : 'end',
          'insideV',
        ),
      ]) {
        if (flag != null && cell.borders[edge]?.style != 'none') continue;
        if (_border(current.regions, adjacent, outer, inner)
            case final border?) {
          results[edge] = border;
        }
      }
      return results;
    });
  }

  /// Retains direct opening edges while re-evaluating the style on each
  /// continuation. Leaving a conditional region restores the table default.
  Map<WmlCellEdge, WmlCellBorder> continuationAt(
    int row,
    int column, {
    required int originRow,
    required int originColumn,
    required bool terminal,
  }) {
    if (!active) return const {};
    final origin = table.rows[originRow].cells[originColumn];
    final cell = table.rows[row].cells[column];
    final opening = at(originRow, originColumn);
    final current = at(row, column);
    final results = <WmlCellEdge, WmlCellBorder>{};
    for (final (edge, originFlag, direct) in [
      (WmlCellEdge.left, origin.borderLeft, cell.borderLeft),
      (WmlCellEdge.right, origin.borderRight, cell.borderRight),
      if (terminal)
        (WmlCellEdge.bottom, origin.borderBottom, cell.borderBottom),
    ]) {
      if (originFlag != null && origin.borders[edge]?.style != 'none') continue;
      if (current[edge] case final border?) {
        results[edge] = border;
      } else if (direct == null && opening.containsKey(edge)) {
        results[edge] = WmlCellBorder(
          style: table.properties.borders
              ? table.properties.borderStyle
              : 'none',
        );
      }
    }
    return results;
  }

  static bool? visible(WmlCellBorder? styleBorder) => styleBorder == null
      ? null
      : styleBorder.style != 'none' && styleBorder.style != 'nil';
}
