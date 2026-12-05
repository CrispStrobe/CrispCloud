import 'dart:math' as math;

import 'package:intl/intl.dart';

import '../properties/wml_properties.dart';
import 'wml_document.dart';
import 'word_bookmarks.dart';
import 'word_table.dart';
import 'word_tree.dart';

part 'word_table_formula_expression.dart';
part 'word_table_formula_odt.dart';

/// Native Word table expressions with cached numeric results.
abstract final class WordTableFormulas {
  static final _known = Expando<bool>();
  static final _address = RegExp(r'^([A-Z]{1,5})([1-9][0-9]{0,8})$');
  static final _rowColumn = RegExp(r'^R([1-9][0-9]{0,8})C([1-9][0-9]{0,8})$');
  static final _numberedBand = RegExp(r'^([RC])([1-9][0-9]{0,8})$');

  /// Address one numbered row or column of a logical grid. Split around
  /// every slot owned by the formula cell to avoid a self-reference.
  /// [index] is one-based, while [row] and [column] index the physical cell.
  static String? numberedBandArgument(
    WmlTable table,
    int row,
    int column, {
    required bool byRow,
    required int index,
    String separator = ',',
  }) {
    if (!canEdit(table, row, column) || index < 1) return null;
    final grid = _FormulaGrid(table);
    final line = index - 1;
    if (line >= (byRow ? table.rows.length : grid.columns)) return null;
    final end = byRow ? grid.columns : table.rows.length;
    String address(int offset) {
      final (r, c) = byRow ? (line, offset) : (offset, line);
      return 'R${r + 1}C${c + 1}';
    }

    String range(int first, int after) => first + 1 == after
        ? address(first)
        : '${address(first)}:${address(after - 1)}';

    final span = grid.bands[row][column];
    if (byRow && grid.owner((line, span.start)) == (row, column)) {
      final parts = [
        if (span.start > 0) range(0, span.start),
        if (span.end < end) range(span.end, end),
      ];
      return parts.isEmpty ? null : parts.join(separator);
    }
    if (!byRow && line >= span.start && line < span.end) {
      var after = row + 1;
      while (after < end && grid.owner((after, line)) == (row, column)) {
        after++;
      }
      final parts = [
        if (row > 0) range(0, row),
        if (after < end) range(after, end),
      ];
      return parts.isEmpty ? null : parts.join(separator);
    }
    return range(0, end);
  }

  /// The native field in a cell with a single result run.
  static WmlRun? field(WmlTableCell cell) {
    final paragraph = cell.blocks.singleOrNull;
    if (paragraph is! WmlParagraph) return null;
    WmlRun? run;
    for (final inline in paragraph.inlines) {
      if (inline is WmlBookmarkBoundary) continue;
      if (inline is! WmlRun || run != null) return null;
      run = inline;
    }
    return run != null && _code(paragraph, run) != null ? run : null;
  }

  static String? _code(WmlParagraph paragraph, WmlRun run) {
    final props = paragraph.properties;
    final instruction =
        run.fieldInstruction ??
        (props.fieldBegin && props.fieldSeparate && props.fieldEnd
            ? props.fieldInstruction
            : null);
    return instruction != null && isFormula(instruction) ? instruction : null;
  }

  static bool isFormula(String instruction) =>
      instruction.trimLeft().startsWith('=');

  /// Refuses grids with ambiguous coordinates and cells that contain content.
  static bool canEdit(WmlTable table, int row, int column) {
    if (row < 0 ||
        row >= table.rows.length ||
        column < 0 ||
        column >= table.rows[row].cells.length) {
      return false;
    }
    final cell = table.rows[row].cells[column];
    if (cell.vMerge == WmlVMerge.cont ||
        cell.contentControlWrappers.isNotEmpty) {
      return false;
    }
    final paragraph = cell.blocks.singleOrNull;
    if (paragraph is! WmlParagraph ||
        paragraph.contentControlWrappers.isNotEmpty ||
        paragraph.properties.fieldInstruction != null) {
      return false;
    }
    if (field(cell) case final run?) {
      return !run.fieldLocked && WordTable.supportsGridAddressing(table);
    }
    return paragraph.inlines.every(
          (inline) =>
              inline is WmlRun &&
              inline.text.isEmpty &&
              inline.inlineVisual == null &&
              inline.fieldInstruction == null &&
              inline.noteRefId == null,
        ) &&
        WordTable.supportsGridAddressing(table);
  }

