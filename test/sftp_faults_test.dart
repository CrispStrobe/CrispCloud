// Real loopback SFTP responses with controlled server errors. These tests use
// the production adapter and SSH transport, without external hosts or accounts.
import 'dart:convert';
import 'dart:io';

import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:crisp_cloud/services/sftp_client_adapter.dart';
import 'package:crisp_cloud/services/sftp_config_service.dart';
import 'package:crisp_cloud/services/sftp_operation_failure.dart';
import 'package:crisp_cloud/services/storage_transfer_contract.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final python = Platform.environment['CRISPER_SFTP_PYTHON'];

  Future<_SftpFaultFixture> fixture({
    bool allowWrite = false,
    bool allowRemove = false,
    Map<String, Object?> faults = const {},
  }) async {
    final server = await _SftpFaultFixture.start(
      python!,
      allowWrite: allowWrite,
      allowRemove: allowRemove,
      faults: faults,
    );
    addTearDown(server.close);
    return server;
  }

  group('SFTP operation basename validation', () {
    for (final operation in ['uploadFile', 'uploadStream', 'renamePath']) {
      test(
        '$operation rejects malformed basenames before connecting',
        () async {
          final client = SFTPClientAdapter(
            config: SFTPConfigService(
              configPath: '',
              secureStorage: InMemorySecureStorage(),
            ),
          );
          for (final name in [
            '',
            '.',
            '..',
            '../escape.txt',
            'nested/file.txt',
            '/absolute.txt',
            'nul\u0000name',
          ]) {
            final result = switch (operation) {
              'uploadFile' => client.uploadFile([1], name, '/parent'),
              'uploadStream' => client.uploadStream(
                const Stream<List<int>>.empty(),
                0,
                name,
                '/parent',
              ),
              _ => client.renamePath('/parent/existing.txt', name),
            };
            await expectLater(result, throwsFormatException);
          }
          expect(client.isAuthenticated, isFalse);
        },
      );
    }
  });

  group(
    'SFTP server edge cases',
    () {
      test(
        'uploadFile preserves bytes across multiple protocol writes',
        () async {
          final server = await fixture(allowWrite: true);
          final payload = _payload(3 * 32768 + 113);
          final progress = <(int, int)>[];

          await server.client.uploadFile(
            payload,
            'uploaded.bin',
            '/',
            onProgress: (done, total) => progress.add((done, total)),
          );

          final uploaded = File('${server.root.path}/uploaded.bin');
          expect(await uploaded.length(), payload.length);
          expect(await uploaded.readAsBytes(), payload);
          expect(
            await server.client.downloadFileBytes('/uploaded.bin'),
            payload,
          );
          _expectCompleteProgress(progress, payload.length);
        },
      );

      test('uploadStream preserves irregular chunk offsets', () async {
        final server = await fixture(allowWrite: true);
        final payload = _payload(4 * 32768 + 51);
        final chunks = <List<int>>[];
        var offset = 0;
        for (final length in [1, 40003, 7, 65539, 3]) {
          chunks.add(payload.sublist(offset, offset + length));
          offset += length;
        }
        chunks.add(payload.sublist(offset));
        final progress = <(int, int)>[];

        await server.client.uploadStream(
          Stream<List<int>>.fromIterable(chunks),
          payload.length,
          'streamed.bin',
          '/',
          onProgress: (done, total) => progress.add((done, total)),
        );

        final uploaded = File('${server.root.path}/streamed.bin');
        expect(await uploaded.length(), payload.length);
        expect(await uploaded.readAsBytes(), payload);
        expect(await server.client.downloadFileBytes('/streamed.bin'), payload);
        _expectCompleteProgress(progress, payload.length);
      });

      test(
        'uploadStream rejects a source shorter than its declared length',
        () async {
          final server = await fixture(allowWrite: true);
          final payload = _payload(32768 + 3);
          const declared = 32768 + 7;
          final progress = <(int, int)>[];

          await expectLater(
            server.client.uploadStream(
              Stream<List<int>>.fromIterable([
                payload.sublist(0, 32000),
                payload.sublist(32000),
              ]),
              declared,
              'short.bin',
              '/',
              onProgress: (done, total) => progress.add((done, total)),
            ),
            throwsStateError,
          );

          expect(progress.every((step) => step.$1 < declared), isTrue);
          final partial = await File('${server.root.path}/short.bin')
              .readAsBytes();
          expect(partial.length, lessThanOrEqualTo(payload.length));
          expect(partial, payload.sublist(0, partial.length));
        },
      );

      test(
        'uploadStream rejects a source longer than its declared length',
        () async {
          final server = await fixture(allowWrite: true);
          const declared = 32768;
          final progress = <(int, int)>[];

          await expectLater(
            server.client.uploadStream(
              Stream<List<int>>.fromIterable([
                _payload(declared),
                [1],
              ]),
              declared,
              'long.bin',
              '/',
              onProgress: (done, total) => progress.add((done, total)),
            ),
            throwsStateError,
          );

          expect(
            progress,
            isEmpty,
            reason: 'Do not report or commit a final part before checking EOF.',
          );
          expect(await File('${server.root.path}/long.bin').length(), 0);
        },
      );

      test('uploadStream propagates producer failures and keeps the connection usable', () async {
        final server = await fixture(allowWrite: true);
        final failure = StateError('producer failed');
        final progress = <(int, int)>[];
        Stream<List<int>> source() async* {
          yield _payload(32768);
          throw failure;
        }

        await expectLater(
          server.client.uploadStream(
            source(),
            65536,
            'producer-error.bin',
            '/',
            onProgress: (done, total) => progress.add((done, total)),
          ),
          throwsA(same(failure)),
        );

        expect(progress.every((step) => step.$1 < 65536), isTrue);
        await server.client.uploadFile([4, 5, 6], 'after-error.bin', '/');
        expect(await server.client.downloadFileBytes('/after-error.bin'), [
          4,
          5,
          6,
        ]);
      });

      test(
        'uploadStream rejects negative length before opening an existing file',
        () async {
          final server = await fixture(allowWrite: true);
          final keep = File('${server.root.path}/keep.txt');
          await keep.writeAsString('keep previous contents');
          var consumed = false;
          Stream<List<int>> source() async* {
            consumed = true;
            yield [1, 2, 3];
          }

          await expectLater(
            server.client.uploadStream(source(), -1, 'keep.txt', '/'),
            throwsArgumentError,
          );

          expect(consumed, isFalse);
          expect(await keep.readAsString(), 'keep previous contents');
        },
      );

      test(
        'empty uploads truncate previous content and remain readable',
        () async {
          final server = await fixture(allowWrite: true);
          for (final name in ['empty-file.bin', 'empty-stream.bin']) {
            await File('${server.root.path}/$name').writeAsString('old bytes');
          }

          await server.client.uploadFile([], 'empty-file.bin', '/');
          await server.client.uploadStream(
            const Stream<List<int>>.empty(),
            0,
            'empty-stream.bin',
            '/',
          );

          for (final name in ['empty-file.bin', 'empty-stream.bin']) {
            expect(await File('${server.root.path}/$name').length(), 0);
            expect(await server.client.downloadFileBytes('/$name'), isEmpty);
          }
        },
      );

      test(
        'a rejected write fails without reporting successful progress',
        () async {
          final server = await fixture(
            allowWrite: true,
            faults: {
              'status': {
                'write': {'/blocked.bin': SftpStatusCode.permissionDenied},
              },
            },
          );
          final progress = <(int, int)>[];

          await expectLater(
            server.client.uploadFile(
              _payload(32769),
              'blocked.bin',
              '/',
              onProgress: (done, total) => progress.add((done, total)),
            ),
            throwsA(_status(SftpStatusCode.permissionDenied)),
          );

          expect(progress, isEmpty);
          expect(await File('${server.root.path}/blocked.bin').length(), 0);
          await server.client.uploadFile([1, 2, 3], 'healthy.bin', '/');
          expect(await server.client.downloadFileBytes('/healthy.bin'), [
            1,
            2,
            3,
          ]);
        },
      );

      test('write opt-in does not allow paths outside the fixture', () async {
        final server = await fixture(allowWrite: true);
        final outside = await Directory.systemTemp.createTemp(
          'crispcloud_sftp_fault_outside_',
        );
        addTearDown(() => outside.delete(recursive: true));
        final keep = File('${outside.path}/keep.txt');
        await keep.writeAsString('outside remains unchanged');
        await Link('${server.root.path}/outside').create(outside.path);

        await expectLater(
          server.client.uploadFile([1, 2, 3], 'keep.txt', '/outside'),
          throwsA(_status(SftpStatusCode.permissionDenied)),
        );
        expect(await keep.readAsString(), 'outside remains unchanged');
      });

      test(
        'read-only fixture rejects uploads before touching existing bytes',
        () async {
          final server = await fixture();
          final keep = File('${server.root.path}/keep.txt');
          await keep.writeAsString('read only');

          await expectLater(
            server.client.uploadFile([1, 2, 3], 'keep.txt', '/'),
            throwsA(_status(SftpStatusCode.permissionDenied)),
          );
          expect(await keep.readAsString(), 'read only');
        },
      );

      test(
        'mkdir creates a directory and accepts an existing real directory',
        () async {
          final server = await fixture(allowWrite: true);
          await server.client.createFolderPath('/created');
          expect(
            await Directory('${server.root.path}/created').exists(),
            isTrue,
          );
          await server.client.createFolderPath('/created');
          expect(
            await Directory('${server.root.path}/created').exists(),
            isTrue,
          );
        },
      );

      test('mkdir surfaces a file collision and a missing parent', () async {
        final server = await fixture(allowWrite: true);
        final collision = File('${server.root.path}/collision');
        await collision.writeAsString('keep this file');

        await expectLater(
          server.client.createFolderPath('/collision'),
          throwsA(isA<SftpStatusError>()),
        );
        await expectLater(
          server.client.createFolderPath('/missing/child'),
          throwsA(_status(SftpStatusCode.noSuchFile)),
        );
        expect(await collision.readAsString(), 'keep this file');
        expect(
          await Directory('${server.root.path}/missing').exists(),
          isFalse,
        );
      });

      test('mkdir does not hide permission or connection failures', () async {
        final server = await fixture(
          allowWrite: true,
          faults: {
            'status': {
              'mkdir': {
                '/denied': SftpStatusCode.permissionDenied,
                '/disconnected': SftpStatusCode.connectionLost,
              },
            },
          },
        );
        for (final entry in {
          '/denied': SftpStatusCode.permissionDenied,
          '/disconnected': SftpStatusCode.connectionLost,
        }.entries) {
          await expectLater(
            server.client.createFolderPath(entry.key),
            throwsA(_status(entry.value)),
          );
          expect(
            await Directory('${server.root.path}${entry.key}').exists(),
            isFalse,
          );
        }
      });

      test(
        'unsupported READLINK still permits directory-link navigation',
        () async {
          final server = await fixture(
            faults: {
              'status': {
                'readlink': {'*': SftpStatusCode.opUnsupported},
              },
            },
          );
          await Directory('${server.root.path}/target').create();
          await File('${server.root.path}/target/book.txt')
              .writeAsString('linked content');
          await Link('${server.root.path}/link').create('target');

          final listing = await server.client.listPath('/');
          final link = _entry(listing, 'folders', 'link');
          expect(link['type'], 'folder');
          expect(link['isSymlink'], isTrue);
          expect(link['symlinkTarget'], isNull);
          expect(link['path'], '/link');
          final resolved = await server.client.resolvePath('/link');
          expect(resolved!['type'], 'folder');
          expect(resolved['isSymlink'], isTrue);
          expect(resolved['symlinkTarget'], isNull);
          final children = await server.client.listPath('/link');
          expect(
            _entry(children, 'files', 'book.txt')['path'],
            '/link/book.txt',
          );
          expect(
            await server.client.downloadFileBytes('/link/book.txt'),
            utf8.encode('linked content'),
          );
        },
      );

      test(
        'item-local target failures keep the link and its siblings visible',
        () async {
          const failures = {
            'missing-target': SftpStatusCode.noSuchFile,
            'denied-target': SftpStatusCode.permissionDenied,
            'failed-target': SftpStatusCode.failure,
          };
          final server = await fixture(
            faults: {
              'status': {
                'stat': {
                  for (final entry in failures.entries)
                    '/${entry.key}': entry.value,
                },
              },
            },
          );
          await Directory('${server.root.path}/target').create();
          await File('${server.root.path}/healthy.txt')
              .writeAsString('healthy');
          for (final name in failures.keys) {
            await Link('${server.root.path}/$name').create('target');
          }

          final listing = await server.client.listPath('/');
          expect(
            _entry(listing, 'files', 'healthy.txt')['isSymlink'],
            isNot(true),
          );
          for (final name in failures.keys) {
            final link = _entry(listing, 'files', name);
            expect(link['isSymlink'], isTrue);
            expect(link['symlinkTarget'], 'target');
            final resolved = await server.client.resolvePath('/$name');
            expect(resolved, isNotNull);
            expect(resolved!['isSymlink'], isTrue);
            expect(resolved['type'], 'file');
          }
          expect(
            await server.client.downloadFileBytes('/healthy.txt'),
            utf8.encode('healthy'),
          );
        },
      );

      for (final operation in ['stat', 'readlink']) {
        for (final status in [
          SftpStatusCode.badMessage,
          SftpStatusCode.noConnection,
          SftpStatusCode.connectionLost,
        ]) {
          test(
            '$operation status $status remains an error for links',
            () async {
              final server = await fixture(
                faults: {
                  'status': {
                    operation: {'/link': status},
                  },
                },
              );
              await Directory('${server.root.path}/target').create();
              await Link('${server.root.path}/link').create('target');

              await expectLater(
                server.client.listPath('/'),
                throwsA(
                  isA<SftpOperationException>().having(
                    (error) => error.arguments['error'],
                    'original server error',
                    _status(status),
                  ),
                ),
              );
              await expectLater(
                server.client.resolvePath('/link'),
                throwsA(_status(status)),
              );
            },
          );
        }
      }

      test(
        'direct lookup reports missing paths separately from server errors',
        () async {
          const failures = {
            '/denied': SftpStatusCode.permissionDenied,
            '/malformed-response': SftpStatusCode.badMessage,
            '/offline': SftpStatusCode.noConnection,
            '/disconnected': SftpStatusCode.connectionLost,
          };
          final server = await fixture(
            faults: {
              'status': {'lstat': failures},
            },
          );

          expect(await server.client.resolvePath('/missing'), isNull);
          expect(await server.client.resolvePath('/missing///'), isNull);
          for (final entry in failures.entries) {
            await expectLater(
              server.client.resolvePath(entry.key),
              throwsA(_status(entry.value)),
            );
          }
        },
      );

      test(
        'sparse directory listings preserve folders and link identity',
        () async {
          final server = await fixture(
            faults: {
              'readdir_attrs': {
                '/folder': {'mode': null},
                '/link': {'mode': null},
                '/file.txt': {'mode': null},
                '/permissions-only': {'mode': 493},
              },
            },
          );
          await Directory('${server.root.path}/folder').create();
          await Directory('${server.root.path}/permissions-only').create();
          await File('${server.root.path}/folder/child.txt')
              .writeAsString('child');
          await File('${server.root.path}/file.txt')
              .writeAsString('plain file');
          await Link('${server.root.path}/link').create('folder');

          final listing = await server.client.listPath('/');
          expect(
            _entry(listing, 'folders', 'folder')['isSymlink'],
            isNot(true),
          );
          expect(
            _entry(listing, 'folders', 'permissions-only')['type'],
            'folder',
          );
          final link = _entry(listing, 'folders', 'link');
          expect(link['isSymlink'], isTrue);
          expect(link['symlinkTarget'], 'folder');
          expect(_entry(listing, 'files', 'file.txt')['size'], 10);
          final children = await server.client.listPath('/link');
          expect(
            _entry(children, 'files', 'child.txt')['path'],
            '/link/child.txt',
          );
        },
      );

      test(
        'recursive deletion rechecks sparse and stale directory-entry types',
        () async {
          final server = await fixture(
            allowRemove: true,
            faults: {
              'readdir_attrs': {
                '/trash/nested': {'mode': null},
                // Simulate a directory replaced by a link after READDIR.
                '/trash/linked-keep': {'mode': 16877},
              },
            },
          );
          await Directory('${server.root.path}/keep').create();
          await File('${server.root.path}/keep/precious.txt')
              .writeAsString('must remain');
          await Directory('${server.root.path}/trash/nested')
              .create(recursive: true);
          await File('${server.root.path}/trash/nested/discard.txt')
              .writeAsString('discard');
          await Link('${server.root.path}/trash/linked-keep').create('../keep');

          await server.client.deletePath('/trash');

          expect(
            await Directory('${server.root.path}/trash').exists(),
            isFalse,
          );
          expect(
            await File('${server.root.path}/keep/precious.txt').readAsString(),
            'must remain',
          );
        },
      );

      test(
        'malformed listed names cannot trigger partial or escaping deletion',
        () async {
          final server = await fixture(
            allowRemove: true,
            faults: {
              'readdir_extra': {
                '/trash': ['../keep.txt'],
              },
            },
          );
          await Directory('${server.root.path}/trash').create();
          await File('${server.root.path}/trash/child.txt')
              .writeAsString('child remains until listing is valid');
          await File('${server.root.path}/keep.txt')
              .writeAsString('outside tree');

          await expectLater(server.client.listPath('/trash'), throwsException);
          await expectLater(
            server.client.deletePath('/trash'),
            throwsException,
          );

          expect(
            await File('${server.root.path}/trash/child.txt').readAsString(),
            'child remains until listing is valid',
          );
          expect(
            await File('${server.root.path}/keep.txt').readAsString(),
            'outside tree',
          );
        },
      );

      test(
        'trailing separators do not turn link deletion into target deletion',
        () async {
          final server = await fixture(allowRemove: true);
          await Directory('${server.root.path}/target').create();
          await File('${server.root.path}/target/keep.txt')
              .writeAsString('target survives');
          await Link('${server.root.path}/directory-link').create('target');

          await server.client.deletePath('/directory-link///');

          expect(
            await FileSystemEntity.type(
              '${server.root.path}/directory-link',
              followLinks: false,
            ),
            FileSystemEntityType.notFound,
          );
          expect(
            await File('${server.root.path}/target/keep.txt').readAsString(),
            'target survives',
          );
        },
      );

      test(
        'trailing separators cannot change metadata through a link',
        () async {
          final server = await fixture();
          final target = await Directory('${server.root.path}/target').create();
          await Link('${server.root.path}/directory-link').create('target');
          final originalMode = (await target.stat()).mode;

          await expectLater(
            server.client.setTransferMetadata(
              '/directory-link///',
              const TransferMetadata(mode: 448),
            ),
            throwsUnsupportedError,
          );

          final metadata = await server.client.readTransferMetadata(
            '/directory-link///',
          );
          expect(metadata.mode! & 0xF000, 0xA000);
          expect((await target.stat()).mode, originalMode);
        },
      );

      for (final operation in ['fstat', 'read']) {
        test(
          '$operation errors fail downloads without poisoning later reads',
          () async {
            final server = await fixture(
              faults: {
                'status': {
                  operation: {'/broken.bin': SftpStatusCode.permissionDenied},
                },
              },
            );
            await File('${server.root.path}/broken.bin')
                .writeAsBytes(_payload(32769));
            await File('${server.root.path}/healthy.bin')
                .writeAsBytes([1, 2, 3]);

            await expectLater(
              server.client.downloadFileBytes('/broken.bin'),
              throwsA(_status(SftpStatusCode.permissionDenied)),
            );
            expect(await server.client.downloadFileBytes('/healthy.bin'), [
              1,
              2,
              3,
            ]);
          },
        );
      }
    },
    skip: python == null
        ? 'Set CRISPER_SFTP_PYTHON to a Python with paramiko'
        : Platform.isWindows
        ? 'The loopback fixture requires native POSIX symbolic links'
        : false,
  );
}

