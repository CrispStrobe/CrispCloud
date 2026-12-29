@Tags(['live'])
import 'dart:io';
import 'dart:typed_data';

import 'support/live_transfer_contract.dart';
import 'support/loopback_cloud_transfer.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:crisp_cloud/services/sftp_client_adapter.dart';
import 'package:crisp_cloud/services/sftp_config_service.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';

/// Live integration tests for SFTP adapter.
/// Requires SFTP_HOST, SFTP_USER and either SFTP_PASSWORD or
/// SFTP_PRIVATE_KEY_FILE (an unencrypted key). Optionally SFTP_PORT (default 22).
///
/// Run with: flutter test --tags live --run-skipped test/sftp_live_test.dart
void main() {
  final host = Platform.environment['SFTP_HOST'];
  final user = Platform.environment['SFTP_USER'];
  final password = Platform.environment['SFTP_PASSWORD'];
  final keyFile = Platform.environment['SFTP_PRIVATE_KEY_FILE'];
  final port = Platform.environment['SFTP_PORT'] ?? '22';

  if (host == null || user == null || (password == null && keyFile == null)) {
    test(
      'SKIPPED: SFTP_HOST, SFTP_USER, and SFTP_PASSWORD not set',
      () {},
      skip: 'Set SFTP env vars to run live tests',
    );
    return;
  }

  late SFTPClientAdapter adapter;
  late String testDir;
  late Directory configDir;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    configDir = await Directory.systemTemp.createTemp('crispcloud_sftp_live_');
    final config = SFTPConfigService(
      configPath: configDir.path,
      secureStorage: InMemorySecureStorage(),
    );
    adapter = SFTPClientAdapter(config: config);
    // The host is the operator's own test server, reached by address.
    adapter.confirmHostKey = (_, _) async => true;

    final identity = '$user@$host:$port';
    if (keyFile != null) {
      await adapter.loginWithPrivateKey(
        identity,
        await File(keyFile).readAsString(),
        null,
      );
    } else {
      await adapter.login(identity, password!);
    }

    final base = Platform.environment['SFTP_TEST_ROOT'] ?? '/tmp';
    testDir =
        '$base/crispcloud_sftp_test_${DateTime.now().millisecondsSinceEpoch}';
    await adapter.createFolderPath(testDir);
  });

  tearDownAll(() async {
    try {
      await adapter.deletePath(testDir);
    } catch (_) {}
    await adapter.logout();
    await configDir.delete(recursive: true);
  });

  liveTransferContract(() => adapter, () => testDir);
  if (Platform.environment['CRISPCLOUD_TRANSFER_FIXTURE'] == 'loopback') {
    loopbackCloudTransfer(() => adapter, () => testDir);
  }

  test('login succeeds', () {
    expect(adapter.isAuthenticated, isTrue);
    expect(adapter.providerName, equals('SFTP'));
  });

  test(
    'server login directory resolves independently of storage root',
    () async {
      final home = await adapter.loginDirectory();
      expect(home, startsWith('/'));
      expect(adapter.rootPath, '/');
      if (Platform.environment['CRISPCLOUD_TRANSFER_FIXTURE'] == 'loopback') {
        expect(home, Platform.environment['HOME']);
      }
    },
  );

  test('listPath returns folder contents', () async {
    final result = await adapter.listPath('/');
    expect(result.containsKey('folders'), isTrue);
    expect(result.containsKey('files'), isTrue);
  });

  test('upload and download round-trip', () async {
    final testData = Uint8List.fromList('SFTP round-trip test'.codeUnits);

    await adapter.uploadFile(testData, 'sftp_test.txt', testDir);

    final downloaded = await adapter.downloadFileBytes(
      '$testDir/sftp_test.txt',
    );
    expect(String.fromCharCodes(downloaded), equals('SFTP round-trip test'));
  });

  test('rename works', () async {
    final testData = Uint8List.fromList('rename test'.codeUnits);
    await adapter.uploadFile(testData, 'before_rename.txt', testDir);

    await adapter.renamePath('$testDir/before_rename.txt', 'after_rename.txt');

    final resolved = await adapter.resolvePath('$testDir/after_rename.txt');
    expect(resolved, isNotNull);
  });

  test('delete works', () async {
    final testData = Uint8List.fromList('delete test'.codeUnits);
    await adapter.uploadFile(testData, 'to_delete.txt', testDir);

    await adapter.deletePath('$testDir/to_delete.txt');

    final resolved = await adapter.resolvePath('$testDir/to_delete.txt');
    expect(resolved, isNull);
  });
}
