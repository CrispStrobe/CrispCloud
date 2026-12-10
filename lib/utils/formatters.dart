// lib/utils/formatters.dart
//
// Centralised formatting helpers used across the app for displaying
// file sizes, dates, and durations in a human-friendly way.

/// Format a byte count into a human-readable string (e.g. "1.2 MB").
///
/// Uses binary units (1 KB = 1024 bytes) to match OS file-manager conventions.
String formatBytes(int bytes) {
  if (bytes < 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (bytes < 1024 * 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }
  return '${(bytes / (1024 * 1024 * 1024 * 1024)).toStringAsFixed(1)} TB';
}

/// Pattern used for file-list dates until the user picks another one.
///
/// Matches the Double Commander default (`dd.mm.yy hh:nn`): an absolute date
/// with the time, never the words "Today" or "Yesterday".
const String defaultDateTimePattern = 'dd.MM.yy HH:mm';

/// Ready-made patterns offered in Settings → Appearance.
const List<String> dateTimePatternPresets = <String>[
  'dd.MM.yy HH:mm',
  'dd.MM.yy HH:mm:ss',
  'dd.MM.yyyy HH:mm',
  'yyyy-MM-dd HH:mm',
  'MM/dd/yyyy hh:mm a',
  'dd.MM.yyyy',
  'HH:mm:ss',
];

/// Tokens understood by [formatDateTimePattern], longest first so that
/// `yyyy` wins over `yy` and `MM` over `M`.
const List<String> _dateTimePatternTokens = <String>[
  'yyyy',
  'yy',
  'MM',
  'M',
  'dd',
  'd',
  'HH',
  'H',
  'hh',
  'h',
  'mm',
  'm',
  'ss',
  's',
  'a',
];

/// The active date/time pattern plus the helpers that use it.
///
/// The value mirrors the `dateTimeFormatProvider` setting so that plain
/// formatters (and tests) can render dates without a widget tree.
class DateTimeDisplay {
  DateTimeDisplay._();

  /// Pattern applied by [format].
  static String pattern = defaultDateTimePattern;

  /// Formats [date] with [pattern], or with the active pattern when omitted.
  static String format(DateTime date, {String? pattern}) =>
      formatDateTimePattern(date, pattern ?? DateTimeDisplay.pattern);

  /// A sample rendering of [pattern] (or of the active pattern).
  static String sample({DateTime? now, String? pattern}) =>
      format(now ?? DateTime.now(), pattern: pattern);
}

/// Expands the tokens in [pattern] for [date].
///
/// Supported tokens: `yyyy`/`yy` (year), `MM`/`M` (month), `dd`/`d` (day),
/// `HH`/`H` (24-hour clock), `hh`/`h` (12-hour clock), `mm`/`m` (minutes),
/// `ss`/`s` (seconds) and `a` (AM/PM). Text wrapped in single quotes is kept
/// literally, so `dd.MM.yyyy 'at' HH:mm` works as expected.
String formatDateTimePattern(DateTime date, String pattern) {
  final result = StringBuffer();
  var literal = false;
  var index = 0;
  while (index < pattern.length) {
    final char = pattern[index];
    if (char == "'") {
      literal = !literal;
      index++;
      continue;
    }
    if (!literal) {
      final token = _dateTimeTokenAt(pattern, index);
      if (token != null) {
        result.write(_dateTimeTokenValue(token, date));
        index += token.length;
        continue;
      }
    }
    result.write(char);
    index++;
  }
  return result.toString();
}

/// True when [pattern] contains at least one date or time token.
bool isValidDateTimePattern(String pattern) {
  var literal = false;
  for (var index = 0; index < pattern.length; index++) {
    final char = pattern[index];
    if (char == "'") {
      literal = !literal;
      continue;
    }
    if (!literal && _dateTimeTokenAt(pattern, index) != null) return true;
  }
  return false;
}

String? _dateTimeTokenAt(String pattern, int index) {
  for (final token in _dateTimePatternTokens) {
    if (pattern.startsWith(token, index)) return token;
  }
  return null;
}

String _dateTimeTokenValue(String token, DateTime date) {
  final hour12 = date.hour % 12 == 0 ? 12 : date.hour % 12;
  return switch (token) {
    'yyyy' => date.year.toString().padLeft(4, '0'),
    'yy' => (date.year % 100).toString().padLeft(2, '0'),
    'MM' => date.month.toString().padLeft(2, '0'),
    'M' => date.month.toString(),
    'dd' => date.day.toString().padLeft(2, '0'),
    'd' => date.day.toString(),
    'HH' => date.hour.toString().padLeft(2, '0'),
    'H' => date.hour.toString(),
    'hh' => hour12.toString().padLeft(2, '0'),
    'h' => hour12.toString(),
    'mm' => date.minute.toString().padLeft(2, '0'),
    'm' => date.minute.toString(),
    'ss' => date.second.toString().padLeft(2, '0'),
    's' => date.second.toString(),
    'a' => date.hour < 12 ? 'AM' : 'PM',
    _ => token,
  };
}

/// Format a [DateTime] for the file list with the pattern chosen in
/// Settings → Appearance (see [DateTimeDisplay]).
///
/// File lists always show an absolute date instead of "Today"/"Yesterday"
/// so that dates stay comparable and never go stale.
String formatDate(DateTime date) => DateTimeDisplay.format(date);

/// Format a [DateTime] with both date and time (e.g. "Today at 14:05").
String formatDateFull(DateTime date, {DateTime? now}) {
  final reference = now ?? DateTime.now();
  final today = DateTime(reference.year, reference.month, reference.day);
  final yesterday = today.subtract(const Duration(days: 1));
  final fileDate = DateTime(date.year, date.month, date.day);

  String dateStr;
  if (fileDate == today) {
    dateStr = 'Today';
  } else if (fileDate == yesterday) {
    dateStr = 'Yesterday';
  } else {
    dateStr =
        '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }

  final timeStr =
      '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  return '$dateStr at $timeStr';
}

/// Format a [Duration] as a compact human-readable string.
///
/// Examples: "3s", "2m 15s", "1h 30m", "2d 5h".
String formatDuration(Duration duration) {
  if (duration.isNegative) return '0s';

  final days = duration.inDays;
  final hours = duration.inHours % 24;
  final minutes = duration.inMinutes % 60;
  final seconds = duration.inSeconds % 60;

  if (days > 0) return '${days}d ${hours}h';
  if (hours > 0) return '${hours}h ${minutes}m';
  if (minutes > 0) return '${minutes}m ${seconds}s';
  return '${seconds}s';
}

/// Format a transfer speed in bytes/second as a human-readable string.
///
/// Example: "12.5 MB/s".
String formatSpeed(double bytesPerSecond) {
  if (bytesPerSecond <= 0) return '0 B/s';
  return '${formatBytes(bytesPerSecond.round())}/s';
}
