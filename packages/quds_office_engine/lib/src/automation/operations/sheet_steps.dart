import 'dart:convert';
import 'dart:math' as math;

import 'package:quds_office_engine/quds_office_engine.dart';

import 'step_input.dart';

const _formatFields = <String>[
  'bold',
  'italic',
  'color',
  'fill',
  'size',
  'font',
  'alignment',
  'wrap',
  'numberFormat',
  'underline',
  'strike',
  'verticalAlignment',
];

const sheetOperations = <String, List<String>>{
  'cellValue': ['sheet', 'cell', 'value'],
  'cellFormula': ['sheet', 'cell', 'formula'],
  'cellFormat': ['sheet', 'cell', ..._formatFields],
  'rangeValues': ['sheet', 'cell', 'values'],
  'rangeFormula': ['sheet', 'range', 'formula'],
  'rangeFormat': ['sheet', 'range', ..._formatFields],
  'numberFormat': ['sheet', 'range', 'format'],
  'rangeClear': ['sheet', 'range', 'what'],
  'mergeCells': ['sheet', 'range', 'center'],
  'unmergeCells': ['sheet', 'range'],
  'freeze': ['sheet', 'rows', 'columns'],
  'renameSheet': ['sheet', 'name'],
  'sheetOrder': ['sheet', 'to'],
  'sheetAdd': ['name', 'index'],
  'sheetDelete': ['sheet'],
  'sheetCopy': ['sheet', 'name', 'index'],
  'sheetHidden': ['sheet', 'hidden'],
  'sheetTabColor': ['sheet', 'color'],
  'rowHeight': ['sheet', 'row', 'height', 'unit'],
  'columnWidth': ['sheet', 'column', 'width', 'unit'],
  'rowsInsert': ['sheet', 'at', 'count'],
  'rowsDelete': ['sheet', 'at', 'count'],
  'columnsInsert': ['sheet', 'at', 'count'],
  'columnsDelete': ['sheet', 'at', 'count'],
  'sort': ['sheet', 'range', 'column', 'ascending', 'header'],
  'autoFilter': ['sheet', 'range'],
  'dataValidation': [
    'sheet',
    'range',
    'kind',
    'operator',
    'formula1',
    'formula2',
    'values',
    'source',
    'allowBlank',
    'prompt',
    'error',
  ],
  'conditionalFormat': [
    'sheet',
    'range',
    'kind',
    'operator',
    'formula',
    'formula2',
    'fill',
    'color',
    'rank',
    'colors',
  ],
  'definedName': ['name', 'sheet', 'range'],
  'cellComment': ['sheet', 'cell', 'text', 'author'],
  'cellHyperlink': ['sheet', 'cell', 'url'],
  'findReplace': [
    'sheet',
    'find',
    'replace',
    'matchCase',
    'wholeCell',
    'regex',
    'inFormulas',
    'limit',
  ],
  'printArea': ['sheet', 'range'],
  'chartAdd': ['sheet', 'range', 'kind', 'title', 'anchor'],
  'rangeBorder': ['sheet', 'range', 'edges', 'style', 'color'],
  'pivot': [
    'sheet',
    'range',
    'rows',
    'columns',
    'values',
    'aggregate',
    'target',
    'targetCell',
  ],
};

const _maxCellText = 32767;
const _maxFormula = 8192;
final _a1 = RegExp(r'^\$?[A-Za-z]{1,3}\$?[0-9]{1,7}$');

SmlCellRef _cell(String value) {
  if (!_a1.hasMatch(value)) {
    throw ArgumentError('Invalid A1 cell reference: $value');
  }
  final ref = SmlCellRef.parse(value);
  if (ref.row < 0 ||
      ref.row >= SmlWorksheet.excelRowCount ||
      ref.col < 0 ||
      ref.col >= SmlWorksheet.excelColumnCount) {
    throw ArgumentError('Cell outside Excel bounds: $value');
  }
  return ref;
}

/// A normalized (top-left to bottom-right) range within Excel's grid.
SmlRange _range(String value) {
  final parts = value.split(':');
  if (parts.length > 2) throw ArgumentError('Invalid cell range: $value');
  final a = _cell(parts.first);
  final b = _cell(parts.last);
  return SmlRange(
    SmlCellRef(math.min(a.col, b.col), math.min(a.row, b.row)),
    SmlCellRef(math.max(a.col, b.col), math.max(a.row, b.row)),
  );
}

/// A required `range` argument which may be null (meaning "clear").
SmlRange? _optionalRange(StepInput s, String op) {
  if (!s.has('range')) {
    throw ArgumentError('$op requires range (null clears)');
  }
  final value = s.values['range'];
  return value == null ? null : _range(s.string('range'));
}

String _text(StepInput s, String key, {required int max, String? fallback}) {
  final value = s.string(key, fallback: fallback);
  if (value.length > max) {
    throw ArgumentError('$key must be at most $max characters');
  }
  return value;
}

// Formula length and complexity are bounded by the save-time preflight;
// validation formulas, which it does not visit, pass an explicit [max].
String _formulaText(StepInput s, String key, {int? max}) {
  var formula = s.string(key).trim();
  if (formula.startsWith('=')) formula = formula.substring(1);
  if (formula.isEmpty) throw ArgumentError('$key must not be empty');
  if (max != null && formula.length > max) {
    throw ArgumentError('$key must be at most $max characters');
  }
  return formula;
}

T _choice<T extends Enum>(StepInput s, String key, Map<String, T> options) {
  final name = s.string(key);
  final value = options[name];
  if (value == null) {
    throw ArgumentError('$key must be one of: ${options.keys.join(', ')}');
  }
  return value;
}

String _optionalColor(StepInput s, String key) =>
    s.values[key] == null ? '' : s.color(key);

int _rows(SmlRange range) => range.maxRow - range.minRow + 1;
int _cols(SmlRange range) => range.maxCol - range.minCol + 1;

bool _within(SmlRange inner, SmlRange outer) =>
    inner.minRow >= outer.minRow &&
    inner.maxRow <= outer.maxRow &&
    inner.minCol >= outer.minCol &&
    inner.maxCol <= outer.maxCol;

String _letters(int col) =>
    SmlCellRef(col, 0).a1.replaceAll(RegExp(r'[0-9]'), '');

// Names are resolved by the shared handler at execution time, including after
// a prior rename or reorder. Native integer selectors remain zero-based.
SmlWorksheet _sheet(SmlWorkbook book, StepInput input) {
  final selector = input.values['sheet'];
  if (selector is! String) {
    return input.item('sheet', book.sheets, fallback: 0);
  }
  final name = selector.toLowerCase();
  final matches = book.sheets.where(
    (sheet) => sheet.name.toLowerCase() == name,
  );
  final iterator = matches.iterator;
  if (!iterator.moveNext()) {
    throw ArgumentError('No worksheet named: $selector');
  }
  final sheet = iterator.current;
  if (iterator.moveNext()) {
    throw ArgumentError('Ambiguous worksheet name: $selector');
  }
  return sheet;
}

List<List<Object?>> _matrix(Object? value) {
  if (value is! List || value.isEmpty) {
    throw ArgumentError('values must be a non-empty array of row arrays');
  }
  if (value.length > SmlWorksheet.excelRowCount) {
    throw ArgumentError('values has more rows than a worksheet');
  }
  return <List<Object?>>[
    for (final row in value)
      if (row is List && row.length <= SmlWorksheet.excelColumnCount)
        row.cast<Object?>()
      else
        throw ArgumentError(
          'values rows must be arrays of at most '
          '${SmlWorksheet.excelColumnCount} cells',
        ),
  ];
}

int _cellCount(Iterable<SmlWorksheet> sheets) {
  var count = 0;
  for (final sheet in sheets) {
    for (final row in sheet.rows.values) {
      count += row.cells.length;
    }
  }
  return count;
}

/// The rows and columns of cell work an operation may visit, charged against
/// the caller's cumulative budget before the operation runs.
(int, int) sheetOperationWork(SmlWorkbook book, Map<String, Object?> values) {
  final s = StepInput(values);
  final op = s.string('op');
  (int, int) area() {
    final range = _range(s.string('range'));
    return (_rows(range), _cols(range));
  }

  switch (op) {
    case 'mergeCells' ||
        'rangeFormula' ||
        'rangeFormat' ||
        'numberFormat' ||
        'sort' ||
        'chartAdd' ||
        'rangeBorder' ||
        'pivot':
      return area();
    case 'rangeClear':
      final (rows, columns) = area();
      final existing = _cellCount([_sheet(book, s)]);
      return rows * columns <= existing ? (rows, columns) : (existing, 1);
    case 'rangeValues':
      final matrix = _matrix(values['values']);
      return (matrix.length, matrix.map((row) => row.length).fold(1, math.max));
    case 'rowsInsert' ||
        'rowsDelete' ||
        'columnsInsert' ||
        'columnsDelete' ||
        'sheetDelete':
      return (_cellCount(book.sheets), 1);
    case 'sheetCopy':
      return (_cellCount([_sheet(book, s)]), 1);
    case 'findReplace':
      return (_cellCount(s.has('sheet') ? [_sheet(book, s)] : book.sheets), 1);
  }
  return (1, 1);
}

