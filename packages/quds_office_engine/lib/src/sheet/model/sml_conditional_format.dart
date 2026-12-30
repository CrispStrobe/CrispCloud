import '../formula/formula_ast.dart';
import '../formula/formula_eval.dart';
import '../formula/formula_refs.dart';
import '../styles/sml_styles.dart';
import 'sml_analysis.dart';
import 'sml_workbook.dart';

/// The supported differential properties, without ordinary cell formatting.
/// Null means that no matching rule supplied that property.
class SmlConditionalStyle {
  const SmlConditionalStyle({
    this.fillRgb,
    this.fontRgb,
    this.borders,
    this.dataBarFraction,
    this.dataBarColor,
    this.iconSetIndex,
    this.iconSetType,
  });

  final String? fillRgb;
  final String? fontRgb;
  final SmlCellBorders? borders;
  final double? dataBarFraction;
  final String? dataBarColor;
  final int? iconSetIndex;
  final String? iconSetType;
}

/// Resolves conditional colors for an unchanged workbook. Create a new
/// resolver after any workbook edit. Evaluation never creates cells or changes
/// formula caches.
class SmlConditionalResolver {
  SmlConditionalResolver({
    required this.sheet,
    SmlWorkbook? workbook,
    DateTime Function()? now,
    this.cacheLimit,
  }) : assert(cacheLimit == null || cacheLimit > 0),
       _now = now ?? DateTime.now,
       _formulas = _ConditionalFormulas(
         workbook ?? SmlWorkbook(sheets: [sheet]),
         cacheLimit,
       ) {
    final rules = sheet.paintedConditionalFormats.toList();
    final priorities = effectivePriorities(rules);
    final order = List<int>.generate(priorities.length, (index) => index)
      ..sort((left, right) => priorities[left].compareTo(priorities[right]));
    _rules = [for (final index in order) rules[index]];
    final styles = workbook?.styles;
    if (styles != null) {
      for (final rule in _rules) {
        final id = rule.dxfId;
        if (id == null) continue;
        final edges = styles.differentialBordersAt(id);
        if (edges != null &&
            (edges.left != null ||
                edges.top != null ||
                edges.right != null ||
                edges.bottom != null)) {
          _ruleBorders[rule] = edges;
        }
      }
    }
  }

  final SmlWorksheet sheet;

  /// Optional bound on resolved styles and evaluated cell values.
  final int? cacheLimit;
  final DateTime Function() _now;
  final _ConditionalFormulas _formulas;
  late final List<SmlConditionalRule> _rules;
  final _ruleBorders = <SmlConditionalRule, SmlCellBorders>{};
  final _styles = <(int, int), SmlConditionalStyle>{};
  final _aggregates = <SmlConditionalRule, _ConditionalAggregate>{};

  /// Whether any candidate rule can paint a border.
  bool get hasBorders => _ruleBorders.isNotEmpty;

  /// Shared with XLSX serialization so missing/duplicate/invalid priorities
  /// have the same deterministic precedence before and after a save.
  static List<int> effectivePriorities(List<SmlConditionalRule> rules) {
    const maximum = 0x7fffffff;
    bool valid(int? priority) =>
        priority != null && priority > 0 && priority <= maximum;
    final reserved = <int>{
      for (final rule in rules)
        if (valid(rule.priority)) rule.priority!,
    };
    var next = 1;
    for (final priority in reserved) {
      if (priority >= next) next = priority + 1;
    }
    final used = <int>{};
    final result = <int>[];
    for (final rule in rules) {
      final priority = rule.priority;
      if (priority != null && valid(priority) && used.add(priority)) {
        result.add(priority);
        continue;
      }
      if (next > maximum) next = 1;
      while (reserved.contains(next) || used.contains(next)) {
        next = next == maximum ? 1 : next + 1;
      }
      used.add(next);
      result.add(next++);
    }
    return result;
  }

