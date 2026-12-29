import 'dart:io';

import 'package:crisp_cloud/providers/update_provider.dart';
import 'package:crisp_cloud/services/auto_update_service.dart';
import 'package:crisp_cloud/services/distribution_capabilities.dart';
import 'package:crisp_cloud/widgets/configurable_browser_menu.dart';
import 'package:crisp_cloud/widgets/storage_tools_settings.dart';
import 'package:crisp_cloud/widgets/update_banner.dart';
import 'package:crisp_cloud/widgets/update_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const build = String.fromEnvironment('CRISP_DISTRIBUTION');
  final desktop =
      Platform.isLinux ||
      Platform.isWindows ||
      (Platform.isMacOS && build == 'github');

  test('only an explicit direct Mac build grants host access', () {
    for (final platform in [
      'macos',
      'ios',
      'android',
      'web',
      'linux',
      'windows',
      'unknown',
    ]) {
      for (final profile in [
        '',
        'unknown',
        'GitHub',
        'github ',
        'appstore',
        'github',
      ]) {
        final policy = DistributionCapabilities(platform, profile);
        final allowed =
            platform == 'linux' ||
            platform == 'windows' ||
            (platform == 'macos' && profile == 'github');
        for (final decision in [
          policy.canSpawnHostProcesses,
          policy.canUseExternalTools,
          policy.canInstallCli,
          policy.canMountExternalFilesystems,
        ]) {
          expect(decision, allowed, reason: '$platform ($profile)');
        }
        expect(policy.canUseExternalUpdater, allowed || platform == 'android');
        expect(
          policy.isAppleStore,
          platform == 'ios' || (platform == 'macos' && !allowed),
        );
      }
    }
    expect(currentDistribution.canSpawnHostProcesses, desktop);
  });

  test('imported layouts cannot reintroduce executable actions', () {
    for (final id in [
      'action:commandEntry',
      'workflow:externalEdit',
      'workflow:externalCompare',
      'workflow:externalComparisonTools',
      'workflow:externalEditingSessions',
      'workflow:customCommands',
      'user:saved',
    ]) {
      expect(browserCommandAllowed(id), desktop, reason: id);
    }
    expect(browserCommandAllowed('workflow:compareSelectedBytes'), isTrue);
    expect(browserCommandAllowed('workflow:mount'), isTrue);
  });

  testWidgets(
    'CLI installs follow profile while metadata recovery stays available',
    (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: Scaffold(body: StorageToolsSettings())),
        ),
      );
      expect(
        find.text('Command-line tools'),
        desktop ? findsOneWidget : findsNothing,
      );
      expect(find.text('Restore metadata from sidecar'), findsOneWidget);
    },
  );

  test(
    'saved nightly preference cannot override Store update restrictions',
    () async {
      SharedPreferences.setMockInitialValues({
        'update_auto_check': true,
        'update_channel': 'nightly',
      });
      var requests = 0;
      final service = AutoUpdateService(
        owner: 'test',
        repo: 'app',
        httpClient: MockClient((_) async {
          requests++;
          return http.Response('[]', 200);
        }),
      );
      await service.checkOnStartup();
      await service.getLatestStableRelease();
      await service.checkForUpdate(channel: UpdateChannel.nightly);
      expect(requests, desktop || Platform.isAndroid ? 3 : 0);
      if (currentDistribution.isAppleStore) {
        expect(await service.isAutoCheckEnabled(), isFalse);
        final info = UpdateInfo(
          version: '99',
          releaseNotes: '',
          downloadUrl: 'https://example.invalid/',
          publishedAt: DateTime.utc(2026),
          isPreRelease: false,
        );
        expect(
          service.installInstructions(info),
          isNot(contains(info.downloadUrl)),
        );
      }
    },
  );

  if (currentDistribution.isAppleStore) {
    testWidgets(
      'Store update UI never reads a stale release or opens an installer',
      (tester) async {
        var reads = 0;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              updateCheckProvider.overrideWith((ref) async {
                reads++;
                return null;
              }),
            ],
            child: const MaterialApp(
              home: Scaffold(
                body: Column(children: [UpdateBanner(), UpdateDialog()]),
              ),
            ),
          ),
        );
        await showUpdateDialog(tester.element(find.byType(UpdateBanner)));
        await tester.pumpAndSettle();
        expect(reads, 0);
        expect(find.byType(AlertDialog), findsNothing);
      },
    );
  }
}
