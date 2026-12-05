part of 'formula_functions.dart';

abstract final class _BatchRegression {
  static const functions = {
    'SLOPE',
    'INTERCEPT',
    'FORECAST',
    'FORECAST.LINEAR',
    'RSQ',
    'STEYX',
    'COVARIANCE.P',
    'COVARIANCE.S',
    'PEARSON',
    'STANDARDIZE',
    'SKEW',
    'KURT',
  };

  static const _numberError = FormulaErrorValue('#NUM!');
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _divisionError = FormulaErrorValue('#DIV/0!');
  static const _notAvailable = FormulaErrorValue('#N/A');

  static Object call(String name, List<FormulaNode> args, FormulaContext ctx) {
    if (name == 'SKEW' || name == 'KURT') {
      return _shape(args, ctx, kurtosis: name == 'KURT');
    }
    if (name == 'STANDARDIZE') {
      return _standardize(args, ctx);
    }
    final forecast = name == 'FORECAST' || name == 'FORECAST.LINEAR';
    if (args.length != (forecast ? 3 : 2)) return _valueError;
    return _paired(name, args, ctx, forecast: forecast);
  }

  static Object _paired(
    String name,
    List<FormulaNode> args,
    FormulaContext ctx, {
    required bool forecast,
  }) {
    final ys = _LookupGrid.resolve(args[forecast ? 1 : 0], ctx);
    if (ys is! _LookupGrid) return ys;
    final xs = _LookupGrid.resolve(args[forecast ? 2 : 1], ctx);
    if (xs is! _LookupGrid) return xs;
    final length = xs.height * xs.width;
    if (length != ys.height * ys.width) return _notAvailable;

    var count = 0;
    var xOrigin = 0.0;
    var yOrigin = 0.0;
    var xMean = 0.0;
    var yMean = 0.0;
    var xSquares = 0.0;
    var ySquares = 0.0;
    var covariance = 0.0;
    FormulaErrorValue? firstError;
    final arrayCells =
        (xs.reference == null ? 1 : 0) + (ys.reference == null ? 1 : 0);
    final positions = _BatchStatistics._positions(ys, xs, length, ctx);
    Iterable<(Object?, Object?)> pairs() sync* {
      for (final index in positions) {
        ctx.budget?.spendRange(arrayCells);
        yield (
          xs.read(index ~/ xs.width, index % xs.width),
          ys.read(index ~/ ys.width, index % ys.width),
        );
      }
    }

    for (final (x, y) in pairs()) {
      if (y is FormulaErrorValue) {
        if (y.isUnsupported) return y;
        firstError ??= y;
      }
      if (x is FormulaErrorValue) {
        if (x.isUnsupported) return x;
        firstError ??= x;
      }
      if (x is! num || y is! num) continue;
      if (count == 0) {
        xOrigin = x.toDouble();
        yOrigin = y.toDouble();
      }
      // Center the input on the first observation before updating the means.
      // This preserves small differences between large, nearby measurements.
      final xc = x - xOrigin;
      final yc = y - yOrigin;
      count++;
      final dx = xc - xMean;
      final dy = yc - yMean;
      xMean += dx / count;
      yMean += dy / count;
      xSquares += dx * (xc - xMean);
      ySquares += dy * (yc - yMean);
      covariance += dx * (yc - yMean);
    }
    if (firstError != null) return firstError;

    switch (name) {
      case 'COVARIANCE.P':
        return count == 0 ? _divisionError : covariance / count;
      case 'COVARIANCE.S':
        return count < 2 ? _divisionError : covariance / (count - 1);
      case 'PEARSON':
      case 'RSQ':
        if (xSquares == 0 || ySquares == 0) return _divisionError;
        final r = covariance / math.sqrt(xSquares) / math.sqrt(ySquares);
        if (!r.isFinite) return _numberError;
        final coefficient = r.clamp(-1, 1);
        return name == 'RSQ' ? coefficient * coefficient : coefficient;
      case 'STEYX':
        if (count < 3 || xSquares == 0) return _divisionError;
        final slope = covariance / xSquares;
        var residualSquares = 0.0;
        // Calculating residuals individually avoids subtracting two nearly
        // equal sums when the observations lie close to the fitted line.
        for (final (x, y) in pairs()) {
          if (x is! num || y is! num) continue;
          final residual =
              ((y - yOrigin) - yMean) - slope * ((x - xOrigin) - xMean);
          residualSquares += residual * residual;
        }
        return math.sqrt(residualSquares / (count - 2));
      default:
        if (forecast) {
          return _BatchStatistics._mapParameter(args[0], ctx, (target) {
            if (xSquares == 0) return _divisionError;
            final slope = covariance / xSquares;
            return ctx.finiteScalar(
              yOrigin + (yMean + slope * ((target - xOrigin) - xMean)),
            )!;
          });
        }
        if (xSquares == 0) return _divisionError;
        final slope = covariance / xSquares;
        return name == 'SLOPE'
            ? slope
            : yOrigin + (yMean - slope * xMean) - slope * xOrigin;
    }
  }

