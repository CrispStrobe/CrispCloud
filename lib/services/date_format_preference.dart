import 'package:shared_preferences/shared_preferences.dart';

import '../utils/formatters.dart';

/// Persists the date/time pattern used by the file list.
///
/// An unset or invalid value falls back to [defaultDateTimePattern], so an
/// older or damaged preference never breaks date rendering.
class DateFormatPreference {
  static const key = 'file_list_date_time_format';
  static Future<void> _writes = Future.value();

  static Future<String> read() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(key);
      return stored != null && isValidDateTimePattern(stored)
          ? stored
          : defaultDateTimePattern;
    } catch (_) {
      // Preferences are optional: the default pattern always works.
      return defaultDateTimePattern;
    }
  }

  /// Serialize writes to keep the user's last selection during rapid edits.
  static Future<void> write(String pattern) {
    final value = isValidDateTimePattern(pattern)
        ? pattern
        : defaultDateTimePattern;
    _writes = _writes.catchError((_) {}).then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(key, value);
      } catch (_) {
        // A preference failure must not interrupt the settings dialog.
      }
    });
    return _writes;
  }
}
