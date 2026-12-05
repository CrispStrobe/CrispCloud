part of 'formula_functions.dart';

enum _LambdaArgument { omitted }

final class _FormulaLambda {
  const _FormulaLambda(this.parameters, this.body, this.bindings);

  final List<String> parameters;
  final FormulaNode body;
  final Map<String, Object?> bindings;

  Object? invoke(List<Object?> values, FormulaContext ctx) {
    if (parameters.length != values.length) return _invalidArrayArgument;
    if (ctx.lambdaDepth >= 64) return _BatchArrays._outOfBounds;
    ctx.budget?.spendEvaluation();
    ctx.lambdaDepth++;
    try {
      return _BatchModern.withBindings(ctx, {
        ...bindings,
        for (final (index, name) in parameters.indexed) name: values[index],
      }, () => evaluateArrayOperand(body, ctx));
    } finally {
      ctx.lambdaDepth--;
    }
  }
}

abstract final class _BatchModern {
  static const spillFunctions = {
    'BYCOL',
    'BYROW',
    'MAKEARRAY',
    'MAP',
    'RANDARRAY',
    'REDUCE',
    'SCAN',
    'TRIMRANGE',
  };
  static const functions = {
    ...spillFunctions,
    'ARRAYTOTEXT',
    'ISOMITTED',
    'LAMBDA',
    'VALUETOTEXT',
  };
  static final _definition = RegExp(
    r'^=?\s*(?:_xlfn\.)?LAMBDA\s*\(',
    caseSensitive: false,
  );
  static final _parameter = RegExp(
    r'^[\p{L}_\\][\p{L}\p{N}_\\]*$',
    unicode: true,
  );
  static const _textLimit = 32767;

  static bool isLambdaDefinition(String formula) =>
      _definition.hasMatch(formula.trimLeft());

  static T withBindings<T>(
    FormulaContext ctx,
    Map<String, Object?> bindings,
    T Function() evaluate,
  ) {
    final previous = Map<String, Object?>.of(ctx.lets);
    ctx.lets
      ..clear()
      ..addAll(bindings);
    try {
      return evaluate();
    } finally {
      ctx.lets
        ..clear()
        ..addAll(previous);
    }
  }

  static Object? invoke(
    Object? callee,
    List<FormulaNode> args,
    FormulaContext ctx,
  ) {
    if (callee is FormulaErrorValue) return callee;
    if (callee is! _FormulaLambda) return _invalidArrayArgument;
    if (args.length != callee.parameters.length) return _invalidArrayArgument;
    return callee.invoke([for (final arg in args) _argument(arg, ctx)], ctx);
  }

  static Object? _argument(FormulaNode node, FormulaContext ctx) =>
      node is LiteralNode && node.value == null
      ? _LambdaArgument.omitted
      : evaluateArrayOperand(node, ctx);

