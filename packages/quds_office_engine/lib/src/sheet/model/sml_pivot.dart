import 'dart:math' as math;

import '../../office/office_collation.dart';
import '../styles/sml_styles.dart';
import 'sml_table_formats.dart';
import 'sml_workbook.dart';

/// What a pivot table does with the values that it takes together.
enum SmlPivotFunction {
  sum,

  /// Counts everything that is not empty.
  count,
  average,
  max,
  min,
  product,

  /// Counts numbers only.
  countNums,
}

/// Why a pivot table cannot be calculated.
enum SmlPivotProblem {
  /// Its source is gone or has no rows.
  source,

  /// There is something else in the cells that it needs.
  room,

  /// It was made by another program with more than this one knows.
  unknown,
}

/// One of the values that the rows or columns of a pivot table stand for.
/// [value] is null for empty cells of the source.
typedef SmlPivotItem = ({Object? value, int style});

/// What a pivot table has in its cells, from its first header on.
typedef SmlPivotResult = ({
  List<SmlPivotItem> rows,
  List<SmlPivotItem> columns,
  List<List<Object?>> cells,
});

/// What a pivot table reads and where its values go.
typedef _Place = ({
  SmlWorksheet tab,
  SmlRange cells,
  SmlPivotResult result,
  SmlRange next,
});

/// Summarizes the rows of a range or table: one row for each value of a field,
/// and one column for each value of another if there is a [columnField].
class SmlPivotTable {
  SmlPivotTable({
    required this.source,
    required this.rowField,
    required this.dataField,
    this.columnField,
    this.function = SmlPivotFunction.sum,
    this.name = 'Pivot',
    this.dataName,
    this.totalLabel,
    this.blankLabel,
    this.rowTotals = true,
    this.columnTotals = true,
    this.range,
    this.sourceSheetName,
    this.sourceName,
    this.styleName = defaultStyle,
    this.canRefresh = true,
    this.sourcePartUri,
    this.cachePartUri,
  });

  static const defaultStyle = 'PivotStyleLight16';
  static const defaultName = 'PivotTable';

  /// Imported pivot/cache owners and source worksheet name.
  String? sourcePartUri;
  String? cachePartUri;
  String? sourceSheetName;

  /// The table or the name that has the source in place of [source], which is
  /// then only the last known place.
  String? sourceName;

  /// Source range including a header row.
  SmlRange source;

  /// The columns inside [source], from 0 on, whose values are the rows and the
  /// columns, and the one that is summed up.
  int rowField;
  int? columnField;
  int dataField;
  SmlPivotFunction function;
  String name;

  /// The heading of the values, if it is not to be `Sum of ` and their column.
  String? dataName;

  /// What the last row and column are called if it is not `Grand Total`.
  String? totalLabel;

  /// What empty cells of the source are called if it is not `(blank)`.
  String? blankLabel;

  /// Whether there is a column with the totals of the rows.
  bool rowTotals;

  /// Whether there is a row with the totals of the columns.
  bool columnTotals;

  /// The cells of the pivot table on its own sheet, or null if it has none yet.
  SmlRange? range;
  String? styleName;

  /// False for those from other programs that do more than this class knows.
  final bool canRefresh;

  /// Whether the file has to be told more than names and the source.
  bool isChanged = false;

  static final _error = RegExp(r'^#(?:N/A|[A-Z/0]+[!?]|SPILL!|CALC!)$');
  static final _styles = RegExp(r'^PivotStyle(Light|Medium|Dark)(\d+)$');

  /// Whether [value] is an error such as `#N/A`.
  static bool isError(String value) => _error.hasMatch(value);

  SmlPivotTable copy() => SmlPivotTable(
    source: source,
    rowField: rowField,
    dataField: dataField,
    canRefresh: canRefresh,
  )..assign(this);

