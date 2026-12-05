part of 'formula_functions.dart';

/// Regular coupon bonds and securities that pay interest at maturity.
abstract final class _BatchBonds {
  static const _couponFunctions = {
    'COUPDAYBS',
    'COUPDAYS',
    'COUPDAYSNC',
    'COUPNCD',
    'COUPNUM',
    'COUPPCD',
  };

  static const functions = {
    ..._couponFunctions,
    'PRICE',
    'YIELD',
    'DURATION',
    'MDURATION',
    'ACCRINTM',
    'PRICEMAT',
  };

  static const _numError = FormulaErrorValue('#NUM!');
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _divisionError = FormulaErrorValue('#DIV/0!');

  static Object call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final (min, max) = switch (name) {
      'ACCRINTM' => (3, 5),
      'PRICE' || 'YIELD' => (6, 7),
      'DURATION' || 'MDURATION' || 'PRICEMAT' => (5, 6),
      _ => (3, 4),
    };
    if (args.length < min || args.length > max) return _valueError;
    if (args.any((arg) => arg is WholeAxisRangeNode)) {
      return ctx.error('#VALUE!', unsupported: true);
    }
    final values = [
      for (final (index, arg) in args.indexed)
        if (name == 'ACCRINTM' &&
            index == 3 &&
            arg is LiteralNode &&
            arg.value == null)
          1000.0
        else
          evaluateArrayOperand(arg, ctx),
    ];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return unsupported;

