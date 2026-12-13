import 'dart:convert';

import 'package:crisp_storage/internxt.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  for (final valid in [true, false]) {
    test(
      'streamed copy ${valid ? 'publishes verified bytes' : 'rejects extra bytes'}',
      () async {
        final requests = <String>[];
        var readStarted = false;
        List<int>? ciphertext;
        final client = MockClient.streaming((request, body) async {
          final path = request.url.path;
          requests.add('${request.method} $path');
          Object response;
          if (path.endsWith('/start')) {
            expect(readStarted, isFalse);
            response = {
              'uploads': [
                {'url': 'https://objects.example/put', 'uuid': 'upload'},
              ],
            };
          } else if (path == '/put') {
            expect(request.headers['authorization'], isNull);
            expect(request.contentLength, 3);
            ciphertext = await body.toBytes();
            response = {};
          } else if (path.endsWith('/finish')) {
            final payload = jsonDecode(await body.bytesToString()) as Map;
            expect(
              payload['shards'].single['hash'],
              sha256.convert(ciphertext!).toString(),
            );
            response = {'id': 'network-file'};
          } else if (path == '/files') {
            final payload = jsonDecode(await body.bytesToString()) as Map;
            expect(payload['fileId'], 'network-file');
            response = {'uuid': 'registered'};
          } else if (path == '/files/registered/meta') {
            response = {
              'fileId': 'network-file',
              'bucket': '0123456789abcdef01234567',
              'size': 3,
              'folderUuid': 'root',
              'plainName': 'stage',
              'type': 'tmp',
            };
          } else {
            fail('Unexpected request $path');
          }
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode(response))),
            200,
          );
        });
        var pooledClients = 0;
        final pool = InternxtMoveHttpPool(
          createClient: () {
            pooledClients++;
            return client;
          },
        );
        addTearDown(pool.close);
        final session = InternxtTransferSession(
          driveUrl: 'https://drive.example',
          networkUrl: 'https://network.example',
          token: 'fixture-token',
          mnemonic:
              'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about',
          bucket: '0123456789abcdef01234567',
          rootFolder: 'root',
          bridgeUser: 'fixture-bridge',
          userIdForAuth: 'fixture-account',
          checkCurrent: () {},
          moveHttpPool: pool,
        );
        Stream<List<int>> source() async* {
          readStarted = true;
          yield [1, 2, 3];
          if (!valid) yield [4];
        }

        final transfer = InternxtStreamingTransfer(
          createSpool: (_, {expectedLength, maxBytes, checkpoint}) async =>
              fail('A native streamed copy must not spool'),
        );
        final upload = http.runWithClient(
          () => transfer.upload(
            session,
            source(),
            3,
            'stage.tmp',
            '/',
            streamSinglePart: true,
          ),
          () => client,
        );
        if (valid) {
          await upload;
          expect(ciphertext, hasLength(3));
          expect(requests, [
            'POST /v2/buckets/0123456789abcdef01234567/files/start',
            'PUT /put',
            'POST /v2/buckets/0123456789abcdef01234567/files/finish',
            'POST /files',
            'GET /files/registered/meta',
          ]);
        } else {
          await expectLater(upload, throwsStateError);
          expect(requests.map((request) => request.split(' ').last), [
            '/v2/buckets/0123456789abcdef01234567/files/start',
            '/put',
          ]);
        }
        expect(pooledClients, 1);
      },
    );
  }
}
