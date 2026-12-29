import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crisp_cloud/services/dropbox_client_adapter.dart';
import 'package:crisp_cloud/services/dropbox_config_service.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'provider_acceptance_config.dart';
import 'provider_fixture.dart';

String _setting(String name) =>
    Platform.environment['CC_ACCEPTANCE_DROPBOX_$name']?.trim() ?? '';

const _requests = {
  'api.dropboxapi.com': {
    '/2/files/list_folder',
    '/2/files/list_folder/continue',
    '/2/files/get_metadata',
    '/2/sharing/list_folders',
    '/2/sharing/list_folders/continue',
    '/2/sharing/mount_folder',
    '/2/sharing/unmount_folder',
  },
  'content.dropboxapi.com': {'/2/files/download'},
};

class _DropboxFixtureClient extends http.BaseClient {
  _DropboxFixtureClient(this.accountId, {required this.mountFixture});

  final String accountId;
  final bool mountFixture;
  final _client = http.Client();
  String? _verifiedAuthorization;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final url = request.url;
    final tokenRequest =
        url.host == 'api.dropboxapi.com' && url.path == '/oauth2/token';
    if (url.scheme != 'https' ||
        url.hasPort ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment ||
        request.method !=
            (url.host == 'content.dropboxapi.com' ? 'GET' : 'POST') ||
        (!tokenRequest &&
            !(_requests[url.host]?.contains(url.path) ?? false))) {
      throw const FixtureFailure('Unexpected Dropbox fixture API request.');
    }
    request.followRedirects = false;
    if (url.path.endsWith('/mount_folder') ||
        url.path.endsWith('/unmount_folder')) {
      final body = request is http.Request ? jsonDecode(request.body) : null;
      if (!mountFixture ||
          body is! Map ||
          body['shared_folder_id'] != _setting('SHARED_FOLDER_ID')) {
        throw const FixtureFailure('Dropbox fixture mount is not authorized.');
      }
    }

    if (!tokenRequest) {
      final authorization = request.headers['authorization'];
      if (authorization == null) {
        throw const FixtureFailure(
          'Dropbox fixture request lacks authentication.',
        );
      }
      if (_verifiedAuthorization != authorization) {
        final verify =
            http.Request(
                'POST',
                Uri.https('api.dropboxapi.com', '/2/users/get_current_account'),
              )
              ..followRedirects = false
              ..headers['Authorization'] = authorization
              ..headers['Content-Type'] = 'application/json'
              ..body = 'null';
        final account = await _client
            .send(verify)
            .then(http.Response.fromStream)
            .timeout(const Duration(seconds: 20));
        if (account.statusCode != 200) {
          throw const FixtureFailure(
            'Could not verify the Dropbox fixture account.',
          );
        }
        final data = jsonDecode(account.body);
        if (data is! Map || data['account_id'] != accountId) {
          throw const FixtureFailure(
            'Dropbox token belongs to a different account.',
          );
        }
        _verifiedAuthorization = authorization;
      }
    }
    return _client.send(request).timeout(const Duration(seconds: 20));
  }

  // package:http closes its temporary Client after every top-level request.
  // Keep the underlying connection alive through mount verification and cleanup.
  void dispose() => _client.close();
}

Future<void> _withDropbox(
  String phase,
  Future<void> Function(DropboxClientAdapter) work, {
  bool mountFixture = false,
}) => reportFixture(phase, () async {
  final client = _DropboxFixtureClient(
    _setting('ACCOUNT_ID'),
    mountFixture: mountFixture,
  );
  try {
    await http.runWithClient(() async {
      final config = DropboxConfigService(
        configPath: '',
        secureStorage: InMemorySecureStorage(),
      );
      await config.saveCredentials({
        'app_key': _setting('APP_KEY'),
        if (_setting('APP_SECRET').isNotEmpty)
          'app_secret': _setting('APP_SECRET'),
        'refresh_token': _setting('REFRESH_TOKEN'),
      });
      final adapter = DropboxClientAdapter(config: config);
      if (!await adapter.restoreCredentials()) {
        throw const FixtureFailure('Dropbox fixture authentication failed.');
      }
      await work(adapter);
    }, () => client);
  } finally {
    client.dispose();
  }
});

Future<Map<String, dynamic>> _sharedFixture(
  DropboxClientAdapter adapter,
) async {
  final matches = (await adapter.listSharedFolders()).where(
    (folder) => folder['sharedFolderId'] == _setting('SHARED_FOLDER_ID'),
  );
  if (matches.length != 1) {
    throw const FixtureFailure(
      'Expected one shared Dropbox folder with the configured fixture ID.',
    );
  }
  return matches.single;
}

Iterable<Map<String, dynamic>> _entries(
  Map<String, dynamic> listing,
  String kind,
) => (listing[kind] as List).cast<Map<String, dynamic>>();

