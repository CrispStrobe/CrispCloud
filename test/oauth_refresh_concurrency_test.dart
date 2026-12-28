import 'dart:async';
import 'dart:convert';

import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/dropbox_client_adapter.dart';
import 'package:crisp_cloud/services/dropbox_config_service.dart';
import 'package:crisp_cloud/services/gdrive_client_adapter.dart';
import 'package:crisp_cloud/services/gdrive_config_service.dart';
import 'package:crisp_cloud/services/onedrive_client_adapter.dart';
import 'package:crisp_cloud/services/onedrive_config_service.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

typedef _Account = ({
  CloudStorageClient adapter,
  Future<bool> Function() restore,
  Future<void> Function(Map<String, String>) save,
});

enum _Provider {
  dropbox,
  gdrive,
  onedrive;

  _Account open() {
    final secure = InMemorySecureStorage();
    switch (this) {
      case _Provider.dropbox:
        final config = DropboxConfigService(
          configPath: '',
          secureStorage: secure,
        );
        final client = DropboxClientAdapter(config: config);
        return (
          adapter: client,
          restore: client.restoreCredentials,
          save: config.saveCredentials,
        );
      case _Provider.gdrive:
        final config = GDriveConfigService(
          configPath: '',
          secureStorage: secure,
        );
        final client = GDriveClientAdapter(config: config);
        return (
          adapter: client,
          restore: client.restoreCredentials,
          save: config.saveCredentials,
        );
      case _Provider.onedrive:
        final config = OneDriveConfigService(
          configPath: '',
          secureStorage: secure,
        );
        final client = OneDriveClientAdapter(config: config);
        return (
          adapter: client,
          restore: client.restoreCredentials,
          save: config.saveCredentials,
        );
    }
  }

  Map<String, String> credentials(String account) => {
    this == _Provider.dropbox ? 'app_key' : 'client_id': 'app-$account',
    'refresh_token': 'refresh-$account',
    'email': '$account@example.test',
  };

  http.Response quota() => _response(switch (this) {
    _Provider.dropbox => {
      'used': 1,
      'allocation': {'.tag': 'individual', 'allocated': 3},
    },
    _Provider.gdrive => {
      'storageQuota': {'usage': '1', 'limit': '3'},
    },
    _Provider.onedrive => {
      'quota': {'used': 1, 'total': 3},
    },
  });
}

http.Response _response(Map<String, Object> json) =>
    http.Response(jsonEncode(json), 200);

http.Response _token(String token, {bool expired = false}) =>
    _response({'access_token': token, 'expires_in': expired ? 0 : 3600});

bool _isToken(http.Request request) => request.url.path.endsWith('/token');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final provider in _Provider.values) {
    group(provider.name, () {
      test(
        'overlapping expired requests share a refresh, including after failure',
        () async {
          final account = provider.open();
          await account.save(provider.credentials('a'));
          final started = Completer<void>();
          final failRefresh = Completer<void>();
          var exchanges = 0;
          var reads = 0;
          await http.runWithClient(
            () async {
              expect(await account.restore(), isTrue);
              final first = expectLater(
                account.adapter.getQuota(),
                throwsException,
              );
              await started.future;
              final second = expectLater(
                account.adapter.getQuota(),
                throwsException,
              );
              await Future<void>.delayed(Duration.zero);
              expect(exchanges, 2);
              failRefresh.complete();
              await Future.wait([first, second]);

              expect(await account.adapter.getQuota(), {'used': 1, 'total': 3});
              expect(exchanges, 3);
              expect(reads, 1);
            },
            () => MockClient((request) async {
              if (_isToken(request)) {
                switch (++exchanges) {
                  case 1:
                    return _token('expired', expired: true);
                  case 2:
                    started.complete();
                    await failRefresh.future;
                    return http.Response('retry later', 503);
                  default:
                    return _token('fresh');
                }
              }
              reads++;
              expect(request.headers['authorization'], 'Bearer fresh');
              return provider.quota();
            }),
          );
        },
      );

      test(
        'a delayed unauthorized response reuses the renewed token',
        () async {
          final account = provider.open();
          await account.save(provider.credentials('a'));
          final secondRead = Completer<void>();
          final rejectSecond = Completer<void>();
          var exchanges = 0;
          var oldReads = 0;
          await http.runWithClient(
            () async {
              expect(await account.restore(), isTrue);
              final first = account.adapter.getQuota();
              final second = account.adapter.getQuota();
              await secondRead.future;
              expect(await Future.any([first, second]), {
                'used': 1,
                'total': 3,
              });
              rejectSecond.complete();
              expect(await Future.wait([first, second]), [
                {'used': 1, 'total': 3},
                {'used': 1, 'total': 3},
              ]);
              expect(exchanges, 2);
            },
            () => MockClient((request) async {
              if (_isToken(request)) {
                return _token(++exchanges == 1 ? 'rejected' : 'fresh');
              }
              if (request.headers['authorization'] == 'Bearer rejected') {
                if (++oldReads == 1) {
                  await secondRead.future;
                } else {
                  secondRead.complete();
                  await rejectSecond.future;
                }
                return http.Response('unauthorized', 401);
              }
              expect(request.headers['authorization'], 'Bearer fresh');
              return provider.quota();
            }),
          );
        },
      );

      test('logout fences an in-flight credential restore', () async {
        final account = provider.open();
        await account.save(provider.credentials('a'));
        final started = Completer<void>();
        final reply = Completer<http.Response>();
        await http.runWithClient(
          () async {
            final restoring = account.restore();
            await started.future;
            await account.adapter.logout();
            reply.complete(_token('stale'));
            expect(await restoring, isFalse);
            expect(account.adapter.isAuthenticated, isFalse);
            expect(account.adapter.userId, isNull);
          },
          () => MockClient((request) async {
            expect(_isToken(request), isTrue);
            started.complete();
            return reply.future;
          }),
        );
      });

      test(
        'a new account starts its own refresh and ignores the old reply',
        () async {
          final account = provider.open();
          await account.save(provider.credentials('a'));
          final oldRefreshStarted = Completer<void>();
          final oldReply = Completer<http.Response>();
          final exchanged = <String>[];
          await http.runWithClient(
            () async {
              expect(await account.restore(), isTrue);
              final obsolete = expectLater(
                account.adapter.getQuota(),
                throwsStateError,
              );
              await oldRefreshStarted.future;
              await account.save(provider.credentials('b'));
              expect(await account.restore(), isTrue);
              expect(account.adapter.userId, 'b@example.test');

              oldReply.complete(_token('late-old-account'));
              await obsolete;
              expect(await account.adapter.getQuota(), {'used': 1, 'total': 3});
              expect(exchanged, ['refresh-a', 'refresh-a', 'refresh-b']);
            },
            () => MockClient((request) async {
              if (_isToken(request)) {
                final refresh = request.bodyFields['refresh_token']!;
                exchanged.add(refresh);
                if (refresh == 'refresh-b') return _token('new-account');
                if (exchanged.length == 1) {
                  return _token('expired-account', expired: true);
                }
                oldRefreshStarted.complete();
                return oldReply.future;
              }
              expect(request.headers['authorization'], 'Bearer new-account');
              return provider.quota();
            }),
          );
        },
      );
    });
  }
}
