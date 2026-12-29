import 'dart:convert';

import 'package:crisp_cloud/services/onedrive_client_adapter.dart';
import 'package:crisp_cloud/services/onedrive_config_service.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _deltaPath = '/v1.0/me/drive/root/delta';
const _deltaUrl = 'https://graph.microsoft.com$_deltaPath';

http.Response _json(Map<String, Object?> body) =>
    http.Response(jsonEncode(body), 200);

Map<String, Object?> _file(String id, String name) => {
  'id': id,
  'name': name,
  'file': {
    'hashes': {'sha1Hash': 'fixture-hash', 'crc32Hash': 'fixture-crc'},
  },
  'size': 25,
  'parentReference': {'id': 'folder-id', 'path': '/drive/root:/Fixture'},
};

Future<void> _withAdapter(
  Future<void> Function(OneDriveClientAdapter adapter) run,
  http.Response Function(http.Request request) graph,
) async {
  final config = OneDriveConfigService(
    configPath: '',
    secureStorage: InMemorySecureStorage(),
  );
  await config.saveCredentials({
    'client_id': 'fixture-client',
    'refresh_token': 'fixture-refresh',
  });
  final adapter = OneDriveClientAdapter(config: config);
  addTearDown(adapter.logout);
  await http.runWithClient(
    () async {
      expect(await adapter.restoreCredentials(), isTrue);
      await run(adapter);
    },
    () => MockClient((request) async {
      if (request.url.host == 'login.microsoftonline.com') {
        expect(request.method, 'POST');
        expect(request.bodyFields['grant_type'], 'refresh_token');
        expect(request.bodyFields['refresh_token'], 'fixture-refresh');
        return _json({'access_token': 'fixture-access', 'expires_in': 3600});
      }
      expect(request.url.host, 'graph.microsoft.com');
      expect(request.url.path, _deltaPath);
      expect(request.method, 'GET');
      expect(request.headers['authorization'], 'Bearer fixture-access');
      return graph(request);
    }),
  );
}

void main() {
  test(
    'full enumeration follows the next link and returns the last cursor',
    () async {
      const next = '$_deltaUrl?skiptoken=fixture%2Bpage%2F2';
      const cursor = '$_deltaUrl?token=fixture%3Dinitial';
      final requests = <Uri>[];

      await _withAdapter(
        (adapter) async {
          final delta = await adapter.fetchDelta();
          expect(delta['deltaToken'], cursor);
          expect(delta['deleted'], isEmpty);
          expect(delta['added'], [
            {'uuid': 'folder-id', 'name': 'Fixture', 'type': 'folder'},
            {
              'uuid': 'existing',
              'name': 'existing.txt',
              'type': 'file',
              'size': 25,
              'parentId': 'folder-id',
              'parentPath': '/drive/root:/Fixture',
              'content_hash': 'fixture-hash',
              'crc32Hash': 'fixture-crc',
            },
          ]);
        },
        (request) {
          requests.add(request.url);
          if (requests.length == 1) {
            expect(
              request.url.queryParameters[r'$select']?.split(','),
              containsAll(['id', 'name', 'deleted', 'parentReference']),
            );
            return _json({
              'value': [
                {'id': 'folder-id', 'name': 'Fixture', 'folder': {}},
              ],
              '@odata.nextLink': next,
            });
          }
          expect(request.url, Uri.parse(next));
          return _json({
            'value': [_file('existing', 'existing.txt')],
            '@odata.deltaLink': cursor,
          });
        },
      );
      expect(requests, hasLength(2));
    },
  );

  test(
    'incremental pagination preserves cursor encoding and tombstones',
    () async {
      const cursor = '$_deltaUrl?token=fixture%2Bstart%2F1%3D';
      const next = '$_deltaUrl?skiptoken=fixture%2Bchanges%3D';
      const updated = '$_deltaUrl?token=fixture%2Bend%2F2%3D';
      final requests = <Uri>[];

      await _withAdapter(
        (adapter) async {
          final changes = await adapter.fetchDelta(deltaToken: cursor);
          expect(changes['deltaToken'], updated);
          expect(changes['added'], [
            allOf(
              containsPair('uuid', 'created'),
              containsPair('name', 'created.txt'),
            ),
          ]);
          expect(changes['deleted'], ['removed']);
        },
        (request) {
          requests.add(request.url);
          if (request.url == Uri.parse(cursor)) {
            // A delta page can contain only deletions.
            return _json({
              'value': [
                {
                  'id': 'removed',
                  'deleted': {'state': 'deleted'},
                },
              ],
              '@odata.nextLink': next,
            });
          }
          expect(request.url, Uri.parse(next));
          return _json({
            'value': [_file('created', 'created.txt')],
            '@odata.deltaLink': updated,
          });
        },
      );
      expect(requests, [Uri.parse(cursor), Uri.parse(next)]);
    },
  );
}