  /// Evaluates a proposed instruction without changing any model fields.
  static String? preview(
    WmlTable table,
    int row,
    int column,
    String instruction, {
    WmlFieldNumberSeparators? separators,
    WmlDocument? document,
  }) {
    separators ??= document?.fieldNumberSeparators;
    if (!canEdit(table, row, column)) return null;
    final position = (row, column);
    final replacement = (position, instruction);
    final calculation = document == null
        ? _Calculation(table, replacement: replacement, separators: separators)
        : _DocumentFormulaContext(
            document,
            separators,
            previewTable: table,
            replacement: replacement,
          ).forTable(table);
    try {
      final value = calculation.value(position);
      return _display(
        value,
        _FormulaInstruction.parse(instruction),
        separators,
      );
    } on _FormulaLimit {
      return null;
    }
  }

  /// Refreshes supported fields before publishing layout or saving. Local
  /// edits can skip the walk when a complete scan found no formula fields.
  static bool refresh(WmlDocument document, {bool onlyKnown = false}) {
    if (onlyKnown && _known[document] != true) return false;
    var found = false;
    final separators = document.fieldNumberSeparators;
    final context = _DocumentFormulaContext(document, separators);
    final updates = <(WmlRun, String)>[];
    final stories = [
      for (final section in document.sections) section.blocks,
      for (final note in [...document.footnotes, ...document.endnotes])
        note.blocks,
    ];
    for (final story in stories) {
      for (final table in WordTree.descendants(story).whereType<WmlTable>()) {
        _Calculation? calculation;
        for (final (row, record) in table.rows.indexed) {
          for (final (column, cell) in record.cells.indexed) {
            final run = field(cell);
            if (run == null ||
                run.fieldLocked ||
                cell.vMerge == WmlVMerge.cont ||
                context.revised.contains(cell.blocks.single)) {
              continue;
            }
            calculation ??= context.addressableTable(table);
            if (calculation == null) break;
            found = true;
            final code = _code(cell.blocks.single as WmlParagraph, run)!;
            final result = _display(
              calculation.result((row, column), code),
              _FormulaInstruction.parse(code),
              separators,
            );
            if (result != null && result != run.text) {
              updates.add((run, result));
            }
          }
        }
        context.releaseTable(table);
      }
    }
    // Publish all cached results together so cross-table calculations see the
    // same inputs regardless of which table was visited first.
    for (final (run, result) in updates) {
      run.text = result;
    }
    _known[document] = found;
    return updates.isNotEmpty;
  }

  static String? _display(
    double? value,
    _FormulaInstruction? instruction,
    WmlFieldNumberSeparators? separators,
  ) {
    if (value == null || !value.isFinite) return null;
    if (instruction?.picture case final picture?) {
      return _renderPicture(value, picture);
    }
    if (value == 0) return '0';
    var result = double.parse(value.toStringAsPrecision(15)).toString();
    if (result.endsWith('.0')) result = result.substring(0, result.length - 2);
    final syntax = _FormulaSyntax.forExpression(
      instruction?.expression ?? '',
      separators,
    );
    return syntax.decimal == ',' ? result.replaceFirst('.', ',') : result;
  }

  static String _renderPicture(double value, _FormulaPicture picture) {
    final pattern = picture.pattern;
    final formatted = NumberFormat(
      pattern,
      picture.comma ? 'de_DE' : 'en_US',
    ).format(value);
    final point = pattern.indexOf('.');
    if (point < 0 || !pattern.contains('#', point)) {
      return '${picture.prefix}$formatted${picture.suffix}';
    }

    // In a Word numeric picture, unused # positions are spaces. The picture
    // keeps its decimal mark even if every fractional position is unused.
    final percent = picture.percentSuffix;
    final end = formatted.length - percent.length;
    final number = formatted.substring(0, end);
    final decimal = picture.comma ? ',' : '.';
    final visiblePoint = number.lastIndexOf(decimal);
    final visiblePlaces = visiblePoint < 0
        ? 0
        : number.length - visiblePoint - 1;
    final slots = pattern.length - point - 1 - percent.length;
    final padding = ' ' * math.max(0, slots - visiblePlaces);
    final digits = visiblePoint < 0 ? '$number$decimal' : number;
    return '${picture.prefix}$digits$padding$percent${picture.suffix}';
  }
}

/// Document-scoped calculations keep cross-table references in one
/// dependency graph while retaining the grid and value cache of each table.
class _DocumentFormulaContext {
  _DocumentFormulaContext(
    this.document,
    this.separators, {
    this.previewTable,
    this.replacement,
  });

  final WmlDocument document;
  final WmlFieldNumberSeparators? separators;
  final WmlTable? previewTable;
  final ((int, int), String)? replacement;
  final _calculations = <WmlTable, _Calculation>{};
  final _addressable = <WmlTable, bool>{};
  final _referenced = <WmlTable>{};
  final depth = _FormulaDepth();
  late final bookmarkText = WordBookmarks.plainFormulaText(document);
  late final _bookmarkTables = WordBookmarks.formulaTables(document);
  late final revised = {
    for (final revision in document.revisions) revision.targetParagraph,
  };