  /// Takes all properties of [other], which has the same [canRefresh].
  void assign(SmlPivotTable other) {
    source = other.source;
    rowField = other.rowField;
    columnField = other.columnField;
    dataField = other.dataField;
    function = other.function;
    name = other.name;
    dataName = other.dataName;
    totalLabel = other.totalLabel;
    blankLabel = other.blankLabel;
    rowTotals = other.rowTotals;
    columnTotals = other.columnTotals;
    range = other.range;
    sourceSheetName = other.sourceSheetName;
    sourceName = other.sourceName;
    styleName = other.styleName;
    sourcePartUri = other.sourcePartUri;
    cachePartUri = other.cachePartUri;
    isChanged = other.isChanged;
  }

  /// The rows above the first value.
  int get headerRows => columnField == null ? 1 : 2;

  /// A name that no pivot table of [book] has.
  static String newName(SmlWorkbook book, [String base = defaultName]) {
    final taken = {
      for (final sheet in book.sheets)
        for (final pivot in sheet.pivots) pivot.name.toLowerCase(),
    };
    var number = 1;
    while (taken.contains('$base$number'.toLowerCase())) {
      number++;
    }
    return '$base$number';
  }

  /// The sheet and the cells with the source, or null if they are gone. [sheet]
  /// is the one with the pivot table.
  (SmlWorksheet, SmlRange)? sourceIn(SmlWorkbook book, SmlWorksheet sheet) {
    final wanted = sourceName?.toLowerCase();
    if (wanted != null) {
      for (final tab in book.sheets) {
        for (final table in tab.tables) {
          if (table.name.toLowerCase() == wanted) {
            return (tab, table.filterRange);
          }
        }
      }
      for (final named in book.namedRanges) {
        if (named.name.toLowerCase() != wanted) continue;
        for (final tab in book.sheets) {
          if (tab.name == named.sheetName) return (tab, named.range);
        }
      }
      return null;
    }
    final name = sourceSheetName?.toLowerCase();
    for (final tab in book.sheets) {
      if (name == null
          ? identical(tab, sheet)
          : tab.name.toLowerCase() == name) {
        return (tab, source);
      }
    }
    return null;
  }

  /// Calculates the pivot table from [cells] of [sheet].
  SmlPivotResult calculate(SmlWorksheet sheet, SmlRange cells) {
    SmlCell? at(int field, int row) =>
        sheet.cellOrNull(SmlCellRef(cells.minCol + field, row));
    Object? valueAt(int field, int row) {
      final value = at(field, row)?.value;
      return value is String && value.isEmpty ? null : value;
    }

    final rows = <Object?, SmlPivotItem>{};
    final columns = <Object?, SmlPivotItem>{};
    final parts = <(Object?, Object?), _Values>{};
    // Like in other programs, small and capital letters are the same.
    Object? keyOf(Object? value) =>
        value is String ? value.toLowerCase() : value;
    for (var row = cells.minRow + 1; row <= cells.maxRow; row++) {
      final cell = at(rowField, row);
      final value = valueAt(dataField, row);
      final label = valueAt(rowField, row);
      final other = switch (columnField) {
        final field? => valueAt(field, row),
        null => null,
      };
      // Rows without anything are below the source.
      if (label == null && value == null && other == null) continue;
      final key = keyOf(label);
      final otherKey = keyOf(other);
      rows.putIfAbsent(key, () => (value: label, style: cell?.styleIndex ?? 0));
      if (columnField case final field?) {
        columns.putIfAbsent(
          otherKey,
          () => (value: other, style: at(field, row)?.styleIndex ?? 0),
        );
      }
      for (final place in {
        (key, otherKey),
        (key, _total),
        (_total, otherKey),
        (_total, _total),
      }) {
        parts.putIfAbsent(place, _Values.new).add(value);
      }
    }
    final rowKeys = _sorted(rows);
    final columnKeys = _sorted(columns);
    String heading(int field) {
      final text = at(field, cells.minRow)?.asString ?? '';
      return text.isEmpty ? 'Column ${field + 1}' : text;
    }

    final title = dataName ?? '${_verb()} of ${heading(dataField)}';
    final total = totalLabel ?? 'Grand Total';
    Object? shown(SmlPivotItem item) => item.value ?? blankLabel ?? '(blank)';
    List<Object?> valuesOf(Object? key) => [
      if (columnField == null)
        parts[(key, _total)]?.result(function)
      else ...[
        for (final column in columnKeys) parts[(key, column)]?.result(function),
        if (rowTotals) parts[(key, _total)]?.result(function),
      ],
    ];
    return (
      rows: [for (final key in rowKeys) rows[key]!],
      columns: [for (final key in columnKeys) columns[key]!],
      cells: [
        if (columnField case final field?) ...[
          [
            title,
            heading(field),
            for (var i = 1; i < columnKeys.length + (rowTotals ? 1 : 0); i++)
              null,
          ],
          [
            heading(rowField),
            for (final key in columnKeys) shown(columns[key]!),
            if (rowTotals) total,
          ],
        ] else
          [heading(rowField), title],
        for (final key in rowKeys) [shown(rows[key]!), ...valuesOf(key)],
        if (columnTotals) [total, ...valuesOf(_total)],
      ],
    );
  }

