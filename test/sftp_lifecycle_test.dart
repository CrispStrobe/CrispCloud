// Production-adapter lifecycle checks against an isolated, audited SFTP peer.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crisp_cloud/services/connection_failure.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:crisp_cloud/services/sftp_client_adapter.dart';
import 'package:crisp_cloud/services/sftp_config_service.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final python = Platform.environment['CRISPER_SFTP_PYTHON'];

  Future<_LifecycleFixture> fixture({
    bool connect = true,
    bool allowWrite = false,
    SecureStorage? secureStorage,
    Map<String, Object?> faults = const {},
  }) async {
    final server = await _LifecycleFixture.start(
      python!,
      connect: connect,
      allowWrite: allowWrite,
      secureStorage: secureStorage,
      faults: faults,
    );
    addTearDown(server.close);
    return server;
  }

  group(
    'SFTP file lifecycle',
    () {
      test(
        'FSTAT failure survives a failing CLOSE and closes exactly once',
        () async {
          final server = await fixture(
            faults: _errors({'fstat': 3, 'close': 4}),
          );
          await server.put('/file.bin', [1, 2, 3]);

          final error = await _failureOf(
            server.client.downloadFileBytes('/file.bin'),
          );

          await server.expectClosedFile('/file.bin');
          expect(error, _code(3));
        },
      );

      for (final mode in ['bytes', 'range', 'local']) {
        test(
          '$mode download preserves READ failure when CLOSE also fails',
          () async {
            final server = await fixture(
              faults: _errors({'read': 3, 'close': 4}),
            );
            await server.put('/file.bin', _payload(70001));

            final error = await _failureOf(_download(server, mode, 70001));

            await server.expectClosedFile('/file.bin');
            expect(error, _code(3));
          },
        );

        test(
          '$mode download reports CLOSE failure after a successful read',
          () async {
            final server = await fixture(faults: _errors({'close': 4}));
            await server.put('/file.bin', [1, 2, 3]);

            final error = await _failureOf(_download(server, mode, 3));

            await server.expectClosedFile('/file.bin');
            expect(error, _code(4));
          },
        );
      }

      for (final mode in ['file', 'stream']) {
        test(
          '$mode upload preserves WRITE failure when CLOSE also fails',
          () async {
            final server = await fixture(
              allowWrite: true,
              faults: _errors({'write': 3, 'close': 4}),
            );

            final error = await _failureOf(
              _upload(server, mode, _payload(70001)),
            );

            await server.expectClosedFile('/file.bin');
            expect(error, _code(3));
          },
        );

        test(
          '$mode upload reports CLOSE failure after a successful write',
          () async {
            final server = await fixture(
              allowWrite: true,
              faults: _errors({'close': 4}),
            );
            final bytes = _payload(70001);

            final error = await _failureOf(_upload(server, mode, bytes));

            await server.expectClosedFile('/file.bin');
            expect(error, _code(4));
            expect(
              await File('${server.root.path}/file.bin').readAsBytes(),
              bytes,
            );
          },
        );
      }

      test(
        'canceling a download closes its file before the next operation',
        () async {
          final server = await fixture();
          await server.put('/file.bin', _payload(1024 * 1024));
          await server.put('/healthy.bin', [7, 8, 9]);
          final iterator = StreamIterator(
            server.client.downloadStream('/file.bin'),
          );
          expect(await iterator.moveNext(), isTrue);
          expect(iterator.current, isNotEmpty);

          await iterator.cancel();

          await server.expectClosedFile('/file.bin');
          expect(await server.client.downloadFileBytes('/healthy.bin'), [
            7,
            8,
            9,
          ]);
          await server.expectClosedFile('/healthy.bin');
        },
      );

      test('a producer error survives upload cleanup failure', () async {
        final server = await fixture(
          allowWrite: true,
          faults: _errors({'close': 4}),
        );
        final failure = StateError('producer stopped');
        Stream<List<int>> source() async* {
          yield _payload(32768);
          throw failure;
        }

        final error = await _failureOf(
          server.client.uploadStream(source(), 65536, 'file.bin', '/'),
        );

        await server.expectClosedFile('/file.bin');
        expect(error, same(failure));
      });

      test(
        'a local destination error survives remote cleanup failure',
        () async {
          final server = await fixture(faults: _errors({'close': 4}));
          await server.put('/file.bin', [1, 2, 3]);
          final directory = await Directory(
            '${server.base.path}/destination-is-a-directory',
          ).create();

          final error = await _failureOf(
            server.client.downloadFileByPath('/file.bin', directory.path),
          );

          await server.expectClosedFile('/file.bin');
          expect(error, isA<FileSystemException>());
        },
      );
    },
    skip: python == null
        ? 'Set CRISPER_SFTP_PYTHON to a Python with paramiko'
        : Platform.isWindows
        ? 'The loopback fixture uses POSIX filesystem semantics'
        : false,
  );

  group(
    'SFTP connection lifecycle',
    () {
      test(
        'four concurrent cold operations share one authenticated connection',
        () async {
          final server = await fixture(connect: false);
          await server.put('/file.bin', [1, 2, 3]);
          await server.saveCredentials();

          final results = await Future.wait<dynamic>([
            server.client.listPath('/'),
            server.client.listPath('/'),
            server.client.downloadFileBytes('/file.bin'),
            server.client.downloadFileBytes('/file.bin'),
          ]).timeout(const Duration(seconds: 15));

          expect(results[2], [1, 2, 3]);
          expect(results[3], [1, 2, 3]);
          expect(await server.authCount(), 1);
          expect(await server.events('connect'), hasLength(1));
          expect(server.client.isAuthenticated, isTrue);
        },
      );

      test('an explicit login owns operations started while the old session closes', () async {
        final previous = await fixture(connect: false);
        final replacement = await fixture(connect: false);
        await previous.put('/identity.bin', [1]);
        await replacement.put('/identity.bin', [2]);
        await previous.saveCredentials();
        final oldApproval = Completer<bool>();
        addTearDown(() {
          if (!oldApproval.isCompleted) oldApproval.complete(false);
        });
        previous.client.confirmHostKey = (_, fingerprint) {
          if (fingerprint == previous.hostKey) return oldApproval.future;
          expect(fingerprint, replacement.hostKey);
          return Future.value(true);
        };

        // Start both calls in the same synchronous turn. An automatic
        // reconnect must join the explicit login, even while its old session
        // is closing. Gate the old account so a stray attempt finishes last.
        final loggingIn = previous.client.login(
          replacement.identity,
          'fixture-password',
        );
        final background = previous.client.downloadFileBytes('/identity.bin');
        background.ignore();
        try {
          await loggingIn.timeout(const Duration(seconds: 10));
        } finally {
          oldApproval.complete(true);
        }

        expect(await background.timeout(const Duration(seconds: 10)), [2]);
        expect(await previous.client.downloadFileBytes('/identity.bin'), [2]);
        expect(await previous.authCount(), 0);
        expect(await replacement.authCount(), 1);
        expect(
          (await previous.config.readCredentials())?['port'],
          '${replacement.port}',
        );
      });

      test('logout cancels a login waiting for host-key approval', () async {
        final server = await fixture(connect: false);
        final prompted = Completer<void>();
        final answer = Completer<bool>();
        addTearDown(() {
          if (!answer.isCompleted) answer.complete(false);
        });
        server.client.confirmHostKey = (_, fingerprint) {
          expect(fingerprint, server.hostKey);
          prompted.complete();
          return answer.future;
        };
        final loginOutcome = _failureOf(
          server.client.login(server.identity, 'fixture-password'),
        );
        await prompted.future.timeout(const Duration(seconds: 10));
        expect(await server.authCount(), 0);

        await server.client.logout().timeout(const Duration(seconds: 3));
        expect(await server.config.readCredentials(), isNull);
        answer.complete(true);
        final error = await loginOutcome.timeout(const Duration(seconds: 10));

        expect(
          error,
          isNotNull,
          reason: 'The canceled login must not succeed.',
        );
        expect(server.client.isAuthenticated, isFalse);
        expect(await server.config.readCredentials(), isNull);
        expect(await server.authCount(), 0);
      });

      test('logout cannot be overwritten by an earlier blocked credential save', () async {
        final storage = _GatedCredentialStorage();
        final server = await fixture(connect: false, secureStorage: storage);
        addTearDown(storage.release);
        final loginOutcome = _failureOf(
          server.client.login(server.identity, 'fixture-password'),
        );
        await storage.saveStarted.future.timeout(const Duration(seconds: 10));

        final loggingOut = server.client.logout();
        // A storage plugin write already in progress cannot be unsent. Logout
        // must order its final clear after that write, and wait for the clear.
        final completedBeforeSave = await Future.any<bool>([
          loggingOut.then((_) => true),
          Future<bool>.delayed(const Duration(seconds: 1), () => false),
        ]);
        storage.release();
        await loggingOut.timeout(const Duration(seconds: 5));
        final error = await loginOutcome.timeout(const Duration(seconds: 5));

        expect(completedBeforeSave, isFalse);
        expect(error, isNotNull, reason: 'Logout superseded this login.');
        expect(server.client.isAuthenticated, isFalse);
        expect(await server.config.readCredentials(), isNull);
      });

      test('a closed SFTP channel is detected and reconnects once', () async {
        final server = await fixture(
          faults: {
            'close_channel_after': {'lstat': '/drop'},
          },
        );
        await server.put('/drop', [1]);
        await server.put('/healthy.bin', [4, 5, 6]);
        try {
          await server.client.resolvePath('/drop');
        } catch (error) {
          // The successful LSTAT reply and channel close can arrive together.
          expect(error, isA<SftpAbortError>());
        }
        expect(
          await _waitUntil(() => !server.client.isAuthenticated),
          isTrue,
          reason: 'An open SSH transport does not make a closed SFTP channel usable.',
        );
        expect(await server.events('channel-close'), hasLength(1));

        expect(await server.client.downloadFileBytes('/healthy.bin'), [
          4,
          5,
          6,
        ]);

        expect(server.client.isAuthenticated, isTrue);
        expect(await server.authCount(), 2);
        expect(await server.events('connect'), hasLength(2));
        await server.expectClosedFile('/healthy.bin');
      });

      test(
        'a failed connection can retry after saved credentials are corrected',
        () async {
          final server = await fixture(connect: false);
          await server.put('/healthy.bin', [7, 8, 9]);
          await server.saveCredentials(password: 'incorrect-password');

          await expectLater(
            server.client.listPath('/'),
            throwsA(isA<SftpConnectionFailure>()),
          );
          expect(server.client.isAuthenticated, isFalse);
          await server.saveCredentials();

          expect(await server.client.downloadFileBytes('/healthy.bin'), [
            7,
            8,
            9,
          ]);

          expect(server.client.isAuthenticated, isTrue);
          expect(await server.authCount(), 2);
          expect(await server.events('connect'), hasLength(2));
          await server.expectClosedFile('/healthy.bin');
        },
      );
    },
    skip: python == null
        ? 'Set CRISPER_SFTP_PYTHON to a Python with paramiko'
        : Platform.isWindows
        ? 'The loopback fixture uses POSIX filesystem semantics'
        : false,
  );
}

