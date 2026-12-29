import 'package:crisp_cloud/services/s3_client_adapter.dart';
import 'package:crisp_cloud/services/s3_config_service.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<S3ClientAdapter> _adapter(String endpoint) async {
  final config = S3ConfigService(
    configPath: '',
    secureStorage: InMemorySecureStorage(),
  );
  await config.saveCredentials({
    'accessKey': 'fixture',
    'secretKey': 'fixture',
    'endpoint': endpoint,
    'bucket': 'fixture',
    'region': 'us-east-1',
  });
  final client = S3ClientAdapter(config: config);
  expect(await client.restoreCredentials(), isTrue);
  return client;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  const name = "résumé (1)!+%2F %20#?.txt";
  const encoded = 'r%C3%A9sum%C3%A9%20%281%29%21%2B%252F%20%2520%23%3F.txt';

  for (final (endpoint, prefix) in [
    ('https://s3.us-east-1.amazonaws.com', ''),
    ('https://store.example.test:9443/base', '/base/fixture'),
  ]) {
    test(
      'presigned GET and PUT preserve literal object names on $endpoint',
      () async {
        final client = await _adapter(endpoint);
        for (final url in [
          client.generatePresignedUploadUrl('/folder/$name'),
          client.generatePresignedUrl('/folder/$name'),
        ]) {
          final uri = Uri.parse(url);
          expect(uri.pathSegments.last, name);
          expect(uri.path, '$prefix/folder/$encoded');
          expect(uri.fragment, isEmpty);
        }
      },
    );
  }

  test(
    'encrypted uploads send the chosen storage class and exact key',
    () async {
      final client = await _adapter('https://store.example.test');
      client.encryption = S3Encryption.sseS3;
      client.storageClass = S3StorageClass.standardIa;
      await http.runWithClient(
        () => client.uploadFile([1, 2, 3], name, '/folder'),
        () => MockClient((request) async {
          expect(request.method, 'PUT');
          expect(request.headers['x-amz-server-side-encryption'], 'AES256');
          expect(request.headers['x-amz-storage-class'], 'STANDARD_IA');
          expect(request.url.path, '/fixture/folder/$encoded');
          return http.Response('', 200);
        }),
      );
    },
  );

  test('copy retains the literal source and destination keys', () async {
    final client = await _adapter('https://store.example.test');
    await http.runWithClient(
      () => client.copyPath('/src/$name', '/dst'),
      () => MockClient((request) async {
        expect(request.headers['x-amz-copy-source'], '/fixture/src/$encoded');
        expect(request.url.path, '/fixture/dst/$encoded');
        return http.Response('<CopyObjectResult/>', 200);
      }),
    );
  });
}
