part of 'formula_functions.dart';

/// Date and lending functions that use the workbook's calendar and locale.
abstract final class _BatchCalendar {
  static const functions = {
    'DATEVALUE',
    'TIMEVALUE',
    'WEEKNUM',
    'ISOWEEKNUM',
    'WORKDAY',
    'WORKDAY.INTL',
    'NETWORKDAYS.INTL',
    'YEARFRAC',
    'DAYS360',
    'ISPMT',
    'EFFECT',
    'NOMINAL',
  };

  static const _invalid = FormulaErrorValue('#VALUE!');
  static const _numberError = FormulaErrorValue('#NUM!');

  static Object? call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final (minimum, maximum) = switch (name) {
      'DATEVALUE' || 'TIMEVALUE' || 'ISOWEEKNUM' => (1, 1),
      'EFFECT' || 'NOMINAL' => (2, 2),
      'ISPMT' => (4, 4),
      'WEEKNUM' => (1, 2),
      'WORKDAY.INTL' || 'NETWORKDAYS.INTL' => (2, 4),
      _ => (2, 3),
    };
    if (args.length < minimum || args.length > maximum) return _invalid;
    final holidayIndex = switch (name) {
      'WORKDAY' => 2,
      'WORKDAY.INTL' || 'NETWORKDAYS.INTL' => 3,
      _ => -1,
    };
    final values = <Object?>[];
    for (final (index, arg) in args.indexed) {
      final value = index == holidayIndex && arg is WholeAxisRangeNode
          ? _sparseHolidays(arg, ctx)
          : arg.eval(ctx);
      if (value is FormulaErrorValue) return value;
      // Only a holiday list accepts an array argument.
      if (index != holidayIndex && (value is List || value is FormulaSpill)) {
        return const FormulaErrorValue('#VALUE!', isUnsupported: true);
      }
      values.add(value);
    }
    final use1904 = ctx.workbook.uses1904Dates;
    final locale = ctx.workbook.formulaLocale ?? Intl.getCurrentLocale();
    switch (name) {
      case 'DATEVALUE':
        return _dateValue(values[0], locale, use1904);
      case 'TIMEVALUE':
        return _timeValue(values[0], locale);
      case 'EFFECT':
      case 'NOMINAL':
      case 'ISPMT':
        return _finance(name, values);
    }
    Object day(Object? value) => _dayNumber(value, locale, use1904);
    final first = day(values[0]);
    if (first is! int) return first;
    final optional = values.length > 2 ? values[2] : null;
    switch (name) {
      case 'WEEKNUM':
      case 'ISOWEEKNUM':
        final type = name == 'ISOWEEKNUM'
            ? 21
            : asFormulaNumber(values.elementAtOrNull(1) ?? 1)?.toInt();
        return _weekNumber(first, type, use1904);
      case 'DAYS360':
      case 'YEARFRAC':
        final second = day(values[1]);
        if (second is! int) return second;
        if (name == 'YEARFRAC') {
          return _yearFraction(first, second, optional, use1904);
        }
        final european = FormulaFunctions._logicalScalar(optional);
        if (european == null) return _invalid;
        return _days360(first, second, european, use1904);
    }
    final countOnly = name == 'NETWORKDAYS.INTL';
    final weekends = _weekends(name == 'WORKDAY' ? null : optional);
    if (weekends is! Set<int>) return weekends;
    if (weekends.length == 7) return countOnly ? 0 : _invalid;

    final holidayDates = <int>{};
    if (holidayIndex < values.length) {
      for (final value in flattenValues(values[holidayIndex])) {
        if (value == null || value == '') continue;
        if (value is FormulaErrorValue) return value;
        final holiday = day(value);
        if (holiday is! int) return holiday;
        if (!weekends.contains(_weekday(holiday, use1904))) {
          holidayDates.add(holiday);
        }
      }
    }
    final holidays = holidayDates.toList()..sort();
    if (countOnly) {
      final second = day(values[1]);
      if (second is! int) return second;
      final start = math.min(first, second);
      final end = math.max(first, second);
      final count = _countWorkdays(start, end, weekends, holidays, use1904);
      return first > second ? -count : count;
    }