  _Calculation forTable(WmlTable table) => _calculations.putIfAbsent(
    table,
    () => _Calculation(
      table,
      replacement: identical(table, previewTable) ? replacement : null,
      separators: separators,
      documentContext: this,
    ),
  );

  _Calculation? addressableTable(WmlTable table) =>
      _addressable.putIfAbsent(
        table,
        () => WordTable.supportsGridAddressing(table),
      )
      ? forTable(table)
      : null;

  _Calculation? bookmarkedTable(String name) {
    final table = _bookmarkTables[name];
    if (table == null) return null;
    final calculation = addressableTable(table);
    if (calculation != null) _referenced.add(table);
    return calculation;
  }

  void releaseTable(WmlTable table) {
    // Independent tables keep the original one-table-at-a-time cache cost.
    if (!_referenced.contains(table)) _calculations.remove(table);
  }
}

class _FormulaDepth {
  int level = 0;
}

/// A resource limit must reach the root calculation. A dependency hit at
/// this depth might still resolve when evaluated on its own.
class _FormulaLimit implements Exception {
  const _FormulaLimit();
}

// Non-numeric cells are null. NaN distinguishes errors in evaluated
// dependencies from labels and blanks that an aggregate can skip.
class _Calculation {
  _Calculation(
    this.table, {
    this.replacement,
    this.separators,
    this.documentContext,
    this.editableFields,
  });

  final WmlTable table;
  final ((int, int), String)? replacement;
  final WmlFieldNumberSeparators? separators;
  final _DocumentFormulaContext? documentContext;
  final Set<(int, int)>? editableFields;
  late final _depth = documentContext?.depth ?? _FormulaDepth();
  final _values = <(int, int), double?>{};
  final _visiting = <(int, int)>{};
  var _remainingReferences = 100000;

  late final _grid = _FormulaGrid(table);

  int get rows => table.rows.length;
  int get columns => _grid.columns;

  double? value((int, int) position) {
    if (_values.containsKey(position)) return _values[position];
    if (_visiting.length >= 64) throw const _FormulaLimit();
    if (!_visiting.add(position)) return double.nan;
    try {
      final (row, column) = position;
      final cell = table.rows[row].cells[column];
      final run = WordTableFormulas.field(cell);
      if (editableFields case final editable?
          when run != null &&
              !run.fieldLocked &&
              !editable.contains(position)) {
        // An editable ODT dependency cannot follow a field exported as text.
        return _values[position] = double.nan;
      }
      final instruction = replacement?.$1 == position
          ? replacement!.$2
          : (run == null ||
                    run.fieldLocked ||
                    (documentContext?.revised.contains(cell.blocks.single) ??
                        false)
                ? null
                : WordTableFormulas._code(
                    cell.blocks.single as WmlParagraph,
                    run,
                  ));
      final double? computed = instruction == null
          ? _plainValue(cell)
          : _evaluate(instruction, position) ??
                (replacement?.$1 == position ? double.nan : _plainValue(cell));
      return _values[position] = computed;
    } finally {
      _visiting.remove(position);
    }
  }

  double? _plainValue(WmlTableCell cell) {
    final paragraph = cell.blocks.singleOrNull;
    if (paragraph is! WmlParagraph) return null;
    return _readNumber(paragraph.text);
  }

  double? bookmarkValue(String name) {
    final text = documentContext?.bookmarkText[name];
    return text == null ? null : _readNumber(text);
  }

  double? _readNumber(String source) {
    final text = source.trim();
    if (separators?.decimal != ',' || separators?.list == ',') {
      return _number(text);
    }
    if (!_localizedCell.hasMatch(text)) return null;
    return _number(text.replaceAll('.', '').replaceFirst(',', '.'));
  }

  static final _localizedCell = RegExp(
    r'^[+-]?(?:[0-9]+|[0-9]{1,3}(?:\.[0-9]{3})+)(?:,[0-9]+)?(?:[Ee][+-]?[0-9]+)?$',
  );

  static double? _number(String text) {
    final number = double.tryParse(text);
    return number != null && number.isFinite ? number : null;
  }

  double? result((int, int) position, String instruction) {
    try {
      return _evaluate(instruction, position);
    } on _FormulaLimit {
      return double.nan;
    }
  }

  double? _evaluate(String instruction, (int, int) position) {
    final parsed = _FormulaInstruction.parse(instruction);
    if (parsed == null) return null;
    try {
      final syntax = _FormulaSyntax.forExpression(
        parsed.expression,
        separators,
      );
      return _FormulaExpression(
        this,
        position,
        parsed.expression,
        syntax,
      ).parse();
    } on FormatException {
      return null;
    }
  }

  double? referenceValue((int, int) coordinate) {
    if (_remainingReferences-- <= 0) throw const _FormulaLimit();
    return value(_grid.owner(coordinate));
  }

