import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/models/file_view_configuration.dart';
import 'package:crisp_cloud/services/date_format_preference.dart';
import 'package:crisp_cloud/utils/formatters.dart';
import 'package:crisp_cloud/widgets/file_column_metrics.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late String previousPattern;

  setUp(() {
    previousPattern = DateTimeDisplay.pattern;
    DateTimeDisplay.pattern = defaultDateTimePattern;
  });

  tearDown(() => DateTimeDisplay.pattern = previousPattern);

  test('file-list dates are absolute and follow the active pattern', () {
    final date = DateTime(2026, 12, 10, 9, 12, 5);
    expect(formatDate(date), '10.12.26 09:12');

    DateTimeDisplay.pattern = 'yyyy-MM-dd';
    expect(formatDate(date), '2026-12-10');
  });

  test('date column renders the configured pattern', () {
    final column = FileColumnDefinition.defaults.firstWhere(
      (column) => column.kind == FileColumnKind.modified,
    );
    final file = FileItem(
      name: 'report.pdf',
      isFolder: false,
      updatedAt: DateTime(2026, 12, 10, 9, 12),
    );

    expect(column.displayValue(file), '10.12.26 09:12');
    expect(
      column.displayValue(file, datePattern: 'dd.MM.yyyy HH:mm:ss'),
      '10.12.2026 09:12:00',
    );
  });

  test('date format preference falls back to the default pattern', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await DateFormatPreference.read(), defaultDateTimePattern);

    await DateFormatPreference.write('yyyy-MM-dd');
    expect(await DateFormatPreference.read(), 'yyyy-MM-dd');

    // Garbage never reaches the file list.
    await DateFormatPreference.write('---');
    expect(await DateFormatPreference.read(), defaultDateTimePattern);
  });

  test('single-letter tokens drop leading zeros', () {
    final date = DateTime(2026, 1, 5, 7, 4, 3);
    expect(formatDateTimePattern(date, 'd.M.yy H:m:s'), '5.1.26 7:4:3');
    expect(formatDateTimePattern(date, 'dd.MM.yyyy HH:mm:ss'), '05.01.2026 07:04:03');
  });

  test('unknown letters and escaped text stay literal', () {
    final date = DateTime(2026, 1, 5, 7, 4);
    expect(formatDateTimePattern(date, "'Day' d"), 'Day 5');
    expect(formatDateTimePattern(date, 'd. M. yyyy (x)'), '5. 1. 2026 (x)');
  });

  test('the date column width default fits the default pattern', () {
    final column = FileColumnDefinition.defaults.firstWhere(
      (column) => column.kind == FileColumnKind.modified,
    );
    expect(column.defaultWidth, defaultDateColumnWidth);
    expect(FileViewConfiguration().widthFor(column), defaultDateColumnWidth);
  });

  test('the legacy 78 px date width migrates once per panel', () {
    expect(
      migrateLegacyDateColumnWidth(
        legacyDateColumnWidth,
        alreadyMigrated: false,
      ),
      defaultDateColumnWidth,
    );
    // A width the user chose after the migration is kept.
    expect(
      migrateLegacyDateColumnWidth(legacyDateColumnWidth, alreadyMigrated: true),
      legacyDateColumnWidth,
    );
    expect(
      migrateLegacyDateColumnWidth(90, alreadyMigrated: false),
      90,
    );
  });

  testWidgets('long values are abbreviated with two dots', (tester) async {
    late String fitted;
    const style = TextStyle(fontSize: 12, fontFamily: 'AppMono');
    await tester.pumpWidget(
      Builder(
        builder: (context) {
          fitted = abbreviateToWidth(
            '10.12.26 09:12',
            style: style,
            maxWidth: 60,
            textDirection: TextDirection.ltr,
            textScaler: MediaQuery.textScalerOf(context),
          );
          return const SizedBox.shrink();
        },
      ),
    );

    expect(fitted.endsWith(columnAbbreviation), isTrue);
    expect(fitted.length, lessThan('10.12.26 09:12'.length));
    final prefix = fitted.substring(
      0,
      fitted.length - columnAbbreviation.length,
    );
    expect('10.12.26 09:12'.startsWith(prefix), isTrue);
  });

  testWidgets('values that fit are left untouched', (tester) async {
    late String fitted;
    await tester.pumpWidget(
      Builder(
        builder: (context) {
          fitted = abbreviateToWidth(
            '10.12.26',
            style: const TextStyle(fontSize: 12, fontFamily: 'AppMono'),
            maxWidth: 400,
            textDirection: TextDirection.ltr,
            textScaler: MediaQuery.textScalerOf(context),
          );
          return const SizedBox.shrink();
        },
      ),
    );

    expect(fitted, '10.12.26');
  });
}
