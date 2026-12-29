import 'dart:math' as math;

import '../builders/office_markup.dart';
import '../sheet/formula/formula_eval.dart';
import '../sheet/model/sml_workbook.dart';
import '../sheet/serial/sheet_drawing_io.dart';
import '../sheet/styles/sml_styles.dart' show applyNumberFormat;
import 'office_visual.dart';

/// Builds chart points from a worksheet range, evaluating formulas.
abstract final class SheetChartData {
  /// The points that a chart has at most in its cells.
  static const maxPoints = 16384;

  /// The part of [range] that a chart can show. Whole columns end with what is
  /// in use, and all others stay as they are.
  static SmlRange usedPart(SmlWorksheet sheet, SmlRange range) {
    if (range.maxCol - range.minCol < maxPoints &&
        range.maxRow - range.minRow < maxPoints &&
        range.maxCol < SmlWorksheet.excelColumnCount - 1 &&
        range.maxRow < SmlWorksheet.excelRowCount - 1) {
      return range;
    }
    final used = sheet.usedExtent();
    int last(int first, int last, int used) =>
        math.min(math.min(last, math.max(first, used)), first + maxPoints - 1);
    return SmlRange(
      range.start,
      SmlCellRef(
        last(range.minCol, range.maxCol, used.col),
        last(range.minRow, range.maxRow, used.row),
      ),
    );
  }

  /// fromRange API.
  static List<ChartPoint> fromRange({
    required SmlWorkbook book,
    required SmlWorksheet sheet,
    required SmlCellRef from,
    required SmlCellRef to,
  }) {
    final range = usedPart(sheet, SmlRange(from, to));
    final (r0, r1) = (range.minRow, range.maxRow);
    final (c0, c1) = (range.minCol, range.maxCol);
    final List<ChartPoint> points = <ChartPoint>[];
    if (r0 == r1) {
      for (int c = c0; c <= c1; c++) {
        points.add(
          ChartPoint(
            label: _columnLabel(sheet, c, r0),
            value: _number(book, sheet, SmlCellRef(c, r0)) ?? 0,
            color:
                VisualPalette.fills[points.length % VisualPalette.fills.length],
          ),
        );
      }
    } else if (c0 == c1) {
      for (int r = r0; r <= r1; r++) {
        points.add(
          ChartPoint(
            label: _rowLabel(sheet, c0, r),
            value: _number(book, sheet, SmlCellRef(c0, r)) ?? 0,
            color:
                VisualPalette.fills[points.length % VisualPalette.fills.length],
          ),
        );
      }
    } else {
      for (int r = r0; r <= r1; r++) {
        String label = (sheet.cellOrNull(SmlCellRef(c0, r))?.asString ?? '');
        double? value;
        for (int c = c1; c >= c0; c--) {
          value = _number(book, sheet, SmlCellRef(c, r));
          if (value != null) {
            break;
          }
        }
        if (label.isEmpty) {
          label = SmlCellRef(c0, r).a1;
        }
        if (value == null && label.isEmpty) {
          continue;
        }
        points.add(
          ChartPoint(
            label: label,
            value: value ?? 0,
            color:
                VisualPalette.fills[points.length % VisualPalette.fills.length],
          ),
        );
      }
    }
    return points;
  }

  /// Points from a value range paired cell-by-cell with a category range,
  /// as a chart series' `c:val` / `c:cat` references describe them.
  static List<ChartPoint> fromSeries({
    required SmlWorkbook book,
    required SmlWorksheet sheet,
    required SmlRange values,
    required SmlRange labels,
  }) {
    final valueCells = usedPart(sheet, values).cells.toList();
    final labelCells = usedPart(sheet, labels).cells.toList();
    final List<ChartPoint> points = <ChartPoint>[];
    for (int i = 0; i < valueCells.length; i++) {
      final String label = i < labelCells.length
          ? _labelText(book, sheet, labelCells[i])
          : '';
      points.add(
        ChartPoint(
          label: label.isEmpty ? '${i + 1}' : label,
          value: _number(book, sheet, valueCells[i]) ?? 0,
          color:
              VisualPalette.fills[points.length % VisualPalette.fills.length],
        ),
      );
    }
    return points;
  }

