part of 'formula_functions.dart';

/// Excel stores complex numbers as text. Keep the explicit suffix separate
/// from the coefficients so a real operand does not override an i or j suffix.
final class _ComplexValue {
  const _ComplexValue(this.real, this.imaginary, [this.suffix]);

  final double real;
  final double imaginary;
  final String? suffix;

  bool get isZero => real == 0 && imaginary == 0;
  bool get isFinite => real.isFinite && imaginary.isFinite;

  double get _scale => math.max(real.abs(), imaginary.abs());

  double get magnitude {
    final scale = _scale;
    return scale == 0 ? 0 : scale * _scaledMagnitude(scale);
  }

  double _scaledMagnitude(double scale) {
    final x = real / scale;
    final y = imaginary / scale;
    return math.sqrt(x * x + y * y);
  }

  double get angle => math.atan2(imaginary, real);

  _ComplexValue add(_ComplexValue other) => _ComplexValue(
    real + other.real,
    imaginary + other.imaginary,
    suffix ?? other.suffix,
  );

  _ComplexValue subtract(_ComplexValue other) => _ComplexValue(
    real - other.real,
    imaginary - other.imaginary,
    suffix ?? other.suffix,
  );

  _ComplexValue multiply(_ComplexValue other) => _ComplexValue(
    real * other.real - imaginary * other.imaginary,
    real * other.imaginary + imaginary * other.real,
    suffix ?? other.suffix,
  );

  _ComplexValue divide(_ComplexValue divisor) {
    // Normalize before squaring so shared very small or large magnitudes
    // do not underflow or overflow the denominator.
    final scale = divisor._scale;
    final a = real / scale;
    final b = imaginary / scale;
    final c = divisor.real / scale;
    final d = divisor.imaginary / scale;
    final denominator = c * c + d * d;
    return _ComplexValue(
      (a / denominator) * c + (b / denominator) * d,
      (b / denominator) * c - (a / denominator) * d,
      suffix ?? divisor.suffix,
    );
  }

  _ComplexValue get exponential {
    final length = math.exp(real);
    return _ComplexValue(
      length * math.cos(imaginary),
      length * math.sin(imaginary),
      suffix,
    );
  }

  _ComplexValue get logarithm {
    final radius = magnitude;
    final length = radius.isFinite
        ? math.log(radius)
        : math.log(_scale) + math.log(_scaledMagnitude(_scale));
    return _ComplexValue(length, angle, suffix);
  }

  _ComplexValue get sine => _ComplexValue(
    math.sin(real) * _BatchTrig._hyperbolicCosine(imaginary),
    math.cos(real) * _BatchTrig._hyperbolicSine(imaginary),
    suffix,
  );

  _ComplexValue get cosine => _ComplexValue(
    math.cos(real) * _BatchTrig._hyperbolicCosine(imaginary),
    -math.sin(real) * _BatchTrig._hyperbolicSine(imaginary),
    suffix,
  );

  _ComplexValue get hyperbolicSine => _ComplexValue(
    _BatchTrig._hyperbolicSine(real) * math.cos(imaginary),
    _BatchTrig._hyperbolicCosine(real) * math.sin(imaginary),
    suffix,
  );

  _ComplexValue get hyperbolicCosine => _ComplexValue(
    _BatchTrig._hyperbolicCosine(real) * math.cos(imaginary),
    _BatchTrig._hyperbolicSine(real) * math.sin(imaginary),
    suffix,
  );

  _ComplexValue power(double exponent) {
    final scale = _scale;
    final scaledMagnitude = _scaledMagnitude(scale);
    final radius = scale * scaledMagnitude;
    final length = radius.isFinite
        ? math.pow(radius, exponent).toDouble()
        : math.exp(exponent * (math.log(scale) + math.log(scaledMagnitude)));
    final phase = exponent * angle;
    return _ComplexValue(
      length * math.cos(phase),
      length * math.sin(phase),
      suffix,
    );
  }
}

typedef _ComplexSeparators = ({String decimal, String group});