    final days = asFormulaNumber(values[1] ?? 0);
    if (days == null || !days.isFinite) return _invalid;
    if (days.abs() > _lastDay(use1904)) return _numberError;
    return _shiftWorkdays(first, days.toInt(), weekends, holidays, use1904);
  }

  static Object _sparseHolidays(WholeAxisRangeNode arg, FormulaContext ctx) {
    final target = arg.sheetName == null
        ? ctx.sheet
        : ctx.workbook.sheetByName(arg.sheetName!);
    if (target == null) return const FormulaErrorValue('#REF!');
    return [
      for (final ref in ctx.storedCellsIn(target, arg.range))
        ctx.valueOf(ref, onSheet: target),
    ];
  }

  static final _clock = RegExp(
    r'^(\d{1,5})(?::(\d{1,2})(?::(\d{1,2})(?:[.,](\d{1,9}))?)?)?\s*(am|pm)?$',
    caseSensitive: false,
  );
  static final _combinedClock = RegExp(
    r'^(.+?)(?:\s+|T)(\d{1,5}(?::\d{1,2}(?::\d{1,2}(?:[.,]\d{1,9})?)?)?\s*(?:am|pm)?)$',
    caseSensitive: false,
  );
  static final _monthFirst = RegExp(
    r'^([a-zäöü]+)[.\s/-]+(\d{1,2})(?:,?[\s/-]+(\d{2,4}))?$',
    caseSensitive: false,
  );
  static final _dayWithoutYear = RegExp(
    r'^\d{1,2}[.\s/-]+[a-zäöü]+$',
    caseSensitive: false,
  );
  static final _isoDate = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  static FormulaDateInput? _textDate(String text, String locale) {
    final input = text.trim();
    final direct = parseFormulaDateInput(input, locale);
    if (direct?.date != null) return direct;
    if (_isoDate.hasMatch(input)) {
      return parseFormulaDateInput(input, 'en_US');
    }
    final language = locale.split(RegExp('[-_]')).first.toLowerCase();
    if (language != 'de' && language != 'en') return null;
    final monthFirst = _monthFirst.firstMatch(input);
    if (monthFirst != null) {
      final year = monthFirst[3] ?? DateTime.now().year;
      return parseFormulaDateInput(
        '${monthFirst[2]}-${monthFirst[1]}-$year',
        locale,
      );
    }
    if (_dayWithoutYear.hasMatch(input)) {
      return parseFormulaDateInput('$input-${DateTime.now().year}', locale);
    }
    return null;
  }

  static double? _timeOfDay(String text) {
    final match = _clock.firstMatch(text.trim());
    if (match == null || (match[2] == null && match[5] == null)) return null;
    var hour = int.parse(match[1]!);
    final minutes = int.tryParse(match[2] ?? '') ?? 0;
    final seconds = int.tryParse(match[3] ?? '') ?? 0;
    if (minutes > 59 || seconds > 59) return null;
    final meridiem = match[5]?.toLowerCase();
    if (meridiem != null) {
      if (hour < 1 || hour > 12) return null;
      hour = (hour % 12) + (meridiem == 'pm' ? 12 : 0);
    }
    final fraction = double.parse('0.${match[4] ?? '0'}');
    return ((hour % 24) * 3600 + minutes * 60 + seconds + fraction) / 86400;
  }

  static Object _dateValue(Object? value, String locale, bool use1904) {
    if (value is! String || value.length > 96) return _invalid;
    var parsed = _textDate(value, locale);
    if (parsed == null) {
      final combined = _combinedClock.firstMatch(value.trim());
      if (combined != null && _timeOfDay(combined[2]!) != null) {
        parsed = _textDate(combined[1]!, locale);
      }
    }
    if (parsed?.fictitiousLeapDay == true) return use1904 ? _invalid : 60;
    final date = parsed?.date;
    if (date == null) return _invalid;
    final serial = FormulaFunctions._dateSerial(date, use1904);
    return serial < 0 || serial > _lastDay(use1904) ? _invalid : serial;
  }

  static Object _timeValue(Object? value, String locale) {
    if (value is! String || value.length > 96) return _invalid;
    final direct = _timeOfDay(value);
    if (direct != null) return direct;
    final combined = _combinedClock.firstMatch(value.trim());
    if (combined == null || _textDate(combined[1]!, locale) == null) {
      return _invalid;
    }
    return _timeOfDay(combined[2]!) ?? _invalid;
  }

  static int _lastDay(bool use1904) => use1904 ? 2957003 : 2958465;

  static Object _dayNumber(Object? date, String locale, bool use1904) {
    final serial = FormulaFunctions._datedifSerial(date, use1904, locale);
    if (serial == null || !serial.isFinite) return _invalid;
    if (serial < 0 || serial >= _lastDay(use1904) + 1) return _numberError;
    return serial.toInt();
  }

  static int _weekday(int serial, bool use1904) =>
      (serial + (use1904 ? 4 : 5)) % 7;

  static ({int year, int month, int day, bool lastDay}) _calendarDate(
    int serial,
    bool use1904,
  ) {
    if (!use1904) {
      if (serial == 0) return (year: 1900, month: 1, day: 0, lastDay: false);
      if (serial == 60) return (year: 1900, month: 2, day: 29, lastDay: true);
    }
    // A computed previous coupon can precede the workbook's epoch.
    final epoch = use1904
        ? FormulaFunctions._serialEpoch1904
        : FormulaFunctions._serialEpoch;
    final date = serial < 0
        ? epoch.add(Duration(days: serial))
        : FormulaFunctions._date(serial, use1904)!;
    final lastDay =
        DateTime.utc(date.year, date.month + 1, 0).day == date.day &&
        (use1904 || serial != 59);
    return (
      year: date.year,
      month: date.month,
      day: date.day,
      lastDay: lastDay,
    );
  }

  static int _yearDay(int year, int month, int day, bool use1904) =>
      FormulaFunctions._dateSerial(
        DateTime.utc(year, month, day),
        use1904,
      ).toInt();

  static Object _weekNumber(int serial, int? type, bool use1904) {
    if (type == null) return _invalid;
    final year = _calendarDate(serial, use1904).year;
    if (type == 21) {
      int firstWeek(int y) {
        final januaryFourth = _yearDay(y, 1, 4, use1904);
        return januaryFourth - _weekday(januaryFourth, use1904);
      }

      final first = firstWeek(year);
      final next = firstWeek(year + 1);
      if (serial >= next) return 1;
      final base = serial < first ? firstWeek(year - 1) : first;
      return (serial - base) ~/ 7 + 1;
    }
    final firstWeekday = switch (type) {
      1 || 17 => 6,
      2 => 0,
      >= 11 && <= 16 => type - 11,
      _ => -1,
    };
    if (firstWeekday < 0) return _numberError;
    final januaryFirst = _yearDay(year, 1, 1, use1904);
    final offset = (_weekday(januaryFirst, use1904) - firstWeekday) % 7;
    return (serial - januaryFirst + offset) ~/ 7 + 1;
  }

  static Object _weekends(Object? value) {
    if (value == null) return const {5, 6};
    if (value is String) {
      if (value.length != 7 || !RegExp(r'^[01]{7}$').hasMatch(value)) {
        return _invalid;
      }
      return {
        for (var day = 0; day < 7; day++)
          if (value[day] == '1') day,
      };
    }
    final code = asFormulaNumber(value)?.toInt();
    if (code == null) return _invalid;
    if (code >= 1 && code <= 7) {
      final first = (code + 4) % 7;
      return {first, (first + 1) % 7};
    }
    if (code >= 11 && code <= 17) return {(code - 12) % 7};
    return _numberError;
  }

  static int _lowerBound(List<int> sorted, int value) {
    var start = 0;
    var end = sorted.length;
    while (start < end) {
      final middle = (start + end) ~/ 2;
      if (sorted[middle] < value) {
        start = middle + 1;
      } else {
        end = middle;
      }
    }
    return start;
  }

  static int _countWorkdays(
    int first,
    int last,
    Set<int> weekends,
    List<int> holidays,
    bool use1904,
  ) {
    if (first > last) return 0;
    final length = last - first + 1;
    var count = length ~/ 7 * (7 - weekends.length);
    final weekday = _weekday(first, use1904);
    for (var offset = 0; offset < length % 7; offset++) {
      if (!weekends.contains((weekday + offset) % 7)) count++;
    }
    return count -
        (_lowerBound(holidays, last + 1) - _lowerBound(holidays, first));
  }

  static Object _shiftWorkdays(
    int start,
    int offset,
    Set<int> weekends,
    List<int> holidays,
    bool use1904,
  ) {
    if (offset == 0) return start;
    final forward = offset > 0;
    final wanted = offset.abs();
    var low = 1;
    var high = forward ? _lastDay(use1904) - start : start;
    int countAt(int distance) => forward
        ? _countWorkdays(
            start + 1,
            start + distance,
            weekends,
            holidays,
            use1904,
          )
        : _countWorkdays(
            start - distance,
            start - 1,
            weekends,
            holidays,
            use1904,
          );
    if (countAt(high) < wanted) return _numberError;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (countAt(middle) < wanted) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return forward ? start + low : start - low;
  }

  static int _days360(int first, int last, bool european, bool use1904) {
    if (first == last) return 0;
    final a = _calendarDate(first, use1904);
    final b = _calendarDate(last, use1904);
    final startDay = european ? math.min(30, a.day) : (a.lastDay ? 30 : a.day);
    final endDay = european
        ? math.min(30, b.day)
        : (b.lastDay ? (startDay < 30 ? 31 : 30) : b.day);
    return (b.year - a.year) * 360 +
        (b.month - a.month) * 30 +
        endDay -
        startDay;
  }

  static Object _yearFraction(
    int first,
    int last,
    Object? basis,
    bool use1904,
  ) {
    final convention = asFormulaNumber(basis ?? 0)?.toInt();
    if (convention == null) return _invalid;
    if (convention < 0 || convention > 4) return _numberError;
    if (first == last) return 0;
    final start = math.min(first, last);
    final end = math.max(first, last);
    if (convention == 2) return (end - start) / 360;
    if (convention == 3) return (end - start) / 365;
    if (convention == 4) return _days360(start, end, true, use1904) / 360;

    final a = _calendarDate(start, use1904);
    final b = _calendarDate(end, use1904);
    if (convention == 0) {
      // Excel's US YEARFRAC convention handles February separately from
      // DAYS360 and retains a trailing 31 after a February month-end.
      var startDay = a.day;
      var endDay = b.day;
      if (startDay >= 30 && endDay == 31) endDay = 30;
      if (startDay == 31 || (a.month == 2 && a.lastDay)) startDay = 30;
      if (a.month == 2 && a.lastDay && b.month == 2 && b.lastDay) endDay = 30;
      return ((b.year - a.year) * 360 +
              (b.month - a.month) * 30 +
              endDay -
              startDay) /
          360;
    }

    int januaryFirst(int year) => _yearDay(year, 1, 1, use1904);
    final years = b.year - a.year + 1;
    final shortInterval =
        years == 1 ||
        (years == 2 &&
            (a.month > b.month || (a.month == b.month && a.day >= b.day)));
    if (!shortInterval) {
      final averageYear =
          (januaryFirst(b.year + 1) - januaryFirst(a.year)) / years;
      return (end - start) / averageYear;
    }
    bool includesLeapDay(int year) {
      if (januaryFirst(year + 1) - januaryFirst(year) != 366) return false;
      final leap = year == 1900 && !use1904
          ? 60
          : _yearDay(year, 2, 29, use1904);
      return leap >= start && leap <= end;
    }

    final denominator =
        (years == 1 &&
                januaryFirst(a.year + 1) - januaryFirst(a.year) == 366) ||
            includesLeapDay(a.year) ||
            includesLeapDay(b.year)
        ? 366
        : 365;
    return (end - start) / denominator;
  }

  static Object _finance(String name, List<Object?> values) {
    final numbers = [for (final value in values) asFormulaNumber(value ?? 0)];
    if (numbers.any((value) => value == null || !value.isFinite)) {
      return _invalid;
    }
    final rate = numbers[0]!;
    if (name == 'ISPMT') {
      final periods = numbers[2]!;
      if (periods == 0) return const FormulaErrorValue('#DIV/0!');
      return numbers[3]! * rate * (numbers[1]! / periods - 1);
    }
    final periods = numbers[1]!.truncateToDouble();
    if (rate <= 0 || periods < 1) return _numberError;
    return name == 'EFFECT'
        ? _growth(periods * _logOnePlus(rate / periods))
        : periods * _growth(_logOnePlus(rate) / periods);
  }

  static double _logOnePlus(double x) {
    final sum = 1 + x;
    return sum == 1 ? x : math.log(sum) * (x / (sum - 1));
  }

  static double _growth(double exponent) => exponent.abs() < 1e-5
      ? exponent * (1 + exponent * (0.5 + exponent / 6))
      : math.exp(exponent) - 1;
}
