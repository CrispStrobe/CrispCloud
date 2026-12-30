import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'provider.dart';

/// Errors deliberately exclude remote bodies, URLs and credentials.
class DriveException implements Exception {
  final String message;
  final int? status;
  const DriveException(this.message, [this.status]);
  @override
  String toString() => status == null ? message : '$message (HTTP $status)';
}

abstract interface class OAuthTokenStore {
  Future<Map<String, dynamic>?> read();
  Future<void> write(Map<String, dynamic> value);

  /// Serializes read/refresh/write, including between CLI processes.
  Future<T> locked<T>(Future<T> Function() action);
}

class OAuthSession {
  final DriveProvider provider;
  final String clientId;
  final String? clientSecret;
  final OAuthTokenStore store;
  final http.Client client;
  final Duration requestTimeout;
  Future<String>? _refresh;
  bool _closed = false;

  OAuthSession({
    required this.provider,
    required this.clientId,
    this.clientSecret,
    required this.store,
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 60),
  }) : client = client ?? http.Client() {
    if (clientId.trim().isEmpty || clientId.contains('|')) {
      throw const DriveException(
        'A registered desktop application client ID is required. See docs/cli-oauth.md.',
      );
    }
    if (provider == DriveProvider.microsoft && clientSecret != null) {
      throw const DriveException(
        'OneDrive uses a public desktop client: do not supply a client secret.',
      );
    }
  }

  static String _random() => base64UrlEncode(
    List<int>.generate(32, (_) => Random.secure().nextInt(256)),
  ).replaceAll('=', '');

  /// Starts a single-use IPv4 loopback listener before presenting the URL.
  /// The caller decides how to present/open the system browser.
  Future<void> login(
    Future<void> Function(Uri) openBrowser, {
    Duration timeout = const Duration(minutes: 3),
  }) async {
    _checkOpen();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final state = _random();
    final verifier = _random();
    final redirect = Uri.parse(
      'http://${provider == DriveProvider.google ? '127.0.0.1' : 'localhost'}:${server.port}/callback',
    );
    final code = Completer<String>();
    final subscription = server.listen((request) async {
      final query = request.uri.queryParametersAll;
      final valid =
          request.method == 'GET' &&
          request.uri.path == '/callback' &&
          query['state']?.length == 1 &&
          query['state']!.single == state &&
          request.headers.value(HttpHeaders.hostHeader) == redirect.authority;
      request.response.headers
        ..contentType = ContentType.text
        ..set('Cache-Control', 'no-store')
        ..set('Referrer-Policy', 'no-referrer');
      if (!valid || code.isCompleted) {
        request.response.statusCode = HttpStatus.badRequest;
        request.response.write('Invalid OAuth callback.');
      } else if (query.containsKey('error')) {
        request.response.write('Authorization denied. Return to the terminal.');
        code.completeError(const DriveException('Authorization denied.'));
      } else if (query['code']?.length != 1 || query['code']!.single.isEmpty) {
        request.response.statusCode = HttpStatus.badRequest;
        request.response.write('Missing authorization code.');
      } else {
        request.response.write(
          'Authorization received. Return to the terminal.',
        );
        code.complete(query['code']!.single);
      }
      await request.response.close();
    });
    // Attach the timeout/error handler before opening a browser that may return
    // immediately (also important for deterministic HTTP fixtures).
    final result = code.future.timeout(
      timeout,
      onTimeout: () => throw const DriveException(
        'Authorization timed out. Run connect again.',
      ),
    );
    try {
      final uri = Uri.parse(provider.authorizationUrl).replace(
        queryParameters: {
          'client_id': clientId,
          'redirect_uri': redirect.toString(),
          'response_type': 'code',
          'scope': provider.scope,
          'state': state,
          'code_challenge': base64UrlEncode(
            sha256.convert(ascii.encode(verifier)).bytes,
          ).replaceAll('=', ''),
          'code_challenge_method': 'S256',
          if (provider == DriveProvider.google) ...{
            'access_type': 'offline',
            'prompt': 'consent',
          },
        },
      );
      // Await both futures so callback errors always have an error listener.
      final results = await Future.wait<Object?>([
        Future<void>.sync(() => openBrowser(uri)),
        result,
      ], eagerError: true);
      final tokens = await _exchange({
        'grant_type': 'authorization_code',
        'code': results[1] as String,
        'redirect_uri': redirect.toString(),
        'code_verifier': verifier,
      });
      if (tokens['refresh_token'] is! String ||
          (tokens['refresh_token'] as String).isEmpty) {
        throw const DriveException(
          'No refresh token received. Revoke this app grant and reconnect with offline access.',
        );
      }
      await store.locked(() async {
        _checkOpen();
        await store.write(_record(tokens));
      });
      _checkOpen();
    } finally {
      if (!code.isCompleted) {
        code.completeError(const DriveException('Authorization cancelled.'));
      }
      await subscription.cancel();
      await server.close(force: true);
    }
  }

  Map<String, dynamic> _record(
    Map<String, dynamic> tokens, [
    String? previousRefresh,
  ]) {
    final seconds = tokens['expires_in'];
    if (tokens['access_token'] is! String ||
        (tokens['access_token'] as String).isEmpty ||
        tokens['token_type']?.toString().toLowerCase() != 'bearer' ||
        seconds is! num ||
        seconds <= 0) {
      throw const DriveException('Invalid OAuth token response.');
    }
    final refresh = tokens['refresh_token'] ?? previousRefresh;
    if (refresh is! String || refresh.isEmpty) {
      throw const DriveException('Invalid OAuth refresh token response.');
    }
    return {
      'provider': provider.configType,
      'client_id': clientId,
      'access_token': tokens['access_token'],
      'refresh_token': refresh,
      'expires_at': DateTime.now()
          .toUtc()
          .add(Duration(seconds: seconds.toInt()))
          .toIso8601String(),
    };
  }

  Future<Map<String, dynamic>> _exchange(Map<String, String> fields) async {
    final request = http.Request('POST', Uri.parse(provider.tokenUrl))
      ..followRedirects = false
      ..bodyFields = {
        'client_id': clientId,
        if (clientSecret != null && clientSecret!.isNotEmpty)
          'client_secret': clientSecret!,
        if (provider == DriveProvider.microsoft) 'scope': provider.scope,
        ...fields,
      };
    final response = await send(request);
    if (response.statusCode != 200) {
      throw DriveException(
        'OAuth token exchange failed. Check the app registration or run connect again.',
        response.statusCode,
      );
    }
    return decodeObject(response);
  }

  Future<String> accessToken({String? rejectedToken}) async {
    _checkOpen();
    final pending = _refresh;
    if (pending != null) {
      final token = await pending;
      _checkOpen();
      // The pending lookup may have returned a cached token that this
      // request already received a 401 for.
      if (token != rejectedToken) return token;
      if (identical(_refresh, pending)) _refresh = null;
      return accessToken(rejectedToken: rejectedToken);
    }
    final future = store.locked(() async {
      _checkOpen();
      final saved = await store.read();
      _checkOpen();
      if (saved == null ||
          saved['provider'] != provider.configType ||
          saved['client_id'] != clientId) {
        throw const DriveException(
          'No matching OAuth credentials. Run connect for this provider.',
        );
      }
      final access = saved['access_token'] as String?;
      final expiry = DateTime.tryParse(saved['expires_at']?.toString() ?? '');
      if (access != null &&
          access.isNotEmpty &&
          access != rejectedToken &&
          expiry != null &&
          expiry.isAfter(DateTime.now().add(const Duration(seconds: 60)))) {
        return access;
      }
      final refresh = saved['refresh_token'] as String?;
      if (refresh == null || refresh.isEmpty) {
        throw const DriveException('No refresh token. Run connect again.');
      }
      final tokens = await _exchange({
        'grant_type': 'refresh_token',
        'refresh_token': refresh,
      });
      _checkOpen();
      final next = _record(tokens, refresh);
      // A rotated refresh token must reach durable storage before it is used.
      await store.write(next);
      return next['access_token'] as String;
    });
    _refresh = future;
    try {
      final token = await future;
      _checkOpen();
      return token;
    } finally {
      if (identical(_refresh, future)) _refresh = null;
    }
  }

  Future<http.Response> send(http.Request request) async {
    try {
      return await (() async => http.Response.fromStream(
        await client.send(request),
      ))().timeout(requestTimeout);
    } on DriveException {
      rethrow;
    } catch (_) {
      throw const DriveException('Provider request failed or timed out.');
    }
  }

  void _checkOpen() {
    if (_closed) throw const DriveException('OAuth session is closed.');
  }

  void close() {
    _closed = true;
    client.close();
  }
}

Map<String, dynamic> decodeObject(http.Response response) {
  try {
    return jsonDecode(response.body) as Map<String, dynamic>;
  } catch (_) {
    throw const DriveException('Invalid JSON response from provider.');
  }
}