  static Object? call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final (min, max) = switch (name) {
      'LAMBDA' => (1, 254),
      'ISOMITTED' => (1, 1),
      'MAP' => (2, 255),
      'BYCOL' || 'BYROW' => (2, 2),
      'MAKEARRAY' || 'REDUCE' || 'SCAN' => (3, 3),
      'RANDARRAY' => (0, 5),
      'TRIMRANGE' => (1, 3),
      'ARRAYTOTEXT' || 'VALUETOTEXT' => (1, 2),
      _ => throw ArgumentError.value(name, 'name'),
    };
    if (args.length < min || args.length > max) return _invalidArrayArgument;
    return switch (name) {
      'LAMBDA' => _lambda(args, ctx),
      'ISOMITTED' => _isOmitted(args.single, ctx),
      'RANDARRAY' => _random(args, ctx),
      'ARRAYTOTEXT' ||
      'VALUETOTEXT' => _toText(args, ctx, array: name == 'ARRAYTOTEXT'),
      'TRIMRANGE' => _trimRange(args, ctx),
      _ => _apply(name, args, ctx),
    };
  }

  static Object _lambda(List<FormulaNode> args, FormulaContext ctx) {
    final parameters = <String>[];
    final seen = <String>{};
    for (final argument in args.take(args.length - 1)) {
      if (argument is! NamedRangeNode || argument.sheetName != null) {
        return _invalidArrayArgument;
      }
      final name = argument.name.toUpperCase();
      if (!_parameter.hasMatch(name) ||
          name == 'R' ||
          name == 'C' ||
          RegExp(r'^R[0-9]+C[0-9]+$').hasMatch(name) ||
          !seen.add(name)) {
        return _invalidArrayArgument;
      }
      parameters.add(name);
    }
    return _FormulaLambda(parameters, args.last, Map.of(ctx.lets));
  }

  static Object _isOmitted(FormulaNode node, FormulaContext ctx) {
    final value = _argument(node, ctx);
    return value is FormulaErrorValue && value.isUnsupported
        ? value
        : value == _LambdaArgument.omitted;
  }

  static Object? _apply(
    String name,
    List<FormulaNode> args,
    FormulaContext ctx,
  ) {
    final lambda = args.last.eval(ctx);
    if (lambda is FormulaErrorValue) return lambda;
    final arity = switch (name) {
      'BYCOL' || 'BYROW' => 1,
      'MAP' => args.length - 1,
      _ => 2,
    };
    if (lambda is! _FormulaLambda || lambda.parameters.length != arity) {
      return _invalidArrayArgument;
    }
    if (name == 'MAKEARRAY') {
      final rows = _scalar(args, 0, ctx);
      final columns = _scalar(args, 1, ctx);
      final error = _firstError([rows, columns]);
      if (error != null) return error;
      final height = asFormulaNumber(rows)?.truncateToDouble();
      final width = asFormulaNumber(columns)?.truncateToDouble();
      if (height == null || width == null || height < 1 || width < 1) {
        return _invalidArrayArgument;
      }
      return _dimensionGrid(ctx, height, width, (row, column) {
        return _element(lambda.invoke([row + 1, column + 1], ctx));
      });
    }
    if (name == 'MAP') {
      final arrays = <_LookupGrid>[];
      for (final arg in args.take(args.length - 1)) {
        final grid = _LookupGrid.resolve(arg, ctx);
        if (grid is! _LookupGrid) return grid;
        arrays.add(grid);
      }
      return _map(arrays, lambda, ctx);
    }
    final input = _LookupGrid.resolve(args[arity == 1 ? 0 : 1], ctx);
    if (input is! _LookupGrid) return input;
    if (arity == 1) {
      return _byLine(input, lambda, ctx, byColumn: name == 'BYCOL');
    }
    return _accumulate(
      input,
      lambda,
      _argument(args.first, ctx),
      ctx,
      scan: name == 'SCAN',
    );
  }

  static Object _map(
    List<_LookupGrid> arrays,
    _FormulaLambda lambda,
    FormulaContext ctx,
  ) {
    final height = arrays.map((array) => array.height).reduce(math.max);
    final width = arrays.map((array) => array.width).reduce(math.max);
    ctx.budget?.spendRange(height * width * arrays.length);
    return _BatchArrays._grid(ctx, height, width, (row, column) {
      if (arrays.any((array) => row >= array.height || column >= array.width)) {
        return _noMatch;
      }
      return _element(
        lambda.invoke([
          for (final array in arrays) array.read(row, column),
        ], ctx),
      );
    });
  }

  static Object _byLine(
    _LookupGrid input,
    _FormulaLambda lambda,
    FormulaContext ctx, {
    required bool byColumn,
  }) {
    ctx.budget?.spendRange(input.height * input.width);
    return _BatchArrays._grid(
      ctx,
      byColumn ? 1 : input.height,
      byColumn ? input.width : 1,
      (row, column) {
        final line = FormulaSpill(
          byColumn
              ? [
                  for (var r = 0; r < input.height; r++)
                    [input.read(r, column)],
                ]
              : [
                  [for (var c = 0; c < input.width; c++) input.read(row, c)],
                ],
        );
        return _element(lambda.invoke([line], ctx));
      },
    );
  }

  static Object? _accumulate(
    _LookupGrid input,
    _FormulaLambda lambda,
    Object? initial,
    FormulaContext ctx, {
    required bool scan,
  }) {
    ctx.budget?.spendRange(input.height * input.width);
    var accumulator = initial;
    Object? next(int row, int column) {
      final value = input.read(row, column);
      accumulator = accumulator == _LambdaArgument.omitted
          ? value
          : lambda.invoke([accumulator, value], ctx);
      return accumulator;
    }

    if (scan) {
      return _BatchArrays._grid(
        ctx,
        input.height,
        input.width,
        (row, column) => _element(next(row, column)),
      );
    }
    for (var row = 0; row < input.height; row++) {
      for (var column = 0; column < input.width; column++) {
        next(row, column);
      }
    }
    return accumulator;
  }

  static Object? _element(Object? result) {
    if (result is _FormulaLambda) return _emptyArray;
    if (result is FormulaSpill) {
      return result.rows.length == 1 && result.rows.single.length == 1
          ? result.rows.single.single
          : _emptyArray;
    }
    return result is List ? _emptyArray : result;
  }

  static Object? _scalar(
    List<FormulaNode> args,
    int index,
    FormulaContext ctx,
  ) => index < args.length ? args[index].eval(ctx) : null;

  static FormulaErrorValue? _firstError(List<Object?> values) =>
      FormulaErrorValue.unsupportedIn(values) ??
      values.whereType<FormulaErrorValue>().firstOrNull;

  static Object _dimensionGrid(
    FormulaContext ctx,
    double height,
    double width,
    Object? Function(int, int) read,
  ) {
    if (!height.isFinite ||
        !width.isFinite ||
        height > SmlWorksheet.excelRowCount ||
        width > SmlWorksheet.excelColumnCount) {
      return _BatchArrays._outOfBounds;
    }
    return _BatchArrays._grid(ctx, height.toInt(), width.toInt(), read);
  }

  static Object _random(List<FormulaNode> args, FormulaContext ctx) {
    final values = [for (final arg in args) arg.eval(ctx)];
    final error = _firstError(values);
    if (error != null) return error;
    double? number(int index, double fallback) {
      final value = values.elementAtOrNull(index);
      return value == null ? fallback : asFormulaNumber(value);
    }

    final height = number(0, 1)?.truncateToDouble();
    final width = number(1, 1)?.truncateToDouble();
    final min = number(2, 0);
    final max = number(3, 1);
    final integer = FormulaFunctions._logicalScalar(
      values.elementAtOrNull(4) ?? false,
    );
    if (height == null ||
        width == null ||
        min == null ||
        max == null ||
        integer == null ||
        height < 1 ||
        width < 1 ||
        min > max) {
      return _invalidArrayArgument;
    }
    final low = integer ? min.ceilToDouble() : min;
    final high = integer ? max.floorToDouble() : max;
    if (low > high) return _invalidArrayArgument;
    if (integer &&
        (low.abs() > 9007199254740991 || high.abs() > 9007199254740991)) {
      return _BatchArrays._outOfBounds;
    }
    final random = math.Random();
    return _dimensionGrid(ctx, height, width, (_, _) {
      final unit = random.nextDouble();
      if (integer) {
        return math.min(high, low + (unit * (high - low + 1)).floorToDouble());
      }
      final interval = high - low;
      return interval.isFinite
          ? low + unit * interval
          : (1 - unit) * low + unit * high;
    });
  }

  static Object _toText(
    List<FormulaNode> args,
    FormulaContext ctx, {
    required bool array,
  }) {
    final option = _scalar(args, 1, ctx);
    if (option is FormulaErrorValue) return option;
    final format = option == null ? 0.0 : asFormulaNumber(option);
    if (format != 0 && format != 1) return _invalidArrayArgument;
    final strict = format == 1;
    final value = evaluateArrayOperand(args.first, ctx);
    final unsupported = FormulaErrorValue.unsupportedIn(value);
    if (unsupported != null) return unsupported;
    if (value is _FormulaLambda) return _invalidArrayArgument;
    String render(Object? entry) => strict && entry is String
        ? '"${entry.replaceAll('"', '""')}"'
        : formulaString(entry ?? 0);

    if (value is! FormulaSpill && value is! List) {
      final text = render(value);
      return _boundedText(array && strict ? '{$text}' : text, ctx);
    }
    final rows = _arrayRows(value);
    if (!array) {
      return _BatchArrays._grid(
        ctx,
        rows.length,
        rows.first.length,
        (row, column) => _boundedText(render(rows[row][column]), ctx),
      );
    }
    final text = StringBuffer();
    if (strict) text.write('{');
    var first = true;
    for (final row in rows) {
      for (final (index, entry) in row.indexed) {
        if (!first) text.write(strict ? (index == 0 ? ';' : ',') : ', ');
        first = false;
        text.write(render(entry));
        if (text.length > _textLimit) return _invalidArrayArgument;
      }
    }
    if (strict) text.write('}');
    return _boundedText(text.toString(), ctx);
  }

  static Object _boundedText(String text, FormulaContext ctx) {
    if (text.length > _textLimit) return _invalidArrayArgument;
    ctx.budget?.spendText(text.length);
    return text;
  }

  static Object _trimRange(List<FormulaNode> args, FormulaContext ctx) {
    final options = [_scalar(args, 1, ctx), _scalar(args, 2, ctx)];
    final error = _firstError(options);
    if (error != null) return error;
    final rowMode = options[0] == null ? 3.0 : asFormulaNumber(options[0]);
    final colMode = options[1] == null ? 3.0 : asFormulaNumber(options[1]);
    if (rowMode == null ||
        colMode == null ||
        rowMode < 0 ||
        rowMode > 3 ||
        rowMode != rowMode.truncateToDouble() ||
        colMode < 0 ||
        colMode > 3 ||
        colMode != colMode.truncateToDouble()) {
      return _invalidArrayArgument;
    }
    final input = _LookupGrid.resolve(args.first, ctx);
    if (input is! _LookupGrid) return input;
    var top = input.height;
    var bottom = -1;
    var left = input.width;
    var right = -1;
    void include(int row, int column) {
      top = math.min(top, row);
      bottom = math.max(bottom, row);
      left = math.min(left, column);
      right = math.max(right, column);
    }

    final source = input.reference;
    final count = input.height * input.width;
    if (rowMode == 0 && colMode == 0) {
      top = left = 0;
      bottom = input.height - 1;
      right = input.width - 1;
    } else if (source != null && count > 32768) {
      for (final cell in ctx.storedCellsIn(source.sheet, source.range)) {
        include(cell.row - source.range.minRow, cell.col - source.range.minCol);
      }
    } else {
      ctx.budget?.spendRange(count);
      for (var row = 0; row < input.height; row++) {
        for (var column = 0; column < input.width; column++) {
          if (input.read(row, column) != null) include(row, column);
        }
      }
    }
    if (bottom < 0) return const FormulaErrorValue('#REF!');
    if ((rowMode.toInt() & 1) == 0) top = 0;
    if ((rowMode.toInt() & 2) == 0) bottom = input.height - 1;
    if ((colMode.toInt() & 1) == 0) left = 0;
    if ((colMode.toInt() & 2) == 0) right = input.width - 1;
    return _BatchArrays._grid(
      ctx,
      bottom - top + 1,
      right - left + 1,
      (row, column) => input.read(row + top, column + left),
    );
  }
}
