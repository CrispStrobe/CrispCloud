import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/date_symbols.dart';

import '../styles/sml_styles.dart';
import 'sml_workbook.dart';

/// How cells are continued when their corner is dragged.
enum SmlFillMode {
  /// Copies single numbers and texts, and continues what looks like a series.
  auto,

  /// Repeats the cells.
  copy,

  /// Continues single numbers, too.
  series,
}

/// Continues a row or column of cells: numbers with their trend, days, months
/// with their length, times, names of days and months, and texts with a number.
/// What is no series is repeated.
///
/// Formulas are none of its business: they are repeated, and whoever writes
/// them moves their references.
class SmlFillSeries {
  SmlFillSeries(
    this.source, {
    SmlStyleSheet? styles,
    String locale = 'en',
    bool uses1904Dates = false,
    SmlFillMode mode = SmlFillMode.auto,
  }) : assert(source.isNotEmpty) {
    if (mode == SmlFillMode.copy) return;
    final kinds = [
      for (final cell in source) _kindOf(cell, styles, uses1904Dates),
    ];
    for (var start = 0; start < source.length;) {
      var end = start + 1;
      while (end < source.length && kinds[start].joins(kinds[end])) {
        end++;
      }
      final run = [for (var i = start; i < end; i++) kinds[i]];
      final next =
          _names(run, locale) ??
          run.first.series(
            run,
            // A number alone is rather copied than counted.
            alone: source.length == 1 && mode == SmlFillMode.auto,
          );
      for (var i = start; next != null && i < end; i++) {
        _runs[i] = (start: start, length: end - start, next: next);
      }
      start = end;
    }
  }

  /// The cells to continue, from the first to the last.
  final List<SmlCell> source;

  final _runs =
      <int, ({int start, int length, Object? Function(int index) next})>{};

  /// The cell of [source] whose format and formula the cell at [index] takes.
  /// The first cell of [source] has the index 0; those before are negative.
  SmlCell cellAt(int index) => source[index % source.length];

  /// The value at [index], or null if it is that of [cellAt].
  ({Object value})? valueAt(int index) {
    final place = index % source.length;
    final run = _runs[place];
    if (run == null) return null;
    final round = (index - place) ~/ source.length;
    final value = run.next(round * run.length + place - run.start);
    return value == null ? null : (value: value);
  }

  static _Kind _kindOf(SmlCell cell, SmlStyleSheet? styles, bool from1904) {
    if (cell.formula?.isNotEmpty ?? false) return const _Kind();
    final value = cell.value;
    if (value is num && value.isFinite) {
      final format = styles?.numberFormatCodeAt(cell.styleIndex) ?? 'General';
      if (!isSpreadsheetDateFormat(format)) return _Number(value);
      if (value < 1) return _Number(value, step: 1 / 24);
      return _Day(value, from1904: from1904);
    }
    if (value is String && value.length < 256) {
      return _Text.of(value) ?? _Word(value);
    }
    return const _Kind();
  }

  static Object? Function(int index)? _names(List<_Kind> run, String locale) {
    if (run.first is! _Word) return null;
    final words = [for (final kind in run) (kind as _Word).text];
    final bare = [
      for (final word in words)
        (word.endsWith('.') ? word.substring(0, word.length - 1) : word)
            .toLowerCase(),
    ];
    if (bare.any((word) => word.length < 2)) return null;
    for (final names in _nameLists(locale)) {
      final at = [
        for (final word in bare)
          names.indexWhere(
            (name) => name.toLowerCase().replaceAll('.', '') == word,
          ),
      ];
      if (at.contains(-1)) continue;
      final step = at.length == 1 ? 1 : (at[1] - at[0]) % names.length;
      for (var i = 1; i < at.length; i++) {
        if ((at[i] - at[i - 1]) % names.length != step) return null;
      }
      final first = words.first;
      final dot = first.endsWith('.');
      final upper = first.length > 1 && first == first.toUpperCase();
      final lower = first == first.toLowerCase();
      return (index) {
        var name = names[(at.first + step * index) % names.length].replaceAll(
          '.',
          '',
        );
        // Scripts without capital letters are both, and stay as they are.
        if (upper != lower) {
          name = upper ? name.toUpperCase() : name.toLowerCase();
        }
        return dot ? '$name.' : name;
      };
    }
    return null;
  }

  static final _symbols = <String, DateSymbols>{...dateTimeSymbolMap()};

  /// The names of days and months, first in the language of the user. Of other
  /// languages only the full ones count, because short ones are often words.
  static Iterable<List<String>> _nameLists(String locale) sync* {
    final own = {
      locale.replaceAll('-', '_'),
      locale.split(RegExp('[-_]')).first,
      'en',
    };
    for (final name in own) {
      final symbols = _symbols[name];
      if (symbols == null) continue;
      yield symbols.STANDALONEWEEKDAYS;
      yield symbols.STANDALONEMONTHS;
      yield symbols.WEEKDAYS;
      yield symbols.MONTHS;
      yield symbols.STANDALONESHORTWEEKDAYS;
      yield symbols.STANDALONESHORTMONTHS;
      yield symbols.SHORTWEEKDAYS;
      yield symbols.SHORTMONTHS;
    }
    for (final MapEntry(:key, :value) in _symbols.entries) {
      if (own.contains(key)) continue;
      yield value.STANDALONEWEEKDAYS;
      yield value.STANDALONEMONTHS;
    }
  }
}

/// A cell that is only repeated.
class _Kind {
  const _Kind();

  /// Whether [next] goes on with the same series.
  bool joins(_Kind next) => false;