void applySheetStep(SmlWorkbook book, Map<String, Object?> values) {
  final s = StepInput(values);
  final op = s.string('op');
  final fields = sheetOperations[op];
  if (fields == null) throw ArgumentError('Unknown XLSX operation: $op');
  s.fields(fields);
  final sheet = _sheet(book, s);
  SmlCell cell() => sheet.cell(_cell(s.string('cell')));
  switch (op) {
    case 'cellValue':
      if (!s.has('value')) throw ArgumentError('cellValue requires value');
      _setValue(cell(), values['value'], formulas: false);
    case 'cellFormula':
      cell()
        ..type = SmlCellType.formula
        ..formula = _formulaText(s, 'formula')
        ..value = null;
    case 'cellFormat':
      _format(book, [cell()], s);
    case 'rangeValues':
      final start = _cell(s.string('cell'));
      final matrix = _matrix(values['values']);
      final width = matrix.map((row) => row.length).fold(0, math.max);
      if (start.row + matrix.length > SmlWorksheet.excelRowCount ||
          start.col + width > SmlWorksheet.excelColumnCount) {
        throw ArgumentError('values extend beyond the worksheet');
      }
      for (final value in matrix.expand((row) => row)) {
        _checkScalar(value);
      }
      for (var r = 0; r < matrix.length; r++) {
        for (var c = 0; c < matrix[r].length; c++) {
          _setValue(
            sheet.cell(SmlCellRef(start.col + c, start.row + r)),
            matrix[r][c],
            formulas: true,
          );
        }
      }
    case 'rangeFormula':
      final range = _range(s.string('range'));
      final formula = _formulaText(s, 'formula');
      for (final ref in range.cells) {
        sheet.cell(ref)
          ..type = SmlCellType.formula
          ..formula = FormulaRefShift.shift(
            formula,
            rows: ref.row - range.minRow,
            columns: ref.col - range.minCol,
          )
          ..value = null;
      }
    case 'rangeFormat':
      _format(book, _rangeCells(sheet, _range(s.string('range'))), s);
    case 'numberFormat':
      final code = _numberFormatCode(s, 'format');
      for (final target in _rangeCells(sheet, _range(s.string('range')))) {
        _setNumberFormat(book, target, code);
      }
    case 'rangeClear':
      _clear(book, sheet, _range(s.string('range')), s);
    case 'mergeCells':
      final range = _range(s.string('range'));
      if (range.isSingleCell) {
        throw ArgumentError('Merge needs at least two cells');
      }
      final origin = sheet.cell(range.start);
      final align = origin.horizontalAlign;
      sheet.mergeAndCenter(range);
      if (!s.boolean('center', fallback: true)) origin.horizontalAlign = align;
    case 'unmergeCells':
      sheet.unmerge(_range(s.string('range')));
    case 'freeze':
      if (s.has('rows')) {
        sheet.freezeRows = s.integer(
          'rows',
          max: SmlWorksheet.excelRowCount - 1,
        );
      }
      if (s.has('columns')) {
        sheet.freezeCols = s.integer(
          'columns',
          max: SmlWorksheet.excelColumnCount - 1,
        );
      }
    case 'renameSheet':
      SheetRename.rename(book, sheet, s.string('name'));
    case 'sheetOrder':
      final at = s.integer('to', max: book.sheets.length - 1);
      _reorder(book, () {
        book.sheets.remove(sheet);
        book.sheets.insert(at, sheet);
      });
    case 'sheetAdd':
      final name = _newSheetName(book, s);
      final at = s.integer(
        'index',
        fallback: book.sheets.length,
        max: book.sheets.length,
      );
      _reorder(
        book,
        () => book.sheets.insert(
          at,
          SmlWorksheet(name: name, sheetId: _nextSheetId(book)),
        ),
      );
    case 'sheetDelete':
      _deleteSheet(book, sheet);
    case 'sheetCopy':
      final name = _newSheetName(book, s);
      final at = s.integer(
        'index',
        fallback: book.sheets.indexOf(sheet) + 1,
        max: book.sheets.length,
      );
      final copy = _copySheet(sheet, name, _nextSheetId(book));
      _reorder(book, () => book.sheets.insert(at, copy));
    case 'sheetHidden':
      final hidden = s.boolean('hidden');
      if (hidden &&
          !book.sheets.any(
            (other) => !identical(other, sheet) && !other.hidden,
          )) {
        throw ArgumentError('A workbook must keep at least one visible sheet');
      }
      sheet.hidden = hidden;
      if (hidden && sheet.viewTabSelected == true) {
        sheet.viewTabSelected = false;
        book.sheets.firstWhere((other) => !other.hidden).viewTabSelected = true;
      }
    case 'sheetTabColor':
      sheet.tabColorRgb = s.values['color'] == null ? null : s.color('color');
    case 'rowHeight':
      final row = s.integer('row', max: SmlWorksheet.excelRowCount - 1);
      final unit = s.string('unit', fallback: 'px');
      final height = s.number('height', min: 0);
      final px = switch (unit) {
        'px' => height,
        'pt' => SmlWorksheet.rowHeightFromExcel(height),
        _ => throw ArgumentError('unit must be px or pt'),
      };
      if (px < SmlWorksheet.minRowHeightPx ||
          px > SmlWorksheet.maxRowHeightPx) {
        throw ArgumentError('height must be 8..409 px (6..306.75 pt)');
      }
      sheet.rowHeights[row] = px;
    case 'columnWidth':
      final column = s.integer(
        'column',
        max: SmlWorksheet.excelColumnCount - 1,
      );
      final unit = s.string('unit', fallback: 'px');
      final width = s.number('width', min: 0);
      final px = switch (unit) {
        'px' => width,
        'chars' => SmlWorksheet.columnWidthFromExcel(
          width,
          maximumDigitWidth: sheet.maximumDigitWidthPx,
        ),
        _ => throw ArgumentError('unit must be px or chars'),
      };
      if (px < SmlWorksheet.minColumnWidthPx ||
          px > SmlWorksheet.maxColumnWidthPx) {
        throw ArgumentError('width must be 8..800 px');
      }
      sheet.columnWidths[column] = px;
    case 'rowsInsert' || 'rowsDelete' || 'columnsInsert' || 'columnsDelete':
      final rows = op.startsWith('rows');
      final limit = rows
          ? SmlWorksheet.excelRowCount
          : SmlWorksheet.excelColumnCount;
      final at = s.integer('at', max: limit - 1);
      final count = s.integer('count', fallback: 1, min: 1, max: limit - at);
      _shiftStructure(
        book,
        sheet,
        rows: rows,
        at: at,
        count: count,
        delete: op.endsWith('Delete'),
      );
    case 'sort':
      _sort(sheet, s);
    case 'autoFilter':
      final range = _optionalRange(s, op);
      sheet.autoFilter = range == null ? null : SmlAutoFilter(range: range);
    case 'printArea':
      sheet.printArea = _optionalRange(s, op);
    case 'dataValidation':
      _validation(book, sheet, s);
    case 'conditionalFormat':
      _conditional(sheet, s);
    case 'definedName':
      _definedName(book, sheet, s);
    case 'cellComment':
      final ref = _cell(s.string('cell'));
      final text = _text(s, 'text', max: _maxCellText);
      final author = _text(s, 'author', max: 255, fallback: 'CrispOffice');
      sheet.comments.removeWhere((comment) => comment.ref.a1 == ref.a1);
      if (text.isNotEmpty) {
        sheet.comments.add(SmlComment(ref: ref, text: text, author: author));
      }
    case 'cellHyperlink':
      final ref = _cell(s.string('cell'));
      final url = _hyperlink(_text(s, 'url', max: 2083));
      if (url == null) {
        sheet.cellOrNull(ref)?.hyperlink = null;
      } else {
        sheet.cell(ref).hyperlink = url;
      }
    case 'findReplace':
      _findReplace(book, s.has('sheet') ? [sheet] : book.sheets, s);
    case 'chartAdd':
      _chart(book, sheet, s);
    case 'rangeBorder':
      _border(book, sheet, s);
    case 'pivot':
      _pivot(book, sheet, s);
  }
}

void _checkScalar(Object? value) {
  if (value != null && value is! String && value is! num && value is! bool) {
    throw ArgumentError('Cell value must be scalar or null');
  }
  if (value is num && !value.isFinite) {
    throw ArgumentError('Cell value must be finite');
  }
  if (value is String && value.length > _maxCellText) {
    throw ArgumentError('Cell text must be at most $_maxCellText characters');
  }
}

/// Writes a scalar; with [formulas], text starting with `=` is a formula.
void _setValue(SmlCell target, Object? value, {required bool formulas}) {
  _checkScalar(value);
  if (formulas && value is String && value.startsWith('=')) {
    final formula = value.substring(1).trim();
    if (formula.isEmpty) throw ArgumentError('Formula must not be empty');
    target
      ..type = SmlCellType.formula
      ..formula = formula
      ..value = null;
    return;
  }
  target.formula = null;
  target.value = value;
  target.type = value is String
      ? SmlCellType.string
      : value is bool
      ? SmlCellType.boolean
      : SmlCellType.number;
}

Iterable<SmlCell> _rangeCells(SmlWorksheet sheet, SmlRange range) sync* {
  for (final ref in range.cells) {
    yield sheet.cell(ref);
  }
}

String _numberFormatCode(StepInput s, String key) {
  final code = s.string(key).trim();
  if (code.isEmpty ||
      code.length > 255 ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(code)) {
    throw ArgumentError('$key must be a 1-255 character number format code');
  }
  return code;
}

/// Selects an xf with [code] derived from the cell's style; the serializer's
/// style sync keeps it because the other modeled properties still match.
void _setNumberFormat(SmlWorkbook book, SmlCell cell, String code) {
  cell
    ..styleIndex = _syncedStyle(book, cell, numFmtCode: code)
    ..hasExplicitStyleIndex = true;
}

/// The xf matching the cell's modeled properties, derived from its style.
int _syncedStyle(SmlWorkbook book, SmlCell cell, {String? numFmtCode}) =>
    (book.styles ??= SmlStyleSheet()).xfFor(
      baseStyleIndex: cell.styleIndex,
      numFmtCode: numFmtCode,
      align: cell.horizontalAlign,
      fillRgb: cell.fillRgb,
      fillColorExplicit: cell.hasExplicitFillColorEdit,
      fontRgb: cell.fontRgb,
      fontColorExplicit: cell.hasExplicitFontColorEdit,
      bold: cell.fontBold,
      size: cell.fontSize,
      fontFamily: cell.fontFamily,
      wrapText: cell.wrapText,
      italic: cell.fontItalic,
    );

