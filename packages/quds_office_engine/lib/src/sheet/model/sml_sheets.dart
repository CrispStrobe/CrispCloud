import 'dart:math' as math;

import '../../visual/office_visual.dart';
import '../serial/sheet_drawing_io.dart';
import 'sml_analysis.dart';
import 'sml_tables.dart';
import 'sml_workbook.dart';

/// Names, numbers and copies of the sheets of a workbook.
abstract final class SmlSheets {
  static const maxNameLength = 31;

  /// Whether a sheet can have [name], and no other than [except] has it.
  static bool isFreeName(
    SmlWorkbook book,
    String name, {
    SmlWorksheet? except,
  }) =>
      name.trim().isNotEmpty &&
      name.length <= maxNameLength &&
      !RegExp(r'[\x00-\x1f\x7f\[\]:*?/\\]').hasMatch(name) &&
      !name.startsWith("'") &&
      !name.endsWith("'") &&
      !book.sheets.any(
        (other) =>
            !identical(other, except) &&
            other.name.toLowerCase() == name.toLowerCase(),
      );

  /// The next free name for a new sheet. A workbook with `Sheet1` goes on with
  /// `Sheet2`, whatever [base] is.
  static String newName(SmlWorkbook book, {String base = 'Sheet'}) {
    final numbered = RegExp(r'^(Sheet|Tabelle|ورقة)(\d+)$');
    final word =
        book.sheets
            .map((sheet) => numbered.firstMatch(sheet.name)?[1])
            .nonNulls
            .lastOrNull ??
        base;
    var number = book.sheets.length + 1;
    while (!isFreeName(book, '$word$number')) {
      number++;
    }
    return '$word$number';
  }

  /// The name for a copy of [source], as in `Sales (2)`.
  static String copyName(SmlWorkbook book, SmlWorksheet source) {
    final base = source.name.replaceFirst(RegExp(r' \(\d+\)$'), '');
    for (var number = 2; ; number++) {
      final end = ' ($number)';
      final name =
          '${base.substring(0, math.min(base.length, maxNameLength - end.length))}$end';
      if (isFreeName(book, name)) return name;
    }
  }

  static int nextId(SmlWorkbook book) =>
      book.sheets.map((sheet) => sheet.sheetId).fold(0, math.max) + 1;