void registerDropboxEnhancements() {
  final missing = [
    'APP_KEY',
    'REFRESH_TOKEN',
    'ACCOUNT_ID',
  ].where((name) => _setting(name).isEmpty);
  final baseSkip = Platform.environment['CC_ACCEPTANCE_MODE'] != 'remote'
      ? 'Set CC_ACCEPTANCE_MODE=remote to enable Dropbox remote acceptance.'
      : _setting('DISPOSABLE') != '1'
      ? 'Set CC_ACCEPTANCE_DROPBOX_DISPOSABLE=1 for a disposable Dropbox account.'
      : missing.isNotEmpty
      ? 'Set ${missing.map((name) => 'CC_ACCEPTANCE_DROPBOX_$name').join(', ')}.'
      : null;
  final shareSkip =
      baseSkip ??
      (_setting('SHARED_FOLDER_ID').isEmpty
          ? 'Set CC_ACCEPTANCE_DROPBOX_SHARED_FOLDER_ID for the shared-folder fixture.'
          : null);
  void registerCase(
    String description,
    String? skip,
    Future<void> Function() run,
  ) {
    test(description, () async {
      if (skip != null) {
        markTestSkipped(skip);
        return;
      }
      await run();
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  group('Dropbox shared folders — live', () {
    registerCase(
      'listSharedFolders returns list with metadata',
      shareSkip,
      () async {
        await _withDropbox('Dropbox shared-folder metadata', (adapter) async {
          final fixture = await _sharedFixture(adapter);
          expect(
            fixture['name'],
            isA<String>().having((name) => name.isNotEmpty, 'nonempty', isTrue),
          );
          expect(
            fixture['accessType'],
            isIn(['owner', 'editor', 'viewer', 'viewer_no_comment', 'other']),
          );
          if (fixture.containsKey('path')) {
            expect(fixture['path'], startsWith('/'));
          }
        });
      },
    );

    registerCase(
      'content_hash from listPath matches computeContentHash',
      baseSkip ??
          (_setting('HASH_FILE').isEmpty
              ? 'Set CC_ACCEPTANCE_DROPBOX_HASH_FILE to an existing disposable fixture file.'
              : null),
      () async {
        await _withDropbox('Dropbox fixture content hash', (adapter) async {
          final path = _setting('HASH_FILE');
          if (!p.posix.isAbsolute(path) ||
              path.endsWith('/') ||
              p.posix.normalize(path) != path ||
              path.contains('\u0000')) {
            throw const FixtureFailure(
              'Use an absolute normalized Dropbox fixture file path.',
            );
          }
          final files = _entries(
            await adapter.listPath(p.posix.dirname(path)),
            'files',
          );
          final entry = files.singleWhere(
            (entry) => entry['name'] == p.posix.basename(path),
          );
          final size = entry['size'];
          const maxSize = 16 * 1024 * 1024;
          if (size is! int || size <= 0 || size > maxSize) {
            throw const FixtureFailure(
              'Use a nonempty Dropbox fixture file no larger than 16 MiB.',
            );
          }
          expect(entry['content_hash'], matches(RegExp(r'^[a-f0-9]{64}$')));
          final bytes = BytesBuilder(copy: false);
          await for (final chunk
              in adapter
                  .downloadStream(path)
                  .timeout(const Duration(seconds: 20))) {
            if (bytes.length + chunk.length > size) {
              throw const FixtureFailure(
                'Dropbox fixture exceeded its listed size.',
              );
            }
            bytes.add(chunk);
          }
          expect(bytes.length, size);
          expect(
            DropboxClientAdapter.computeContentHash(bytes.takeBytes()),
            entry['content_hash'],
          );
        });
      },
    );

    registerCase(
      'mountSharedFolder adds folder to namespace',
      shareSkip ??
          (_setting('MOUNT_FIXTURE') != '1'
              ? 'Set CC_ACCEPTANCE_DROPBOX_MOUNT_FIXTURE=1 to mount the dedicated unmounted fixture.'
              : null),
      () async {
        await _withDropbox('Dropbox disposable shared-folder mount', (
          adapter,
        ) async {
          final fixture = await _sharedFixture(adapter);
          final id = fixture['sharedFolderId'] as String;
          final name = fixture['name'] as String;
          if (fixture.containsKey('path') ||
              !name.startsWith('crispcloud-acceptance-')) {
            throw const FixtureFailure(
              'Use an unmounted share named crispcloud-acceptance-*.',
            );
          }
          final root = await adapter.listPath('/');
          final entries = [
            ..._entries(root, 'folders'),
            ..._entries(root, 'files'),
          ];
          if (entries.any(
            (folder) => '${folder['name']}'.toLowerCase() == name.toLowerCase(),
          )) {
            throw const FixtureFailure(
              'A folder already occupies the Dropbox fixture mount name.',
            );
          }
          try {
            await adapter.mountSharedFolder(id);
            final mounted = await _sharedFixture(adapter);
            final path = mounted['path'];
            expect(path, isA<String>());
            final namespace = _entries(await adapter.listPath('/'), 'folders');
            expect(p.posix.dirname(path as String), '/');
            final metadata = await adapter.resolvePath(path);
            expect(metadata, isNotNull);
            expect(
              (metadata!['sharing_info'] as Map?)?['shared_folder_id'] ??
                  metadata['shared_folder_id'],
              id,
            );
            expect(
              namespace.any((folder) => folder['uuid'] == metadata['id']),
              isTrue,
            );
          } finally {
            // The preflight confirmed this exact dedicated share was unmounted.
            // Try cleanup even if Dropbox accepted the mount but its response failed.
            try {
              await adapter.unmountSharedFolder(id);
            } catch (_) {
              throw const FixtureFailure(
                'Could not unmount the dedicated Dropbox fixture during cleanup.',
              );
            }
            if ((await _sharedFixture(adapter)).containsKey('path')) {
              throw const FixtureFailure(
                'Dropbox fixture remains mounted after cleanup.',
              );
            }
          }
        }, mountFixture: true);
      },
    );
  });
}
