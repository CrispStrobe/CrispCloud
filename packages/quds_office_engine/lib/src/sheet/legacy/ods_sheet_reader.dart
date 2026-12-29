// Bounded OpenDocument Spreadsheet (`.ods`) reader.
//
// ODF stores typed values in attributes (`office:value`, `office:date-value`,
// …), collapses runs of cells with `table:number-columns-repeated`, and keeps
// style names in a separate automatic-style table. Reading only `text:p`
// shifts columns and loses numbers, which is what the previous extraction did.
//
// This produces the same [SmlWorkbook] model as the OOXML and BIFF paths, so an
// imported ODS can be edited and saved as `.xlsx`.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../odf/odf_text.dart';
import '../../opc/zip/zip_reader.dart';
import '../../visual/office_media.dart';
import '../../visual/office_visual.dart';
import '../../xml/xml_node.dart';
import '../../xml/xml_reader.dart';
import '../formula/formula_array_marks.dart';
import '../formula/formula_ast.dart' show FormulaErrorValue;
import '../formula/formula_refs.dart';
import '../model/sml_analysis.dart';
import '../model/sml_external_book.dart';
import '../model/sml_workbook.dart';
import '../serial/shape_anchor.dart';
import '../serial/sheet_drawing_io.dart';
import '../styles/sml_styles.dart';
import 'ods_cell_style.dart';
import 'ods_charts.dart';
import 'ods_filter.dart';
import 'ods_formula.dart';
import 'ods_number_format.dart';
import 'ods_pivots.dart';
import 'ods_shapes.dart';

typedef _OdsAnnotation = ({String text, String author});
typedef _OdsImage = ({
  String name,

  /// A picture, or else the document of a chart or another shape.
  Uint8List? bytes,
  XmlElement? chart,
  OdsShape? shape,

  /// Its place among all of them, if the file says so.
  int? order,
  double width,
  double height,

  /// The place in the cell, or on the sheet, in pixels.
  double x,
  double y,
});

/// A rule whose range is not known yet, and the cell its references are
/// written for.
typedef _OdsValidation = ({SmlDataValidation rule, SmlCellRef? base});
typedef _OdsCellContent = ({
  Object? value,
  String? formula,
  String? valueType,
  _OdsAnnotation? annotation,
  List<_OdsImage> images,
  String? hyperlink,
});

/// Thrown when an ODS package cannot be read safely.
class OdsSheetFormatException implements Exception {
  /// OdsSheetFormatException API.
  const OdsSheetFormatException(this.message);

  /// message API.
  final String message;

  @override
  String toString() => 'OdsSheetFormatException: $message';
}

/// Reads an `.ods` package into [SmlWorkbook].
abstract final class OdsSheetReader {
  static const double _odfMaxDigitWidthPx = 7.4;
  static const double _odfDefaultColumnWidthIn = 0.8898;
  static const double _odfDefaultRowHeightPoints = 14.95;
  static const int _maxRows = 100000;
  static const int _maxColumns = 4096;
  static const _office = 'urn:oasis:names:tc:opendocument:xmlns:office:1.0';
  static const _table = 'urn:oasis:names:tc:opendocument:xmlns:table:1.0';
  static const _textNs = 'urn:oasis:names:tc:opendocument:xmlns:text:1.0';
  static const _style = 'urn:oasis:names:tc:opendocument:xmlns:style:1.0';
  static const _number = 'urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0';
  static const _dc = 'http://purl.org/dc/elements/1.1/';
  static const _fo =
      'urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0';
  static const _drawing = 'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0';
  static const _svg =
      'urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0';
  static const _xlink = 'http://www.w3.org/1999/xlink';
  static const _config = 'urn:oasis:names:tc:opendocument:xmlns:config:1.0';
  static const _loext =
      'urn:org:documentfoundation:names:experimental:office:xmlns:loext:1.0';
  static const _calcext =
      'urn:org:documentfoundation:names:experimental:calc:xmlns:calcext:1.0';