  Iterable<(int, int)>? _cells(String token, (int, int) position) {
    final (row, col) = position;
    final span = _grid.bands[row][col];
    final direction = switch (token) {
      'ABOVE' => Iterable.generate(row, (r) => (r, span.start)),
      'BELOW' => Iterable.generate(
        rows - row - 1,
        (r) => (r + row + 1, span.start),
      ),
      'LEFT' => Iterable.generate(span.start, (c) => (row, c)),
      'RIGHT' => Iterable.generate(
        columns - span.end,
        (c) => (row, span.end + c),
      ),
      _ => null,
    };
    if (direction != null) {
      return _distinctOwners(direction, skip: position);
    }
    if (token == 'R' || token == 'C') {
      final band = token == 'R'
          ? ((row, 0), (row, columns - 1))
          : ((0, span.start), (rows - 1, span.start));
      return _distinctOwners(_rectangle(band.$1, band.$2), skip: position);
    }
    final parts = token.split(':');
    return parts.length > 2 ? null : _range(parts.first, parts.last);
  }

  Iterable<(int, int)>? _range(String start, String end) {
    final first = _cell(start);
    final last = _cell(end);
    return first == null || last == null
        ? null
        : _distinctOwners(_rectangle(first, last));
  }

  Iterable<(int, int)>? _qualifiedRange(
    String start,
    String end, {
    (int, int)? skip,
  }) {
    final first = WordTableFormulas._numberedBand.firstMatch(start);
    if (first == null) return _range(start, end);
    final last = WordTableFormulas._numberedBand.firstMatch(end);
    if (last == null || first[1] != last[1]) return null;
    final a = int.parse(first[2]!) - 1;
    final b = int.parse(last[2]!) - 1;
    final byRow = first[1] == 'R';
    if (math.max(a, b) >= (byRow ? rows : columns)) return null;
    return _distinctOwners(
      byRow
          ? _rectangle((a, 0), (b, columns - 1))
          : _rectangle((0, a), (rows - 1, b)),
      skip: skip,
    );
  }

  _Calculation? bookmarkedTable(String name) =>
      documentContext?.bookmarkedTable(name);

  Iterable<(int, int)> _distinctOwners(
    Iterable<(int, int)> coordinates, {
    (int, int)? skip,
  }) sync* {
    final seen = <(int, int)>{};
    for (final coordinate in coordinates) {
      if (_remainingReferences-- <= 0) {
        // Keep traversal bounded even when a large merged range has few owners.
        throw const _FormulaLimit();
      }
      final owner = _grid.owner(coordinate);
      if (owner != skip && seen.add(owner)) yield owner;
    }
  }

  Iterable<(int, int)> _rectangle((int, int) a, (int, int) b) sync* {
    for (var row = math.min(a.$1, b.$1); row <= math.max(a.$1, b.$1); row++) {
      for (var col = math.min(a.$2, b.$2); col <= math.max(a.$2, b.$2); col++) {
        yield (row, col);
      }
    }
  }

  (int, int)? _cell(String text) {
    if (WordTableFormulas._rowColumn.firstMatch(text) case final match?) {
      final row = int.parse(match[1]!) - 1;
      final column = int.parse(match[2]!) - 1;
      return row < rows && column < columns ? (row, column) : null;
    }
    final match = WordTableFormulas._address.firstMatch(text);
    if (match == null) return null;
    final row = int.parse(match[2]!) - 1;
    final col =
        match[1]!.codeUnits.fold(0, (value, ch) => value * 26 + ch - 64) - 1;
    return row < rows && col < columns ? (row, col) : null;
  }
}

/// A validated logical grid. Stores one band per physical cell, even when
/// its merged region covers many logical slots.
class _FormulaGrid {
  _FormulaGrid(WmlTable table) : columns = WordTable.columnCount(table) {
    var previous = <int, (int, int)>{};
    for (final (row, record) in table.rows.indexed) {
      final current = <int, (int, int)>{};
      final rowBands = <({int start, int end, (int, int) owner})>[];
      var start = 0;
      for (final (column, cell) in record.cells.indexed) {
        final end = start + cell.gridSpan;
        final owner = cell.vMerge == WmlVMerge.cont
            ? previous[start]!
            : (row, column);
        rowBands.add((start: start, end: end, owner: owner));
        current[start] = owner;
        start = end;
      }
      bands.add(rowBands);
      previous = current;
    }
  }

  final int columns;
  final bands = <List<({int start, int end, (int, int) owner})>>[];

  (int, int) owner((int, int) coordinate) {
    final (row, column) = coordinate;
    final rowBands = bands[row];
    var low = 0;
    var high = rowBands.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (rowBands[middle].end <= column) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return rowBands[low].owner;
  }
}
