import '../model/sml_workbook.dart';
import 'formula_ast.dart';

/// Stages formula spill values while recalculation reads the original caches.
class FormulaSpillPlacement {
  FormulaSpillPlacement(this.sheet);
  final SmlWorksheet sheet;
  final _staged = <(int, int), Object?>{};
  final _ranges = <(int, int), SmlRange?>{};
  final _blockedSizes = <(int, int), ({int columns, int rows})>{};

  bool hasValue(SmlCellRef ref) => _staged.containsKey((ref.col, ref.row));

  Object? valueAt(SmlCellRef ref) => _staged[(ref.col, ref.row)];

  bool evaluated(SmlCellRef ref) => _ranges.containsKey((ref.col, ref.row));

  bool hasSpill(SmlCellRef ref) => _ranges[(ref.col, ref.row)] != null;

  /// Reserves an unobstructed spill and returns the cell's typed scalar.
  Object? stage(SmlCellRef origin, Object? result) {
    final key = (origin.col, origin.row);
    _ranges[key] = null;
    if (result is! FormulaSpill) return result;
    final rows = result.rows;
    if (rows.isEmpty || rows.first.isEmpty) {
      return const FormulaErrorValue('#CALC!');
    }
    final end = SmlCellRef(
      origin.col + rows.first.length - 1,
      origin.row + rows.length - 1,
    );
    final range = SmlRange(origin, end);
    FormulaErrorValue blocked() {
      _blockedSizes[key] = (columns: rows.first.length, rows: rows.length);
      return const FormulaErrorValue('#SPILL!');
    }

    if (end.col >= SmlWorksheet.excelColumnCount ||
        end.row >= SmlWorksheet.excelRowCount) {
      return blocked();
    }
    final rectangle = SmlMerge(
      c0: origin.col,
      r0: origin.row,
      c1: end.col,
      r1: end.row,
    );
    if (sheet.merges.any(rectangle.overlaps) ||
        sheet.tables.any((table) => table.range.containsRef(origin))) {
      return blocked();
    }
    for (final ref in range.cells.skip(1)) {
      final target = sheet.cellOrNull(ref);
      if (hasValue(ref) || target?.formula?.isNotEmpty == true) {
        return blocked();
      }
      if (target?.value != null && !_sameRef(target?.spillAnchor, origin)) {
        final formerOwner = target?.spillAnchor;
        if (formerOwner == null || !evaluated(formerOwner)) return blocked();
      }
    }
    _ranges[key] = range;
    for (final ref in range.cells.skip(1)) {
      _staged[(ref.col, ref.row)] =
          rows[ref.row - origin.row][ref.col - origin.col];
    }
    return rows.first.first;
  }

  /// Replaces a prior spill while leaving any edited cells and their styles.
  void writeChildren(SmlCell anchor) {
    final origin = anchor.ref;
    final range = _ranges[(origin.col, origin.row)];
    final oldRange = anchor.spillRange;
    if (oldRange != null) {
      for (final ref in oldRange.cells.skip(1)) {
        if (range?.containsRef(ref) == true) continue;
        final child = sheet.cellOrNull(ref);
        if (_sameRef(child?.spillAnchor, origin) &&
            child?.formula?.isNotEmpty != true) {
          child!
            ..value = null
            ..type = SmlCellType.number;
        }
      }
    }
    anchor.spillRange = range;
    anchor.blockedSpillSize = _blockedSizes[(origin.col, origin.row)];
    if (range == null) return;
    for (final ref in range.cells.skip(1)) {
      final target = sheet.cell(ref);
      final value = valueAt(ref);
      target.value = FormulaErrorValue.unwrap(value);
      target.type = switch (value) {
        FormulaErrorValue() => SmlCellType.error,
        bool() => SmlCellType.boolean,
        num() => SmlCellType.number,
        _ => SmlCellType.string,
      };
      target.spillAnchor = origin;
    }
  }

  static bool _sameRef(SmlCellRef? first, SmlCellRef second) =>
      first?.col == second.col && first?.row == second.row;
}
