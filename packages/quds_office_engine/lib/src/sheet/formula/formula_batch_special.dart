part of 'formula_functions.dart';

abstract final class _BatchSpecial {
  static const aggregates = {'DEVSQ', 'VARA', 'VARPA'};
  static const functions = {
    ...aggregates,
    'ASINH',
    'ACOSH',
    'ATANH',
    'FISHER',
    'FISHERINV',
    'ERF',
    'ERFC',
    'ERF.PRECISE',
    'ERFC.PRECISE',
  };

  static const _numberError = FormulaErrorValue('#NUM!');
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _divisionError = FormulaErrorValue('#DIV/0!');
  static const _twiceInverseSqrtPi = 1.1283791670955126;
  static const _minNormal = 2.2250738585072014e-308;

  static Object call(String name, List<FormulaNode> args, FormulaContext ctx) {
    if (aggregates.contains(name)) return _deviations(name, args, ctx);
    if (args.isEmpty || args.length > (name == 'ERF' ? 2 : 1)) {
      return _valueError;
    }
    return _BatchHypothesis._broadcast(args, ctx, (values) {
      final x = _BatchStatistics._number(values.first);
      if (x is! double) return x;
      if (name == 'ERF' &&
          values.length == 2 &&
          !(args[1] is LiteralNode && (args[1] as LiteralNode).value == null)) {
        final upper = _BatchStatistics._number(values[1]);
        if (upper is! double) return upper;
        return _erf(upper, ctx) - _erf(x, ctx);
      }
      return switch (name) {
        'ASINH' => _asinh(x),
        'ACOSH' => _acosh(x),
        'ATANH' || 'FISHER' =>
          x.abs() >= 1
              ? _numberError
              : (_BatchProbability._log1p(x) - _BatchProbability._log1p(-x)) /
                    2,
        'FISHERINV' => _BatchTrig._hyperbolicTangent(x),
        'ERF' || 'ERF.PRECISE' => _erf(x, ctx),
        'ERFC' || 'ERFC.PRECISE' =>
          x < 0 ? 2 - _erfcPositive(-x, ctx) : _erfcPositive(x, ctx),
        _ => throw StateError('Unknown special function: $name'),
      };
    });
  }

  static Object _asinh(double x) {
    final magnitude = x.abs();
    // Excel reports overflow when the square used by the logarithm is too large.
    final square = magnitude * magnitude;
    if (!square.isFinite) return _numberError;
    // Rationalize hypot(x, 1) - 1 so the correction stays accurate near zero.
    final result = _BatchProbability._log1p(
      magnitude + square / (1 + math.sqrt(1 + square)),
    );
    return x.isNegative ? -result : result;
  }

  static Object _acosh(double x) {
    if (x < 1 || !(x * x).isFinite) return _numberError;
    final offset = x - 1;
    return _BatchProbability._log1p(
      offset + math.sqrt(offset) * math.sqrt(x + 1),
    );
  }

  static double _erf(double x, FormulaContext ctx) {
    final magnitude = x.abs();
    if (magnitude < 1e-8) return _twiceInverseSqrtPi * x;
    final logTail = _BatchProbability._gammaLogUpper(0.5, x * x, ctx);
    final estimate = -_BatchProbability._expm1(logTail);
    return x.isNegative ? -estimate : estimate;
  }

  static double _erfcPositive(double x, FormulaContext ctx) {
    if (x < 1e-8) return 1 - _twiceInverseSqrtPi * x;
    final tail = math.exp(_BatchProbability._gammaLogUpper(0.5, x * x, ctx));
    return tail < _minNormal ? 0 : tail;
  }

  static Object _deviations(
    String name,
    List<FormulaNode> args,
    FormulaContext ctx,
  ) {
    if (args.isEmpty || args.length > 255) return _valueError;
    final devsq = name == 'DEVSQ';
    final values = <double>[];
    FormulaErrorValue? firstError;
    var scale = 0.0;
    for (final arg in args) {
      final data = arg is WholeAxisRangeNode
          ? arg.sparseValues(ctx, numericOnly: devsq)
          : evaluateArrayOperand(arg, ctx);
      final unsupported = FormulaErrorValue.unsupportedIn(data);
      if (unsupported != null) return unsupported;
      final collection = data is FormulaSpill || data is List<Object?>;
      final reference = FormulaFunctions._isReferenceArgument(arg, ctx);
      final items = collection ? flattenValues(data) : [data];
      ctx.budget?.spendRange(items.length);
      for (final item in items) {
        if (item == null) continue;
        final Object? number;
        if (item is FormulaErrorValue) {
          firstError ??= item;
          continue;
        }
        if (collection || reference) {
          number = switch (item) {
            num() => item,
            bool() when reference && !devsq => item ? 1 : 0,
            String() when reference && !devsq => 0,
            _ => null,
          };
        } else {
          number = _BatchStatistics._number(item);
        }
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
    switch (name) {
      case 'MAXA':
        return values.isEmpty ? 0 : values.reduce(math.max);
      case 'MINA':
        return values.isEmpty ? 0 : values.reduce(math.min);
      case 'AVERAGEA' when values.isNotEmpty:
        // Adding up what is already divided keeps large numbers finite.
        final sum = values.fold<double>(0, (sum, value) => sum + value);
        return sum.isFinite
            ? sum / values.length
            : values.fold<double>(
                0,
                (mean, value) => mean + value / values.length,
              );
    }
    final divisor = switch (name) {
      'VARA' || 'STDEVA' => values.length - 1,
      'VARPA' || 'STDEVPA' => values.length,
      _ => 1,
    };
    if (values.isEmpty || divisor <= 0) return _divisionError;
    if (scale == 0) return 0;

    // Center at an observation before scaling. This preserves small
    // deviations between nearly equal values near the ends of the range.
    final origin = values.first;
    var mean = 0.0;
    var squares = 0.0;
    for (var index = 0; index < values.length; index++) {
      final value = values[index];
      final difference = value - origin;
      final sample = difference.isFinite
          ? difference / scale
          : value / scale - origin / scale;
      final delta = sample - mean;
      mean += delta / (index + 1);
      squares += delta * (sample - mean);
    }
    if (name == 'STDEVA' || name == 'STDEVPA') {
      return math.sqrt(squares / divisor) * scale;
    }
    return (squares / divisor * scale) * scale;
  }
}