Map<String, Object?> _errors(Map<String, int> operations) => {
  'status': {
    for (final entry in operations.entries)
      entry.key: {'/file.bin': entry.value},
  },
};

Matcher _code(int code) =>
    isA<SftpStatusError>().having((error) => error.code, 'status', code);

List<int> _payload(int length) =>
    List.generate(length, (index) => (index * 17 + index ~/ 32768) % 251);

Future<Object?> _failureOf(Future<dynamic> future) async {
  try {
    await future;
    return null;
  } catch (error) {
    return error;
  }
}

Future<void> _download(
  _LifecycleFixture server,
  String mode,
  int length,
) async {
  switch (mode) {
    case 'bytes':
      await server.client.downloadFileBytes('/file.bin');
    case 'range':
      await server.client
          .readTransferRange('/file.bin', 0, length: length)
          .drain<void>();
    case 'local':
      await server.client.downloadFileByPath(
        '/file.bin',
        '${server.base.path}/downloaded.bin',
      );
    default:
      throw StateError('Unknown test download mode: $mode');
  }
}

Future<void> _upload(
  _LifecycleFixture server,
  String mode,
  List<int> bytes,
) async {
  if (mode == 'file') {
    await server.client.uploadFile(bytes, 'file.bin', '/');
  } else {
    await server.client.uploadStream(
      Stream<List<int>>.value(bytes),
      bytes.length,
      'file.bin',
      '/',
    );
  }
}

