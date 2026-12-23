// Exercise subsystem negotiation on a real loopback SSH connection. The
// fixture uses isolated temporary data and does not consult system accounts.
import 'dart:convert';
import 'dart:io';

import 'package:crisp_storage/crisp_storage.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final python = Platform.environment['CRISPER_SFTP_PYTHON'];

  Future<_SubsystemFixture> fixture({
    Map<String, Object?> faults = const {},
  }) async {
    final server = await _SubsystemFixture.start(python!, faults: faults);
    addTearDown(server.close);
    return server;
  }

  group(
    'SFTP subsystem negotiation',
    () {
      test(
        'a rejected subsystem fails without closing its SSH transport',
        () async {
          final server = await fixture(faults: {'reject_subsystem': true});

          for (var attempt = 0; attempt < 2; attempt++) {
            await expectLater(
              server.openSftp().timeout(const Duration(seconds: 3)),
              throwsA(isA<SSHChannelRequestError>()),
            );
            expect(server.ssh.isClosed, isFalse);
          }
          expect(await server.connectionCount(), 1);
          expect(await server.authenticationCount(), 1);
        },
      );

      test(
        'a closed subsystem request is awaited on its owning future',
        () async {
          final server = await fixture(
            faults: {'close_subsystem_request': true},
          );

          for (var attempt = 0; attempt < 2; attempt++) {
            await expectLater(
              server.openSftp().timeout(const Duration(seconds: 3)),
              throwsA(isA<SSHError>()),
            );
            expect(server.ssh.isClosed, isFalse);
          }
          expect(await server.connectionCount(), 1);
          expect(await server.authenticationCount(), 1);
        },
      );

      test('accepted sibling SFTP sessions remain independent', () async {
        final server = await fixture();
        final first = await server.openSftp();
        final sibling = await server.openSftp();
        await Future.wait([first.handshake, sibling.handshake]);

        await first.close();

        expect(first.isClosed, isTrue);
        expect(sibling.isClosed, isFalse);
        expect(server.ssh.isClosed, isFalse);
        expect((await sibling.stat('/file.bin')).size, 5);
        final later = await server.openSftp();
        await later.handshake;
        expect((await later.stat('/file.bin')).size, 5);
        expect(await server.connectionCount(), 1);
        expect(await server.authenticationCount(), 1);
      });
    },
    skip: python == null
        ? 'Set CRISPER_SFTP_PYTHON to a Python with paramiko'
        : Platform.isWindows
        ? 'The loopback fixture requires native POSIX paths'
        : false,
  );
}

class _SubsystemFixture {
  _SubsystemFixture._(this.base)
    : root = Directory('${base.path}/data'),
      audit = File('${base.path}/audit.jsonl');

  final Directory base;
  final Directory root;
  final File audit;
  final List<SftpClient> _sessions = [];
  SSHClient? _ssh;
  Process? _process;
  Future<void>? _stderrDone;

  SSHClient get ssh => _ssh!;

  static Future<_SubsystemFixture> start(
    String python, {
    required Map<String, Object?> faults,
  }) async {
    final server = _SubsystemFixture._(
      await Directory.systemTemp.createTemp('crispcloud_sftp_subsystem_'),
    );
    try {
      await server.root.create();
      await File('${server.root.path}/file.bin').writeAsString('hello');
      final process = await Process.start(python, [
        'test/support/sftp_fixture.py',
        server.root.path,
        'password',
        '--audit-jsonl',
        server.audit.path,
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
      final socket = await SSHSocket.connect('127.0.0.1', info['port'] as int);
      server._ssh = await openVerifiedSsh(
        socket,
        username: 'reader',
        password: 'fixture-password',
        onCreated: (client) => server._ssh = client,
        verify: (_, fingerprint) {
          expect(utf8.decode(fingerprint), info['hostKey']);
          return true;
        },
      );
      return server;
    } catch (_) {
      await server.close();
      rethrow;
    }
  }

  Future<SftpClient> openSftp() async {
    final session = await ssh.sftp();
    _sessions.add(session);
    return session;
  }

  Future<int> authenticationCount() async =>
      int.parse(await File('${root.path}/auth-count').readAsString());

  Future<int> connectionCount() async => (await audit.readAsLines())
      .where((row) => row.isNotEmpty)
      .map((row) => jsonDecode(row) as Map<String, dynamic>)
      .where((row) => row['operation'] == 'connect')
      .length;

  Future<void> close() async {
    try {
      for (final session in _sessions) {
        try {
          await session.close().timeout(const Duration(seconds: 2));
        } catch (_) {}
      }
      try {
        await _ssh?.close().timeout(const Duration(seconds: 2));
      } catch (_) {}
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
