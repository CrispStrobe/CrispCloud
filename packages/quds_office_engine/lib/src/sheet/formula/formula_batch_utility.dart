part of 'formula_functions.dart';

abstract final class _BatchUtility {
  static const functions = {
    'AGGREGATE',
    'MIRR',
    'PDURATION',
    'RRI',
    'FVSCHEDULE',
    'FACTDOUBLE',
    'SERIESSUM',
    'DELTA',
    'GESTEP',
    'SKEW.P',
    'PERCENTRANK.INC',
    'PERCENTRANK.EXC',
  };

  static const _numberError = FormulaErrorValue('#NUM!');
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _divisionError = FormulaErrorValue('#DIV/0!');
  static const _notAvailable = FormulaErrorValue('#N/A');

  static Object? call(String name, List<FormulaNode> args, FormulaContext ctx) {
    switch (name) {
      case 'AGGREGATE':
        return _aggregate(args, ctx);
      case 'SKEW.P':
        return _BatchRegression._shape(
          args,
          ctx,
          kurtosis: false,
          population: true,
        );
      case 'PERCENTRANK.INC':
      case 'PERCENTRANK.EXC':
        return _percentRank(args, ctx, inclusive: name.endsWith('.INC'));
    }

    final (min, max) = switch (name) {
      'DELTA' || 'GESTEP' => (1, 2),
      'FACTDOUBLE' => (1, 1),
      'FVSCHEDULE' => (2, 2),
      'SERIESSUM' => (4, 4),
      _ => (3, 3),
    };
    if (args.length < min || args.length > max) return _valueError;
    return switch (name) {
      'FACTDOUBLE' => _BatchStatistics._mapParameter(
        args.single,
        ctx,
        (value) => _factorial(value, ctx),
      ),
      'MIRR' => _mirr(args, ctx),
      'FVSCHEDULE' || 'SERIESSUM' => _series(name, args, ctx),
      _ => _mapScalars(
        args,
        ctx,
        rejectBooleans: name == 'DELTA' || name == 'GESTEP',
        (values) {
          final first = values[0];
          final second = values.elementAtOrNull(1) ?? 0;
          return switch (name) {
            'DELTA' => first == second ? 1 : 0,
            'GESTEP' => first >= second ? 1 : 0,
            'PDURATION' => _duration(first, second, values[2]),
            _ => _equivalentRate(first, second, values[2]),
          };
        },
      ),
    };
  }

  static bool maySpill(String name, List<FormulaNode> args) {
    if (!functions.contains(name)) return false;
    final scalarArguments = switch (name) {
      'SKEW.P' => const <FormulaNode>[],
      'AGGREGATE' => args.length == 4 ? args.skip(3) : const <FormulaNode>[],
      'MIRR' || 'PERCENTRANK.INC' || 'PERCENTRANK.EXC' => args.skip(1),
      'FVSCHEDULE' => args.take(1),
      'SERIESSUM' => args.take(3),
      _ => args,
    };
    return scalarArguments.any(
      (arg) =>
          arg is RangeNode ||
          arg is NamedRangeNode ||
          FormulaFunctions.maySpill(arg),
    );
  }

  static Object _mapScalars(
    Iterable<FormulaNode> args,
    FormulaContext ctx,
    Object Function(List<double>) calculate, {
    bool rejectBooleans = false,
  }) {
    final values = [for (final arg in args) evaluateArrayOperand(arg, ctx)];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    return unsupported ??
        _BatchFinance._mapScalars(
          values,
          ctx,
          calculate,
          rejectBooleans: rejectBooleans,
        );
  }

  static Object _factorial(double value, FormulaContext ctx) {
    final number = value.truncateToDouble();
    if (number < -1 || number > 300) return _numberError;
    var product = 1.0;
    for (var factor = number; factor >= 2; factor -= 2) {
      ctx.budget?.spendEvaluation();
      product *= factor;
    }
    return product.isFinite ? product : _numberError;
  }