  /// Reads a bounded spreadsheet, declining unsupported expansion instead of
  /// silently clipping cells. Empty padding advances coordinates arithmetically.
  static SmlWorkbook readBytes(Uint8List bytes) {
    final budget = _OdsBudget();
    final ZipReader zip;
    try {
      if (bytes.length > 64 * 1024 * 1024) {
        throw const OdsSheetFormatException('ODS input exceeds 64 MiB');
      }
      zip = ZipReader.fromBytes(bytes, maxEntries: 10000);
    } on Object catch (error) {
      throw OdsSheetFormatException('Not an ODF package: $error');
    }
    final root = _readXml(zip, 'content.xml', budget);
    if (!_is(root, 'document-content', _office)) {
      throw const OdsSheetFormatException('Expected an ODF content document');
    }
    final spreadsheet = root
        .firstChild('body', namespaceUri: _office)
        ?.firstChild('spreadsheet', namespaceUri: _office);
    if (spreadsheet == null) {
      throw const OdsSheetFormatException('Document is not an ODF spreadsheet');
    }

    final styles = <String, XmlElement>{};
    final numberStyles = <String, XmlElement>{};
    final pageLayouts = <String, XmlElement>{};
    final masterPages = <String, XmlElement>{};
    final fontFaces = <String, String>{};
    void collectStyles(XmlElement styleRoot) {
      for (final face in _descendants(styleRoot, 'font-face', _style)) {
        final name = _attribute(face, 'name', _style);
        final family = _family(_attribute(face, 'font-family', _svg));
        if (name != null && family != null) fontFaces[name] = family;
      }
      for (final collection in ['styles', 'automatic-styles']) {
        final parent = styleRoot.firstChild(collection, namespaceUri: _office);
        if (parent == null) continue;
        for (final style in parent.childElements) {
          if (_is(style, 'default-style', _style)) {
            final family = _attribute(style, 'family', _style);
            if (family != null) styles['$family:'] = style;
            continue;
          }
          final name = _attribute(style, 'name', _style);
          if (name == null) continue;
          if (_is(style, 'style', _style)) {
            final family = _attribute(style, 'family', _style);
            if (family != null) {
              styles['$family:$name'] = style;
              // Conditional formats refer to the name that is shown.
              final shown = _attribute(style, 'display-name', _style);
              if (shown != null) {
                styles.putIfAbsent('$family:$shown', () => style);
              }
            }
          } else if (_is(style, 'page-layout', _style)) {
            pageLayouts[name] = style;
          } else if (style.namespaceUri == _number) {
            numberStyles[name] = style;
          }
          if (styles.length + numberStyles.length > 4096) {
            throw const OdsSheetFormatException('ODS style definition limit');
          }
        }
      }
    }

    XmlElement? namedRoot;
    if (zip.contains('styles.xml')) {
      final named = namedRoot = _readXml(zip, 'styles.xml', budget);
      if (!_is(named, 'document-styles', _office)) {
        throw const OdsSheetFormatException('Invalid ODF named styles');
      }
      collectStyles(named);
    }
    collectStyles(root);
    void collectMasters(XmlElement source) {
      for (final master in _descendants(source, 'master-page', _style)) {
        final name = _attribute(master, 'name', _style);
        if (name != null) masterPages[name] = master;
      }
    }

    if (zip.contains('styles.xml')) {
      collectMasters(_readXml(zip, 'styles.xml', budget));
    }
    collectMasters(root);

    final book = SmlWorkbook(sheets: <SmlWorksheet>[], styles: SmlStyleSheet());
    final others = <_OtherCells>[];
    final tables = [
      for (final table in spreadsheet.childrenNamed(
        'table',
        namespaceUri: _table,
      ))
        if (_OtherCells.of(table) case final other?)
          () {
            others.add(other);
            return null;
          }()
        else
          table,
    ].nonNulls.toList();
    if (tables.isEmpty || tables.length > 128) {
      throw const OdsSheetFormatException('ODS requires 1 to 128 worksheets');
    }
    final defaultColumnWidthPoints =
        _lengthToPoints(
          _property(
            _styleChain(styles, 'table-column', null),
            'table-column-properties',
            'column-width',
            _style,
          ),
        ) ??
        _odfDefaultColumnWidthIn * 72;
    final defaultRowHeightPoints =
        _lengthToPoints(
          _property(
            _styleChain(styles, 'table-row', null),
            'table-row-properties',
            'row-height',
            _style,
          ),
        ) ??
        _odfDefaultRowHeightPoints;
    book.locksStructure =
        _attribute(spreadsheet, 'structure-protected', _table) == 'true';
    // ODF stores shared definitions beside the worksheet tables. Keep legacy
    // table-local definitions scoped to their own sheet for compatibility.
    final nullDate = spreadsheet
        .firstChild('calculation-settings', namespaceUri: _table)
        ?.firstChild('null-date', namespaceUri: _table);
    if (nullDate != null &&
        (_attribute(nullDate, 'date-value', _table) ?? '').startsWith(
          '1904-01-01',
        )) {
      book.uses1904Dates = true;
      budget.firstDay = 1462;
    }
    final looks = _OdsLooks(
      styles,
      numberStyles,
      fontFaces,
      book.styles!,
      budget,
    );
    // How many pixels wide a digit of the usual font is.
    final usual = _styleChain(styles, 'table-cell', 'Default');
    final digitWidth =
        looks.family(usual) == 'Calibri' &&
            _lengthToPoints(
                  _property(usual, 'text-properties', 'font-size', _fo),
                ) ==
                11
        ? 7.0
        : _odfMaxDigitWidthPx;
    final filteredRows = <SmlWorksheet, Set<int>>{};
    final charts = <({SmlWorksheet sheet, SmlCellRef at, _OdsImage image})>[];
    final shapes = <SmlWorksheet, List<(OdsShape, SmlCellRef?)>>{};
    final orders = <SmlDrawing, int>{};
    final shapeReader = OdsShapes(styles, fontFaces, [?namedRoot, root]);
    final sharedValidations = <String, _OdsValidation>{};
    for (final container in spreadsheet.childrenNamed(
      'content-validations',
      namespaceUri: _table,
    )) {
      sharedValidations.addAll(_readValidationDefinitions(container, budget));
    }
    for (final table in tables) {
      final name = _attribute(table, 'name', _table)?.trim();
      final tableStyle = _styleChain(
        styles,
        'table',
        _attribute(table, 'style-name', _table),
      );
      final sheet = SmlWorksheet(
        name: name == null || name.isEmpty
            ? 'Sheet${book.sheets.length + 1}'
            : name,
        sheetId: book.sheets.length + 1,
        hidden:
            _property(tableStyle, 'table-properties', 'display', _table) ==
            'false',
        rightToLeft:
            _property(tableStyle, 'table-properties', 'writing-mode', _style) ==
            'rl-tb',
        tabColorRgb: _hex(
          _property(tableStyle, 'table-properties', 'tab-color', _table),
        ),
      );
      if (_attribute(table, 'protected', _table) == 'true') {
        sheet.protection = _readProtection(table);
      }
      final columnWidthPoints =
          _tailWidth(table, styles) ?? defaultColumnWidthPoints;
      final masterName = _styleAttribute(tableStyle, 'master-page-name');
      final master = masterName == null ? null : masterPages[masterName];
      final layoutName = master == null
          ? null
          : _attribute(master, 'page-layout-name', _style);
      final layout = layoutName == null ? null : pageLayouts[layoutName];
      if (layout != null) sheet.pageSetup = _odsPageSetup(layout, master);
      if (master != null) {
        final headerFooter = _odsHeaderFooter(master);
        if (headerFooter != null) sheet.headerFooter = headerFooter;
      }
      final printRanges = _attribute(table, 'print-ranges', _table);
      if (printRanges != null) {
        for (final part in _rangeList.allMatches(printRanges)) {
          final parsed = _odsRangeAddress(part[0]);
          if (parsed != null && parsed.sheet == sheet.name) {
            sheet.printArea = parsed.range;
            break;
          }
        }
      }
      sheet.importDefaultColumnWidth(
        excelWidth: columnWidthPoints * 96 / 72 / digitWidth,
      );
      final columnDefaults = _readColumns(
        table,
        sheet,
        styles,
        budget,
        columnWidthPoints,
        digitWidth,
      );
      final validationDefinitions = <String, _OdsValidation>{
        ...sharedValidations,
        ..._readValidationDefinitions(table, budget),
      };
      final validationAreas = <String, List<SmlRange>>{};
      var rowIndex = 0;
      final pendingRowHeights = <({int start, int count, double height})>[];
      final matrices = <({SmlCellRef ref, int columns, int rows})>[];
      for (final row in _members(table, 'table-row', const {
        'table-row-group',
        'table-rows',
        'table-header-rows',
      })) {
        final rowRepeat = _repeat(row, 'number-rows-repeated');
        final rowVisibility =
            _attribute(row, 'visibility', _table) ??
            _attribute(row, 'display', _table);
        if (rowVisibility == 'collapse' ||
            rowVisibility == 'hidden' ||
            rowVisibility == 'false') {
          budget.dimensions(rowRepeat);
          for (var r = 0; r < rowRepeat && rowIndex + r < _maxRows; r++) {
            sheet.hiddenRows.add(rowIndex + r);
          }
        }
        if (rowVisibility == 'filter') {
          budget.dimensions(rowRepeat);
          final rows = filteredRows.putIfAbsent(sheet, () => {});
          for (var r = 0; r < rowRepeat && rowIndex + r < _maxRows; r++) {
            rows.add(rowIndex + r);
          }
        }
        if (_isWithin(row, 'table-header-rows')) {
          sheet.printTitleRows = SmlRange(
            sheet.printTitleRows?.start ?? SmlCellRef(0, rowIndex),
            SmlCellRef(0, rowIndex + rowRepeat - 1),
          );
        }
        var rowOutlineLevel = 0;
        XmlElement? rowAncestor = row.parent;
        while (rowAncestor != null && !_is(rowAncestor, 'table', _table)) {
          if (_is(rowAncestor, 'table-row-group', _table)) rowOutlineLevel++;
          rowAncestor = rowAncestor.parent;
        }
        if (rowOutlineLevel > 0) {
          budget.dimensions(rowRepeat);
          for (var r = 0; r < rowRepeat && rowIndex + r < _maxRows; r++) {
            sheet.rowOutlineLevels[rowIndex + r] = rowOutlineLevel;
          }
        }
        final rowDefault = _attribute(row, 'default-cell-style-name', _table);
        final rowStyle = _styleChain(
          styles,
          'table-row',
          _attribute(row, 'style-name', _table),
        );
        final rowHeight = _lengthToPoints(
          _property(rowStyle, 'table-row-properties', 'row-height', _style),
        );
        final entries =
            <
              ({
                int column,
                int repeat,
                int colSpan,
                int rowSpan,
                SmlCell? cell,
                bool covered,
                _OdsAnnotation? annotation,
                List<_OdsImage> images,
              })
            >[];
        var column = 0;
        var pendingCovered = 0;
        var hasData = false;
        for (final element in row.childElements) {
          if (element.namespaceUri != _table ||
              (element.localName != 'table-cell' &&
                  element.localName != 'covered-table-cell')) {
            continue;
          }
          final repeat = _repeat(element, 'number-columns-repeated');
          final covered = element.localName == 'covered-table-cell';
          if (covered) {
            // What a merged cell hides is still there, and formulas count it.
            if (_attribute(element, 'value-type', _office) != null ||
                _attribute(element, 'formula', _table) != null ||
                element.childElements.isNotEmpty) {
              final content = _readCellContent(
                element,
                zip,
                budget,
                shapeReader,
              );
              if (content.annotation != null) {
                budget.comments(repeat * rowRepeat);
              }
              final cell = looks.cell(
                content,
                _attribute(element, 'style-name', _table),
                preserveEmptyStyle: false,
              );
              final from = column - pendingCovered;
              if (from + repeat > _maxColumns ||
                  rowIndex + rowRepeat > _maxRows) {
                throw const OdsSheetFormatException(
                  'ODS data exceeds the supported grid',
                );
              }
              budget.cells(repeat * rowRepeat);
              if (cell != null || content.images.isNotEmpty) {
                hasData = true;
                entries.add((
                  column: from,
                  repeat: repeat,
                  colSpan: 1,
                  rowSpan: 1,
                  cell: cell,
                  covered: true,
                  annotation: content.annotation,
                  images: content.images,
                ));
              }
            }
            // A spanning origin already reserves its covered columns. Consume
            // explicit placeholders once; additional covered positions still
            // advance normally, including cells covered by a vertical merge.
            final reserved = repeat < pendingCovered ? repeat : pendingCovered;
            pendingCovered -= reserved;
            column += repeat - reserved;
            continue;
          }
          if (pendingCovered > 0) {
            throw const OdsSheetFormatException(
              'Stored cell inside a merge requires a covered-cell token',
            );
          }
          final colSpan = _repeat(element, 'number-columns-spanned');
          final rowSpan = _repeat(element, 'number-rows-spanned');
          final matrix =
              _attribute(element, 'number-matrix-columns-spanned', _table) !=
                      null ||
                  _attribute(element, 'number-matrix-rows-spanned', _table) !=
                      null
              ? (
                  columns: _repeat(element, 'number-matrix-columns-spanned'),
                  rows: _repeat(element, 'number-matrix-rows-spanned'),
                )
              : null;
          if (matrix != null &&
              (column + matrix.columns > _maxColumns ||
                  rowIndex + matrix.rows > _maxRows)) {
            throw const OdsSheetFormatException(
              'ODS data exceeds the supported grid',
            );
          }
          if (element.childrenNamed('table', namespaceUri: _table).isNotEmpty) {
            throw const OdsSheetFormatException(
              'Nested ODS tables are not supported',
            );
          }
          // Parse values and formulas once, then resolve each column's style.
          // Repetition can cross columns with different default cell styles.
          final content = _readCellContent(element, zip, budget, shapeReader);
          if (content.annotation != null) budget.comments(repeat * rowRepeat);
          final validationName = _attribute(
            element,
            'content-validation-name',
            _table,
          );
          if (validationName != null &&
              validationDefinitions.containsKey(validationName)) {
            if (column + repeat > SmlWorksheet.excelColumnCount ||
                rowIndex + rowRepeat > SmlWorksheet.excelRowCount) {
              throw const OdsSheetFormatException(
                'ODS data exceeds the supported grid',
              );
            }
            // Rules may cover whole columns, so these are kept as areas.
            validationAreas
                .putIfAbsent(validationName, () => <SmlRange>[])
                .add(
                  SmlRange(
                    SmlCellRef(column, rowIndex),
                    SmlCellRef(column + repeat - 1, rowIndex + rowRepeat - 1),
                  ),
                );
          }
          final explicitStyle = _attribute(element, 'style-name', _table);
          final defaultStyle = explicitStyle ?? rowDefault;
          for (final run in _cellStyleRuns(
            column,
            repeat,
            defaultStyle,
            columnDefaults,
            budget,
          )) {
            final cell = looks.cell(
              content,
              run.styleName,
              preserveEmptyStyle:
                  explicitStyle != null && explicitStyle != 'Default',
            );
            final formula = cell?.formula;
            if (formula != null) {
              if (matrix != null) {
                cell!.arrayMode = (formula: formula, scalar: false);
                matrices.add((
                  ref: SmlCellRef(column, rowIndex),
                  columns: matrix.columns,
                  rows: matrix.rows,
                ));
              } else if (mayTakeOneValue(formula)) {
                cell!.arrayMode = (formula: formula, scalar: true);
              }
            }
            if (cell != null || colSpan > 1 || rowSpan > 1) {
              if (run.column + run.repeat + colSpan - 1 > _maxColumns ||
                  rowIndex + rowRepeat + rowSpan - 1 > _maxRows) {
                throw const OdsSheetFormatException(
                  'ODS data exceeds the supported grid',
                );
              }
              if ((colSpan > 1 || rowSpan > 1) &&
                  (repeat > 1 || (rowSpan > 1 && rowRepeat > 1))) {
                throw const OdsSheetFormatException(
                  'Repeated merged anchors are not supported',
                );
              }
              if (cell != null) {
                if (cell.value != null || cell.formula != null) {
                  hasData = true;
                }
                final count = run.repeat * rowRepeat;
                budget.cells(count);
                final value = cell.value;
                budget.cellText(
                  ((value is String ? utf8.encode(value).length : 0) +
                          (cell.formula == null
                              ? 0
                              : utf8.encode(cell.formula!).length) +
                          (content.annotation == null
                              ? 0
                              : utf8.encode(content.annotation!.text).length +
                                    utf8
                                        .encode(content.annotation!.author)
                                        .length)) *
                      count,
                );
              }
              entries.add((
                column: run.column,
                repeat: run.repeat,
                colSpan: colSpan,
                rowSpan: rowSpan,
                cell: cell,
                covered: false,
                annotation: content.annotation,
                images: content.images,
              ));
            }
          }
          column += repeat + colSpan - 1;
          pendingCovered = colSpan - 1;
        }
        // Empty runs do not allocate cells, but must retain their exact row
        // count: data after an internal gap must never move or disappear.
        if (entries.isNotEmpty) {
          for (final pending in pendingRowHeights) {
            budget.dimensions(pending.count);
            for (var r = 0; r < pending.count; r++) {
              sheet.rowHeights[pending.start + r] = pending.height;
            }
          }
          pendingRowHeights.clear();
        }
        if (rowHeight != null &&
            rowHeight > 0 &&
            (hasData || (rowHeight - defaultRowHeightPoints).abs() > 0.1) &&
            rowIndex + rowRepeat <= _maxRows) {
          final height = SmlWorksheet.rowHeightFromExcel(rowHeight);
          if (entries.isEmpty && rowRepeat > 1) {
            // Defer empty height runs until data follows. Styled trailing
            // padding remains sparse; internal heights retain the same budget.
            pendingRowHeights.add((
              start: rowIndex,
              count: rowRepeat,
              height: height,
            ));
          } else {
            budget.dimensions(rowRepeat);
            for (var r = 0; r < rowRepeat; r++) {
              sheet.rowHeights[rowIndex + r] = height;
            }
          }
        }
        if (entries.isNotEmpty) {
          for (var r = 0; r < rowRepeat; r++) {
            for (final entry in entries) {
              for (var c = 0; c < entry.repeat; c++) {
                final ref = SmlCellRef(entry.column + c, rowIndex + r);
                if (sheet.merges.isNotEmpty && !entry.covered) {
                  budget.mergeCoverage(sheet.merges.length);
                  if (sheet.merges.any((merge) => merge.containsRef(ref))) {
                    throw const OdsSheetFormatException(
                      'Stored cell inside a merge requires a covered-cell token',
                    );
                  }
                }
                if (entry.cell case final source?) {
                  _copyCell(source, sheet.cell(ref));
                }
                if (entry.annotation case final annotation?) {
                  // Every coordinate is materialized once, after the shared
                  // cell/text budgets and merge coverage have been checked.
                  sheet.comments.add(
                    SmlComment(
                      ref: ref,
                      text: annotation.text,
                      author: annotation.author,
                    ),
                  );
                }
                if (entry.images.isNotEmpty && c == 0 && r == 0) {
                  for (final image in entry.images) {
                    if (image.shape case final shape?) {
                      (shapes[sheet] ??= []).add((shape, ref));
                      continue;
                    }
                    budget.image(image.bytes?.length ?? 0);
                    if (image.chart != null) {
                      // Its cells may come later.
                      charts.add((sheet: sheet, at: ref, image: image));
                      continue;
                    }
                    final picture = _picture(image, ref);
                    if (image.order case final order?) orders[picture] = order;
                    sheet.drawings.add(picture);
                  }
                }
                if (entry.colSpan > 1 || entry.rowSpan > 1) {
                  final merge = SmlMerge(
                    c0: ref.col,
                    r0: ref.row,
                    c1: ref.col + entry.colSpan - 1,
                    r1: ref.row + entry.rowSpan - 1,
                  );
                  budget.merge();
                  if (sheet.merges.any(
                    (existing) => existing.overlaps(merge),
                  )) {
                    throw const OdsSheetFormatException(
                      'Overlapping ODS merges',
                    );
                  }
                  sheet.merges.add(merge);
                }
              }
            }
          }
        }
        rowIndex += rowRepeat;
      }
      for (final (:ref, :columns, :rows) in matrices) {
        final range = SmlRange(
          ref,
          SmlCellRef(ref.col + columns - 1, ref.row + rows - 1),
        );
        budget.cells(columns * rows);
        sheet.cell(ref).spillRange = range;
        for (final child in range.cells) {
          if (child.col == ref.col && child.row == ref.row) continue;
          final cell = sheet.cellOrNull(child);
          if (cell != null && cell.formula == null) cell.spillAnchor = ref;
        }
      }
      sheet.conditionalFormats.addAll(
        _readConditionalFormats(table, styles, budget),
      );
      for (final definition in validationDefinitions.entries) {
        final areas = validationAreas[definition.key];
        if (areas == null) continue;
        _addValidations(sheet, areas, definition.value, budget);
      }
      if (table.firstChild('shapes', namespaceUri: _table) case final list?) {
        // These are placed on the sheet and not in a cell.
        for (final image in _readImages(
          list,
          zip,
          budget,
          shapeReader,
          inCell: false,
        )) {
          if (image.shape case final shape?) {
            (shapes[sheet] ??= []).add((shape, null));
            continue;
          }
          final (at, x, y) = _cellAt(sheet, image.x, image.y, image.width);
          final placed = (
            name: image.name,
            bytes: image.bytes,
            chart: image.chart,
            shape: null,
            order: image.order,
            width: image.width,
            height: image.height,
            x: x,
            y: y,
          );
          if (image.chart == null) {
            final picture = _picture(placed, at);
            if (image.order case final order?) orders[picture] = order;
            sheet.drawings.add(picture);
          } else {
            charts.add((sheet: sheet, at: at, image: placed));
          }
        }
      }
      book.sheets.add(sheet);
    }
    // A list from a sheet that is missing cannot be offered.
    for (final sheet in book.sheets) {
      sheet.validations.removeWhere(
        (rule) =>
            rule.listSourceSheet != null &&
            book.sheetByName(rule.listSourceSheet!) == null,
      );
    }
    _readOdsNamedMetadata(spreadsheet, book, budget);
    for (final other in others) {
      other.read(book, zip, budget);
    }
    book.externalBooks.addAll(budget.externals);
    for (final MapEntry(key: sheet, value: rows) in filteredRows.entries) {
      // What the filter does not explain is hidden all the same.
      sheet.hiddenRows.addAll(rows.where((row) => !sheet.isRowFiltered(row)));
    }
    if (zip.contains('settings.xml')) {
      _readSettings(_readXml(zip, 'settings.xml', budget), book);
    }
    for (final (:sheet, :at, :image) in charts) {
      final chart = OdsCharts.read(image.chart!, book, _odsRangeAddress);
      if (chart == null) continue;
      final drawing = SheetDrawingIo.addNativeChart(
        book,
        sheet,
        chart.xml,
        name: chart.title,
        col: at.col,
        row: at.row,
        offsetX: image.x,
        offsetY: image.y,
        width: image.width,
        height: image.height,
      );
      if (image.order case final order?) orders[drawing] = order;
    }
    for (final sheet in book.sheets) {
      _stack(book, sheet, shapes[sheet] ?? const [], orders);
    }
    return book;
  }