  /// refreshDrawing API.
  static void refreshDrawing(
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlDrawing drawing,
  ) {
    double? valueAt(SmlWorksheet source, SmlCellRef ref) =>
        source.cellOrNull(ref) == null ? null : _number(book, source, ref);
    String labelAt(SmlWorksheet source, SmlCellRef ref, String? format) =>
        _labelText(book, source, ref, format: format);
    if (drawing.visual.importedBarChart != null) {
      SheetDrawingIo.refreshNativeBarSeries(
        book,
        sheet,
        drawing,
        valueAt,
        labelAt,
      );
    }
    SheetDrawingIo.refreshNativeRings(book, sheet, drawing, valueAt, labelAt);
    SheetDrawingIo.refreshNativeLineSeries(
      book,
      sheet,
      drawing,
      valueAt,
      labelAt,
    );
    final String? fromA1 = drawing.sourceFromA1;
    final String? toA1 = drawing.sourceToA1;
    if (fromA1 == null || toA1 == null || !drawing.visual.isChart) {
      return;
    }
    final String? sourceName = drawing.sourceSheetName;
    final SmlWorksheet? source = sourceName == null
        ? sheet
        : book.sheetByName(sourceName);
    if (source == null) {
      return;
    }
    final SmlCellRef from = SmlCellRef.parse(fromA1);
    final SmlCellRef to = SmlCellRef.parse(toA1);
    final String? labelsFrom = drawing.labelsFromA1;
    final String? labelsTo = drawing.labelsToA1;
    final List<ChartPoint> next = labelsFrom != null && labelsTo != null
        ? fromSeries(
            book: book,
            sheet: source,
            values: SmlRange(from, to),
            labels: SmlRange(
              SmlCellRef.parse(labelsFrom),
              SmlCellRef.parse(labelsTo),
            ),
          )
        : fromRange(book: book, sheet: source, from: from, to: to);
    if (next.isEmpty) {
      return;
    }
    final List<ChartPoint> previous = drawing.visual.points;
    final List<ChartPoint> merged = <ChartPoint>[
      for (int i = 0; i < next.length; i++)
        next[i].copyWith(
          color: i < previous.length ? previous[i].color : next[i].color,
        ),
    ];
    drawing.visual.points
      ..clear()
      ..addAll(merged);
    final imported = drawing.visual.importedLineChart;
    if (imported == null ||
        drawing.visual.importedBarChart != null ||
        imported.series.isEmpty ||
        (imported.nativeSeriesIndices.firstOrNull ?? 0) != 0 ||
        merged.length != imported.categories.length) {
      return;
    }
    final first = imported.series.first;
    drawing.visual.importedLineChart = imported.withSeries([
      ChartSeries(
        name: first.name,
        color: first.color,
        points: List.unmodifiable(
          first.points.map((point) {
            final value = merged[point.x!.toInt()].value;
            return value.isFinite ? point.copyWith(value: value) : point;
          }),
        ),
      ),
      ...imported.series.skip(1),
    ]);
  }

  /// The chart of [drawing] with the text of the cells that are its title.
  static OfficeVisual _titled(
    SmlWorkbook? book,
    SmlWorksheet sheet,
    SmlDrawing drawing,
  ) {
    final visual = drawing.visual;
    final link = visual.chart.linkedTitle;
    if (book == null || link == null || link.title != visual.title) {
      return visual;
    }
    final name = link.cells.sheet;
    final source = name == null ? sheet : book.sheetByName(name);
    if (source == null) return visual;
    final title = [
      for (final cell in usedPart(source, link.cells.range).cells)
        _labelText(book, source, cell),
    ].where((text) => text.isNotEmpty).join(' ');
    return title.isEmpty || title == visual.title
        ? visual
        : (visual.copy()..title = title);
  }

  /// The chart of [drawing] as it is seen: hidden and filtered rows and columns
  /// have no place in it, unless its file says so. [rowHidden] answers for the
  /// rows of [sheet], if someone knows that already.
  static OfficeVisual shown(
    SmlWorkbook? book,
    SmlWorksheet sheet,
    SmlDrawing drawing, {
    bool Function(int row)? rowHidden,
  }) {
    if (!drawing.visual.isChart) return drawing.visual;
    var visual = _titled(book, sheet, drawing);
    if (visual.chart.showHidden) return visual;
    bool hiddenRow(SmlWorksheet source, int row) =>
        identical(source, sheet) && rowHidden != null
        ? rowHidden(row)
        : source.isRowHidden(row) || source.isRowFiltered(row);
    // Whether none of [cells] is seen, since all are in one column or row.
    bool gone(SmlChartCells cells) {
      final name = cells.sheet;
      final source = name == null ? sheet : book?.sheetByName(name);
      final range = cells.range;
      return source != null &&
          (range.minCol == range.maxCol &&
                  source.isColumnHidden(range.minCol) ||
              range.minRow == range.maxRow && hiddenRow(source, range.minRow));
    }

    Set<int> without(bool lines) => {
      for (final MapEntry(:key, :value) in drawing.seriesCells.entries)
        if (key.line == lines && gone(value)) key.index,
    };
    final (bars, lines) = (without(false), without(true));
    if (bars.isNotEmpty || lines.isNotEmpty) {
      visual = visual.withoutSeries(bars: bars, lines: lines);
    }
    final (from, to) = (drawing.sourceFromA1, drawing.sourceToA1);
    final cells = from == null || to == null
        ? drawing.pointCells
        : (
            sheet: drawing.sourceSheetName,
            range: SmlRange(SmlCellRef.parse(from), SmlCellRef.parse(to)),
          );
    if (cells == null) return visual;
    final (sheet: name, :range) = cells;
    final source = name == null ? sheet : book?.sheetByName(name);
    if (source == null) return visual;
    final places = <int>{};
    if (gone(cells) &&
        visual.importedBarChart == null &&
        visual.importedLineChart == null &&
        visual.importedRings == null) {
      return visual.without({for (var i = 0; i < visual.points.length; i++) i});
    }
    if (range.minRow == range.maxRow) {
      for (var col = range.minCol; col <= range.maxCol; col++) {
        if (source.isColumnHidden(col)) places.add(col - range.minCol);
      }
    } else {
      // No chart has more places than these.
      final last = math.min(range.maxRow, range.minRow + 4095);
      for (var row = range.minRow; row <= last; row++) {
        if (hiddenRow(source, row)) places.add(row - range.minRow);
      }
    }
    return places.isEmpty ? visual : visual.without(places);
  }