    final use1904 = ctx.workbook.uses1904Dates;
    final locale = ctx.workbook.formulaLocale ?? Intl.getCurrentLocale();
    return _BatchFinance._mapScalars(
      values,
      ctx,
      (n) => _calculate(name, n, max - 1, use1904, ctx),
      normalize: (value, index) {
        if (index < 2 || (name == 'PRICEMAT' && index == 2)) {
          return _BatchCalendar._dayNumber(value, locale, use1904);
        }
        return value;
      },
    );
  }

  static Object _calculate(
    String name,
    List<double> n,
    int basisIndex,
    bool use1904,
    FormulaContext ctx,
  ) {
    final first = n[0].toInt();
    final last = n[1].toInt();
    final basis = (n.elementAtOrNull(basisIndex) ?? 0).truncateToDouble();
    if (first >= last || basis < 0 || basis > 4) return _numError;
    final convention = basis.toInt();
    if (name == 'ACCRINTM') {
      final par = n.elementAtOrNull(3) ?? 1000.0;
      if (n[2] <= 0 || par <= 0) return _numError;
      final fraction = _BatchCalendar._yearFraction(
        first,
        last,
        basis,
        use1904,
      );
      return (fraction as num) * par * n[2];
    }
    if (name == 'PRICEMAT') {
      return _priceAtMaturity(first, last, n, convention, use1904);
    }

    final rawFrequency = n[basisIndex - 1].truncateToDouble();
    if (rawFrequency != 1 && rawFrequency != 2 && rawFrequency != 4) {
      return _numError;
    }
    final frequency = rawFrequency.toInt();
    final (previous, next, count) = _couponDates(
      first,
      last,
      frequency,
      use1904,
    );
    final elapsed = _basisDays(previous, first, convention, use1904);
    final period = switch (convention) {
      1 => (next - previous).toDouble(),
      3 => 365 / frequency,
      _ => 360 / frequency,
    };
    if (_couponFunctions.contains(name)) {
      return switch (name) {
        'COUPDAYBS' => elapsed,
        'COUPDAYS' => period,
        'COUPDAYSNC' =>
          convention == 0
              ? _usCouponPeriod(previous, next, use1904) - elapsed
              : _basisDays(first, next, convention, use1904),
        'COUPNCD' => next,
        'COUPNUM' => count,
        _ => previous,
      };
    }

    final rate = n[2];
    final yieldOrPrice = n[3];
    if (rate < 0 || yieldOrPrice < 0) return _numError;
    final remaining = (period - elapsed) / period;
    if (name == 'DURATION' || name == 'MDURATION') {
      final duration = _duration(
        rate / frequency,
        yieldOrPrice / frequency,
        frequency,
        count,
        remaining,
        ctx,
      );
      return name == 'MDURATION'
          ? duration / (1 + yieldOrPrice / frequency)
          : duration;
    }
    final redemption = n[4];
    if (redemption <= 0) return _numError;
    final payment = (100 / frequency) * rate;
    final accrued = (elapsed / period) * payment;
    if (name == 'YIELD') {
      if (yieldOrPrice <= 0) return _numError;
      if (count == 1) {
        if (remaining == 0) return _divisionError;
        return ((redemption + payment) / (yieldOrPrice + accrued) - 1) *
            frequency /
            remaining;
      }
      return _yield(
        yieldOrPrice + accrued,
        redemption,
        payment,
        frequency,
        count,
        remaining,
        ctx,
      );
    }
    final periodicYield = yieldOrPrice / frequency;
    if (count == 1) {
      return (redemption + payment) / (1 + remaining * periodicYield) - accrued;
    }
    return _dirtyPrice(
          redemption,
          payment,
          _BatchFinance._log1p(periodicYield),
          count,
          remaining,
        ) -
        accrued;
  }

  static (int, int, int) _couponDates(
    int settlement,
    int maturity,
    int frequency,
    bool use1904,
  ) {
    final start = _BatchCalendar._calendarDate(settlement, use1904);
    final end = _BatchCalendar._calendarDate(maturity, use1904);
    final step = 12 ~/ frequency;
    final endMonth = end.year * 12 + end.month - 1;
    final startMonth = start.year * 12 + start.month - 1;
    final offset = (endMonth - startMonth) ~/ step;

    int coupon(int periodsBack) {
      final couponMonth = endMonth - periodsBack * step;
      final year = couponMonth ~/ 12;
      final month = couponMonth % 12 + 1;
      final fictitiousFebruary = !use1904 && year == 1900 && month == 2;
      final lastDay = fictitiousFebruary
          ? 29
          : DateTime.utc(year, month + 1, 0).day;
      final day = end.lastDay ? lastDay : math.min(end.day, lastDay);
      if (fictitiousFebruary && day == 29) return 60;
      return _BatchCalendar._yearDay(year, month, day, use1904);
    }

    final candidate = coupon(offset);
    return candidate <= settlement
        ? (candidate, coupon(offset - 1), offset)
        : (coupon(offset + 1), candidate, offset + 1);
  }

  static int _basisDays(int first, int last, int basis, bool use1904) =>
      switch (basis) {
        0 =>
          ((_BatchCalendar._yearFraction(first, last, 0, use1904) as num) * 360)
              .round(),
        4 => _BatchCalendar._days360(first, last, true, use1904),
        _ => last - first,
      };

  static int _usCouponPeriod(int previous, int next, bool use1904) {
    final start = _BatchCalendar._calendarDate(previous, use1904);
    final end = _BatchCalendar._calendarDate(next, use1904);
    int day(({int year, int month, int day, bool lastDay}) date) =>
        date.month == 2 && date.lastDay ? 30 : math.min(date.day, 30);
    return 360 * (end.year - start.year) +
        30 * (end.month - start.month) +
        day(end) -
        day(start);
  }

  static Object _priceAtMaturity(
    int settlement,
    int maturity,
    List<double> n,
    int basis,
    bool use1904,
  ) {
    final issue = n[2].toInt();
    final rate = n[3];
    final yieldRate = n[4];
    if (issue >= settlement || rate < 0 || yieldRate < 0) return _numError;
    final accruedDays = _basisDays(issue, settlement, basis, use1904);
    final maturityDays = _basisDays(issue, maturity, basis, use1904);
    final yearDays = switch (basis) {
      1 =>
        accruedDays /
            (_BatchCalendar._yearFraction(issue, settlement, 1, use1904)
                as num),
      3 => 365.0,
      _ => 360.0,
    };
    final accruedInterest = (accruedDays / yearDays) * rate;
    final fullInterest = (maturityDays / yearDays) * rate;
    final discount = ((maturityDays - accruedDays) / yearDays) * yieldRate;
    return 100 * ((1 + fullInterest) / (1 + discount) - accruedInterest);
  }

  static double _dirtyPrice(
    double redemption,
    double payment,
    double logGrowth,
    int count,
    double remaining,
  ) {
    if (logGrowth == 0) return redemption + count * payment;
    final lastPayment = math.exp(-logGrowth * (count - 1 + remaining));
    if (payment == 0) return redemption * lastPayment;

    // Sum a geometric progression from its largest discounted coupon so
    // negative yields never require dividing infinity by infinity.
    final step = -logGrowth.abs();
    final largest = logGrowth < 0
        ? lastPayment
        : math.exp(-logGrowth * remaining);
    final couponFactor =
        _BatchFinance._expm1(step * count) / _BatchFinance._expm1(step);
    return redemption * lastPayment + payment * largest * couponFactor;
  }

  static Object _yield(
    double target,
    double redemption,
    double payment,
    int frequency,
    int count,
    double remaining,
    FormulaContext ctx,
  ) {
    double priceAt(double point) {
      ctx.budget?.spendEvaluation();
      return _dirtyPrice(redemption, payment, point, count, remaining);
    }

    if (!target.isFinite) return _numError;
    final atZero = priceAt(0);
    if (atZero == target) return 0;
    var low = atZero < target ? -37.0 : 0.0;
    var high = 0.0;
    if (atZero < target) {
      // Below this growth factor, converting to a yield rounds to -frequency.
      if (priceAt(low) < target) return _numError;
    } else {
      high = 0.03125;
      while (priceAt(high) > target) {
        if (high >= 710) return _numError;
        low = high;
        high = math.min(710.0, high * 2);
      }
    }
    for (var i = 0; i < 96; i++) {
      final middle = (low + high) / 2;
      if (middle == low || middle == high) break;
      final price = priceAt(middle);
      if (price == target) return frequency * _BatchFinance._expm1(middle);
      if (price < target) {
        high = middle;
      } else {
        low = middle;
      }
    }
    final result = frequency * _BatchFinance._expm1((low + high) / 2);
    return result <= -frequency ? _numError : result;
  }

  static double _duration(
    double periodicCoupon,
    double periodicYield,
    int frequency,
    int count,
    double remaining,
    FormulaContext ctx,
  ) {
    if (periodicCoupon == 0) return (count - 1 + remaining) / frequency;
    final decay = 1 / (1 + periodicYield);
    // The cash flow weights share the first fractional period. Remove that
    // common factor and scale the larger cash flow to one.
    final coupon = math.min(1.0, periodicCoupon);
    final principal = periodicCoupon > 1 ? 1 / periodicCoupon : 1.0;
    var discount = 1.0;
    var discountedCoupons = 0.0;
    var weightedCoupons = 0.0;
    for (var i = 0; i < count; i++) {
      ctx.budget?.spendEvaluation();
      final presentValue = discount * coupon;
      discountedCoupons += presentValue;
      weightedCoupons += i * presentValue;
      if (i + 1 < count) discount *= decay;
      if (discount == 0) break;
    }
    final discountedPrincipal = discount * principal;
    final weighted = weightedCoupons + (count - 1) * discountedPrincipal;
    final total = discountedCoupons + discountedPrincipal;
    return (remaining + weighted / total) / frequency;
  }
}