  /// Includes absent cells in a painted region without materializing them.
  SmlConditionalStyle resolve(SmlCellRef ref) {
    final key = (ref.col, ref.row);
    if (_styles[key] case final style?) return style;
    final limit = cacheLimit;
    if (limit != null && _styles.length >= limit) _styles.clear();
    return _styles.putIfAbsent(key, () {
      String? fill;
      String? font;
      SmlCellBorders? borders;
      double? dataBarFraction;
      String? dataBarColor;
      int? iconSetIndex;
      String? iconSetType;
      SmlCell? candidate;
      for (final rule in _rules) {
        if (!rule.appliesTo(ref)) continue;
        final cell = candidate ??= sheet.cellOrNull(ref) ?? SmlCell(ref: ref);
        if (rule.kind == SmlConditionalKind.dataBar) {
          final fraction = _dataBarFraction(rule, cell);
          if (fraction != null) {
            dataBarFraction = fraction;
            dataBarColor = rule.dataBarColor;
          }
          if (rule.stopIfTrue) break;
          continue;
        }
        if (rule.kind == SmlConditionalKind.iconSet) {
          final index = _iconSetIndex(rule, cell);
          if (index != null) {
            iconSetIndex = index;
            iconSetType = rule.iconSetType;
          }
          if (rule.stopIfTrue) break;
          continue;
        }
        if (!matches(rule, cell)) continue;
        if (rule.fillRgb.isNotEmpty) fill ??= rule.fillRgb;
        if (rule.fontRgb.isNotEmpty) font ??= rule.fontRgb;
        if (_ruleBorders[rule] case final edges?) {
          borders = (
            left: borders?.left ?? edges.left,
            top: borders?.top ?? edges.top,
            right: borders?.right ?? edges.right,
            bottom: borders?.bottom ?? edges.bottom,
          );
        }
        if (rule.stopIfTrue) break;
      }
      if (candidate == null) return const SmlConditionalStyle();
      return SmlConditionalStyle(
        fillRgb: fill,
        fontRgb: font,
        borders: borders,
        dataBarFraction: dataBarFraction,
        dataBarColor: dataBarColor,
        iconSetIndex: iconSetIndex,
        iconSetType: iconSetType,
      );
    });
  }

  /// Evaluates the modeled rule kinds. Unsupported formulas and actual errors
  /// do not match. Formula references are relative to the range's top-left cell.
  double? _dataBarFraction(SmlConditionalRule rule, SmlCell cell) {
    final number = _number(_formulas.cellValue(sheet, cell));
    if (number == null) return null;
    final values = _aggregate(rule).numbers;
    if (values.isEmpty) return null;
    final stops = rule.colorScaleStops;
    var minimum = values.first;
    var maximum = values.last;
    if (stops.length >= 2) {
      final lower = stops.first.resolveThreshold(values);
      final upper = stops.last.resolveThreshold(values);
      if (lower == null || upper == null) return null;
      minimum = lower;
      maximum = upper;
    }
    if (maximum <= minimum) return null;
    return ((number - minimum) / (maximum - minimum)).clamp(0.0, 1.0);
  }

  int? _iconSetIndex(SmlConditionalRule rule, SmlCell cell) {
    final number = _number(_formulas.cellValue(sheet, cell));
    if (number == null) return null;
    final stops = rule.colorScaleStops;
    if (stops.isEmpty) return null;
    final values = _aggregate(rule).numbers;
    var index = 0;
    // The first entry identifies the lowest bucket; later entries delimit it.
    for (var i = 1; i < stops.length; i++) {
      final threshold = stops[i].resolveThreshold(values);
      if (threshold == null) return null;
      if (number >= threshold) index = i;
    }
    return index;
  }

