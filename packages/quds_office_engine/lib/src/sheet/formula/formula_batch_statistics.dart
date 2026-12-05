part of 'formula_functions.dart';

abstract final class _BatchStatistics {
  static const functions = {
    'LARGE',
    'SMALL',
    'PERCENTILE.INC',
    'PERCENTILE.EXC',
    'QUARTILE.INC',
    'QUARTILE.EXC',
    'RANK.EQ',
    'RANK.AVG',
    'CORREL',
    'GEOMEAN',
    'HARMEAN',
    'TRIMMEAN',
  };

  static const _numberError = FormulaErrorValue('#NUM!');
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _divisionError = FormulaErrorValue('#DIV/0!');
  static const _notAvailable = FormulaErrorValue('#N/A');

  static Object call(String name, List<FormulaNode> args, FormulaContext ctx) {
    switch (name) {
      case 'GEOMEAN':
      case 'HARMEAN':
        return _positiveMean(args, ctx, geometric: name == 'GEOMEAN');
      case 'RANK.EQ':
      case 'RANK.AVG':
        return _rank(args, ctx, averageTies: name == 'RANK.AVG');
      case 'CORREL':
        return _correl(args, ctx);
      default:
        if (args.length != 2) return _valueError;
        final values = _arrayNumbers(args[0], ctx);
        if (values is! List<double>) return values;
        if (values.isEmpty) return _numberError;
        values.sort();
        return _mapParameter(args[1], ctx, (parameter) {
          if (name == 'TRIMMEAN') return _trimmedMean(values, parameter, ctx);
          if (name == 'LARGE' || name == 'SMALL') {
            if (parameter < 1 || parameter > values.length) return _numberError;
            // Excel rounds toward the smaller value in the sorted data.
            return values[name == 'LARGE'
                ? values.length - parameter.ceil()
                : parameter.floor() - 1];
          }
          final inclusive = name.endsWith('.INC');
          if (name.startsWith('QUARTILE')) {
            final quartile = parameter.truncateToDouble();
            if (quartile < 0 || quartile > 4) return _numberError;
            return _percentile(values, quartile / 4, inclusive: inclusive);
          }
          return _percentile(values, parameter, inclusive: inclusive);
        });
    }
  }

  static Object _number(Object? value) {
    if (value is FormulaErrorValue) return value;
    if (value is FormulaSpill || value is List) {
      return FormulaErrorValue.unsupportedIn(value) ??
          const FormulaErrorValue('#VALUE!', isUnsupported: true);
    }
    final number = value == null ? 0.0 : asFormulaNumber(value);
    if (number == null) return _valueError;
    return number.isFinite ? number : _numberError;
  }

  static Object _mapParameter(
    FormulaNode node,
    FormulaContext ctx,
    Object Function(double) calculate,
  ) {
    Object map(Object? value) {
      final number = _number(value);
      return number is double ? calculate(number) : number;
    }

    final argument = evaluateArrayOperand(node, ctx);
    if (argument is FormulaSpill) {
      ctx.budget?.spendRange(argument.rows.fold(0, (n, row) => n + row.length));
      return FormulaSpill([
        for (final row in argument.rows) [for (final value in row) map(value)],
      ]);
    }
    if (argument is List<Object?>) {
      ctx.budget?.spendRange(argument.length);
      return FormulaSpill([
        for (final value in argument) [map(value)],
      ]);
    }
    return map(argument);
  }

  static Object? _evaluateData(FormulaNode node, FormulaContext ctx) =>
      node is WholeAxisRangeNode
      ? node.sparseValues(ctx, numericOnly: true)
      : evaluateArrayOperand(node, ctx);

  static Object _arrayNumbers(FormulaNode node, FormulaContext ctx) {
    final data = _evaluateData(node, ctx);
    final values = data is List<Object?> ? data : flattenValues(data);
    final error =
        FormulaErrorValue.unsupportedIn(values) ??
        values.whereType<FormulaErrorValue>().firstOrNull;
    return error ??
        values.whereType<num>().map((value) => value.toDouble()).toList();
  }

  static Object _percentile(
    List<double> values,
    double percentile, {
    required bool inclusive,
  }) {
    final last = values.length - 1;
    final denominator = values.length + 1;
    if (inclusive
        ? percentile < 0 || percentile > 1
        : percentile < 1 / denominator ||
              percentile > values.length / denominator) {
      return _numberError;
    }
    final offset =
        (inclusive ? last * percentile : denominator * percentile - 1)
            .clamp(0, last)
            .toDouble();
    final index = offset.floor();
    final fraction = offset - index;
    if (index == last || fraction == 0) return values[index];
    final low = values[index];
    final high = values[index + 1];
    // The usual difference form can overflow for opposite-signed endpoints.
    return low < 0 && high > 0
        ? (1 - fraction) * low + fraction * high
        : low + fraction * (high - low);
  }