/// Applies properties the cell model does not carry (borders, vertical
/// alignment, underline, strikethrough) as a derived native xf, which the
/// save-time style sync keeps because the modeled properties still match.
void _decorate(
  SmlWorkbook book,
  SmlCell cell, {
  Map<String, SmlBorderLine?> borders = const {},
  SmlVAlign? vertical,
  String? underline,
  bool? strike,
}) {
  final styles = book.styles ??= SmlStyleSheet();
  cell
    ..styleIndex = styles.xfWithDecorations(
      _syncedStyle(book, cell),
      borders: borders,
      vertical: vertical,
      underline: underline,
      strike: strike,
    )
    ..hasExplicitStyleIndex = true;
}

void _format(SmlWorkbook book, Iterable<SmlCell> cells, StepInput s) {
  // Validate everything before the first cell changes.
  final bold = s.has('bold') ? s.boolean('bold') : null;
  final italic = s.has('italic') ? s.boolean('italic') : null;
  final color = s.has('color') ? _optionalColor(s, 'color') : null;
  final fill = s.has('fill') ? _optionalColor(s, 'fill') : null;
  final size = s.has('size') ? s.number('size', min: 1, max: 409) : null;
  final wrap = s.has('wrap') ? s.boolean('wrap') : null;
  final font = s.has('font') ? _text(s, 'font', max: 31).trim() : null;
  if (font != null &&
      (font.isEmpty || RegExp(r'[\x00-\x1f\x7f]').hasMatch(font))) {
    throw ArgumentError('font must be a font family name');
  }
  final alignment = s.has('alignment')
      ? _choice(s, 'alignment', {
          for (final value in SmlHAlign.values) value.name: value,
        })
      : null;
  final code = s.has('numberFormat')
      ? _numberFormatCode(s, 'numberFormat')
      : null;
  final underline = s.has('underline') ? s.string('underline') : null;
  if (underline != null &&
      !const {'none', 'single', 'double'}.contains(underline)) {
    throw ArgumentError('underline must be one of: none, single, double');
  }
  final strike = s.has('strike') ? s.boolean('strike') : null;
  final vertical = s.has('verticalAlignment')
      ? _choice(s, 'verticalAlignment', {
          for (final value in SmlVAlign.values) value.name: value,
        })
      : null;
  final decorated = underline != null || strike != null || vertical != null;
  for (final target in cells) {
    if (bold != null) target.fontBold = bold;
    if (italic != null) target.fontItalic = italic;
    if (color != null) target.fontRgb = color;
    if (fill != null) target.fillRgb = fill;
    if (size != null) target.fontSize = size;
    if (wrap != null) target.wrapText = wrap;
    if (font != null) target.fontFamily = font;
    if (alignment != null) target.horizontalAlign = alignment;
    if (code != null) _setNumberFormat(book, target, code);
    if (decorated) {
      _decorate(
        book,
        target,
        vertical: vertical,
        underline: underline,
        strike: strike,
      );
    }
  }
}

void _clear(SmlWorkbook book, SmlWorksheet sheet, SmlRange range, StepInput s) {
  final what = s.string('what', fallback: 'contents');
  if (!const {'contents', 'formats', 'all'}.contains(what)) {
    throw ArgumentError('what must be contents, formats or all');
  }
  final styles = book.styles;
  for (final row in sheet.rows.values) {
    if (row.index < range.minRow || row.index > range.maxRow) continue;
    for (final col in row.cells.keys.toList()) {
      if (col < range.minCol || col > range.maxCol) continue;
      if (what == 'all') {
        row.cells.remove(col);
        continue;
      }
      final cell = row.cells[col]!;
      if (what == 'contents') {
        cell
          ..value = null
          ..formula = null
          ..type = SmlCellType.number;
        continue;
      }
      cell
        ..styleIndex = 0
        ..hasExplicitStyleIndex = false
        ..horizontalAlign = styles?.alignAt(0) ?? SmlHAlign.general
        ..fillRgb = styles?.fillAt(0) ?? ''
        ..hasExplicitFillColorEdit = false
        ..fontRgb = styles?.fontAt(0) ?? ''
        ..hasExplicitFontColorEdit = false
        ..fontBold = styles?.boldAt(0) ?? false
        ..fontItalic = null
        ..fontSize = styles?.sizeAt(0) ?? 11
        ..fontFamily = styles?.familyAt(0) ?? ''
        ..wrapText = null;
    }
  }
  if (what != 'contents') {
    sheet.merges.removeWhere(
      (merge) => _within(
        SmlRange(
          SmlCellRef(merge.c0, merge.r0),
          SmlCellRef(merge.c1, merge.r1),
        ),
        range,
      ),
    );
  }
  if (what == 'all') {
    sheet.comments.removeWhere((comment) => range.containsRef(comment.ref));
  }
}

String _newSheetName(SmlWorkbook book, StepInput s) =>
    _checkNewSheetName(book, s.string('name'));

String _checkNewSheetName(SmlWorkbook book, String name) {
  if (name.trim().isEmpty ||
      name.length > 31 ||
      RegExp(r'[\x00-\x1f\x7f\[\]:*?/\\]').hasMatch(name) ||
      name.startsWith("'") ||
      name.endsWith("'") ||
      book.sheets.any(
        (other) => other.name.toLowerCase() == name.toLowerCase(),
      )) {
    throw ArgumentError('Invalid or duplicate worksheet name: $name');
  }
  return name;
}

int _nextSheetId(SmlWorkbook book) =>
    book.sheets.map((sheet) => sheet.sheetId).fold(0, math.max) + 1;

/// Runs a change to the sheet order and keeps sheet-scoped names attached to
/// their worksheets; names whose worksheet disappears are removed.
void _reorder(SmlWorkbook book, void Function() change) {
  final before = List<SmlWorksheet>.of(book.sheets);
  change();
  int? moved(int? index) {
    if (index == null || index < 0 || index >= before.length) return index;
    final at = book.sheets.indexOf(before[index]);
    return at < 0 ? -1 : at;
  }

  for (final name in book.definedNames) {
    name.localSheetId = moved(name.localSheetId);
  }
  book.namedRanges.removeWhere((name) => name.localSheetId == -1);
  book.formulaNames.removeWhere((name) => name.localSheetId == -1);
}

void _deleteSheet(SmlWorkbook book, SmlWorksheet sheet) {
  if (book.sheets.length == 1) {
    throw ArgumentError('Cannot delete the only worksheet');
  }
  if (!book.sheets.any((other) => !identical(other, sheet) && !other.hidden)) {
    throw ArgumentError('Cannot delete the only visible worksheet');
  }
  if (sheet.pivots.isNotEmpty || sheet.tables.isNotEmpty) {
    throw ArgumentError(
      'Cannot delete a worksheet holding tables or pivot tables',
    );
  }
  final name = sheet.name;
  _reorder(book, () => book.sheets.remove(sheet));
  for (final tab in book.sheets) {
    for (final cell in tab.allCells) {
      final formula = cell.formula;
      if (formula != null && formula.isNotEmpty) {
        cell.formula = _mapRefs(formula, name, false, (_, _) => null);
      }
    }
  }
  book.namedRanges.removeWhere(
    (named) => named.sheetName.toLowerCase() == name.toLowerCase(),
  );
  for (final named in book.formulaNames) {
    named.formula = _mapRefs(named.formula, name, false, (_, _) => null);
  }
  final uri = sheet.sourcePartUri;
  if (uri != null) book.package?.deletePart(uri);
}

SmlCell _cloneCell(SmlCell src) => SmlCell(
  ref: src.ref,
  type: src.type,
  value: src.value,
  formula: src.formula,
  styleIndex: src.styleIndex,
  hasExplicitStyleIndex: src.hasExplicitStyleIndex,
  horizontalAlign: src.horizontalAlign,
  wrapText: src.wrapText,
  fillRgb: src.fillRgb,
  hasExplicitFillColorEdit: src.hasExplicitFillColorEdit,
  fontRgb: src.fontRgb,
  hasExplicitFontColorEdit: src.hasExplicitFontColorEdit,
  fontBold: src.fontBold,
  fontItalic: src.fontItalic,
  fontSize: src.fontSize,
  fontFamily: src.fontFamily,
  borderRgb: src.borderRgb,
  borderWidth: src.borderWidth,
  locked: src.locked,
  hyperlink: src.hyperlink,
)..sourceRichString = src.sourceRichString;

SmlDataValidation _cloneValidation(SmlDataValidation v, SmlRange range) =>
    SmlDataValidation(
      range: range,
      kind: v.kind,
      formula1: v.formula1,
      formula2: v.formula2,
      operator: v.operator,
      allowBlank: v.allowBlank,
      promptTitle: v.promptTitle,
      prompt: v.prompt,
      errorTitle: v.errorTitle,
      error: v.error,
      errorStyle: v.errorStyle,
      showInputMessage: v.showInputMessage,
      showErrorMessage: v.showErrorMessage,
      listSourceRange: v.listSourceRange,
      listSourceSheet: v.listSourceSheet,
    );

SmlConditionalRule _cloneRule(
  SmlConditionalRule rule,
  SmlRange range,
  List<SmlRange> additionalRanges,
) => SmlConditionalRule(
  range: range,
  additionalRanges: additionalRanges,
  kind: rule.kind,
  formula: rule.formula,
  formula2: rule.formula2,
  fillRgb: rule.fillRgb,
  fontRgb: rule.fontRgb,
  rank: rule.rank,
  colorScaleStops: List.of(rule.colorScaleStops),
  dataBarColor: rule.dataBarColor,
  iconSetType: rule.iconSetType,
  priority: rule.priority,
  stopIfTrue: rule.stopIfTrue,
  useCombinedFormulaAnchor: rule.useCombinedFormulaAnchor,
  importedTextCriterion: rule.importedTextCriterion,
  dxfId: rule.dxfId,
);

