part of 'formula_functions.dart';

abstract final class _BatchFinance {
  static const functions = {
    'XIRR',
    'XNPV',
    'RATE',
    'NPER',
    'IPMT',
    'PPMT',
    'CUMIPMT',
    'CUMPRINC',
    'SLN',
    'SYD',
    'DB',
    'DDB',
  };

  static const _numError = FormulaErrorValue('#NUM!');
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _divisionError = FormulaErrorValue('#DIV/0!');
  static const _notAvailable = FormulaErrorValue('#N/A');

  static Object call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final (min, max) = switch (name) {
      'XIRR' => (2, 3),
      'XNPV' || 'SLN' => (3, 3),
      'RATE' => (3, 6),
      'NPER' => (3, 5),
      'IPMT' || 'PPMT' => (4, 6),
      'SYD' => (4, 4),
      'DB' || 'DDB' => (4, 5),
      'CUMIPMT' || 'CUMPRINC' => (6, 6),
      _ => throw StateError('Unknown finance function'),
    };
    if (args.length < min || args.length > max) return _valueError;
    if (args.any((arg) => arg is WholeAxisRangeNode)) {
      return ctx.error('#VALUE!', unsupported: true);
    }
    final values = [
      for (final (index, arg) in args.indexed)
        if (arg case LiteralNode(value: null))
          _default(name, index)
        else
          evaluateArrayOperand(arg, ctx),
    ];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return unsupported;

