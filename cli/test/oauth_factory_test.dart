import 'package:crisp/adapters/cli_adapter_factory.dart';
import 'package:crisp/adapters/oauth_drive_adapter.dart';
import 'package:crisp/config/cli_config.dart';
import 'package:test/test.dart';

void main() {
  for (final type in ['gdrive', 'google-drive', 'onedrive']) {
    test('factory registers $type without starting login', () async {
      final adapter = createAdapter('fixture', {
        'type': type,
        'client_id': 'fixture-client',
        'token_file': '/unused-fixture-path/oauth/token.json',
      });
      expect(adapter, isA<OAuthDriveCliAdapter>());
      expect(
        adapter.providerName,
        type == 'onedrive' ? 'OneDrive' : 'Google Drive',
      );
      await adapter.dispose();
    });
  }
  test('missing OAuth configuration explains app registration', () {
    expect(
      () => createAdapter('fixture', {'type': 'onedrive'}),
      throwsA(
        isA<CliConfigException>().having(
          (e) => e.message,
          'message',
          contains('app registration'),
        ),
      ),
    );
  });
}