  static double _logRatio(double future, double present) {
    final change = (future - present) / present;
    return change.abs() <= 0.5
        ? _BatchFinance._log1p(change)
        : math.log(future) - math.log(present);
  }

  static Object _duration(double rate, double present, double future) {
    if (rate <= 0 || present <= 0 || future <= 0) return _numberError;
    return _logRatio(future, present) / _BatchFinance._log1p(rate);
  }

  static Object _equivalentRate(double periods, double present, double future) {
    if (periods <= 0 || present == 0) return _numberError;
    if (future == 0) return -1;
    if (present.isNegative != future.isNegative) return _numberError;
    return _BatchFinance._expm1(
      _logRatio(future.abs(), present.abs()) / periods,
    );
  }

  static Object _series(
    String name,
    List<FormulaNode> args,
    FormulaContext ctx,
  ) {
    final future = name == 'FVSCHEDULE';
    final data = future
        ? _BatchStatistics._evaluateData(args.last, ctx)
        : evaluateArrayOperand(args.last, ctx);
    final raw = flattenValues(data);
    final unsupported = FormulaErrorValue.unsupportedIn(raw);
    if (unsupported != null) return unsupported;
    ctx.budget?.spendRange(raw.length);
    final numbers = <double>[];
    for (final item in raw) {
      if (item is FormulaErrorValue) return item;
      if (item == null) {
        numbers.add(0);
      } else if (item is num) {
        numbers.add(item.toDouble());
      } else {
        return _valueError;
      }
    }
    return _mapScalars(args.take(args.length - 1), ctx, (values) {
      ctx.budget?.spendRange(numbers.length);
      final x = values[0];
      if (future) {
        return numbers.fold<double>(x, (amount, rate) => amount * (1 + rate));
      }
      final n = values[1];
      final m = values[2];
      var total = 0.0;
      for (final (index, coefficient) in numbers.indexed) {
        final exponent = n + index * m;
        if (x == 0 && exponent < 0) return _divisionError;
        total += coefficient * math.pow(x, exponent);
      }
      return total;
    });
  }

  static Object _mirr(List<FormulaNode> args, FormulaContext ctx) {
    final values = _BatchStatistics._arrayNumbers(args.first, ctx);
    if (values is! List<double>) return values;
    ctx.budget?.spendRange(values.length);
    if (!values.any((x) => x > 0) || !values.any((x) => x < 0)) {
      return _divisionError;
    }
    return _mapScalars(args.skip(1), ctx, (rates) {
      ctx.budget?.spendRange(values.length);
      final finance = rates[0];
      final reinvest = rates[1];
      final last = values.length - 1;
      if (finance <= -1 || reinvest <= -1) {
        // Powers of a nonpositive growth factor can change sign, so this
        // branch cannot use positive-only logarithmic accumulation.
        var outflow = 0.0;
        var inflow = 0.0;
        for (final (index, value) in values.indexed) {
          if (value < 0) {
            if (finance == -1 && index != 0) return _divisionError;
            outflow -= value * math.pow(1 + finance, -index);
          } else if (value > 0) {
            inflow += value * math.pow(1 + reinvest, last - index);
          }
        }
        if (outflow == 0) return _divisionError;
        return math.pow(inflow / outflow, 1 / last) - 1;
      }
      final financeLog = _BatchFinance._log1p(finance);
      final reinvestLog = _BatchFinance._log1p(reinvest);
      var negative = double.negativeInfinity;
      var positive = double.negativeInfinity;
      for (final (index, value) in values.indexed) {
        if (value < 0) {
          negative = _logAdd(negative, math.log(-value) - index * financeLog);
        } else if (value > 0) {
          positive = _logAdd(
            positive,
            math.log(value) + (last - index) * reinvestLog,
          );
        }
      }
      return _BatchFinance._expm1((positive - negative) / last);
    });
  }

