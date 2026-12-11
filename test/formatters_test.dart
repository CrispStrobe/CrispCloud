import 'package:flutter_test/flutter_test.dart';
import 'package:crisp_cloud/utils/formatters.dart';

void main() {
  group('formatBytes', () {
    test('formats 0 bytes', () {
      expect(formatBytes(0), '0 B');
    });

    test('formats negative as 0 B', () {
      expect(formatBytes(-1), '0 B');
    });

    test('formats bytes', () {
      expect(formatBytes(500), '500 B');
      expect(formatBytes(1023), '1023 B');
    });

    test('formats kilobytes', () {
      expect(formatBytes(1024), '1.0 KB');
      expect(formatBytes(1536), '1.5 KB');
      expect(formatBytes(10240), '10.0 KB');
    });

    test('formats megabytes', () {
      expect(formatBytes(1048576), '1.0 MB');
      expect(formatBytes(1572864), '1.5 MB');
      expect(formatBytes(104857600), '100.0 MB');
    });

    test('formats gigabytes', () {
      expect(formatBytes(1073741824), '1.0 GB');
      expect(formatBytes(1610612736), '1.5 GB');
    });

    test('formats terabytes', () {
      expect(formatBytes(1099511627776), '1.0 TB');
    });
  });

  group('formatDate', () {
    late String previous;

    setUp(() {
      previous = DateTimeDisplay.pattern;
      DateTimeDisplay.pattern = defaultDateTimePattern;
    });

    tearDown(() => DateTimeDisplay.pattern = previous);

    test('renders an absolute date and time, never "Today"', () {
      expect(formatDate(DateTime(2026, 5, 29, 10, 0)), '29.05.26 10:00');
      expect(formatDate(DateTime(2026, 5, 29, 23, 59)), '29.05.26 23:59');
    });

    test('follows the pattern chosen in settings', () {
      DateTimeDisplay.pattern = 'yyyy-MM-dd HH:mm';
      expect(formatDate(DateTime(2026, 1, 5, 8, 3)), '2026-01-05 08:03');
      DateTimeDisplay.pattern = 'dd.MM.yyyy';
      expect(formatDate(DateTime(2026, 1, 5, 8, 3)), '05.01.2026');
    });

    test('supports 12-hour clocks and escaped literals', () {
      expect(
        formatDateTimePattern(DateTime(2026, 12, 10, 14, 5), 'hh:mm a'),
        '02:05 PM',
      );
      expect(
        formatDateTimePattern(
          DateTime(2026, 12, 10, 0, 0),
          "dd.MM.yyyy 'at' HH:mm",
        ),
        '10.12.2026 at 00:00',
      );
    });

    test('validates patterns', () {
      expect(isValidDateTimePattern('dd.MM.yy HH:mm'), isTrue);
      expect(isValidDateTimePattern('---'), isFalse);
      expect(isValidDateTimePattern("'dd'"), isFalse);
      expect(isValidDateTimePattern(''), isFalse);
    });
  });

  group('formatDateFull', () {
    test('formats today with time', () {
      final now = DateTime(2026, 5, 29, 14, 30);
      final date = DateTime(2026, 5, 29, 9, 5);
      expect(formatDateFull(date, now: now), 'Today at 09:05');
    });

    test('formats yesterday with time', () {
      final now = DateTime(2026, 5, 29, 14, 30);
      final date = DateTime(2026, 5, 28, 22, 45);
      expect(formatDateFull(date, now: now), 'Yesterday at 22:45');
    });

    test('formats older date with time', () {
      final now = DateTime(2026, 5, 29, 14, 30);
      final date = DateTime(2026, 3, 15, 8, 3);
      expect(formatDateFull(date, now: now), '2026-03-15 at 08:03');
    });
  });

  group('formatDuration', () {
    test('formats seconds', () {
      expect(formatDuration(const Duration(seconds: 3)), '3s');
      expect(formatDuration(const Duration(seconds: 0)), '0s');
    });

    test('formats negative as 0s', () {
      expect(formatDuration(const Duration(seconds: -5)), '0s');
    });

    test('formats minutes and seconds', () {
      expect(formatDuration(const Duration(minutes: 2, seconds: 15)), '2m 15s');
    });

    test('formats hours and minutes', () {
      expect(formatDuration(const Duration(hours: 1, minutes: 30)), '1h 30m');
    });

    test('formats days and hours', () {
      expect(formatDuration(const Duration(days: 2, hours: 5)), '2d 5h');
    });
  });

  group('formatSpeed', () {
    test('formats zero speed', () {
      expect(formatSpeed(0), '0 B/s');
    });

    test('formats negative speed', () {
      expect(formatSpeed(-100), '0 B/s');
    });

    test('formats bytes per second', () {
      expect(formatSpeed(500), '500 B/s');
    });

    test('formats KB per second', () {
      expect(formatSpeed(1048576), '1.0 MB/s');
    });

    test('formats MB per second', () {
      expect(formatSpeed(10485760), '10.0 MB/s');
    });
  });
}
