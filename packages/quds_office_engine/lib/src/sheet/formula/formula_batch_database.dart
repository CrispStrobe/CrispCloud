part of 'formula_functions.dart';

typedef _DatabaseCondition = Object Function(int row);

/// The database functions interpret rows under matching criteria headers as
/// conjunctions, and combine those rows as alternatives.
abstract final class _BatchDatabase {
  static const functions = {
    'DAVERAGE',
    'DCOUNT',
    'DCOUNTA',
    'DGET',
    'DMAX',
    'DMIN',
    'DPRODUCT',
    'DSTDEV',
    'DSTDEVP',
    'DSUM',
    'DVAR',
    'DVARP',
  };

  static const _invalid = FormulaErrorValue('#VALUE!');
  static const _division = FormulaErrorValue('#DIV/0!');
  static const _numberError = FormulaErrorValue('#NUM!');

  static Object? call(String name, List<FormulaNode> args, FormulaContext ctx) {
    if (args.length != 3) return _invalid;
    final db = _BatchConversion._reference(args[0], ctx);
    if (db is FormulaErrorValue) return db;
    if (db is! ({SmlRange range, SmlWorksheet sheet})) return _invalid;
    final criterion = _BatchConversion._reference(args[2], ctx);
    if (criterion is FormulaErrorValue) return criterion;
    if (criterion is! ({SmlRange range, SmlWorksheet sheet})) return _invalid;

    final database = _DatabaseCells(ctx, db.range, db.sheet);
    final criteria = _DatabaseCells(ctx, criterion.range, criterion.sheet);
    if (criteria.height < 2) return _invalid;
    final headers = <String, int>{};
    for (var col = 0; col < database.width; col++) {
      final label = database.read(0, col);
      if (label is FormulaErrorValue) return label;
      if (label != null) {
        headers.putIfAbsent(formulaString(label).toLowerCase(), () => col);
      }
    }

    final count = name == 'DCOUNT' || name == 'DCOUNTA';
    final fieldValue = args[1].eval(ctx);
    if (fieldValue is FormulaErrorValue) return fieldValue;
    final int? field;
    if (fieldValue == null && count && args[1] is LiteralNode) {
      field = null;
    } else {
      field = switch (fieldValue) {
        String() => headers[fieldValue.toLowerCase()],
        num() when fieldValue >= 1 && fieldValue < database.width + 1 =>
          fieldValue.truncate() - 1,
        _ => null,
      };
      if (field == null) return _invalid;
    }

    final compiled = _compile(criteria, database, headers);
    if (compiled is! List<List<_DatabaseCondition>>) return compiled;

    var totalMatches = 0;
    var totalNumbers = 0;
    var sum = 0.0;
    double? extreme;
    var product = 1.0;
    final measureVariance = const {
      'DSTDEV',
      'DSTDEVP',
      'DVAR',
      'DVARP',
    }.contains(name);
    final numbers = <double>[];
    Object? single;
    for (var row = 1; row < database.height; row++) {
      ctx.budget?.spendRange(1);
      final match = _matches(compiled, row, ctx);
      if (match is FormulaErrorValue) return match;
      if (match != true) continue;

      if (name == 'DGET' && totalMatches != 0) return _numberError;
      final value = field == null ? null : database.read(row, field);
      if (value is FormulaErrorValue && value.isUnsupported) return value;
      if (name == 'DGET') {
        single = value;
        totalMatches++;
        continue;
      }
      if (count) {
        if (field == null ||
            (name == 'DCOUNT' ? value is num : value != null)) {
          totalMatches++;
        }
        continue;
      }
      if (value is FormulaErrorValue) return value;
      if (value is! num) continue;
      final number = value.toDouble();
      totalNumbers++;
      switch (name) {
        case 'DSUM':
        case 'DAVERAGE':
          sum += number;
        case 'DMAX':
          extreme = extreme == null ? number : math.max(extreme, number);
        case 'DMIN':
          extreme = extreme == null ? number : math.min(extreme, number);
        case 'DPRODUCT':
          product *= number;
        default:
          if (measureVariance) numbers.add(number);
      }
    }

    return switch (name) {
      'DCOUNT' || 'DCOUNTA' => totalMatches,
      'DGET' => totalMatches == 0 ? _invalid : single ?? _invalid,
      'DSUM' => sum,
      'DAVERAGE' => totalNumbers == 0 ? _division : sum / totalNumbers,
      'DMAX' || 'DMIN' => extreme ?? 0,
      'DPRODUCT' => totalNumbers == 0 ? 0 : product,
      'DSTDEV' || 'DSTDEVP' =>
        numbers.isEmpty
            ? _division
            : FormulaFunctions._statistic(name.substring(1), numbers),
      _ =>
        numbers.isEmpty
            ? _division
            : FormulaFunctions._statistic(name.substring(1), numbers),
    };
  }