  static const _total = #total;

  String _verb() => switch (function) {
    SmlPivotFunction.sum => 'Sum',
    SmlPivotFunction.count || SmlPivotFunction.countNums => 'Count',
    SmlPivotFunction.average => 'Average',
    SmlPivotFunction.max => 'Max',
    SmlPivotFunction.min => 'Min',
    SmlPivotFunction.product => 'Product',
  };

  /// Numbers, then texts, then logical values, and empty cells at the end.
  static List<Object?> _sorted(Map<Object?, SmlPivotItem> items) {
    int kind(Object? value) => switch (value) {
      num() => 0,
      String() => _error.hasMatch(value) ? 3 : 1,
      bool() => 2,
      _ => 4,
    };
    return items.keys.toList()..sort((a, b) {
      final (first, second) = (items[a]!.value, items[b]!.value);
      final order = kind(first).compareTo(kind(second));
      if (order != 0) return order;
      return switch ((first, second)) {
        (final num a, final num b) => a.compareTo(b),
        (final String a, final String b) => compareOfficeText(a, b),
        (final bool a, final bool b) => a == b ? 0 : (a ? 1 : -1),
        _ => 0,
      };
    });
  }

  /// The headers and values of the pivot table for a source on [sheet].
  List<List<Object?>> evaluate(SmlWorksheet sheet) =>
      calculate(sheet, source).cells;

  /// Writes the values, starting at [origin], for a source on [sheet].
  void materialize(SmlWorksheet sheet, SmlCellRef origin) =>
      _write(sheet, origin, calculate(sheet, source), sheet, source, null);

  /// Calculates the values again and puts them on [sheet], which has the pivot
  /// table, from [at] on or where they were. False, and nothing is changed, if
  /// there is a [problem].
  bool refresh(SmlWorkbook book, SmlWorksheet sheet, {SmlCellRef? at}) {
    final (_, place) = _place(book, sheet, at);
    if (place == null) return false;
    final (:tab, :cells, :result, :next) = place;
    final before = range;
    if (before != null) {
      _clear(sheet, before, next);
      if (before.start.a1 == next.start.a1) {
        _keepHeadings(sheet, before, result);
      }
    }
    _write(sheet, next.start, result, tab, cells, book.styles);
    range = next;
    source = cells;
    isChanged = true;
    return true;
  }

  /// Why the values cannot be calculated and put on [sheet], or null.
  SmlPivotProblem? problem(
    SmlWorkbook book,
    SmlWorksheet sheet, {
    SmlCellRef? at,
  }) => _place(book, sheet, at).$1;

