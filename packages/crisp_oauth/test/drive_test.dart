import 'dart:convert';
import 'dart:io';
import 'package:crisp_oauth/crisp_oauth.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'oauth_test.dart' show MemoryStore, credentials, jsonResponse;

Map<String, dynamic> googleItem(
  String id,
  String name, {
  bool folder = false,
}) => {
  'id': id,
  'name': name,
  'mimeType': folder
      ? 'application/vnd.google-apps.folder'
      : 'application/octet-stream',
  'size': '3',
};
Map<String, dynamic> graphItem(String id, String name, {bool folder = false}) =>
    {
      'id': id,
      'name': name,
      if (folder) 'folder': <String, dynamic>{},
      'size': 3,
    };
DriveClient fixture(
  DriveProvider provider,
  Future<http.Response> Function(http.Request) handler,
) {
  final client = DriveClient(
    OAuthSession(
      provider: provider,
      clientId: 'fixture-client',
      store: MemoryStore(credentials(provider)),
      client: MockClient(handler),
    ),
  );
  addTearDown(client.close);
  return client;
}

void main() {
  test('shared GUI helpers preserve name mapping, escaping and encoding', () {
    expect(
      GDriveNameCodec.toDrive(GDriveNameCodec.fromDrive(r'a/b\c')),
      r'a/b\c',
    );
    expect(escapeDriveQuery(r"a\b'c"), r"a\\b\'c");
    expect(
      graphDrivePath('/a #/%?.txt'),
      '/me/drive/root:/a%20%23/%25%3F.txt:',
    );
    expect(graphDrivePath('/'), '/me/drive/root');
    expect(() => drivePath('/a/../b'), throwsA(isA<DriveException>()));
  });
  test('Google listing follows pages and escapes path lookup', () async {
    var calls = 0;
    final client = fixture(DriveProvider.google, (request) async {
      calls++;
      expect(request.headers['authorization'], 'Bearer fixture-access');
      final query = request.url.queryParameters;
      if (query['q']!.contains('name=')) {
        expect(query['q'], contains(r"name='O\'Brien'"));
        return jsonResponse({
          'files': [googleItem('folder', "O'Brien", folder: true)],
        });
      }
      if (query['pageToken'] == null) {
        return jsonResponse({
          'files': [googleItem('1', 'a/b')],
          'nextPageToken': 'next',
        });
      }
      expect(query['pageToken'], 'next');
      return jsonResponse({
        'files': [googleItem('2', 'ü.txt')],
      });
    });
    expect((await client.list("/O'Brien")).map((e) => e.path), [
      "/O'Brien/a／b",
      "/O'Brien/ü.txt",
    ]);
    expect(calls, 3);
  });
  test('Google duplicate names fail before any mutation', () async {
    final client = fixture(DriveProvider.google, (request) async {
      expect(request.method, 'GET');
      return jsonResponse({
        'files': [googleItem('1', 'same'), googleItem('2', 'same')],
      });
    });
    await expectLater(
      client.delete('/same'),
      throwsA(
        isA<DriveException>().having(
          (e) => e.message,
          'message',
          contains('Ambiguous'),
        ),
      ),
    );
  });
  test('OneDrive refuses pagination off Graph', () async {
    var pages = 0;
    final client = fixture(DriveProvider.microsoft, (request) async {
      expect(request.url.host, 'graph.microsoft.com');
      if (request.url.path.endsWith('/root')) {
        return jsonResponse(graphItem('root', 'root', folder: true));
      }
      pages++;
      return jsonResponse({
        'value': [graphItem('$pages', '$pages.txt')],
        '@odata.nextLink': pages == 1
            ? 'https://graph.microsoft.com/v1.0/me/drive/items/root/children?page=2'
            : 'https://example.invalid/steal',
      });
    });
    await expectLater(client.list('/'), throwsA(isA<DriveException>()));
    expect(pages, 2);
  });
  test('OneDrive successful pagination includes every page', () async {
    final client = fixture(DriveProvider.microsoft, (request) async {
      if (request.url.path.endsWith('/root')) {
        return jsonResponse(graphItem('root', 'root', folder: true));
      }
      return request.url.query.isEmpty
          ? jsonResponse({
              'value': [graphItem('1', 'one')],
              '@odata.nextLink':
                  'https://graph.microsoft.com/v1.0/me/drive/items/root/children?page=2',
            })
          : jsonResponse({
              'value': [graphItem('2', 'two')],
            });
    });
    expect((await client.list('/')).map((e) => e.name), ['one', 'two']);
  });
  for (final provider in DriveProvider.values) {
    test(
      '${provider.name}: 401 refreshes once; 403 and 429 are errors',
      () async {
        var calls = 0, refreshes = 0, failure = 401;
        final client = fixture(provider, (request) async {
          if (request.url.toString() == provider.tokenUrl) {
            refreshes++;
            return jsonResponse({
              'access_token': 'new',
              'expires_in': 3600,
              'token_type': 'Bearer',
            });
          }
          calls++;
          return jsonResponse({'secret': 'PRIVATE'}, failure);
        });
        for (final status in [401, 403, 429]) {
          failure = status;
          await expectLater(
            client.stat('/file'),
            throwsA(
              isA<DriveException>()
                  .having((e) => e.status, 'status', status)
                  .having(
                    (e) => e.toString(),
                    'redacted',
                    isNot(contains('PRIVATE')),
                  ),
            ),
          );
        }
        expect(calls, 4);
        expect(refreshes, 1);
      },
    );
    test('${provider.name}: create parents, move and delete', () async {
      final items = <String, Map<String, dynamic>>{};
      final mutations = <String>[];
      final client = fixture(provider, (request) async {
        final google = provider == DriveProvider.google;
        if (request.method == 'GET') {
          if (google) {
            if (request.url.path.endsWith('/files/file-id')) {
              return jsonResponse({
                'parents': ['root'],
              });
            }
            final query = request.url.queryParameters['q']!;
            final name = RegExp("name='([^']+)'").firstMatch(query)?.group(1);
            return jsonResponse({
              'files': name == 'file'
                  ? [googleItem('file-id', 'file')]
                  : items[name] == null
                  ? []
                  : [items[name]],
            });
          }
          if (request.url.path.endsWith('/root')) {
            return jsonResponse(graphItem('root', 'root', folder: true));
          }
          final name = request.url.path.split('/').last.replaceAll(':', '');
          if (name == 'file') return jsonResponse(graphItem('file-id', 'file'));
          return items[name] == null
              ? jsonResponse({}, 404)
              : jsonResponse(items[name]!);
        }
        mutations.add(request.method);
        if (request.method == 'DELETE') return http.Response('', 204);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (request.method == 'POST') {
          final name = body['name'] as String;
          items[name] = google
              ? googleItem(name, name, folder: true)
              : graphItem(name, name, folder: true);
          return jsonResponse(items[name]!, 201);
        }
        if (body['trashed'] != true) {
          expect(body['name'], 'renamed');
          if (google) {
            expect(request.url.queryParameters['removeParents'], 'root');
          } else {
            expect(body['parentReference'], {'id': 'child'});
          }
        }
        return jsonResponse({});
      });
      await client.createDirectory('/parent/child');
      await client.move('/file', '/parent/child/renamed');
      await client.delete('/file');
      expect(mutations, [
        'POST',
        'POST',
        'PATCH',
        provider == DriveProvider.google ? 'PATCH' : 'DELETE',
      ]);
      await expectLater(client.delete('/'), throwsA(isA<DriveException>()));
      await expectLater(client.share('/file'), throwsUnsupportedError);
    });
    test('${provider.name}: bounded upload acknowledges every chunk', () async {
      const total = 10 * 1024 * 1024 + 3;
      var chunks = 0;
      final client = fixture(provider, (request) async {
        final google = provider == DriveProvider.google;
        if (request.method == 'GET') {
          if (google) return jsonResponse({'files': []});
          if (request.url.path.endsWith('/root')) {
            return jsonResponse(graphItem('root', 'root', folder: true));
          }
          return jsonResponse({}, 404);
        }
        if (request.method == 'POST') {
          return google
              ? http.Response(
                  '{}',
                  200,
                  headers: {
                    'location':
                        'https://www.googleapis.com/upload/drive/v3/files?upload_id=fixture',
                  },
                )
              : jsonResponse({
                  'uploadUrl': 'https://fixture.up.1drv.com/session',
                });
        }
        chunks++;
        expect(request.followRedirects, isFalse);
        expect(
          request.headers['authorization'],
          google ? 'Bearer fixture-access' : isNull,
        );
        expect(request.bodyBytes.length, chunks == 1 ? total - 3 : 3);
        expect(
          request.headers['content-range'],
          chunks == 1
              ? 'bytes 0-${total - 4}/$total'
              : 'bytes ${total - 3}-${total - 1}/$total',
        );
        return chunks == 2
            ? jsonResponse({'id': 'uploaded'}, 201)
            : google
            ? http.Response('', 308, headers: {'range': 'bytes=0-${total - 4}'})
            : jsonResponse({
                'nextExpectedRanges': ['${total - 3}-'],
              }, 202);
      });
      final progress = <int>[];
      await client.upload(
        List.filled(total, 42),
        'new.bin',
        '/',
        onProgress: (sent, _) => progress.add(sent),
      );
      expect(chunks, 2);
      expect(progress, [total - 3, total]);
    });
    test(
      '${provider.name}: binary download and atomic file replacement',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'oauth-download-test',
        );
        addTearDown(() => directory.delete(recursive: true));
        final client = fixture(provider, (request) async {
          if (request.url.host == 'fixture.files.1drv.com' ||
              request.url.queryParameters['alt'] == 'media') {
            if (provider == DriveProvider.microsoft) {
              expect(request.headers['authorization'], isNull);
            }
            return http.Response.bytes([0, 128, 255], 200);
          }
          if (provider == DriveProvider.google) {
            return jsonResponse({
              'files': [googleItem('file', 'file')],
            });
          }
          if (request.url.query.isNotEmpty) {
            return jsonResponse({
              '@microsoft.graph.downloadUrl':
                  'https://fixture.files.1drv.com/content',
            });
          }
          return jsonResponse(graphItem('file', 'file'));
        });
        expect(await client.downloadBytes('/file'), [0, 128, 255]);
        final destination = File('${directory.path}/download');
        await destination.writeAsString('old');
        await client.downloadFile('/file', destination);
        expect(await destination.readAsBytes(), [0, 128, 255]);
        expect(await directory.list().length, 1);
      },
    );
  }
  test('404 is absent', () async {
    final client = fixture(
      DriveProvider.microsoft,
      (_) async => jsonResponse({}, 404),
    );
    expect(await client.stat('/missing'), isNull);
  });
  test('preauthenticated download URL is checked before use', () async {
    final client = fixture(DriveProvider.microsoft, (request) async {
      expect(request.url.host, 'graph.microsoft.com');
      return request.url.query.isEmpty
          ? jsonResponse(graphItem('file', 'file'))
          : jsonResponse({
              '@microsoft.graph.downloadUrl': 'http://127.0.0.1/private',
            });
    });
    await expectLater(
      client.downloadBytes('/file'),
      throwsA(isA<DriveException>()),
    );
  });
}
