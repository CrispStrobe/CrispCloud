part of 'formula_functions.dart';

abstract final class _BatchModels {
  static const spillFunctions = {'LINEST', 'TREND', 'LOGEST', 'GROWTH'};
  static const functions = {
    ...spillFunctions,
    'COVAR',
    'STDEVA',
    'STDEVPA',
    'Z.TEST',
    'F.TEST',
    'F.DIST',
    'F.DIST.RT',
    'F.INV',
  };

  static const _numberError = FormulaErrorValue('#NUM!');
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _divisionError = FormulaErrorValue('#DIV/0!');
  static const _notAvailable = FormulaErrorValue('#N/A');

  static Object? call(String name, List<FormulaNode> args, FormulaContext ctx) {
    return switch (name) {
      'LINEST' || 'TREND' || 'LOGEST' || 'GROWTH' => _model(name, args, ctx),
      'COVAR' => _BatchRegression.call('COVARIANCE.P', args, ctx),
      'STDEVA' || 'STDEVPA' => _BatchSpecial._deviations(name, args, ctx),
      'Z.TEST' => _zTest(args, ctx),
      'F.TEST' => _fTest(args, ctx),
      _ => _fDistribution(name, args, ctx),
    };
  }

  static bool _omitted(List<FormulaNode> args, int index) =>
      index >= args.length ||
      (args[index] is LiteralNode &&
          (args[index] as LiteralNode).value == null);

  static Object _zTest(List<FormulaNode> args, FormulaContext ctx) {
    if (args.length < 2 || args.length > 3) return _valueError;
    final grid = _LookupGrid.resolve(args[0], ctx);
    if (grid is! _LookupGrid) return grid;
    final sample = _BatchHypothesis._sample(grid, ctx);
    if (sample is! _HypothesisSample) return sample;
    if (sample.count == 0) return _notAvailable;
    final defaultSigma = _omitted(args, 2);
    return _BatchHypothesis._broadcast(
      defaultSigma ? [args[1]] : args.skip(1),
      ctx,
      (values) {
        final target = _BatchStatistics._number(values[0]);
        if (target is! double) return target;
        if (sample.count < 2) return _divisionError;
        final double z;
        final fromOrigin = sample.origin - target;
        if (defaultSigma) {
          if (sample.squares == 0) return _divisionError;
          final scaled = fromOrigin.isFinite
              ? fromOrigin / sample.scale
              : sample.origin / sample.scale - target / sample.scale;
          z =
              (scaled + sample.mean) /
              math.sqrt(sample.squares / (sample.count - 1) / sample.count);
        } else {
          final sigma = _BatchStatistics._number(values[1]);
          if (sigma is! double) return sigma;
          if (sigma <= 0) return _numberError;
          final difference = fromOrigin + sample.mean * sample.scale;
          final normalized = difference.isFinite
              ? difference / sigma
              : sample.origin / sigma -
                    target / sigma +
                    sample.mean * (sample.scale / sigma);
          z = normalized * math.sqrt(sample.count);
        }
        final tail = math.exp(_BatchProbability._normalLogTail(z.abs(), ctx));
        return z < 0 ? 1 - tail : tail;
      },
    );
  }

  static Object _fTest(List<FormulaNode> args, FormulaContext ctx) {
    if (args.length != 2) return _valueError;
    final left = _LookupGrid.resolve(args[0], ctx);
    if (left is! _LookupGrid) return left;
    final right = _LookupGrid.resolve(args[1], ctx);
    if (right is! _LookupGrid) return right;
    final first = _BatchHypothesis._sample(left, ctx);
    final second = _BatchHypothesis._sample(right, ctx);
    final unsupported = FormulaErrorValue.unsupportedIn([first, second]);
    if (unsupported != null) return unsupported;
    if (first is! _HypothesisSample) return first;
    if (second is! _HypothesisSample) return second;
    if (first.count < 2 ||
        second.count < 2 ||
        first.squares == 0 ||
        second.squares == 0) {
      return _divisionError;
    }
    final a = (first.count - 1) / 2;
    final b = (second.count - 1) / 2;
    final logRatio =
        2 * (math.log(first.scale) - math.log(second.scale)) +
        math.log(first.squares) -
        math.log(second.squares);
    final (logTail, _) = _fLogTail(logRatio, a, b, ctx);
    final tail = math.exp(logTail);
    final complement = -_BatchProbability._expm1(logTail);
    // F.TEST is two-sided. The beta kernel can choose either tail.
    return 2 * math.min(tail, complement);
  }