abstract final class _BatchComplex {
  static const aggregates = {'IMSUM', 'IMPRODUCT'};
  static const functions = {
    ...aggregates,
    'COMPLEX',
    'IMREAL',
    'IMAGINARY',
    'IMABS',
    'IMARGUMENT',
    'IMCONJUGATE',
    'IMSUB',
    'IMDIV',
    'IMSQRT',
    'IMPOWER',
    'IMCOS',
    'IMSIN',
    'IMTAN',
    'IMCOSH',
    'IMSINH',
    'IMCSC',
    'IMCSCH',
    'IMSEC',
    'IMSECH',
    'IMCOT',
    'IMEXP',
    'IMLN',
  };

  static const _zero = _ComplexValue(0, 0);
  static const _one = _ComplexValue(1, 0);
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _numberError = FormulaErrorValue('#NUM!');
  static const _divisionError = FormulaErrorValue('#DIV/0!');
  static const _unavailable = FormulaErrorValue('#N/A');

  static const _coefficient =
      r'(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?';
  static final _real = RegExp('^[+-]?$_coefficient\$');
  static final _both = RegExp(
    '^([+-]?$_coefficient)'
    r'\s*([+-])\s*'
    '($_coefficient)?'
    r'\s*$',
  );

  static Object call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final (min, max) = switch (name) {
      'COMPLEX' => (2, 3),
      'IMSUB' || 'IMDIV' || 'IMPOWER' => (2, 2),
      'IMSUM' || 'IMPRODUCT' => (1, 255),
      _ => (1, 1),
    };
    if (args.length < min || args.length > max) return _valueError;
    final locale =
        Intl.verifiedLocale(
          ctx.workbook.formulaLocale ?? Intl.getCurrentLocale(),
          NumberFormat.localeExists,
          onFailure: (_) => 'en_US',
        ) ??
        'en_US';
    final symbols = NumberFormat.decimalPattern(locale).symbols;
    final separators = (decimal: symbols.DECIMAL_SEP, group: symbols.GROUP_SEP);
    if (aggregates.contains(name)) {
      return _aggregate(name, args, separators, ctx);
    }

    final values = [for (final arg in args) evaluateArrayOperand(arg, ctx)];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return unsupported;
    if (!values.any((value) => value is FormulaSpill || value is List)) {
      return _evaluate(name, values, separators, ctx);
    }

    final arrays = values.map(_arrayRows).toList();
    if (arrays.any((rows) => rows.isEmpty || rows.first.isEmpty)) {
      return _valueError;
    }
    final height = arrays.map((array) => array.length).reduce(math.max);
    final width = arrays.map((array) => array.first.length).reduce(math.max);
    Object? at(List<List<Object?>> rows, int row, int column) {
      final r = rows.length == 1 ? 0 : row;
      final c = rows.first.length == 1 ? 0 : column;
      return r < rows.length && c < rows[r].length ? rows[r][c] : _unavailable;
    }

