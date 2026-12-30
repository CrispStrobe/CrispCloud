part of 'formula_functions.dart';

/// Arrays for functions that take one value: Excel calculates these for each
/// item, and gives as many results.
abstract final class _FormulaLifting {
  static bool _all(int index) => true;
  static bool _first(int index) => index == 0;
  static bool _second(int index) => index == 1;

  static final Map<String, bool Function(int)> _takesOne = {
    for (final name in const [
      'ABS', 'ROUND', 'ROUNDUP', 'ROUNDDOWN', 'MOD', 'POWER', 'POW', 'SQRT', //
      'EXP', 'LN', 'LOG', 'LOG10', 'SIGN', 'INT', 'TRUNC', 'CEILING', 'FLOOR',
      'EVEN', 'ODD', 'FACT', 'QUOTIENT', 'MROUND', 'SIN', 'COS', 'TAN',
      'LEN', 'LENB', 'LEFT', 'LEFTB', 'RIGHT', 'RIGHTB', 'MID', 'MIDB',
      'UPPER', 'LOWER', 'PROPER', 'TRIM', 'CLEAN', 'REPLACE', 'REPLACEB',
      'SUBSTITUTE', 'REPT', 'TEXT', 'VALUE', 'NUMBERVALUE', 'FIND', 'FINDB',
      'SEARCH', 'SEARCHB', 'EXACT', 'CHAR', 'CODE', 'UNICHAR', 'UNICODE',
      'FIXED', 'DOLLAR', 'DATE', 'TIME', 'YEAR', 'MONTH', 'DAY', 'HOUR',
      'MINUTE', 'SECOND', 'WEEKDAY', 'EDATE', 'EOMONTH', 'DAYS', 'DATEDIF',
      'ISBLANK', 'ISERROR', 'ISERR', 'ISNA', 'ISTEXT', 'ISNUMBER', 'ISLOGICAL',
      'ISNONTEXT', 'NOT', 'IFS', 'SWITCH', 'CONCATENATE', 'PV', 'FV', 'PMT',
      'WEEKNUM', 'YEARFRAC', 'DATEVALUE', 'TIMEVALUE', 'CEILING.MATH',
      'FLOOR.MATH', 'CEILING.PRECISE', 'FLOOR.PRECISE', 'ISO.CEILING',
    ])
      name: _all,
    for (final name in const ['COUNTIF', 'SUMIF', 'AVERAGEIF']) name: _second,
    'COUNTIFS': (index) => index.isOdd,
    for (final name in const ['SUMIFS', 'AVERAGEIFS', 'MAXIFS', 'MINIFS'])
      name: (index) => index > 0 && index.isEven,
    'VLOOKUP': (index) => index == 0 || index == 2,
    'HLOOKUP': (index) => index == 0 || index == 2,
    for (final name in const ['MATCH', 'LOOKUP', 'RANK', 'XLOOKUP', 'XMATCH'])
      name: _first,
    'NETWORKDAYS': (index) => index < 2,
    'INDEX': (index) => index > 0,
  };

  /// Functions whose arguments are arrays even in the formulas of older files.
  static const arrayFunctions = {
    'SUMPRODUCT',
    'MMULT',
    'MDETERM',
    'MINVERSE',
    'SUMXMY2',
    'SUMX2MY2',
    'SUMX2PY2',
    'LOOKUP',
    'FREQUENCY',
  };

  static bool _mayBeArray(FormulaNode node) => switch (node) {
    RangeNode(:final range) ||
    ExternalRangeNode(:final range) => !range.isSingleCell,
    LiteralNode(:final value) ||
    ValueNode(:final value) => value is FormulaSpill,
    BinaryNode(:final left, :final right) =>
      _mayBeArray(left) || _mayBeArray(right),
    UnaryNode(:final expr) => _mayBeArray(expr),
    CellNode() || ExternalCellNode() => false,
    WholeAxisRangeNode() ||
    NamedRangeNode() ||
    CallNode() ||
    LambdaInvocationNode() => true,
  };

