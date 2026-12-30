part of 'formula_functions.dart';

abstract final class _BatchUnits {
  static const functions = {
    'CONVERT',
    'BESSELI',
    'BESSELJ',
    'BESSELK',
    'BESSELY',
    'AREAS',
    'T',
    'DBCS',
    'IMLOG10',
    'IMLOG2',
    'GAMMADIST',
    'GAMMAINV',
  };
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _numberError = FormulaErrorValue('#NUM!');
  static const _refError = FormulaErrorValue('#REF!');
  static const _notAvailable = FormulaErrorValue('#N/A');

  static Object call(String name, List<FormulaNode> args, FormulaContext ctx) {
    switch (name) {
      case 'GAMMADIST':
      case 'GAMMAINV':
        return _BatchDistributions.call(
          name == 'GAMMADIST' ? 'GAMMA.DIST' : 'GAMMA.INV',
          args,
          ctx,
        );
      case 'AREAS':
        return args.length == 1 ? _areas(args.single, ctx) : _valueError;
    }
    final arity = switch (name) {
      'CONVERT' => 3,
      'BESSELI' || 'BESSELJ' || 'BESSELK' || 'BESSELY' => 2,
      _ => 1,
    };
    if (args.length != arity) return _valueError;
    final locale = name == 'DBCS' || name == 'IMLOG10' || name == 'IMLOG2'
        ? _formulaLocale(ctx)
        : null;
    final symbols = name == 'IMLOG10' || name == 'IMLOG2'
        ? NumberFormat.decimalPattern(locale).symbols
        : null;
    return _BatchHypothesis._broadcast(args, ctx, (values) {
      for (final value in values) {
        if (value is FormulaErrorValue) return value;
      }
      final first = values.first;
      switch (name) {
        case 'T':
          return first is String ? first : '';
        case 'DBCS':
          final source = formulaString(first);
          return locale!.split('_').first == 'ja' ? _wide(source, ctx) : source;
        case 'IMLOG10':
        case 'IMLOG2':
          final separators = (
            decimal: symbols!.DECIMAL_SEP,
            group: symbols.GROUP_SEP,
          );
          final parsed = _BatchComplex._parse(first, separators, ctx);
          if (parsed is! _ComplexValue) return parsed;
          if (parsed.isZero) return _numberError;
          final base = math.log(name == 'IMLOG10' ? 10 : 2);
          final scale = parsed._scale;
          final radial =
              math.log(scale) + math.log(parsed._scaledMagnitude(scale));
          return _BatchComplex._text(
            _ComplexValue(radial / base, parsed.angle / base, parsed.suffix),
            separators,
            ctx,
          );
      }
      final x = _BatchStatistics._number(first);
      if (x is! double) return x;
      if (name == 'CONVERT') return _convert(x, values[1], values[2]);
      final order = _BatchStatistics._number(values[1]);
      return order is double ? _bessel(name, x, order, ctx) : order;
    });
  }

  static String _formulaLocale(FormulaContext ctx) =>
      Intl.verifiedLocale(
        ctx.workbook.formulaLocale ?? Intl.getCurrentLocale(),
        NumberFormat.localeExists,
        onFailure: (_) => 'en_US',
      ) ??
      'en_US';

