import 'dart:io';

import 'package:crisp_cloud/services/s3_client_adapter.dart';
import 'package:crisp_cloud/services/s3_config_service.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'provider_acceptance_config.dart';
import 'provider_fixture.dart';

Future<S3ClientAdapter> connectFixtureS3(
  Directory root, {
  required String endpoint,
  required String bucket,
  required String key,
  required String secret,
  required String region,
}) async {
  final client = S3ClientAdapter(
    config: S3ConfigService(
      configPath: root.path,
      secureStorage: InMemorySecureStorage(),
    ),
    deltaCacheDirectory: '${root.path}/s3-delta',
  );
  addTearDown(() => reportFixture('S3 session cleanup', client.logout));
  if (!RegExp(r'^[a-z0-9][a-z0-9.-]*[a-z0-9]$').hasMatch(bucket) ||
      key.contains('@') ||
      endpoint.endsWith('/')) {
    throw const FixtureFailure(
      'Use a valid bucket name and endpoint without a trailing slash.',
    );
  }
  final regionQuery = Uri(
    queryParameters: {'region': region.isEmpty ? 'us-east-1' : region},
  ).query;
  await client.login('$key@$endpoint/$bucket?$regionQuery', secret);
  return client;
}
