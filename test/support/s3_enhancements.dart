import 'dart:io';

import 'package:crisp_cloud/services/s3_client_adapter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'provider_acceptance_config.dart';
import 'provider_fixture.dart';
import 's3_fixture.dart';

void registerS3Enhancements() {
  String value(String name) =>
      Platform.environment['CC_ACCEPTANCE_S3_$name'] ?? '';
  final mode = Platform.environment['CC_ACCEPTANCE_MODE'];
  final loopback = mode == 'loopback';
  const required = ['URL', 'BUCKET', 'KEY', 'SECRET'];
  const payload = [0, 1, 123, 254, 255];

  Future<http.Response> send(String method, String url) async {
    final client = http.Client();
    try {
      final request = http.Request(method, Uri.parse(url))
        ..followRedirects = false;
      if (method == 'PUT') request.bodyBytes = payload;
      return await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 30));
    } finally {
      client.close();
    }
  }

  void scenario(
    String description,
    Future<void> Function(S3ClientAdapter, String) run, {
    bool metadata = false,
    bool nested = false,
  }) {
    test(description, () async {
      if ((!loopback && mode != 'remote') ||
          required.every((k) => value(k).isEmpty)) {
        markTestSkipped(
          'Provide a disposable S3 bucket or use the loopback runner.',
        );
        return;
      }
      if (required.any((k) => value(k).isEmpty)) {
        throw const FixtureFailure(
          'Incomplete CC_ACCEPTANCE_S3 configuration.',
        );
      }
      if (metadata && (loopback || value('METADATA') != '1')) {
        markTestSkipped(
          'Set CC_ACCEPTANCE_S3_METADATA=1 on a bucket supporting SSE-S3 and STANDARD_IA.',
        );
        return;
      }
      await reportFixture(description, () async {
        final root = await Directory.systemTemp.createTemp('cc-s3-');
        addTearDown(() => root.delete(recursive: true));
        final client = await connectFixtureS3(
          root,
          endpoint: fixtureEndpoint(value('URL'), loopback: loopback),
          bucket: value('BUCKET'),
          key: value('KEY'),
          secret: value('SECRET'),
          region: value('REGION'),
        );
        final prefix = '/cc-${const Uuid().v4()}';
        final path = nested
            ? '$prefix/album + résumé (1)! %2F/photo.txt'
            : '$prefix photo + résumé (1)! %2F.txt';
        addTearDown(
          () => reportFixture('S3 cleanup for $path', () async {
            await client.deletePath(path);
            // resolvePath also returns null on transport failures. Require
            // an explicit not-found response to establish deletion.
            final response = await send(
              'GET',
              client.generatePresignedUrl(
                path,
                expires: const Duration(minutes: 2),
              ),
            );
            expect(response.statusCode, 404);
          }),
        );
        await run(client, path);
        if (loopback) {
          // A round trip through two identically mis-encoded URLs could
          // succeed while leaving the object under the wrong name.
          final listing = await client.listPath(
            path.substring(0, path.lastIndexOf('/') + 1),
          );
          expect(listing['files'], contains(containsPair('path', path)));
        }
      });
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  Future<http.Response> read(S3ClientAdapter client, String path) async {
    final response = await send(
      'GET',
      client.generatePresignedUrl(path, expires: const Duration(minutes: 2)),
    );
    expect(response.statusCode, 200);
    expect(response.bodyBytes, orderedEquals(payload));
    return response;
  }

  scenario(
    'S3 signed listings traverse two levels with literal percent and plus',
    (client, path) async {
      final parent = path.substring(0, path.lastIndexOf('/'));
      final first = parent.substring(0, parent.lastIndexOf('/'));
      await client.uploadFile(payload, 'photo.txt', parent);
      final album = await client.listPath(first);
      expect(album['folders'], contains(containsPair('path', '$parent/')));
      final listing = await client.listPath(parent);
      expect(listing['files'], contains(containsPair('path', path)));
      await read(client, path);
    },
    nested: true,
  );

  group('S3 presigned URL — live', () {
    scenario('presigned GET URL can be fetched with plain HTTP client', (
      client,
      path,
    ) async {
      await client.uploadFile(payload, path.substring(1), '/');
      if (loopback) {
        final unsigned = client.generatePresignedUrl(path).split('?').first;
        final denied = await send('GET', unsigned);
        // rclone 1.72 returns UnsupportedAlgorithm for a missing signature.
        if (denied.statusCode == 400) {
          expect(denied.body, contains('<Code>UnsupportedAlgorithm</Code>'));
        } else {
          expect(denied.statusCode, anyOf(401, 403));
        }
      }
      await read(client, path);
    });
    scenario('presigned PUT URL allows anonymous upload', (client, path) async {
      final url = client.generatePresignedUploadUrl(
        path,
        expires: const Duration(minutes: 2),
      );
      final response = await send('PUT', url);
      expect(response.statusCode, anyOf(200, 201, 204));
      expect(await client.downloadFileBytes(path), orderedEquals(payload));
    });
    scenario('SSE-S3 encrypted upload has encryption header in response', (
      client,
      path,
    ) async {
      client.encryption = S3Encryption.sseS3;
      await client.uploadFile(payload, path.substring(1), '/');
      final response = await read(client, path);
      expect(response.headers['x-amz-server-side-encryption'], 'AES256');
    }, metadata: true);
    scenario('storage class is applied to uploaded object', (
      client,
      path,
    ) async {
      client.storageClass = S3StorageClass.standardIa;
      await client.uploadFile(payload, path.substring(1), '/');
      final response = await read(client, path);
      expect(response.headers['x-amz-storage-class'], 'STANDARD_IA');
    }, metadata: true);
  });
}
