import 'dart:io';

import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/l10n/panel_error_strings.dart';
import 'package:crisp_cloud/providers/error_provider.dart';
import 'package:crisp_cloud/services/app_bundle_integrity.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final launchedAt = DateTime(2026, 11, 29, 11, 47, 25);
  const executable = '/Applications/CrispCloud.app/Contents/MacOS/CrispCloud';

  AppBundleIntegrity integrity(DateTime? modified, {bool enabled = true}) =>
      AppBundleIntegrity(
        executable: executable,
        launchedAt: launchedAt,
        modified: (_) => modified,
        enabled: enabled,
      );

  group('AppBundleIntegrity', () {
    test('an executable built before launch is intact', () {
      expect(
        integrity(launchedAt.subtract(const Duration(minutes: 2)))
            .relaunchRequired,
        isFalse,
      );
    });

    test('a build finishing during launch is not a replacement', () {
      expect(
        integrity(launchedAt.add(const Duration(seconds: 2))).relaunchRequired,
        isFalse,
      );
    });

    test('a deleted or moved executable requires a relaunch', () {
      expect(integrity(null).relaunchRequired, isTrue);
    });

    test('an executable replaced after launch requires a relaunch', () {
      expect(
        integrity(launchedAt.add(const Duration(hours: 3))).relaunchRequired,
        isTrue,
      );
    });

    test('platforms without on-disk code identity never report it', () {
      expect(integrity(null, enabled: false).relaunchRequired, isFalse);
      expect(
        AppBundleIntegrity(
          executable: '',
          launchedAt: launchedAt,
          modified: (_) => null,
        ).relaunchRequired,
        isFalse,
      );
    });

    test('the default probe reads the real file system', () async {
      final dir = await Directory.systemTemp.createTemp('bundle_integrity');
      addTearDown(() => dir.delete(recursive: true));
      final binary = File('${dir.path}/CrispCloud')..writeAsStringSync('x');
      final launched = DateTime.now().add(const Duration(minutes: 1));
      final check = AppBundleIntegrity(
        executable: binary.path,
        launchedAt: launched,
      );
      expect(check.relaunchRequired, isFalse);
      binary.deleteSync();
      expect(check.relaunchRequired, isTrue);
    });

    test('the current process is never flagged right after launch', () {
      AppBundleIntegrity.recordLaunch();
      expect(AppBundleIntegrity.current().relaunchRequired, isFalse);
    });
  });

  testWidgets('the relaunch message is localized in every locale', (
    tester,
  ) async {
    final seen = <String>{};
    for (final locale in AppLocalizations.supportedLocales) {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Builder(
            builder: (value) {
              context = value;
              return const SizedBox();
            },
          ),
        ),
      );
      final text = localizedPanelError(
        context,
        AppError('fallback', code: PanelErrorCode.relaunchRequired),
      );
      expect(text, isNot('fallback'), reason: '$locale');
      expect(text, contains('CrispCloud'), reason: '$locale');
      seen.add(text);
    }
    expect(seen, hasLength(AppLocalizations.supportedLocales.length));
  });
}