  /// Whether [node] calculates with each of several values, so that Excel must
  /// be told that it is no formula of the older kind.
  static bool mayLift(FormulaNode node) => switch (node) {
    BinaryNode(:final left, :final right) =>
      _mayBeArray(left) || _mayBeArray(right),
    UnaryNode(:final expr) => _mayBeArray(expr),
    RangeNode(:final range) ||
    ExternalRangeNode(:final range) => !range.isSingleCell,
    CallNode(:final name, :final args) =>
      switch (_takesOne[FormulaFunctions.stripFutureFunctionPrefix(
            name.toUpperCase(),
          )]) {
            final takesOne? => args.indexed.any(
              (entry) => takesOne(entry.$1) && _mayBeArray(entry.$2),
            ),
            null => false,
          } ||
          args.any(mayLift),
    _ => false,
  };

  /// The results of [name] for each item, or null if all are single values.
  static (Object?,)? call(
    String name,
    List<FormulaNode> args,
    FormulaContext ctx,
  ) {
    if (name == 'SUBTOTAL') return _subtotals(args, ctx);
    final takesOne = _takesOne[name];
    if (takesOne == null) return null;
    if (!args.indexed.any(
      (entry) => takesOne(entry.$1) && _mayBeArray(entry.$2),
    )) {
      return null;
    }
    final values = <Object?>[
      for (final (index, arg) in args.indexed)
        takesOne(index) && _isOperand(arg) ? evaluateOperand(arg, ctx) : null,
    ];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return (unsupported,);
    Object? result(Object? Function(Object? value) pick) =>
        FormulaFunctions._call(name, [
          for (final (index, arg) in args.indexed)
            takesOne(index) && _isOperand(arg)
                ? ValueNode(pick(values[index]))
                : arg,
        ], ctx);
    if (!values.any((value) => value is FormulaSpill)) {
      return (result((value) => value),);
    }
    return (
      over(
        values,
        ctx,
        (row, column) => result((value) => item(value, row, column)),
      ),
    );
  }

  static bool _isOperand(FormulaNode node) =>
      node is! LiteralNode || node.value is FormulaSpill;

  /// `SUBTOTAL(3,OFFSET(A1,ROW(A1:A9)-1,0))` tells for each row whether it is
  /// shown.
  static (Object?,)? _subtotals(List<FormulaNode> args, FormulaContext ctx) {
    if (args.length != 2) return null;
    final reference = args[1];
    if (reference is! CallNode ||
        reference.name.toUpperCase() != 'OFFSET' ||
        reference.args.isEmpty ||
        !reference.args.skip(1).any(_mayBeArray)) {
      return null;
    }
    final values = [
      for (final arg in reference.args.skip(1))
        _isOperand(arg) ? evaluateOperand(arg, ctx) : null,
    ];
    if (!values.any((value) => value is FormulaSpill)) return null;
    return (
      over(
        values,
        ctx,
        (row, column) => FormulaFunctions._call('SUBTOTAL', [
          args.first,
          CallNode('OFFSET', [
            reference.args.first,
            for (final (index, arg) in reference.args.skip(1).indexed)
              _isOperand(arg)
                  ? ValueNode(item(values[index], row, column))
                  : arg,
          ]),
        ], ctx),
      ),
    );
  }

  /// The item of [value] for a place in the result. Single values, rows and
  /// columns are repeated.
  static Object? item(Object? value, int row, int column) {
    if (value is! FormulaSpill) return value;
    final rows = value.rows;
    final r = rows.length == 1 ? 0 : row;
    if (r >= rows.length) return _noMatch;
    final c = rows[r].length == 1 ? 0 : column;
    return c < rows[r].length ? rows[r][c] : _noMatch;
  }

  static Object? over(
    List<Object?> values,
    FormulaContext ctx,
    Object? Function(int row, int column) evaluate,
  ) {
    var height = 1;
    var width = 1;
    for (final value in values) {
      if (value is! FormulaSpill) continue;
      if (value.rows.isEmpty || value.rows.first.isEmpty) return _emptyArray;
      height = math.max(height, value.rows.length);
      width = math.max(width, value.rows.first.length);
    }
    ctx
      ..budget?.spendRange(height * width)
      ..usedArray();
    return FormulaSpill([
      for (var row = 0; row < height; row++)
        [
          for (var column = 0; column < width; column++)
            switch (ctx.finiteScalar(evaluate(row, column))) {
              FormulaSpill(:final rows) => rows.firstOrNull?.firstOrNull,
              final List<Object?> list => list.firstOrNull,
              final value => value,
            },
        ],
    ]);
  }

