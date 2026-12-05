part of 'formula_functions.dart';

abstract final class _BatchMath {
  static const functions = {
    'ACOS',
    'ASIN',
    'ATAN',
    'ATAN2',
    'DEGREES',
    'RADIANS',
    'CEILING.MATH',
    'FLOOR.MATH',
    'CEILING.PRECISE',
    'FLOOR.PRECISE',
    'DECIMAL',
    'BASE',
  };

  static const _numError = FormulaErrorValue('#NUM!');
  static const _valueError = FormulaErrorValue('#VALUE!');

  static Object call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final (min, max) = switch (name) {
      'ATAN2' || 'DECIMAL' => (2, 2),
      'BASE' => (2, 3),
      'CEILING.MATH' || 'FLOOR.MATH' => (1, 3),
      'CEILING.PRECISE' || 'FLOOR.PRECISE' => (1, 2),
      _ => (1, 1),
    };
    if (args.length < min || args.length > max) return _valueError;

    final values = [for (final arg in args) arg.eval(ctx)];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return unsupported;
    for (final value in values) {
      if (value is FormulaErrorValue) return value;
      if (value is FormulaSpill || value is List) {
        return ctx.error('#VALUE!', unsupported: true);
      }
    }

    if (name == 'DECIMAL') {
      final radix = _number(values[1]);
      return radix == null ? _valueError : _decimal(values[0], radix);
    }

    final numbers = [for (final value in values) _number(value)];
    if (numbers.any((number) => number == null)) return _valueError;
    if (numbers.any((number) => !number!.isFinite)) return _numError;

    final first = numbers.first!;
    return switch (name) {
      'ACOS' => first.abs() > 1 ? _numError : math.acos(first),
      'ASIN' => first.abs() > 1 ? _numError : math.asin(first),
      'ATAN' => math.atan(first),
      'ATAN2' => _atan2(first, numbers[1]!),
      'DEGREES' => first * (180 / math.pi),
      'RADIANS' => first * (math.pi / 180),
      'CEILING.MATH' ||
      'FLOOR.MATH' ||
      'CEILING.PRECISE' ||
      'FLOOR.PRECISE' => _multiple(
        first,
        numbers.length < 2
            ? 1
            : switch (args[1]) {
                LiteralNode(value: null) => 1,
                _ => numbers[1]!,
              },
        ceiling: name.startsWith('CEILING'),
        reverseNegative: numbers.length > 2 && numbers[2] != 0,
      ),
      'BASE' => _base(
        first,
        numbers[1]!,
        numbers.length > 2 ? numbers[2]! : 0,
        ctx,
      ),
      _ => _valueError,
    };
  }

  static double? _number(Object? value) =>
      value == null ? 0 : asFormulaNumber(value);

  static Object _atan2(double x, double y) {
    if (x == 0 && y == 0) return const FormulaErrorValue('#DIV/0!');
    return y == 0 && x < 0 ? math.pi : math.atan2(y, x);
  }

  static double _multiple(
    double number,
    double significance, {
    required bool ceiling,
    required bool reverseNegative,
  }) {
    if (number == 0 || significance == 0) return 0;
    final step = significance.abs();
    var units = number / step;
    // The step is smaller than the precision available at this magnitude.
    if (!units.isFinite) return number;
    final nearest = units.roundToDouble();
    // Decimal multiples can land just across an integer boundary in binary.
    if (nearest != 0 &&
        (units - nearest).abs() <= units.abs() * 2.220446049250313e-16) {
      units = nearest;
    }
    final roundUp = number < 0 && reverseNegative ? !ceiling : ceiling;
    if (units == 0) {
      // Division can underflow even though the input had a nonzero sign.
      return number > 0 && roundUp
          ? step
          : number < 0 && !roundUp
          ? -step
          : 0;
    }
    final rounded = roundUp ? units.ceilToDouble() : units.floorToDouble();
    return rounded == 0 ? 0 : rounded * step;
  }

  static Object _decimal(Object? value, double radix) {
    if (!(radix >= 2 && radix <= 36) || radix != radix.truncateToDouble()) {
      return _numError;
    }
    final text = formulaString(value);
    if (text.length > 255) return _numError;
    if (text.isEmpty) return 0;
    for (final code in text.codeUnits) {
      final digit = switch (code) {
        >= 48 && <= 57 => code - 48,
        >= 65 && <= 90 => code - 55,
        >= 97 && <= 122 => code - 87,
        _ => 36,
      };
      if (digit >= radix) return _numError;
    }
    return BigInt.parse(text, radix: radix.toInt()).toDouble();
  }

  static Object _base(
    double number,
    double radix,
    double minimumLength,
    FormulaContext ctx,
  ) {
    final whole = number.truncateToDouble();
    final base = radix.truncateToDouble();
    final length = minimumLength.truncateToDouble();
    if (whole < 0 ||
        whole >= 9007199254740992 ||
        base < 2 ||
        base > 36 ||
        length < 0 ||
        length > 255) {
      return _numError;
    }
    final digits = BigInt.from(whole).toRadixString(base.toInt()).toUpperCase();
    final size = math.max(digits.length, length.toInt());
    ctx.budget?.spendText(size);
    return digits.padLeft(size, '0');
  }
}
