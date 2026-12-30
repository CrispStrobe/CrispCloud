// Deliberate relative imports: this boundary suite also runs from crisp_oauth
// without pulling the CLI native transport build hooks into OAuth CI.
// ignore_for_file: avoid_relative_lib_imports

import 'dart:io';

import 'package:crisp_oauth/crisp_oauth.dart';
import 'package:http/testing.dart';
import 'package:test/test.dart';

import '../lib/adapters/oauth_drive_adapter.dart';
import '../lib/config/cli_config.dart';
import '../lib/config/oauth_token_store.dart';
import '../../packages/crisp_oauth/test/oauth_test.dart'
    show MemoryStore, credentials, jsonResponse;

void main() {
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
      final path = '${directory.path}/oauth/token.json';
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
      final target = File('${directory.path}/target');
      await target.writeAsString('keep');
      final token = '${directory.path}/oauth/token.json';
      await Directory('${directory.path}/oauth').create();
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