/// Copies cells, styles, geometry, merges, rules, comments and view settings.
/// Drawings, tables, pivot tables and sparklines are not copied.
SmlWorksheet _copySheet(SmlWorksheet source, String name, int sheetId) {
  final filter = source.autoFilter;
  final copy = SmlWorksheet(
    name: name,
    sheetId: sheetId,
    rightToLeft: source.rightToLeft,
    tabColorRgb: source.tabColorRgb,
    freezeRows: source.freezeRows,
    freezeCols: source.freezeCols,
    hiddenRows: Set.of(source.hiddenRows),
    rowOutlineLevels: Map.of(source.rowOutlineLevels),
    merges: [for (final merge in source.merges) merge.copy()],
    validations: [
      for (final rule in source.validations) _cloneValidation(rule, rule.range),
    ],
    conditionalFormats: [
      for (final rule in source.conditionalFormats)
        _cloneRule(rule, rule.range, rule.additionalRanges),
    ],
    autoFilter: filter == null
        ? null
        : SmlAutoFilter(
            range: filter.range,
            hiddenValues: {
              for (final entry in filter.hiddenValues.entries)
                entry.key: Set.of(entry.value),
            },
          ),
    printArea: source.printArea,
    printTitleRows: source.printTitleRows,
    printTitleCols: source.printTitleCols,
    headerFooter: source.headerFooter?.copy(),
    comments: [
      for (final comment in source.comments)
        SmlComment(
          ref: comment.ref,
          text: comment.text,
          author: comment.author,
        ),
    ],
  );
  for (final row in source.rows.values) {
    final target = copy.row(row.index)..nativeLayout = row.nativeLayout;
    for (final entry in row.cells.entries) {
      target.cells[entry.key] = _cloneCell(entry.value);
    }
  }
  copy.restoreColumns(source.captureColumns());
  copy.restoreRowHeights({
    for (final row in source.rowHeights.keys) row: source.captureRowHeight(row),
  }, authoredAttributes: source.captureAuthoredRowHeights());
  return copy;
}

/// Rewrites each reference token of [formula] pointing at worksheet [target]
/// (by name, or unqualified when [onTarget]). [move] receives the address
/// after any sheet prefix and whether it is a whole row/column range; a null
/// result replaces the reference with `#REF!`.
String _mapRefs(
  String formula,
  String target,
  bool onTarget,
  String? Function(String address, bool axis) move,
) {
  final List<FormulaToken> tokens;
  try {
    tokens = FormulaLexer(formula).tokenize();
  } on Object {
    return formula;
  }
  final out = StringBuffer();
  var last = 0;
  for (var i = 0; i < tokens.length; i++) {
    final token = tokens[i];
    if (token.kind != FormulaTokenKind.cell &&
        token.kind != FormulaTokenKind.range &&
        token.kind != FormulaTokenKind.wholeAxisRange) {
      continue;
    }
    if (i + 1 < tokens.length &&
        tokens[i + 1].kind == FormulaTokenKind.lparen) {
      continue;
    }
    if (token.start < last || token.end > formula.length) continue;
    final source = formula.substring(token.start, token.end);
    final bang = source.lastIndexOf('!');
    var hits = onTarget;
    if (bang >= 0) {
      var prefix = source.substring(0, bang);
      if (prefix.contains('[') || prefix.contains(':')) continue;
      if (prefix.length >= 2 &&
          prefix.startsWith("'") &&
          prefix.endsWith("'")) {
        prefix = prefix.substring(1, prefix.length - 1).replaceAll("''", "'");
      }
      hits = prefix.toLowerCase() == target.toLowerCase();
    }
    if (!hits) continue;
    final address = source.substring(bang + 1);
    final moved = move(address, token.kind == FormulaTokenKind.wholeAxisRange);
    if (moved == address) continue;
    out
      ..write(formula.substring(last, token.start))
      ..write(
        moved == null ? '#REF!' : '${source.substring(0, bang + 1)}$moved',
      );
    last = token.end;
  }
  if (last == 0) return formula;
  out.write(formula.substring(last));
  return out.toString();
}

/// Moves an inclusive index interval for a structural insert or delete.
(int, int)? _shiftSpan(
  int a,
  int b,
  int at,
  int count,
  bool delete,
  int limit,
) {
  if (!delete) {
    final na = a >= at ? a + count : a;
    if (na >= limit) return null;
    return (na, math.min(b >= at ? b + count : b, limit - 1));
  }
  final end = at + count;
  final na = a < at ? a : (a >= end ? a - count : at);
  final nb = b < at ? b : (b >= end ? b - count : at - 1);
  return nb < na ? null : (na, nb);
}

final _endpoint = RegExp(r'^(\$?)([A-Za-z]{1,3})(\$?)([0-9]+)$');

String? _moveAddress(
  String address,
  bool axis,
  bool rows,
  int at,
  int count,
  bool delete,
) {
  final limit = rows
      ? SmlWorksheet.excelRowCount
      : SmlWorksheet.excelColumnCount;
  final parts = address.split(':');
  if (axis) {
    final columnAxis = RegExp(r'^\$?[A-Za-z]{1,3}$').hasMatch(parts.first);
    if (columnAxis == rows) return address;
    int index(String part) {
      final bare = part.replaceAll(r'$', '');
      return columnAxis
          ? SmlCellRef.parse('${bare}1').col
          : int.parse(bare) - 1;
    }

    final a = index(parts.first);
    final b = index(parts.last);
    final span = _shiftSpan(
      math.min(a, b),
      math.max(a, b),
      at,
      count,
      delete,
      limit,
    );
    if (span == null) return null;
    String write(String part, int value) {
      final fixed = part.startsWith(r'$') ? r'$' : '';
      return '$fixed${columnAxis ? _letters(value) : value + 1}';
    }

    return parts.length == 1
        ? write(parts.first, span.$1)
        : '${write(parts.first, span.$1)}:${write(parts.last, span.$2)}';
  }
  final matches = [for (final part in parts) _endpoint.firstMatch(part)];
  if (matches.any((match) => match == null)) return address;
  final refs = [
    for (final match in matches) SmlCellRef.parse(match!.group(0)!),
  ];
  final a = rows ? refs.first.row : refs.first.col;
  final b = rows ? refs.last.row : refs.last.col;
  final span = _shiftSpan(
    math.min(a, b),
    math.max(a, b),
    at,
    count,
    delete,
    limit,
  );
  if (span == null) return null;
  String write(RegExpMatch match, SmlCellRef ref, int value) {
    final col = rows ? ref.col : value;
    final row = rows ? value : ref.row;
    return '${match.group(1)}${_letters(col)}${match.group(3)}${row + 1}';
  }

  final first = write(matches.first!, refs.first, span.$1);
  return parts.length == 1
      ? first
      : '$first:${write(matches.last!, refs.last, span.$2)}';
}

SmlRange? _shiftRange(
  SmlRange range,
  bool rows,
  int at,
  int count,
  bool delete,
) {
  final span = _shiftSpan(
    rows ? range.minRow : range.minCol,
    rows ? range.maxRow : range.maxCol,
    at,
    count,
    delete,
    rows ? SmlWorksheet.excelRowCount : SmlWorksheet.excelColumnCount,
  );
  if (span == null) return null;
  return rows
      ? SmlRange(
          SmlCellRef(range.minCol, span.$1),
          SmlCellRef(range.maxCol, span.$2),
        )
      : SmlRange(
          SmlCellRef(span.$1, range.minRow),
          SmlCellRef(span.$2, range.maxRow),
        );
}

/// Inserts or deletes rows/columns and keeps references to them consistent:
/// cell formulas in every sheet, names, merges, rules, filters, comments,
/// print ranges and drawing anchors.
void _shiftStructure(
  SmlWorkbook book,
  SmlWorksheet sheet, {
  required bool rows,
  required int at,
  required int count,
  required bool delete,
}) {
  if (sheet.tables.isNotEmpty || sheet.pivots.isNotEmpty) {
    throw ArgumentError(
      'Row/column insert and delete are not supported on worksheets '
      'holding tables or pivot tables',
    );
  }
  final limit = rows
      ? SmlWorksheet.excelRowCount
      : SmlWorksheet.excelColumnCount;
  if (!delete) {
    for (final cell in sheet.allCells) {
      if ((rows ? cell.ref.row : cell.ref.col) >= limit - count &&
          cell.hasContent) {
        throw ArgumentError('Insert would push content off the worksheet');
      }
    }
  }
  String? move(String address, bool axis) =>
      _moveAddress(address, axis, rows, at, count, delete);
  SmlRange? shift(SmlRange range) =>
      _shiftRange(range, rows, at, count, delete);
  for (final tab in book.sheets) {
    for (final cell in tab.allCells) {
      final formula = cell.formula;
      if (formula != null && formula.isNotEmpty) {
        cell.formula = _mapRefs(
          formula,
          sheet.name,
          identical(tab, sheet),
          move,
        );
      }
    }
  }
  for (final named in book.formulaNames) {
    named.formula = _mapRefs(named.formula, sheet.name, false, move);
  }
  book.namedRanges.removeWhere((named) {
    if (named.sheetName.toLowerCase() != sheet.name.toLowerCase()) {
      return false;
    }
    final moved = shift(named.range);
    if (moved != null) named.range = moved;
    return moved == null;
  });
  if (rows) {
    if (delete) {
      sheet.deleteRows(at, count);
    } else {
      sheet.insertRows(at, count);
    }
    int? index(int row) {
      final span = _shiftSpan(row, row, at, count, delete, limit);
      return span?.$1;
    }

    final hidden = {for (final row in sheet.hiddenRows) ?index(row)};
    sheet.hiddenRows
      ..clear()
      ..addAll(hidden);
    final levels = {
      for (final entry in sheet.rowOutlineLevels.entries)
        ?index(entry.key): entry.value,
    };
    sheet.rowOutlineLevels
      ..clear()
      ..addAll(levels);
  } else {
    if (delete) {
      sheet.deleteCols(at, count);
    } else {
      sheet.insertCols(at, count);
    }
  }
  sheet.importedSharedFormulas.clear();
  sheet.comments.removeWhere((comment) {
    final moved = shift(SmlRange(comment.ref, comment.ref));
    if (moved != null) comment.ref = moved.start;
    return moved == null;
  });
  final validations = [
    for (final rule in sheet.validations)
      if (shift(rule.range) case final range?) _cloneValidation(rule, range),
  ];
  sheet.validations
    ..clear()
    ..addAll(validations);
  final rules = <SmlConditionalRule>[];
  for (final rule in sheet.conditionalFormats) {
    final areas = [for (final area in rule.ranges) ?shift(area)];
    if (areas.isNotEmpty) {
      rules.add(_cloneRule(rule, areas.first, areas.skip(1).toList()));
    }
  }
  sheet.conditionalFormats
    ..clear()
    ..addAll(rules);
  final filter = sheet.autoFilter;
  if (filter != null) {
    final moved = shift(filter.range);
    sheet.autoFilter = moved == null ? null : SmlAutoFilter(range: moved);
  }
  sheet.printArea = sheet.printArea == null ? null : shift(sheet.printArea!);
  if (rows && sheet.printTitleRows != null) {
    sheet.printTitleRows = shift(sheet.printTitleRows!);
  }
  if (!rows && sheet.printTitleCols != null) {
    sheet.printTitleCols = shift(sheet.printTitleCols!);
  }
  for (final drawing in sheet.drawings) {
    final index = rows ? drawing.row : drawing.col;
    final moved = _shiftSpan(index, index, at, count, delete, limit)?.$1;
    final next = moved ?? math.min(at, limit - 1);
    if (rows) {
      drawing.row = next;
    } else {
      drawing.col = next;
    }
  }
  for (final tab in book.sheets) {
    for (final drawing in tab.drawings) {
      final source = drawing.sourceSheetName;
      if (!(source == null
          ? identical(tab, sheet)
          : source.toLowerCase() == sheet.name.toLowerCase())) {
        continue;
      }
      (String?, String?) shiftPair(String? from, String? to) {
        if (from == null || to == null) return (from, to);
        final moved = shift(_range('$from:$to'));
        return moved == null ? (null, null) : (moved.start.a1, moved.end.a1);
      }

      final source2 = shiftPair(drawing.sourceFromA1, drawing.sourceToA1);
      drawing
        ..sourceFromA1 = source2.$1
        ..sourceToA1 = source2.$2;
      final labels = shiftPair(drawing.labelsFromA1, drawing.labelsToA1);
      drawing
        ..labelsFromA1 = labels.$1
        ..labelsToA1 = labels.$2;
    }
  }
}

