import 'dart:io';
import 'dart:typed_data';

import 'package:crisp_cloud/models/operation_progress.dart';
import 'package:crisp_cloud/providers/multi_cloud_provider.dart';
import 'package:crisp_cloud/providers/transfer_provider.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:crisp_cloud/services/webdav_client_adapter.dart';
import 'package:crisp_cloud/services/webdav_config_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Both servers belong to tool/run_transfer_live_smoke.py. Never combine
/// independently configured live test accounts in a cross-provider transfer.
void loopbackCloudTransfer(
  CloudStorageClient Function() sftp,
  String Function() sftpPath,
) {
  test(
    'copy a nested SFTP tree to WebDAV and back via the multi-cloud queue',
    () async {
      final env = Platform.environment;
      final url = env['WEBDAV_URL']!;
      expect(Uri.parse(url).host, '127.0.0.1');
      expect(env['SFTP_HOST'], '127.0.0.1');
      final config = await Directory.systemTemp.createTemp('crisp-dav-');
      addTearDown(() => config.delete(recursive: true));
      final dav = WebDavClientAdapter(
        config: WebDavConfigService(
          configPath: config.path,
          secureStorage: InMemorySecureStorage(),
        ),
      );
      await dav.login('${env['WEBDAV_USER']}@$url', env['WEBDAV_PASSWORD']!);
      addTearDown(dav.logout);
      final davRoot = '/cross-${DateTime.now().microsecondsSinceEpoch}';
      await dav.createFolderPath(davRoot);
      addTearDown(() => dav.deletePath(davRoot));
      final src = '${sftpPath()}/outbound';
      final dst = '${sftpPath()}/returned';
      for (final folder in [src, '$src/tree', '$src/tree/empty', dst]) {
        await sftp().createFolderPath(folder);
      }
      final bytes = Uint8List.fromList(List.generate(65537, (i) => i % 251));
      await sftp().uploadFile(bytes, 'payload.bin', '$src/tree');
      final scope = ProviderContainer();
      addTearDown(scope.dispose);
      final multi = scope.read(multiCloudProvider);
      final queue = scope.read(transferProvider);
      multi.addConnection(
        id: 'ssh',
        label: 'SFTP',
        provider: CloudProvider.sftp,
        client: sftp(),
      );
      multi.addConnection(
        id: 'dav',
        label: 'WebDAV',
        provider: CloudProvider.webdav,
        client: dav,
      );
      Future<void> copy(
        String from,
        String source,
        String to,
        String target,
      ) async {
        Object? failure;
        await multi.transferBetweenClouds(
          source: multi.getConnection(from)!,
          sourcePath: source,
          target: multi.getConnection(to)!,
          targetPath: target,
          onFailure: (error) => failure = error,
        );
        expect(failure, isNull);
        final op = multi.activeTransfer!;
        expect(op.status, OperationStatus.completed, reason: op.errorMessage);
        expect(queue.savedJob(op.id)!.isFinished, isTrue);
      }

      await copy('ssh', src, 'dav', davRoot);
      expect(await dav.downloadFileBytes('$davRoot/tree/payload.bin'), bytes);
      await copy('dav', davRoot, 'ssh', dst);
      expect(await sftp().downloadFileBytes('$dst/tree/payload.bin'), bytes);
      expect(await sftp().resolvePath('$dst/tree/empty'), isNotNull);
      expect(queue.savedJobs, hasLength(2));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