  /// Brings the pictures and charts of [sheet] into the order that they lie in,
  /// and puts the [shapes] between them.
  static void _stack(
    SmlWorkbook book,
    SmlWorksheet sheet,
    List<(OdsShape, SmlCellRef?)> shapes,
    Map<SmlDrawing, int> orders,
  ) {
    final drawings = sheet.drawings;
    final known = drawings.every(orders.containsKey);
    if (known && drawings.length > 1) {
      final sorted = [...drawings.indexed]
        ..sort((a, b) {
          final order = orders[a.$2]!.compareTo(orders[b.$2]!);
          return order == 0 ? a.$1.compareTo(b.$1) : order;
        });
      drawings
        ..clear()
        ..addAll([for (final (_, drawing) in sorted) drawing]);
    }
    if (shapes.isEmpty) return;
    final placed = [...shapes.indexed]
      ..sort((a, b) {
        final (one, two) = (a.$2.$1.order ?? 1 << 30, b.$2.$1.order ?? 1 << 30);
        return one == two ? a.$1.compareTo(b.$1) : one.compareTo(two);
      });
    SheetDrawingIo.addShapes(book, sheet, [
      for (final (index, (_, (shape, at))) in placed.indexed)
        (
          below: known && shape.order != null
              ? drawings.where((it) => orders[it]! < shape.order!).length
              : drawings.length,
          // Pictures and charts have numbers from two on.
          anchor: shape.anchor(
            10000 + index,
            sheet,
            at == null ? 0 : sheet.columnLeft(at.col),
            at == null ? 0 : sheet.rowTop(at.row),
          ),
        ),
    ], ShapeAnchor.namespaces);
  }

  static XmlElement _readXml(ZipReader zip, String part, _OdsBudget budget) {
    try {
      if (!zip.contains(part)) throw OdsSheetFormatException('Missing $part');
      final bytes = zip.read(part, maxBytes: 64 * 1024 * 1024);
      budget.xml(bytes.length);
      final source = utf8.decode(bytes);
      final reader = XmlPullReader(source);
      var roots = 0;
      var open = 0;
      while (reader.next()) {
        budget.xmlEvent();
        if (reader.eventType == XmlEventType.dtd) {
          throw const OdsSheetFormatException(
            'DTD declarations are not supported',
          );
        }
        if (reader.eventType == XmlEventType.startElement) {
          if (open++ == 0) roots++;
          if (open > 128) {
            throw const OdsSheetFormatException('XML nesting limit');
          }
        } else if (reader.eventType == XmlEventType.endElement) {
          open--;
          if (open < 0) throw const OdsSheetFormatException('Unbalanced XML');
        }
      }
      if (roots != 1 || open != 0) {
        throw const OdsSheetFormatException('Unbalanced XML document');
      }
      // ODF number:text whitespace is an authored separator. The generic
      // document parser drops leading whitespace-only nodes; the element
      // reader retains them after the same complete bounded validation.
      final materializer = XmlPullReader(source);
      while (materializer.next()) {
        if (materializer.eventType == XmlEventType.startElement) {
          return XmlDocument.readElement(materializer);
        }
      }
      throw const OdsSheetFormatException('Missing XML document root');
    } on OdsSheetFormatException {
      rethrow;
    } on Object catch (error) {
      throw OdsSheetFormatException('Cannot read $part: $error');
    }
  }

  static bool _isWithin(XmlElement element, String wrapper) {
    XmlElement? parent = element.parent;
    while (parent != null && !_is(parent, 'table', _table)) {
      if (_is(parent, wrapper, _table)) return true;
      parent = parent.parent;
    }
    return false;
  }

  /// The width of the columns that go on to the end of the sheet, in points.
  static double? _tailWidth(XmlElement table, Map<String, XmlElement> styles) {
    XmlElement? last;
    var count = 0;
    for (final column in _members(table, 'table-column', const {
      'table-column-group',
      'table-columns',
      'table-header-columns',
    })) {
      last = column;
      count += _repeat(column, 'number-columns-repeated');
    }
    if (last == null ||
        count < 1024 ||
        _repeat(last, 'number-columns-repeated') < 2) {
      return null;
    }
    final width = _lengthToPoints(
      _property(
        _styleChain(
          styles,
          'table-column',
          _attribute(last, 'style-name', _table),
        ),
        'table-column-properties',
        'column-width',
        _style,
      ),
    );
    return width == null || width <= 0 ? null : width;
  }

  static SmlSheetProtection _readProtection(XmlElement table) {
    final key = _attribute(table, 'protection-key', _table) ?? '';
    final algorithm =
        _attribute(table, 'protection-key-digest-algorithm', _table) ?? '';
    final allowed = table.childElements
        .where(
          (child) =>
              child.localName == 'table-protection' &&
              (child.namespaceUri == _loext || child.namespaceUri == _table),
        )
        .firstOrNull;
    String? right(String name) => allowed == null
        ? null
        : _attribute(allowed, name, allowed.namespaceUri);
    return SmlSheetProtection(
      nativeAttributes: {
        if (key.isNotEmpty) ...{
          'algorithmName': algorithm.isEmpty || algorithm.endsWith('sha1')
              ? 'SHA-1'
              : algorithm.endsWith('sha256')
              ? 'SHA-256'
              : algorithm,
          'hashValue': key,
          'saltValue': '',
          'spinCount': '0',
        },
        for (final (name, own) in OdsCellStyle.selections)
          if (right(name) == 'false') own: '1',
        for (final (name, own) in OdsCellStyle.permissions)
          if (right(name) == 'true') own: '0',
      },
    );
  }

  /// Frozen rows and columns, the zoom and the grid.
  static void _readSettings(XmlElement root, SmlWorkbook book) {
    Map<String, String> items(XmlElement element) => {
      for (final child in element.childElements)
        if (_is(child, 'config-item', _config))
          _attribute(child, 'name', _config) ?? '': child.text.trim(),
    };
    for (final map in _descendants(root, 'config-item-map-named', _config)) {
      if (_attribute(map, 'name', _config) != 'Tables') continue;
      for (final entry in map.childElements) {
        final name = _attribute(entry, 'name', _config);
        final sheet = name == null ? null : book.sheetByName(name);
        if (sheet == null) continue;
        final values = items(entry);
        int number(String name) => int.tryParse(values[name] ?? '') ?? 0;
        // 1 is a window that is split, and 2 one whose first part is frozen.
        if (number('HorizontalSplitMode') == 2) {
          sheet.freezeCols = number(
            'HorizontalSplitPosition',
          ).clamp(0, _maxColumns);
        }
        if (number('VerticalSplitMode') == 2) {
          sheet.freezeRows = number('VerticalSplitPosition').clamp(0, _maxRows);
        }
        if (sheet.freezeCols > 0 || sheet.freezeRows > 0) {
          sheet.importedFrozenPaneTopLeft = SmlCellRef(
            number('PositionRight').clamp(sheet.freezeCols, _maxColumns),
            number('PositionBottom').clamp(sheet.freezeRows, _maxRows),
          );
        }
        final zoom = number('ZoomValue');
        if (zoom >= 10 && zoom <= 400 && zoom != 100) {
          sheet.viewZoomPercent = zoom;
        }
        if (values['ShowGrid'] == 'false') sheet.viewShowGridlines = false;
      }
      final active = map.parent == null
          ? null
          : items(map.parent!)['ActiveTable'];
      final sheet = active == null ? null : book.sheetByName(active);
      if (sheet != null && book.sheets.length > 1) sheet.viewTabSelected = true;
      return;
    }
  }

  static void _copyCell(SmlCell source, SmlCell target) {
    target
      ..type = source.type
      ..value = source.value
      ..formula = source.formula
      ..styleIndex = source.styleIndex
      ..hasExplicitStyleIndex = source.hasExplicitStyleIndex
      ..horizontalAlign = source.horizontalAlign
      ..wrapText = source.wrapText
      ..fillRgb = source.fillRgb
      ..hasExplicitFillColorEdit = source.hasExplicitFillColorEdit
      ..fontRgb = source.fontRgb
      ..hasExplicitFontColorEdit = source.hasExplicitFontColorEdit
      ..fontBold = source.fontBold
      ..fontItalic = source.fontItalic
      ..fontSize = source.fontSize
      ..fontFamily = source.fontFamily
      ..locked = source.locked
      ..arrayMode = source.arrayMode
      ..hyperlink = source.hyperlink;
  }

  static Map<int, String> _readColumns(
    XmlElement table,
    SmlWorksheet sheet,
    Map<String, XmlElement> styles,
    _OdsBudget budget,
    double defaultColumnWidthPoints,
    double digitWidth,
  ) {
    final defaults = <int, String>{};
    var column = 0;
    for (final element in _members(table, 'table-column', const {
      'table-column-group',
      'table-columns',
      'table-header-columns',
    })) {
      final repeat = _repeat(element, 'number-columns-repeated');
      final style = _styleChain(
        styles,
        'table-column',
        _attribute(element, 'style-name', _table),
      );
      final width = _lengthToPoints(
        _property(style, 'table-column-properties', 'column-width', _style),
      );
      final cellStyle = _attribute(element, 'default-cell-style-name', _table);
      final visibility =
          _attribute(element, 'visibility', _table) ??
          _attribute(element, 'display', _table);
      final hidden =
          visibility == 'collapse' ||
          visibility == 'hidden' ||
          visibility == 'false';
      var outlineLevel = 0;
      XmlElement? ancestor = element.parent;
      while (ancestor != null && !_is(ancestor, 'table', _table)) {
        if (_is(ancestor, 'table-column-group', _table)) outlineLevel++;
        ancestor = ancestor.parent;
      }
      // Column definitions commonly include a full-sheet metadata tail. It
      // has no cells to preserve outside the admitted grid.
      final end = (column + repeat).clamp(0, _maxColumns);
      final count = (end - column).clamp(0, _maxColumns);
      if (width != null && width > 0) {
        // Retain the native Excel character units used by ODF producers so
        // an XLSX round trip does not apply a second pixel conversion.
        final chars = width * 96 / 72 / digitWidth;
        final defaultChars = defaultColumnWidthPoints * 96 / 72 / digitWidth;
        if ((chars - defaultChars).abs() > 0.05) {
          budget.dimensions(count);
          for (var i = 0; i < count; i++) {
            sheet.importColumnWidth(column + i, chars);
          }
        }
      }
      if ((hidden || outlineLevel > 0) && count > 0) {
        budget.dimensions(count);
        for (var i = 0; i < count; i++) {
          final properties = sheet.columnProperties[column + i] ??=
              <String, String>{};
          if (hidden) properties['hidden'] = '1';
          if (outlineLevel > 0) properties['outlineLevel'] = '$outlineLevel';
        }
      }
      if (count > 0 && _isWithin(element, 'table-header-columns')) {
        sheet.printTitleCols = SmlRange(
          sheet.printTitleCols?.start ?? SmlCellRef(column, 0),
          SmlCellRef(end - 1, 0),
        );
      }
      if (cellStyle != null && cellStyle != 'Default') {
        budget.dimensions(count);
        for (var i = 0; i < count; i++) {
          defaults[column + i] = cellStyle;
        }
      }
      column += repeat;
    }
    return defaults;
  }

  static void _addValidations(
    SmlWorksheet sheet,
    List<SmlRange> areas,
    _OdsValidation definition,
    _OdsBudget budget,
  ) {
    // Cells follow each other in rows. Those of one rule become blocks again.
    final blocks = <SmlRange>[];
    final open = <(int, int), int>{};
    for (var i = 0; i < areas.length; i++) {
      var area = areas[i];
      while (i + 1 < areas.length &&
          areas[i + 1].minRow == area.minRow &&
          areas[i + 1].minCol == area.maxCol + 1) {
        area = SmlRange(area.start, areas[++i].end);
      }
      final columns = (area.minCol, area.maxCol);
      final above = open[columns];
      if (above != null && blocks[above].maxRow + 1 == area.minRow) {
        blocks[above] = SmlRange(blocks[above].start, area.end);
      } else {
        open[columns] = blocks.length;
        blocks.add(area);
      }
    }
    final (:rule, :base) = definition;
    final from = base ?? blocks.first.start;
    for (final block in blocks) {
      String moved(String formula) =>
          formula.isEmpty ||
              rule.kind == SmlValidationKind.list && !rule.hasListFormula
          ? formula
          : FormulaRefShift.shift(
              formula,
              rows: block.minRow - from.row,
              columns: block.minCol - from.col,
            );
      budget.validation();
      sheet.validations.add(
        rule.copyWith(
          range: block,
          formula1: moved(rule.formula1),
          formula2: moved(rule.formula2),
        ),
      );
    }
  }