  static Object _areas(FormulaNode node, FormulaContext ctx) {
    switch (node) {
      case LiteralNode(value: final FormulaErrorValue error):
        return error;
      case CellNode(:final sheetName, :final ref):
        if (!FormulaFunctions._validCell(ref)) return _refError;
        return _areaOfSheet(sheetName, ctx);
      case RangeNode(:final sheetName, :final range):
        if (!FormulaFunctions._validCell(range.start) ||
            !FormulaFunctions._validCell(range.end)) {
          return _refError;
        }
        return _areaOfSheet(sheetName, ctx);
      case WholeAxisRangeNode(:final sheetName):
        return _areaOfSheet(sheetName, ctx);
      case ExternalReferenceNode():
        return 1;
      case NamedRangeNode(:final name, :final sheetName):
        if (sheetName == null &&
            !ctx.lets.containsKey(name.toUpperCase()) &&
            SmlTable.resolveRef(ctx.sheet, name) != null) {
          return 1;
        }
        final target = node.resolve(ctx.workbook, ctx.sheet);
        if (target is SmlNamedRange) return _areaOfSheet(target.sheetName, ctx);
        if (target is SmlFormulaName) {
          return const FormulaErrorValue(
            '#ERROR! Computed names in AREAS are not evaluated',
            isUnsupported: true,
          );
        }
        if (sheetName == null && ctx.lets.containsKey(name.toUpperCase())) {
          return _valueError;
        }
        if (sheetName != null && ctx.workbook.sheetByName(sheetName) == null) {
          return _refError;
        }
        return const FormulaErrorValue('#NAME?', isUnsupported: true);
      case CallNode(:final name, :final args):
        final function = FormulaFunctions.stripFutureFunctionPrefix(name);
        if (function == 'AREAS.REFERENCE.UNION') {
          var count = 0;
          for (final part in args) {
            final areas = _areas(part, ctx);
            if (areas is! int) return areas;
            count += areas;
          }
          return count;
        }
        if (function == 'INDEX' &&
            args.isNotEmpty &&
            args.first is CallNode &&
            (args.first as CallNode).name == 'AREAS.REFERENCE.UNION') {
          return const FormulaErrorValue(
            '#ERROR! Multi-area INDEX references in AREAS are not evaluated',
            isUnsupported: true,
          );
        }
        final reference = _BatchConversion._reference(node, ctx);
        if (reference is FormulaErrorValue) return reference;
        return reference == null ? _valueError : 1;
      default:
        return _valueError;
    }
  }

  static Object _areaOfSheet(String? name, FormulaContext ctx) =>
      name == null || ctx.workbook.sheetByName(name) != null ? 1 : _refError;

  static const _kana =
      '。「」、・ヲァィゥェォャュョッーアイウエオカキクケコサシスセソタチツテトナニヌネノ'
      'ハヒフヘホマミムメモヤユヨラリルレロワン゛゜';
  static const _voicedKana = {
    'ウ': 'ヴ',
    'カ': 'ガ',
    'キ': 'ギ',
    'ク': 'グ',
    'ケ': 'ゲ',
    'コ': 'ゴ',
    'サ': 'ザ',
    'シ': 'ジ',
    'ス': 'ズ',
    'セ': 'ゼ',
    'ソ': 'ゾ',
    'タ': 'ダ',
    'チ': 'ヂ',
    'ツ': 'ヅ',
    'テ': 'デ',
    'ト': 'ド',
    'ハ': 'バ',
    'ヒ': 'ビ',
    'フ': 'ブ',
    'ヘ': 'ベ',
    'ホ': 'ボ',
    'ワ': 'ヷ',
    'ヲ': 'ヺ',
  };
  static const _semiVoicedKana = {
    'ハ': 'パ',
    'ヒ': 'ピ',
    'フ': 'プ',
    'ヘ': 'ペ',
    'ホ': 'ポ',
  };

  static String _wide(String source, FormulaContext ctx) {
    ctx.budget?.spendText(source.length);
    final result = StringBuffer();
    for (var i = 0; i < source.length; i++) {
      final code = source.codeUnitAt(i);
      if (code >= 0xff61 && code <= 0xff9f) {
        final kana = _kana[code - 0xff61];
        final next = i + 1 < source.length ? source.codeUnitAt(i + 1) : 0;
        final composed = switch (next) {
          0xff9e => _voicedKana[kana],
          0xff9f => _semiVoicedKana[kana],
          _ => null,
        };
        result.write(composed ?? kana);
        if (composed != null) i++;
      } else {
        result.writeCharCode(switch (code) {
          0x20 => 0x3000,
          >= 0x21 && <= 0x7e => code + 0xfee0,
          _ => code,
        });
      }
    }
    return result.toString();
  }

