// test/sftp_adapter_test.dart
//
// Unit tests for SftpCliAdapter: identity parsing and config construction.
// Does NOT make real network calls.

import 'package:test/test.dart';

import 'package:crisp/adapters/sftp_adapter.dart';
import 'package:crisp/config/cli_config.dart';

void main() {
  group('SftpCliAdapter.parseIdentity', () {
    test('parses user@host', () {
      final result = SftpCliAdapter.parseIdentity(
        'alice@my.server.com',
        'password',
      );
      expect(result['username'], equals('alice'));
      expect(result['host'], equals('my.server.com'));
      expect(result['port'], equals('22'));
      expect(result['password'], equals('password'));
    });

    test('parses user@host:port', () {
      final result = SftpCliAdapter.parseIdentity(
        'bob@example.com:2222',
        'secret',
      );
      expect(result['username'], equals('bob'));
      expect(result['host'], equals('example.com'));
      expect(result['port'], equals('2222'));
    });

    test('throws on missing @ separator', () {
      expect(
        () => SftpCliAdapter.parseIdentity('nohostseparator', 'pw'),
        throwsA(isA<CliConfigException>()),
      );
    });
  });

  group('SftpCliAdapter.fromConfig', () {
    test('constructs from valid config', () {
      final adapter = SftpCliAdapter.fromConfig({
        'type': 'sftp',
        'username': 'alice',
        'password': 'secret',
        'host': 'my.server.com',
        'port': '22',
      });
      expect(adapter.providerName, equals('SFTP'));
    });

    test('defaults port to 22 when missing', () {
      final adapter = SftpCliAdapter.fromConfig({
        'type': 'sftp',
        'username': 'alice',
        'password': 'secret',
        'host': 'my.server.com',
      });
      expect(adapter.providerName, equals('SFTP'));
    });

    test('throws on missing required fields', () {
      expect(
        () => SftpCliAdapter.fromConfig({'type': 'sftp', 'username': 'u'}),
        throwsA(isA<CliConfigException>()),
      );
    });
  });

  group('SftpCliAdapter.share', () {
    test('throws UnsupportedError', () async {
      final adapter = SftpCliAdapter(username: 'u', password: 'p', host: 'h');
      expect(
        () => adapter.share('/some/file'),
        throwsA(isA<UnsupportedError>()),
      );
    });
  });

  group('SftpCliAdapter path validation', () {
    late SftpCliAdapter adapter;

    setUp(() {
      // An invalid operation must fail before attempting this unused endpoint.
      adapter = SftpCliAdapter(
        username: 'unused',
        password: 'unused',
        host: '127.0.0.1',
        port: 1,
      );
    });
    tearDown(() => adapter.dispose());

    test(
      'upload rejects names that could escape the chosen directory',
      () async {
        for (final name in [
          '',
          '.',
          '..',
          '../escape.txt',
          'nested/file.txt',
          '/absolute.txt',
          'nul\u0000name',
        ]) {
          await expectLater(
            adapter.upload([1], name, '/uploads'),
            throwsFormatException,
          );
        }
      },
    );

    test('delete rejects root and dot entries before connecting', () async {
      for (final path in [
        '',
        '/',
        '///',
        '.',
        '..',
        '/folder/.',
        '/folder/../',
        '/nul\u0000name',
      ]) {
        await expectLater(adapter.delete(path), throwsArgumentError);
      }
    });

    test(
      'bounded downloads reject nonpositive limits before connecting',
      () async {
        for (final limit in [0, -1]) {
          await expectLater(
            adapter.downloadBytesBounded('/remote.bin', maxBytes: limit),
            throwsArgumentError,
          );
        }
      },
    );

    test(
      'a disposed adapter rejects new operations without reconnecting',
      () async {
        await adapter.dispose();
        await expectLater(adapter.list('/'), throwsStateError);
        await expectLater(adapter.stat('/remote.bin'), throwsStateError);
        await expectLater(
          adapter.downloadBytes('/remote.bin'),
          throwsStateError,
        );
        await adapter.dispose();
      },
    );
  });
}
