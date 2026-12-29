import 'dart:math' as math;

import '../../odf/odf_shape_writer.dart';
import '../model/sml_workbook.dart';
import '../serial/sheet_shapes.dart';

/// Writes the text boxes, arrows and other shapes of sheets into ODS files.
class OdsShapeWriter extends OdfShapeWriter {
  OdsShapeWriter({required super.font, required super.addMedia});

  final _cells = <SmlWorksheet, Map<(int, int), List<String>>>{};
  final _floating = <SmlWorksheet, List<String>>{};

  /// The cells of [sheet] that shapes begin in.
  Iterable<(int, int)> cells(SmlWorksheet sheet) =>
      _cells[sheet]?.keys ?? const [];

  /// The shapes in a cell, and those on the sheet itself.
  List<String> inCell(SmlWorksheet sheet, int col, int row) =>
      _cells[sheet]?[(col, row)] ?? const [];
  List<String> on(SmlWorksheet sheet) => _floating[sheet] ?? const [];

  /// The place of each of the drawings of a sheet among the [shapes] on it.
  static int orderOfDrawing(List<SheetShape> shapes, int drawing) =>
      drawing + shapes.where((shape) => shape.below <= drawing).length;

  /// Adds the shapes of [sheet].
  void add(SmlWorksheet sheet, List<SheetShape> shapes) {
    for (final (index, shape) in shapes.indexed) {
      final place = shape.placeOn(sheet);
      if (place == null) continue;
      final order = index + shape.below;
      if (shape.moves == SheetShapeMoves.none) {
        _floating
            .putIfAbsent(sheet, () => [])
            .add(_write(sheet, shape, place, (place.left, place.top), order));
      } else {
        final (col, row) = switch (shape) {
          SheetShape(within: null, :final start?) => (start.col, start.row),
          _ => (
            sheet.columnAt(math.max(0, place.left)),
            sheet.rowAt(math.max(0, place.top)),
          ),
        };
        _cells
            .putIfAbsent(sheet, () => {})
            .putIfAbsent((col, row), () => [])
            .add(
              _write(sheet, shape, place, (
                place.left - sheet.columnLeft(col),
                place.top - sheet.rowTop(row),
              ), order),
            );
      }
    }
  }

  String _write(
    SmlWorksheet sheet,
    SheetShape placed,
    ({double left, double top, double width, double height}) place,
    (double, double) at,
    int order,
  ) => write(
    placed.shape,
    left: at.$1,
    top: at.$2,
    width: place.width,
    height: place.height,
    prints: placed.prints,
    attributes: {
      // For one that is turned, the end would be read as something else.
      if (placed.moves == SheetShapeMoves.andSizes &&
          placed.end != null &&
          placed.shape.transform.rot % 21600000 == 0)
        ..._end(sheet, placed),
      'draw:z-index': '$order',
    },
  );

  static Map<String, String> _end(SmlWorksheet sheet, SheetShape placed) {
    final (:end, start: _) = placed.markersOn(sheet);
    return {
      'table:end-cell-address':
          '${_sheetName(sheet)}.${SmlCellRef(end.col, end.row).a1}',
      'table:end-x': OdfShapeWriter.inches(end.colEmu / 9525),
      'table:end-y': OdfShapeWriter.inches(end.rowEmu / 9525),
    };
  }

  static String _sheetName(SmlWorksheet sheet) =>
      RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(sheet.name)
      ? sheet.name
      : "'${sheet.name.replaceAll("'", "''")}'";
}