  static Object _rank(
    List<FormulaNode> args,
    FormulaContext ctx, {
    required bool averageTies,
  }) {
    if (args.length < 2 || args.length > 3) return _valueError;
    final values = _arrayNumbers(args[1], ctx);
    if (values is! List<double>) return values;
    final order = args.length == 3
        ? _number(evaluateArrayOperand(args[2], ctx))
        : 0.0;
    if (order is! double) return order;
    values.sort();
    return _mapParameter(args[0], ctx, (target) {
      final lower = _rankBoundary(values, target, inclusive: false);
      if (lower == values.length || values[lower] != target) {
        return _notAvailable;
      }
      final upper = _rankBoundary(values, target, inclusive: true);
      final ahead = order == 0 ? values.length - upper : lower;
      return ahead + 1 + (averageTies ? (upper - lower - 1) / 2 : 0);
    });
  }

  static int _rankBoundary(
    List<double> sorted,
    double target, {
    required bool inclusive,
  }) {
    var low = 0;
    var high = sorted.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (sorted[middle] < target || inclusive && sorted[middle] == target) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  static Object _positiveMean(
    List<FormulaNode> args,
    FormulaContext ctx, {
    required bool geometric,
  }) {
    if (args.isEmpty || args.length > 255) return _valueError;
    final values = <double>[];
    FormulaErrorValue? firstError;
    for (final arg in args) {
      final value = _evaluateData(arg, ctx);
      final error = FormulaErrorValue.unsupportedIn(value);
      if (error != null) return error;
      if (value is List ||
          value is FormulaSpill ||
          FormulaFunctions._isReferenceArgument(arg, ctx)) {
        for (final item
            in value is List<Object?> ? value : flattenValues(value)) {
          if (item is FormulaErrorValue) firstError ??= item;
          if (item is num) values.add(item.toDouble());
        }
      } else if (value is FormulaErrorValue) {
        firstError ??= value;
      } else {
        final number = asFormulaNumber(value);
        if (number == null) {
          firstError ??= _valueError;
        } else {
          values.add(number);
        }
      }
    }
    if (firstError != null) return firstError;
    if (values.isEmpty ||
        values.any((value) => value <= 0 || !value.isFinite)) {
      return _numberError;
    }
    if (values.length == 1) return values.single;
    if (geometric) {
      final sum = values.fold<double>(0, (sum, value) => sum + math.log(value));
      return math.exp(sum / values.length);
    }
    final smallest = values.reduce(math.min);
    final scaled = values.fold<double>(
      0,
      (sum, value) => sum + smallest / value,
    );
    return smallest / (scaled / values.length);
  }

  static Object _trimmedMean(
    List<double> values,
    double proportion,
    FormulaContext ctx,
  ) {
    if (proportion < 0 || proportion >= 1) return _numberError;
    final trim = (values.length * proportion / 2).floor();
    final remaining = values.length - 2 * trim;
    if (remaining == 0) return _numberError;
    ctx.budget?.spendRange(remaining);
    var sum = 0.0;
    for (var index = trim; index < trim + remaining; index++) {
      sum += values[index] / remaining;
    }
    return sum;
  }

  static Object _correl(List<FormulaNode> args, FormulaContext ctx) {
    if (args.length != 2) return _valueError;
    final left = _LookupGrid.resolve(args[0], ctx);
    if (left is! _LookupGrid) return left;
    final right = _LookupGrid.resolve(args[1], ctx);
    if (right is! _LookupGrid) return right;
    final length = left.width * left.height;
    if (length != right.width * right.height) return _notAvailable;
    var count = 0;
    var xMean = 0.0;
    var yMean = 0.0;
    var xSquares = 0.0;
    var ySquares = 0.0;
    var covariance = 0.0;
    FormulaErrorValue? firstError;
    for (final index in _positions(left, right, length, ctx)) {
      final x = left.read(index ~/ left.width, index % left.width);
      final y = right.read(index ~/ right.width, index % right.width);
      if (x is FormulaErrorValue) {
        if (x.isUnsupported) return x;
        firstError ??= x;
      }
      if (y is FormulaErrorValue) {
        if (y.isUnsupported) return y;
        firstError ??= y;
      }
      if (x is! num || y is! num) continue;
      count++;
      final xDelta = x - xMean;
      final yDelta = y - yMean;
      xMean += xDelta / count;
      yMean += yDelta / count;
      xSquares += xDelta * (x - xMean);
      ySquares += yDelta * (y - yMean);
      covariance += xDelta * (y - yMean);
    }
    if (firstError != null) return firstError;
    if (count < 2 || xSquares == 0 || ySquares == 0) return _divisionError;
    final result = covariance / math.sqrt(xSquares) / math.sqrt(ySquares);
    return result.isFinite ? result.clamp(-1, 1) : _numberError;
  }

  static Iterable<int> _positions(
    _LookupGrid left,
    _LookupGrid right,
    int length,
    FormulaContext ctx,
  ) {
    if (length < 16384 || left.reference == null || right.reference == null) {
      return Iterable.generate(length);
    }
    final occupied = <int>{};
    for (final grid in [left, right]) {
      final source = grid.reference!;
      for (final ref in ctx.storedCellsIn(source.sheet, source.range)) {
        occupied.add(
          (ref.row - source.range.minRow) * grid.width +
              ref.col -
              source.range.minCol,
        );
      }
    }
    return occupied.toList()..sort();
  }
}
