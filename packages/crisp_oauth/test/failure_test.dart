import 'dart:async';
import 'dart:io';
import 'package:crisp_oauth/crisp_oauth.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'drive_test.dart' show fixture, googleItem, graphItem;
import 'oauth_test.dart' show MemoryStore, credentials, jsonResponse;

void main() {
  for (final provider in DriveProvider.values) {
    test(
      '${provider.name}: empty upload and existing-file overwrite',
      () async {
        var writes = 0;
        final client = fixture(provider, (request) async {
          final google = provider == DriveProvider.google;
          if (request.method == 'GET') {
            if (google) {
              return jsonResponse({
                'files': [googleItem('existing', 'empty')],
              });
            }
            if (request.url.path.endsWith('/root')) {
              return jsonResponse(graphItem('root', 'root', folder: true));
            }
            return jsonResponse(graphItem('existing', 'empty'));
          }
          writes++;
          expect(request.method, google ? 'PATCH' : 'PUT');
          expect(request.bodyBytes, isEmpty);
          if (google) {
            expect(request.url.queryParameters['uploadType'], 'media');
          }
          return jsonResponse({'id': 'existing'});
        });
        await client.upload([], 'empty', '/');
        expect(writes, 1);
      },
    );
    test('${provider.name}: rejected upload offset stops immediately', () async {
      var chunks = 0;
      final client = fixture(provider, (request) async {
        final google = provider == DriveProvider.google;
        if (request.method == 'GET') {
          if (google) return jsonResponse({'files': []});
          return request.url.path.endsWith('/root')
              ? jsonResponse(graphItem('root', 'root', folder: true))
              : jsonResponse({}, 404);
        }
        if (request.method == 'POST') {
          return google
              ? http.Response(
                  '{}',
                  200,
                  headers: {
                    'location':
                        'https://www.googleapis.com/upload/drive/v3/files?upload_id=test',
                  },
                )
              : jsonResponse({
                  'uploadUrl': 'https://fixture.up.1drv.com/session',
                });
        }
        chunks++;
        return google
            ? http.Response('', 308, headers: {'range': 'bytes=0-9'})
            : jsonResponse({
                'nextExpectedRanges': ['10-'],
              }, 202);
      });
      await expectLater(
        client.upload(List.filled(10 * 1024 * 1024 + 1, 0), 'file', '/'),
        throwsA(
          isA<DriveException>().having(
            (e) => e.message,
            'message',
            contains('offset'),
          ),
        ),
      );
      expect(chunks, 1);
    });
    test('${provider.name}: move refuses an existing destination', () async {
      final client = fixture(provider, (request) async {
        expect(request.method, 'GET');
        return provider == DriveProvider.google
            ? jsonResponse({
                'files': [googleItem('id', 'file')],
              })
            : jsonResponse(graphItem('id', 'file'));
      });
      await expectLater(
        client.move('/source', '/target'),
        throwsA(
          isA<DriveException>().having(
            (e) => e.message,
            'message',
            contains('already exists'),
          ),
        ),
      );
    });
    test('${provider.name}: pagination cycle stops', () async {
      var requests = 0;
      final client = fixture(provider, (request) async {
        requests++;
        if (provider == DriveProvider.google) {
          return jsonResponse({'files': [], 'nextPageToken': 'same'});
        }
        if (request.url.path.endsWith('/root')) {
          return jsonResponse(graphItem('root', 'root', folder: true));
        }
        return jsonResponse({
          'value': [],
          '@odata.nextLink':
              'https://graph.microsoft.com/v1.0/me/drive/items/root/children',
        });
      });
      await expectLater(
        client.list('/'),
        throwsA(
          isA<DriveException>().having(
            (e) => e.message,
            'message',
            contains('Repeated'),
          ),
        ),
      );
      expect(requests, 2);
    });
  }
  test(
    'interrupted download keeps destination and removes staging file',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'oauth-interrupted',
      );
      addTearDown(() => directory.delete(recursive: true));
      final destination = File('${directory.path}/file');
      await destination.writeAsString('original');
      final client = DriveClient(
        OAuthSession(
          provider: DriveProvider.google,
          clientId: 'fixture-client',
          store: MemoryStore(credentials(DriveProvider.google)),
          client: MockClient.streaming((request, _) async {
            if (request.url.queryParameters['alt'] == 'media') {
              final stream = Stream<List<int>>.multi((controller) {
                controller.add([1, 2]);
                controller.addError(StateError('PRIVATE_URL'));
                controller.close();
              });
              return http.StreamedResponse(stream, 200);
            }
            return http.StreamedResponse(
              Stream.value(
                jsonResponse({
                  'files': [googleItem('id', 'file')],
                }).bodyBytes,
              ),
              200,
            );
          }),
        ),
      );
      addTearDown(client.close);
      await expectLater(
        client.downloadFile('/file', destination),
        throwsA(
          isA<DriveException>().having(
            (e) => e.toString(),
            'redacted',
            isNot(contains('PRIVATE_URL')),
          ),
        ),
      );
      expect(await destination.readAsString(), 'original');
      expect(await directory.list().length, 1);
    },
  );
  test('Google redirect strips bearer header on transfer host', () async {
    final client = fixture(DriveProvider.google, (request) async {
      if (request.url.host == 'fixture.googleusercontent.com') {
        expect(request.headers['authorization'], isNull);
        return http.Response.bytes([1, 2], 200);
      }
      if (request.url.queryParameters['alt'] == 'media') {
        return http.Response(
          '',
          302,
          headers: {
            'location': 'https://fixture.googleusercontent.com/content',
          },
        );
      }
      return jsonResponse({
        'files': [googleItem('id', 'file')],
      });
    });
    expect(await client.downloadBytes('/file'), [1, 2]);
  });
  test('malformed signed download URL stays redacted', () async {
    final client = fixture(
      DriveProvider.microsoft,
      (request) async => request.url.query.isEmpty
          ? jsonResponse(graphItem('id', 'file'))
          : jsonResponse({
              '@microsoft.graph.downloadUrl': 'https://[PRIVATE_SIGNED_URL',
            }),
    );
    await expectLater(
      client.downloadBytes('/file'),
      throwsA(
        isA<DriveException>().having(
          (e) => e.toString(),
          'redacted',
          isNot(contains('PRIVATE_SIGNED_URL')),
        ),
      ),
    );
  });
  test('Google native documents require an explicit export', () async {
    final client = fixture(
      DriveProvider.google,
      (_) async => jsonResponse({
        'files': [
          {
            ...googleItem('id', 'doc'),
            'mimeType': 'application/vnd.google-apps.document',
          },
        ],
      }),
    );
    await expectLater(client.downloadBytes('/doc'), throwsUnsupportedError);
  });
}
