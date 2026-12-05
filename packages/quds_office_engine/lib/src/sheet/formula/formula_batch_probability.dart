part of 'formula_functions.dart';

abstract final class _BatchProbability {
  static const functions = {
    'NORM.DIST',
    'NORM.S.DIST',
    'NORM.INV',
    'NORM.S.INV',
    'GAUSS',
    'PHI',
    'EXPON.DIST',
    'POISSON.DIST',
    'BINOM.DIST',
    'BINOM.INV',
    'CONFIDENCE.NORM',
    'WEIBULL.DIST',
  };

  static const _numberError = FormulaErrorValue('#NUM!');
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _notAvailable = FormulaErrorValue('#N/A');
  static const _logSqrtTwoPi = 0.91893853320467274178;
  static const _logTwo = 0.69314718055994530942;
  static const _invSqrtTwoPi = 0.39894228040143267794;
  static const _epsilon = 2.220446049250313e-16;
  static const _maxExactCount = 9007199254740991;

  static Object? call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final count = switch (name) {
      'NORM.DIST' || 'WEIBULL.DIST' || 'BINOM.DIST' => 4,
      'EXPON.DIST' ||
      'POISSON.DIST' ||
      'BINOM.INV' ||
      'CONFIDENCE.NORM' ||
      'NORM.INV' => 3,
      'NORM.S.DIST' => 2,
      _ => 1,
    };
    if (args.length != count) return _valueError;
    final values = [for (final arg in args) evaluateArrayOperand(arg, ctx)];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return unsupported;
    if (!values.any((value) => value is FormulaSpill || value is List)) {
      return _evaluate(name, values, ctx);
    }

    final arrays = values.map(_arrayRows).toList();
    if (arrays.any((rows) => rows.isEmpty || rows.first.isEmpty)) {
      return _valueError;
    }
    final height = arrays.map((array) => array.length).reduce(math.max);
    final width = arrays.map((array) => array.first.length).reduce(math.max);
    ctx.budget?.spendRange(height * width);
    Object? elementAt(List<List<Object?>> rows, int row, int col) {
      final y = rows.length == 1 ? 0 : row;
      final x = rows.first.length == 1 ? 0 : col;
      return y < rows.length && x < rows[y].length ? rows[y][x] : _notAvailable;
    }