  static double _logAdd(double a, double b) {
    final larger = math.max(a, b);
    final smaller = math.min(a, b);
    return larger + _BatchFinance._log1p(math.exp(smaller - larger));
  }

  static Object _percentRank(
    List<FormulaNode> args,
    FormulaContext ctx, {
    required bool inclusive,
  }) {
    if (args.length < 2 || args.length > 3) return _valueError;
    final data = _BatchStatistics._arrayNumbers(args[0], ctx);
    if (data is! List<double>) return data;
    if (data.isEmpty) return _numberError;
    ctx.budget?.spendRange(data.length);
    data.sort();
    final precision = args.elementAtOrNull(2);
    final parameters = [
      evaluateArrayOperand(args[1], ctx),
      if (precision == null ||
          precision is LiteralNode && precision.value == null)
        3
      else
        evaluateArrayOperand(precision, ctx),
    ];
    final unsupported = FormulaErrorValue.unsupportedIn(parameters);
    if (unsupported != null) return unsupported;
    return _BatchFinance._mapScalars(parameters, ctx, (values) {
      final target = values[0];
      final digits = values[1].truncateToDouble();
      if (digits < 1) return _numberError;
      if (target < data.first || target > data.last) return _notAvailable;
      if (data.length == 1) return inclusive ? 1 : 0.5;
      final upper = _BatchStatistics._rankBoundary(
        data,
        target,
        inclusive: false,
      );
      var rank = upper.toDouble();
      if (data[upper] != target) {
        final lower = data[upper - 1];
        final higher = data[upper];
        final width = higher - lower;
        final fraction = width.isFinite
            ? (target - lower) / width
            : (target / 2 - lower / 2) / (higher / 2 - lower / 2);
        rank = upper - 1 + fraction;
      }
      final result = inclusive
          ? rank / (data.length - 1)
          : (rank + 1) / (data.length + 1);
      if (digits >= 16) return result;
      final scale = math.pow(10, digits);
      // Protect exact decimal boundaries such as 0.29 * 100 against a one
      // unit rounding error before dropping the extra decimal digits.
      final scaled = double.parse((result * scale).toStringAsPrecision(16));
      return scaled.floor() / scale;
    });
  }

  static Object? _aggregate(List<FormulaNode> args, FormulaContext ctx) {
    if (args.length < 3 || args.length > 255) return _valueError;
    final function = _BatchStatistics._number(args[0].eval(ctx));
    if (function is! double) return function;
    final options = _BatchStatistics._number(args[1].eval(ctx));
    if (options is! double) return options;
    final operation = function.truncate();
    final flags = options.truncate();
    if (operation < 1 || operation > 19 || flags < 0 || flags > 7) {
      return _valueError;
    }
    final arrayForm = operation >= 14;
    if (arrayForm && args.length != 4) return _valueError;
    final values = <Object?>[];
    for (final input in arrayForm ? args.take(3).skip(2) : args.skip(2)) {
      final error = _aggregateInput(
        input,
        flags,
        ctx,
        values,
        allowArrays: arrayForm,
      );
      if (error != null) return error;
    }
    if (operation == 3) return values.where((value) => value != null).length;
    final numbers = values.whereType<num>().map((n) => n.toDouble()).toList();
    if (operation == 2) return numbers.length;
    final error = values.whereType<FormulaErrorValue>().firstOrNull;
    if (error != null) return error;
    if (arrayForm) {
      if (numbers.isEmpty) return _numberError;
      numbers.sort();
      return _BatchStatistics._mapParameter(args[3], ctx, (k) {
        if (operation == 14 || operation == 15) {
          if (k < 1 || k > numbers.length) return _numberError;
          return numbers[operation == 14
              ? numbers.length - k.ceil()
              : k.floor() - 1];
        }
        final quartile = operation == 17 || operation == 19;
        final fraction = quartile ? k.truncateToDouble() / 4 : k;
        return _BatchStatistics._percentile(
          numbers,
          fraction,
          inclusive: operation <= 17,
        );
      });
    }
    if (numbers.isEmpty) {
      return switch (operation) {
        4 || 5 || 6 || 9 => 0,
        13 => _notAvailable,
        _ => _divisionError,
      };
    }
    return switch (operation) {
      1 => numbers.reduce((a, b) => a + b) / numbers.length,
      4 => numbers.reduce(math.max),
      5 => numbers.reduce(math.min),
      6 => numbers.reduce((a, b) => a * b),
      7 || 8 => FormulaFunctions._statistic(
        operation == 7 ? 'STDEV' : 'STDEVP',
        numbers,
      ),
      9 => numbers.reduce((a, b) => a + b),
      10 || 11 => FormulaFunctions._statistic(
        operation == 10 ? 'VAR' : 'VARP',
        numbers,
      ),
      12 => FormulaFunctions._statistic('MEDIAN', numbers),
      _ => FormulaFunctions._mode([LiteralNode(null)], [numbers], ctx),
    };
  }