void _sort(SmlWorksheet sheet, StepInput s) {
  final range = _range(s.string('range'));
  final header = s.boolean('header', fallback: true);
  final column = switch (s.values['column']) {
    null when !s.has('column') => range.minCol,
    final String letters when RegExp(r'^[A-Za-z]{1,3}$').hasMatch(letters) =>
      SmlCellRef.parse('${letters}1').col,
    int() => s.integer('column', max: SmlWorksheet.excelColumnCount - 1),
    _ => throw ArgumentError(
      'column must be a 0-based column index or column letters',
    ),
  };
  if (column < range.minCol || column > range.maxCol) {
    throw ArgumentError('Sort column must lie inside the range');
  }
  if (range.maxRow - range.minRow + (header ? 0 : 1) < 2) {
    throw ArgumentError('Sort needs at least two data rows');
  }
  final bodyStart = header ? range.minRow + 1 : range.minRow;
  for (final merge in sheet.merges) {
    if (merge.c1 >= range.minCol &&
        merge.c0 <= range.maxCol &&
        merge.r1 >= bodyStart &&
        merge.r0 <= range.maxRow) {
      throw ArgumentError('Cannot sort a range containing merged cells');
    }
  }
  SmlAnalysis.sort(sheet, range, [
    SmlSortKey(
      column: column,
      ascending: s.boolean('ascending', fallback: true),
    ),
  ], hasHeader: header);
  sheet.importedSharedFormulas.clear();
}

const _validationKinds = <String, SmlValidationKind>{
  'list': SmlValidationKind.list,
  'whole': SmlValidationKind.whole,
  'decimal': SmlValidationKind.decimal,
  'date': SmlValidationKind.date,
  'textLength': SmlValidationKind.textLength,
  'custom': SmlValidationKind.custom,
};

void _validation(SmlWorkbook book, SmlWorksheet sheet, StepInput s) {
  final range = _range(s.string('range'));
  final kindName = s.string('kind');
  if (kindName == 'none') {
    sheet.validations.removeWhere((rule) => _within(rule.range, range));
    return;
  }
  if (kindName == 'time') {
    throw ArgumentError(
      'time validation is not supported by the workbook model',
    );
  }
  final kind = _choice(s, 'kind', _validationKinds);
  final operator = s.has('operator')
      ? _choice(s, 'operator', {
          for (final value in SmlValidationOperator.values) value.name: value,
        })
      : SmlValidationOperator.between;
  var formula1 = '';
  var formula2 = '';
  SmlRange? sourceRange;
  String? sourceSheet;
  if (kind == SmlValidationKind.list && s.has('source')) {
    if (s.has('values') || s.has('formula1') || s.has('formula2')) {
      throw ArgumentError('List validation takes source or values, not both');
    }
    (formula1, sourceRange, sourceSheet) = _listSource(book, s);
  } else if (kind == SmlValidationKind.list) {
    if (s.has('formula1') || s.has('formula2')) {
      throw ArgumentError('List validation takes values, not formulas');
    }
    final items = s.values['values'];
    if (items is! List || items.isEmpty || items.length > 1000) {
      throw ArgumentError('List validation needs values: 1-1000 items');
    }
    final texts = [
      for (final item in items)
        if (item is String &&
            item.trim().isNotEmpty &&
            !item.contains(',') &&
            !item.contains('"'))
          item.trim()
        else if (item is num && item.isFinite)
          '$item'
        else
          throw ArgumentError(
            'List values must be non-empty text without commas or quotes, '
            'or finite numbers',
          ),
    ];
    formula1 = texts.join(',');
    if (formula1.length > 255) {
      throw ArgumentError('List values must total at most 255 characters');
    }
  } else {
    if (s.has('values') || s.has('source')) {
      throw ArgumentError('values and source need list validation');
    }
    formula1 = _formulaText(s, 'formula1', max: 255);
    final between =
        operator == SmlValidationOperator.between ||
        operator == SmlValidationOperator.notBetween;
    if (kind != SmlValidationKind.custom && between) {
      formula2 = _formulaText(s, 'formula2', max: 255);
    } else if (s.has('formula2')) {
      throw ArgumentError('formula2 is only valid for between/notBetween');
    }
  }
  final prompt = s.has('prompt') ? _text(s, 'prompt', max: 255) : '';
  final error = s.has('error') ? _text(s, 'error', max: 225) : '';
  sheet.validations
    ..removeWhere((rule) => _within(rule.range, range))
    ..add(
      SmlDataValidation(
        range: range,
        kind: kind,
        formula1: formula1,
        formula2: formula2,
        operator: operator,
        allowBlank: s.boolean('allowBlank', fallback: true),
        prompt: prompt,
        error: error,
        showInputMessage: true,
        showErrorMessage: true,
        listSourceRange: sourceRange,
        listSourceSheet: sourceSheet,
      ),
    );
}

final _listSourcePattern = RegExp(
  r"^=?(?:('(?:[^']|'')+'|[^'!]+)!)?"
  r'(\$?[A-Za-z]{1,3}\$?[0-9]{1,7}(?::\$?[A-Za-z]{1,3}\$?[0-9]{1,7})?)$',
);

/// Parses a list validation source such as `Lists!$A$1:$A$5` into its
/// absolute formula, range and (canonical) worksheet name. Excel requires a
/// single row or column.
(String, SmlRange, String?) _listSource(SmlWorkbook book, StepInput s) {
  final text = s.string('source').trim();
  final match = _listSourcePattern.firstMatch(text);
  if (match == null) {
    throw ArgumentError(r'source must be a cell range such as Lists!$A$1:$A$5');
  }
  final range = _range(match[2]!);
  if (_rows(range) > 1 && _cols(range) > 1) {
    throw ArgumentError('source must be a single row or column');
  }
  String? sheetName;
  if (match[1] case final quoted?) {
    final name = quoted.startsWith("'")
        ? quoted.substring(1, quoted.length - 1).replaceAll("''", "'")
        : quoted;
    sheetName = book.sheets
        .firstWhere(
          (sheet) => sheet.name.toLowerCase() == name.toLowerCase(),
          orElse: () => throw ArgumentError('No worksheet named: $name'),
        )
        .name;
  }
  final address = _absolute(range);
  final formula = sheetName == null
      ? address
      : "'${sheetName.replaceAll("'", "''")}'!$address";
  return (formula, range, sheetName);
}

String _absolute(SmlRange range) {
  String cell(SmlCellRef ref) => '\$${_letters(ref.col)}\$${ref.row + 1}';
  return range.isSingleCell
      ? cell(range.start)
      : '${cell(range.start)}:${cell(range.end)}';
}

const _cellIsOperators = <String, SmlConditionalKind>{
  'greaterThan': SmlConditionalKind.greaterThan,
  'greaterThanOrEqual': SmlConditionalKind.greaterOrEqual,
  'lessThan': SmlConditionalKind.lessThan,
  'lessThanOrEqual': SmlConditionalKind.lessOrEqual,
  'equal': SmlConditionalKind.equal,
  'notEqual': SmlConditionalKind.notEqual,
  'between': SmlConditionalKind.between,
  'notBetween': SmlConditionalKind.notBetween,
};

const _conditionalKinds = <String, SmlConditionalKind>{
  'expression': SmlConditionalKind.expression,
  'colorScale': SmlConditionalKind.colorScale,
  'dataBar': SmlConditionalKind.dataBar,
  'top': SmlConditionalKind.top,
  'bottom': SmlConditionalKind.bottom,
  'topPercent': SmlConditionalKind.topPercent,
  'bottomPercent': SmlConditionalKind.bottomPercent,
  'aboveAverage': SmlConditionalKind.aboveAverage,
  'belowAverage': SmlConditionalKind.belowAverage,
  'duplicate': SmlConditionalKind.duplicate,
  'contains': SmlConditionalKind.contains,
  'beginsWith': SmlConditionalKind.beginsWith,
  'endsWith': SmlConditionalKind.endsWith,
  'blanks': SmlConditionalKind.containsBlanks,
  'notBlanks': SmlConditionalKind.notContainsBlanks,
};

