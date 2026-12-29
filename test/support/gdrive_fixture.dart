import 'dart:io';

import 'package:crisp_cloud/services/gdrive_client_adapter.dart';
import 'package:crisp_cloud/services/gdrive_config_service.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:http/http.dart' as http;

import 'provider_acceptance_config.dart';

Future<GDriveClientAdapter> connectFixtureDrive(
  Directory root, {
  String prefix = 'GDRIVE',
}) async {
  String value(String name) =>
      Platform.environment['CC_ACCEPTANCE_$name'] ?? '';
  final config = GDriveConfigService(
    configPath: root.path,
    secureStorage: InMemorySecureStorage(),
  );
  await config.saveCredentials({
    'client_id': value('${prefix}_CLIENT_ID'),
    if (value('${prefix}_CLIENT_SECRET').isNotEmpty)
      'client_secret': value('${prefix}_CLIENT_SECRET'),
    'refresh_token': value('${prefix}_REFRESH_TOKEN'),
    'email': value('${prefix}_EMAIL'),
  });
  final client = GDriveClientAdapter(config: config);
  if (!await client.restoreCredentials()) {
    throw const FixtureFailure('Google Drive token refresh failed.');
  }
  final probe = http.Client();
  try {
    await verifyDriveTestAccount(
      probe,
      client.accessToken,
      value('${prefix}_EMAIL'),
    );
  } finally {
    probe.close();
  }
  // logout() revokes Google tokens. The fixture discards its in-memory
  // session without revoking the caller's test credential.
  return client;
}
