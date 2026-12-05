part of 'formula_functions.dart';

abstract final class _BatchDistributions {
  static const functions = {
    'BETA.DIST',
    'BETA.INV',
    'BINOM.DIST.RANGE',
    'GAMMA',
    'GAMMA.DIST',
    'GAMMA.INV',
    'GAMMALN',
    'GAMMALN.PRECISE',
    'HYPGEOM.DIST',
    'LOGNORM.DIST',
    'LOGNORM.INV',
    'NEGBINOM.DIST',
  };

  static const _numberError = FormulaErrorValue('#NUM!');
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _notAvailable = FormulaErrorValue('#N/A');

  static Object call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final (min, max, flagIndex) = switch (name) {
      'BETA.DIST' => (4, 6, 3),
      'BETA.INV' => (3, 5, -1),
      'BINOM.DIST.RANGE' => (3, 4, -1),
      'GAMMA.DIST' || 'LOGNORM.DIST' || 'NEGBINOM.DIST' => (4, 4, 3),
      'GAMMA.INV' || 'LOGNORM.INV' => (3, 3, -1),
      'HYPGEOM.DIST' => (5, 5, 4),
      _ => (1, 1, -1),
    };
    if (args.length < min || args.length > max) return _valueError;
    return _BatchHypothesis._broadcast(args, ctx, (values) {
      var cumulative = false;
      final numbers = <double>[];
      for (final (index, value) in values.indexed) {
        if (value is FormulaErrorValue) return value;
        if (index == flagIndex) {
          final logical = FormulaFunctions._logicalScalar(value);
          if (logical == null) return _valueError;
          cumulative = logical;
        } else {
          // A blank cell is a numeric zero. A missing optional slot uses the
          // signature's default rather than behaving like a blank cell.
          if (args[index] case LiteralNode(value: null) when index >= min) {
            numbers.add(
              name == 'BINOM.DIST.RANGE'
                  ? numbers[2]
                  : index == max - 1
                  ? 1
                  : 0,
            );
          } else {
            final number = _BatchStatistics._number(value);
            if (number is! double) return number;
            numbers.add(number);
          }
        }
      }
      final x = numbers.first;
      return switch (name) {
        'GAMMA' => _gamma(x, ctx),
        'GAMMALN' || 'GAMMALN.PRECISE' => x <= 0 ? _numberError : _logGamma(x),
        'GAMMA.DIST' => _gammaDistribution(
          x,
          numbers[1],
          numbers[2],
          cumulative,
          ctx,
        ),
        'GAMMA.INV' => _gammaInverse(x, numbers[1], numbers[2], ctx),
        'BETA.DIST' || 'BETA.INV' => _betaDistribution(
          x,
          numbers[1],
          numbers[2],
          numbers.elementAtOrNull(3) ?? 0,
          numbers.elementAtOrNull(4) ?? 1,
          cumulative,
          name == 'BETA.INV',
          ctx,
        ),
        'LOGNORM.DIST' => _lognormal(
          x,
          numbers[1],
          numbers[2],
          cumulative,
          ctx,
        ),
        'LOGNORM.INV' => _lognormalInverse(x, numbers[1], numbers[2], ctx),
        'HYPGEOM.DIST' => _hypergeometric(
          x,
          numbers[1],
          numbers[2],
          numbers[3],
          cumulative,
          ctx,
        ),
        'BINOM.DIST.RANGE' => _binomialRange(
          x,
          numbers[1],
          numbers[2],
          numbers.elementAtOrNull(3) ?? numbers[2],
          ctx,
        ),
        'NEGBINOM.DIST' => _negativeBinomial(
          x,
          numbers[1],
          numbers[2],
          cumulative,
          ctx,
        ),
        _ => _valueError,
      };
    });
  }

  static double _logGamma(double x) {
    if (x == 1 || x == 2) return 0;
    return (x - 0.5) * math.log(x) -
        x +
        _BatchProbability._logSqrtTwoPi +
        _BatchProbability._stirlingError(x);
  }

  static Object _gamma(double x, FormulaContext ctx) {
    final integer = x == x.truncateToDouble();
    if (x <= 0 && integer || x > 171.6243769563027) return _numberError;
    if (x > 0) {
      if (!integer) return math.exp(_logGamma(x));
      var result = 1.0;
      for (var n = 2; n < x; n++) {
        ctx.budget?.spendEvaluation();
        result *= n;
      }
      return result;
    }
    // Reduce before taking sin(pi*x) so arguments near negative integer poles
    // retain the distance to the pole instead of rounding it away.
    final whole = x.truncateToDouble();
    final remainder = whole - x;
    final distance = remainder <= 0.5 ? remainder : 1 - remainder;
    final magnitude = math.exp(
      math.log(math.pi) -
          math.log(math.sin(math.pi * distance)) -
          _logGamma(1 - x),
    );
    return whole % 2 == 0 ? -magnitude : magnitude;
  }

  static Object _gammaDistribution(
    double x,
    double shape,
    double scale,
    bool cumulative,
    FormulaContext ctx,
  ) {
    if (x < 0 || shape <= 0 || scale <= 0) return _numberError;
    if (x == 0) return cumulative || shape > 1 ? 0 : _numberError;
    final scaled = x / scale;
    if (scaled.isInfinite) return cumulative ? 1 : 0;
    if (cumulative) return _gammaLower(shape, scaled, ctx);
    if (scaled == 0) {
      return math.exp(
        (shape - 1) * (math.log(x) - math.log(scale)) -
            _logGamma(shape) -
            math.log(scale),
      );
    }
    return math.exp(
      -_BatchProbability._deviance(shape, scaled) +
          0.5 * math.log(shape) -
          math.log(x) -
          _BatchProbability._logSqrtTwoPi -
          _BatchProbability._stirlingError(shape),
    );
  }

  static double _gammaLower(double shape, double x, FormulaContext ctx) =>
      -_BatchProbability._expm1(
        _BatchProbability._gammaLogUpper(shape, x, ctx),
      );

  static Object _gammaInverse(
    double p,
    double shape,
    double scale,
    FormulaContext ctx,
  ) {
    if (p < 0 || p >= 1 || shape <= 0 || scale <= 0) return _numberError;
    if (p == 0) return 0;
    if (shape == 1) return -_BatchProbability._log1p(-p) * scale;
    final upper = p > 0.5;
    final quantile = _BatchHypothesis._positiveQuantile(
      upper ? 1 - p : p,
      upper
          ? (x) => math.exp(_BatchProbability._gammaLogUpper(shape, x, ctx))
          : (x) => _gammaLower(shape, x, ctx),
      ctx,
      increasing: !upper,
    );
    return quantile is double ? quantile * scale : quantile;
  }

  static double _logBeta(double a, double b) {
    // Recurrence makes the Stirling form accurate near either pole. Using
    // log ratios instead of subtracting log gamma values preserves the small
    // difference when one of the shapes greatly exceeds the other.
    final sum = a + b;
    if (a < 0.5) return _logBeta(a + 1, b) + math.log(sum) - math.log(a);
    if (b < 0.5) return _logBeta(a, b + 1) + math.log(sum) - math.log(b);
    final logSum = math.log(sum);
    final logA = math.log(a);
    final logB = math.log(b);
    final aRatio = a < b ? logA - logSum : _BatchProbability._log1p(-b / sum);
    final bRatio = b < a ? logB - logSum : _BatchProbability._log1p(-a / sum);
    return a * aRatio +
        b * bRatio -
        0.5 * (logA + logB - logSum) +
        _BatchProbability._logSqrtTwoPi +
        _BatchProbability._stirlingError(a) +
        _BatchProbability._stirlingError(b) -
        _BatchProbability._stirlingError(sum);
  }

  // Log of x^a (1-x)^b / B(a,b), using the deviance form near the
  // population proportions to avoid cancellation for large shapes.
  static double _betaLogKernel(double a, double b, double x) {
    final sum = a + b;
    final p = sum * x;
    final q = sum * (1 - x);
    if (a < 0.5 || b < 0.5 || p == 0 || q == 0) {
      return a * math.log(x) +
          b * _BatchProbability._log1p(-x) -
          _logBeta(a, b);
    }
    return -_BatchProbability._deviance(a, p) -
        _BatchProbability._deviance(b, q) +
        0.5 * (math.log(a) + math.log(b) - math.log(sum)) -
        _BatchProbability._logSqrtTwoPi -
        _BatchProbability._stirlingError(a) -
        _BatchProbability._stirlingError(b) +
        _BatchProbability._stirlingError(sum);
  }

  static double _betaCdf(double a, double b, double x, FormulaContext ctx) {
    if (x <= 0) return 0;
    if (x >= 1) return 1;
    final lower = x < (a + 1) / (a + b + 2);
    final (first, second, argument) = lower ? (a, b, x) : (b, a, 1 - x);
    final logTail =
        _betaLogKernel(a, b, x) -
        math.log(first) -
        math.log(_BatchProbability._betaFraction(first, second, argument, ctx));
    final logProbability = math.min(0.0, logTail);
    return lower
        ? math.exp(logProbability)
        : -_BatchProbability._expm1(logProbability);
  }

  static Object _betaDistribution(
    double x,
    double a,
    double b,
    double lower,
    double upper,
    bool cumulative,
    bool inverse,
    FormulaContext ctx,
  ) {
    if (a <= 0 || b <= 0 || !(a + b).isFinite || lower >= upper) {
      return _numberError;
    }
    if (inverse) {
      if (x <= 0 || x >= 1) return _numberError;
      return _betaInverse(x, a, b, lower, upper, ctx);
    }
    if (x < lower || x > upper) return _numberError;

    final width = upper - lower;
    if (x == lower || x == upper) {
      if (cumulative) return x == lower ? 0 : 1;
      return (x == lower ? a : b) < 1 ? _numberError : 0;
    }

    final t = width.isFinite
        ? (x - lower) / width
        : (x / 2 - lower / 2) / (upper / 2 - lower / 2);
    if (cumulative) return _betaCdf(a, b, t, ctx);
    if (t <= 0 || t >= 1) {
      return (t <= 0 ? a : b) < 1 ? _numberError : 0;
    }
    return math.exp(
      _betaLogKernel(a, b, t) -
          math.log(t) -
          _BatchProbability._log1p(-t) -
          (width.isFinite
              ? math.log(width)
              : math.log(upper / 2 - lower / 2) + _BatchProbability._logTwo),
    );
  }

  static Object _betaInverse(
    double p,
    double a,
    double b,
    double lower,
    double upper,
    FormulaContext ctx,
  ) {
    final flip = p > 0.5;
    final (first, second, target) = flip ? (b, a, 1 - p) : (a, b, p);
    // Searching log(x) keeps tiny but representable quantiles distinguishable.
    var lo = -744.4400719213812;
    var hi = 0.0;
    for (var iteration = 0; iteration < 64; iteration++) {
      ctx.budget?.spendEvaluation();
      final mid = lo + (hi - lo) / 2;
      if (mid == lo || mid == hi) break;
      final probability = _betaCdf(first, second, math.exp(mid), ctx);
      if (probability.isNaN) return _notAvailable;
      if (probability < target) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final t = math.exp(lo + (hi - lo) / 2);
    final width = upper - lower;
    if (width.isFinite) return flip ? upper - width * t : lower + width * t;
    return flip ? upper * (1 - t) + lower * t : lower * (1 - t) + upper * t;
  }

  static Object _lognormal(
    double x,
    double mean,
    double deviation,
    bool cumulative,
    FormulaContext ctx,
  ) {
    if (x <= 0 || deviation <= 0) return _numberError;
    final logX = math.log(x);
    if (cumulative) {
      return _BatchProbability._normalDist(logX, mean, deviation, true, ctx);
    }
    final z = (logX - mean) / deviation;
    return math.exp(
      -0.5 * z * z -
          math.log(deviation) -
          logX -
          _BatchProbability._logSqrtTwoPi,
    );
  }

  static Object _lognormalInverse(
    double p,
    double mean,
    double deviation,
    FormulaContext ctx,
  ) {
    final logQuantile = _BatchProbability._normalInv(p, mean, deviation, ctx);
    return logQuantile is double ? math.exp(logQuantile) : logQuantile;
  }

  static Object _hypergeometric(
    double successes,
    double sample,
    double totalSuccesses,
    double population,
    bool cumulative,
    FormulaContext ctx,
  ) {
    final k = successes.truncateToDouble();
    final draws = sample.truncateToDouble();
    final found = totalSuccesses.truncateToDouble();
    final total = population.truncateToDouble();
    final missing = total - found;
    final lo = math.max(0.0, draws - missing);
    final hi = math.min(draws, found);
    if (total <= 0 ||
        total > _BatchProbability._maxExactCount ||
        draws <= 0 ||
        draws > total ||
        found <= 0 ||
        found > total ||
        k < 0 ||
        k > hi) {
      return _numberError;
    }
    if (k < lo) return cumulative ? 0 : _numberError;
    if (lo == hi || cumulative && k == hi) return 1;
    final p = draws / total;
    final q = (total - draws) / total;
    double logMass(double observed) =>
        _BatchProbability._binomialLogMass(observed, found, p, q) +
        _BatchProbability._binomialLogMass(draws - observed, missing, p, q) -
        _BatchProbability._binomialLogMass(draws, total, p, q);
    if (!cumulative) return math.exp(math.min(0.0, logMass(k)));

    // Sum from the requested boundary into the shorter decaying tail. Relative
    // terms remain useful even if the boundary's mass would underflow by itself.
    final upper = k >= found * p;
    final first = upper ? k + 1 : k;
    final last = upper ? hi : lo;
    var current = first;
    var term = 1.0;
    var sum = 1.0;
    for (var i = 0; current != last; i++) {
      if (i == 131072) return _notAvailable;
      ctx.budget?.spendEvaluation();
      final ratio = upper
          ? (found - current) /
                (current + 1) *
                ((draws - current) / (missing - draws + current + 1))
          : current /
                (found - current + 1) *
                ((missing - draws + current) / (draws - current + 1));
      current += upper ? 1 : -1;
      term *= ratio;
      sum += term;
      if (ratio < 1 && term <= _BatchProbability._epsilon * sum * (1 - ratio)) {
        break;
      }
    }
    final logProbability = math.min(0.0, logMass(first) + math.log(sum));
    return upper
        ? -_BatchProbability._expm1(logProbability)
        : math.exp(logProbability);
  }

  static Object _binomialRange(
    double trials,
    double p,
    double start,
    double end,
    FormulaContext ctx,
  ) {
    final n = trials.truncateToDouble();
    final lo = start.truncateToDouble();
    final hi = end.truncateToDouble();
    if (n < 0 ||
        n > _BatchProbability._maxExactCount ||
        lo < 0 ||
        hi < lo ||
        hi > n ||
        p < 0 ||
        p > 1) {
      return _numberError;
    }
    if (p == 0) return lo == 0 ? 1 : 0;
    if (p == 1) return hi == n ? 1 : 0;
    if (lo == 0 && hi == n) return 1;
    if (hi - lo < 32) {
      var sum = 0.0;
      for (var k = lo; k <= hi; k++) {
        ctx.budget?.spendEvaluation();
        sum += math.exp(_BatchProbability._binomialLogMass(k, n, p, 1 - p));
      }
      return sum.clamp(0, 1);
    }
    final upper = lo > n * p;
    final before = lo == 0
        ? 0.0
        : _BatchProbability._binomialTail(lo - 1, n, p, upper, ctx);
    final after = _BatchProbability._binomialTail(hi, n, p, upper, ctx);
    final mass = upper ? before - after : after - before;
    return mass.isNaN ? _numberError : mass.clamp(0, 1);
  }

  static Object _negativeBinomial(
    double failures,
    double successes,
    double p,
    bool cumulative,
    FormulaContext ctx,
  ) {
    final k = failures.truncateToDouble();
    final r = successes.truncateToDouble();
    final total = k + r;
    if (k < 0 ||
        r < 1 ||
        total > _BatchProbability._maxExactCount ||
        p <= 0 ||
        p >= 1) {
      return _numberError;
    }
    if (cumulative) {
      return _BatchProbability._binomialTail(r - 1, total, p, true, ctx);
    }
    return p *
        math.exp(
          _BatchProbability._binomialLogMass(r - 1, total - 1, p, 1 - p),
        );
  }
}