  static FormulaErrorValue? _aggregateInput(
    FormulaNode input,
    int options,
    FormulaContext ctx,
    List<Object?> values, {
    required bool allowArrays,
  }) {
    final ignoreHidden = options.isOdd;
    final ignoreErrors = options & 2 != 0;
    final ignoreNested = options < 4;

    FormulaErrorValue? add(Object? value) {
      if (value is FormulaErrorValue && value.isUnsupported) return value;
      if (!ignoreErrors || value is! FormulaErrorValue) values.add(value);
      return null;
    }

    final target = _BatchConversion._reference(input, ctx);
    if (target is ({SmlRange range, SmlWorksheet sheet})) {
      final (range: range, sheet: sheet) = target;
      final cells = range.isSingleCell
          ? [range.start]
          : ctx.storedCellsInRowOrder(sheet, range);
      final filters = [?sheet.autoFilter, ...sheet.importedTableFilters];
      for (final ref in cells) {
        if (ignoreHidden) {
          if (sheet.isRowHidden(ref.row)) continue;
          var filtered = false;
          var unknown = false;
          for (final filter in filters) {
            final excluded = filter.isRowExcludedFromSubtotal(sheet, ref.row);
            filtered |= excluded == true;
            unknown |= excluded == null;
          }
          if (filtered) continue;
          if (unknown) {
            return const FormulaErrorValue('#VALUE!', isUnsupported: true);
          }
        }
        if (ignoreNested &&
            _isNestedAggregate(sheet.cellOrNull(ref)?.formula)) {
          continue;
        }
        final error = add(ctx.valueOf(ref, onSheet: sheet));
        if (error != null) return error;
      }
      return null;
    }
    if (target is FormulaErrorValue) return add(target);
    final data = allowArrays
        ? evaluateArrayOperand(input, ctx)
        : input.eval(ctx);
    if (!allowArrays && data is! FormulaErrorValue) return _valueError;
    final items = flattenValues(data);
    ctx.budget?.spendRange(items.length);
    for (final value in items) {
      final error = add(value);
      if (error != null) return error;
    }
    return null;
  }

  static bool _isNestedAggregate(String? formula) {
    if (FormulaFunctions._containsSubtotal(formula)) return true;
    if (formula == null || !formula.toUpperCase().contains('AGGREGATE')) {
      return false;
    }
    final tokens = FormulaLexer(formula).tokenize();
    return tokens.indexed.any((entry) {
      final (index, token) = entry;
      return token.kind == FormulaTokenKind.name &&
          FormulaFunctions.stripFutureFunctionPrefix(
                token.lexeme.toUpperCase(),
              ) ==
              'AGGREGATE' &&
          tokens[index + 1].kind == FormulaTokenKind.lparen;
    });
  }
}