  /// refreshSheet API.
  static void refreshSheet(SmlWorkbook book, SmlWorksheet sheet) {
    for (final SmlDrawing drawing in sheet.drawings) {
      refreshDrawing(book, sheet, drawing);
    }
  }

  /// refreshWorkbook API.
  static void refreshWorkbook(SmlWorkbook book) {
    for (final SmlWorksheet sheet in book.sheets) {
      refreshSheet(book, sheet);
    }
  }

  /// The value of a cell, with its formula evaluated.
  static double? number(SmlWorkbook book, SmlWorksheet sheet, SmlCellRef ref) =>
      _number(book, sheet, ref);

  /// The text of a cell as charts show it.
  static String labelText(
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlCellRef ref,
  ) => _labelText(book, sheet, ref);

  static double? _number(SmlWorkbook book, SmlWorksheet sheet, SmlCellRef ref) {
    final cell = sheet.cellOrNull(ref);
    if (cell == null) return null;
    if (cell.formula != null && cell.formula!.isNotEmpty) {
      final Object? value = FormulaEvaluator.evaluateCell(book, sheet, cell);
      if (value is num) {
        return value.toDouble();
      }
      if (value is String) {
        return double.tryParse(value) ?? cell.asNumber;
      }
      return cell.asNumber;
    }
    return cell.asNumber;
  }

  /// The format of the numbers in [range], such as that of dates, if there is
  /// nothing else in it.
  static String? labelFormat(
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlRange range,
  ) {
    String? format;
    for (final ref in usedPart(sheet, range).cells) {
      final cell = sheet.cellOrNull(ref);
      if (cell == null || !cell.hasContent) continue;
      if (number(book, sheet, ref) == null) return null;
      format ??= book.styles?.numberFormatCodeAt(cell.styleIndex);
    }
    return format == 'General' || format == '@' ? null : format;
  }

  /// How charts write [value] in the format [code].
  static String numberText(
    double value,
    String code, {
    bool uses1904Dates = false,
  }) =>
      _uncolored(applyNumberFormat(value, code, uses1904Dates: uses1904Dates));

  /// Formats put this before numbers that are to be red.
  static String _uncolored(String text) =>
      text.startsWith('RED:') ? text.substring(4) : text;

  static String _labelText(
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlCellRef ref, {
    String? format,
  }) {
    final cell = sheet.cellOrNull(ref);
    if (cell == null) return '';
    Object? value = cell.value;
    if (cell.formula != null && cell.formula!.isNotEmpty) {
      final Object? evaluated = FormulaEvaluator.evaluateCell(
        book,
        sheet,
        cell,
      );
      if (evaluated != null &&
          !(evaluated is String && evaluated.startsWith('#'))) {
        value = evaluated;
      }
    }
    if (value is num) {
      if (format != null) {
        return numberText(
          value.toDouble(),
          format,
          uses1904Dates: book.uses1904Dates,
        );
      }
      if (book.styles case final styles?) {
        return _uncolored(
          styles.format(
            value,
            cell.styleIndex,
            locale: book.formulaLocale,
            uses1904Dates: book.uses1904Dates,
          ),
        ).trim();
      }
      return value == value.truncateToDouble() && value.abs() < 1e15
          ? value.toInt().toString()
          : value.toString();
    }
    return value?.toString().trim() ?? '';
  }

  static String _columnLabel(SmlWorksheet sheet, int col, int valueRow) {
    for (int r = valueRow - 1; r >= 0; r--) {
      final cell = sheet.cellOrNull(SmlCellRef(col, r));
      if (cell == null) continue;
      if (cell.formula != null && cell.formula!.isNotEmpty) {
        continue;
      }
      final String text = cell.asString.trim();
      if (text.isEmpty) {
        continue;
      }
      if (cell.asNumber != null && cell.type == SmlCellType.number) {
        continue;
      }
      return text;
    }
    return SmlCellRef(col, valueRow).a1;
  }

  static String _rowLabel(SmlWorksheet sheet, int valueCol, int row) {
    for (int c = valueCol - 1; c >= 0; c--) {
      final cell = sheet.cellOrNull(SmlCellRef(c, row));
      if (cell == null) continue;
      if (cell.formula != null && cell.formula!.isNotEmpty) {
        continue;
      }
      final String text = cell.asString.trim();
      if (text.isEmpty) {
        continue;
      }
      if (cell.asNumber != null && cell.type == SmlCellType.number) {
        continue;
      }
      return text;
    }
    return SmlCellRef(valueCol, row).a1;
  }
}