  static Object _fDistribution(
    String name,
    List<FormulaNode> args,
    FormulaContext ctx,
  ) {
    if (args.length != (name == 'F.DIST' ? 4 : 3)) return _valueError;
    return _BatchHypothesis._broadcast(args, ctx, (values) {
      final x = _BatchStatistics._number(values[0]);
      if (x is! double) return x;
      final first = _BatchStatistics._number(values[1]);
      if (first is! double) return first;
      final second = _BatchStatistics._number(values[2]);
      if (second is! double) return second;
      final numerator = first.truncateToDouble();
      final denominator = second.truncateToDouble();
      if (x < 0 || numerator < 1 || denominator < 1) return _numberError;
      final a = numerator / 2;
      final b = denominator / 2;
      if (name == 'F.INV') {
        if (x >= 1) return _numberError;
        if (x == 0) return 0;
        final right = x > 0.5;
        return _BatchHypothesis._positiveQuantile(
          right ? 1 - x : x,
          (value) => _fTail(math.log(value), a, b, ctx, right: right),
          ctx,
          increasing: !right,
        );
      }
      if (name == 'F.DIST.RT') {
        if (numerator >= 1e10 || denominator >= 1e10) return _numberError;
        return _fTail(math.log(x), a, b, ctx, right: true);
      }
      final flag = values[3];
      if (flag is FormulaErrorValue) return flag;
      final cumulative = FormulaFunctions._logicalScalar(flag);
      if (cumulative == null) return _valueError;
      if (cumulative) return _fTail(math.log(x), a, b, ctx, right: false);
      if (x == 0) {
        return numerator < 2
            ? _numberError
            : numerator == 2
            ? 1
            : 0;
      }
      final logX = math.log(x);
      final ratio = logX + math.log(a) - math.log(b);
      return math.exp(_fLogCore(ratio, a, b) - logX);
    });
  }

  static double _fTail(
    double logX,
    double a,
    double b,
    FormulaContext ctx, {
    required bool right,
  }) {
    final (logTail, computedRight) = _fLogTail(
      logX + math.log(a) - math.log(b),
      a,
      b,
      ctx,
    );
    return right == computedRight
        ? math.exp(logTail)
        : -_BatchProbability._expm1(logTail);
  }

  static (double, bool) _fLogTail(
    double ratio,
    double a,
    double b,
    FormulaContext ctx,
  ) {
    if (ratio == double.negativeInfinity) {
      return (double.negativeInfinity, false);
    }
    if (ratio == double.infinity) return (double.negativeInfinity, true);
    final right = ratio > math.log(a + 1) - math.log(b + 1);
    final coordinate = math.exp(
      -_BatchHypothesis._logOnePlusExp(right ? ratio : -ratio),
    );
    final first = right ? b : a;
    final second = right ? a : b;
    final fraction = _BatchProbability._betaFraction(
      first,
      second,
      coordinate,
      ctx,
    );
    final logTail =
        _fLogCore(ratio, a, b) - math.log(first) - math.log(fraction);
    return (math.min(logTail, 0), right);
  }

  static double _fLogCore(double ratio, double a, double b) {
    final total = a + b;
    final logZ = -_BatchHypothesis._logOnePlusExp(-ratio);
    final logQ = -_BatchHypothesis._logOnePlusExp(ratio);
    final expectedA = total * math.exp(logZ);
    final expectedB = total * math.exp(logQ);
    // At the mean, the two log likelihood contributions can nearly cancel.
    // The existing deviance helper computes their difference stably.
    final relative = expectedA > 0 && expectedB > 0
        ? -_BatchProbability._deviance(a, expectedA) -
              _BatchProbability._deviance(b, expectedB)
        : a * (logZ - math.log(a / total)) + b * (logQ - math.log(b / total));
    return relative +
        0.5 * (math.log(a) + math.log(b) - math.log(total)) -
        _BatchProbability._logSqrtTwoPi +
        _BatchProbability._stirlingError(total) -
        _BatchProbability._stirlingError(a) -
        _BatchProbability._stirlingError(b);
  }