Map<String, dynamic> _entry(
  Map<String, dynamic> listing,
  String kind,
  String name,
) => (listing[kind] as List).cast<Map<String, dynamic>>().singleWhere(
  (entry) => entry['name'] == name,
);

List<int> _payload(int length) =>
    List.generate(length, (index) => (index * 17 + index ~/ 32768) % 251);

Matcher _status(int code) =>
    isA<SftpStatusError>().having((error) => error.code, 'status code', code);

void _expectCompleteProgress(List<(int, int)> progress, int total) {
  expect(progress, isNotEmpty);
  expect(progress.last, (total, total));
  var previous = 0;
  for (final (done, advertised) in progress) {
    expect(advertised, total);
    expect(done, greaterThan(previous));
    expect(done, lessThanOrEqualTo(total));
    previous = done;
  }
}

class _SftpFaultFixture {
  _SftpFaultFixture._(this.root)
    : client = SFTPClientAdapter(
        config: SFTPConfigService(
          configPath: '',
          secureStorage: InMemorySecureStorage(),
        ),
      );

  final Directory root;
  final SFTPClientAdapter client;
  Process? _process;
  Future<void>? _stderrDone;

  static Future<_SftpFaultFixture> start(
    String python, {
    required bool allowWrite,
    required bool allowRemove,
    required Map<String, Object?> faults,
  }) async {
    final server = _SftpFaultFixture._(
      await Directory.systemTemp.createTemp('crispcloud_sftp_fault_'),
    );
    try {
      final process = await Process.start(python, [
        'test/support/sftp_fixture.py',
        server.root.path,
        'password',
        if (allowWrite) '--allow-write',
        if (allowRemove) '--allow-remove',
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
      server.client.confirmHostKey = (_, fingerprint) async {
        expect(fingerprint, info['hostKey']);
        return true;
      };
      await server.client.login(
        'reader@127.0.0.1:${info['port']}',
        'fixture-password',
      );
      return server;
    } catch (_) {
      await server.close();
      rethrow;
    }
  }

  Future<void> close() async {
    try {
      await client.logout();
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
      await root.delete(recursive: true);
    }
  }
}