  static Map<String, _OdsValidation> _readValidationDefinitions(
    XmlElement table,
    _OdsBudget budget,
  ) {
    final definitions = <String, _OdsValidation>{};
    for (final validation in _descendants(
      table,
      'content-validation',
      _table,
    )) {
      final name = _attribute(validation, 'name', _table);
      if (name == null) continue;
      final condition = _attribute(validation, 'condition', _table) ?? '';
      final rule = _readValidationCondition(condition, budget.firstDay);
      if (rule == null) continue;
      rule
        ..allowBlank =
            _attribute(validation, 'allow-empty-cell', _table) != 'false'
        ..errorTitle = _attribute(validation, 'title', _table) ?? ''
        ..error = _attribute(validation, 'message', _table) ?? '';
      // Without a message, other values are accepted silently.
      rule.showErrorMessage =
          rule.errorTitle.isNotEmpty || rule.error.isNotEmpty;
      for (final child in validation.childElements) {
        final title = _attribute(child, 'title', _table) ?? '';
        final text = _text(child).trim();
        final shown = _attribute(child, 'display', _table) != 'false';
        if (_is(child, 'help-message', _table)) {
          rule
            ..promptTitle = title
            ..prompt = text
            ..showInputMessage = shown;
        } else if (_is(child, 'error-message', _table)) {
          rule
            ..errorTitle = title
            ..error = text
            ..errorStyle = switch (_attribute(child, 'message-type', _table)) {
              'warning' => 'warning',
              'information' => 'information',
              _ => 'stop',
            }
            ..showErrorMessage = shown;
        }
      }
      if (rule.kind == SmlValidationKind.any &&
          rule.promptTitle.isEmpty &&
          rule.prompt.isEmpty) {
        continue;
      }
      definitions[name] = (
        rule: rule,
        base: _baseCell(validation, 'base-cell-address', _table),
      );
    }
    return definitions;
  }

  /// What a condition such as `of:cell-content-is-whole-number() and
  /// cell-content-is-between(1,10)` allows. Null if it is not understood.
  static SmlDataValidation? _readValidationCondition(
    String condition,
    int firstDay,
  ) {
    SmlDataValidation made(
      SmlValidationKind kind, {
      SmlValidationOperator operator = SmlValidationOperator.between,
      String formula1 = '',
      String formula2 = '',
    }) => SmlDataValidation(
      range: SmlRange.parse('A1'),
      kind: kind,
      operator: operator,
      formula1: formula1,
      formula2: formula2,
    );
    // The prefix names the language of the formulas in it.
    final text = condition
        .trim()
        .replaceFirst(RegExp(r'^[A-Za-z][A-Za-z0-9]*:(?!:)'), '')
        .trim();
    if (text.isEmpty) return made(SmlValidationKind.any);
    final lower = text.toLowerCase();

    /// The arguments of the function that [name] begins.
    List<String>? arguments(String name, String separator) {
      final at = lower.indexOf(name);
      if (at < 0) return null;
      final end = text.lastIndexOf(')');
      final start = at + name.length;
      return end < start
          ? null
          : _splitArguments(text.substring(start, end), separator);
    }

    String? formula(String source) {
      try {
        return _translateFormula('of:=$source');
      } on OdsSheetFormatException {
        return null;
      }
    }

    if (lower.startsWith('is-true-formula(')) {
      final end = text.lastIndexOf(')');
      final start = 'is-true-formula('.length;
      final translated = end < start
          ? null
          : _translateFormula('of:=${text.substring(start, end).trim()}');
      return translated == null
          ? null
          : made(SmlValidationKind.custom, formula1: translated);
    }
    if (arguments('cell-content-is-in-list(', ';') case final entries?) {
      if (entries.length == 1) {
        final entry = entries.single;
        final source = entry.startsWith('[') && entry.endsWith(']')
            ? entry.substring(1, entry.length - 1)
            : entry;
        final address = source.startsWith('"')
            ? null
            : _odsRangeAddress(source.startsWith('.') ? 'x$source' : source);
        if (address != null) {
          final reference = formula('[$source]');
          if (reference == null) return null;
          final rule = made(SmlValidationKind.list, formula1: '=$reference');
          if (!source.startsWith('.')) rule.listSourceSheet = address.sheet;
          // Other references move along with the cell that the rule is for.
          if (RegExp(
            r'^[^:]*\$[A-Za-z]+\$[0-9]+(?::[^:]*\$[A-Za-z]+\$[0-9]+)?$',
          ).hasMatch(source)) {
            rule.listSourceRange = address.range;
          }
          return rule;
        }
        if (!entry.startsWith('"') &&
            entry.isNotEmpty &&
            double.tryParse(entry) == null) {
          final translated = formula(entry);
          return translated == null
              ? null
              : made(SmlValidationKind.list, formula1: '=$translated');
        }
      }
      final items = [
        for (final entry in entries)
          if (entry.length >= 2 && entry.startsWith('"') && entry.endsWith('"'))
            entry.substring(1, entry.length - 1).replaceAll('""', '"')
          else
            entry,
      ].where((item) => item.isNotEmpty);
      return items.isEmpty
          ? null
          : made(SmlValidationKind.list, formula1: items.join(','));
    }

    final SmlValidationKind kind;
    if (lower.startsWith('cell-content-is-whole-number()')) {
      kind = SmlValidationKind.whole;
    } else if (lower.startsWith('cell-content-is-decimal-number()')) {
      kind = SmlValidationKind.decimal;
    } else if (lower.startsWith('cell-content-is-date()')) {
      kind = SmlValidationKind.date;
    } else if (lower.startsWith('cell-content-is-time()')) {
      kind = SmlValidationKind.time;
    } else if (lower.startsWith('cell-content-text-length')) {
      kind = SmlValidationKind.textLength;
    } else {
      return null;
    }
    String? limit(String raw) {
      final source = raw.trim();
      if (source.isEmpty) return null;
      if (kind == SmlValidationKind.date) {
        final date = _validationDateValue(source);
        if (date != source) return '${int.parse(date) - firstDay}';
      }
      return double.tryParse(source) == null ? formula(source) : source;
    }

    for (final (name, operator) in const [
      ('-is-between(', SmlValidationOperator.between),
      ('-is-not-between(', SmlValidationOperator.notBetween),
    ]) {
      final limits = arguments(name, ',');
      if (limits == null) continue;
      if (limits.length != 2) return null;
      final from = limit(limits[0]);
      final to = limit(limits[1]);
      return from == null || to == null
          ? null
          : made(kind, operator: operator, formula1: from, formula2: to);
    }
    final comparison = RegExp(
      r'(?:cell-content|cell-content-text-length)\(\)\s*(>=|<=|<>|!=|>|<|=)(.*)$',
      dotAll: true,
    ).firstMatch(text);
    final value = comparison == null ? null : limit(comparison.group(2)!);
    if (value == null) return null;
    return made(
      kind,
      formula1: value,
      operator: switch (comparison!.group(1)!) {
        '>=' => SmlValidationOperator.greaterThanOrEqual,
        '<=' => SmlValidationOperator.lessThanOrEqual,
        '<>' || '!=' => SmlValidationOperator.notEqual,
        '>' => SmlValidationOperator.greaterThan,
        '<' => SmlValidationOperator.lessThan,
        _ => SmlValidationOperator.equal,
      },
    );
  }