    return FormulaSpill([
      for (var y = 0; y < height; y++)
        [
          for (var x = 0; x < width; x++)
            ctx.finiteScalar(
              _evaluate(name, [
                for (final a in arrays) elementAt(a, y, x),
              ], ctx),
            ),
        ],
    ]);
  }

  static Object _evaluate(
    String name,
    List<Object?> values,
    FormulaContext ctx,
  ) {
    final cumulative = const {
      'NORM.DIST',
      'NORM.S.DIST',
      'EXPON.DIST',
      'POISSON.DIST',
      'BINOM.DIST',
      'WEIBULL.DIST',
    }.contains(name);
    final numericCount = cumulative ? values.length - 1 : values.length;
    final numbers = <double>[];
    for (final (index, value) in values.indexed) {
      if (value is FormulaErrorValue) return value;
      if (index >= numericCount) break;
      final number = value == null ? 0.0 : asFormulaNumber(value);
      if (number == null) return _valueError;
      if (!number.isFinite) return _numberError;
      numbers.add(number);
    }
    final tail = cumulative
        ? FormulaFunctions._logicalScalar(values.last)
        : false;
    if (tail == null) return _valueError;
    final x = numbers.first;
    return switch (name) {
      'NORM.DIST' => _normalDist(x, numbers[1], numbers[2], tail, ctx),
      'NORM.S.DIST' => _normalDist(x, 0, 1, tail, ctx),
      'NORM.INV' => _normalInv(x, numbers[1], numbers[2], ctx),
      'NORM.S.INV' => _normalInv(x, 0, 1, ctx),
      'GAUSS' => _gauss(x, ctx),
      'PHI' => math.exp(-0.5 * x * x - _logSqrtTwoPi),
      'EXPON.DIST' => _exponential(x, numbers[1], tail),
      'WEIBULL.DIST' => _weibull(x, numbers[1], numbers[2], tail),
      'POISSON.DIST' => _poisson(x, numbers[1], tail, ctx),
      'BINOM.DIST' => _binomial(x, numbers[1], numbers[2], tail, ctx),
      'BINOM.INV' => _binomialInv(x, numbers[1], numbers[2], ctx),
      'CONFIDENCE.NORM' => _confidence(x, numbers[1], numbers[2], ctx),
      _ => _valueError,
    };
  }

  static Object _normalDist(
    double x,
    double mean,
    double deviation,
    bool cumulative,
    FormulaContext ctx,
  ) {
    if (deviation <= 0) return _numberError;
    final difference = x - mean;
    final z = difference.isFinite
        ? difference / deviation
        : x / deviation - mean / deviation;
    if (!cumulative) {
      return math.exp(-0.5 * z * z - math.log(deviation) - _logSqrtTwoPi);
    }
    final tail = math.exp(_normalLogTail(z.abs(), ctx));
    return z < 0 ? tail : 1 - tail;
  }

  static double _normalLogTail(double z, FormulaContext ctx) {
    if (z <= 1) return math.log(0.5 - _centeredNormal(z));
    return _gammaLogUpper(0.5, 0.5 * z * z, ctx) - _logTwo;
  }

  // Power series for the normal integral around zero. Used for GAUSS near
  // zero so that subtracting 0.5 from the rounded CDF cannot erase the result.
  static double _centeredNormal(double z) {
    var power = z;
    var sum = power;
    for (var k = 1; k <= 16; k++) {
      power *= -0.5 * z * z / k;
      sum += power / (2 * k + 1);
    }
    return _invSqrtTwoPi * sum;
  }

  static double _gauss(double x, FormulaContext ctx) {
    if (x.abs() <= 1) return _centeredNormal(x);
    final area = 0.5 - math.exp(_normalLogTail(x.abs(), ctx));
    return x < 0 ? -area : area;
  }

  static Object _normalInv(
    double probability,
    double mean,
    double deviation,
    FormulaContext ctx,
  ) {
    if (probability <= 0 || probability >= 1 || deviation <= 0) {
      return _numberError;
    }
    final lower = probability <= 0.5;
    final tail = lower ? probability : 1 - probability;
    final quantile = _positiveNormalQuantile(math.log(tail), ctx, tail: tail);
    return mean + (lower ? -quantile : quantile) * deviation;
  }

  static double _positiveNormalQuantile(
    double logTail,
    FormulaContext ctx, {
    double? tail,
  }) {
    // At the center, comparing the signed areas retains the precision
    // of probabilities that differ from 0.5 by only a few ULPs.
    if (tail != null && tail >= 0.25) {
      final area = 0.5 - tail;
      var z = area / _invSqrtTwoPi;
      for (var k = 0; k < 5; k++) {
        z -=
            (_centeredNormal(z) - area) /
            (_invSqrtTwoPi * math.exp(-0.5 * z * z));
      }
      return z;
    }

    // Newton iteration on the logarithm of the tail keeps the slope usable
    // for probabilities far below the smallest nonzero CDF representation.
    var z = math.sqrt(-2 * logTail);
    for (var k = 0; k < 12; k++) {
      final observed = _normalLogTail(z, ctx);
      final hazard = math.exp(-0.5 * z * z - _logSqrtTwoPi - observed);
      final step = (observed - logTail) / hazard;
      z += step;
      if (step.abs() <= 2 * _epsilon * z) break;
    }
    return z;
  }

  static Object _confidence(
    double significance,
    double deviation,
    double size,
    FormulaContext ctx,
  ) {
    if (significance <= 0 || significance >= 1 || deviation <= 0 || size < 1) {
      return _numberError;
    }
    final quantile = _positiveNormalQuantile(
      math.log(significance) - _logTwo,
      ctx,
      tail: significance / 2,
    );
    return deviation / math.sqrt(size.truncateToDouble()) * quantile;
  }

  static Object _exponential(double x, double rate, bool cumulative) {
    if (x < 0 || rate <= 0) return _numberError;
    final exponent = -(x * rate);
    return cumulative ? -_expm1(exponent) : rate * math.exp(exponent);
  }

  static Object _weibull(
    double x,
    double shape,
    double scale,
    bool cumulative,
  ) {
    if (x < 0 || shape <= 0 || scale <= 0) return _numberError;
    // Excel evaluates both Weibull forms to zero at the origin.
    if (x == 0) return 0;
    final ratio = x / scale;
    final logRatio = ratio > 0 && ratio.isFinite
        ? math.log(ratio)
        : math.log(x) - math.log(scale);
    final powered = math.exp(shape * logRatio);
    if (cumulative) return -_expm1(-powered);
    if (!powered.isFinite) return 0;
    return math.exp(
      math.log(shape) + (shape - 1) * logRatio - math.log(scale) - powered,
    );
  }

  static Object _poisson(
    double x,
    double mean,
    bool cumulative,
    FormulaContext ctx,
  ) {
    final k = x.truncateToDouble();
    if (k < 0 || mean < 0 || k > _maxExactCount) return _numberError;
    if (mean == 0) return cumulative || k == 0 ? 1 : 0;
    if (k == 0) return math.exp(-mean);
    if (cumulative) return math.exp(_gammaLogUpper(k + 1, mean, ctx));
    return math.exp(
      -_deviance(k, mean) -
          _stirlingError(k) -
          0.5 * math.log(k) -
          _logSqrtTwoPi,
    );
  }

  static Object _binomial(
    double x,
    double trials,
    double probability,
    bool cumulative,
    FormulaContext ctx,
  ) {
    final k = x.truncateToDouble();
    final n = trials.truncateToDouble();
    if (k < 0 ||
        k > n ||
        n > _maxExactCount ||
        probability < 0 ||
        probability > 1) {
      return _numberError;
    }
    if (probability == 0) return cumulative || k == 0 ? 1 : 0;
    if (probability == 1) return k == n ? 1 : 0;
    if (cumulative) return _binomialTail(k, n, probability, false, ctx);
    return math.exp(_binomialLogMass(k, n, probability, 1 - probability));
  }

  static Object _binomialInv(
    double trials,
    double probability,
    double alpha,
    FormulaContext ctx,
  ) {
    final count = trials.truncateToDouble();
    if (count < 0 ||
        count > _maxExactCount ||
        probability <= 0 ||
        probability >= 1 ||
        alpha <= 0 ||
        alpha >= 1) {
      return _numberError;
    }
    final upper = alpha > 0.5;
    final target = upper ? 1 - alpha : alpha;
    var lo = 0;
    var hi = count.toInt();
    while (lo < hi) {
      final mid = lo + (hi - lo) ~/ 2;
      final tail = _binomialTail(
        mid.toDouble(),
        count,
        probability,
        upper,
        ctx,
      );
      if (!tail.isFinite) return _numberError;
      // Preserve an inclusive comparison when the computed CDF is a few
      // rounding units below an exactly representable threshold.
      final tolerance = 8 * _epsilon * target;
      final reaches = upper
          ? tail <= target + tolerance
          : tail >= target - tolerance;
      if (reaches) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo;
  }

  static double _binomialLogMass(double k, double n, double p, double q) {
    if (k == 0) return n == 0 ? 0 : n * _log1p(-p);
    if (k == n) return n * _log1p(-q);
    final remaining = n - k;
    return _stirlingError(n) -
        _stirlingError(k) -
        _stirlingError(remaining) -
        _deviance(k, n * p) -
        _deviance(remaining, n * q) -
        _logSqrtTwoPi -
        0.5 * (math.log(k) + _log1p(-k / n));
  }

  // Binomial tails expressed as regularized incomplete beta functions.
  // Choose the stable side of the continued fraction, then complement in log
  // space if the caller requested the other tail.
  static double _binomialTail(
    double k,
    double n,
    double p,
    bool upper,
    FormulaContext ctx,
  ) {
    if (k == n) return upper ? 0 : 1;
    if (k == 0) {
      final logLower = n * _log1p(-p);
      return upper ? -_expm1(logLower) : math.exp(logLower);
    }
    final a = n - k;
    final b = k + 1;
    final q = 1 - p;
    final computedUpper = p <= (b + 1) / (a + b + 2);
    final (first, second, x) = computedUpper ? (b, a, p) : (a, b, q);
    final fraction = _betaFraction(first, second, x, ctx);
    final logTail =
        _binomialLogMass(b, a + b, p, q) +
        math.log(second / (a + b)) -
        math.log(fraction);
    return computedUpper == upper ? math.exp(logTail) : -_expm1(logTail);
  }

  // Incomplete beta continued fraction (DLMF 8.17.22), evaluated by the
  // modified Lentz method. Stops with a numeric error if it does not converge.
  static double _betaFraction(
    double a,
    double b,
    double x,
    FormulaContext ctx,
  ) {
    var c = 1.0;
    var d = 0.0;
    var result = 1.0;
    for (var k = 1; k <= 8192; k++) {
      ctx.budget?.spendEvaluation();
      final m = k ~/ 2;
      final numerator = k.isOdd
          ? -(a + m) / (a + 2 * m) * ((a + b + m) / (a + 2 * m + 1)) * x
          : m / (a + 2 * m) * ((b - m) / (a + 2 * m - 1)) * x;
      d = 1 / _nonzero(1 + numerator * d);
      c = _nonzero(1 + numerator / c);
      final step = c * d;
      result *= step;
      if (k.isOdd && (step - 1).abs() <= 4 * _epsilon) return result;
    }
    return double.nan;
  }

  // Log of the regularized upper incomplete gamma (DLMF 8.7 and 8.9).
  static double _gammaLogUpper(double a, double x, FormulaContext ctx) {
    if (x == 0) return 0;
    if (x == double.infinity) return double.negativeInfinity;
    final divergence = _deviance(a, x);
    final delta = (x - a) / a;
    if (a >= 1e7 && delta.abs() < 0.02) {
      // The leading uniform large-a correction avoids a long walk through
      // near-equal series terms around the Poisson mean (DLMF 8.12.4).
      final eta = (delta < 0 ? -1 : 1) * math.sqrt(2 * divergence / a);
      final correction = delta.abs() < 1e-3
          ? -1 / 3 + delta * (1 / 12 - (23 / 540) * delta)
          : 1 / delta - 1 / eta;
      final logTail = _normalLogTail(math.sqrt(2 * divergence), ctx);
      final logCorrectionScale =
          -divergence - _logSqrtTwoPi - 0.5 * math.log(a);
      if (delta >= 0) {
        return logTail +
            _log1p(correction * math.exp(logCorrectionScale - logTail));
      }
      return _log1p(
        -math.exp(logTail) + correction * math.exp(logCorrectionScale),
      );
    }
    final logScale =
        -divergence + 0.5 * math.log(a) - _logSqrtTwoPi - _stirlingError(a);
    if (x < a + 1) {
      var term = 1 / a;
      var sum = term;
      for (var k = 1; k <= 32768; k++) {
        ctx.budget?.spendEvaluation();
        term *= x / (a + k);
        sum += term;
        if (term <= _epsilon * sum) {
          return _log1p(-math.exp(logScale + math.log(sum)));
        }
      }
      return double.nan;
    }

    var base = x - a + 1;
    var c = 1e300;
    var d = 1 / base;
    var result = d;
    for (var k = 1; k <= 32768; k++) {
      ctx.budget?.spendEvaluation();
      final numerator = k * (a - k);
      base += 2;
      d = 1 / _nonzero(base + numerator * d);
      c = _nonzero(base + numerator / c);
      final step = d * c;
      result *= step;
      if ((step - 1).abs() <= 4 * _epsilon) return logScale + math.log(result);
    }
    return double.nan;
  }

  static double _nonzero(double x) => x.abs() >= 1e-300
      ? x
      : x.isNegative
      ? -1e-300
      : 1e-300;

  static double _expm1(double x) {
    final exponential = math.exp(x);
    final difference = exponential - 1;
    if (difference == 0) return x;
    if (x.abs() >= 1) return difference;
    // Recover the low bits lost when exp(x) first rounds near one.
    return difference * (x / math.log(exponential));
  }

  static double _log1p(double x) {
    if (x == -1) return double.negativeInfinity;
    final rounded = 1 + x;
    return rounded == 1 ? x : math.log(rounded) * (x / (rounded - 1));
  }

  // x log(x/mean) + mean - x, expanded about the mean to avoid cancellation.
  static double _deviance(double x, double mean) {
    if (mean == 0) return double.infinity;
    final difference = x - mean;
    if (difference.abs() >= (x + mean) / 10) {
      return x * (math.log(x) - math.log(mean)) - difference;
    }
    final v = difference / (x + mean);
    final square = v * v;
    var sum = difference * v;
    var numerator = 2 * x * v;
    for (var k = 1; k <= 16; k++) {
      numerator *= square;
      sum += numerator / (2 * k + 1);
    }
    return sum;
  }

  // Error of the leading Stirling approximation of log Gamma(x). Move small
  // x up to the asymptotic region, then subtract the recurrence correction.
  static double _stirlingError(double x) {
    // Recurrence below half avoids a poorly converging series as x nears zero.
    if (x < 0.5) {
      return _stirlingError(x + 1) + (x + 0.5) * (_log1p(x) - math.log(x)) - 1;
    }
    var z = x;
    var adjustment = 0.0;
    while (z < 12) {
      final v = 1 / (2 * z + 1);
      final square = v * v;
      var power = square;
      for (var k = 1; k <= 28; k++) {
        final term = power / (2 * k + 1);
        adjustment += term;
        if (term <= _epsilon * adjustment) break;
        power *= square;
      }
      z++;
    }
    final inverse = 1 / z;
    final square = inverse * inverse;
    return adjustment +
        inverse *
            (1 / 12 +
                square *
                    (-1 / 360 +
                        square *
                            (1 / 1260 +
                                square *
                                    (-1 / 1680 +
                                        square *
                                            (1 / 1188 -
                                                square * (691 / 360360))))));
  }
}