  static Object _compile(
    _DatabaseCells criteria,
    _DatabaseCells database,
    Map<String, int> headers,
  ) {
    final columns = <int?>[];
    for (var col = 0; col < criteria.width; col++) {
      final label = criteria.read(0, col);
      if (label is FormulaErrorValue) return label;
      columns.add(
        label == null ? null : headers[formulaString(label).toLowerCase()],
      );
    }

    final groups = <List<_DatabaseCondition>>[];
    for (var row = 1; row < criteria.height; row++) {
      final group = <_DatabaseCondition>[];
      for (final (col, field) in columns.indexed) {
        if (field == null) {
          final formula = criteria.formula(row, col);
          if (formula != null && formula.isNotEmpty) {
            group.add(
              (record) => criteria.evaluateForRecord(formula, row, col, record),
            );
            continue;
          }
        }
        final term = criteria.read(row, col);
        if (term is FormulaErrorValue && term.isUnsupported) return term;
        if (term == null || term == '') continue;
        if (field == null) {
          // An unmatched heading is used for a predicate column. A numeric
          // literal there is a constant predicate, as in calculated criteria.
          group.add((_) => _isTrue(term));
          continue;
        }

        final matches = _compileTerm(term, criteria.context);
        group.add((record) {
          final value = database.read(record, field);
          if (value is FormulaErrorValue && value.isUnsupported) return value;
          return matches(value);
        });
      }
      // A wholly blank criteria row selects all records.
      if (group.isEmpty) return <List<_DatabaseCondition>>[group];
      groups.add(group);
    }
    return groups;
  }

  static Object _matches(
    List<List<_DatabaseCondition>> groups,
    int row,
    FormulaContext ctx,
  ) {
    for (final group in groups) {
      var matched = true;
      for (final condition in group) {
        ctx.budget?.spendEvaluation();
        final result = condition(row);
        if (result is FormulaErrorValue) return result;
        if (result != true) {
          matched = false;
          break;
        }
      }
      if (matched) return true;
    }
    return false;
  }

  static bool _isTrue(Object? value) =>
      value == true || value is num && value != 0;

  static final _wildcard = RegExp(r'[?*~]');

  static bool Function(Object?) _compileTerm(Object term, FormulaContext ctx) {
    if (term is FormulaErrorValue) {
      return (value) => value is FormulaErrorValue && value.code == term.code;
    }
    if (term is String) {
      ctx.budget?.spendText(term.length);
      if (!FormulaFunctions._criteriaOperator.hasMatch(term) &&
          !_wildcard.hasMatch(term) &&
          double.tryParse(term) == null &&
          !const {'true', 'false'}.contains(term.toLowerCase())) {
        final prefix = term.toLowerCase();
        return (value) =>
            value is String && value.toLowerCase().startsWith(prefix);
      }
    }
    return FormulaFunctions._compileCriterion(term);
  }
}

final class _DatabaseCells {
  const _DatabaseCells(this.context, this.range, this.sheet);

  final FormulaContext context;
  final SmlRange range;
  final SmlWorksheet sheet;

  int get height => range.maxRow - range.minRow + 1;
  int get width => range.maxCol - range.minCol + 1;

  SmlCellRef _ref(int row, int col) =>
      SmlCellRef(range.minCol + col, range.minRow + row);

  Object? read(int row, int col) {
    context.budget?.spendRange(1);
    return context.valueOf(_ref(row, col), onSheet: sheet);
  }

  String? formula(int row, int col) =>
      sheet.cellOrNull(_ref(row, col))?.formula;

  Object evaluateForRecord(String formula, int row, int col, int record) {
    // Excel expects the relative references in a calculated criterion to
    // point to the first data record and fills them down as it tests records.
    context.budget?.spendText(formula.length);
    final shifted = FormulaRefShift.shift(formula, rows: record - 1);
    final result = evaluateFormulaForCache(
      shifted,
      FormulaContext(
        workbook: context.workbook,
        sheet: sheet,
        origin: _ref(row + record - 1, col),
        resolveCell: (target, ref) => context.valueOf(ref, onSheet: target),
        resolveSpill: context.resolveSpill,
        budget: context.budget,
      ),
    );
    if (result is FormulaErrorValue && result.isUnsupported) return result;
    return _BatchDatabase._isTrue(result);
  }
}