  static Object _convert(double value, Object? from, Object? to) {
    if (from is! String || to is! String) return _notAvailable;
    final source = _ConversionUnitLookup.lookup(from);
    final target = _ConversionUnitLookup.lookup(to);
    if (source == null ||
        target == null ||
        source.dimension != target.dimension) {
      return _notAvailable;
    }
    if (source == target) return value;
    final converted = source.offset == 0 && target.offset == 0
        ? value * (source.factor / target.factor)
        : ((value * source.factor + source.offset) - target.offset) /
              target.factor;
    return converted.isFinite ? converted : _numberError;
  }

  static Object _bessel(
    String name,
    double x,
    double order,
    FormulaContext ctx,
  ) {
    final truncated = order.truncateToDouble();
    if (order < 0 || ((name == 'BESSELK' || name == 'BESSELY') && x <= 0)) {
      return _numberError;
    }
    if (x == 0) return truncated == 0 ? 1.0 : 0.0;
    if (truncated > 10000) {
      return const FormulaErrorValue('#NUM!', isUnsupported: true);
    }
    final n = truncated.toInt();
    final a = x.abs();
    final result = switch (name) {
      'BESSELI' => _besselI(a, n, ctx),
      'BESSELJ' => _besselJ(a, n, ctx),
      'BESSELK' => _besselK(a, n, ctx),
      _ => _besselY(a, n, ctx),
    };
    if (!result.isFinite) return _numberError;
    return x < 0 && n.isOdd ? -result : result;
  }

  static const _eulerGamma = 0.5772156649015329;
  static const _logTwo = 0.6931471805599453;

  static double _besselI(double x, int n, FormulaContext ctx) {
    if (x > 100000) return double.infinity;
    final z = x * x / 4;
    // Start at the largest series term. Summing ratios towards both ends
    // avoids discarding representable results when the first term underflows.
    final peak = z == 0 ? 0 : (2 * z / (math.sqrt(n * n + 4 * z) + n)).floor();
    final logTerm =
        (n + 2 * peak == 0 ? 0.0 : (n + 2 * peak) * (math.log(x) - _logTwo)) -
        _BatchDistributions._logGamma(peak + 1.0) -
        _BatchDistributions._logGamma(peak + n + 1.0);
    var sum = 1.0;
    var scaled = 1.0;
    for (var k = peak; k > 0; k--) {
      ctx.budget?.spendEvaluation();
      scaled *= k * (k + n) / z;
      sum += scaled;
      if (scaled <= sum * 1e-17) break;
    }
    scaled = 1.0;
    for (var k = peak + 1; ; k++) {
      ctx.budget?.spendEvaluation();
      scaled *= z / (k * (k + n));
      sum += scaled;
      if (scaled <= sum * 1e-17) break;
    }
    return math.exp(logTerm + math.log(sum));
  }

  static double _besselJ(double x, int n, FormulaContext ctx) {
    if (n > x + 1) {
      // Miller's downward recurrence expressed as adjacent ratios. At
      // k > x the unwanted solution disappears as the seed moves away.
      final anchor = x.floor();
      final start = n + 32 + (8 * math.sqrt(n + 1)).ceil();
      var ratio = 0.0;
      var combined = 1.0;
      for (var k = start; k > anchor; k--) {
        ctx.budget?.spendEvaluation();
        ratio = x / (2 * k - x * ratio);
        if (k <= n) combined *= ratio;
      }
      return combined * _oscillatingUp(x, anchor, false, ctx);
    }
    return _oscillatingUp(x, n, false, ctx);
  }

  static double _besselY(double x, int n, FormulaContext ctx) =>
      _oscillatingUp(x, n, true, ctx);