  bool _matchesTimePeriod(SmlConditionalRule rule, double serial) {
    final cellDate = DateTime.utc(
      1899,
      12,
      30,
    ).add(Duration(days: serial.floor()));
    final now = _now();
    // Spreadsheet serials and period boundaries represent civil dates. Keep
    // the clock's calendar fields, but compare/arithmetic in UTC so timezone
    // offsets and daylight-saving transitions cannot move a boundary day.
    final today = DateTime.utc(now.year, now.month, now.day);
    bool sameDay(DateTime date, DateTime other) =>
        date.year == other.year &&
        date.month == other.month &&
        date.day == other.day;
    DateTime monthOffset(int months) =>
        DateTime.utc(today.year, today.month + months, 1);
    final weekStart = today.subtract(Duration(days: today.weekday % 7));
    return switch (rule.formula) {
      'today' => sameDay(cellDate, today),
      'yesterday' => sameDay(cellDate, today.subtract(const Duration(days: 1))),
      'tomorrow' => sameDay(cellDate, today.add(const Duration(days: 1))),
      'last7Days' =>
        !cellDate.isBefore(today.subtract(const Duration(days: 6))) &&
            !cellDate.isAfter(today),
      'thisWeek' =>
        !cellDate.isBefore(weekStart) &&
            cellDate.isBefore(weekStart.add(const Duration(days: 7))),
      'lastWeek' =>
        !cellDate.isBefore(weekStart.subtract(const Duration(days: 7))) &&
            cellDate.isBefore(weekStart),
      'nextWeek' =>
        !cellDate.isBefore(weekStart.add(const Duration(days: 7))) &&
            cellDate.isBefore(weekStart.add(const Duration(days: 14))),
      'thisMonth' =>
        cellDate.year == today.year && cellDate.month == today.month,
      'lastMonth' =>
        cellDate.year == monthOffset(-1).year &&
            cellDate.month == monthOffset(-1).month,
      'nextMonth' =>
        cellDate.year == monthOffset(1).year &&
            cellDate.month == monthOffset(1).month,
      _ => false,
    };
  }

  bool matches(SmlConditionalRule rule, SmlCell cell) {
    Object? formula(String source) {
      final anchor = rule.formulaAnchor;
      return _formulas.evaluate(
        source,
        sheet,
        cell.ref,
        rows: cell.ref.row - anchor.row,
        columns: cell.ref.col - anchor.col,
      );
    }

    final importedTextPredicate =
        rule.isTextTest && rule.importedTextCriterion == rule.formula;
    if (importedTextPredicate ||
        rule.kind == SmlConditionalKind.expression ||
        rule.isBlankTest) {
      // Excel retains the text attribute on an incomplete native rule
      // but never applies the style without its worksheet predicate.
      final source = importedTextPredicate
          ? rule.formula2
          : rule.isBlankTest
          ? rule.blankTestFormula
          : rule.formula;
      if (source.trim().isEmpty) return false;
      final value = formula(source);
      if (value is FormulaErrorValue) {
        // Excel considers a native error to be nonblank. Unsupported
        // formulas still provide no style.
        return rule.kind == SmlConditionalKind.notContainsBlanks &&
            !value.isUnsupported;
      }
      return value is bool
          ? value
          : value is num && value.isFinite && value != 0;
    }
    final value = _formulas.cellValue(sheet, cell);
    if (value is FormulaErrorValue) return false;
    final text = value?.toString() ?? '';
    final number = _number(value);
    switch (rule.kind) {
      case SmlConditionalKind.expression:
      case SmlConditionalKind.containsBlanks:
      case SmlConditionalKind.notContainsBlanks:
      case SmlConditionalKind.colorScale:
      case SmlConditionalKind.dataBar:
      case SmlConditionalKind.iconSet:
        return false;
      case SmlConditionalKind.greaterThan:
      case SmlConditionalKind.greaterOrEqual:
      case SmlConditionalKind.lessThan:
      case SmlConditionalKind.lessOrEqual:
        final bound = formula(rule.formula);
        final order = _compareOrderedCellValues(value, bound);
        if (order == null) return false;
        return switch (rule.kind) {
          SmlConditionalKind.greaterThan => order > 0,
          SmlConditionalKind.greaterOrEqual => order >= 0,
          SmlConditionalKind.lessThan => order < 0,
          _ => order <= 0,
        };
      case SmlConditionalKind.equal:
      case SmlConditionalKind.notEqual:
        var bound = formula(rule.formula);
        // The compact rule API also accepts an unquoted text literal. Keep
        // that existing form when it is not an evaluable name or expression.
        if (bound is FormulaErrorValue &&
            _isUnquotedText(rule.formula) &&
            _formulas.workbook.definedName(rule.formula, onSheet: sheet) ==
                null) {
          bound = rule.formula;
        }
        if (bound is FormulaErrorValue ||
            bound is List ||
            bound is FormulaSpill) {
          return false;
        }
        final numericBound = _number(bound);
        final equal = number != null && numericBound != null
            ? number == numericBound
            : text == (bound?.toString() ?? '');
        return rule.kind == SmlConditionalKind.equal ? equal : !equal;
      case SmlConditionalKind.between:
      case SmlConditionalKind.notBetween:
        final first = _number(formula(rule.formula) ?? 0);
        final second = _number(formula(rule.formula2) ?? 0);
        if (first == null || second == null) return false;
        final (lower, upper) = first <= second
            ? (first, second)
            : (second, first);
        final fromLower = _compareOrderedCellValues(value, lower);
        final fromUpper = _compareOrderedCellValues(value, upper);
        if (fromLower == null || fromUpper == null) return false;
        final between = fromLower >= 0 && fromUpper <= 0;
        return rule.kind == SmlConditionalKind.between ? between : !between;
      case SmlConditionalKind.contains:
        return text.toLowerCase().contains(rule.formula.toLowerCase());
      case SmlConditionalKind.beginsWith:
        return text.toLowerCase().startsWith(rule.formula.toLowerCase());
      case SmlConditionalKind.endsWith:
        return text.toLowerCase().endsWith(rule.formula.toLowerCase());
      case SmlConditionalKind.duplicate:
        return text.isNotEmpty &&
            (_aggregate(rule).counts[text.toLowerCase()] ?? 0) > 1;
      case SmlConditionalKind.timePeriod:
        return number == null ? false : _matchesTimePeriod(rule, number);
      case SmlConditionalKind.top:
      case SmlConditionalKind.bottom:
      case SmlConditionalKind.topPercent:
      case SmlConditionalKind.bottomPercent:
      case SmlConditionalKind.aboveAverage:
      case SmlConditionalKind.belowAverage:
        if (number == null) return false;
        final values = _aggregate(rule).numbers;
        if (values.isEmpty) return false;
        if (rule.kind == SmlConditionalKind.aboveAverage ||
            rule.kind == SmlConditionalKind.belowAverage) {
          final mean = _aggregate(rule).mean;
          return rule.kind == SmlConditionalKind.aboveAverage
              ? number > mean
              : number < mean;
        }
        final percent =
            rule.kind == SmlConditionalKind.topPercent ||
            rule.kind == SmlConditionalKind.bottomPercent;
        final limit = percent
            ? ((values.length * rule.rank) / 100).ceil().clamp(1, values.length)
            : rule.rank.clamp(1, values.length);
        return rule.kind == SmlConditionalKind.top ||
                rule.kind == SmlConditionalKind.topPercent
            ? number >= values[values.length - limit]
            : number <= values[limit - 1];
    }
  }