  Object? Function(int index)? series(List<_Kind> run, {required bool alone}) =>
      null;
}

class _Word extends _Kind {
  const _Word(this.text);

  final String text;

  @override
  bool joins(_Kind next) => next is _Word;
}

/// A number or a time of a day.
class _Number extends _Kind {
  const _Number(this.value, {this.step});

  final num value;

  /// What a time goes on by if it is alone.
  final double? step;

  @override
  bool joins(_Kind next) =>
      next is _Number && (next.step == null) == (step == null);

  @override
  Object? Function(int index)? series(List<_Kind> run, {required bool alone}) {
    if (run.length == 1) {
      if (step == null && alone) return null;
      return (index) => _plain(value + (step ?? 1) * index);
    }
    return _trend([for (final kind in run) (kind as _Number).value]);
  }

  /// The straight line that comes closest to [values].
  static Object? Function(int index) _trend(List<num> values) {
    final n = values.length;
    final mean = values.reduce((a, b) => a + b) / n;
    var above = 0.0;
    var below = 0.0;
    for (var i = 0; i < n; i++) {
      above += (i - (n - 1) / 2) * (values[i] - mean);
      below += (i - (n - 1) / 2) * (i - (n - 1) / 2);
    }
    final slope = above / below;
    return (index) => _plain(mean + slope * (index - (n - 1) / 2));
  }

  /// Without the last digits, which are only errors of the calculation.
  static num _plain(num value) {
    final rounded = double.parse(value.toStringAsPrecision(14));
    return rounded == rounded.roundToDouble() && rounded.abs() < 1e15
        ? rounded.toInt()
        : rounded;
  }
}

class _Day extends _Kind {
  const _Day(this.value, {required this.from1904});

  final num value;
  final bool from1904;

  @override
  bool joins(_Kind next) => next is _Day;

  DateTime get _date =>
      excelSerialToDate((from1904 ? value + 1462 : value).floorToDouble());

  @override
  Object? Function(int index)? series(List<_Kind> run, {required bool alone}) {
    final days = run.cast<_Day>();
    if (days.length == 1) return (index) => value + index;
    return _months(days) ?? _Number._trend([for (final day in days) day.value]);
  }

  /// The same day of other months, or their last days.
  Object? Function(int index)? _months(List<_Day> days) {
    final dates = [for (final day in days) day._date];
    if (days.any((day) => day.value != day.value.floor())) return null;
    int month(DateTime date) => date.year * 12 + date.month - 1;
    int length(int month) => DateTime.utc(month ~/ 12, month % 12 + 2, 0).day;
    final first = month(dates.first);
    final step = month(dates[1]) - first;
    if (step == 0) return null;
    final last = dates.every((date) => date.day == length(month(date)));
    var day = 0;
    for (final date in dates) {
      if (date.day > day) day = date.day;
    }
    int dayIn(int month) {
      final most = length(month);
      return last || day > most ? most : day;
    }

    for (var i = 0; i < dates.length; i++) {
      final at = first + step * i;
      if (month(dates[i]) != at || dates[i].day != dayIn(at)) return null;
    }
    return (index) {
      final at = first + step * index;
      if (at < 1900 * 12 || at >= 10000 * 12) return null;
      return spreadsheetDateSerial(
        DateTime.utc(at ~/ 12, at % 12 + 1, dayIn(at)),
        uses1904Dates: from1904,
      );
    };
  }
}

/// A text with a number at its end, such as `Week 1`, or at its beginning.
class _Text extends _Kind {
  const _Text(this.before, this.digits, this.after, this.zero);

  static final _pattern = RegExp(
    r'^(.*?)([0-9]{1,15}|[\u0660-\u0669]{1,15}|[\u06F0-\u06F9]{1,15})$',
    dotAll: true,
  );
  static final _first = RegExp(
    r'^([0-9]{1,15}|[\u0660-\u0669]{1,15}|[\u06F0-\u06F9]{1,15})(\D.*)$',
    dotAll: true,
  );

  static _Text? of(String text) {
    final end = _pattern.firstMatch(text);
    final start = end == null ? _first.firstMatch(text) : null;
    final digits = end?[2] ?? start?[1];
    if (digits == null) return null;
    final zero = switch (digits.codeUnitAt(0)) {
      >= 0x6F0 => 0x6F0,
      >= 0x660 => 0x660,
      _ => 0x30,
    };
    return _Text(end?[1] ?? '', digits, start?[2] ?? '', zero);
  }

  final String before;
  final String digits;
  final String after;

  /// The zero of the digits: Latin, Arabic or Persian ones.
  final int zero;

  int get number => int.parse(
    String.fromCharCodes([
      for (final digit in digits.codeUnits) digit - zero + 0x30,
    ]),
  );

  @override
  bool joins(_Kind next) =>
      next is _Text &&
      next.before == before &&
      next.after == after &&
      next.zero == zero;

  @override
  Object? Function(int index)? series(List<_Kind> run, {required bool alone}) {
    final numbers = [for (final kind in run) (kind as _Text).number];
    final step = numbers.length == 1 ? 1 : numbers[1] - numbers[0];
    for (var i = 1; i < numbers.length; i++) {
      if (numbers[i] - numbers[i - 1] != step) return null;
    }
    // `007` goes on as `008`.
    final width = digits.codeUnitAt(0) == zero ? digits.length : 0;
    return (index) {
      final next = '${(numbers.first + step * index).abs()}'.padLeft(
        width,
        '0',
      );
      return '$before${String.fromCharCodes([for (final digit in next.codeUnits) digit - 0x30 + zero])}$after';
    };
  }
}