void _conditional(SmlWorksheet sheet, StepInput s) {
  final range = _range(s.string('range'));
  final kindName = s.string('kind');
  if (kindName == 'none') {
    sheet.conditionalFormats.removeWhere(
      (rule) => rule.ranges.every((area) => _within(area, range)),
    );
    return;
  }
  final SmlConditionalKind kind;
  if (kindName == 'cellIs') {
    kind = _choice(s, 'operator', _cellIsOperators);
  } else {
    kind =
        _conditionalKinds[kindName] ??
        (throw ArgumentError(
          'kind must be one of: none, cellIs, ${_conditionalKinds.keys.join(', ')}',
        ));
    if (s.has('operator')) {
      throw ArgumentError('operator is only valid for kind cellIs');
    }
  }
  void reject(String key) {
    if (s.has(key)) throw ArgumentError('$key is not valid for kind $kindName');
  }

  var formula = '';
  var formula2 = '';
  var rank = 10;
  final stops = <SmlColorScaleStop>[];
  var barColor = '638EC6';
  switch (kind) {
    case SmlConditionalKind.contains ||
        SmlConditionalKind.beginsWith ||
        SmlConditionalKind.endsWith:
      formula = _text(s, 'formula', max: 255);
      if (formula.isEmpty) throw ArgumentError('formula must hold the text');
      reject('formula2');
    case SmlConditionalKind.expression:
      formula = _formulaText(s, 'formula', max: _maxFormula);
      reject('formula2');
    case SmlConditionalKind.top ||
        SmlConditionalKind.bottom ||
        SmlConditionalKind.topPercent ||
        SmlConditionalKind.bottomPercent:
      final percent =
          kind == SmlConditionalKind.topPercent ||
          kind == SmlConditionalKind.bottomPercent;
      rank = s.integer('rank', fallback: 10, min: 1, max: percent ? 100 : 1000);
    case SmlConditionalKind.colorScale:
      final colors = s.values['colors'] ?? const ['F8696B', '63BE7B'];
      if (colors is! List ||
          colors.length < 2 ||
          colors.length > 3 ||
          colors.any(
            (c) => c is! String || !RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(c),
          )) {
        throw ArgumentError('colors must be 2 or 3 six-digit RGB hex colors');
      }
      final rgb = [for (final c in colors) (c as String).toUpperCase()];
      stops
        ..add(SmlColorScaleStop(type: 'min', colorRgb: rgb.first))
        ..addAll([
          if (rgb.length == 3)
            SmlColorScaleStop(type: 'percentile', value: 50, colorRgb: rgb[1]),
        ])
        ..add(SmlColorScaleStop(type: 'max', colorRgb: rgb.last));
      reject('fill');
      reject('color');
    case SmlConditionalKind.dataBar:
      if (s.has('fill')) barColor = s.color('fill');
      stops
        ..add(SmlColorScaleStop(type: 'min', colorRgb: barColor))
        ..add(SmlColorScaleStop(type: 'max', colorRgb: barColor));
      reject('color');
    case SmlConditionalKind.greaterThan ||
        SmlConditionalKind.greaterOrEqual ||
        SmlConditionalKind.lessThan ||
        SmlConditionalKind.lessOrEqual ||
        SmlConditionalKind.equal ||
        SmlConditionalKind.notEqual ||
        SmlConditionalKind.between ||
        SmlConditionalKind.notBetween:
      formula = _formulaText(s, 'formula', max: _maxFormula);
      if (kind == SmlConditionalKind.between ||
          kind == SmlConditionalKind.notBetween) {
        formula2 = _formulaText(s, 'formula2', max: _maxFormula);
      } else {
        reject('formula2');
      }
    default:
      reject('formula');
      reject('formula2');
  }
  if (kind != SmlConditionalKind.colorScale) reject('colors');
  if (!{
    SmlConditionalKind.top,
    SmlConditionalKind.bottom,
    SmlConditionalKind.topPercent,
    SmlConditionalKind.bottomPercent,
  }.contains(kind)) {
    reject('rank');
  }
  final scale =
      kind == SmlConditionalKind.colorScale ||
      kind == SmlConditionalKind.dataBar;
  final fontRgb = s.has('color') ? s.color('color') : '';
  final fillRgb = scale
      ? ''
      : s.has('fill')
      ? s.color('fill')
      : (fontRgb.isEmpty ? 'FFF2CC' : '');
  sheet.conditionalFormats.add(
    SmlConditionalRule(
      range: range,
      kind: kind,
      formula: formula,
      formula2: formula2,
      fillRgb: fillRgb,
      fontRgb: fontRgb,
      rank: rank,
      colorScaleStops: stops,
      dataBarColor: barColor,
    ),
  );
}

void _definedName(SmlWorkbook book, SmlWorksheet sheet, StepInput s) {
  final name = s.string('name');
  if (!RegExp(r'^[A-Za-z_\\][A-Za-z0-9_.\\]{0,254}$').hasMatch(name) ||
      RegExp(r'^[A-Za-z]{1,3}[0-9]+$').hasMatch(name) ||
      RegExp(r'^([Rr][0-9]*)?([Cc][0-9]*)?$').hasMatch(name) ||
      const {'TRUE', 'FALSE'}.contains(name.toUpperCase())) {
    throw ArgumentError('Invalid defined name: $name');
  }
  final range = _optionalRange(s, 'definedName');
  bool same(SmlDefinedName other) =>
      other.localSheetId == null &&
      other.name.toLowerCase() == name.toLowerCase();
  final exists = book.definedNames.any(same);
  if (range == null && !exists) {
    throw ArgumentError('No workbook-level defined name: $name');
  }
  book.namedRanges.removeWhere(same);
  book.formulaNames.removeWhere(same);
  if (range != null) {
    book.namedRanges.add(
      SmlNamedRange(name: name, sheetName: sheet.name, range: range),
    );
  }
}

/// Null removes the link. External links need http(s), mailto or ftp;
/// `#Sheet!A1` (or `Sheet!A1`) targets a workbook location.
String? _hyperlink(String url) {
  final target = url.trim();
  if (target.isEmpty) return null;
  final uri = Uri.tryParse(target);
  if (uri != null && uri.hasScheme) {
    if (!const {
      'http',
      'https',
      'mailto',
      'ftp',
    }.contains(uri.scheme.toLowerCase())) {
      throw ArgumentError('url scheme must be http, https, mailto or ftp');
    }
    return target;
  }
  final location = target.startsWith('#') ? target.substring(1) : target;
  if (!RegExp(
    r"^('[^']+(''[^']*)*'|[^'!#\s]+)!\$?[A-Za-z]{1,3}\$?[0-9]{1,7}(:\$?[A-Za-z]{1,3}\$?[0-9]{1,7})?$",
  ).hasMatch(location)) {
    throw ArgumentError(
      'url must be an http(s)/mailto/ftp URL or a #Sheet!A1 location',
    );
  }
  return '#$location';
}

void _findReplace(SmlWorkbook book, List<SmlWorksheet> sheets, StepInput s) {
  final find = _text(s, 'find', max: 255);
  if (find.isEmpty) throw ArgumentError('find must not be empty');
  final replace = _text(s, 'replace', max: _maxCellText, fallback: '');
  final matchCase = s.boolean('matchCase', fallback: false);
  final wholeCell = s.boolean('wholeCell', fallback: false);
  final regex = s.boolean('regex', fallback: false);
  final inFormulas = s.boolean('inFormulas', fallback: false);
  final limit = s.integer('limit', fallback: 10000, min: 1, max: 1000000);
  var source = regex ? find : RegExp.escape(find);
  if (wholeCell) source = '^(?:$source)\$';
  final RegExp pattern;
  try {
    pattern = RegExp(source, caseSensitive: matchCase);
  } on FormatException catch (error) {
    throw ArgumentError('Invalid find pattern: ${error.message}');
  }
  String substitute(Match match) {
    if (!regex) return replace;
    return replace.replaceAllMapped(RegExp(r'\$(\$|[0-9])'), (token) {
      final group = token.group(1)!;
      if (group == r'$') return r'$';
      final index = int.parse(group);
      return index <= match.groupCount ? match.group(index) ?? '' : '';
    });
  }

  var changed = 0;
  for (final sheet in sheets) {
    final cells = sheet.allCells.toList()
      ..sort(
        (a, b) => a.ref.row == b.ref.row
            ? a.ref.col.compareTo(b.ref.col)
            : a.ref.row.compareTo(b.ref.row),
      );
    for (final cell in cells) {
      if (changed >= limit) return;
      final formula = cell.formula;
      if (formula != null && formula.isNotEmpty) {
        if (!inFormulas) continue;
        final next = formula.replaceAllMapped(pattern, substitute);
        if (next == formula) continue;
        if (next.isEmpty || next.length > _maxFormula) {
          throw ArgumentError('Replacement makes an invalid formula');
        }
        cell.formula = next;
        changed++;
        continue;
      }
      final value = cell.value;
      if (value is! String) continue;
      final next = value.replaceAllMapped(pattern, substitute);
      if (next == value) continue;
      if (next.length > _maxCellText) {
        throw ArgumentError('Replacement exceeds the cell text limit');
      }
      cell
        ..value = next
        ..type = SmlCellType.string;
      changed++;
    }
  }
}

const _chartKinds = <String, OfficeVisualKind>{
  'column': OfficeVisualKind.chartColumn,
  'bar': OfficeVisualKind.chartBar,
  'line': OfficeVisualKind.chartLine,
  'pie': OfficeVisualKind.chartPie,
};