  _ConditionalAggregate _aggregate(SmlConditionalRule rule) =>
      _aggregates.putIfAbsent(rule, () {
        final counts = <String, int>{};
        final numbers = <double>[];
        final compareDuplicates = rule.kind == SmlConditionalKind.duplicate;
        for (final cell in _populatedCellsFor(rule)) {
          final value = _formulas.cellValue(sheet, cell);
          if (value is FormulaErrorValue) continue;
          if (compareDuplicates) {
            final text = value?.toString().toLowerCase() ?? '';
            if (text.isNotEmpty) counts[text] = (counts[text] ?? 0) + 1;
          } else {
            final number = _number(value);
            if (number != null) numbers.add(number);
          }
        }
        numbers.sort();
        return _ConditionalAggregate(counts, numbers);
      });

  Iterable<SmlCell> _populatedCellsFor(SmlConditionalRule rule) sync* {
    if (rule.additionalRanges.isEmpty) {
      yield* _populatedCellsIn(rule.range);
      return;
    }
    final seen = Set<SmlCell>.identity();
    for (final area in rule.ranges) {
      for (final cell in _populatedCellsIn(area)) {
        if (seen.add(cell)) yield cell;
      }
    }
  }

  Iterable<SmlCell> _populatedCellsIn(SmlRange range) sync* {
    final rows = sheet.rows;
    final firstRow = range.minRow;
    final lastRow = range.maxRow;
    final firstColumn = range.minCol;
    final lastColumn = range.maxCol;
    final columnCount = lastColumn - firstColumn + 1;
    Iterable<SmlRow> relevantRows() sync* {
      if (lastRow - firstRow + 1 < rows.length) {
        for (var index = firstRow; index <= lastRow; index++) {
          if (rows[index] case final row?) yield row;
        }
      } else {
        for (final entry in rows.entries) {
          if (entry.key >= firstRow && entry.key <= lastRow) yield entry.value;
        }
      }
    }

    for (final row in relevantRows()) {
      final cells = row.cells;
      if (columnCount < cells.length) {
        for (var index = firstColumn; index <= lastColumn; index++) {
          if (cells[index] case final cell?) {
            if (range.containsRef(cell.ref)) yield cell;
          }
        }
      } else {
        for (final cell in cells.values) {
          if (range.containsRef(cell.ref)) yield cell;
        }
      }
    }
  }