  /// [text] at each [separator] that is not within quotes or brackets.
  static List<String> _splitArguments(String text, String separator) {
    final parts = <String>[];
    var start = 0;
    var depth = 0;
    String? quote;
    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (quote != null) {
        if (char == quote) quote = null;
      } else if (char == '"' || char == "'") {
        quote = char;
      } else if (char == '(' || char == '[' || char == '{') {
        depth++;
      } else if (char == ')' || char == ']' || char == '}') {
        depth--;
      } else if (char == separator && depth == 0) {
        parts.add(text.substring(start, i).trim());
        start = i + 1;
      }
    }
    return parts..add(text.substring(start).trim());
  }

  static String _validationDateValue(String raw) {
    final match = RegExp(
      r'^(\d{4})-(\d{1,2})-(\d{1,2})(?:[T ].*)?$',
    ).firstMatch(raw.trim());
    if (match == null) return raw;
    final date = DateTime.utc(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
    );
    final serial =
        date.difference(DateTime.utc(1899, 12, 30)).inMilliseconds / 86400000;
    return serial == serial.roundToDouble()
        ? serial.toStringAsFixed(0)
        : '$serial';
  }

  static void _readOdsNamedMetadata(
    XmlElement spreadsheet,
    SmlWorkbook book,
    _OdsBudget budget,
  ) {
    int? localScope(XmlElement element) {
      XmlElement? parent = element.parent;
      while (parent != null) {
        if (_is(parent, 'table', _table)) {
          final name = _attribute(parent, 'name', _table);
          if (name == null) return null;
          final index = book.sheets.indexWhere(
            (sheet) => sheet.name.toLowerCase() == name.toLowerCase(),
          );
          return index < 0 ? null : index;
        }
        parent = parent.parent;
      }
      return null;
    }

    for (final element in _descendants(spreadsheet, 'named-range', _table)) {
      final name = _attribute(element, 'name', _table);
      final address = _attribute(element, 'cell-range-address', _table);
      if (name == null || address == null) continue;
      if (name == 'Excel_BuiltIn_Print_Area') {
        final parsed = _odsRangeAddress(address);
        final sheet = parsed == null ? null : book.sheetByName(parsed.sheet);
        if (sheet != null && sheet.printArea == null) {
          sheet.printArea = parsed!.range;
        }
        continue;
      }
      if (name.startsWith('Excel_BuiltIn_') || name.startsWith('_xlnm.')) {
        continue;
      }
      final parsed = _odsRangeAddress(address);
      if (parsed == null || book.sheetByName(parsed.sheet) == null) continue;
      book.namedRanges.add(
        SmlNamedRange(
          name: name,
          sheetName: parsed.sheet,
          range: parsed.range,
          localSheetId: localScope(element),
        ),
      );
    }

    for (final element in _descendants(
      spreadsheet,
      'named-expression',
      _table,
    )) {
      final name = _attribute(element, 'name', _table);
      final expression = _attribute(element, 'expression', _table);
      if (name == null || expression == null) continue;
      if (name == 'Excel_BuiltIn_Print_Titles') {
        _applyOdsPrintTitles(book, expression);
        continue;
      }
      if (name.startsWith('Excel_BuiltIn_') || name.startsWith('_xlnm.')) {
        continue;
      }
      try {
        final translated = _translateFormula('of:=$expression', budget);
        if (translated == null || translated.isEmpty) continue;
        book.formulaNames.add(
          SmlFormulaName(
            name: name,
            formula: translated,
            localSheetId: localScope(element),
          ),
        );
      } on OdsSheetFormatException {
        // Unsupported expressions stay native rather than becoming invalid
        // XLSX defined names.
      }
    }

    for (final element in _descendants(spreadsheet, 'database-range', _table)) {
      final target = _attribute(element, 'target-range-address', _table);
      final parsed = _odsRangeAddress(target);
      final sheet = parsed == null ? null : book.sheetByName(parsed.sheet);
      if (sheet == null) continue;
      final condition = element.firstChild('filter', namespaceUri: _table);
      // Other ranges only have a name.
      final name = _attribute(element, 'name', _table) ?? '';
      if (condition == null &&
          name.isNotEmpty &&
          !name.startsWith('__Anonymous') &&
          _attribute(element, 'display-filter-buttons', _table) != 'true') {
        continue;
      }
      final filter = readOdsFilter(
        condition,
        sheet,
        parsed!.range,
        book.styles,
      );
      if (sheet.autoFilter == null) {
        sheet.autoFilter = filter;
      } else if (sheet.filterAt(filter.range.start) == null) {
        sheet.importedTableFilters.add(filter);
      }
    }
    for (final element in _descendants(
      spreadsheet,
      'data-pilot-table',
      _table,
    )) {
      final place = _odsRangeAddress(
        _attribute(element, 'target-range-address', _table),
      );
      final from = element.firstChild(
        'source-cell-range',
        namespaceUri: _table,
      );
      final source = from == null
          ? null
          : _odsRangeAddress(_attribute(from, 'cell-range-address', _table));
      if (place == null || source == null) continue;
      final sheet = book.sheetByName(place.sheet);
      final tab = book.sheetByName(source.sheet);
      if (sheet == null || tab == null) continue;
      final pivot = OdsPivots.read(
        element,
        sheet,
        place.range,
        tab,
        source.range,
      );
      if (pivot != null) sheet.pivots.add(pivot);
    }
  }

  static void _applyOdsPrintTitles(SmlWorkbook book, String expression) {
    for (final raw in expression.split(';')) {
      var token = raw.trim();
      if (token.startsWith('[') && token.endsWith(']')) {
        token = token.substring(1, token.length - 1);
      }
      final parts = token.split(':');
      if (parts.length != 2) continue;
      final left = parts[0].trim();
      final right = parts[1].trim();
      final dot = left.lastIndexOf('.');
      if (dot <= 0) continue;
      var sheetName = left.substring(0, dot);
      if (sheetName.startsWith('\$')) sheetName = sheetName.substring(1);
      if (sheetName.startsWith("'") && sheetName.endsWith("'")) {
        sheetName = sheetName
            .substring(1, sheetName.length - 1)
            .replaceAll("''", "'");
      }
      final start = left.substring(dot + 1).replaceAll('\$', '');
      var end = right.replaceAll('\$', '');
      if (end.startsWith('.')) end = end.substring(1);
      final sheet = book.sheetByName(sheetName);
      if (sheet == null) continue;
      final rowStart = int.tryParse(start);
      final rowEnd = int.tryParse(end);
      if (rowStart != null && rowEnd != null) {
        sheet.printTitleRows = SmlRange(
          SmlCellRef(0, rowStart - 1),
          SmlCellRef(0, rowEnd - 1),
        );
        continue;
      }
      final colStart = SmlCellRef.parse('${start}1').col;
      final colEnd = SmlCellRef.parse('${end}1').col;
      sheet.printTitleCols = SmlRange(
        SmlCellRef(colStart, 0),
        SmlCellRef(colEnd, 0),
      );
    }
  }

  static String? _timePeriodToken(String condition, String cellRef) {
    final ref = '[.$cellRef]';
    final formulas = <String, String>{
      'today': '$ref=TODAY()',
      'yesterday': '$ref=TODAY()-1',
      'tomorrow': '$ref=TODAY()+1',
      'last7Days': 'AND($ref>=TODAY()-6;$ref<=TODAY())',
      'thisWeek':
          'AND($ref>=TODAY()-WEEKDAY(TODAY();1)+1;'
          '$ref<=TODAY()-WEEKDAY(TODAY();1)+7)',
      'lastWeek':
          'AND($ref>=TODAY()-WEEKDAY(TODAY();1)-6;'
          '$ref<=TODAY()-WEEKDAY(TODAY();1))',
      'nextWeek':
          'AND($ref>=TODAY()-WEEKDAY(TODAY();1)+8;'
          '$ref<=TODAY()-WEEKDAY(TODAY();1)+14)',
      'thisMonth': 'AND(MONTH($ref)=MONTH(TODAY());YEAR($ref)=YEAR(TODAY()))',
      'lastMonth':
          'AND(MONTH($ref)=MONTH(EDATE(TODAY();-1));'
          'YEAR($ref)=YEAR(EDATE(TODAY();-1)))',
      'nextMonth':
          'AND(MONTH($ref)=MONTH(EDATE(TODAY();1));'
          'YEAR($ref)=YEAR(EDATE(TODAY();1)))',
    };
    for (final entry in formulas.entries) {
      if (condition == 'formula-is(${entry.value})') return entry.key;
    }
    return null;
  }

  static List<SmlConditionalRule> _readConditionalFormats(
    XmlElement table,
    Map<String, XmlElement> styles,
    _OdsBudget budget,
  ) {
    final rules = <SmlConditionalRule>[];
    for (final format in _descendants(table, 'conditional-format', _calcext)) {
      final ranges = [
        for (final target in _rangeList.allMatches(
          _attribute(format, 'target-range-address', _calcext) ?? '',
        ))
          ?_odsRangeAddress(target[0])?.range,
      ];
      if (ranges.isEmpty) continue;
      final range = ranges.first;
      final others = ranges.sublist(1);
      for (final scale in _descendants(format, 'color-scale', _calcext)) {
        final stops = <SmlColorScaleStop>[];
        for (final entry in _descendants(
          scale,
          'color-scale-entry',
          _calcext,
        )) {
          final color = _hex(_attribute(entry, 'color', _calcext));
          if (color == null) continue;
          final value =
              double.tryParse(_attribute(entry, 'value', _calcext) ?? '') ?? 0;
          stops.add(
            SmlColorScaleStop(
              type: _stopType(entry),
              value: value,
              colorRgb: color,
            ),
          );
        }
        if (stops.length >= 2) {
          rules.add(
            SmlConditionalRule(
              range: range,
              additionalRanges: others,
              kind: SmlConditionalKind.colorScale,
              colorScaleStops: List<SmlColorScaleStop>.unmodifiable(stops),
            ),
          );
        }
      }
      for (final icons in _descendants(format, 'icon-set', _calcext)) {
        final type =
            _attribute(icons, 'icon-set-type', _calcext) ?? '3TrafficLights1';
        final stops = <SmlColorScaleStop>[];
        for (final entry in _descendants(icons, 'formatting-entry', _calcext)) {
          stops.add(
            SmlColorScaleStop(
              type: _stopType(entry),
              value:
                  double.tryParse(_attribute(entry, 'value', _calcext) ?? '') ??
                  0,
              colorRgb: '638EC6',
            ),
          );
        }
        if (stops.isNotEmpty) {
          rules.add(
            SmlConditionalRule(
              range: range,
              additionalRanges: others,
              kind: SmlConditionalKind.iconSet,
              iconSetType: type,
              colorScaleStops: List<SmlColorScaleStop>.unmodifiable(stops),
            ),
          );
        }
      }
      for (final bar in _descendants(format, 'data-bar', _calcext)) {
        final stops = <SmlColorScaleStop>[];
        for (final entry in _descendants(bar, 'formatting-entry', _calcext)) {
          final value =
              double.tryParse(_attribute(entry, 'value', _calcext) ?? '') ?? 0;
          stops.add(
            SmlColorScaleStop(
              type: _stopType(entry),
              value: value,
              colorRgb: '638EC6',
            ),
          );
        }
        if (stops.length >= 2) {
          final color =
              _hex(_attribute(bar, 'positive-color', _calcext)) ?? '638EC6';
          rules.add(
            SmlConditionalRule(
              range: range,
              additionalRanges: others,
              kind: SmlConditionalKind.dataBar,
              colorScaleStops: List<SmlColorScaleStop>.unmodifiable(stops),
              dataBarColor: color,
            ),
          );
        }
      }
      final first = range.start.a1;
      for (final condition in format.childElements) {
        if (condition.namespaceUri != _calcext) continue;
        final dates = condition.localName == 'date-is';
        if (!dates && condition.localName != 'condition') continue;
        final value = _attribute(
          condition,
          dates ? 'date' : 'value',
          _calcext,
        )?.trim();
        final styleName = _attribute(
          condition,
          dates ? 'style' : 'apply-style-name',
          _calcext,
        );
        if (value == null || value.isEmpty || styleName == null) continue;
        final SmlConditionalKind kind;
        String formula;
        var formula2 = '';
        var rank = 10;
        final base = _baseCell(condition, 'base-cell-address', _calcext);

        /// [source] for the first cell of the rule.
        String translated(String source) {
          try {
            final formula = _translateFormula('of:=${source.trim()}') ?? '';
            return base == null
                ? formula
                : FormulaRefShift.shift(
                    formula,
                    rows: range.minRow - base.row,
                    columns: range.minCol - base.col,
                  );
          } on OdsSheetFormatException {
            return '';
          }
        }

        /// The text in the brackets of a condition.
        String text() {
          final inner = value
              .substring(value.indexOf('(') + 1, value.length - 1)
              .trim();
          return inner.length >= 2 &&
                  inner.startsWith('"') &&
                  inner.endsWith('"')
              ? inner.substring(1, inner.length - 1).replaceAll('""', '"')
              : inner;
        }

        String areas() =>
            [for (final area in ranges) _absolute(area)].join(',');
        if (dates) {
          final period = _datePeriods[value];
          final year = _years[value];
          if (period == null && year == null) continue;
          kind = period == null
              ? SmlConditionalKind.expression
              : SmlConditionalKind.timePeriod;
          formula = period ?? 'YEAR($first)=YEAR(TODAY())$year';
        } else if (value.startsWith('formula-is(') && value.endsWith(')')) {
          final period = _timePeriodToken(value, first);
          if (period != null) {
            kind = SmlConditionalKind.timePeriod;
            formula = period;
          } else {
            kind = SmlConditionalKind.expression;
            formula = translated(value.substring(11, value.length - 1));
          }
        } else if (value.startsWith('<>') || value.startsWith('!=')) {
          kind = SmlConditionalKind.notEqual;
          formula = translated(value.substring(2));
        } else if (value.startsWith('>=')) {
          kind = SmlConditionalKind.greaterOrEqual;
          formula = translated(value.substring(2));
        } else if (value.startsWith('<=')) {
          kind = SmlConditionalKind.lessOrEqual;
          formula = translated(value.substring(2));
        } else if (value.startsWith('>')) {
          kind = SmlConditionalKind.greaterThan;
          formula = translated(value.substring(1));
        } else if (value.startsWith('<')) {
          kind = SmlConditionalKind.lessThan;
          formula = translated(value.substring(1));
        } else if (value.startsWith('=')) {
          kind = SmlConditionalKind.equal;
          formula = translated(value.substring(1));
        } else if ((value.startsWith('between(') ||
                value.startsWith('not-between(')) &&
            value.endsWith(')')) {
          kind = value.startsWith('not-between(')
              ? SmlConditionalKind.notBetween
              : SmlConditionalKind.between;
          final inner = value.substring(
            value.indexOf('(') + 1,
            value.length - 1,
          );
          var bounds = _splitArguments(inner, ',');
          if (bounds.length != 2) bounds = _splitArguments(inner, ';');
          if (bounds.length != 2) continue;
          formula = translated(bounds[0]);
          formula2 = translated(bounds[1]);
          if (formula2.isEmpty) continue;
        } else if ((value.startsWith('begins-with(') ||
                value.startsWith('ends-with(')) &&
            value.endsWith(')')) {
          kind = value.startsWith('begins-with(')
              ? SmlConditionalKind.beginsWith
              : SmlConditionalKind.endsWith;
          formula = text();
        } else if (value.startsWith('contains-text(') && value.endsWith(')')) {
          kind = SmlConditionalKind.contains;
          formula = text();
        } else if (value.startsWith('not-contains-text(') &&
            value.endsWith(')')) {
          kind = SmlConditionalKind.expression;
          final quoted = text()
              .replaceAll('"', '""')
              .replaceAllMapped(RegExp(r'[~*?]'), (match) => '~${match[0]}');
          formula = 'ISERROR(SEARCH("$quoted",$first))';
        } else if (value == 'is-error' || value == 'is-no-error') {
          kind = SmlConditionalKind.expression;
          formula = value == 'is-error'
              ? 'ISERROR($first)'
              : 'NOT(ISERROR($first))';
        } else if (value == 'unique' && others.isEmpty) {
          kind = SmlConditionalKind.expression;
          formula = 'COUNTIF(${areas()},$first)=1';
        } else if (value == 'above-equal-average' ||
            value == 'below-equal-average') {
          kind = SmlConditionalKind.expression;
          formula =
              '$first${value.startsWith('above') ? '>=' : '<='}'
              'AVERAGE(${areas()})';
        } else if (value == 'duplicate') {
          kind = SmlConditionalKind.duplicate;
          formula = '';
        } else if (RegExp(
              r'^(top|bottom)-(elements|percent)\(([0-9]+)\)$',
            ).firstMatch(value)
            case final ranked?) {
          final direction = ranked.group(1)!;
          final isPercent = ranked.group(2) == 'percent';
          kind = switch ((direction, isPercent)) {
            ('top', false) => SmlConditionalKind.top,
            ('bottom', false) => SmlConditionalKind.bottom,
            ('top', true) => SmlConditionalKind.topPercent,
            _ => SmlConditionalKind.bottomPercent,
          };
          formula = '';
          rank = int.tryParse(ranked.group(3) ?? '') ?? 10;
        } else if (value == 'above-average') {
          kind = SmlConditionalKind.aboveAverage;
          formula = '';
        } else if (value == 'below-average') {
          kind = SmlConditionalKind.belowAverage;
          formula = '';
        } else {
          continue;
        }
        final needsFormula = switch (kind) {
          SmlConditionalKind.duplicate ||
          SmlConditionalKind.top ||
          SmlConditionalKind.bottom ||
          SmlConditionalKind.topPercent ||
          SmlConditionalKind.bottomPercent ||
          SmlConditionalKind.aboveAverage ||
          SmlConditionalKind.belowAverage => false,
          _ => true,
        };
        if (needsFormula && formula.isEmpty) continue;
        final style = _styleChain(styles, 'table-cell', styleName);
        final fill = _hex(
          _property(style, 'table-cell-properties', 'background-color', _fo),
        );
        final font = _hex(_property(style, 'text-properties', 'color', _fo));
        budget.conditional();
        rules.add(
          SmlConditionalRule(
            range: range,
            additionalRanges: others,
            kind: kind,
            formula: formula,
            formula2: formula2,
            rank: rank,
            fillRgb: fill ?? '',
            fontRgb: font ?? '',
          ),
        );
      }
    }
    return rules;
  }

  /// Addresses with spaces between them, and maybe in the names of the sheets.
  static final _rangeList = RegExp(r"(?:'(?:[^']|'')*'|[^\s'])+");

  static const _datePeriods = {
    'today': 'today',
    'yesterday': 'yesterday',
    'tomorrow': 'tomorrow',
    'last-7-days': 'last7Days',
    'this-week': 'thisWeek',
    'last-week': 'lastWeek',
    'next-week': 'nextWeek',
    'this-month': 'thisMonth',
    'last-month': 'lastMonth',
    'next-month': 'nextMonth',
  };

  static String _stopType(XmlElement entry) =>
      switch (_attribute(entry, 'type', _calcext)) {
        null => 'number',
        'auto-minimum' => 'minimum',
        'auto-maximum' => 'maximum',
        final type => type,
      };

  static const _years = {'this-year': '', 'last-year': '-1', 'next-year': '+1'};

  static SmlCellRef? _baseCell(XmlElement element, String name, String space) {
    final match = RegExp(
      r'\.\$?([A-Za-z]{1,3})\$?([0-9]{1,7})$',
    ).firstMatch(_attribute(element, name, space) ?? '');
    return match == null
        ? null
        : SmlCellRef.parse('${match.group(1)}${match.group(2)}');
  }

  static String _absolute(SmlRange range) => [range.start, range.end]
      .map(
        (ref) => ref.a1.replaceFirstMapped(
          RegExp('([A-Z]+)([0-9]+)'),
          (match) => '\$${match[1]}\$${match[2]}',
        ),
      )
      .join(':');

  /// The cells of an address like `Sheet.A1:Sheet.B2`.
  static ({String sheet, SmlRange range})? rangeAddress(String? raw) =>
      _odsRangeAddress(raw);

  static ({String sheet, SmlRange range})? _odsRangeAddress(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final text = raw.trim();
    final parts = text.split(':');
    if (parts.length > 2 || parts.isEmpty) return null;
    ({String sheet, String cell})? point(
      String value, {
      String? fallbackSheet,
    }) {
      var part = value.trim();
      if (part.startsWith('.') && fallbackSheet != null) {
        part = part.substring(1);
      }
      final dot = part.lastIndexOf('.');
      String sheetName;
      String cell;
      if (dot <= 0) {
        if (fallbackSheet == null) return null;
        sheetName = fallbackSheet;
        cell = part;
      } else {
        sheetName = part.substring(0, dot);
        cell = part.substring(dot + 1);
      }
      if (sheetName.startsWith('\$')) sheetName = sheetName.substring(1);
      if (sheetName.startsWith("'") && sheetName.endsWith("'")) {
        sheetName = sheetName
            .substring(1, sheetName.length - 1)
            .replaceAll("''", "'");
      }
      cell = cell.replaceAll('\$', '');
      if (!RegExp(r'^[A-Za-z]+[0-9]+$').hasMatch(cell)) return null;
      return (sheet: sheetName, cell: cell);
    }

    final start = point(parts[0]);
    if (start == null) return null;
    if (parts.length == 1) {
      final cell = SmlRange.parse('${start.cell}:${start.cell}');
      return (sheet: start.sheet, range: cell);
    }
    final end = point(parts[1], fallbackSheet: start.sheet);
    if (end == null || end.sheet != start.sheet) return null;
    return (
      sheet: start.sheet,
      range: SmlRange.parse('${start.cell}:${end.cell}'),
    );
  }

  static Iterable<({int column, int repeat, String? styleName})> _cellStyleRuns(
    int column,
    int repeat,
    String? defaultStyle,
    Map<int, String> columnDefaults,
    _OdsBudget budget,
  ) sync* {
    if (defaultStyle != null ||
        columnDefaults.isEmpty ||
        column >= _maxColumns) {
      yield (column: column, repeat: repeat, styleName: defaultStyle);
      return;
    }
    final end = column + repeat;
    final admittedEnd = end.clamp(0, _maxColumns);
    budget.styleWork(admittedEnd - column);
    var start = column;
    var styleName = columnDefaults[column];
    for (var next = column + 1; next < admittedEnd; next++) {
      final nextStyle = columnDefaults[next];
      if (nextStyle == styleName) continue;
      yield (column: start, repeat: next - start, styleName: styleName);
      start = next;
      styleName = nextStyle;
    }
    yield (column: start, repeat: admittedEnd - start, styleName: styleName);
    if (end > admittedEnd) {
      // Meaningful values in this tail still reach the grid refusal. Empty
      // padding does not allocate or iterate beyond the admitted columns.
      yield (column: admittedEnd, repeat: end - admittedEnd, styleName: null);
    }
  }

  static _OdsCellContent _readCellContent(
    XmlElement element,
    ZipReader zip,
    _OdsBudget budget,
    OdsShapes? shapes,
  ) {
    Object? value;
    final valueType = _attribute(element, 'value-type', _office);
    switch (valueType) {
      case 'float':
      case 'currency':
      case 'percentage':
        final number = double.tryParse(
          _attribute(element, 'value', _office) ?? '',
        );
        if (number == null || !number.isFinite) {
          throw const OdsSheetFormatException('Invalid ODS numeric value');
        }
        value = number;
      case 'date':
        final parsed = DateTime.tryParse(
          _attribute(element, 'date-value', _office) ?? '',
        );
        if (parsed == null) {
          throw const OdsSheetFormatException('Invalid ODS date');
        }
        value = _excelSerial(parsed) - budget.firstDay;
      case 'time':
        value = _odfDurationDays(_attribute(element, 'time-value', _office));
        if (value == null) {
          throw const OdsSheetFormatException('Invalid ODS time');
        }
      case 'boolean':
        value = switch (_attribute(element, 'boolean-value', _office)) {
          'true' || '1' => true,
          'false' || '0' => false,
          _ => throw const OdsSheetFormatException('Invalid ODS boolean'),
        };
      case 'string':
        // The attribute is empty for errors, whose name is only in the text.
        value = _attribute(element, 'value-type', _calcext) == 'error'
            ? _text(element)
            : _attribute(element, 'string-value', _office) ?? _text(element);
      case null:
        value = _text(element);
      default:
        throw OdsSheetFormatException('Unsupported ODS value type: $valueType');
    }
    if (value is String && value.length > 1024 * 1024) {
      throw const OdsSheetFormatException('ODS cell text limit');
    }
    if (value is String && value.isEmpty) value = null;
    final formula = _translateFormula(
      _attribute(element, 'formula', _table),
      budget,
    );
    return (
      value: value,
      formula: formula,
      valueType: valueType,
      annotation: _readAnnotation(element),
      images: _readImages(element, zip, budget, shapes),
      hyperlink: _readHyperlink(element),
    );
  }

  static String? _readHyperlink(XmlElement element) {
    final link = element.childElements
        .where((child) => child.namespaceUri == _textNs)
        .expand((child) => _descendants(child, 'a', _textNs))
        .firstOrNull;
    final href = link == null ? null : _attribute(link, 'href', _xlink);
    if (href == null || href.isEmpty) return null;
    if (href.startsWith('#')) {
      final target = href.substring(1);
      final dot = target.lastIndexOf('.');
      return target.isEmpty
          ? null
          : dot < 0
          ? target
          : '${target.substring(0, dot).replaceFirst(RegExp(r'^\$'), '')}!'
                '${target.substring(dot + 1)}';
    }
    return href;
  }

  /// The cell at a place on [sheet] in pixels, and the place within the cell.
  static (SmlCellRef, double, double) _cellAt(
    SmlWorksheet sheet,
    double x,
    double y,
    double width,
  ) {
    // Sheets from right to left count from the other side.
    final (left, top) = (
      x < 0 ? math.max(0.0, -x - width / .75) : x,
      math.max(0.0, y),
    );
    final (col, row) = (sheet.columnAt(left), sheet.rowAt(top));
    return (
      SmlCellRef(col, row),
      left - sheet.columnLeft(col),
      top - sheet.rowTop(row),
    );
  }

  static SmlDrawing _picture(_OdsImage image, SmlCellRef at) => SmlDrawing(
    visual: OfficeVisual(
      kind: OfficeVisualKind.picture,
      title: image.name,
      imageBytes: image.bytes,
      width: image.width,
      height: image.height,
    ),
    col: at.col,
    row: at.row,
    offsetX: image.x,
    offsetY: image.y,
  );

  static bool _isPicture(Uint8List bytes) =>
      OfficeMedia.of(bytes) != null;

  static List<_OdsImage> _readImages(
    XmlElement element,
    ZipReader zip,
    _OdsBudget budget,
    OdsShapes? shapes, {
    bool inCell = true,
  }) {
    final images = <_OdsImage>[
      for (final shape
          in shapes?.read(element, inCell: inCell) ?? const <OdsShape>[])
        (
          name: '',
          bytes: null,
          chart: null,
          shape: shape,
          order: shape.order,
          width: shape.width,
          height: shape.height,
          x: shape.x,
          y: shape.y,
        ),
    ];
    String? path(XmlElement? node) {
      if (node == null) return null;
      final href = _attribute(node, 'href', _xlink) ?? '';
      final path = href.startsWith('./')
          ? href.substring(2)
          : href.startsWith('/')
          ? href.substring(1)
          : href;
      return path.isEmpty ? null : path;
    }

    for (final frame in _descendants(element, 'frame', _drawing)) {
      final object = path(frame.firstChild('object', namespaceUri: _drawing));
      final picture = path(_descendants(frame, 'image', _drawing).firstOrNull);
      final place = (
        name: _attribute(frame, 'name', _drawing) ?? 'Picture',
        width: _lengthToPoints(_attribute(frame, 'width', _svg)),
        height: _lengthToPoints(_attribute(frame, 'height', _svg)),
        x: OdsShapes.length(_attribute(frame, 'x', _svg)) ?? 0,
        y: OdsShapes.length(_attribute(frame, 'y', _svg)) ?? 0,
      );
      // In a group, it is that of the group.
      int? order;
      for (
        XmlElement? node = frame;
        order == null && node != null && node.namespaceUri == _drawing;
        node = node.parent
      ) {
        order = int.tryParse(_attribute(node, 'z-index', _drawing) ?? '');
      }
      try {
        if (object != null && zip.contains('$object/content.xml')) {
          final root = _readXml(zip, '$object/content.xml', budget);
          if (OdsCharts.isChart(root)) {
            budget.image(0);
            images.add((
              name: place.name,
              bytes: null,
              chart: root,
              shape: null,
              order: order,
              width: place.width ?? 360,
              height: place.height ?? 180,
              x: place.x,
              y: place.y,
            ));
            continue;
          }
        }
        if (picture == null || !zip.contains(picture)) continue;
        final bytes = zip.read(picture, maxBytes: 8 * 1024 * 1024);
        // Other objects come with a picture that may be of a format of its own.
        if (bytes.isEmpty || object != null && !_isPicture(bytes)) continue;
        budget.image(bytes.length);
        images.add((
          name: place.name,
          bytes: bytes,
          chart: null,
          shape: null,
          order: order,
          width: place.width ?? 120,
          height: place.height ?? 90,
          x: place.x,
          y: place.y,
        ));
      } on Object {
        // A missing or oversized picture must not hide readable cell data.
      }
    }
    return images;
  }

  static _OdsAnnotation? _readAnnotation(XmlElement element) {
    Iterable<XmlElement> annotationNodes(XmlElement parent) sync* {
      for (final child in parent.childElements) {
        if (child.localName == 'annotation') yield child;
        yield* annotationNodes(child);
      }
    }

    final annotations = annotationNodes(element).toList();
    if (annotations.isEmpty) return null;
    if (annotations.length != 1 ||
        annotations.single.namespaceUri != _office ||
        annotations.single.parent != element) {
      throw const OdsSheetFormatException(
        'Multiple or foreign-namespace ODS annotations are not supported',
      );
    }
    final annotation = annotations.single;
    final creators = annotation.childElements
        .where((child) => child.localName == 'creator')
        .toList();
    if (creators.length > 1 ||
        creators.any((creator) => creator.namespaceUri != _dc)) {
      throw const OdsSheetFormatException(
        'Ambiguous or foreign-namespace ODS annotation author',
      );
    }
    final author = creators.firstOrNull?.text.trim();
    if (author != null && author.length > 1024 * 1024) {
      throw const OdsSheetFormatException('ODS annotation author limit');
    }
    return (
      text: _text(annotation),
      author: author == null || author.isEmpty ? 'CrispOffice' : author,
    );
  }

  static String? _translateFormula(String? raw, [_OdsBudget? budget]) {
    if (raw == null || raw.isEmpty) return null;
    if (raw.length > 1024 * 1024) {
      throw const OdsSheetFormatException('ODS formula length limit');
    }
    try {
      return OdsFormula.read(raw, external: budget?.external);
    } on FormatException catch (error) {
      throw OdsSheetFormatException(error.message);
    }
  }

  static double _excelSerial(DateTime value) {
    final epoch = DateTime.utc(1899, 12, 30);
    final civil = value.isUtc
        ? value
        : DateTime.utc(
            value.year,
            value.month,
            value.day,
            value.hour,
            value.minute,
            value.second,
            value.millisecond,
            value.microsecond,
          );
    return civil.difference(epoch).inMilliseconds / 86400000;
  }

  static double? _odfDurationDays(String? value) {
    if (value == null) return null;
    final match = RegExp(
      r'^PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d+)?)S)?$',
      caseSensitive: false,
    ).firstMatch(value);
    if (match == null) return null;
    final hours = double.tryParse(match.group(1) ?? '') ?? 0;
    final minutes = double.tryParse(match.group(2) ?? '') ?? 0;
    final seconds = double.tryParse(match.group(3) ?? '') ?? 0;
    return (hours * 3600 + minutes * 60 + seconds) / 86400;
  }

  static String _text(XmlElement element) {
    const maximumCharacters = 1024 * 1024;
    // UTF-8 uses at most three bytes per UTF-16 code unit. Preserve the existing
    // character limit for non-ASCII cells while bounding decoder allocations.
    final budget = OdfTextBudget(3 * maximumCharacters);
    final buffer = StringBuffer();
    var first = true;
    try {
      // Read the root's contents deliberately: callers also inspect covered
      // cells for rejection and decode an annotation's own story separately.
      // Nested hidden stories remain excluded by the shared ODF decoder.
      for (final child in element.childElements) {
        // Shapes lie over a cell, and have texts of their own.
        if (child.namespaceUri == _drawing) continue;
        for (final paragraph in readOdfParagraphs(
          child,
          budget,
          preserveLiteralWhitespace: true,
        )) {
          final separator = first ? 0 : 1;
          if (buffer.length + separator + paragraph.length >
              maximumCharacters) {
            throw const OdsSheetFormatException('ODS cell text limit');
          }
          if (!first) {
            budget.consume(1);
            buffer.write('\n');
          }
          buffer.write(paragraph);
          first = false;
        }
      }
    } on OdfTextLimitException {
      throw const OdsSheetFormatException('ODS cell text limit');
    } on FormatException catch (error) {
      throw OdsSheetFormatException('Invalid ODS cell text: ${error.message}');
    }
    return buffer.toString();
  }

  static int _repeat(
    XmlElement element,
    String name, {
    String namespace = _table,
  }) {
    final raw = _attribute(element, name, namespace);
    if (raw == null) return 1;
    final value = int.tryParse(raw);
    if (value == null || value < 1 || value > 1 << 30) {
      throw OdsSheetFormatException('Invalid ODS $name');
    }
    return value;
  }

  static bool _is(XmlElement element, String name, String namespace) =>
      element.localName == name && element.namespaceUri == namespace;

  static String? _attribute(
    XmlElement element,
    String name,
    String namespace,
  ) => element.getAttribute(name, namespaceUri: namespace);

  static List<XmlElement> _styleChain(
    Map<String, XmlElement> styles,
    String family,
    String? name,
  ) {
    final result = <XmlElement>[];
    final seen = <String>{};
    final defaultStyle = styles['$family:'];
    while (name != null) {
      if (!seen.add(name) || seen.length > 32) {
        throw const OdsSheetFormatException(
          'Cyclic or excessive ODS style inheritance',
        );
      }
      final style = styles['$family:$name'];
      if (style == null) break;
      result.add(style);
      name = _attribute(style, 'parent-style-name', _style);
    }
    // ODF default styles carry the document's Normal font and other fallback
    // properties; append them after the named chain so explicit styles win.
    if (defaultStyle != null) result.add(defaultStyle);
    return result;
  }

  static SmlHeaderFooter? _odsHeaderFooter(XmlElement master) {
    final headerFooter = SmlHeaderFooter();
    var found = false;
    void read(XmlElement container, {required bool header}) {
      final sections = <String, String>{};
      var hasRegion = false;
      for (final child in container.childElements) {
        if (child.localName.startsWith('region-')) {
          hasRegion = true;
          sections[child.localName.substring(7)] = _odsHeaderText(child);
        }
      }
      if (!hasRegion) {
        final text = _odsHeaderText(container);
        if (text.isNotEmpty) sections['center'] = text;
      }
      for (final entry in sections.entries) {
        final value = entry.value.trim();
        if (value.isEmpty) continue;
        found = true;
        switch (header ? entry.key : 'footer-${entry.key}') {
          case 'left':
            headerFooter.headerLeft = value;
          case 'center':
            headerFooter.headerCenter = value;
          case 'right':
            headerFooter.headerRight = value;
          case 'footer-left':
            headerFooter.footerLeft = value;
          case 'footer-center':
            headerFooter.footerCenter = value;
          case 'footer-right':
            headerFooter.footerRight = value;
        }
      }
    }

    for (final child in master.childElements) {
      if (_attribute(child, 'display', _style) == 'false') continue;
      if (child.localName == 'header') read(child, header: true);
      if (child.localName == 'footer') read(child, header: false);
    }
    return found ? headerFooter : null;
  }

  static String _odsHeaderText(XmlElement root) {
    final text = StringBuffer();
    var paragraphs = 0;
    void walk(XmlNode node) {
      if (node is XmlText) {
        text.write(node.text);
        return;
      }
      if (node is XmlCdata) {
        text.write(node.text);
        return;
      }
      if (node is! XmlElement) return;
      switch (node.localName) {
        case 'p':
          if (paragraphs++ > 0) text.write(' ');
          for (final child in node.children) {
            walk(child);
          }
        case 's':
          text.write(' ' * (int.tryParse(node.getAttribute('c') ?? '') ?? 1));
        case 'tab':
          text.write('\t');
        case 'line-break':
          text.write('\n');
        case 'page-number':
          text.write('&P');
        case 'page-count':
          text.write('&N');
        case 'date':
          text.write('&D');
        case 'time':
          text.write('&T');
        case 'sheet-name':
          text.write('&A');
        case 'title':
        case 'file-name':
          text.write('&F');
        default:
          for (final child in node.children) {
            walk(child);
          }
      }
    }

    walk(root);
    return text.toString().replaceAll(RegExp(r'[ \t]+'), ' ').trim();
  }

  static SmlPageSetup _odsPageSetup(XmlElement layout, XmlElement? master) {
    final setup = SmlPageSetup();
    final properties = layout.firstChild(
      'page-layout-properties',
      namespaceUri: _style,
    );
    if (properties == null) return setup;
    double? length(String name) {
      final points = _lengthToPoints(
        properties.getAttribute(name, namespaceUri: _fo),
      );
      return points == null ? null : points / 72;
    }

    setup.paperWidthIn = length('page-width') ?? setup.paperWidthIn;
    setup.paperHeightIn = length('page-height') ?? setup.paperHeightIn;
    setup.orientation =
        properties.getAttribute('print-orientation', namespaceUri: _style) ==
            'landscape'
        ? SmlPageOrientation.landscape
        : SmlPageOrientation.portrait;
    setup.marginLeftIn = length('margin-left') ?? setup.marginLeftIn;
    setup.marginRightIn = length('margin-right') ?? setup.marginRightIn;
    setup.marginTopIn = length('margin-top') ?? setup.marginTopIn;
    setup.marginBottomIn = length('margin-bottom') ?? setup.marginBottomIn;
    // The text in the margins has a place of its own within them.
    double? band(String name) {
      final box = layout
          .firstChild('$name-style', namespaceUri: _style)
          ?.firstChild('header-footer-properties', namespaceUri: _style);
      if (master == null || box == null) return null;
      final shown = master.firstChild(name, namespaceUri: _style);
      if (shown == null || _attribute(shown, 'display', _style) == 'false') {
        return null;
      }
      final points =
          _lengthToPoints(_attribute(box, 'min-height', _fo)) ??
          _lengthToPoints(_attribute(box, 'height', _svg));
      return points == null ? null : points / 72;
    }

    if (band('header') case final height?) {
      setup
        ..headerMarginIn = setup.marginTopIn
        ..marginTopIn += height;
    }
    if (band('footer') case final height?) {
      setup
        ..footerMarginIn = setup.marginBottomIn
        ..marginBottomIn += height;
    }
    final centered = properties.getAttribute(
      'table-centering',
      namespaceUri: _style,
    );
    setup
      ..centerHorizontally = centered == 'horizontal' || centered == 'both'
      ..centerVertically = centered == 'vertical' || centered == 'both'
      ..printAcrossThenDown =
          properties.getAttribute('print-page-order', namespaceUri: _style) ==
          'ltr';
    final scale = properties.getAttribute('scale-to', namespaceUri: _style);
    if (scale != null) {
      setup.scale =
          int.tryParse(scale.replaceAll(RegExp(r'[^0-9]'), '')) ?? setup.scale;
    }
    int? pages(String name) =>
        int.tryParse(properties.getAttribute(name, namespaceUri: _style) ?? '');
    final across = pages('scale-to-X');
    final down = pages('scale-to-Y');
    final total = pages('scale-to-pages');
    if ((across ?? 0) > 0 || (down ?? 0) > 0) {
      setup
        ..fitToPage = true
        ..fitToWidth = across ?? 0
        ..fitToHeight = down ?? 0;
    } else if (total == 1) {
      setup.fitToPage = true;
    }
    final firstPage = int.tryParse(
      properties.getAttribute('first-page-number', namespaceUri: _style) ?? '',
    );
    if (firstPage != null) {
      setup
        ..firstPageNumber = firstPage
        ..useFirstPageNumber = true;
    }
    final print = properties.getAttribute('print', namespaceUri: _style) ?? '';
    setup.printGridlines = print.contains('grid');
    setup.printHeadings = print.contains('headers');
    if (setup.paperWidthIn < setup.paperHeightIn) {
      // Keep the modeled orientation's paper dimensions stable for XLSX.
      if (setup.orientation == SmlPageOrientation.landscape) {
        final swap = setup.paperWidthIn;
        setup.paperWidthIn = setup.paperHeightIn;
        setup.paperHeightIn = swap;
      }
    }
    final width = setup.paperWidthIn;
    final height = setup.paperHeightIn;
    final short = width < height ? width : height;
    final long = width < height ? height : width;
    setup.paperSize = (short - 8.27).abs() < 0.2 && (long - 11.69).abs() < 0.2
        ? 9
        : (short - 8.5).abs() < 0.2 && (long - 11.0).abs() < 0.2
        ? 1
        : (short - 8.5).abs() < 0.2 && (long - 14.0).abs() < 0.2
        ? 5
        : (short - 11.69).abs() < 0.2 && (long - 16.54).abs() < 0.2
        ? 8
        : 9;
    return setup;
  }

  static String? _styleAttribute(List<XmlElement> styles, String name) {
    for (final style in styles) {
      final value = _attribute(style, name, _style);
      if (value != null) return value;
    }
    return null;
  }

  static String? _property(
    List<XmlElement> styles,
    String childName,
    String name,
    String namespace,
  ) {
    for (final style in styles) {
      final properties = style.firstChild(childName, namespaceUri: _style);
      final value = properties?.getAttribute(name, namespaceUri: namespace);
      if (value != null) return value;
    }
    return null;
  }

  static Iterable<XmlElement> _members(
    XmlElement root,
    String name,
    Set<String> wrappers,
  ) sync* {
    for (final child in root.childElements) {
      if (child.namespaceUri != _table) continue;
      if (child.localName == name) {
        yield child;
      } else if (wrappers.contains(child.localName)) {
        yield* _members(child, name, wrappers);
      }
    }
  }

  static Iterable<XmlElement> _descendants(
    XmlElement root,
    String name,
    String namespace,
  ) sync* {
    for (final child in root.childElements) {
      if (_is(child, name, namespace)) yield child;
      yield* _descendants(child, name, namespace);
    }
  }

  static bool _isBold(String? weight) {
    if (weight == null) return false;
    if (weight.toLowerCase() == 'bold') return true;
    final numeric = int.tryParse(weight);
    return numeric != null && numeric >= 600;
  }

  static String? _hex(String? raw) {
    final value = (raw ?? '').trim();
    if (value.isEmpty ||
        value.toLowerCase() == 'none' ||
        value.toLowerCase() == 'transparent') {
      return null;
    }
    final hex = value.startsWith('#') ? value.substring(1) : value;
    return RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(hex) ? hex.toUpperCase() : null;
  }

  static String? _family(String? raw) {
    final value = (raw ?? '').trim();
    if (value.isEmpty) return null;
    final first = value.split(',').first.trim();
    return first.replaceAll(RegExp(r'''^["']|["']$'''), '');
  }

  static SmlHAlign _align(String? raw) => switch (raw) {
    'center' => SmlHAlign.center,
    'right' || 'end' => SmlHAlign.right,
    'left' || 'start' => SmlHAlign.left,
    _ => SmlHAlign.general,
  };

  static double? _lengthToPoints(String? raw) {
    final match = RegExp(
      r'^\s*([0-9]+(?:\.[0-9]+)?)\s*(cm|mm|in|pt|pc|px)?\s*$',
      caseSensitive: false,
    ).firstMatch(raw ?? '');
    if (match == null) return null;
    final value = double.tryParse(match.group(1)!);
    if (value == null) return null;
    return switch ((match.group(2) ?? 'pt').toLowerCase()) {
      'cm' => value * 72 / 2.54,
      'mm' => value * 72 / 25.4,
      'in' => value * 72,
      'pc' => value * 12,
      'px' => value * 72 / 96,
      _ => value,
    };
  }
}