  /// The source, the values and the cells for them, or what is wrong.
  (SmlPivotProblem?, _Place?) _place(
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlCellRef? at,
  ) {
    if (!canRefresh) return (SmlPivotProblem.unknown, null);
    final before = range;
    final origin = at ?? before?.start;
    final found = sourceIn(book, sheet);
    if (found == null || origin == null) return (SmlPivotProblem.source, null);
    final (tab, cells) = found;
    final width = cells.maxCol - cells.minCol + 1;
    if (cells.maxRow <= cells.minRow ||
        [rowField, ?columnField, dataField].any((field) => field >= width)) {
      return (SmlPivotProblem.source, null);
    }
    final result = calculate(tab, cells);
    final next = SmlRange(
      origin,
      SmlCellRef(
        origin.col + result.cells.first.length - 1,
        origin.row + result.cells.length - 1,
      ),
    );
    if (next.maxCol >= SmlWorksheet.excelColumnCount ||
        next.maxRow >= SmlWorksheet.excelRowCount ||
        identical(tab, sheet) && _overlap(next, cells) ||
        sheet.merges.any(
          (merge) => _overlap(
            next,
            SmlRange(
              SmlCellRef(merge.c0, merge.r0),
              SmlCellRef(merge.c1, merge.r1),
            ),
          ),
        ) ||
        sheet.tables.any((table) => _overlap(next, table.range)) ||
        sheet.pivots.any(
          (other) =>
              !identical(other, this) &&
              other.range != null &&
              other.range!.start.a1 != before?.start.a1 &&
              _overlap(next, other.range!),
        ) ||
        next.cells.any(
          (ref) =>
              !(before?.containsRef(ref) ?? false) &&
              (sheet.cellOrNull(ref)?.hasContent ?? false),
        )) {
      return (SmlPivotProblem.room, null);
    }
    return (null, (tab: tab, cells: cells, result: result, next: next));
  }

  /// Takes what the totals are called from their cells on [sheet] if a file does
  /// not say it. The language is that of the program that made the file.
  void readCaptions(SmlWorksheet sheet) {
    final cells = range;
    if (cells == null || totalLabel != null) return;
    final text = columnTotals
        ? sheet.cellOrNull(SmlCellRef(cells.minCol, cells.maxRow))?.value
        : columnField != null && rowTotals
        ? sheet.cellOrNull(SmlCellRef(cells.maxCol, cells.minRow + 1))?.value
        : null;
    if (text is String && text.isNotEmpty) totalLabel = text;
  }

  /// Takes the values off [sheet].
  void clear(SmlWorksheet sheet) {
    if (range case final cells?) _clear(sheet, cells, null);
    range = null;
  }

  static bool _overlap(SmlRange a, SmlRange b) =>
      a.minRow <= b.maxRow &&
      a.maxRow >= b.minRow &&
      a.minCol <= b.maxCol &&
      a.maxCol >= b.minCol;

  static void _clear(SmlWorksheet sheet, SmlRange cells, SmlRange? next) {
    for (final ref in cells.cells) {
      final cell = sheet.cellOrNull(ref);
      if (cell == null || (next?.containsRef(ref) ?? false)) continue;
      cell
        ..formula = null
        ..value = null
        ..type = SmlCellType.string
        ..styleIndex = 0;
    }
  }

  /// Other programs write "Row Labels" in their language where this one has the
  /// name of the field.
  void _keepHeadings(
    SmlWorksheet sheet,
    SmlRange before,
    SmlPivotResult result,
  ) {
    if (sourcePartUri == null || isChanged) return;
    void keep(int col, int row) {
      final text = sheet
          .cellOrNull(SmlCellRef(before.minCol + col, before.minRow + row))
          ?.asString;
      if (text != null && text.isNotEmpty) result.cells[row][col] = text;
    }

    keep(0, 0);
    keep(1, 0);
    if (columnField != null) keep(0, 1);
  }

  void _write(
    SmlWorksheet sheet,
    SmlCellRef origin,
    SmlPivotResult result,
    SmlWorksheet tab,
    SmlRange cells,
    SmlStyleSheet? styles,
  ) {
    var valueStyle = 0;
    if (function != SmlPivotFunction.count &&
        function != SmlPivotFunction.countNums) {
      for (var row = cells.minRow + 1; row <= cells.maxRow; row++) {
        final cell = tab.cellOrNull(SmlCellRef(cells.minCol + dataField, row));
        if (cell?.value is num) {
          valueStyle = cell!.styleIndex;
          break;
        }
      }
    }
    int? sourceStyle(int row, int col) {
      final item = row - headerRows;
      if (row == headerRows - 1 && columnField != null) {
        return col > 0 && col <= result.columns.length
            ? result.columns[col - 1].style
            : null;
      }
      if (item < 0) return null;
      if (col > 0) return valueStyle;
      return item < result.rows.length ? result.rows[item].style : null;
    }

    for (final (r, values) in result.cells.indexed) {
      for (final (c, value) in values.indexed) {
        final cell = sheet.cell(SmlCellRef(origin.col + c, origin.row + r))
          ..formula = null
          ..value = value
          ..type = switch (value) {
            num() => SmlCellType.number,
            bool() => SmlCellType.boolean,
            final String text when _error.hasMatch(text) => SmlCellType.error,
            _ => SmlCellType.string,
          };
        final from = sourceStyle(r, c);
        if (styles == null || from == null) continue;
        final format = styles.numberFormatCodeAt(from);
        if (styles.numberFormatCodeAt(cell.styleIndex) != format) {
          cell.styleIndex = styles.xfFor(
            baseStyleIndex: cell.styleIndex,
            align: cell.horizontalAlign,
            fillRgb: cell.fillRgb,
            fontRgb: cell.fontRgb,
            bold: cell.fontBold,
            size: cell.fontSize,
            fontFamily: cell.fontFamily,
            numFmtCode: format,
          );
        }
      }
    }
  }