/// Kinds written as native linked chart parts: DrawingML kind, horizontal
/// bars, and the closest editable projection for the drawing model.
const _linkedChartKinds = <String, (ChartKind, bool, OfficeVisualKind)>{
  'column': (ChartKind.bar, false, OfficeVisualKind.chartColumn),
  'bar': (ChartKind.bar, true, OfficeVisualKind.chartBar),
  'line': (ChartKind.line, false, OfficeVisualKind.chartLine),
  'area': (ChartKind.area, false, OfficeVisualKind.chartLine),
  'stackedArea': (ChartKind.stackedArea, false, OfficeVisualKind.chartLine),
  'scatter': (ChartKind.scatter, false, OfficeVisualKind.chartLine),
  'stackedColumn': (ChartKind.stackedBar, false, OfficeVisualKind.chartColumn),
  'stackedBar': (ChartKind.stackedBar, true, OfficeVisualKind.chartBar),
  'percentStackedColumn': (
    ChartKind.percentStackedBar,
    false,
    OfficeVisualKind.chartColumn,
  ),
  'doughnut': (ChartKind.donut, false, OfficeVisualKind.chartPie),
};

/// Adds a chart linked to sheet data.
///
/// column, bar, line and pie over a single row/column or a two-column block
/// (labels, values) keep the editable one-series chart model. Other kinds,
/// and column/bar/line blocks with several value columns, are written as a
/// native chart part with one series per value column: the first column
/// holds categories (x values for scatter) and a text first row holds the
/// series names. A text header above a single series supplies the default
/// title.
void _chart(SmlWorkbook book, SmlWorksheet sheet, StepInput s) {
  final range = _range(s.string('range'));
  final kindName = s.string('kind', fallback: 'column');
  final linkedKind = _linkedChartKinds[kindName];
  if (linkedKind == null && !_chartKinds.containsKey(kindName)) {
    throw ArgumentError(
      'kind must be one of: '
      '${{..._chartKinds.keys, ..._linkedChartKinds.keys}.join(', ')}',
    );
  }
  if (range.isSingleCell) {
    throw ArgumentError('A chart needs at least two cells');
  }
  final title = s.has('title') ? _text(s, 'title', max: 255) : null;
  final anchor = s.has('anchor')
      ? _cell(s.string('anchor'))
      : SmlCellRef(
          math.min(range.maxCol + 2, SmlWorksheet.excelColumnCount - 1),
          range.minRow,
        );
  final horizontal = _rows(range) == 1;
  final native =
      !_chartKinds.containsKey(kindName) ||
      (kindName != 'pie' && !horizontal && _cols(range) > 2);
  if (native) {
    _linkedChart(book, sheet, range, linkedKind!, title, anchor);
    return;
  }
  final kind = _chartKinds[kindName]!;
  final valueCol = range.maxCol;
  final headerValue = sheet
      .cellOrNull(SmlCellRef(valueCol, range.minRow))
      ?.value;
  final headerText = headerValue is String ? headerValue.trim() : '';
  final header =
      !horizontal &&
      _rows(range) > 1 &&
      headerText.isNotEmpty &&
      double.tryParse(headerText) == null;
  final top = header ? range.minRow + 1 : range.minRow;
  final SmlRange values;
  SmlRange? labels;
  if (horizontal) {
    values = range;
  } else {
    values = SmlRange(
      SmlCellRef(valueCol, top),
      SmlCellRef(valueCol, range.maxRow),
    );
    if (_cols(range) > 1) {
      labels = SmlRange(
        SmlCellRef(range.minCol, top),
        SmlCellRef(range.minCol, range.maxRow),
      );
    }
  }
  final drawing = SmlDrawing(
    visual: OfficeVisual(
      kind: kind,
      title: title ?? (header ? headerText : ''),
    ),
    col: anchor.col,
    row: anchor.row,
    sourceFromA1: values.start.a1,
    sourceToA1: values.end.a1,
    labelsFromA1: labels?.start.a1,
    labelsToA1: labels?.end.a1,
  );
  SheetChartData.refreshDrawing(book, sheet, drawing);
  sheet.drawings.add(drawing);
}

const _maxChartSeries = 255;

/// Writes a native multi-series chart part and attaches it as an imported
/// chart, so the drawing writer keeps it while the drawing is unchanged.
void _linkedChart(
  SmlWorkbook book,
  SmlWorksheet sheet,
  SmlRange range,
  (ChartKind, bool, OfficeVisualKind) kind,
  String? title,
  SmlCellRef anchor,
) {
  final package = book.package;
  if (package == null) {
    throw ArgumentError('Native charts need a workbook opened from a file');
  }
  final (chartKind, horizontalBars, visualKind) = kind;
  final scatter = chartKind == ChartKind.scatter;
  String text(SmlCellRef ref) {
    final value = sheet.cellOrNull(ref)?.value;
    if (value is double && value == value.roundToDouble()) {
      return value.toInt().toString();
    }
    return value?.toString() ?? '';
  }

  double? number(SmlCellRef ref) => sheet.cellOrNull(ref)?.asNumber;
  bool isHeader(SmlCellRef ref) {
    final value = sheet.cellOrNull(ref)?.value;
    return value is String &&
        value.trim().isNotEmpty &&
        double.tryParse(value.trim()) == null;
  }

  final sheetPrefix = "'${sheet.name.replaceAll("'", "''")}'!";
  String ref(SmlRange cells) => '$sheetPrefix${_absolute(cells)}';
  // Each series: optional name cell and its value cells.
  final columns = <(SmlCellRef?, SmlRange)>[];
  SmlRange? categories;
  var header = false;
  if (_rows(range) == 1) {
    columns.add((null, range));
  } else {
    final valueColumns = _cols(range) == 1
        ? [range.minCol]
        : [for (var c = range.minCol + 1; c <= range.maxCol; c++) c];
    header = valueColumns.any((col) => isHeader(SmlCellRef(col, range.minRow)));
    final top = header ? range.minRow + 1 : range.minRow;
    if (top > range.maxRow) throw ArgumentError('The chart range has no data');
    if (valueColumns.length > _maxChartSeries) {
      throw ArgumentError('A chart takes at most $_maxChartSeries series');
    }
    if (_cols(range) > 1) {
      categories = SmlRange(
        SmlCellRef(range.minCol, top),
        SmlCellRef(range.minCol, range.maxRow),
      );
    }
    for (final col in valueColumns) {
      columns.add((
        header ? SmlCellRef(col, range.minRow) : null,
        SmlRange(SmlCellRef(col, top), SmlCellRef(col, range.maxRow)),
      ));
    }
  }
  final series = <LinkedChartSeries>[
    for (final (index, (nameCell, values)) in columns.indexed)
      (
        name: nameCell == null || text(nameCell).isEmpty
            ? 'Series ${index + 1}'
            : text(nameCell),
        nameRef: nameCell == null ? null : ref(SmlRange(nameCell, nameCell)),
        valuesRef: ref(values),
        values: [for (final cell in values.cells) number(cell)],
      ),
  ];
  final categoryRange = categories;
  final resolvedTitle =
      title ?? (series.length == 1 && header ? series.single.name : '');
  final xml = DrawingmlCharts.linked(
    kind: chartKind,
    title: resolvedTitle,
    series: series,
    horizontal: horizontalBars,
    categoriesRef: categoryRange == null ? null : ref(categoryRange),
    categories: categoryRange == null
        ? const []
        : [for (final cell in categoryRange.cells) text(cell)],
    xValues: categoryRange == null || !scatter
        ? const []
        : [for (final cell in categoryRange.cells) number(cell)],
  );
  final first = columns.first.$2;
  final drawing = SmlDrawing(
    visual: OfficeVisual(kind: visualKind, title: resolvedTitle),
    col: anchor.col,
    row: anchor.row,
    sourceFromA1: first.start.a1,
    sourceToA1: first.end.a1,
    labelsFromA1: scatter ? null : categoryRange?.start.a1,
    labelsToA1: scatter ? null : categoryRange?.end.a1,
  );
  SheetChartData.refreshDrawing(book, sheet, drawing);
  var n = 1;
  String uri;
  do {
    uri = '/xl/charts/linkedChart${n++}.xml';
  } while (package.getPart(uri) != null);
  package.createPart(uri, OfficeContentTypes.drawingChart, utf8.encode(xml));
  drawing
    ..sourceChartPartUri = uri
    ..sourceChartState = SheetDrawingIo.chartState(drawing, sheet);
  sheet.drawings.add(drawing);
}

const _borderEdges = {
  'all',
  'outline',
  'inside',
  'top',
  'bottom',
  'left',
  'right',
  'none',
};
const _borderStyles = {'thin', 'medium', 'thick', 'dashed', 'dotted', 'double'};

/// Native cell borders (styles.xml borders and xf borderId), merged with each
/// cell's existing style. Edges: all (every side of every cell), outline (the
/// range perimeter), inside (shared inner edges), one perimeter side, or none.
void _border(SmlWorkbook book, SmlWorksheet sheet, StepInput s) {
  final range = _range(s.string('range'));
  final edges = s.string('edges', fallback: 'all');
  if (!_borderEdges.contains(edges)) {
    throw ArgumentError('edges must be one of: ${_borderEdges.join(', ')}');
  }
  final style = s.string('style', fallback: 'thin');
  if (!_borderStyles.contains(style)) {
    throw ArgumentError('style must be one of: ${_borderStyles.join(', ')}');
  }
  final color = s.has('color') ? s.color('color') : '000000';
  final SmlBorderLine? line = edges == 'none'
      ? null
      : (style: style, color: color);
  for (final ref in range.cells) {
    final top = ref.row == range.minRow;
    final bottom = ref.row == range.maxRow;
    final left = ref.col == range.minCol;
    final right = ref.col == range.maxCol;
    final sides = switch (edges) {
      'all' || 'none' => smlBorderSides,
      'outline' => [
        if (left) 'left',
        if (right) 'right',
        if (top) 'top',
        if (bottom) 'bottom',
      ],
      'inside' => [
        if (!left) 'left',
        if (!right) 'right',
        if (!top) 'top',
        if (!bottom) 'bottom',
      ],
      'top' => [if (top) 'top'],
      'bottom' => [if (bottom) 'bottom'],
      'left' => [if (left) 'left'],
      _ => [if (right) 'right'],
    };
    if (sides.isEmpty) continue;
    // Removing borders never needs to materialize empty cells.
    final cell = line == null ? sheet.cellOrNull(ref) : sheet.cell(ref);
    if (cell == null) continue;
    _decorate(book, cell, borders: {for (final side in sides) side: line});
  }
}

