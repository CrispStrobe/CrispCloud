import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/providers/core_providers.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:crisp_cloud/utils/formatters.dart';
import 'package:crisp_cloud/widgets/settings_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The preference round-trip is covered by `test/date_time_format_test.dart`;
/// these tests cover the Settings wiring (provider, live sample, validation).
void main() {
  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DateTimeDisplay.pattern = defaultDateTimePattern;
    container = ProviderContainer(
      overrides: [
        secureStorageProvider.overrideWithValue(InMemorySecureStorage()),
      ],
    );
  });

  tearDown(() {
    container.dispose();
    DateTimeDisplay.pattern = defaultDateTimePattern;
  });

  Future<void> openAppearance(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1100, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const SettingsDialog(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-page-appearance')));
    await tester.pumpAndSettle();
  }

  Future<void> submitPattern(WidgetTester tester, String pattern) async {
    await tester.enterText(
      find.byKey(const Key('settings_date_format_pattern')),
      pattern,
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  testWidgets('a preset updates the list pattern and the live example', (
    tester,
  ) async {
    await openAppearance(tester);
    expect(find.byKey(const Key('settings_date_format')), findsOneWidget);

    final dropdown = tester.widget<DropdownButton<String>>(
      find.byKey(const Key('settings_date_format_preset')),
    );
    dropdown.onChanged!('yyyy-MM-dd HH:mm');
    await tester.pumpAndSettle();

    expect(container.read(dateTimeFormatProvider), 'yyyy-MM-dd HH:mm');
    expect(DateTimeDisplay.pattern, 'yyyy-MM-dd HH:mm');
    expect(
      find.textContaining(
        'Example: Annual-Report-2026.pdf   ·   2.4 MB   ·   '
        '${formatDateTimePattern(DateTime.now(), 'yyyy-MM-dd HH:mm')}',
      ),
      findsOneWidget,
    );
    // The pattern field follows the chosen preset.
    final field = tester.widget<TextField>(
      find.byKey(const Key('settings_date_format_pattern')),
    );
    expect(field.controller!.text, 'yyyy-MM-dd HH:mm');
  });

  testWidgets('an invalid pattern is reported and never applied', (
    tester,
  ) async {
    await openAppearance(tester);
    await submitPattern(tester, '---');

    expect(
      find.text('Use at least one token such as MM or HH.'),
      findsOneWidget,
    );
    expect(container.read(dateTimeFormatProvider), defaultDateTimePattern);
    expect(DateTimeDisplay.pattern, defaultDateTimePattern);
  });

  testWidgets('a typed custom pattern is applied and joins the presets', (
    tester,
  ) async {
    await openAppearance(tester);
    await submitPattern(tester, 'yyyy/MM/dd HH:mm');

    expect(container.read(dateTimeFormatProvider), 'yyyy/MM/dd HH:mm');
    expect(DateTimeDisplay.pattern, 'yyyy/MM/dd HH:mm');
    final dropdown = tester.widget<DropdownButton<String>>(
      find.byKey(const Key('settings_date_format_preset')),
    );
    expect(
      dropdown.items!.map((item) => item.value),
      contains('yyyy/MM/dd HH:mm'),
    );
  });
}
