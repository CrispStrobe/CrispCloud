import 'dart:io';
import 'dart:typed_data';

import 'package:crisp_cloud/models/custom_toolbar_command.dart';
import 'package:crisp_cloud/models/external_edit_session.dart';
import 'package:crisp_cloud/models/storage_reference.dart';
import 'package:crisp_cloud/services/archive_external_packer_io.dart';
import 'package:crisp_cloud/services/archive_external_packer_types.dart';
import 'package:crisp_cloud/services/automation_engine.dart';
import 'package:crisp_cloud/services/automation_rule_service.dart';
import 'package:crisp_cloud/services/command_entry_service.dart';
import 'package:crisp_cloud/services/crisp_office_launcher.dart';
import 'package:crisp_cloud/services/external_comparison_service.dart';
import 'package:crisp_cloud/services/external_editor_service.dart';
import 'package:crisp_cloud/services/fuse_mount_service.dart';
import 'package:crisp_cloud/services/installed_office_converter.dart';
import 'package:crisp_cloud/services/macos_application_launcher.dart';
import 'package:crisp_cloud/services/toolbar_command_runner.dart';
import 'package:crisp_cloud/services/veracrypt_mount_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const profile = String.fromEnvironment('CRISP_DISTRIBUTION');
  final directMac = Platform.isMacOS && profile == 'github';
  final direct = directMac || Platform.isLinux || Platform.isWindows;

  test('host access follows the compiled profile without a receipt', () {
    final platform = direct ? Platform.operatingSystem : null;
    expect(const NativeCommandEntryHost().platform, platform);
    expect(const NativeExternalEditorHost().platform, platform);
    expect(const NativeExternalComparisonHost().platform, platform);
    expect(NativeArchiveExternalPackerEngine().platform, platform);
    expect(MacApplicationLauncher().supported, directMac);
    expect(CrispOfficeLauncher().supported, directMac);
    expect(FuseMountService.isSupported, direct);
    expect(VeraCryptMountService.isDesktopPlatform, direct);
  });

  if (direct) return;

  test('saved tools cannot probe or launch host executables', () async {
    const host = NativeCommandEntryHost();
    expect(host.searchPath, isEmpty);
    expect(await host.inspect(Platform.resolvedExecutable), isNull);
    expect(MacApplicationLauncher(supported: true).supported, isFalse);
    expect(CrispOfficeLauncher(supported: true).supported, isFalse);
    await expectLater(
      const NativeExternalEditorHost().launch('/no/tool', [], '/'),
      throwsA(
        isA<ExternalEditException>().having(
          (e) => e.failure,
          'failure',
          ExternalEditFailure.unsupported,
        ),
      ),
    );
    await expectLater(
      const NativeExternalComparisonHost().launch('/no/tool', [], '/'),
      throwsA(
        isA<ExternalComparisonException>().having(
          (e) => e.failure,
          'failure',
          ExternalComparisonFailure.unsupported,
        ),
      ),
    );
    expect(await NativeArchiveExternalPackerEngine().discover(), isEmpty);
    await expectLater(
      runArchiveExternalPackerProcess(
        ArchiveExternalPackerInvocation(
          executable: '/no/tool',
          arguments: [],
          directory: '/',
          environment: {},
          timeout: const Duration(seconds: 1),
        ),
      ),
      throwsA(
        isA<ArchiveExternalPackerException>().having(
          (e) => e.failure,
          'failure',
          ArchiveExternalPackerFailure.unsupportedPlatform,
        ),
      ),
    );
  });

  test(
    'installed Office conversion refuses even a saved installation',
    () async {
      expect(
        await discoverInstalledOfficeConverters(
          libreOfficeExecutable: '/no/tool',
        ),
        isEmpty,
      );
      await expectLater(
        convertWithInstalledOffice(
          bytes: Uint8List(0),
          sourceName: 'report.doc',
          installation: const InstalledOfficeInstallation(
            kind: InstalledOfficeKind.libreOffice,
            displayName: 'LibreOffice',
            executablePath: '/no/tool',
          ),
        ),
        throwsA(
          isA<InstalledOfficeConversionException>().having(
            (e) => e.code,
            'code',
            InstalledOfficeConversionErrorCode.unsupportedPlatform,
          ),
        ),
      );
    },
  );

  test(
    'restored commands fail before launch and record a failed rule',
    () async {
      await expectLater(
        RunningToolbarCommand.startPrepared(
          PreparedToolbarCommand('/no/tool', [], '/'),
          CommandInvocationContext(
            storage: const StorageReference(
              kind: 'local',
              provider: 'local',
              accountKey: 'fixture',
            ),
            currentPath: '/',
            selectedPaths: [],
            isCurrent: () => true,
          ),
          timeoutSeconds: 1,
          processStarter: (_, _, _) async => fail('Unexpected host process'),
        ),
        throwsUnsupportedError,
      );
      final engine = AutomationEngine(AutomationRuleService());
      addTearDown(engine.dispose);
      final rule = AutomationRule(
        id: 'command',
        name: 'Command',
        trigger: const EventTrigger(
          eventType: AutomationEventType.syncComplete,
        ),
        action: const RunCommandAction(command: '/no/tool'),
        createdAt: DateTime.utc(2026),
      );
      final result = await engine.executeRule(
        AutomationRule.fromJson(rule.toJson()),
        const TriggerContext(description: 'test'),
      );
      expect(result.status, AutomationStatus.failure);
      expect(result.error, contains('disabled in this edition'));
    },
  );

  test('saved system mounts remain intact and cannot be activated', () async {
    const saved = ['/no/mount\u001fLabel\u001fprovider\u001fwork:folder'];
    SharedPreferences.setMockInitialValues({'fuse_mounts_v1': saved});
    final mounts = FuseMountService();
    await mounts.loadPersistedMounts();
    expect(mounts.getMounts(), isEmpty);
    expect(availableMacMountBackends, isEmpty);
    await expectLater(
      mounts.mount(
        client: null,
        remotePath: 'work:folder',
        mountPoint: '/no/mount',
        macBackend: MacFuseBackend.rcloneNfs,
      ),
      throwsUnsupportedError,
    );
    await expectLater(
      mounts.performPlatformUnmount('/no/mount'),
      throwsUnsupportedError,
    );
    await expectLater(mounts.removeMount('/no/mount'), throwsUnsupportedError);
    expect(
      (await SharedPreferences.getInstance()).getStringList('fuse_mounts_v1'),
      saved,
    );
    final vera = VeraCryptMountService();
    expect(await vera.isVeraCryptInstalled(), isFalse);
    await expectLater(vera.listMounted(), throwsUnsupportedError);
  });
}