    if (name == 'XIRR' || name == 'XNPV') {
      final useIrr = name == 'XIRR';
      final schedule = _schedule(
        values[useIrr ? 0 : 1],
        values[useIrr ? 1 : 2],
        ctx,
        allowTextDates: useIrr,
      );
      if (schedule is! List<({double flow, double years})>) return schedule;
      final rate = useIrr ? (values.length == 3 ? values[2] : 0.1) : values[0];
      if (!useIrr &&
          rate is FormulaSpill &&
          (rate.rows.length != 1 || rate.rows.single.length != 1)) {
        return _valueError;
      }
      final input = !useIrr && rate is FormulaSpill
          ? rate.rows.single.single
          : rate;
      return _mapScalars([input], ctx, (numbers) {
        final rate = numbers.single;
        return useIrr ? _xirr(schedule, rate, ctx) : _xnpv(schedule, rate);
      });
    }
    return _mapScalars(
      values,
      ctx,
      (numbers) => _calculate(name, numbers, ctx),
    );
  }

  static bool maySpill(String name, List<FormulaNode> args) {
    if (!functions.contains(name) || name == 'XNPV') return false;
    return args.indexed.any((arg) {
      final (index, node) = arg;
      if (name == 'XIRR' && index != 2) {
        return false;
      }
      return node is RangeNode ||
          node is NamedRangeNode ||
          FormulaFunctions.maySpill(node);
    });
  }

  static double _default(String name, int index) => switch ((name, index)) {
    ('XIRR', 2) || ('RATE', 5) => 0.1,
    ('DB', 4) => 12,
    ('DDB', 4) => 2,
    _ => 0,
  };

  static Object _mapScalars(
    List<Object?> values,
    FormulaContext ctx,
    Object Function(List<double>) calculate, {
    bool rejectBooleans = false,
    Object? Function(Object? value, int index)? normalize,
  }) {
    Object apply(Iterable<Object?> arguments) {
      final numbers = <double>[];
      for (final (index, rawValue) in arguments.indexed) {
        if (rawValue is FormulaErrorValue) return rawValue;
        final value = normalize == null ? rawValue : normalize(rawValue, index);
        if (value is FormulaErrorValue) return value;
        if (rejectBooleans && value is bool) return _valueError;
        final number = value == null ? 0.0 : asFormulaNumber(value);
        if (number == null) return _valueError;
        if (!number.isFinite) return _numError;
        numbers.add(number);
      }
      return ctx.finiteScalar(calculate(numbers))!;
    }

    final spills = values.whereType<FormulaSpill>();
    if (spills.isEmpty) return apply(values);
    var height = 1;
    var width = 1;
    for (final spill in spills) {
      height = math.max(height, spill.rows.length);
      width = math.max(width, spill.rows.first.length);
    }
    Object? at(Object? value, int row, int column) {
      if (value is! FormulaSpill) return value;
      final rows = value.rows;
      final r = rows.length == 1 ? 0 : row;
      final c = rows.first.length == 1 ? 0 : column;
      return r < rows.length && c < rows[r].length ? rows[r][c] : _notAvailable;
    }

    return _BatchArrays._grid(
      ctx,
      height,
      width,
      (row, column) => apply(values.map((value) => at(value, row, column))),
    );
  }

  static Object _schedule(
    Object? flows,
    Object? dates,
    FormulaContext ctx, {
    required bool allowTextDates,
  }) {
    final cash = flattenValues(flows);
    final days = flattenValues(dates);
    final error =
        cash.whereType<FormulaErrorValue>().firstOrNull ??
        days.whereType<FormulaErrorValue>().firstOrNull;
    if (error != null) return error;
    if (cash.length != days.length || cash.isEmpty) return _numError;

    final use1904 = ctx.workbook.uses1904Dates;
    final locale = ctx.workbook.formulaLocale ?? Intl.getCurrentLocale();
    final lastDay = use1904 ? 2957003 : 2958465;
    final schedule = <({double flow, double years})>[];
    var hasPositive = false;
    var hasNegative = false;
    int? firstDay;
    for (var i = 0; i < cash.length; i++) {
      final flow = cash[i];
      if (flow is! num && (!allowTextDates || flow != null)) return _valueError;
      final amount = (flow as num?)?.toDouble() ?? 0;
      final date = days[i];
      final serial = switch (date) {
        num() => date.toDouble(),
        DateTime() => FormulaFunctions._dateSerial(date, use1904),
        String() when allowTextDates => FormulaFunctions._datedifSerial(
          date,
          use1904,
          locale,
        ),
        _ => null,
      };
      if (serial == null || !serial.isFinite) return _valueError;
      if (serial < 0 || serial >= lastDay + 1) return _numError;
      final day = serial.toInt();
      firstDay ??= day;
      if (day < firstDay) return _numError;
      hasPositive |= amount > 0;
      hasNegative |= amount < 0;
      schedule.add((flow: amount, years: (day - firstDay) / 365));
    }
    return !allowTextDates || hasPositive && hasNegative ? schedule : _numError;
  }

  static Object _xnpv(
    List<({double flow, double years})> schedule,
    double rate,
  ) {
    if (rate <= 0) return _numError;
    final logGrowth = _log1p(rate);
    var value = 0.0;
    for (final flow in schedule) {
      value += flow.flow * math.exp(-flow.years * logGrowth);
    }
    return value;
  }

  static Object _xirr(
    List<({double flow, double years})> schedule,
    double guess,
    FormulaContext ctx,
  ) {
    var scale = 0.0;
    var earliest = double.infinity;
    var latest = 0.0;
    for (final entry in schedule) {
      if (entry.flow == 0) continue;
      scale = math.max(scale, entry.flow.abs());
      earliest = math.min(earliest, entry.years);
      latest = math.max(latest, entry.years);
    }
    return _solveRate(guess, 100, (logGrowth) {
      ctx.budget?.spendRange(schedule.length);
      // Shifting all dates by the same amount does not move the root.
      // Anchor the largest weight at one even for very negative rates.
      final anchor = logGrowth >= 0 ? earliest : latest;
      var total = 0.0;
      var slope = 0.0;
      for (final entry in schedule) {
        if (entry.flow == 0) continue;
        final offset = anchor - entry.years;
        final weighted = entry.flow / scale * math.exp(offset * logGrowth);
        total += weighted;
        slope += offset * weighted;
      }
      return (total, slope);
    });
  }

  static Object _calculate(String name, List<double> n, FormulaContext ctx) {
    double optional(int index) =>
        n.elementAtOrNull(index) ?? _default(name, index);

    return switch (name) {
      'RATE' => _rate(
        n[0],
        n[1],
        n[2],
        optional(3),
        optional(4),
        optional(5),
        ctx,
      ),
      'NPER' => _nper(n[0], n[1], n[2], optional(3), optional(4)),
      'IPMT' || 'PPMT' => _periodPayment(
        n[0],
        n[1],
        n[2],
        n[3],
        optional(4),
        optional(5),
        interest: name == 'IPMT',
      ),
      'CUMIPMT' || 'CUMPRINC' => _cumulativePayments(
        n[0],
        n[1],
        n[2],
        n[3],
        n[4],
        n[5],
        interest: name == 'CUMIPMT',
      ),
      'SLN' => n[2] == 0 ? _divisionError : (n[0] - n[1]) / n[2],
      'SYD' => _syd(n[0], n[1], n[2], n[3]),
      'DB' => _db(n[0], n[1], n[2], n[3], optional(4)),
      'DDB' => _ddb(n[0], n[1], n[2], n[3], optional(4)),
      _ => throw StateError('Unknown finance function'),
    };
  }

  static double _log1p(double x) {
    final point = 1 + x;
    if (point == 1) return x;
    if (x.abs() >= 0.5) return math.log(point);
    return math.log(point) * (x / (point - 1));
  }

  static double _expm1(double x) {
    if (x.abs() >= 0.5) return math.exp(x) - 1;
    final limit = math.exp(x);
    if (limit == 1) return x;
    return (limit - 1) * (x / math.log(limit));
  }

  static Object _solveRate(
    double guess,
    int iterations,
    (double, double) Function(double) equation,
  ) {
    if (guess <= -1) return _numError;
    var point = _log1p(guess);
    double? positive;
    double? negative;
    for (var iteration = 0; iteration < iterations; iteration++) {
      final (value, slope) = equation(point);
      if (value == 0) return _expm1(point);
      if (!value.isFinite || !slope.isFinite) return _numError;
      if (value > 0) {
        positive = point;
      } else {
        negative = point;
      }
      final step = slope == 0 ? double.nan : value / slope;
      if (step.abs() <= 2e-14 * math.max(1.0, point.abs())) {
        return _expm1(point - step);
      }
      // Stay inside a sign-changing interval once a step has crossed a root.
      // This also keeps steep loan equations from bouncing past the root.
      var next = point - step.clamp(-4.0, 4.0);
      if (positive != null && negative != null) {
        final low = math.min(positive, negative);
        final high = math.max(positive, negative);
        if (step.isNaN || next <= low || next >= high) next = (low + high) / 2;
      } else if (step.isNaN) {
        return _numError;
      }
      next = next.clamp(-36.0, 709.0);
      if (next == point) return _numError;
      point = next;
    }
    return _numError;
  }

  static Object _rate(
    double periods,
    double payment,
    double pv,
    double fv,
    double type,
    double guess,
    FormulaContext ctx,
  ) {
    if (periods <= 0 || guess <= -1) return _numError;
    if (payment == 0) {
      if (pv == 0 || fv == 0 || pv.sign == fv.sign) return _numError;
      final point = (math.log(fv.abs()) - math.log(pv.abs())) / periods;
      return _expm1(point);
    }
    final scale = math.max(payment.abs(), math.max(pv.abs(), fv.abs()));
    final p = payment / scale;
    final start = pv / scale;
    final end = fv / scale;
    if (p > 0 && start >= 0 && end >= 0 || p < 0 && start <= 0 && end <= 0) {
      return _numError;
    }

    double residual(double point) {
      final due = type == 0 ? 1.0 : math.exp(point);
      final rate = _expm1(point);
      if (point >= 0) {
        final discount = math.exp(-periods * point);
        return start +
            p * _annuity(rate, -point, periods) * due +
            end * discount;
      }
      final growth = math.exp(periods * point);
      return start * growth + p * _annuity(rate, point, periods) * due + end;
    }

    return _solveRate(guess, 20, (point) {
      ctx.budget?.spendEvaluation();
      final h = 1e-6 * math.max(1.0, point.abs());
      return (
        residual(point),
        (residual(point + h) - residual(point - h)) / (2 * h),
      );
    });
  }

  static Object _nper(
    double rate,
    double payment,
    double pv,
    double fv,
    double type,
  ) {
    if (rate <= -1) return _numError;
    if (rate == 0) {
      return payment == 0 ? _divisionError : -(pv + fv) / payment;
    }
    final adjustedPayment = type == 0 ? payment : payment * (1 + rate);
    final divisor = adjustedPayment + pv * rate;
    if (divisor == 0) return _numError;
    final change = -rate * (pv + fv) / divisor;
    if (change <= -1) return _numError;
    return _log1p(change) / _log1p(rate);
  }

  /// Positive accumulation or discount annuity factor, chosen by log sign.
  static double _annuity(double rate, double logGrowth, double periods) {
    if (rate == 0) return periods;
    final difference = _expm1(logGrowth * periods);
    return difference.abs() / rate.abs();
  }

  static double _payment(
    double rate,
    double logGrowth,
    double periods,
    double pv,
    double fv,
    bool due,
  ) {
    if (rate == 0) return -(pv + fv) / periods;
    final discount = rate > 0;
    final factor = _annuity(rate, discount ? -logGrowth : logGrowth, periods);
    final dueFactor = due ? 1 + rate : 1.0;
    final balance = discount
        ? pv + fv * math.exp(-periods * logGrowth)
        : pv * math.exp(periods * logGrowth) + fv;
    return -balance / (factor * dueFactor);
  }

  static Object _periodPayment(
    double rate,
    double period,
    double periods,
    double pv,
    double fv,
    double type, {
    required bool interest,
  }) {
    if (period < 1 || period > periods || rate <= -1) return _numError;
    final due = type != 0;
    final logGrowth = _log1p(rate);
    final payment = _payment(rate, logGrowth, periods, pv, fv, due);
    if (rate == 0 || due && period == 1) return interest ? 0 : payment;
    final exponent = period - (due ? 2 : 1);
    final discount = rate > 0;
    final principal =
        -(pv + fv) *
        math.exp((discount ? exponent - periods : exponent) * logGrowth) /
        _annuity(rate, discount ? -logGrowth : logGrowth, periods);
    return interest ? payment - principal : principal;
  }

  static Object _cumulativePayments(
    double rate,
    double periods,
    double pv,
    double rawStart,
    double rawEnd,
    double type, {
    required bool interest,
  }) {
    if (rate <= 0 || periods <= 0 || pv <= 0 || type != 0 && type != 1) {
      return _numError;
    }
    final start = rawStart.truncateToDouble();
    final end = rawEnd.truncateToDouble();
    if (start < 1 || end < start || end > periods) return _numError;
    final due = type == 1;
    final logGrowth = _log1p(rate);
    final payment = _payment(rate, logGrowth, periods, pv, 0, due);
    final firstUpfront = due && start == 1;
    final remaining = end - start + (firstUpfront ? 0 : 1);
    if (remaining == 0) return interest ? 0 : payment;

    // Sum the geometric series of principal portions in constant time.
    final relativeAnnuity =
        _annuity(rate, -logGrowth, remaining) /
        _annuity(rate, -logGrowth, periods);
    final principal =
        (firstUpfront ? payment : 0) -
        pv * relativeAnnuity * math.exp((end - type - periods) * logGrowth);
    return interest ? payment * (end - start + 1) - principal : principal;
  }

  static Object _syd(double cost, double salvage, double life, double period) {
    if (life <= 0 || period <= 0 || period > life) return _numError;
    return (cost - salvage) / life * (2 * ((life - period + 1) / (life + 1)));
  }

  static Object _db(
    double cost,
    double salvage,
    double life,
    double rawPeriod,
    double rawMonth,
  ) {
    final period = rawPeriod.truncateToDouble();
    final month = rawMonth.truncateToDouble();
    if (cost < 0 ||
        salvage < 0 ||
        life <= 0 ||
        period < 1 ||
        month < 1 ||
        month > 12 ||
        period > life + (month < 12 ? 1 : 0)) {
      return _numError;
    }
    if (cost == 0) return 0;
    final rawRate = 1 - math.pow(salvage / cost, 1 / life);
    final rate = (rawRate * 1000).roundToDouble() / 1000;
    final initial = cost * (rate * (month / 12));
    if (period == 1) return initial;
    final bookValue = (cost - initial) * math.pow(1 - rate, period - 2);
    return bookValue * rate * (period > life ? (12 - month) / 12 : 1);
  }

  static Object _ddb(
    double cost,
    double salvage,
    double life,
    double period,
    double factor,
  ) {
    if (cost < 0 ||
        salvage < 0 ||
        life <= 0 ||
        period <= 0 ||
        period > life ||
        factor <= 0) {
      return _numError;
    }
    final rate = math.min(factor / life, 1.0);
    final bookValue = cost * math.pow(1 - rate, math.max(0, period - 1));
    return math.max(0, math.min(bookValue * rate, bookValue - salvage));
  }
}