  static int? _compareOrderedCellValues(Object? left, Object? right) {
    // Excel's Cell Value rules sort text after numbers, including a string
    // whose contents look numeric. Treating text as a number loses this order.
    if (left is String && right is num && right.isFinite) return 1;
    if (right is String && left is num && left.isFinite) return -1;
    final a = _number(left ?? 0);
    final b = _number(right ?? 0);
    if (a == null || b == null) return null;
    return a == b ? 0 : a.compareTo(b);
  }

  static double? _number(Object? value) {
    final number = value is num
        ? value.toDouble()
        : value is bool
        ? (value ? 1.0 : 0.0)
        : value is String
        ? double.tryParse(value)
        : null;
    return number != null && number.isFinite ? number : null;
  }

  // Legacy equal/notEqual text literals are language-independent. Text that
  // contains formula syntax must be quoted; explicit references and declared
  // names retain their formula meaning, including errors/unsupported results.
  static bool _isUnquotedText(String source) =>
      source.isNotEmpty &&
      !RegExp(r'[\x00-\x1f=<>+*/^&():;,\[\]$!"-]').hasMatch(source) &&
      !RegExp(r'^[A-Za-z]{1,3}[0-9]+$').hasMatch(source.trim());
}

class _ConditionalAggregate {
  _ConditionalAggregate(this.counts, this.numbers);
  final Map<String, int> counts;
  final List<double> numbers;
  late final double mean = numbers.fold<double>(
    0,
    (sum, number) => sum + number / numbers.length,
  );
}

/// A bounded subset of the existing formula engine for painting. No dynamic
/// references, array generators, volatile functions or workbook writes.
class _ConditionalFormulas {
  _ConditionalFormulas(this.workbook, this.cacheLimit);
  final SmlWorkbook workbook;
  final int? cacheLimit;
  final _values = <(SmlWorksheet, int, int), Object?>{};
  static const _unsupported = FormulaErrorValue('#VALUE!', isUnsupported: true);
  static const _functions = {
    'TRUE',
    'FALSE',
    'AND',
    'OR',
    'XOR',
    'NOT',
    'IF',
    'IFERROR',
    'IFNA',
    'ABS',
    'MOD',
    'INT',
    'ROUND',
    'ROUNDUP',
    'ROUNDDOWN',
    'SUM',
    'MIN',
    'MAX',
    'AVERAGE',
    'COUNT',
    'COUNTA',
    'COUNTBLANK',
    'ISBLANK',
    'ISNUMBER',
    'ISTEXT',
    'ISLOGICAL',
    'ISERROR',
    'ISERR',
    'ISNA',
    'LEN',
    'LOWER',
    'UPPER',
    'TRIM',
    'LEFT',
    'RIGHT',
    'MID',
    'EXACT',
    'FIND',
    'SEARCH',
    'ROW',
    'COLUMN',
    'ROWS',
    'COLUMNS',
  };

  Object? cellValue(SmlWorksheet sheet, SmlCell cell) {
    if (!_valid(cell.ref)) return _unsupported;
    final value = cell.value;
    final formula = cell.formula;
    if (formula?.isNotEmpty == true && (value == null || value == formula)) {
      return _value(sheet, cell.ref, _ConditionalBudget(), supplied: cell);
    }
    return cell.type == SmlCellType.error && value is String
        ? FormulaErrorValue(value)
        : value;
  }

