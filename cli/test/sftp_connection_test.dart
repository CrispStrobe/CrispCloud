import 'dart:async';
import 'dart:io';

import 'package:crisp_storage/crisp_storage.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:test/test.dart';

import 'support/sftp_fixture.dart';

void main() {
  final python = Platform.environment['CRISPER_SFTP_PYTHON'];

  Future<SftpFixture> fixture({
    bool trustHostKey = true,
    Map<String, Object?> faults = const {},
  }) async {
    final server = await SftpFixture.start(
      python!,
      audit: true,
      trustHostKey: trustHostKey,
      faults: faults,
    );
    addTearDown(server.close);
    await File('${server.root.path}/source.bin').writeAsString('hello');
    return server;
  }

  group(
    'CLI SFTP connection lifecycle',
    () {
      test(
        'concurrent first operations share one authenticated connection',
        () async {
          final server = await fixture();

          final entries = await Future.wait([
            for (var index = 0; index < 6; index++)
              server.client.stat('/source.bin'),
          ]);

          for (final entry in entries) {
            expect(entry?.size, 5);
          }
          expect(
            await File('${server.root.path}/auth-count').readAsString(),
            '1',
          );
          expect(await _connections(server), hasLength(1));
        },
      );

      test(
        'a closed SFTP channel is replaced while its SSH connection stays alive',
        () async {
          final server = await fixture(
            faults: {
              'close_channel_after': {'lstat': '/drop'},
            },
          );
          await File(
            '${server.root.path}/drop',
          ).writeAsString('close this channel');

          try {
            await server.client.stat('/drop');
          } on SftpAbortError {
            // The subsystem close may race delivery of its final LSTAT reply.
          }
          try {
            expect((await server.client.stat('/source.bin'))?.size, 5);
          } on SftpAbortError {
            // At most one request may have started before the close was observed.
            expect((await server.client.stat('/source.bin'))?.size, 5);
          }

          expect(
            await File('${server.root.path}/auth-count').readAsString(),
            '2',
          );
          expect(await _connections(server), hasLength(2));
        },
      );

      test(
        'a rejected connection can retry, and disposal cancels a pending retry',
        () async {
          final server = await fixture(trustHostKey: false);
          final prompted = Completer<void>();
          final approval = Completer<bool>();
          var prompts = 0;
          server.client.confirmHostKey = (_, __) async {
            prompts++;
            if (prompts == 1) return false;
            prompted.complete();
            return approval.future;
          };

          await expectLater(
            server.client.stat('/source.bin'),
            throwsA(isA<SftpHostKeyException>()),
          );
          final pending = server.client.stat('/source.bin');
          pending.ignore();
          await prompted.future.timeout(const Duration(seconds: 5));
          try {
            await server.client.dispose().timeout(const Duration(seconds: 2));
            await expectLater(
              pending.timeout(const Duration(seconds: 2)),
              throwsA(
                anyOf(isA<StateError>(), isA<SSHError>(), isA<SftpError>()),
              ),
            );
          } finally {
            approval.complete(true);
          }

          await expectLater(
            server.client.stat('/source.bin'),
            throwsStateError,
          );
          expect(
            await File('${server.root.path}/auth-count').exists(),
            isFalse,
          );
          expect(await _connections(server), hasLength(2));
        },
      );
    },
    skip: python == null
        ? 'Set CRISPER_SFTP_PYTHON to a Python with paramiko'
        : Platform.isWindows
        ? 'The loopback fixture requires native POSIX paths'
        : false,
    timeout: const Timeout(Duration(seconds: 30)),
  );
}

Future<List<Map<String, dynamic>>> _connections(SftpFixture server) async =>
    (await server.readEvents())
        .where((event) => event['operation'] == 'connect')
        .toList();