  /// A copy of [source] called [name], which is not in [book] yet. Its charts
  /// show its own cells. Pivot tables become plain cells.
  static SmlWorksheet copy(SmlWorkbook book, SmlWorksheet source, String name) {
    // Its rows are hidden in the copy as well, so only the lists that can be
    // edited are needed.
    SmlAutoFilter copied(SmlAutoFilter filter) => SmlAutoFilter(
      range: filter.range,
      hiddenValues: {
        for (
          var column = 0;
          column <= filter.range.maxCol - filter.range.minCol;
          column++
        )
          if (filter.filters(column))
            column: {...filter.hiddenIn(source, column)},
      },
    );
    final filter = source.autoFilter;
    final protection = source.protection;
    final copy =
        SmlWorksheet(
            name: name,
            sheetId: nextId(book),
            rightToLeft: source.rightToLeft,
            tabColorRgb: source.tabColorRgb,
            freezeRows: source.freezeRows,
            freezeCols: source.freezeCols,
            hiddenRows: {...source.hiddenRows},
            rowOutlineLevels: {...source.rowOutlineLevels},
            merges: [for (final merge in source.merges) merge.copy()],
            validations: [
              for (final rule in source.activeValidations) rule.copyWith(),
            ],
            conditionalFormats: [
              for (final rule in [
                ...source.conditionalFormats,
                ...source.importedExtendedConditionalFormats,
              ])
                rule.copyWith(
                  ranges: [...rule.ranges],
                  formula: rule.formula,
                  formula2: rule.formula2,
                ),
            ],
            autoFilter: filter == null ? null : copied(filter),
            printArea: source.printArea,
            printTitleRows: source.printTitleRows,
            printTitleCols: source.printTitleCols,
            headerFooter: source.headerFooter?.copy(),
            pageSetup: source.pageSetup?.copy(),
            protection: protection == null
                ? null
                : SmlSheetProtection(
                    enabled: protection.enabled,
                    allowSelectLocked: protection.allowSelectLocked,
                    password: protection.password,
                    nativeAttributes: {...protection.nativeAttributes},
                  ),
            comments: [
              for (final comment in source.comments)
                SmlComment(
                  ref: comment.ref,
                  text: comment.text,
                  author: comment.author,
                ),
            ],
            sparklines: [for (final line in source.sparklines) line.copy()],
            tables: [
              for (final table in source.tables)
                table.copy(name: _freeTableName(book, table.name)),
            ],
            drawings: [
              for (final drawing in source.drawings)
                _copyDrawing(drawing, source.name),
            ],
          )
          ..viewZoomPercent = source.viewZoomPercent
          ..viewShowGridlines = source.viewShowGridlines
          ..viewDefaultGridColor = source.viewDefaultGridColor
          ..importedDefaultRowHeightPx = source.importedDefaultRowHeightPx
          ..importedDefaultRowHeightIsCustom =
              source.importedDefaultRowHeightIsCustom
          ..importDefaultColumnWidth(
            excelWidth: source.nativeDefaultColumnWidth,
            baseCharacters: source.nativeBaseColumnWidth,
          )
          ..nativeStyles = source.nativeStyles
          ..importedTableFilters.addAll(source.importedTableFilters.map(copied))
          ..restorePageBreaks(
            rows: source.importedRowPageBreaks,
            columns: source.importedColumnPageBreaks,
          );
    for (final row in source.rows.values) {
      final target = copy.row(row.index)
        ..nativeLayout = row.nativeLayout
        ..nativeBaselineDescentPx = row.nativeBaselineDescentPx;
      for (final MapEntry(key: column, value: cell) in row.cells.entries) {
        target.cells[column] = cell.copy()
          ..spillAnchor = cell.spillAnchor
          ..spillRange = cell.currentSpillRange;
      }
    }
    for (final (index, drawing) in source.drawings.indexed) {
      SheetDrawingIo.copyNativeChart(
        book,
        source,
        drawing,
        copy,
        copy.drawings[index],
      );
    }
    SheetDrawingIo.copyShapes(book, source, copy);
    SmlTables.renameIn(copy, {
      for (final (index, table) in source.tables.indexed)
        table.name.toLowerCase(): copy.tables[index].name,
    });
    return copy
      ..restoreColumns(source.captureColumns())
      ..restoreRowHeights({
        for (final row in source.rowHeights.keys)
          row: source.captureRowHeight(row),
      }, authoredAttributes: source.captureAuthoredRowHeights());
  }

  /// The names that only [source] has, for a copy of it.
  static List<SmlDefinedName> copyLocalNames(
    SmlWorkbook book,
    SmlWorksheet source,
    SmlWorksheet copy,
  ) {
    final index = book.sheets.indexOf(source);
    return [
      for (final name in book.namedRanges)
        if (name.localSheetId == index)
          SmlNamedRange(
            name: name.name,
            range: name.range,
            sheetName: name.sheetName.toLowerCase() == source.name.toLowerCase()
                ? copy.name
                : name.sheetName,
            attributes: {...name.attributes},
          ),
      for (final name in book.formulaNames)
        if (name.localSheetId == index)
          SmlFormulaName(
            name: name.name,
            formula: name.formula,
            attributes: {...name.attributes},
          ),
    ];
  }

  static String _freeTableName(SmlWorkbook book, String name) {
    final taken = {
      for (final sheet in book.sheets)
        for (final table in sheet.tables) table.name.toLowerCase(),
      for (final name in book.definedNames) name.name.toLowerCase(),
    };
    for (var number = 2; ; number++) {
      final next = '${name}_$number';
      if (!taken.contains(next.toLowerCase())) return next;
    }
  }

  static SmlDrawing _copyDrawing(SmlDrawing drawing, String sheetName) {
    final own = drawing.sourceSheetName;
    return SmlDrawing(
      visual: drawing.visual.copy(),
      col: drawing.col,
      row: drawing.row,
      offsetX: drawing.offsetX,
      offsetY: drawing.offsetY,
      sourceFromA1: drawing.sourceFromA1,
      sourceToA1: drawing.sourceToA1,
      labelsFromA1: drawing.labelsFromA1,
      labelsToA1: drawing.labelsToA1,
      sourceSheetName: own?.toLowerCase() == sheetName.toLowerCase()
          ? null
          : own,
      importedEndMarker: drawing.twoCellEnd,
      twoCellEditAs: drawing.twoCellEditAs,
      importedOneCellPicture: drawing.importedOneCellPicture,
      importedFixedPictureExtent: drawing.importedFixedPictureExtent,
      importedSvgPicture: drawing.importedSvgPicture,
    );
  }
}
