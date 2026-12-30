import 'dart:async';
import 'dart:io';
import 'package:crisp_oauth/crisp_oauth.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'drive_test.dart' show fixture, googleItem, graphItem;
import 'oauth_test.dart' show MemoryStore, credentials, jsonResponse;

void main() {
  test('incomplete Google lookup cannot trigger file creation', () async {
    final methods = <String>[];
    final client = fixture(DriveProvider.google, (request) async {
      methods.add(request.method);
      return jsonResponse({'files': [], 'incompleteSearch': true});
    });
    await expectLater(
      client.upload([], 'new', '/'),
      throwsA(isA<DriveException>()),
    );
    expect(methods, ['GET']);
  });

  test('Google listings reject ambiguous names across pages', () async {
    final client = fixture(DriveProvider.google, (request) async {
      final first = !request.url.queryParameters.containsKey('pageToken');
      return jsonResponse({
        'files': [googleItem(first ? 'a' : 'b', 'same')],
        if (first) 'nextPageToken': 'b',
      });
    });
    await expectLater(client.list('/'), throwsA(isA<DriveException>()));
  });

  test(
    'OneDrive updates the resolved item even if the path is reused',
    () async {
      String? sessionPath;
      final client = fixture(DriveProvider.microsoft, (request) async {
        if (request.method == 'POST') {
          sessionPath = request.url.path;
          return jsonResponse({
            'uploadUrl': 'https://fixture.1drv.com/session',
          });
        }
        if (request.method == 'PUT') return jsonResponse({'id': 'original'});
        return jsonResponse(
          request.url.path.endsWith('/root')
              ? graphItem('root', 'root', folder: true)
              : graphItem('original', 'file'),
        );
      });
      await client.upload([1], 'file', '/');
      expect(sessionPath, '/v1.0/me/drive/items/original/createUploadSession');
    },
  );

  for (final provider in DriveProvider.values) {
    test(
      '${provider.name} detects silent truncation without Content-Length',
      () async {
        final dir = await Directory.systemTemp.createTemp('truncated');
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/file');
        await file.writeAsString('original');
        final client = DriveClient(
          OAuthSession(
            provider: provider,
            clientId: 'fixture-client',
            store: MemoryStore(credentials(provider)),
            client: MockClient.streaming((request, _) async {
              if (request.url.queryParameters['alt'] == 'media' ||
                  request.url.host == 'fixture.1drv.com') {
                return http.StreamedResponse(Stream.value([1, 2]), 200);
              }
              final data = provider == DriveProvider.google
                  ? {
                      'files': [googleItem('id', 'file')],
                    }
                  : request.url.query.isEmpty
                  ? graphItem('id', 'file')
                  : {
                      '@microsoft.graph.downloadUrl':
                          'https://fixture.1drv.com/file',
                    };
              return http.StreamedResponse(
                Stream.value(jsonResponse(data).bodyBytes),
                200,
              );
            }),
          ),
        );
        addTearDown(client.close);
        await expectLater(
          client.downloadFile('/file', file),
          throwsA(isA<DriveException>()),
        );
        await expectLater(
          client.downloadBytes('/file'),
          throwsA(isA<DriveException>()),
        );
        expect(await file.readAsString(), 'original');
        expect(await dir.list().length, 1);
      },
    );
  }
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
        return http.Response.bytes([1, 2, 3], 200);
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
    expect(await client.downloadBytes('/file'), [1, 2, 3]);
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