  static Object? choose(List<FormulaNode> args, FormulaContext ctx) {
    final condition = args.isEmpty ? null : evaluateOperand(args[0], ctx);
    final unsupported = FormulaErrorValue.unsupportedIn(condition);
    if (unsupported != null) return unsupported;
    if (condition is! FormulaSpill) {
      if (condition is FormulaErrorValue) return condition;
      if (condition is List) return ctx.error('#VALUE!');
      final selected = FormulaFunctions._truth(condition) ? 1 : 2;
      return args.length > selected
          ? evaluateArrayOperand(args[selected], ctx)
          : selected == 1;
    }
    final branches = [
      for (var index = 1; index < 3; index++)
        index < args.length
            ? evaluateArrayOperand(args[index], ctx)
            : index == 1,
    ];
    final opaque = FormulaErrorValue.unsupportedIn(branches);
    if (opaque != null) return opaque;
    // Excel needs to be told so for IF even within SUMPRODUCT.
    ctx.usedArray(always: true);
    return over([condition, ...branches], ctx, (row, column) {
      final value = item(condition, row, column);
      if (value is FormulaErrorValue) return value;
      final truth = FormulaFunctions._logicalScalar(value);
      if (truth == null) return ctx.error('#VALUE!');
      return item(branches[truth ? 0 : 1], row, column) ?? 0;
    });
  }

  static Object? select(List<FormulaNode> args, FormulaContext ctx) {
    final index = args.isEmpty ? null : evaluateOperand(args[0], ctx);
    Object? position(Object? value) {
      if (value is FormulaErrorValue) return value;
      final number = value is String
          ? ctx.textNumber(value)
          : asFormulaNumber(value);
      final at = number?.truncate() ?? 0;
      return at < 1 || at >= args.length ? ctx.error('#VALUE!') : at;
    }

    if (index is! FormulaSpill) {
      final at = position(index);
      return at is int ? evaluateArrayOperand(args[at], ctx) : at;
    }
    final chosen = [
      for (final row in index.rows) [for (final value in row) position(value)],
    ];
    final values = {
      for (final at in {for (final row in chosen) ...row.whereType<int>()})
        at: evaluateArrayOperand(args[at], ctx),
    };
    final unsupported = FormulaErrorValue.unsupportedIn(values.values.toList());
    if (unsupported != null) return unsupported;
    final positions = FormulaSpill(chosen);
    return over([positions, ...values.values], ctx, (row, column) {
      final at = item(positions, row, column);
      return at is int ? item(values[at], row, column) ?? 0 : at;
    });
  }

  /// The numbers of the rows or columns of a reference.
  static Object? position(
    List<FormulaNode> args,
    FormulaContext ctx, {
    required bool row,
  }) {
    if (args.isEmpty) return (row ? ctx.origin.row : ctx.origin.col) + 1;
    final arg = args.first;
    if (arg case ExternalCellNode(:final ref) || CellNode(:final ref)) {
      return (row ? ref.row : ref.col) + 1;
    }
    final SmlRange range;
    final external = arg is NamedRangeNode ? arg.externalTarget(ctx) : arg;
    if (external is ExternalRangeNode) {
      range = external.range;
    } else {
      final target = FormulaFunctions._subtotalReference(ctx, arg);
      if (target is! ({SmlRange range, SmlWorksheet sheet})) {
        return target is FormulaErrorValue ? target : ctx.error('#VALUE!');
      }
      range = target.range;
    }
    final first = row ? range.minRow : range.minCol;
    final count = (row ? range.maxRow : range.maxCol) - first + 1;
    if (count == 1 || ctx.intersects) return first + 1;
    ctx
      ..budget?.spendRange(count)
      ..usedArray();
    return row
        ? FormulaSpill([
            for (var index = 0; index < count; index++) [first + index + 1],
          ])
        : FormulaSpill([
            [for (var index = 0; index < count; index++) first + index + 1],
          ]);
  }
}