  static double _oscillatingUp(
    double x,
    int n,
    bool secondKind,
    FormulaContext ctx,
  ) {
    final (j0, j1, y0, y1) = x <= 11
        ? _oscillatingSeries(x, ctx)
        : _oscillatingAsymptotic(x, ctx);
    var previous = secondKind ? y0 : j0;
    if (n == 0) return previous;
    var current = secondKind ? y1 : j1;
    for (var k = 1; k < n; k++) {
      ctx.budget?.spendEvaluation();
      final next = (2 * k) * current / x - previous;
      previous = current;
      current = next;
      if (!current.isFinite) break;
    }
    return current;
  }

  static (double, double, double, double) _oscillatingSeries(
    double x,
    FormulaContext ctx,
  ) {
    final z = -(x * x / 4);
    var term = 1.0;
    var j0 = 1.0;
    var scaledJ1 = 1.0;
    var harmonic = 0.0;
    var y0Correction = 0.0;
    var y1Correction = 0.0;
    for (var k = 1; k < 100; k++) {
      ctx.budget?.spendEvaluation();
      term *= z / (k * k);
      harmonic += 1 / k;
      j0 += term;
      scaledJ1 += term / (k + 1);
      final correction = harmonic * term;
      y0Correction += correction;
      y1Correction += k * correction;
      if (term.abs() < 1e-20) break;
    }
    final j1 = scaledJ1 * x / 2;
    final log = math.log(x) - _logTwo + _eulerGamma;
    final y0 = (2 / math.pi) * (log * j0 - y0Correction);
    final y1 = (2 / math.pi) * (log * j1 + (2 * y1Correction - j0) / x);
    return (j0, j1, y0, y1);
  }

  static (double, double, double, double) _oscillatingAsymptotic(
    double x,
    FormulaContext ctx,
  ) {
    final sin = math.sin(x);
    final cos = math.cos(x);
    final amplitude = math.sqrt(1 / math.pi) / math.sqrt(x);

    (double, double) pair(int order, double cosine, double sine) {
      final mu = 4 * order * order;
      var p = 1.0;
      var q = 0.0;
      var term = 1.0;
      for (var k = 1; k <= 64; k++) {
        ctx.budget?.spendEvaluation();
        final odd = 2 * k - 1;
        final next = term * ((mu - odd * odd) / (8 * k) / x);
        if (next.abs() > term.abs()) break;
        term = next;
        final contribution = k % 4 >= 2 ? -term : term;
        if (k.isEven) {
          p += contribution;
        } else {
          q += contribution;
        }
        if (term.abs() < 1e-17) break;
      }
      return (
        amplitude * (p * cosine - q * sine),
        amplitude * (p * sine + q * cosine),
      );
    }

    // Subtract the phase via angle identities so large x retains its phase.
    final (j0, y0) = pair(0, cos + sin, sin - cos);
    final (j1, y1) = pair(1, sin - cos, -(sin + cos));
    return (j0, j1, y0, y1);
  }

  static double _besselK(double x, int n, FormulaContext ctx) {
    if (x > 100000) return 0;
    final (k0, k1) = x <= 2 ? _smallK(x, ctx) : _scaledK(x, ctx);
    if (n == 0) return x <= 2 ? k0 : k0 * math.exp(-x);
    var previous = k0;
    var current = k1;
    var logScale = x <= 2 ? 0.0 : -x;
    for (var k = 1; k < n; k++) {
      ctx.budget?.spendEvaluation();
      final factor = 2 * k / x;
      if (current > 1e100 || factor > 1e100) {
        previous *= 1e-100;
        current *= 1e-100;
        logScale += math.log(1e100);
      }
      final next = previous + factor * current;
      previous = current;
      current = next;
      if (!current.isFinite) return current;
    }
    return math.exp(math.log(current) + logScale);
  }

