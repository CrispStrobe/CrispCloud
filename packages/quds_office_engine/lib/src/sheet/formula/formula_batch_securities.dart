part of 'formula_functions.dart';

/// Treasury bills, discounted securities, and accounting depreciation.
abstract final class _BatchSecurities {
  static const functions = {
    'DOLLARDE',
    'DOLLARFR',
    'TBILLPRICE',
    'TBILLYIELD',
    'TBILLEQ',
    'DISC',
    'INTRATE',
    'RECEIVED',
    'PRICEDISC',
    'YIELDDISC',
    'VDB',
    'AMORLINC',
  };

  static const _numError = FormulaErrorValue('#NUM!');
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _divisionError = FormulaErrorValue('#DIV/0!');

  static Object call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final (min, max) = switch (name) {
      'DOLLARDE' || 'DOLLARFR' => (2, 2),
      'TBILLPRICE' || 'TBILLYIELD' || 'TBILLEQ' => (3, 3),
      'VDB' => (5, 7),
      'AMORLINC' => (6, 7),
      _ => (4, 5),
    };
    if (args.length < min || args.length > max) return _valueError;
    if (args.any((arg) => arg is WholeAxisRangeNode)) {
      return ctx.error('#VALUE!', unsupported: true);
    }
    final values = [
      for (final (index, arg) in args.indexed)
        if (name == 'VDB' &&
            index == 5 &&
            arg is LiteralNode &&
            arg.value == null)
          2.0
        else
          evaluateArrayOperand(arg, ctx),
    ];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return unsupported;