  Object? evaluate(
    String source,
    SmlWorksheet sheet,
    SmlCellRef origin, {
    int rows = 0,
    int columns = 0,
  }) {
    if (source.length > 8192) return _unsupported;
    try {
      final shifted = FormulaRefShift.shift(
        source.trim(),
        rows: rows,
        columns: columns,
      );
      return _evaluate(shifted, sheet, origin, _ConditionalBudget());
    } on Object {
      return _unsupported;
    }
  }

  Object? _evaluate(
    String source,
    SmlWorksheet sheet,
    SmlCellRef origin,
    _ConditionalBudget budget,
  ) {
    if (source.length > 8192) return _unsupported;
    final tokens = FormulaLexer(source, strict: true).tokenize();
    if (tokens.length > 1024) return _unsupported;
    var depth = 0;
    for (final token in tokens) {
      if (token.kind == FormulaTokenKind.lparen && ++depth > 64) {
        return _unsupported;
      }
      if (token.kind == FormulaTokenKind.rparen) depth--;
    }
    final node = parseFormula(source);
    if (!_allowed(node, sheet)) return _unsupported;
    final context = FormulaContext(
      workbook: workbook,
      sheet: sheet,
      origin: origin,
      resolveCell: (target, ref) => _value(target, ref, budget),
    );
    return context.withErrorTypes(() => node.eval(context));
  }

  Object? _value(
    SmlWorksheet sheet,
    SmlCellRef ref,
    _ConditionalBudget budget, {
    SmlCell? supplied,
  }) {
    if (++budget.reads > 8192 || !_valid(ref)) return _unsupported;
    final key = (sheet, ref.col, ref.row);
    if (_values.containsKey(key)) return _values[key];
    if (budget.active.length >= 64) return _unsupported;
    if (!budget.active.add(key)) return const FormulaErrorValue('#CIRC!');
    try {
      final cell = supplied ?? sheet.cellOrNull(ref);
      Object? value = cell?.value;
      if (cell != null &&
          cell.formula?.isNotEmpty == true &&
          (value == null || value == cell.formula)) {
        value = _evaluate(cell.formula!.trim(), sheet, ref, budget);
      } else if (cell?.type == SmlCellType.error && value is String) {
        value = FormulaErrorValue(value);
      }
      final limit = cacheLimit;
      if (limit != null && _values.length >= limit) _values.clear();
      _values[key] = value;
      return value;
    } on Object {
      return _unsupported;
    } finally {
      budget.active.remove(key);
    }
  }

  bool _allowed(FormulaNode node, SmlWorksheet sheet) => switch (node) {
    LiteralNode() || ValueNode() => true,
    ExternalCellNode() => true,
    CellNode() => _valid(node.ref),
    RangeNode(:final range) ||
    ExternalRangeNode(:final range) => _rangeAllowed(range),
    WholeAxisRangeNode() || LambdaInvocationNode() => false,
    BinaryNode() => _allowed(node.left, sheet) && _allowed(node.right, sheet),
    UnaryNode() => _allowed(node.expr, sheet),
    CallNode() =>
      _functions.contains(node.name.toUpperCase()) &&
          node.args.every((arg) => _allowed(arg, sheet)),
    NamedRangeNode() => _nameAllowed(node, sheet),
  };

  bool _nameAllowed(NamedRangeNode node, SmlWorksheet sheet) {
    final table = node.sheetName == null
        ? SmlTable.resolveRef(sheet, node.name)
        : null;
    if (table != null) return _rangeAllowed(table);
    final name = node.resolve(workbook, sheet);
    if (name is SmlNamedRange) return _rangeAllowed(name.range);
    if (name is! SmlFormulaName || name.formula.length > 8192) return false;
    final external = ExternalRangeNode.fromDefinition(name);
    return external == null || _rangeAllowed(external.range);
  }

  static bool _valid(SmlCellRef ref) =>
      ref.col >= 0 &&
      ref.row >= 0 &&
      ref.col < SmlWorksheet.excelColumnCount &&
      ref.row < SmlWorksheet.excelRowCount;
  static bool _rangeAllowed(SmlRange range) =>
      _valid(range.start) &&
      _valid(range.end) &&
      (range.maxCol - range.minCol + 1) * (range.maxRow - range.minRow + 1) <=
          4096;
}

class _ConditionalBudget {
  var reads = 0;
  final active = <(SmlWorksheet, int, int)>{};
}