typedef _OdsLook = ({
  bool bold,
  bool italic,
  double? size,
  String? color,
  String? fill,
  SmlHAlign align,
  bool wrap,
  String? family,
  bool locked,
  bool visible,
  int index,
});

/// The looks of the cells of a file, each of which is worked out once.
class _OdsLooks {
  _OdsLooks(
    this.styles,
    this.numberStyles,
    this.fontFaces,
    this.engine,
    this.budget,
  );

  static const _style = OdsSheetReader._style;
  static const _fo = OdsSheetReader._fo;

  final Map<String, XmlElement> styles;
  final Map<String, XmlElement> numberStyles;
  final Map<String, String> fontFaces;
  final SmlStyleSheet engine;
  final _OdsBudget budget;
  final _known = <(String, String?), _OdsLook>{};

  /// The font of the style [chain], the nearest one first.
  String? family(List<XmlElement> chain) {
    for (final style in chain) {
      final text = style.firstChild('text-properties', namespaceUri: _style);
      final own = OdsSheetReader._family(
        text?.getAttribute('font-family', namespaceUri: _fo),
      );
      if (own != null) return own;
      final face = text?.getAttribute('font-name', namespaceUri: _style);
      if (face != null) return fontFaces[face] ?? face;
    }
    return null;
  }