  static Object? _model(
    String name,
    List<FormulaNode> args,
    FormulaContext ctx,
  ) {
    if (args.isEmpty || args.length > 4 || _omitted(args, 0)) {
      return _valueError;
    }
    final forecast = name == 'TREND' || name == 'GROWTH';
    final exponential = name == 'LOGEST' || name == 'GROWTH';
    final constantIndex = forecast ? 3 : 2;
    final constantFlag = _omitted(args, constantIndex)
        ? true
        : args[constantIndex].eval(ctx);
    if (constantFlag is FormulaErrorValue) return constantFlag;
    final constant = FormulaFunctions._logicalScalar(constantFlag);
    if (constant == null) return _valueError;
    final statsFlag = forecast || _omitted(args, 3) ? false : args[3].eval(ctx);
    if (statsFlag is FormulaErrorValue) return statsFlag;
    final stats = FormulaFunctions._logicalScalar(statsFlag);
    if (stats == null) return _valueError;

    final y = _LookupGrid.resolve(args[0], ctx);
    if (y is! _LookupGrid) return y;
    final x = _omitted(args, 1)
        ? _LookupGrid(y.height, y.width, (r, c) => 1 + r * y.width + c)
        : _LookupGrid.resolve(args[1], ctx);
    if (x is! _LookupGrid) return x;

    final horizontal = y.height == 1;
    final sameShape = y.height == x.height && y.width == x.width;
    final int variables;
    if (sameShape) {
      variables = 1;
    } else if (y.isVector &&
        (horizontal ? x.width == y.width : x.height == y.height)) {
      variables = horizontal ? x.height : x.width;
    } else {
      return _referenceError;
    }
    final observations = y.height * y.width;
    if (!_BatchArrays._fitsSheet(1, variables + 1)) return _numberError;
    // Charge dense extraction and the quadratic work of pivoted Householder
    // QR before allocating its workspace. Forecasts charge their output too.
    ctx.budget?.spendRange(observations * (variables + 1) * (variables + 1));
    if (stats) ctx.budget?.spendRange(variables * variables * (variables + 1));

    final response = <double>[];
    final columns = [for (var j = 0; j < variables; j++) <double>[]];
    FormulaErrorValue? error;
    double number(Object? value, {bool log = false}) {
      if (value is! num || !value.isFinite || (log && value <= 0)) {
        if (value is FormulaErrorValue && value.isUnsupported) {
          error = value;
        } else {
          error ??= value is FormulaErrorValue
              ? value
              : value is num
              ? _numberError
              : _valueError;
        }
        return 0;
      }
      return log ? math.log(value) : value.toDouble();
    }

    for (var i = 0; i < observations; i++) {
      final row = i ~/ y.width;
      final col = i % y.width;
      response.add(number(y.read(row, col), log: exponential));
      for (var j = 0; j < variables; j++) {
        columns[j].add(
          number(
            sameShape
                ? x.read(row, col)
                : horizontal
                ? x.read(j, i)
                : x.read(i, j),
          ),
        );
      }
    }
    if (error != null) return error;
    final fit = _ModelFit(response, columns, constant);
    if (!forecast) {
      return fit.output(ctx, stats: stats, exponential: exponential);
    }

    final target = _omitted(args, 2) ? x : _LookupGrid.resolve(args[2], ctx);
    if (target is! _LookupGrid) return target;
    final int height;
    final int width;
    if (variables == 1) {
      height = target.height;
      width = target.width;
    } else if (horizontal && target.height == variables) {
      height = 1;
      width = target.width;
    } else if (!horizontal && target.width == variables) {
      height = target.height;
      width = 1;
    } else {
      return _referenceError;
    }
    ctx.budget?.spendRange(height * width * variables);
    Object? predict(int row, int col) {
      error = null;
      final values = [
        for (var j = 0; j < variables; j++)
          number(
            variables == 1
                ? target.read(row, col)
                : horizontal
                ? target.read(j, col)
                : target.read(row, j),
          ),
      ];
      if (error != null) return error;
      final estimate = fit.predict(values);
      if (!exponential) return ctx.finiteScalar(estimate);
      final predicted = math.exp(estimate);
      if (!predicted.isFinite) return _numberError;
      // Suppress roundoff from the log/exp transform near integral results.
      // This keeps exact geometric progressions intact through TEXTJOIN.
      final nearest = predicted.roundToDouble();
      return (predicted - nearest).abs() <= predicted * 1.7763568394002505e-15
          ? nearest
          : predicted;
    }

    return height == 1 && width == 1
        ? predict(0, 0)
        : _BatchArrays._grid(ctx, height, width, predict);
  }