Future<bool> _waitUntil(bool Function() condition) async {
  final deadline = Stopwatch()..start();
  while (!condition()) {
    if (deadline.elapsed > const Duration(seconds: 2)) return false;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  return true;
}

class _LifecycleFixture {
  _LifecycleFixture._(this.base, {SecureStorage? secureStorage})
    : root = Directory('${base.path}/data'),
      audit = File('${base.path}/audit.jsonl') {
    config = SFTPConfigService(
      configPath: '',
      secureStorage: secureStorage ?? InMemorySecureStorage(),
    );
    client = SFTPClientAdapter(config: config);
  }

  final Directory base;
  final Directory root;
  final File audit;
  late final SFTPConfigService config;
  late final SFTPClientAdapter client;
  late final int port;
  late final String hostKey;
  Process? _process;
  Future<void>? _stderrDone;

  String get identity => 'reader@127.0.0.1:$port';

  static Future<_LifecycleFixture> start(
    String python, {
    required bool connect,
    required bool allowWrite,
    SecureStorage? secureStorage,
    required Map<String, Object?> faults,
  }) async {
    final server = _LifecycleFixture._(
      await Directory.systemTemp.createTemp('crispcloud_sftp_lifecycle_'),
      secureStorage: secureStorage,
    );
    try {
      await server.root.create();
      final process = await Process.start(python, [
        'test/support/sftp_fixture.py',
        server.root.path,
        'password',
        '--audit-jsonl',
        server.audit.path,
        if (allowWrite) '--allow-write',
        if (faults.isNotEmpty) ...['--faults-json', jsonEncode(faults)],
      ]);
      server._process = process;
      server._stderrDone = process.stderr.drain<void>();
      final info = jsonDecode(
        await process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first
            .timeout(const Duration(seconds: 15)),
      ) as Map<String, dynamic>;
      server.port = info['port'] as int;
      server.hostKey = info['hostKey'] as String;
      server.client.confirmHostKey = (_, fingerprint) async {
        expect(fingerprint, server.hostKey);
        return true;
      };
      if (connect) {
        await server.client.login(server.identity, 'fixture-password');
      }
      return server;
    } catch (_) {
      await server.close();
      rethrow;
    }
  }

  Future<void> put(String path, List<int> bytes) async {
    await File('${root.path}$path').writeAsBytes(bytes);
  }

  Future<void> saveCredentials({String password = 'fixture-password'}) =>
      config.saveCredentials({
        'username': 'reader',
        'host': '127.0.0.1',
        'port': '$port',
        'password': password,
      });

  Future<int> authCount() async {
    final counter = File('${root.path}/auth-count');
    return await counter.exists() ? int.parse(await counter.readAsString()) : 0;
  }

  Future<List<Map<String, dynamic>>> events(String operation) async {
    final rows = (await audit.readAsString()).split('\n');
    return [
      for (final row in rows.take(rows.length - 1))
        if (row.isNotEmpty) Map<String, dynamic>.from(jsonDecode(row) as Map),
    ].where((row) => row['operation'] == operation).toList();
  }

  Future<void> expectClosedFile(String path) async {
    final opened = (await events('open'))
        .where((row) => row['path'] == path)
        .toList();
    final closed = (await events('close'))
        .where((row) => row['path'] == path)
        .toList();
    expect(
      opened,
      hasLength(1),
      reason: 'Exactly one file handle was acquired.',
    );
    expect(
      closed,
      hasLength(1),
      reason: 'The handle must close before logout/teardown.',
    );
    expect(closed.single['handle'], opened.single['handle']);
  }

  Future<void> close() async {
    try {
      await client.logout().timeout(const Duration(seconds: 3));
    } catch (_) {
      // Fixture termination remains mandatory even if the operation is broken.
    } finally {
      final process = _process;
      if (process != null) {
        process.kill();
        await process.exitCode.timeout(
          const Duration(seconds: 5),
          onTimeout: () {
            process.kill(ProcessSignal.sigkill);
            return process.exitCode;
          },
        );
        await _stderrDone;
      }
      if (await base.exists()) await base.delete(recursive: true);
    }
  }
}

class _GatedCredentialStorage extends InMemorySecureStorage {
  final saveStarted = Completer<void>();
  final _resume = Completer<void>();

  void release() {
    if (!_resume.isCompleted) _resume.complete();
  }

  @override
  Future<void> write(String key, String value) async {
    if (key == 'sftp_credentials' && !saveStarted.isCompleted) {
      saveStarted.complete();
      await _resume.future;
    }
    await super.write(key, value);
  }
}