  _OdsLook _look(String name, String? valueType) {
    final chain = OdsSheetReader._styleChain(styles, 'table-cell', name);
    String? property(String kind, String name, [String space = _fo]) =>
        OdsSheetReader._property(chain, kind, name, space);
    final bold = OdsSheetReader._isBold(
      property('text-properties', 'font-weight'),
    );
    final italic = OdsCellStyle.isItalic(chain);
    final size = OdsSheetReader._lengthToPoints(
      property('text-properties', 'font-size'),
    );
    final color = OdsSheetReader._hex(property('text-properties', 'color'));
    final fill = OdsSheetReader._hex(
      property('table-cell-properties', 'background-color'),
    );
    final align =
        property('table-cell-properties', 'text-align-source', _style) ==
            'value-type'
        ? SmlHAlign.general
        : OdsSheetReader._align(property('paragraph-properties', 'text-align'));
    final wrap = property('table-cell-properties', 'wrap-option') == 'wrap';
    final font = family(chain);
    final formatName = OdsSheetReader._styleAttribute(chain, 'data-style-name');
    final formatStyle = formatName == null ? null : numberStyles[formatName];
    final format = formatStyle == null
        ? switch (valueType) {
            'percentage' => '0.00%',
            'date' => 'yyyy-mm-dd',
            'time' => 'hh:mm:ss',
            _ => null,
          }
        : OdsNumberFormat.read(formatStyle, numberStyles);
    final borders = OdsCellStyle.borders(chain);
    final locked = OdsCellStyle.isLocked(chain);
    // xfFor searches existing style tables. Count that work before calling it,
    // as a large set of distinct imported styles otherwise makes this quadratic.
    budget.styleWork(
      engine.cellXfsAlign.length +
          engine.fillRgbs.length +
          engine.fontFamilies.length +
          1,
    );
    final base = engine.xfFor(
      align: align,
      fillRgb: fill ?? '',
      fillColorExplicit: fill != null,
      fontRgb: color ?? '',
      fontColorExplicit: color != null,
      bold: bold,
      italic: italic,
      size: size ?? 11,
      fontFamily: font ?? '',
      numFmtCode: format == 'General' ? null : format,
      wrapText: wrap,
    );
    return (
      bold: bold,
      italic: italic,
      size: size,
      color: color,
      fill: fill,
      align: align,
      wrap: wrap,
      family: font,
      locked: locked,
      visible:
          bold ||
          size != null ||
          color != null ||
          fill != null ||
          align != SmlHAlign.general ||
          wrap ||
          font != null ||
          format != null ||
          !locked ||
          borders.isNotEmpty,
      index: engine.xfWithDecorations(
        base,
        borders: borders,
        vertical: OdsCellStyle.vertical(chain),
        underline: OdsCellStyle.underline(chain),
        strike: OdsCellStyle.isStruck(chain),
        rotation: OdsCellStyle.rotation(chain),
        indent: OdsCellStyle.indentation(chain),
        locked: locked,
      ),
    );
  }