    return _BatchArrays._grid(ctx, height, width, (row, column) {
      final elements = [for (final array in arrays) at(array, row, column)];
      return _evaluate(name, elements, separators, ctx);
    });
  }

  static Object _evaluate(
    String name,
    List<Object?> values,
    _ComplexSeparators separators,
    FormulaContext ctx,
  ) {
    for (final value in values) {
      if (value is FormulaErrorValue) return value;
    }
    if (name == 'COMPLEX') {
      final real = _number(values[0], separators, ctx);
      final imaginary = _number(values[1], separators, ctx);
      final suffix = values.length == 3 ? values[2] : null;
      if (real == null || imaginary == null) return _valueError;
      if (suffix != null && suffix != '' && suffix != 'i' && suffix != 'j') {
        return _valueError;
      }
      return _text(
        _ComplexValue(real, imaginary, suffix == 'j' ? 'j' : 'i'),
        separators,
        ctx,
      );
    }

    final first = _parse(values[0], separators, ctx);
    if (first is! _ComplexValue) return first;

    switch (name) {
      case 'IMREAL':
        return first.real;
      case 'IMAGINARY':
        return first.imaginary;
      case 'IMABS':
        final magnitude = first.magnitude;
        return magnitude.isFinite ? magnitude : _numberError;
      case 'IMARGUMENT':
        return first.isZero ? _divisionError : first.angle;
      case 'IMCONJUGATE':
        return _text(
          _ComplexValue(first.real, -first.imaginary, first.suffix),
          separators,
          ctx,
        );
      case 'IMSQRT':
        return first.isZero ? '0' : _text(first.power(0.5), separators, ctx);
      case 'IMCOS':
        return _text(first.cosine, separators, ctx);
      case 'IMSIN':
        return _text(first.sine, separators, ctx);
      case 'IMCOSH':
        return _text(first.hyperbolicCosine, separators, ctx);
      case 'IMSINH':
        return _text(first.hyperbolicSine, separators, ctx);
      case 'IMTAN' || 'IMCSC' || 'IMCSCH' || 'IMSEC' || 'IMSECH' || 'IMCOT':
        return _oscillatingQuotient(name, first, separators, ctx);
      case 'IMEXP':
        return _text(first.exponential, separators, ctx);
      case 'IMLN':
        return first.isZero
            ? _numberError
            : _text(first.logarithm, separators, ctx);
      case 'IMPOWER':
        final exponent = _number(values[1], separators, ctx);
        if (exponent == null) return _valueError;
        if (!exponent.isFinite) return _numberError;
        if (first.isZero) return exponent > 0 ? '0' : _numberError;
        return _text(first.power(exponent), separators, ctx);
    }

    final second = _parse(values[1], separators, ctx);
    if (second is! _ComplexValue) return second;
    if (_mixedSuffixes(first, second)) return _numberError;
    if (name == 'IMSUB') return _text(first.subtract(second), separators, ctx);
    return second.isZero
        ? _numberError
        : _text(first.divide(second), separators, ctx);
  }

  static Object _oscillatingQuotient(
    String name,
    _ComplexValue value,
    _ComplexSeparators separators,
    FormulaContext ctx,
  ) {
    final hyperbolic = name == 'IMCSCH' || name == 'IMSECH';
    final growth = hyperbolic ? value.real : value.imaginary;
    late final _ComplexValue sine;
    late final _ComplexValue cosine;
    late final _ComplexValue unit;
    if (growth.abs() > 700) {
      // Normalize both sides by exp(abs(growth)) / 2 before division.
      // At this magnitude the decaying term in sinh and cosh underflows.
      final angle = hyperbolic ? value.imaginary : value.real;
      final sin = math.sin(angle);
      final cos = math.cos(angle);
      final sign = growth.isNegative ? -1.0 : 1.0;
      sine = hyperbolic
          ? _ComplexValue(sign * cos, sin, value.suffix)
          : _ComplexValue(sin, sign * cos, value.suffix);
      cosine = hyperbolic
          ? _ComplexValue(cos, sign * sin, value.suffix)
          : _ComplexValue(cos, -sign * sin, value.suffix);
      unit = _ComplexValue(2 * math.exp(-growth.abs()), 0);
    } else {
      sine = hyperbolic ? value.hyperbolicSine : value.sine;
      cosine = hyperbolic ? value.hyperbolicCosine : value.cosine;
      unit = _one;
    }
    final numerator = switch (name) {
      'IMTAN' => sine,
      'IMCOT' => cosine,
      _ => unit,
    };
    final denominator = switch (name) {
      'IMTAN' || 'IMSEC' || 'IMSECH' => cosine,
      _ => sine,
    };
    return _quotient(numerator, denominator, separators, ctx);
  }

  static Object _quotient(
    _ComplexValue numerator,
    _ComplexValue denominator,
    _ComplexSeparators separators,
    FormulaContext ctx,
  ) => denominator.isZero || !denominator.isFinite
      ? _numberError
      : _text(numerator.divide(denominator), separators, ctx);

  static Object _aggregate(
    String name,
    List<FormulaNode> args,
    _ComplexSeparators separators,
    FormulaContext ctx,
  ) {
    final values = [
      for (final arg in args)
        if (arg is WholeAxisRangeNode)
          arg.sparseValues(ctx, numericOnly: false)
        else
          evaluateArrayOperand(arg, ctx),
    ];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return unsupported;

    _ComplexValue? result;
    for (final value in values) {
      for (final item in flattenValues(value)) {
        ctx.budget?.spendEvaluation();
        if (item == null) continue;
        final operand = _parse(item, separators, ctx);
        if (operand is! _ComplexValue) return operand;
        final current = result;
        if (current == null) {
          result = operand;
        } else {
          if (_mixedSuffixes(current, operand)) return _valueError;
          result = name == 'IMSUM'
              ? current.add(operand)
              : current.multiply(operand);
        }
      }
    }
    return _text(result ?? _zero, separators, ctx);
  }

  static bool _mixedSuffixes(_ComplexValue first, _ComplexValue second) =>
      first.suffix != null &&
      second.suffix != null &&
      first.suffix != second.suffix;

  static String _normalize(String value, _ComplexSeparators separators) => value
      .trim()
      .replaceAll(separators.group, '')
      .replaceAll(separators.decimal, '.');

  static double? _number(
    Object? value,
    _ComplexSeparators separators,
    FormulaContext ctx,
  ) {
    if (value is String) {
      ctx.budget?.spendText(value.length);
      return _parseCoefficient(_normalize(value, separators));
    }
    return value == null
        ? 0
        : value is num
        ? value.toDouble()
        : null;
  }

  static Object _parse(
    Object? value,
    _ComplexSeparators separators,
    FormulaContext ctx,
  ) {
    if (value is FormulaErrorValue) return value;
    if (value == null) return _zero;
    if (value is num) {
      return value.isFinite ? _ComplexValue(value.toDouble(), 0) : _numberError;
    }
    if (value is! String) return _valueError;
    ctx.budget?.spendText(value.length);
    final text = _normalize(value, separators);
    if (text.isEmpty) return _numberError;
    final last = text[text.length - 1];
    final hasSuffix = last == 'i' || last == 'j';
    if (!hasSuffix) {
      final real = _parseCoefficient(text);
      return real == null ? _numberError : _ComplexValue(real, 0);
    }
    final body = text.substring(0, text.length - 1).trimRight();
    final split = _both.firstMatch(body);
    if (split != null && split.end == body.length) {
      final real = _parseCoefficient(split.group(1)!);
      final signedImaginary = split.group(2)! + (split.group(3) ?? '');
      final imaginary = _parseImaginaryCoefficient(signedImaginary);
      if (real == null || imaginary == null) return _numberError;
      return _ComplexValue(real, imaginary, last);
    }
    final imaginary = _parseImaginaryCoefficient(body);
    return imaginary == null ? _numberError : _ComplexValue(0, imaginary, last);
  }

  static double? _parseCoefficient(String text) {
    if (_real.firstMatch(text)?.end != text.length) return null;
    final number = double.tryParse(text);
    return number != null && number.isFinite ? number : null;
  }

  static double? _parseImaginaryCoefficient(String text) => switch (text) {
    '' || '+' => 1,
    '-' => -1,
    _ => _parseCoefficient(text),
  };

  static Object _text(
    _ComplexValue number,
    _ComplexSeparators separators,
    FormulaContext ctx,
  ) {
    if (!number.isFinite) return _numberError;
    final String result;
    if (number.imaginary == 0) {
      result = _format(number.real);
    } else {
      final imaginary = number.imaginary.abs();
      final coefficient = imaginary == 1 ? '' : _format(imaginary);
      final real = number.real == 0 ? '' : _format(number.real);
      final sign = number.imaginary < 0
          ? '-'
          : real.isEmpty
          ? ''
          : '+';
      result = '$real$sign$coefficient${number.suffix ?? 'i'}';
    }
    ctx.budget?.spendText(result.length);
    return result.replaceAll('.', separators.decimal);
  }

  static String _format(double number) {
    if (number == 0) return '0';
    final exponential = number.toStringAsExponential(14);
    final separator = exponential.indexOf('e');
    final exponent = int.parse(exponential.substring(separator + 1));
    final coefficient = _stripDecimalZeros(exponential.substring(0, separator));
    if (exponent >= -10 && exponent <= 16) {
      final sign = number < 0 ? '-' : '';
      final digits = coefficient.substring(sign.length).replaceAll('.', '');
      final point = exponent + 1;
      if (point <= 0) return '${sign}0.${'0' * -point}$digits';
      if (point >= digits.length) return '$sign${digits.padRight(point, '0')}';
      return '$sign${digits.substring(0, point)}.${digits.substring(point)}';
    }
    final sign = exponent < 0 ? '-' : '+';
    return '${coefficient}E$sign${exponent.abs().toString().padLeft(2, '0')}';
  }

  static String _stripDecimalZeros(String number) {
    if (!number.contains('.')) return number;
    var end = number.length;
    while (number[end - 1] == '0') {
      end--;
    }
    return number.substring(0, number[end - 1] == '.' ? end - 1 : end);
  }
}