  static (double, double) _smallK(double x, FormulaContext ctx) {
    final z = x * x / 4;
    var term = 1.0;
    var i0 = 1.0;
    var scaledI1 = 1.0;
    var harmonic = 0.0;
    var k0Correction = 0.0;
    var k1Correction = 0.0;
    for (var k = 1; k < 100; k++) {
      ctx.budget?.spendEvaluation();
      term *= z / (k * k);
      harmonic += 1 / k;
      i0 += term;
      scaledI1 += term / (k + 1);
      final correction = harmonic * term;
      k0Correction += correction;
      k1Correction += k * correction;
      if (term < 1e-20) break;
    }
    final log = math.log(x) - _logTwo + _eulerGamma;
    return (
      -log * i0 + k0Correction,
      (i0 - 2 * k1Correction) / x + log * scaledI1 * x / 2,
    );
  }

  static (double, double) _scaledK(double x, FormulaContext ctx) {
    // In the integral for K, substitute cosh(t) = 1 + y²/x so the
    // integrand decays as exp(-y²) even when x is large. The trapezoidal
    // rule integrates the two even, smooth integrands on [0, 8].
    const step = 0.0625;
    var zero = 0.5;
    var one = 0.5;
    for (var i = 1; i < 128; i++) {
      ctx.budget?.spendEvaluation();
      final y = i * step;
      final r = y * y / x;
      final term = math.exp(-y * y) / math.sqrt(1 + r / 2);
      zero += term;
      one += (1 + r) * term;
    }
    final factor = math.sqrt(2 / x) * step;
    return (factor * zero, factor * one);
  }
}

typedef _ConversionUnit = ({
  String dimension,
  double factor,
  double offset,
  int prefixPower,
});

extension _ConversionUnitLookup on _ConversionUnit {
  // CONVERT's case-sensitive unit names follow Microsoft's published list.
  // Factors convert to SI units, except mass (grams) and information (bits).
  static final _units = <String, _ConversionUnit>{
    for (final (dimension, aliases, factor, power, offset) in _catalogue)
      for (final alias in aliases.split(' '))
        alias: (
          dimension: dimension,
          factor: factor,
          offset: offset,
          prefixPower: power,
        ),
  };

  static _ConversionUnit? lookup(String code) {
    final exact = _units[code];
    if (exact != null) return exact;
    for (final (prefix, factor) in _binaryPrefixes) {
      if (!code.startsWith(prefix)) continue;
      final unit = _units[code.substring(prefix.length)];
      if (unit?.dimension == 'information') return _prefixed(unit!, factor);
    }
    for (final (prefix, factor) in _decimalPrefixes) {
      if (!code.startsWith(prefix)) continue;
      final unit = _units[code.substring(prefix.length)];
      if (unit != null && unit.prefixPower > 0) return _prefixed(unit, factor);
    }
    return null;
  }

  static _ConversionUnit _prefixed(_ConversionUnit unit, double factor) => (
    dimension: unit.dimension,
    factor: unit.factor * math.pow(factor, unit.prefixPower),
    offset: unit.offset,
    prefixPower: unit.prefixPower,
  );

  static const _decimalPrefixes = <(String, double)>[
    ('da', 1e1),
    ('Y', 1e24),
    ('Z', 1e21),
    ('E', 1e18),
    ('P', 1e15),
    ('T', 1e12),
    ('G', 1e9),
    ('M', 1e6),
    ('k', 1e3),
    ('h', 1e2),
    ('e', 1e1),
    ('d', 1e-1),
    ('c', 1e-2),
    ('m', 1e-3),
    ('u', 1e-6),
    ('n', 1e-9),
    ('p', 1e-12),
    ('f', 1e-15),
    ('a', 1e-18),
    ('z', 1e-21),
    ('y', 1e-24),
  ];
  static const _binaryPrefixes = <(String, double)>[
    ('ki', 1024),
    ('Mi', 1048576),
    ('Gi', 1073741824),
    ('Ti', 1099511627776),
    ('Pi', 1125899906842624),
    ('Ei', 1152921504606846976.0),
    ('Zi', 1180591620717411303424.0),
    ('Yi', 1208925819614629174706176.0),
  ];