const _pivotFunctions = {
  'sum': ('SUMIFS', 'SUM', 'Sum'),
  'count': ('COUNTIFS', 'COUNTA', 'Count'),
  'average': ('AVERAGEIFS', 'AVERAGE', 'Average'),
  'min': ('MINIFS', 'MIN', 'Min'),
  'max': ('MAXIFS', 'MAX', 'Max'),
};
const _maxPivotCells = 10000;

/// Writes a pivot-style summary of [StepInput] `range` (first row: headers)
/// grouped by the `rows` column and optionally the `columns` column.
///
/// This is a formula summary, not a native PivotTable: each value is a live
/// SUMIFS/COUNTIFS/AVERAGEIFS/MINIFS/MAXIFS formula over the source columns
/// with the row/column labels as criteria, followed by a Total row (and a
/// Total column), so it recalculates when source values change. The label
/// set itself is a snapshot; new categories need the operation again.
/// Labels match like Excel criteria, so text containing `*`, `?` or a
/// leading comparison operator is interpreted as a pattern.
void _pivot(SmlWorkbook book, SmlWorksheet source, StepInput s) {
  final range = _range(s.string('range'));
  if (_rows(range) < 2) {
    throw ArgumentError('pivot needs a header row and at least one data row');
  }
  final headers = <String, int>{};
  for (var col = range.minCol; col <= range.maxCol; col++) {
    final text =
        source.cellOrNull(SmlCellRef(col, range.minRow))?.asString.trim() ?? '';
    if (text.isNotEmpty) headers.putIfAbsent(text.toLowerCase(), () => col);
  }
  int column(String key) {
    final name = s.string(key).trim();
    final col = headers[name.toLowerCase()];
    if (col == null) {
      throw ArgumentError('$key: no column headed "$name" in the range');
    }
    return col;
  }

  final rowCol = column('rows');
  final colCol = s.has('columns') ? column('columns') : null;
  final valueCol = column('values');
  if (colCol == rowCol) {
    throw ArgumentError('rows and columns must be different columns');
  }
  final aggregate = s.string('aggregate', fallback: 'sum');
  final functions = _pivotFunctions[aggregate];
  if (functions == null) {
    throw ArgumentError(
      'aggregate must be one of: ${_pivotFunctions.keys.join(', ')}',
    );
  }
  final (conditional, total, caption) = functions;
  List<Object> keys(int col) {
    final seen = <String>{};
    final out = <Object>[];
    for (var row = range.minRow + 1; row <= range.maxRow; row++) {
      final value = source.cellOrNull(SmlCellRef(col, row))?.value;
      if (value is String && value.trim().isNotEmpty) {
        if (seen.add('s:${value.toLowerCase()}')) out.add(value);
      } else if ((value is num && value.isFinite) || value is bool) {
        if (seen.add('v:$value')) out.add(value!);
      }
    }
    return out;
  }

  final rowKeys = keys(rowCol);
  final colKeys = colCol == null ? const <Object>[] : keys(colCol);
  if (rowKeys.isEmpty) throw ArgumentError('rows column has no values');
  if (colCol != null && colKeys.isEmpty) {
    throw ArgumentError('columns column has no values');
  }
  final width = colCol == null ? 2 : colKeys.length + 2;
  final height = rowKeys.length + 2;
  if (width * height > _maxPivotCells) {
    throw ArgumentError('pivot summary exceeds $_maxPivotCells cells');
  }
  final targetName = s.has('target') ? s.string('target') : null;
  final existing = targetName == null
      ? source
      : book.sheets
            .where(
              (sheet) => sheet.name.toLowerCase() == targetName.toLowerCase(),
            )
            .firstOrNull;
  if (existing == null) _checkNewSheetName(book, targetName!);
  final origin = s.has('targetCell')
      ? _cell(s.string('targetCell'))
      : targetName != null
      ? SmlCellRef(0, 0)
      : SmlCellRef(range.maxCol + 2, range.minRow);
  if (origin.row + height > SmlWorksheet.excelRowCount ||
      origin.col + width > SmlWorksheet.excelColumnCount) {
    throw ArgumentError('pivot summary extends beyond the worksheet');
  }
  final output = SmlRange(
    origin,
    SmlCellRef(origin.col + width - 1, origin.row + height - 1),
  );
  if (identical(existing, source) &&
      output.minRow <= range.maxRow &&
      output.maxRow >= range.minRow &&
      output.minCol <= range.maxCol &&
      output.maxCol >= range.minCol) {
    throw ArgumentError('pivot summary would overlap its source range');
  }
  final target =
      existing ?? SmlWorksheet(name: targetName!, sheetId: _nextSheetId(book));
  if (existing == null) _reorder(book, () => book.sheets.add(target));

  final prefix = "'${source.name.replaceAll("'", "''")}'!";
  String data(int col) =>
      '$prefix${_absolute(SmlRange(SmlCellRef(col, range.minRow + 1), SmlCellRef(col, range.maxRow)))}';
  String label(int col, int row) =>
      _absolute(SmlRange(SmlCellRef(col, row), SmlCellRef(col, row)));
  final values = data(valueCol);
  String formula(List<(int, String)> criteria) {
    final String body;
    if (criteria.isEmpty) {
      body = '$total($values)';
    } else {
      final conditions = [
        for (final (col, cell) in criteria) '${data(col)},$cell',
      ].join(',');
      body = aggregate == 'count'
          ? '$conditional($values,"<>",$conditions)'
          : '$conditional($values,$conditions)';
    }
    return aggregate == 'average' ? 'IFERROR($body,"")' : body;
  }

  void put(int col, int row, Object value, {bool bold = false}) {
    final cell = target.cell(SmlCellRef(origin.col + col, origin.row + row));
    _setValue(cell, value, formulas: false);
    if (bold) cell.fontBold = true;
  }

  void putFormula(int col, int row, String text, {bool bold = false}) {
    final cell = target.cell(SmlCellRef(origin.col + col, origin.row + row))
      ..type = SmlCellType.formula
      ..formula = text
      ..value = null;
    if (bold) cell.fontBold = true;
  }

  String header(int col) =>
      source.cellOrNull(SmlCellRef(col, range.minRow))!.asString.trim();
  final totalRow = height - 1;
  put(0, 0, header(rowCol), bold: true);
  if (colCol == null) {
    put(1, 0, '$caption of ${header(valueCol)}', bold: true);
  } else {
    for (final (index, key) in colKeys.indexed) {
      put(index + 1, 0, key, bold: true);
    }
    put(width - 1, 0, 'Total', bold: true);
  }
  for (final (index, key) in rowKeys.indexed) {
    final row = index + 1;
    put(0, row, key);
    final rowCriterion = (rowCol, label(origin.col, origin.row + row));
    for (var i = 0; i < colKeys.length; i++) {
      putFormula(
        i + 1,
        row,
        formula([
          rowCriterion,
          (colCol!, label(origin.col + i + 1, origin.row)),
        ]),
      );
    }
    putFormula(width - 1, row, formula([rowCriterion]));
  }
  put(0, totalRow, 'Total', bold: true);
  for (var i = 0; i < colKeys.length; i++) {
    putFormula(
      i + 1,
      totalRow,
      formula([(colCol!, label(origin.col + i + 1, origin.row))]),
      bold: true,
    );
  }
  putFormula(width - 1, totalRow, formula(const []), bold: true);
}

const _inspectListLimit = 100;

Map<String, Object?> inspectSheet(SmlWorkbook book) => <String, Object?>{
  'format': 'xlsx',
  'sheets': <Object?>[
    for (final sheet in book.sheets)
      <String, Object?>{
        'name': sheet.name,
        'hidden': sheet.hidden,
        if (sheet.tabColorRgb != null) 'tabColor': sheet.tabColorRgb,
        'freezeRows': sheet.freezeRows,
        'freezeColumns': sheet.freezeCols,
        'merges': <String>[for (final merge in sheet.merges) merge.a1],
        if (sheet.autoFilter != null)
          'autoFilter': _a1Range(sheet.autoFilter!.range),
        if (sheet.printArea != null) 'printArea': _a1Range(sheet.printArea!),
        'validations': sheet.validations.length,
        'conditionalFormats': sheet.conditionalFormats.length,
        'charts': sheet.drawings.where((d) => d.visual.isChart).length,
        'comments': <Object?>[
          for (final comment in sheet.comments.take(_inspectListLimit))
            <String, Object?>{
              'cell': comment.ref.a1,
              'author': comment.author,
              'text': comment.text.length > 200
                  ? '${comment.text.substring(0, 200)}…'
                  : comment.text,
            },
        ],
        'cells': <Object?>[
          for (final cell
              in (sheet.allCells.toList()..sort(
                (a, b) => a.ref.row == b.ref.row
                    ? a.ref.col.compareTo(b.ref.col)
                    : a.ref.row.compareTo(b.ref.row),
              )))
            <String, Object?>{
              'cell': cell.ref.a1,
              'type': cell.type.name,
              'value': cell.value,
              'formula': cell.formula,
              'style': cell.styleIndex,
              if (cell.hyperlink != null) 'hyperlink': cell.hyperlink,
            },
        ],
      },
  ],
  'definedNames': <Object?>[
    for (final name in book.definedNames.take(_inspectListLimit))
      <String, Object?>{
        'name': name.name,
        'refersTo': name.formula,
        if (name.localSheetId != null) 'sheet': name.localSheetId,
      },
  ],
};

String _a1Range(SmlRange range) =>
    range.isSingleCell ? range.start.a1 : '${range.start.a1}:${range.end.a1}';
