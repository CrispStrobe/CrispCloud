part of 'formula_functions.dart';

abstract final class _BatchTrig {
  static const _boundedReciprocals = {
    'COT',
    'COTH',
    'CSC',
    'CSCH',
    'SEC',
    'SECH',
  };

  static const functions = {
    ..._boundedReciprocals,
    'ACOT',
    'ACOTH',
    'SINH',
    'COSH',
    'TANH',
    'SQRTPI',
  };

  static const _numberError = FormulaErrorValue('#NUM!');
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _divisionError = FormulaErrorValue('#DIV/0!');

  static Object call(String name, List<FormulaNode> args, FormulaContext ctx) {
    if (args.length != 1) return _valueError;
    return _BatchStatistics._mapParameter(
      args.single,
      ctx,
      (number) => ctx.finiteScalar(_calculate(name, number))!,
    );
  }

  static Object _calculate(String name, double number) {
    if (_boundedReciprocals.contains(name) && number.abs() >= 134217728) {
      return _numberError;
    }
    // Excel overflows SINH and COSH when their intermediate exponential
    // exceeds the largest double, even if the halved result could fit.
    if ((name == 'SINH' || name == 'COSH') && number.abs() > 709.782712893384) {
      return _numberError;
    }
    final result = switch (name) {
      'ACOT' => math.atan2(1, number),
      'ACOTH' => _inverseHyperbolicCotangent(number),
      'COT' => _reciprocal(math.tan(number)),
      'COTH' => _reciprocal(_hyperbolicTangent(number)),
      'CSC' => _reciprocal(math.sin(number)),
      'CSCH' => _hyperbolicCosecant(number),
      'SEC' => _reciprocal(math.cos(number)),
      'SECH' => _hyperbolicSecant(number),
      'SINH' => _hyperbolicSine(number),
      'COSH' => _hyperbolicCosine(number),
      'TANH' => _hyperbolicTangent(number),
      'SQRTPI' => number < 0 ? _numberError : math.sqrt(number * math.pi),
      _ => throw StateError('Unknown trigonometric function'),
    };
    // Excel flushes subnormal results, including the tails of CSCH and SECH.
    return result is double && result.abs() < 2.2250738585072014e-308
        ? 0
        : result;
  }

  static Object _reciprocal(double denominator) =>
      denominator == 0 ? _divisionError : 1 / denominator;

  static Object _inverseHyperbolicCotangent(double x) {
    final magnitude = x.abs();
    if (magnitude <= 1) return _numberError;
    final delta = 2 / (magnitude - 1);
    final shifted = 1 + delta;
    // Keep the small difference from 1 even when addition rounds it away.
    final logarithm = shifted == 1
        ? delta
        : math.log(shifted) * (delta / (shifted - 1));
    return x.isNegative ? -logarithm / 2 : logarithm / 2;
  }

  static double _hyperbolicSine(double x) {
    final magnitude = x.abs();
    final double result;
    if (magnitude < 1) {
      final exponential = math.exp(magnitude);
      // Correct cancellation in exp(x) - 1 for small x.
      final increment = exponential == 1
          ? magnitude
          : (exponential - 1) * (magnitude / math.log(exponential));
      result = increment * (0.5 + 0.5 / exponential);
    } else {
      final halfExponential = math.exp(magnitude / 2);
      result =
          (halfExponential / 2) * halfExponential -
          (0.5 / halfExponential) / halfExponential;
    }
    return x.isNegative ? -result : result;
  }

  static double _hyperbolicCosine(double x) {
    final halfExponential = math.exp(x.abs() / 2);
    return (halfExponential / 2) * halfExponential +
        (0.5 / halfExponential) / halfExponential;
  }

  static double _hyperbolicTangent(double x) {
    if (x.abs() < 1) return _hyperbolicSine(x) / _hyperbolicCosine(x);
    final decay = math.exp(-2 * x.abs());
    final result = (1 - decay) / (1 + decay);
    return x.isNegative ? -result : result;
  }

  static Object _hyperbolicCosecant(double x) {
    final magnitude = x.abs();
    if (magnitude < 1) return _reciprocal(_hyperbolicSine(x));
    final halfDecay = math.exp(-magnitude / 2);
    final result = (2 * halfDecay) * halfDecay / (1 - math.exp(-2 * magnitude));
    return x.isNegative ? -result : result;
  }

  static double _hyperbolicSecant(double x) {
    final magnitude = x.abs();
    final halfDecay = math.exp(-magnitude / 2);
    return (2 * halfDecay) * halfDecay / (1 + math.exp(-2 * magnitude));
  }
}
