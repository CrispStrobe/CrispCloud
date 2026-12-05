part of 'formula_functions.dart';

abstract final class _BatchHypothesis {
  static const functions = {
    'T.DIST',
    'T.DIST.2T',
    'T.DIST.RT',
    'T.INV',
    'T.INV.2T',
    'T.TEST',
    'CONFIDENCE.T',
    'CHISQ.DIST',
    'CHISQ.DIST.RT',
    'CHISQ.INV',
    'CHISQ.INV.RT',
    'CHISQ.TEST',
  };

  static const _numberError = FormulaErrorValue('#NUM!');
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _divisionError = FormulaErrorValue('#DIV/0!');
  static const _notAvailable = FormulaErrorValue('#N/A');
  static const _logSqrtPi = 0.57236494292470008707;

  static Object call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final count = switch (name) {
      'T.DIST' || 'CONFIDENCE.T' || 'CHISQ.DIST' => 3,
      'T.TEST' => 4,
      _ => 2,
    };
    if (args.length != count) return _valueError;
    if (name == 'CHISQ.TEST' || name == 'T.TEST') {
      final left = _LookupGrid.resolve(args[0], ctx);
      if (left is! _LookupGrid) return left;
      final right = _LookupGrid.resolve(args[1], ctx);
      if (right is! _LookupGrid) return right;
      if (name == 'CHISQ.TEST') return _chiTest(left, right, ctx);

      final results = <int, Object>{};
      return _broadcast(args.skip(2), ctx, (values) {
        final tails = _BatchStatistics._number(values[0]);
        if (tails is! double) return tails;
        final type = _BatchStatistics._number(values[1]);
        if (type is! double) return type;
        final tailCount = tails.truncateToDouble();
        final testType = type.truncateToDouble();
        if (tailCount < 1 || tailCount > 2 || testType < 1 || testType > 3) {
          return _numberError;
        }
        final test = results.putIfAbsent(
          testType.toInt(),
          () => _studentTest(left, right, testType.toInt(), ctx),
        );
        return test is double ? test * tailCount / 2 : test;
      });
    }
    return _broadcast(args, ctx, (values) => _evaluate(name, values, ctx));
  }

  static Object _broadcast(
    Iterable<FormulaNode> args,
    FormulaContext ctx,
    Object Function(List<Object?>) evaluate,
  ) {
    final values = [for (final arg in args) evaluateArrayOperand(arg, ctx)];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return unsupported;
    if (!values.any((value) => value is FormulaSpill || value is List)) {
      return evaluate(values);
    }

    final arrays = values.map(_arrayRows).toList();
    if (arrays.any((rows) => rows.isEmpty || rows.first.isEmpty)) {
      return _valueError;
    }
    final height = arrays.map((array) => array.length).reduce(math.max);
    final width = arrays.map((array) => array.first.length).reduce(math.max);
    Object? at(List<List<Object?>> rows, int row, int column) {
      final y = rows.length == 1 ? 0 : row;
      final x = rows.first.length == 1 ? 0 : column;
      return y < rows.length && x < rows[y].length ? rows[y][x] : _notAvailable;
    }

    return _BatchArrays._grid(
      ctx,
      height,
      width,
      (row, column) => ctx.finiteScalar(
        evaluate([for (final rows in arrays) at(rows, row, column)]),
      ),
    );
  }

  static Object _evaluate(
    String name,
    List<Object?> values,
    FormulaContext ctx,
  ) {
    final x = _BatchStatistics._number(values[0]);
    if (x is! double) return x;
    final second = _BatchStatistics._number(values[1]);
    if (second is! double) return second;
    if (name == 'CONFIDENCE.T') {
      final n = _BatchStatistics._number(values[2]);
      if (n is! double) return n;
      final count = n.truncateToDouble();
      if (x <= 0 || x >= 1 || second <= 0 || count < 1) return _numberError;
      if (count == 1) return _divisionError;
      final critical = _studentCritical(x, count - 1, ctx);
      return critical is double
          ? critical / math.sqrt(count) * second
          : critical;
    }
    var cumulative = false;
    if (values.length == 3) {
      final flag = values[2];
      if (flag is FormulaErrorValue) return flag;
      final logical = FormulaFunctions._logicalScalar(flag);
      if (logical == null) return _valueError;
      cumulative = logical;
    }
    final degrees = second.truncateToDouble();
    if (degrees < 1) return _numberError;
    if (name.startsWith('CHISQ.')) {
      if (degrees > 1e10 || x < 0) return _numberError;
      return switch (name) {
        'CHISQ.DIST' =>
          cumulative
              ? -_BatchProbability._expm1(_chiLogRight(x, degrees, ctx))
              : _chiDensity(x, degrees),
        'CHISQ.DIST.RT' => math.exp(_chiLogRight(x, degrees, ctx)),
        'CHISQ.INV' || 'CHISQ.INV.RT' => _chiQuantile(
          x,
          degrees,
          ctx,
          rightTail: name == 'CHISQ.INV.RT',
        ),
        _ => _valueError,
      };
    }
    return switch (name) {
      'T.DIST' =>
        cumulative
            ? _studentSide(x, degrees, ctx, rightTail: false)
            : _studentDensity(x, degrees),
      'T.DIST.2T' => x < 0 ? _numberError : _studentMass(x, degrees, ctx),
      'T.DIST.RT' => _studentSide(x, degrees, ctx, rightTail: true),
      'T.INV' => _studentQuantile(x, degrees, ctx),
      'T.INV.2T' => _studentCritical(x, degrees, ctx),
      _ => _valueError,
    };
  }

  // log(Gamma(a+1/2)/Gamma(a)), with the Stirling terms grouped so the
  // difference retains precision at large degrees of freedom.
  static double _halfGammaRatio(double a) =>
      0.5 * math.log(a) -
      0.5 +
      a * _BatchProbability._log1p(0.5 / a) +
      _BatchProbability._stirlingError(a + 0.5) -
      _BatchProbability._stirlingError(a);

  static double _logOnePlusExp(double x) => x > 0
      ? x + _BatchProbability._log1p(math.exp(-x))
      : _BatchProbability._log1p(math.exp(x));

  static double _studentDensity(double x, double degrees) {
    final logRatio = 2 * math.log(x.abs()) - math.log(degrees);
    final half = degrees / 2;
    return math.exp(
      _halfGammaRatio(half) -
          _logSqrtPi -
          0.5 * math.log(degrees) -
          (half + 0.5) * _logOnePlusExp(logRatio),
    );
  }

  static double _studentSide(
    double x,
    double degrees,
    FormulaContext ctx, {
    required bool rightTail,
  }) {
    final side = _studentMass(x.abs(), degrees, ctx) / 2;
    return x.isNegative == rightTail ? 1 - side : side;
  }

  // Both tails together, or the area between -x and x. The incomplete beta
  // must be evaluated using both log coordinates. In a far tail one
  // coordinate may round away while the probability remains representable.
  static double _studentMass(
    double x,
    double degrees,
    FormulaContext ctx, {
    bool central = false,
  }) {
    if (x == 0) return central ? 0 : 1;
    if (x == double.infinity) return central ? 1 : 0;
    if (degrees >= 1e12) {
      // The t distribution approaches the normal distribution. Apply the
      // first-order t correction when the beta coordinate is near machine
      // precision. Beyond 40 the normal tail underflows at these degrees.
      return x > 40
          ? (central ? 1 : 0)
          : _normalMass(x - x * (1 + x * x) / (4 * degrees), ctx, central);
    }
    final shape = degrees / 2;
    final logRatio = 2 * math.log(x) - math.log(degrees);
    final logZ = -_logOnePlusExp(logRatio);
    final logComplement = -_logOnePlusExp(-logRatio);
    final centralComputed = logRatio < math.log(1.5 / (shape + 1));
    final (first, second, coordinate) = centralComputed
        ? (0.5, shape, math.exp(logComplement))
        : (shape, 0.5, math.exp(logZ));
    final fraction = _BatchProbability._betaFraction(
      first,
      second,
      coordinate,
      ctx,
    );
    final logMass =
        shape * logZ +
        0.5 * logComplement +
        _halfGammaRatio(shape) -
        _logSqrtPi -
        math.log(first) -
        math.log(fraction);
    return centralComputed == central
        ? math.exp(logMass)
        : -_BatchProbability._expm1(logMass);
  }

  static double _normalMass(double x, FormulaContext ctx, bool central) {
    if (central && x <= 1) return 2 * _BatchProbability._centeredNormal(x);
    final logMass =
        _BatchProbability._normalLogTail(x, ctx) + _BatchProbability._logTwo;
    return central ? -_BatchProbability._expm1(logMass) : math.exp(logMass);
  }

  static Object _studentQuantile(double p, double degrees, FormulaContext ctx) {
    if (p <= 0 || p >= 1) return _numberError;
    if (p == 0.5) return 0;
    final critical = _studentCritical(2 * math.min(p, 1 - p), degrees, ctx);
    return critical is double && p < 0.5 ? -critical : critical;
  }

  static Object _studentCritical(double p, double degrees, FormulaContext ctx) {
    if (p <= 0 || p > 1) return _numberError;
    if (p == 1) return 0;
    final central = p > 0.5;
    return _positiveQuantile(
      central ? 1 - p : p,
      (x) => _studentMass(x, degrees, ctx, central: central),
      ctx,
      increasing: central,
    );
  }

  static double _chiLogRight(double x, double degrees, FormulaContext ctx) =>
      _BatchProbability._gammaLogUpper(degrees / 2, x / 2, ctx);

  static Object _chiDensity(double x, double degrees) {
    if (x == 0) {
      if (degrees == 1) return _numberError;
      return degrees == 2 ? 0.5 : 0;
    }
    final shape = degrees / 2;
    final halfX = x / 2;
    final logDensity =
        -_BatchProbability._deviance(shape, halfX) +
        0.5 * math.log(shape) -
        math.log(x) -
        _BatchProbability._logSqrtTwoPi -
        _BatchProbability._stirlingError(shape);
    return math.exp(logDensity);
  }

  static Object _chiQuantile(
    double p,
    double degrees,
    FormulaContext ctx, {
    required bool rightTail,
  }) {
    if (p > 1) return _numberError;
    if (rightTail ? p == 0 : p == 1) return _numberError;
    if (rightTail ? p == 1 : p == 0) return 0;
    final increasing = rightTail ? p > 0.5 : p <= 0.5;
    return _positiveQuantile(
      math.min(p, 1 - p),
      (x) {
        final logRight = _chiLogRight(x, degrees, ctx);
        return increasing
            ? -_BatchProbability._expm1(logRight)
            : math.exp(logRight);
      },
      ctx,
      increasing: increasing,
    );
  }

  // Search positive numbers in log space so convergence is relative to the
  // answer, including quantiles close to zero and in the far tails.
  static Object _positiveQuantile(
    double probability,
    double Function(double) cumulative,
    FormulaContext ctx, {
    required bool increasing,
  }) {
    var low = -708.3964185322641;
    var high = 709.782712893384;
    bool below(double value) =>
        increasing ? value < probability : value > probability;
    final smallest = cumulative(math.exp(low));
    final largest = cumulative(math.exp(high));
    if (smallest.isNaN || largest.isNaN) return _notAvailable;
    if (!below(smallest)) return 0;
    if (below(largest)) return _notAvailable;
    for (var i = 0; i < 64; i++) {
      ctx.budget?.spendEvaluation();
      final middle = low + (high - low) / 2;
      if (middle == low || middle == high) break;
      final value = cumulative(math.exp(middle));
      if (value.isNaN) return _notAvailable;
      if (below(value)) {
        low = middle;
      } else {
        high = middle;
      }
    }
    return math.exp(low + (high - low) / 2);
  }

  static Object _chiTest(
    _LookupGrid observed,
    _LookupGrid expected,
    FormulaContext ctx,
  ) {
    final length = observed.height * observed.width;
    if (length != expected.height * expected.width) return _notAvailable;
    final degrees = observed.isVector
        ? observed.length - 1
        : (observed.height - 1) * (observed.width - 1);
    if (degrees < 1) return _notAvailable;
    var statistic = 0.0;
    FormulaErrorValue? error;
    for (var index = 0; index < length; index++) {
      ctx.budget?.spendEvaluation();
      final actual = observed.read(
        index ~/ observed.width,
        index % observed.width,
      );
      final prediction = expected.read(
        index ~/ expected.width,
        index % expected.width,
      );
      final unsupported = FormulaErrorValue.unsupportedIn([actual, prediction]);
      if (unsupported != null) return unsupported;
      if (actual is FormulaErrorValue) error ??= actual;
      if (prediction is FormulaErrorValue) error ??= prediction;
      // A nonnumeric pair contributes nothing. Excel still bases the degrees
      // of freedom on the full dimensions of the observed table.
      if (actual is! num || prediction is! num) continue;
      if (prediction <= 0) {
        error ??= prediction == 0 ? _divisionError : _numberError;
        continue;
      }
      final difference = actual - prediction;
      final root = math.sqrt(prediction);
      final normalized = difference.isFinite
          ? difference / root
          : actual / root - prediction / root;
      statistic += normalized * normalized;
    }
    return error ?? math.exp(_chiLogRight(statistic, degrees.toDouble(), ctx));
  }

  static Object _studentTest(
    _LookupGrid left,
    _LookupGrid right,
    int kind,
    FormulaContext ctx,
  ) {
    if (kind == 1) return _pairedTest(left, right, ctx);
    final first = _sample(left, ctx);
    final second = _sample(right, ctx);
    final unsupported = FormulaErrorValue.unsupportedIn([first, second]);
    if (unsupported != null) return unsupported;
    if (first is! _HypothesisSample) return first;
    if (second is! _HypothesisSample) return second;
    if (first.count < 2 || second.count < 2) return _divisionError;

    final scale = math.max(first.scale, second.scale);
    if (scale == 0) return _divisionError;
    final leftRatio = first.scale / scale;
    final rightRatio = second.scale / scale;
    final originDifference = first.origin - second.origin;
    final scaledOriginDifference = originDifference.isFinite
        ? originDifference / scale
        : first.origin / scale - second.origin / scale;
    final difference =
        (scaledOriginDifference +
                first.mean * leftRatio -
                second.mean * rightRatio)
            .abs();
    final leftVarianceSum = first.squares * leftRatio * leftRatio;
    final rightVarianceSum = second.squares * rightRatio * rightRatio;
    if (kind == 2) {
      final degrees = first.count + second.count - 2;
      final variance = (leftVarianceSum + rightVarianceSum) / degrees;
      if (variance == 0) return _divisionError;
      final standardError = math.sqrt(
        variance * (1 / first.count + 1 / second.count),
      );
      return _studentMass(difference / standardError, degrees.toDouble(), ctx);
    }

    final leftTerm = leftVarianceSum / (first.count - 1) / first.count;
    final rightTerm = rightVarianceSum / (second.count - 1) / second.count;
    final total = leftTerm + rightTerm;
    if (total == 0) return _divisionError;
    final ratio = leftTerm / total;
    // Welch-Satterthwaite degrees of freedom are fractional in Excel T.TEST.
    final degrees =
        1 /
        (ratio * ratio / (first.count - 1) +
            (1 - ratio) * (1 - ratio) / (second.count - 1));
    return _studentMass(difference / math.sqrt(total), degrees, ctx);
  }

  static Object _pairedTest(
    _LookupGrid left,
    _LookupGrid right,
    FormulaContext ctx,
  ) {
    final length = left.width * left.height;
    if (length != right.width * right.height) return _notAvailable;
    final differences = _HypothesisSample();
    FormulaErrorValue? error;
    for (final index in _BatchStatistics._positions(left, right, length, ctx)) {
      ctx.budget?.spendEvaluation();
      final x = left.read(index ~/ left.width, index % left.width);
      final y = right.read(index ~/ right.width, index % right.width);
      final unsupported = FormulaErrorValue.unsupportedIn([x, y]);
      if (unsupported != null) return unsupported;
      if (x is FormulaErrorValue) error ??= x;
      if (y is FormulaErrorValue) error ??= y;
      if (x is! num || y is! num) continue;
      final difference = (x - y).toDouble();
      if (!difference.isFinite) {
        error ??= _numberError;
      } else {
        differences.add(difference);
      }
    }
    if (error != null) return error;
    final count = differences.count;
    if (count < 2 || differences.squares == 0) return _divisionError;
    final mean = differences.origin / differences.scale + differences.mean;
    final standardError = math.sqrt(differences.squares / (count - 1) / count);
    return _studentMass(
      mean.abs() / standardError,
      (count - 1).toDouble(),
      ctx,
    );
  }

  static Object _sample(_LookupGrid grid, FormulaContext ctx) {
    final source = grid.reference;
    final length = grid.height * grid.width;
    final positions = source != null && length >= 16384
        ? ctx
              .storedCellsIn(source.sheet, source.range)
              .map(
                (cell) =>
                    (cell.row - source.range.minRow) * grid.width +
                    cell.col -
                    source.range.minCol,
              )
        : Iterable<int>.generate(length);
    final sample = _HypothesisSample();
    FormulaErrorValue? error;
    for (final index in positions) {
      ctx.budget?.spendEvaluation();
      final value = grid.read(index ~/ grid.width, index % grid.width);
      if (value is FormulaErrorValue) {
        if (value.isUnsupported) return value;
        error ??= value;
      } else if (value is num) {
        sample.add(value.toDouble());
      }
    }
    return error ?? sample;
  }
}

/// One-pass sample moments about the first number. Rescaling the differences
/// as needed avoids squaring values in the original (possibly huge) units.
final class _HypothesisSample {
  int count = 0;
  double origin = 0;
  double scale = 0;
  double mean = 0;
  double squares = 0;

  void add(double value) {
    if (count == 0) origin = value;
    final difference = value - origin;
    final magnitude = difference.isFinite
        ? difference.abs()
        : math.max(value.abs(), origin.abs());
    if (magnitude > scale) {
      final ratio = scale / magnitude;
      mean *= ratio;
      squares *= ratio * ratio;
      scale = magnitude;
    }
    final centered = scale == 0
        ? 0.0
        : difference.isFinite
        ? difference / scale
        : value / scale - origin / scale;
    count++;
    final offset = centered - mean;
    mean += offset / count;
    squares += offset * (centered - mean);
  }
}
