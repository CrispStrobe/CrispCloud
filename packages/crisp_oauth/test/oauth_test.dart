import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crisp_oauth/crisp_oauth.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

class MemoryStore implements OAuthTokenStore {
  Map<String, dynamic>? value;
  MemoryStore([this.value]);
  @override
  Future<Map<String, dynamic>?> read() async => value;
  @override
  Future<void> write(Map<String, dynamic> next) async {
    value = next;
  }

  @override
  Future<T> locked<T>(Future<T> Function() action) => action();
}

Map<String, dynamic> credentials(
  DriveProvider provider, {
  bool expired = false,
}) => {
  'provider': provider.configType,
  'client_id': 'fixture-client',
  'access_token': 'fixture-access',
  'refresh_token': 'fixture-refresh',
  'expires_at': DateTime.now()
      .add(Duration(hours: expired ? -1 : 1))
      .toIso8601String(),
};
http.Response jsonResponse(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

void main() {
  test('a 401 never reuses a concurrently loaded cached token', () async {
    final session = OAuthSession(
      provider: DriveProvider.google,
      clientId: 'fixture-client',
      store: MemoryStore(credentials(DriveProvider.google)),
      client: MockClient(
        (request) async => jsonResponse({
          'access_token': 'renewed',
          'expires_in': 3600,
          'token_type': 'Bearer',
        }),
      ),
    );
    addTearDown(session.close);
    final cached = session.accessToken();
    final retry = session.accessToken(rejectedToken: 'fixture-access');
    expect(await cached, 'fixture-access');
    expect(await retry, 'renewed');
  });

  test('closing during a refresh discards a late exchange response', () async {
    final store = MemoryStore(credentials(DriveProvider.google, expired: true));
    final started = Completer<void>();
    final reply = Completer<http.Response>();
    final session = OAuthSession(
      provider: DriveProvider.google,
      clientId: 'fixture-client',
      store: store,
      client: MockClient((request) async {
        started.complete();
        return reply.future;
      }),
    );
    final failed = expectLater(
      session.accessToken(),
      throwsA(isA<DriveException>()),
    );
    await started.future;
    session.close();
    reply.complete(
      jsonResponse({
        'access_token': 'late',
        'refresh_token': 'late-refresh',
        'expires_in': 3600,
        'token_type': 'Bearer',
      }),
    );
    await failed;
    expect(store.value?['refresh_token'], 'fixture-refresh');
  });

  test(
    'browser failure or hanging opener releases loopback listener promptly',
    () async {
      for (final hangs in [false, true]) {
        final store = MemoryStore();
        final session = OAuthSession(
          provider: DriveProvider.google,
          clientId: 'fixture-client',
          store: store,
          client: MockClient((_) async => fail('No token exchange expected')),
        );
        addTearDown(session.close);
        late Uri redirect;
        final opener = Completer<void>();
        final login = session.login((uri) {
          redirect = Uri.parse(uri.queryParameters['redirect_uri']!);
          if (hangs) return opener.future;
          throw StateError('Browser unavailable');
        }, timeout: const Duration(milliseconds: 50));
        await expectLater(
          login.timeout(const Duration(seconds: 2)),
          throwsA(hangs ? isA<DriveException>() : isA<StateError>()),
        );
        expect(store.value, isNull);
        final server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          redirect.port,
        );
        await server.close(force: true);
        opener.complete();
      }
    },
  );

  for (final provider in DriveProvider.values) {
    test('${provider.name}: loopback login uses PKCE and state', () async {
      final store = MemoryStore();
      late Uri authorization;
      final session = OAuthSession(
        provider: provider,
        clientId: 'fixture-client',
        store: store,
        client: MockClient((request) async {
          expect(request.url.toString(), provider.tokenUrl);
          expect(request.followRedirects, isFalse);
          final form = request.bodyFields;
          expect(form['code'], 'fixture-code');
          expect(form['grant_type'], 'authorization_code');
          final challenge = base64UrlEncode(
            sha256.convert(ascii.encode(form['code_verifier']!)).bytes,
          ).replaceAll('=', '');
          expect(authorization.queryParameters['code_challenge'], challenge);
          return jsonResponse({
            'access_token': 'access',
            'refresh_token': 'refresh',
            'token_type': 'Bearer',
            'expires_in': 3600,
          });
        }),
      );
      addTearDown(session.close);
      await session.login((uri) async {
        authorization = uri;
        expect(uri.queryParameters['code_challenge_method'], 'S256');
        expect(uri.queryParameters['state']!.length, greaterThanOrEqualTo(43));
        final redirect = Uri.parse(uri.queryParameters['redirect_uri']!);
        expect(
          redirect.host,
          provider == DriveProvider.google ? '127.0.0.1' : 'localhost',
        );
        expect(
          (await http.get(
            redirect.replace(
              queryParameters: {'state': 'wrong', 'code': 'ignored'},
            ),
          )).statusCode,
          400,
        );
        expect(
          (await http.get(
            redirect.replace(
              path: '/wrong',
              queryParameters: {
                'state': uri.queryParameters['state']!,
                'code': 'ignored',
              },
            ),
          )).statusCode,
          400,
        );
        final result = await http.get(
          redirect.replace(
            queryParameters: {
              'state': uri.queryParameters['state']!,
              'code': 'fixture-code',
            },
          ),
        );
        expect(result.statusCode, 200);
        expect(result.headers['cache-control'], 'no-store');
      });
      expect(store.value!['refresh_token'], 'refresh');
      expect(await session.accessToken(), 'access');
    });
    test('${provider.name}: single-flight refresh persists rotation', () async {
      final store = MemoryStore(credentials(provider, expired: true));
      var calls = 0;
      final session = OAuthSession(
        provider: provider,
        clientId: 'fixture-client',
        store: store,
        client: MockClient((request) async {
          calls++;
          expect(request.bodyFields['refresh_token'], 'fixture-refresh');
          await Future<void>.delayed(const Duration(milliseconds: 5));
          return jsonResponse({
            'access_token': 'new-access',
            'refresh_token': 'rotated',
            'expires_in': 3600,
            'token_type': 'Bearer',
          });
        }),
      );
      addTearDown(session.close);
      expect(
        await Future.wait([session.accessToken(), session.accessToken()]),
        ['new-access', 'new-access'],
      );
      expect(calls, 1);
      expect(store.value!['refresh_token'], 'rotated');
    });
    test('${provider.name}: refresh preserves omitted refresh_token', () async {
      final store = MemoryStore(credentials(provider, expired: true));
      final session = OAuthSession(
        provider: provider,
        clientId: 'fixture-client',
        store: store,
        client: MockClient(
          (_) async => jsonResponse({
            'access_token': 'new',
            'expires_in': 3600,
            'token_type': 'Bearer',
          }),
        ),
      );
      addTearDown(session.close);
      await session.accessToken();
      expect(store.value!['refresh_token'], 'fixture-refresh');
    });
  }
  test('denial and timeout close listener without persisting', () async {
    for (final denial in [true, false]) {
      final store = MemoryStore();
      final session = OAuthSession(
        provider: DriveProvider.google,
        clientId: 'fixture-client',
        store: store,
        client: MockClient((_) async => fail('Token exchange must not run')),
      );
      late Uri redirect;
      await expectLater(
        session.login((uri) async {
          redirect = Uri.parse(uri.queryParameters['redirect_uri']!);
          if (denial) {
            await http.get(
              redirect.replace(
                queryParameters: {
                  'state': uri.queryParameters['state']!,
                  'error': 'access_denied',
                  'error_description': 'SENSITIVE',
                },
              ),
            );
          }
        }, timeout: const Duration(milliseconds: 200)),
        throwsA(
          isA<DriveException>().having(
            (e) => e.toString(),
            'redacted',
            isNot(contains('SENSITIVE')),
          ),
        ),
      );
      expect(store.value, isNull);
      final rebound = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        redirect.port,
      );
      await rebound.close(force: true);
      session.close();
    }
  });
  test('invalid_grant is redacted', () async {
    final session = OAuthSession(
      provider: DriveProvider.google,
      clientId: 'fixture-client',
      store: MemoryStore(credentials(DriveProvider.google, expired: true)),
      client: MockClient(
        (_) async => jsonResponse({
          'error': 'invalid_grant',
          'error_description': 'PRIVATE_REFRESH',
        }, 400),
      ),
    );
    addTearDown(session.close);
    await expectLater(
      session.accessToken(),
      throwsA(
        isA<DriveException>().having(
          (e) => e.toString(),
          'redacted',
          allOf(contains('connect'), isNot(contains('PRIVATE_REFRESH'))),
        ),
      ),
    );
  });
  test('tokens are bound to provider and client id', () async {
    final store = MemoryStore(credentials(DriveProvider.google));
    final session = OAuthSession(
      provider: DriveProvider.microsoft,
      clientId: 'fixture-client',
      store: store,
      client: MockClient((_) async => fail('No request allowed')),
    );
    addTearDown(session.close);
    await expectLater(session.accessToken(), throwsA(isA<DriveException>()));
    expect(
      () => OAuthSession(
        provider: DriveProvider.microsoft,
        clientId: '',
        store: store,
      ),
      throwsA(isA<DriveException>()),
    );
    expect(
      () => OAuthSession(
        provider: DriveProvider.microsoft,
        clientId: 'id',
        clientSecret: 'secret',
        store: store,
      ),
      throwsA(isA<DriveException>()),
    );
  });
}
