import 'dart:convert';
import 'dart:typed_data';

import 'package:crisp_cloud/services/dropbox_client_adapter.dart';
import 'package:crisp_cloud/services/dropbox_config_service.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Future<void> _withDropbox(
  Future<http.Response> Function(http.Request) respond,
  Future<void> Function(DropboxClientAdapter) testAdapter,
) async {
  final config = DropboxConfigService(
    configPath: '',
    secureStorage: InMemorySecureStorage(),
  );
  await config.saveCredentials({
    'app_key': 'fixture-app',
    'refresh_token': 'fixture-refresh',
  });

  var refreshes = 0;
  await http.runWithClient(
    () async {
      final adapter = DropboxClientAdapter(config: config);
      expect(await adapter.restoreCredentials(), isTrue);
      await testAdapter(adapter);
    },
    () => MockClient((request) async {
      expect(
        request.method,
        request.url.host == 'content.dropboxapi.com' ? 'GET' : 'POST',
      );
      if (request.url.path == '/oauth2/token') {
        expect(request.bodyFields['refresh_token'], 'fixture-refresh');
        refreshes++;
        return _response({
          'access_token': 'fixture-access-$refreshes',
          'expires_in': 3600,
        });
      }
      expect(
        request.headers['authorization'],
        'Bearer fixture-access-$refreshes',
      );
      return respond(request);
    }),
  );
}

http.Response _response(Object data) => http.Response(
  jsonEncode(data),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  test(
    'shared-folder pagination preserves mounted and unmounted metadata',
    () async {
      final calls = <String>[];
      await _withDropbox(
        (request) async {
          calls.add(request.url.path);
          if (request.url.path == '/2/sharing/list_folders') {
            expect(jsonDecode(request.body), {'limit': 100});
            return _response({
              'entries': [
                {
                  'name': 'Mounted',
                  'shared_folder_id': 'fixture-1',
                  'path_lower': '/mounted',
                  'access_type': {'.tag': 'editor'},
                },
              ],
              'cursor': 'share-cursor',
            });
          }
          expect(request.url.path, '/2/sharing/list_folders/continue');
          expect(jsonDecode(request.body), {'cursor': 'share-cursor'});
          return _response({
            'entries': [
              {
                'name': 'Unmounted',
                'shared_folder_id': 'fixture-2',
                'access_type': {'.tag': 'viewer'},
              },
            ],
          });
        },
        (adapter) async {
          expect(await adapter.listSharedFolders(), [
            {
              'name': 'Mounted',
              'sharedFolderId': 'fixture-1',
              'path': '/mounted',
              'accessType': 'editor',
            },
            {
              'name': 'Unmounted',
              'sharedFolderId': 'fixture-2',
              'accessType': 'viewer',
            },
          ]);
        },
      );
      expect(calls, [
        '/2/sharing/list_folders',
        '/2/sharing/list_folders/continue',
      ]);
    },
  );

  test(
    'file listing retains the Dropbox hash across a multi-block fixture',
    () async {
      const expectedHash =
          'd9a07742bea2c63e8f91388ca3fddc91db0070af2b6163e728b2e4fcfe1b1869';
      final data = Uint8List(4 * 1024 * 1024 + 3);
      for (var index = 0; index < data.length; index++) {
        data[index] = index % 251;
      }
      await _withDropbox(
        (request) async {
          if (request.url.path == '/2/files/list_folder') {
            expect(
              jsonDecode(request.body),
              containsPair('path', '/hash-fixture'),
            );
            return _response({
              'entries': <Object>[],
              'has_more': true,
              'cursor': 'file-cursor',
            });
          }
          if (request.url.path == '/2/files/download') {
            expect(jsonDecode(request.headers['dropbox-api-arg']!), {
              'path': '/hash-fixture/multi-block.bin',
            });
            return http.Response.bytes(
              data,
              200,
              headers: {
                'dropbox-api-result': jsonEncode({'size': data.length}),
              },
            );
          }
          expect(request.url.path, '/2/files/list_folder/continue');
          expect(jsonDecode(request.body), {'cursor': 'file-cursor'});
          return _response({
            'has_more': false,
            'entries': [
              {
                '.tag': 'file',
                'name': 'multi-block.bin',
                'id': 'id:file',
                'size': data.length,
                'content_hash': expectedHash,
              },
            ],
          });
        },
        (adapter) async {
          final result = await adapter.listPath('/hash-fixture');
          final downloaded = BytesBuilder(copy: false);
          await for (final chunk in adapter.downloadStream(
            '/hash-fixture/multi-block.bin',
          )) {
            downloaded.add(chunk);
          }
          expect(downloaded.length, data.length);
          expect(result['files'], [
            {
              'name': 'multi-block.bin',
              'uuid': 'id:file',
              'size': data.length,
              'content_hash': DropboxClientAdapter.computeContentHash(
                downloaded.takeBytes(),
              ),
            },
          ]);
        },
      );
    },
  );

  for (final (label, body) in [('empty', ''), ('JSON null', 'null')]) {
    test(
      'mount enters the namespace and refresh-safe unmount accepts $label',
      () async {
        var mounted = false;
        var unmountRequests = 0;
        await _withDropbox(
          (request) async {
            switch (request.url.path) {
              case '/2/sharing/mount_folder':
                expect(jsonDecode(request.body), {
                  'shared_folder_id': 'fixture-share',
                });
                mounted = true;
                return _response({
                  'shared_folder_id': 'fixture-share',
                  'path_lower': '/fixture',
                });
              case '/2/sharing/unmount_folder':
                expect(jsonDecode(request.body), {
                  'shared_folder_id': 'fixture-share',
                });
                if (unmountRequests++ == 0) return http.Response('', 401);
                expect(
                  request.headers['authorization'],
                  'Bearer fixture-access-2',
                );
                mounted = false;
                return http.Response(body, 200);
              case '/2/files/list_folder':
                expect(
                  jsonDecode(request.body),
                  allOf(
                    containsPair('path', ''),
                    containsPair('include_mounted_folders', true),
                  ),
                );
                return _response({
                  'has_more': false,
                  'entries': [
                    if (mounted)
                      {'.tag': 'folder', 'name': 'Fixture', 'id': 'id:mounted'},
                  ],
                });
              default:
                fail('Unexpected mock endpoint ${request.url.path}');
            }
          },
          (adapter) async {
            expect((await adapter.listPath('/'))['folders'], isEmpty);
            await adapter.mountSharedFolder('fixture-share');
            expect((await adapter.listPath('/'))['folders'], [
              {'name': 'Fixture', 'uuid': 'id:mounted'},
            ]);
            await adapter.unmountSharedFolder('fixture-share');
            expect((await adapter.listPath('/'))['folders'], isEmpty);
          },
        );
        expect(unmountRequests, 2);
      },
    );
  }
}
