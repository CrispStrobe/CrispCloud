import 'dart:convert';
import 'dart:io';

import 'package:crisp_cloud/services/onedrive_client_adapter.dart';
import 'package:crisp_cloud/services/onedrive_config_service.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'provider_acceptance_config.dart';
import 'provider_fixture.dart';

const _testTimeout = Timeout(Duration(minutes: 5));

String _setting(String key) =>
    Platform.environment['CC_ACCEPTANCE_ONEDRIVE_$key']?.trim() ?? '';

void registerOneDriveEnhancements() {
  group('OneDrive delta sync — live', () {
    test(
      'initial fetchDelta returns full enumeration with deltaToken',
      () => _withFixture((adapter, folder) async {
        final fileId = await _upload(adapter, folder, 'existing.txt');
        final folderMetadata = await adapter.resolvePath(folder);
        final folderId = folderMetadata?['id'];
        expect(folderId, isA<String>());

        final delta = await _initialDelta(adapter, fileId);
        expect(_token(delta), isNotEmpty);
        expect(
          _added(delta),
          containsAll([
            containsPair('uuid', folderId),
            allOf(
              containsPair('uuid', fileId),
              containsPair('name', 'existing.txt'),
              containsPair('type', 'file'),
              containsPair('parentId', folderId),
            ),
          ]),
        );
        expect(delta['deleted'], isNot(contains(fileId)));
      }),
      timeout: _testTimeout,
    );

    test(
      'subsequent fetchDelta with token returns only changes',
      () => _withFixture((adapter, folder) async {
        final unchanged = await _upload(adapter, folder, 'unchanged.txt');
        final baseline = await _initialDelta(adapter, unchanged);

        final created = await _upload(adapter, folder, 'created.txt');
        await _pollDelta(adapter, _token(baseline), (delta) {
          expect(
            _added(delta),
            isNot(contains(containsPair('uuid', unchanged))),
          );
          expect(delta['deleted'], isNot(contains(unchanged)));
          return _added(delta).any(
            (entry) =>
                entry['uuid'] == created &&
                entry['name'] == 'created.txt' &&
                entry['type'] == 'file',
          );
        });
      }),
      timeout: _testTimeout,
    );

    test(
      'fetchDelta deleted items are tracked',
      () => _withFixture((adapter, folder) async {
        final removed = await _upload(adapter, folder, 'removed.txt');
        final baseline = await _initialDelta(adapter, removed);

        await adapter.deletePath('$folder/removed.txt');
        await _pollDelta(adapter, _token(baseline), (delta) {
          final deleted = delta['deleted'] as List<String>;
          if (!deleted.contains(removed)) return false;
          expect(_added(delta), isNot(contains(containsPair('uuid', removed))));
          return true;
        });
      }),
      timeout: _testTimeout,
    );
  });
}

Future<void> _withFixture(
  Future<void> Function(OneDriveClientAdapter adapter, String folder) run,
) async {
  if (Platform.environment['CC_ACCEPTANCE_MODE'] != 'remote') {
    markTestSkipped('Set CC_ACCEPTANCE_MODE=remote for OneDrive acceptance.');
    return;
  }
  final missing = [
    for (final key in ['CLIENT_ID', 'REFRESH_TOKEN', 'EMAIL'])
      if (_setting(key).isEmpty) 'CC_ACCEPTANCE_ONEDRIVE_$key',
  ];
  if (missing.isNotEmpty) {
    markTestSkipped(
      'Set ${missing.join(', ')} for a disposable OneDrive account.',
    );
    return;
  }

  final config = OneDriveConfigService(
    configPath: '',
    secureStorage: InMemorySecureStorage(),
  );
  await config.saveCredentials({
    'client_id': _setting('CLIENT_ID'),
    'refresh_token': _setting('REFRESH_TOKEN'),
    if (_setting('CLIENT_SECRET').isNotEmpty)
      'client_secret': _setting('CLIENT_SECRET'),
  });
  final adapter = OneDriveClientAdapter(config: config);
  final folder = '/crispcloud-delta-${const Uuid().v4()}';
  var creationAttempted = false;
  var created = false;
  try {
    await reportFixture('OneDrive delta sync', () async {
      if (!await adapter.restoreCredentials()) {
        throw const FixtureFailure(
          'OneDrive refresh-token authentication failed.',
        );
      }
      final probe = http.Client();
      try {
        await verifyOneDriveTestAccount(
          probe,
          adapter.accessToken,
          _setting('EMAIL'),
        );
      } finally {
        probe.close();
      }
      expect(await adapter.resolvePath(folder), isNull);
      creationAttempted = true;
      await adapter.createFolderPath(folder);
      created = true;
      await run(adapter, folder);
    });
  } finally {
    try {
      if (creationAttempted) {
        await reportFixture('OneDrive cleanup for $folder', () async {
          if (created || await adapter.resolvePath(folder) != null) {
            await adapter.deletePath(folder);
            expect(await adapter.resolvePath(folder), isNull);
          }
        });
      }
    } finally {
      await adapter.logout();
    }
  }
}

Future<String> _upload(
  OneDriveClientAdapter adapter,
  String folder,
  String name,
) async {
  await adapter.uploadFile(
    utf8.encode('CrispCloud OneDrive delta'),
    name,
    folder,
  );
  final metadata = await adapter.resolvePath('$folder/$name');
  final id = metadata?['id'];
  expect(id, isA<String>());
  return id as String;
}

String _token(Map<String, dynamic> delta) {
  final token = delta['deltaToken'];
  expect(
    token is String && token.isNotEmpty,
    isTrue,
    reason: 'Graph did not return a continuation token.',
  );
  return token as String;
}

List<Map<String, dynamic>> _added(Map<String, dynamic> delta) =>
    delta['added'] as List<Map<String, dynamic>>;

Future<Map<String, dynamic>> _initialDelta(
  OneDriveClientAdapter adapter,
  String fixtureId,
) async {
  final clock = Stopwatch()..start();
  do {
    final delta = await adapter.fetchDelta();
    if (_added(delta).any((entry) => entry['uuid'] == fixtureId)) return delta;
    await Future<void>.delayed(const Duration(seconds: 2));
  } while (clock.elapsed < const Duration(seconds: 45));
  fail('OneDrive did not include the seeded file in a full delta enumeration.');
}

Future<void> _pollDelta(
  OneDriveClientAdapter adapter,
  String token,
  bool Function(Map<String, dynamic>) found,
) async {
  final clock = Stopwatch()..start();
  // Graph can report changes after a delay. Use each new cursor so unrelated
  // account changes are not replayed while waiting for the fixture's item.
  do {
    final delta = await adapter.fetchDelta(deltaToken: token);
    token = _token(delta);
    if (found(delta)) return;
    await Future<void>.delayed(const Duration(seconds: 2));
  } while (clock.elapsed < const Duration(seconds: 45));
  fail('OneDrive did not report the fixture change in the delta feed.');
}