    final use1904 = ctx.workbook.uses1904Dates;
    final locale = ctx.workbook.formulaLocale ?? Intl.getCurrentLocale();
    final dates = switch (name) {
      'DOLLARDE' || 'DOLLARFR' || 'VDB' => const <int>{},
      'AMORLINC' => const {1, 2},
      _ => const {0, 1},
    };
    return _BatchFinance._mapScalars(
      values,
      ctx,
      (n) => switch (name) {
        'DOLLARDE' || 'DOLLARFR' => _fractionalDollars(
          n[0],
          n[1],
          decode: name == 'DOLLARDE',
        ),
        'TBILLPRICE' || 'TBILLYIELD' || 'TBILLEQ' => _treasuryBill(
          name,
          n[0].toInt(),
          n[1].toInt(),
          n[2],
          use1904,
        ),
        'VDB' => _vdb(n, ctx),
        'AMORLINC' => _amorLinc(n, use1904),
        _ => _security(name, n, use1904),
      },
      normalize: (value, index) {
        if (dates.contains(index)) {
          return _BatchCalendar._dayNumber(value, locale, use1904);
        }
        if (name == 'VDB' && index == 6) {
          final flag = FormulaFunctions._logicalScalar(value);
          return flag == null ? _valueError : (flag ? 1 : 0);
        }
        return value;
      },
    );
  }

  static Object _fractionalDollars(
    double quoted,
    double rawFraction, {
    required bool decode,
  }) {
    if (rawFraction < 0) return _numError;
    final fraction = rawFraction.truncateToDouble();
    if (fraction == 0) return _divisionError;
    final integral = quoted.truncateToDouble();
    if (integral == quoted) return quoted;

    // The width is the least decimal power at least as large as the
    // denominator. Form its ratio in two steps to avoid overflowing at 1e309.
    final exponent = (math.log(fraction) / math.ln10).floor();
    final base = math.pow(10, exponent).toDouble();
    final normalized = base / fraction;
    final widthPerUnit = base < fraction ? 10 * normalized : normalized;
    final fractional = quoted - integral;
    return integral +
        (decode ? fractional * widthPerUnit : fractional / widthPerUnit);
  }

  static Object _treasuryBill(
    String name,
    int settlement,
    int maturity,
    double rateOrPrice,
    bool use1904,
  ) {
    if (maturity <= settlement || rateOrPrice <= 0) return _numError;

    final start = _BatchCalendar._calendarDate(settlement, use1904);
    final end = _BatchCalendar._calendarDate(maturity, use1904);
    if (end.year >= start.year + 1) {
      final anniversary = (
        year: start.year + 1,
        month: start.month,
        day: math.min(
          start.day,
          DateTime.utc(start.year + 1, start.month + 1, 0).day,
        ),
      );
      if (end.year > anniversary.year ||
          end.month > anniversary.month ||
          (end.month == anniversary.month && end.day > anniversary.day)) {
        return _numError;
      }
    }

    final days = maturity - settlement;
    if (name == 'TBILLYIELD') {
      return (100 - rateOrPrice) / rateOrPrice * (360 / days);
    }

    final discount = rateOrPrice * (days / 360);
    final price = 1 - discount;
    if (price <= 0) return _numError;
    if (name == 'TBILLPRICE') return 100 * price;
    if (days <= 182) return rateOrPrice * (365 / 360) / price;

    // For bills beyond half a year, solve the two-period yield equation.
    // Rationalizing its positive root avoids subtracting nearly equal terms.
    final term = days / (days == 366 ? 366 : 365);
    final gain = discount / price;
    final denominator = term + math.sqrt(term * term + (2 * term - 1) * gain);
    return 2 * gain / denominator;
  }

  static Object _security(String name, List<double> n, bool use1904) {
    final settlement = n[0].toInt();
    final maturity = n[1].toInt();
    final first = n[2];
    final second = n[3];
    final basis = (n.elementAtOrNull(4) ?? 0).truncateToDouble();
    if (settlement >= maturity ||
        first <= 0 ||
        second <= 0 ||
        basis < 0 ||
        basis > 4) {
      return _numError;
    }

    final time = _BatchCalendar._yearFraction(
      settlement,
      maturity,
      basis,
      use1904,
    );
    if (time is! num) return time;
    final years = time.toDouble();
    return switch (name) {
      'DISC' => (second - first) / second / years,
      'INTRATE' || 'YIELDDISC' => (second - first) / first / years,
      'RECEIVED' =>
        second * years >= 1 ? _numError : first / (1 - second * years),
      'PRICEDISC' => second * (1 - first * years),
      _ => throw StateError('Unknown discounted security function: $name'),
    };
  }

  static Object _vdb(List<double> n, FormulaContext ctx) {
    final [cost, salvage, life, start, end] = n.take(5).toList();
    final factor = n.elementAtOrNull(5) ?? 2;
    final noSwitch = (n.elementAtOrNull(6) ?? 0) != 0;
    if (cost < 0 ||
        salvage < 0 ||
        life <= 0 ||
        start < 0 ||
        end < start ||
        end > life ||
        factor < 0) {
      return _numError;
    }
    if (start == end || cost == salvage) return 0;
    if (salvage > cost) {
      if (noSwitch || start >= 1) return 0;
      return (cost - salvage) * math.min(1.0, end - start);
    }

    final rate = factor / life;
    if (rate == 0) {
      return noSwitch ? 0 : (cost - salvage) * ((end - start) / life);
    }
    if (noSwitch) {
      return _vdbDeclining(cost, salvage, start, end, math.min(1.0, rate));
    }

    // Excel applies a fractional opening period before the whole periods.
    // The remaining schedule has both its book value and its origin shifted.
    final whole = start.floorToDouble();
    final fractional = start - whole;
    final shortLife = life < 1;
    final openingDepreciation = _vdbWithSwitch(
      cost,
      salvage,
      life,
      0,
      fractional,
      rate,
      shortLife,
      ctx,
    );
    return _vdbWithSwitch(
      cost - openingDepreciation,
      salvage,
      life - fractional,
      whole,
      end - fractional,
      rate,
      shortLife,
      ctx,
    );
  }

  static double _vdbWithSwitch(
    double remaining,
    double salvage,
    double life,
    double start,
    double end,
    double rate,
    bool shortLife,
    FormulaContext ctx,
  ) {
    var depreciation = 0.0;
    for (var period = 0; period < end && remaining > salvage; period++) {
      ctx.budget?.spendEvaluation();
      final balance = remaining - salvage;
      final uncapped = remaining * rate;
      final declining = math.min(balance, uncapped);
      final lifeLeft = life - period;
      final straightLine = balance / lifeLeft;
      // A capped declining charge in the final partial period stays prorated.
      // Assets with an original life shorter than one period can switch there.
      final cappedFinalPeriod =
          !shortLife && lifeLeft < 1 && uncapped > balance;
      if (straightLine > declining && !cappedFinalPeriod) {
        return depreciation + straightLine * (end - math.max(start, period));
      }
      if (period >= start) {
        depreciation += declining * math.min(1.0, end - period);
      }
      remaining -= declining;
    }
    return depreciation;
  }

  static double _vdbDeclining(
    double cost,
    double salvage,
    double start,
    double end,
    double rate,
  ) {
    if (rate == 1) {
      return (cost - salvage) * (math.min(end, 1) - math.min(start, 1));
    }
    final decay = _BatchFinance._log1p(-rate);
    final first = start.floorToDouble();
    final last = end.floorToDouble();
    final startBalance = math.max(salvage, cost * math.exp(decay * first));
    final endBalance = math.max(salvage, cost * math.exp(decay * last));
    final startCharge = math.min(startBalance - salvage, startBalance * rate);
    final endCharge = math.min(endBalance - salvage, endBalance * rate);
    // Whole periods form a geometric series before the salvage floor.
    final whole = math.min(
      startBalance - salvage,
      -startBalance * _BatchFinance._expm1(decay * (last - first)),
    );
    return whole - startCharge * (start - first) + endCharge * (end - last);
  }

  static Object _amorLinc(List<double> n, bool use1904) {
    final cost = n[0];
    final purchase = n[1].toInt();
    final endOfFirstPeriod = n[2].toInt();
    final salvage = n[3];
    final period = n[4].truncateToDouble();
    final rate = n[5];
    final basis = (n.elementAtOrNull(6) ?? 0).truncateToDouble();
    if (cost < 0 ||
        salvage < 0 ||
        salvage > cost ||
        purchase > endOfFirstPeriod ||
        n[4] < 0 ||
        rate <= 0 ||
        basis == 2 ||
        basis < 0 ||
        basis > 4) {
      return _numError;
    }
    final depreciable = cost - salvage;
    final full = cost * rate;
    if (depreciable == 0 || full == 0) return 0;
    final fraction = switch (basis) {
      1 =>
        (endOfFirstPeriod - purchase) / _daysInPurchaseYear(purchase, use1904),
      _ => _BatchCalendar._yearFraction(
        purchase,
        endOfFirstPeriod,
        basis,
        use1904,
      ),
    };
    if (fraction is! num) return fraction;
    final initial = math.min(
      depreciable,
      full * (fraction == 0 ? 1 : fraction),
    );
    if (period == 0) return initial;
    final remaining = depreciable - initial - full * (period - 1);
    return math.max(0, math.min(full, remaining));
  }

  static int _daysInPurchaseYear(int serial, bool use1904) {
    final year = _BatchCalendar._calendarDate(serial, use1904).year;
    if (!use1904 && year == 1900) return 366;
    return DateTime.utc(
      year + 1,
      1,
      1,
    ).difference(DateTime.utc(year, 1, 1)).inDays;
  }
}
