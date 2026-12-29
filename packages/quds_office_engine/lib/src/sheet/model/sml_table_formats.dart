import '../styles/sml_styles.dart';
import 'sml_analysis.dart';
import 'sml_workbook.dart';

/// How the style of a table or pivot table colors its cells.
typedef SmlRangeLook = ({
  SmlRange range,
  ({String fill, String text, bool bold}) Function(int col, int row) cell,
  ({String top, String bottom}) Function(int col, int row) lines,
});

/// How the styles of its tables and pivot tables color the cells of a sheet.
/// What a cell has itself comes first.
class SmlTableFormats {
  SmlTableFormats(SmlWorksheet sheet, SmlStyleSheet? styles)
    : _looks = [
        for (final table in sheet.tables)
          if (table.look(styles?.themeColors ?? const []) case final look?)
            _tableLook(table, look),
        for (final pivot in sheet.pivots)
          ?pivot.look(styles?.themeColors ?? const []),
      ];

  final List<SmlRangeLook> _looks;

  static SmlRangeLook _tableLook(SmlTable table, SmlTableLook look) {
    final range = table.range;
    return (
      range: range,
      cell: (col, row) => table.cellLook(look, col, row)!,
      lines: (col, row) => (
        top: row == range.minRow ? look.edge : '',
        bottom:
            row == range.maxRow ||
                table.headerRow && row == range.minRow ||
                table.totalsRow && row == range.maxRow - 1
            ? look.edge
            : look.line,
      ),
    );
  }

  bool get isEmpty => _looks.isEmpty;

  /// Whether the cell is in a table with a look.
  bool contains(int col, int row) => _at(col, row) != null;

  SmlRangeLook? _at(int col, int row) {
    for (final look in _looks) {
      if (look.range.contains(col, row)) return look;
    }
    return null;
  }

  /// The `RRGGBB` behind a cell without a color of its own, or empty.
  String fillAt(int col, int row) => _at(col, row)?.cell(col, row).fill ?? '';

  /// The color and weight of the text of [cell], or null if the table changes
  /// nothing about it.
  ({String color, bool bold})? textOf(SmlCell cell) {
    final (col, row) = (cell.ref.col, cell.ref.row);
    final format = _at(col, row)?.cell(col, row);
    if (format == null) return null;
    final own = cell.fontRgb.toUpperCase();
    // Files give the color of plain text to cells that have none.
    final plain =
        own.isEmpty || own == '000000' && !cell.hasExplicitFontColorEdit;
    final color = plain ? format.text : '';
    if (color.isEmpty && !format.bold) return null;
    return (color: color, bold: format.bold || cell.fontBold);
  }

  /// The colors of the lines above and below a cell, or empty for none.
  ({String top, String bottom}) linesAt(int col, int row) =>
      _at(col, row)?.lines(col, row) ?? (top: '', bottom: '');
}