  static const _referenceError = FormulaErrorValue('#REF!');
}

/// Centers and scales a model column while retaining changes close to a large
/// offset. Zero-intercept fits deliberately use the original origin.
final class _ModelAxis {
  _ModelAxis(List<double> values, bool center)
    : origin = center ? values.first : 0 {
    var largest = 0.0;
    for (final value in values) {
      largest = math.max(largest, (value - origin).abs());
    }
    _wide = largest.isInfinite;
    if (_wide) {
      largest = values.fold(0.0, (m, value) => math.max(m, value.abs()));
    }
    scale = largest == 0 ? 1 : largest;
    for (var i = 0; i < values.length; i++) {
      values[i] = encode(values[i]);
    }
    if (center) {
      mean = values.fold(0.0, (sum, value) => sum + value) / values.length;
      for (var i = 0; i < values.length; i++) {
        values[i] -= mean;
      }
    }
  }

  final double origin;
  late final double scale;
  late final bool _wide;
  double mean = 0;

  double encode(double value) {
    final difference = value - origin;
    return (_wide || !difference.isFinite)
        ? value / scale - origin / scale
        : difference / scale;
  }

  double get meanFromZero => origin / scale + mean;
  double decode(double value) => origin + (value + mean) * scale;
}

final class _ModelFit {
  _ModelFit(this._response, this._columns, this.constant)
    : _y = _ModelAxis(_response, constant),
      _xs = [for (final column in _columns) _ModelAxis(column, constant)],
      _slopes = List<double>.filled(_columns.length, 0) {
    _total = _squareSum(_response);
    _fit();
    _residual = _squareSum(_response, start: _active.length);
    // Exact fits leave only roundoff after the orthogonal transformations.
    if (_residual <= _total * 1e-28) _residual = 0;
  }

  final List<double> _response;
  final List<List<double>> _columns;
  final bool constant;
  final _ModelAxis _y;
  final List<_ModelAxis> _xs;
  final List<double> _slopes;
  final List<int> _active = [];
  late final double _total;
  late double _residual;

  static double _squareSum(List<double> values, {int start = 0}) {
    var total = 0.0;
    for (var i = start; i < values.length; i++) {
      total += values[i] * values[i];
    }
    return total;
  }

  void _fit() {
    final remaining = [for (var j = 0; j < _columns.length; j++) j];
    final norms = [for (final column in _columns) _squareSum(column)];
    final tolerance =
        8.881784197001252e-16 * math.max(_response.length, _columns.length);
    final limit = _response.length - (constant ? 1 : 0);
    while (remaining.isNotEmpty && _active.length < limit) {
      final pivot = _active.length;
      int? best;
      var bestScore = double.negativeInfinity;
      for (final index in remaining) {
        final squared = _squareSum(_columns[index], start: pivot);
        if (squared <= norms[index] * tolerance * tolerance) continue;
        final score = 0.5 * math.log(squared) + math.log(_xs[index].scale);
        if (score > bestScore) {
          best = index;
          bestScore = score;
        }
      }
      if (best == null) break;
      remaining.remove(best);
      _active.add(best);
      final vector = _columns[best];
      final norm = math.sqrt(_squareSum(vector, start: pivot));
      final diagonal = vector[pivot].isNegative ? norm : -norm;
      vector[pivot] -= diagonal;
      final energy = _squareSum(vector, start: pivot);
      void reflect(List<double> values) {
        var projection = 0.0;
        for (var i = pivot; i < _response.length; i++) {
          projection += vector[i] * values[i];
        }
        projection *= 2 / energy;
        for (var i = pivot; i < _response.length; i++) {
          values[i] -= projection * vector[i];
        }
      }

      for (final index in remaining) {
        reflect(_columns[index]);
      }
      reflect(_response);
      vector[pivot] = diagonal;
    }
    for (var i = _active.length - 1; i >= 0; i--) {
      final index = _active[i];
      var value = _response[i];
      for (var j = i + 1; j < _active.length; j++) {
        final other = _active[j];
        value -= _columns[other][i] * _slopes[other];
      }
      _slopes[index] = value / _columns[index][i];
    }
  }