  static const _pound = 453.59237;
  static const _yard = 0.9144;
  static const _foot = 0.3048;
  static const _inch = 0.0254;
  static const _mile = 1609.344;
  static const _nauticalMile = 1852.0;
  static const _parsec = 3.0856775814913673e16;
  static const _lightYear = 9460730472580800.0;
  static const _point = _inch / 72;
  static const _usGallon = 0.003785411784;
  static const _ukGallon = 0.00454609;
  static const _poundForce = 4.4482216152605;
  static const _horsepower = 550 * _foot * _poundForce;
  static const _fahrenheitFactor = 5 / 9;

  // Each entry holds a dimension, unit spellings, scale, metric-prefix
  // exponent (zero for ineligible units), and an affine temperature offset.
  static const _catalogue = <(String, String, double, int, double)>[
    ('mass', 'g', 1, 1, 0),
    ('mass', 'sg', 14593.90293720636, 0, 0),
    ('mass', 'lbm', _pound, 0, 0),
    ('mass', 'u', 1.66053906660e-24, 1, 0),
    ('mass', 'ozm', _pound / 16, 0, 0),
    ('mass', 'grain', _pound / 7000, 0, 0),
    ('mass', 'cwt shweight', 100 * _pound, 0, 0),
    ('mass', 'uk_cwt lcwt hweight', 112 * _pound, 0, 0),
    ('mass', 'stone', 14 * _pound, 0, 0),
    ('mass', 'ton', 2000 * _pound, 0, 0),
    ('mass', 'uk_ton LTON brton', 2240 * _pound, 0, 0),
    ('length', 'm', 1, 1, 0),
    ('length', 'mi', _mile, 0, 0),
    ('length', 'Nmi', _nauticalMile, 0, 0),
    ('length', 'in', _inch, 0, 0),
    ('length', 'ft', _foot, 0, 0),
    ('length', 'yd', _yard, 0, 0),
    ('length', 'ang', 1e-10, 1, 0),
    ('length', 'ell', 1.143, 0, 0),
    ('length', 'ly', _lightYear, 1, 0),
    ('length', 'parsec pc', _parsec, 1, 0),
    ('length', 'Picapt Pica', _point, 0, 0),
    ('length', 'pica', _inch / 6, 0, 0),
    ('length', 'survey_mi', 6336000 / 3937, 0, 0),
    ('time', 'yr', 31557600, 0, 0),
    ('time', 'day d', 86400, 0, 0),
    ('time', 'hr', 3600, 0, 0),
    ('time', 'mn min', 60, 0, 0),
    ('time', 'sec s', 1, 1, 0),
    ('pressure', 'Pa p', 1, 1, 0),
    ('pressure', 'atm at', 101325, 1, 0),
    ('pressure', 'mmHg', 133.322387415, 1, 0),
    ('pressure', 'psi', _poundForce / (_inch * _inch), 0, 0),
    ('pressure', 'Torr', 101325 / 760, 0, 0),
    ('force', 'N', 1, 1, 0),
    ('force', 'dyn dy', 1e-5, 1, 0),
    ('force', 'lbf', _poundForce, 0, 0),
    ('energy', 'J', 1, 1, 0),
    ('energy', 'e', 1e-7, 1, 0),
    ('energy', 'c', 4.184, 1, 0),
    ('energy', 'cal', 4.1868, 1, 0),
    ('energy', 'eV ev', 1.602176634e-19, 1, 0),
    ('energy', 'HPh hh', _horsepower * 3600, 0, 0),
    ('energy', 'Wh wh', 3600, 1, 0),
    ('energy', 'flb', _foot * _poundForce, 0, 0),
    ('energy', 'BTU btu', 1055.05585262, 0, 0),
    ('power', 'HP h', _horsepower, 0, 0),
    ('power', 'PS', 735.49875, 0, 0),
    ('power', 'W w', 1, 1, 0),
    ('magnetism', 'T', 1, 1, 0),
    ('magnetism', 'ga', 1e-4, 1, 0),
    ('temperature', 'C cel', 1, 0, 273.15),
    ('temperature', 'F fah', _fahrenheitFactor, 0, 459.67 * _fahrenheitFactor),
    ('temperature', 'K kel', 1, 1, 0),
    ('temperature', 'Rank', _fahrenheitFactor, 0, 0),
    ('temperature', 'Reau', 1.25, 0, 273.15),
    ('volume', 'tsp', _usGallon / 768, 0, 0),
    ('volume', 'tspm', 5e-6, 0, 0),
    ('volume', 'tbs', _usGallon / 256, 0, 0),
    ('volume', 'oz', _usGallon / 128, 0, 0),
    ('volume', 'cup', _usGallon / 16, 0, 0),
    ('volume', 'pt us_pt', _usGallon / 8, 0, 0),
    ('volume', 'uk_pt', _ukGallon / 8, 0, 0),
    ('volume', 'qt', _usGallon / 4, 0, 0),
    ('volume', 'uk_qt', _ukGallon / 4, 0, 0),
    ('volume', 'gal', _usGallon, 0, 0),
    ('volume', 'uk_gal', _ukGallon, 0, 0),
    ('volume', 'l L lt', 1e-3, 1, 0),
    ('volume', 'ang3 ang^3', 1e-30, 3, 0),
    ('volume', 'barrel', 42 * _usGallon, 0, 0),
    ('volume', 'bushel', 0.03523907016688, 0, 0),
    ('volume', 'ft3 ft^3', _foot * _foot * _foot, 0, 0),
    ('volume', 'in3 in^3', _inch * _inch * _inch, 0, 0),
    ('volume', 'ly3 ly^3', _lightYear * _lightYear * _lightYear, 0, 0),
    ('volume', 'm3 m^3', 1, 3, 0),
    ('volume', 'mi3 mi^3', _mile * _mile * _mile, 0, 0),
    ('volume', 'yd3 yd^3', _yard * _yard * _yard, 0, 0),
    (
      'volume',
      'Nmi3 Nmi^3',
      _nauticalMile * _nauticalMile * _nauticalMile,
      0,
      0,
    ),
    ('volume', 'Picapt3 Picapt^3 Pica3 Pica^3', _point * _point * _point, 0, 0),
    ('volume', 'GRT regton', 100 * _foot * _foot * _foot, 0, 0),
    ('volume', 'MTON', 40 * _foot * _foot * _foot, 0, 0),
    ('area', 'uk_acre', 4046.8564224, 0, 0),
    ('area', 'us_acre', 43560 * 1200 / 3937 * 1200 / 3937, 0, 0),
    ('area', 'ang2 ang^2', 1e-20, 2, 0),
    ('area', 'ar', 100, 1, 0),
    ('area', 'ft2 ft^2', _foot * _foot, 0, 0),
    ('area', 'ha', 10000, 0, 0),
    ('area', 'in2 in^2', _inch * _inch, 0, 0),
    ('area', 'ly2 ly^2', _lightYear * _lightYear, 0, 0),
    ('area', 'm2 m^2', 1, 2, 0),
    ('area', 'Morgen', 2500, 0, 0),
    ('area', 'mi2 mi^2', _mile * _mile, 0, 0),
    ('area', 'Nmi2 Nmi^2', _nauticalMile * _nauticalMile, 0, 0),
    ('area', 'Picapt2 Picapt^2 Pica2 Pica^2', _point * _point, 0, 0),
    ('area', 'yd2 yd^2', _yard * _yard, 0, 0),
    ('information', 'bit', 1, 1, 0),
    ('information', 'byte', 8, 1, 0),
    ('speed', 'admkn', 6080 * _foot / 3600, 0, 0),
    ('speed', 'kn', _nauticalMile / 3600, 0, 0),
    ('speed', 'm/h m/hr', 1 / 3600, 1, 0),
    ('speed', 'm/s m/sec', 1, 1, 0),
    ('speed', 'mph', _mile / 3600, 0, 0),
  ];
}