  static Object _standardize(List<FormulaNode> args, FormulaContext ctx) {
    if (args.length != 3) return _valueError;
    final values = [for (final arg in args) evaluateArrayOperand(arg, ctx)];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return unsupported;

    Object zScore(Object? datum, Object? average, Object? deviation) {
      final x = _BatchStatistics._number(datum);
      if (x is! double) return x;
      final mean = _BatchStatistics._number(average);
      if (mean is! double) return mean;
      final sigma = _BatchStatistics._number(deviation);
      if (sigma is! double) return sigma;
      if (sigma <= 0) return _numberError;
      final diff = x - mean;
      return ctx.finiteScalar(
        diff.isFinite ? diff / sigma : x / sigma - mean / sigma,
      )!;
    }

    if (!values.any((value) => value is FormulaSpill)) {
      return zScore(values[0], values[1], values[2]);
    }
    final arrays = values.whereType<FormulaSpill>();
    final rows = arrays.fold(
      1,
      (size, array) => math.max(size, array.rows.length),
    );
    final columns = arrays.fold(
      1,
      (size, array) => math.max(size, array.rows.first.length),
    );
    ctx.budget?.spendRange(rows * columns);

    Object? at(Object? value, int row, int column) {
      if (value is! FormulaSpill) return value;
      final height = value.rows.length;
      final width = value.rows.first.length;
      final r = height == 1 ? 0 : row;
      final c = width == 1 ? 0 : column;
      return r < height && c < width ? value.rows[r][c] : _notAvailable;
    }

    return FormulaSpill([
      for (var row = 0; row < rows; row++)
        [
          for (var column = 0; column < columns; column++)
            zScore(
              at(values[0], row, column),
              at(values[1], row, column),
              at(values[2], row, column),
            ),
        ],
    ]);
  }

  static Object _shape(
    List<FormulaNode> args,
    FormulaContext ctx, {
    required bool kurtosis,
    bool population = false,
  }) {
    if (args.isEmpty || args.length > 255) return _valueError;
    final values = <double>[];
    FormulaErrorValue? firstError;
    var scale = 0.0;
    for (final arg in args) {
      final data = _BatchStatistics._evaluateData(arg, ctx);
      final unsupported = FormulaErrorValue.unsupportedIn(data);
      if (unsupported != null) return unsupported;
      final reference = FormulaFunctions._isReferenceArgument(arg, ctx);
      final collection = data is FormulaSpill || data is List<Object?>;
      final items = data is List<Object?>
          ? data
          : data is FormulaSpill
          ? flattenValues(data)
          : [data];
      ctx.budget?.spendRange(items.length);
      for (final item in items) {
        final number = collection || reference
            ? item
            : _BatchStatistics._number(item);
        if (number is FormulaErrorValue) firstError ??= number;
        if (number is! num) continue;
        final value = number.toDouble();
        if (!value.isFinite) {
          firstError ??= _numberError;
          continue;
        }
        values.add(value);
        scale = math.max(scale, value.abs());
      }
    }
    if (firstError != null) return firstError;
    final n = values.length;
    if (n < (kurtosis ? 4 : 3) || scale == 0) return _divisionError;

    final origin = values.first;
    var mean = 0.0;
    for (var i = 0; i < n; i++) {
      final value = values[i];
      final diff = value - origin;
      final scaled = diff.isFinite
          ? diff / scale
          : value / scale - origin / scale;
      values[i] = scaled;
      mean += (scaled - mean) / (i + 1);
    }
    var squares = 0.0;
    var powers = 0.0;
    for (final value in values) {
      final delta = value - mean;
      final squared = delta * delta;
      squares += squared;
      powers += squared * (kurtosis ? squared : delta);
    }
    if (squares == 0) return _divisionError;
    if (population) {
      final variance = squares / n;
      return powers / n / variance / math.sqrt(variance);
    }
    final variance = squares / (n - 1);
    if (!kurtosis) {
      return n / (n - 1) / (n - 2) * (powers / variance / math.sqrt(variance));
    }
    final coefficient = n / (n - 1) * ((n + 1) / (n - 2)) / (n - 3);
    final normalCorrection = 3 * ((n - 1) / (n - 2)) * ((n - 1) / (n - 3));
    return coefficient * (powers / variance / variance) - normalCorrection;
  }
}
