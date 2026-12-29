import 'package:intl/intl.dart';

import '../model/sml_workbook.dart';
import '../styles/sml_styles.dart';
import 'formula_date_input.dart';

/// The value that a text typed into a cell stands for, and the number format
/// that shows it as it was typed, if the general one does not.
typedef SmlTypedInput = ({Object? value, String? format});

/// Reads [text] as someone writes it in the region [locale]: `1.234,5`, `50 %`,
/// `12 €`, `28.12.2026` and `14:30` are numbers in German.
///
/// What looks like a range of pages, a verse or a section stays text: `3-4`,
/// `1/2` and `1.2.3` are no dates. An apostrophe before a number, date or
/// formula makes it text; before other text it is a letter of its own, as in
/// `'alif`.
SmlTypedInput readTypedCell(
  String text, {
  required String locale,
  bool uses1904Dates = false,
}) {
  if (text.startsWith("'")) {
    final rest = text.substring(1);
    if (_needsMark(rest, locale, uses1904Dates)) {
      return (value: rest, format: null);
    }
    return (value: text, format: null);
  }
  if (text.contains('\n') || text.length > 96) {
    return (value: text, format: null);
  }
  final trimmed = text.trim();
  if (trimmed.isEmpty) return (value: null, format: null);
  final upper = trimmed.toUpperCase();
  if (upper == 'TRUE' || upper == 'FALSE') {
    return (value: upper == 'TRUE', format: null);
  }
  final region = _Region.of(locale);
  final plain = region.plainDigits(trimmed);
  return region.number(plain) ??
      region.date(plain, uses1904Dates) ??
      (value: text, format: null);
}

/// The formula of [cell], or its value as someone would type it in the region of
/// [book]. An apostrophe comes before text that looks like something else.
String typedCellText(SmlWorkbook book, SmlCell cell, {String? locale}) {
  final formula = cell.formula;
  if (formula != null && formula.isNotEmpty) {
    return formula.startsWith('=') ? formula : '=$formula';
  }
  final value = cell.value;
  final region = locale ?? book.formulaLocale;
  if (region == null) {
    // Without a region, numbers are written as in formulas.
    return value is String && num.tryParse(value.trim()) != null
        ? "'$value"
        : cell.asString;
  }
  final format = book.styles?.numberFormatCodeAt(cell.styleIndex);
  if (format == '@' && value is String) return value;
  return writeTypedCell(
    value,
    locale: region,
    format: format ?? 'General',
    uses1904Dates: book.uses1904Dates,
  );
}

/// [value] as [readTypedCell] reads it again, for editing a cell that has the
/// number format [format].
String writeTypedCell(
  Object? value, {
  required String locale,
  String format = 'General',
  bool uses1904Dates = false,
}) {
  switch (value) {
    case null:
      return '';
    case String():
      return _needsMark(value, locale, uses1904Dates) ? "'$value" : value;
    case num() when value.isFinite:
      final region = _Region.of(locale);
      final written = region.write(value, format, uses1904Dates);
      if (written != null) {
        final read = readTypedCell(
          written,
          locale: locale,
          uses1904Dates: uses1904Dates,
        ).value;
        // A format may show less than there is.
        if (read is num && (read - value).abs() < 1e-9) return written;
      }
      return region.decimal(value);
    default:
      return value.toString();
  }
}

/// Whether [text] would be read as something else than itself.
bool _needsMark(String text, String locale, bool uses1904Dates) =>
    text.trimLeft().startsWith('=') ||
    text.trim().isNotEmpty &&
        readTypedCell(
              text,
              locale: locale,
              uses1904Dates: uses1904Dates,
            ).value !=
            text;

final class _Region {
  _Region._(this.locale, this.decimalSign, this.group, this.day);

  factory _Region.of(String locale) => _regions.putIfAbsent(locale, () {
    final verified =
        Intl.verifiedLocale(
          locale,
          NumberFormat.localeExists,
          onFailure: (_) => 'en_US',
        ) ??
        'en_US';
    final symbols = NumberFormat.decimalPattern(verified).symbols;
    final space = symbols.GROUP_SEP.trim().isEmpty;
    return _Region._(
      verified,
      symbols.DECIMAL_SEP,
      space
          ? '[ \u00A0\u202F]'
          : const {"'", '’'}.contains(symbols.GROUP_SEP)
          ? "['’]"
          : RegExp.escape(symbols.GROUP_SEP),
      spreadsheetShortDateOrder(verified),
    );
  });

