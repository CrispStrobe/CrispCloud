import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/provider_acceptance_config.dart';

void main() {
  test(
    'remote acceptance rejects absent, partial and second-only accounts',
    () {
      void check(Map<String, String> inputs) => checkRemoteAccounts(const [
        (['DAV_URL', 'DAV_USER'], ['DAV_SECOND_URL', 'DAV_SECOND_USER']),
        (['ALT_TOKEN'], ['ALT_SECOND_TOKEN']),
      ], (name) => inputs[name] ?? '');
      const primary = {'DAV_URL': 'https://dav.example', 'DAV_USER': 'alice'};
      check(primary);
      check({...primary, 'ALT_TOKEN': 'test'});
      for (final inputs in <Map<String, String>>[
        {},
        {'DAV_USER': 'alice'},
        {'ALT_SECOND_TOKEN': 'test'},
        {...primary, 'DAV_SECOND_USER': 'bob'},
        {...primary, 'DAV_URL': 'http://dav.example', 'ALT_TOKEN': 'test'},
      ]) {
        expect(() => check(inputs), throwsA(isA<FixtureFailure>()));
      }
    },
  );

  test('loopback and hosted endpoints cannot be interchanged', () {
    const local = 'http://127.0.0.1:4823';
    const hosted = 'https://example.test/nextcloud';
    expect(fixtureEndpoint(hosted, loopback: false), hosted);
    expect(fixtureEndpoint(local, loopback: true), local);
    for (final (url, loopback) in [
      (local, false),
      (hosted, true),
      ('http://127.0.0.1', true),
      ('https://alice:secret@example.test', false),
      ('$hosted?key=secret', false),
      ('$hosted#secret', false),
    ]) {
      expect(
        () => fixtureEndpoint(url, loopback: loopback),
        throwsA(
          isA<FixtureFailure>().having(
            (e) => e.message,
            'message',
            isNot(contains('secret')),
          ),
        ),
      );
    }
  });

  test(
    'Drive probe verifies the authenticated user without following redirects',
    () async {
      var status = 200;
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        expect(request.method, 'GET');
        expect(request.url.host, 'www.googleapis.com');
        expect(request.url.path, '/drive/v3/about');
        expect(request.url.queryParameters['fields'], 'user(emailAddress)');
        expect(request.followRedirects, isFalse);
        expect(request.headers['Authorization'], 'Bearer fixture');
        return http.Response(
          '{"user":{"emailAddress":"alice@example.test"}}',
          status,
        );
      });
      addTearDown(client.close);
      await verifyDriveTestAccount(client, 'fixture', 'Alice@example.test');
      await expectLater(
        verifyDriveTestAccount(client, 'fixture', 'bob@example.test'),
        throwsA(isA<FixtureFailure>()),
      );
      status = 302;
      await expectLater(
        verifyDriveTestAccount(client, 'fixture', 'alice@example.test'),
        throwsA(isA<FixtureFailure>()),
      );
      await expectLater(
        verifyDriveTestAccount(client, null, 'alice@example.test'),
        throwsA(isA<FixtureFailure>()),
      );
      expect(calls, 3);
    },
  );

  test(
    'hosted enhancement checks reject empty or partial fixture settings',
    () {
      void check(Map<String, String> settings) =>
          checkEnhancementAccounts((name) => settings[name] ?? '');
      const drive = {
        'GDRIVE_CLIENT_ID': 'client',
        'GDRIVE_REFRESH_TOKEN': 'fixture',
        'GDRIVE_EMAIL': 'test@example.test',
      };
      const dropbox = {
        'DROPBOX_APP_KEY': 'key',
        'DROPBOX_REFRESH_TOKEN': 'fixture',
        'DROPBOX_ACCOUNT_ID': 'account',
        'DROPBOX_HASH_FILE': '/file',
      };
      check(drive);
      check({...dropbox, 'DROPBOX_DISPOSABLE': '1'});
      for (final config in <Map<String, String>>[
        {},
        {...drive, 'GDRIVE_SHARED_ROOT_FILE_ID': 'file'},
        {...drive, 'ONEDRIVE_REFRESH_TOKEN': 'secret'},
        {...drive, 'S3_KEY': 'key'},
        dropbox,
        {...dropbox, 'DROPBOX_DISPOSABLE': '1', 'DROPBOX_MOUNT_FIXTURE': '1'},
      ]) {
        expect(() => check(config), throwsA(isA<FixtureFailure>()));
      }
    },
  );

  test(
    'OneDrive checks mail or UPN before writing and refuses redirects',
    () async {
      var status = 200;
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        expect(request.url.host, 'graph.microsoft.com');
        expect(request.url.path, '/v1.0/me');
        expect(
          request.url.queryParameters[r'$select'],
          'mail,userPrincipalName',
        );
        expect(request.followRedirects, isFalse);
        expect(request.headers['Authorization'], 'Bearer fixture');
        return http.Response(
          '{"mail":"a@example.test","userPrincipalName":"b@example.test"}',
          status,
        );
      });
      addTearDown(client.close);
      await verifyOneDriveTestAccount(client, 'fixture', 'A@example.test');
      await verifyOneDriveTestAccount(client, 'fixture', 'b@example.test');
      await expectLater(
        verifyOneDriveTestAccount(client, 'fixture', 'c@example.test'),
        throwsA(isA<FixtureFailure>()),
      );
      status = 302;
      await expectLater(
        verifyOneDriveTestAccount(client, 'fixture', 'a@example.test'),
        throwsA(isA<FixtureFailure>()),
      );
      await expectLater(
        verifyOneDriveTestAccount(client, null, 'a@example.test'),
        throwsA(isA<FixtureFailure>()),
      );
      expect(calls, 4);
    },
  );
}