  double predict(List<double> inputs) {
    var total = 0.0;
    for (final index in _active) {
      final axis = _xs[index];
      total += _slopes[index] * (axis.encode(inputs[index]) - axis.mean);
    }
    return _y.decode(total);
  }

  Object output(
    FormulaContext ctx, {
    required bool stats,
    required bool exponential,
  }) {
    final variables = _xs.length;
    final width = variables + 1;
    final slopes = _slopes.indexed.map((entry) {
      final (index, slope) = entry;
      if (slope == 0) return 0.0;
      final ratio = slope * _y.scale / _xs[index].scale;
      if (ratio.isFinite && ratio != 0) return ratio;
      final magnitude = math.exp(
        math.log(slope.abs()) + math.log(_y.scale) - math.log(_xs[index].scale),
      );
      return slope.isNegative ? -magnitude : magnitude;
    }).toList();
    double coefficient(double value) => exponential ? math.exp(value) : value;
    final coefficients = [
      for (final slope in slopes.reversed) coefficient(slope),
      coefficient(constant ? predict(List.filled(variables, 0)) : 0),
    ];
    if (!stats) {
      return _BatchArrays._grid(
        ctx,
        1,
        width,
        (_, col) => ctx.finiteScalar(coefficients[col]),
      );
    }

    final rank = _active.length;
    final df = _response.length - rank - (constant ? 1 : 0);
    final stdError = df == 0 ? 0.0 : math.sqrt(_residual / df);
    final errors = List<double>.filled(variables, 0);
    var interceptVariance = 1 / _response.length;
    if (stdError != 0) {
      // The row norms of R^-1 determine coefficient standard errors. Each
      // column also contributes to the intercept's variance at x = 0.
      for (var column = 0; column < rank; column++) {
        final inverseColumn = List<double>.filled(column + 1, 0);
        for (var i = column; i >= 0; i--) {
          var value = i == column ? 1.0 : 0.0;
          for (var j = i + 1; j <= column; j++) {
            value -= _columns[_active[j]][i] * inverseColumn[j];
          }
          inverseColumn[i] = value / _columns[_active[i]][i];
        }
        var interceptTerm = 0.0;
        for (var i = 0; i <= column; i++) {
          final index = _active[i];
          final value = inverseColumn[i];
          errors[index] += value * value;
          if (constant) interceptTerm += value * _xs[index].meanFromZero;
        }
        interceptVariance += interceptTerm * interceptTerm;
      }
    }
    final coefficientErrors = <Object>[
      for (final (index, variance) in errors.indexed)
        math.sqrt(variance) * stdError * _y.scale / _xs[index].scale,
    ].reversed.toList();
    coefficientErrors.add(
      constant
          ? math.sqrt(interceptVariance) * stdError * _y.scale
          : _BatchModels._notAvailable,
    );
    final explained = math.max(0, _total - _residual);
    final residualError = _residual == 0 || rank == 0 || df == 0;
    final cells = <List<Object>>[
      coefficients,
      coefficientErrors,
      [_total == 0 ? 1 : explained / _total, stdError * _y.scale],
      [
        residualError
            ? _BatchModels._numberError
            : explained / _residual * df / rank,
        df,
      ],
      [explained * _y.scale * _y.scale, _residual * _y.scale * _y.scale],
    ];
    return _BatchArrays._grid(
      ctx,
      cells.length,
      width,
      (row, col) => col < cells[row].length
          ? ctx.finiteScalar(cells[row][col])
          : _BatchModels._notAvailable,
    );
  }
}