  static final _regions = <String, _Region>{};

  final String locale;
  final String decimalSign;

  /// A pattern for the sign between thousands.
  final String group;

  /// The order of day, month and year, and the sign between them.
  final ({String order, String separator}) day;

  bool get _easternDigits =>
      const {'ar', 'fa', 'ur', 'ps', 'ckb'}.contains(locale.split('_').first);

  /// Arabic and Persian digits as Latin ones, where numbers are written so.
  String plainDigits(String text) => !_easternDigits
      ? text
      : String.fromCharCodes([
          for (final unit in text.codeUnits)
            if (unit >= 0x660 && unit <= 0x669)
              unit - 0x660 + 0x30
            else if (unit >= 0x6F0 && unit <= 0x6F9)
              unit - 0x6F0 + 0x30
            else if (unit == 0x66B)
              decimalSign.codeUnitAt(0)
            else if (unit == 0x66A)
              0x25
            else if (unit != 0x200E && unit != 0x200F && unit != 0x61C)
              unit,
        ]);

  late final _sign = RegExp.escape(decimalSign);
  late final _grouped = RegExp('^\\d{1,3}(?:$group\\d{3})+(?:$_sign\\d+)?\$');
  late final _decimal = RegExp('^(?:\\d+(?:$_sign\\d*)?|$_sign\\d+)\$');
  static final _international = RegExp(
    r'^(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?$',
  );
  static final _parts = RegExp(
    '^([-+\u2212]?)[ \u00A0\u202F]*([€\$£¥₪₹₺₽]?)[ \u00A0\u202F]*([-+\u2212]?)'
    '(.*?)[ \u00A0\u202F]*([%€\$£¥₪₹₺₽]?)\$',
  );

  SmlTypedInput? number(String text) {
    final parts = _parts.firstMatch(text);
    if (parts == null) return null;
    final [first!, prefix!, second!, body!, suffix!] = parts.groups([
      1, 2, 3, 4, 5, //
    ]);
    if (prefix.isNotEmpty && suffix.isNotEmpty) return null;
    if (first.isNotEmpty && second.isNotEmpty) return null;
    final grouped = _grouped.hasMatch(body);
    final String digits;
    if (grouped) {
      digits = body.replaceAll(RegExp(group), '').replaceAll(decimalSign, '.');
    } else if (_decimal.hasMatch(body)) {
      digits = body.replaceAll(decimalSign, '.');
    } else if (_international.hasMatch(body)) {
      digits = body;
    } else {
      return null;
    }
    final percent = suffix == '%';
    final exponent = digits.contains(RegExp('[eE]'));
    if (percent && exponent) return null;
    final parsed = double.tryParse(percent ? '${digits}e-2' : digits);
    if (parsed == null || !parsed.isFinite) return null;
    // A cell keeps 15 digits. A longer number, such as that of an account,
    // would lose its end.
    if (!exponent &&
        !digits.contains('.') &&
        digits.replaceFirst(RegExp('^0+'), '').length > 15) {
      return null;
    }
    final negative = first + second;
    final signed = negative.isEmpty || negative == '+' ? parsed : -parsed;
    final value = signed == signed.roundToDouble() && signed.abs() < 1e15
        ? signed.toInt()
        : signed;
    final places = digits.contains('.')
        ? digits.length - digits.indexOf('.') - 1
        : 0;
    final currency = percent ? '' : prefix + suffix;
    final thousands = places == 0 ? '#,##0' : '#,##0.00';
    return (
      value: value,
      format: percent
          ? places == 0
                ? '0%'
                : '0.00%'
          : currency.isNotEmpty
          ? prefix.isEmpty
                ? '$thousands "$currency"'
                : '"$currency"$thousands'
          : grouped && places <= 2
          ? thousands
          : null,
    );
  }

