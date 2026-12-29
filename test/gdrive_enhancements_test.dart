import 'dart:convert';

import 'package:crisp_cloud/services/gdrive_client_adapter.dart';
import 'package:crisp_cloud/services/gdrive_config_service.dart';
import 'package:crisp_cloud/services/gdrive_operation_failure.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> run(
    Future<void> Function(GDriveClientAdapter) test,
    http.Response Function(http.Request) driveResponse,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final config = GDriveConfigService(
      configPath: '',
      secureStorage: InMemorySecureStorage(),
    );
    await config.saveCredentials({
      'client_id': 'fixture-client',
      'refresh_token': 'fixture-refresh',
    });
    final adapter = GDriveClientAdapter(config: config);
    await http.runWithClient(
      () async {
        expect(await adapter.restoreCredentials(), isTrue);
        await test(adapter);
      },
      () => MockClient((request) async {
        if (request.url == Uri.https('oauth2.googleapis.com', '/token')) {
          return _json({'access_token': 'fixture-access', 'expires_in': 3600});
        }
        expect(request.url.host, 'www.googleapis.com');
        expect(request.headers['authorization'], 'Bearer fixture-access');
        return driveResponse(request);
      }),
    );
  }

  test('shared drive enumeration reads paginated IDs and names', () async {
    final tokens = <String?>[];
    await run(
      (adapter) async {
        expect(await adapter.listSharedDrives(), [
          {'id': 'first', 'name': 'First drive'},
          {'id': 'second', 'name': 'Second drive'},
        ]);
        expect(tokens, [null, 'second-page']);
      },
      (request) {
        expect(request.method, 'GET');
        expect(request.url.path, '/drive/v3/drives');
        final token = request.url.queryParameters['pageToken'];
        tokens.add(token);
        return token == null
            ? _json({
                'drives': [
                  {'id': 'first', 'name': 'First drive'},
                ],
                'nextPageToken': 'second-page',
              })
            : _json({
                'drives': [
                  {'id': 'second', 'name': 'Second drive'},
                ],
              });
      },
    );
  });

  test(
    'shared drive root listing stays scoped and separates folders from files',
    () async {
      await run(
        (adapter) async {
          expect(await adapter.listSharedDrivePath('shared-fixture', '/'), {
            'folders': [
              {'name': 'Recordings', 'uuid': 'folder-id'},
            ],
            'files': [
              {'name': 'Report.txt', 'uuid': 'file-id', 'size': 25},
            ],
          });
        },
        (request) {
          expect(request.method, 'GET');
          expect(request.url.path, '/drive/v3/files');
          expect(
            request.url.queryParameters,
            containsPair('q', "'shared-fixture' in parents and trashed=false"),
          );
          expect(
            request.url.queryParameters,
            containsPair('driveId', 'shared-fixture'),
          );
          expect(request.url.queryParameters, containsPair('corpora', 'drive'));
          expect(
            request.url.queryParameters,
            containsPair('includeItemsFromAllDrives', 'true'),
          );
          expect(
            request.url.queryParameters,
            containsPair('supportsAllDrives', 'true'),
          );
          return _json({
            'files': [
              {
                'id': 'folder-id',
                'name': 'Recordings',
                'mimeType': 'application/vnd.google-apps.folder',
              },
              {
                'id': 'file-id',
                'name': 'Report.txt',
                'mimeType': 'text/plain',
                'size': '25',
              },
            ],
          });
        },
      );
    },
  );

  test(
    'star updates reach Drive and the starred listing includes shared items',
    () async {
      var starred = false;
      final updates = <bool>[];
      await run(
        (adapter) async {
          expect(await adapter.listStarredFiles(), isEmpty);
          await adapter.setStarred('probe-id', true);
          expect(await adapter.listStarredFiles(), [
            {'name': 'Probe.txt', 'uuid': 'probe-id', 'type': 'file'},
          ]);
          await adapter.setStarred('probe-id', false);
          expect(await adapter.listStarredFiles(), isEmpty);
          expect(updates, [true, false]);
        },
        (request) {
          expect(request.url.queryParameters['supportsAllDrives'], 'true');
          if (request.method == 'PATCH') {
            expect(request.url.path, '/drive/v3/files/probe-id');
            starred = (jsonDecode(request.body) as Map)['starred'] as bool;
            updates.add(starred);
            return _json({'id': 'probe-id', 'starred': starred});
          }
          expect(request.method, 'GET');
          expect(request.url.path, '/drive/v3/files');
          expect(
            request.url.queryParameters['q'],
            'starred=true and trashed=false',
          );
          expect(
            request.url.queryParameters['includeItemsFromAllDrives'],
            'true',
          );
          return _json({
            'files': [
              if (starred)
                {
                  'id': 'probe-id',
                  'name': 'Probe.txt',
                  'mimeType': 'text/plain',
                },
            ],
          });
        },
      );
    },
  );

  test('a rejected star update surfaces the Drive failure', () async {
    await run(
      (adapter) async {
        await expectLater(
          adapter.setStarred('probe-id', true),
          throwsA(
            isA<GDriveOperationFailure>().having(
              (failure) => failure.arguments['status'],
              'status',
              403,
            ),
          ),
        );
      },
      (request) {
        expect(request.method, 'PATCH');
        expect(request.url.path, '/drive/v3/files/probe-id');
        return http.Response('The account cannot change this file.', 403);
      },
    );
  });
}

http.Response _json(Map<String, Object> fields) => http.Response(
  jsonEncode(fields),
  200,
  headers: {'content-type': 'application/json'},
);