  /// The colors of [styleName] with those of the file's theme, without the
  /// finer lines of some styles.
  SmlRangeLook? look(List<String> themeColors) {
    final cells = range;
    final match = _styles.firstMatch(styleName ?? '');
    if (cells == null || match == null) return null;
    final number = int.parse(match[2]!);
    final accent = (number - 1) % 7;
    String color(double white) => accent == 0
        ? (white == 0 ? '000000' : 'D9D9D9')
        : SmlStyleSheet.resolveColor(
            theme: '${3 + accent}',
            tint: white == 0 ? null : '$white',
            themeColors: themeColors.isEmpty
                ? SmlStyleSheet().themeColors
                : themeColors,
          ).toUpperCase();
    final solid = match[1] != 'Light';
    final header = solid
        ? color(0)
        : number > 14
        ? color(0.8)
        : '';
    final total = solid || number <= 14 ? '' : header;
    final line = color(0);
    final lastHeader = cells.minRow + headerRows - 1;
    final totalRow = columnTotals ? cells.maxRow : -1;
    return (
      range: cells,
      cell: (col, row) => row <= lastHeader
          ? (fill: header, text: solid ? 'FFFFFF' : '', bold: true)
          : row == totalRow
          ? (fill: total, text: '', bold: true)
          : (fill: '', text: '', bold: false),
      lines: (col, row) => (
        top: row == totalRow || solid && row == cells.minRow ? line : '',
        bottom: row == lastHeader || solid && row == cells.maxRow ? line : '',
      ),
    );
  }
}

/// The values of one cell of a pivot table.
class _Values {
  var _sum = 0.0;
  var _product = 1.0;
  var _numbers = 0;
  var _count = 0;
  num? _max;
  num? _min;
  String? _error;

  void add(Object? value) {
    if (value == null) return;
    _count++;
    if (value is String && SmlPivotTable._error.hasMatch(value)) {
      _error ??= value;
    }
    if (value is! num) return;
    _numbers++;
    _sum += value;
    _product *= value;
    _max = _max == null ? value : math.max(_max!, value);
    _min = _min == null ? value : math.min(_min!, value);
  }

  /// Null if all of the values were empty.
  Object? result(SmlPivotFunction function) => switch (function) {
    _ when _count == 0 => null,
    SmlPivotFunction.count => _count,
    SmlPivotFunction.countNums => _numbers,
    _ when _error != null => _error!,
    SmlPivotFunction.sum => _tidy(_sum),
    SmlPivotFunction.average =>
      _numbers == 0 ? '#DIV/0!' : _tidy(_sum / _numbers),
    SmlPivotFunction.max => _max ?? 0,
    SmlPivotFunction.min => _min ?? 0,
    SmlPivotFunction.product => _numbers == 0 ? 0 : _tidy(_product),
  };

  /// Without the last binary digits, so that 0.1 and 0.2 are 0.3.
  static num _tidy(double value) {
    if (!value.isFinite) return value;
    final rounded = double.parse(value.toStringAsPrecision(15));
    return rounded == rounded.truncateToDouble() && rounded.abs() < 1e15
        ? rounded.toInt()
        : rounded;
  }
}