  static final _dayInput = RegExp(
    r'^(\d{1,4})([-/.])(\d{1,2})\2(\d{2}|\d{4})(?:[ T]+(\d.*))?$',
  );
  static final _namedDay = RegExp(r'^\d{1,2}[.\s-]+[^\d\s.-]+[.\s-]+\d{4}$');
  static final _clock = RegExp(r'^(\d{1,2}):([0-5]\d)(?::([0-5]\d))?$');

  /// The part of a day, and how it was written.
  static ({double time, String format})? _time(String text) {
    final clock = _clock.firstMatch(text);
    if (clock == null || int.parse(clock[1]!) > 23) return null;
    final seconds = clock[3];
    return (
      time:
          (int.parse(clock[1]!) * 3600 +
              int.parse(clock[2]!) * 60 +
              int.parse(seconds ?? '0')) /
          86400,
      format:
          '${clock[1]!.startsWith('0') ? 'hh' : 'h'}:mm'
          '${seconds == null ? '' : ':ss'}',
    );
  }

  SmlTypedInput? date(String text, bool uses1904Dates) {
    if (_time(text) case final clock?) {
      return (value: clock.time, format: clock.format);
    }
    FormulaDateInput? found;
    ({double time, String format})? clock;
    if (_dayInput.firstMatch(text) case final parts?) {
      if (parts[2] == '.' && day.separator != '.') return null;
      final first = int.parse(parts[1]!);
      final second = int.parse(parts[3]!);
      final last = int.parse(parts[4]!);
      if (parts[5] case final rest?) {
        clock = _time(rest);
        if (clock == null) return null;
      }
      if (parts[1]!.length == 4) {
        if (parts[4]!.length != 2) return null;
        found = validatedFormulaDate(first, second, last);
      } else if (parts[1]!.length < 3) {
        found = day.order == 'mdy'
            ? validatedFormulaDate(last, first, second)
            : validatedFormulaDate(last, second, first);
      }
    } else if (_namedDay.hasMatch(text)) {
      found = parseFormulaDateInput(text, locale);
    }
    final date = found?.date;
    if (date == null || found!.fictitiousLeapDay) return null;
    final serial =
        spreadsheetDateSerial(date, uses1904Dates: uses1904Dates) +
        (clock?.time ?? 0);
    if (serial < 0) return null;
    return (
      value: serial == serial.roundToDouble() ? serial.toInt() : serial,
      format: clock == null ? 'mm-dd-yy' : 'm/d/yy h:mm',
    );
  }

  String decimal(num value) => value.toString().replaceFirst('.', decimalSign);

  String? write(num value, String format, bool uses1904Dates) {
    if (isSpreadsheetDateFormat(format)) {
      // Hours beyond a day, as in [h]:mm, are no time of a day.
      if (format.contains('[h') && value >= 1) return null;
      if (value < 0 || value >= 2958466) return null;
      var seconds = (value * 86400).round();
      final days = seconds ~/ 86400;
      seconds %= 86400;
      String two(int value) => '$value'.padLeft(2, '0');
      final clock =
          '${two(seconds ~/ 3600)}:${two(seconds ~/ 60 % 60)}'
          '${seconds % 60 == 0 ? '' : ':${two(seconds % 60)}'}';
      if (days == 0) return seconds == 0 && value != 0 ? null : clock;
      // Excel counts a day that never was, 29 February 1900.
      if (!uses1904Dates && days <= 60) return null;
      final date = excelSerialToDate(
        (uses1904Dates ? days + 1462 : days).toDouble(),
      );
      final parts = {
        'd': two(date.day),
        'm': two(date.month),
        'y': '${date.year}',
      };
      final written = [
        for (final part in day.order.split('')) parts[part],
      ].join(day.order == 'ymd' ? '-' : day.separator);
      return seconds == 0 ? written : '$written $clock';
    }
    if (format.contains('%') && !format.contains('"')) {
      final percent = double.parse((value * 100).toStringAsPrecision(15));
      return '${decimal(percent == percent.roundToDouble() && percent.abs() < 1e15 ? percent.toInt() : percent)}%';
    }
    return null;
  }
}