  SmlCell? cell(
    _OdsCellContent content,
    String? styleName, {
    required bool preserveEmptyStyle,
  }) {
    final (:value, :formula, :valueType, :annotation, :images, :hyperlink) =
        content;
    final blank =
        value == null &&
        formula == null &&
        annotation == null &&
        images.isEmpty;
    // The named Default style on empty spreadsheet padding is not cell data.
    if (blank &&
        hyperlink == null &&
        (styleName == null || styleName == 'Default')) {
      return null;
    }
    final look = _known[(styleName ?? 'Default', valueType)] ??= _look(
      styleName ?? 'Default',
      valueType,
    );
    // Inherited column/row defaults apply to real cells, but materializing
    // every cell of a 16k-column padding run would create millions of empty
    // cells. Only an explicit, non-default cell style can stand alone.
    if (blank && !(preserveEmptyStyle && look.visible)) return null;
    final cell = SmlCell(ref: const SmlCellRef(0, 0));
    if (value != null) {
      cell.value = value;
      cell.type = value is bool
          ? SmlCellType.boolean
          : value is num
          ? SmlCellType.number
          : SmlCellType.string;
    }
    if (formula != null) {
      cell.formula = formula;
      cell.type = SmlCellType.formula;
    }
    if (hyperlink != null) cell.hyperlink = hyperlink;
    cell
      ..fontBold = look.bold
      ..horizontalAlign = look.align
      ..wrapText = look.wrap
      ..locked = look.locked;
    if (look.italic) cell.fontItalic = true;
    if (look.size case final size?) cell.fontSize = size;
    if (look.color case final color?) cell.fontRgb = color;
    if (look.fill case final fill?) cell.fillRgb = fill;
    if (look.family case final family?) cell.fontFamily = family;
    cell
      ..styleIndex = look.index
      ..hasExplicitStyleIndex = true;
    return cell;
  }
}

/// Bounds are shared across sheets, so short repeated markup cannot expand to
/// hundreds of millions of cells or unbounded merge/dimension bookkeeping.
/// The copy that a file has of the cells of another one, in a table of its own
/// that is no sheet.
class _OtherCells {
  _OtherCells(this.url, this.path, this.sheet, this.table);

  final String url;

  /// The file as seen from the one with this table, if that is known.
  final String? path;
  final String sheet;
  final XmlElement table;

  static final _name = RegExp(r"^'((?:[^']|'')+)'#\$?(.+)$");

  /// Those in [table], or null for one that is a sheet.
  static _OtherCells? of(XmlElement table) {
    final source = table.firstChild(
      'table-source',
      namespaceUri: OdsSheetReader._table,
    );
    final name = source == null
        ? null
        : _name.firstMatch(
            OdsSheetReader._attribute(table, 'name', OdsSheetReader._table) ??
                '',
          );
    if (name == null) return null;
    final href = OdsSheetReader._attribute(
      source!,
      'href',
      OdsSheetReader._xlink,
    );
    return _OtherCells(
      name[1]!.replaceAll("''", "'"),
      href == null || href.contains(':')
          ? null
          : href.startsWith('../')
          ? href.substring(3)
          : href,
      OdsSheetReader._attribute(source, 'table-name', OdsSheetReader._table) ??
          name[2]!,
      table,
    );
  }

  /// Gives [book] the values.
  void read(SmlWorkbook book, ZipReader zip, _OdsBudget budget) {
    final number = budget.externalWithCells(url);
    final known = budget.externals[number - 1];
    if (path case final path?
        when SmlExternalBook(path).address == known.target) {
      budget.externals[number - 1] = SmlExternalBook(
        path,
        sheets: known.sheets,
      );
    }
    final sheets = budget.externals[number - 1].sheets;
    final key = sheet.toLowerCase();
    if (!sheets.any((name) => name.toLowerCase() == key)) sheets.add(sheet);
    var row = 0;
    for (final line in OdsSheetReader._descendants(
      table,
      'table-row',
      OdsSheetReader._table,
    )) {
      final rows = OdsSheetReader._repeat(line, 'number-rows-repeated');
      var col = 0;
      for (final cell in line.childElements) {
        if (cell.localName != 'table-cell' ||
            cell.namespaceUri != OdsSheetReader._table) {
          continue;
        }
        final cols = OdsSheetReader._repeat(cell, 'number-columns-repeated');
        final value = OdsSheetReader._readCellContent(
          cell,
          zip,
          budget,
          null,
        ).value;
        if (value != null) {
          budget.cells(rows * cols);
          final failed =
              OdsSheetReader._attribute(
                cell,
                'value-type',
                OdsSheetReader._calcext,
              ) ==
              'error';
          for (var r = row; r < row + rows; r++) {
            for (var c = col; c < col + cols; c++) {
              book.externalCellValues[(number, key, SmlCellRef(c, r).a1)] =
                  failed ? FormulaErrorValue('$value') : value;
            }
          }
        }
        col += cols;
      }
      row += rows;
    }
  }
}

class _OdsBudget {
  /// The other files whose cells formulas use.
  final externals = <SmlExternalBook>[];

  /// The number of the file at [url] in formulas.
  int external(String url) {
    final known = externals.indexWhere((book) => book.address == url);
    if (known >= 0) return known + 1;
    externals.add(SmlExternalBook(url));
    return externals.length;
  }

  /// That of the file at [url] whose cells are here. LibreOffice can write
  /// another folder for them than formulas have.
  int externalWithCells(String url) {
    String name(String url) => url.substring(url.lastIndexOf('/') + 1);
    if (externals.any((book) => book.address == url)) return external(url);
    final alike = [
      for (final (index, book) in externals.indexed)
        if (name(book.target) == name(url)) index + 1,
    ];
    return alike.length == 1 ? alike.single : external(url);
  }

  int _cells = 0;
  int _comments = 0;
  int _dimensions = 0;
  int _merges = 0;
  int _xmlBytes = 0;
  int _xmlEvents = 0;
  int _cellText = 0;
  int _styleWork = 0;
  int _mergeCoverageWork = 0;
  int _imageBytes = 0;
  int _images = 0;
  int _conditionalFormats = 0;
  int _validations = 0;

  /// The number that the first day of the workbook has when days are counted
  /// from 1900: other than 0 if it counts them from 1904.
  int firstDay = 0;

  void comments(int count) {
    if (count > 10000 - _comments) {
      throw const OdsSheetFormatException('ODS comment limit (10000)');
    }
    _comments += count;
  }

  void cells(int count) {
    if (count > 200000 - _cells) {
      throw const OdsSheetFormatException(
        'ODS materialized cell limit (200000)',
      );
    }
    _cells += count;
  }

  void dimensions(int count) {
    if (count > 200000 - _dimensions) {
      throw const OdsSheetFormatException('ODS dimension limit (200000)');
    }
    _dimensions += count;
  }

  void cellText(int count) {
    if (count > 8 * 1024 * 1024 - _cellText) {
      throw const OdsSheetFormatException(
        'ODS expanded cell text limit (8 MiB)',
      );
    }
    _cellText += count;
  }

  void styleWork(int count) {
    if (count > 4000000 - _styleWork) {
      throw const OdsSheetFormatException('ODS style work limit');
    }
    _styleWork += count;
  }

  void validation() {
    if (++_validations > 10000) {
      throw const OdsSheetFormatException('ODS validation limit (10000)');
    }
  }

  void conditional() {
    if (++_conditionalFormats > 1000) {
      throw const OdsSheetFormatException(
        'ODS conditional format limit (1000)',
      );
    }
  }

  void image(int bytes) {
    if (++_images > 1000) {
      throw const OdsSheetFormatException('ODS image limit (1000)');
    }
    if (bytes > 32 * 1024 * 1024 - _imageBytes) {
      throw const OdsSheetFormatException('ODS image byte limit (32 MiB)');
    }
    _imageBytes += bytes;
  }

  void mergeCoverage(int count) {
    if (count > 4000000 - _mergeCoverageWork) {
      throw const OdsSheetFormatException('ODS merge coverage work limit');
    }
    _mergeCoverageWork += count;
  }

  void merge() {
    if (++_merges > 1000) {
      throw const OdsSheetFormatException('ODS merge limit (1000)');
    }
  }

  void xml(int count) {
    if (count > 64 * 1024 * 1024 - _xmlBytes) {
      throw const OdsSheetFormatException('ODS XML byte limit (64 MiB)');
    }
    _xmlBytes += count;
  }

  void xmlEvent() {
    if (++_xmlEvents > 500000) {
      throw const OdsSheetFormatException('ODS XML event limit (500000)');
    }
  }
}
