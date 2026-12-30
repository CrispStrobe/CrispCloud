// Deliberate relative imports: this boundary suite also runs from crisp_oauth
// without pulling the CLI native transport build hooks into OAuth CI.
// ignore_for_file: avoid_relative_lib_imports

import 'dart:io';

import 'package:crisp_oauth/crisp_oauth.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import '../lib/adapters/bounded_download.dart';
import 'package:test/test.dart';

import '../lib/adapters/oauth_drive_adapter.dart';
import '../lib/config/cli_config.dart';
import '../lib/config/oauth_token_store.dart';
import '../../packages/crisp_oauth/test/oauth_test.dart'
    show MemoryStore, credentials, jsonResponse;

void main() {
  test(
    'misconfigured token paths cannot restrict unrelated directories',
    () async {
      final dir = await Directory.systemTemp.createTemp('config-test');
      addTearDown(() => dir.delete(recursive: true));
      for (final path in [
        'oauth/token.json',
        '${dir.path}/token.json',
        '${dir.path}/oauth/../token.json',
        '${dir.path}/oauth/settings.yaml',
      ]) {
        expect(() => FileOAuthTokenStore(path), throwsA(isA<DriveException>()));
      }
      expect(await dir.list().isEmpty, isTrue);
    },
  );
  for (final provider in DriveProvider.values) {
    test(
      '${provider.name} enforces CLI byte limits before and during download',
      () async {
        var known = true;
        var transfers = 0;
        final adapter = OAuthDriveCliAdapter(
          DriveClient(
            OAuthSession(
              provider: provider,
              clientId: 'fixture-client',
              store: MemoryStore(credentials(provider)),
              client: MockClient.streaming((request, _) async {
                if (request.url.queryParameters['alt'] == 'media' ||
                    request.url.host == 'fixture.1drv.com') {
                  transfers++;
                  return http.StreamedResponse(
                    Stream.fromIterable([
                      [1, 2],
                      [3],
                    ]),
                    200,
                  );
                }
                final item = {'id': 'id', 'name': 'file', if (known) 'size': 3};
                final body = provider == DriveProvider.google
                    ? {
                        'files': [item],
                      }
                    : request.url.query.isEmpty
                    ? item
                    : {
                        '@microsoft.graph.downloadUrl':
                            'https://fixture.1drv.com/file',
                      };
                return http.StreamedResponse(
                  Stream.value(jsonResponse(body).bodyBytes),
                  200,
                );
              }),
            ),
          ),
        );
        addTearDown(adapter.dispose);
        for (final hasSize in [true, false]) {
          known = hasSize;
          await expectLater(
            adapter.downloadBytesBounded('/file', maxBytes: 2),
            throwsA(isA<CliDownloadLimitException>()),
          );
          expect(transfers, hasSize ? 0 : 1);
        }
        expect(await adapter.downloadBytesBounded('/file', maxBytes: 3), [
          1,
          2,
          3,
        ]);
      },
    );
  }
  test(
    'CLI adapter maps metadata and closes injected HTTP transport',
    () async {
      final client = DriveClient(
        OAuthSession(
          provider: DriveProvider.google,
          clientId: 'fixture-client',
          store: MemoryStore(credentials(DriveProvider.google)),
          client: MockClient(
            (_) async => jsonResponse({
              'files': [
                {
                  'id': 'id',
                  'name': 'report',
                  'mimeType': 'application/octet-stream',
                  'size': '42',
                  'modifiedTime': '2026-12-30T00:00:00Z',
                },
              ],
            }),
          ),
        ),
      );
      final adapter = OAuthDriveCliAdapter(client);
      expect(adapter.providerName, 'Google Drive');
      final files = await adapter.list('/');
      expect(files.single.toJson(), {
        'name': 'report',
        'path': '/report',
        'type': 'file',
        'size': 42,
        'modified': '2026-12-30T00:00:00Z',
      });
      await adapter.dispose();
      await expectLater(
        adapter.stat('/report'),
        throwsA(isA<DriveException>()),
      );
    },
  );
  test('missing client ID gives registration guidance', () {
    expect(
      () => OAuthDriveCliAdapter.fromConfig(DriveProvider.microsoft, {}),
      throwsA(
        isA<CliConfigException>().having(
          (e) => e.message,
          'message',
          contains('client-id'),
        ),
      ),
    );
  });
  test(
    'token writes are private, atomic and serialize same-process instances',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'oauth-store-test',
      );
      addTearDown(() => directory.delete(recursive: true));
      // macOS may expose TMPDIR through /var, a symlink to /private/var.
      // The store deliberately rejects symlinked credential ancestors.
      final root = await directory.resolveSymbolicLinks();
      final path = '$root/oauth/token.json';
      final first = FileOAuthTokenStore(path),
          second = FileOAuthTokenStore(path);
      await first.locked(
        () => first.write({'count': 0, 'refresh_token': 'fixture'}),
      );
      await Future.wait(
        [first, second].map(
          (store) => store.locked(() async {
            final old = (await store.read())!;
            await Future<void>.delayed(const Duration(milliseconds: 5));
            await store.write({...old, 'count': (old['count'] as int) + 1});
          }),
        ),
      );
      expect((await first.read())!['count'], 2);
      if (!Platform.isWindows) {
        expect((await File(path).stat()).mode & 0x1ff, 0x180);
        expect(
          (await Directory('${directory.path}/oauth').stat()).mode & 0x1ff,
          0x1c0,
        );
      }
      expect(await Directory('${directory.path}/oauth').list().length, 2);
    },
  );
  test(
    'token storage rejects symbolic links without touching target',
    () async {
      if (Platform.isWindows) return;
      final directory = await Directory.systemTemp.createTemp(
        'oauth-symlink-test',
      );
      addTearDown(() => directory.delete(recursive: true));
      final root = await directory.resolveSymbolicLinks();
      final target = File('$root/target');
      await target.writeAsString('keep');
      final token = '$root/oauth/token.json';
      await Directory('$root/oauth').create();
      await Link(token).create(target.path);
      final store = FileOAuthTokenStore(token);
      await expectLater(
        store.locked(() => store.write({'secret': 'fixture'})),
        throwsA(isA<DriveException>()),
      );
      expect(await target.readAsString(), 'keep');
    },
  );
}
