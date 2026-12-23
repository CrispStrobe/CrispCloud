import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crisp/adapters/bounded_download.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:test/test.dart';

import 'support/sftp_fixture.dart';

const _remotePath = '/source.bin';
const _chunkSize = 32 * 1024;

void main() {
  final python = Platform.environment['CRISPER_SFTP_PYTHON'];

  Future<SftpFixture> fixture({
    int size = 2 * _chunkSize + 17,
    bool allowWrite = false,
    Map<String, Object?> faults = const {},
  }) async {
    final server = await SftpFixture.start(
      python!,
      audit: true,
      allowWrite: allowWrite,
      faults: faults,
    );
    addTearDown(server.close);
    await File('${server.root.path}$_remotePath').writeAsBytes(_bytes(size));
    return server;
  }

  group(
    'CLI SFTP transfer lifecycle',
    () {
      test(
        'file download writes all chunks and reports cumulative progress',
        () async {
          final server = await fixture();
          final destination = File('${server.root.path}/downloaded.bin');
          final progress = <(int, int)>[];

          await server.client.download(
            _remotePath,
            destination.path,
            onProgress: (received, total) => progress.add((received, total)),
          );

          const total = 2 * _chunkSize + 17;
          expect(await destination.readAsBytes(), _bytes(total));
          expect(progress, [
            (_chunkSize, total),
            (2 * _chunkSize, total),
            (total, total),
          ]);
          await _expectClosed(server);
        },
      );

      test(
        'empty download truncates an existing local file and closes its handle',
        () async {
          final server = await fixture(size: 0);
          final destination = File('${server.root.path}/downloaded.bin');
          await destination.writeAsString('stale bytes');
          final progress = <int>[];

          await server.client.download(
            _remotePath,
            destination.path,
            onProgress: (received, _) => progress.add(received),
          );

          expect(await destination.length(), 0);
          expect(progress, isEmpty);
          await _expectClosed(server);
        },
      );

      test(
        'failed FSTAT closes the handle without modifying the destination',
        () async {
          final server = await fixture(
            faults: {
              'status': {
                'fstat': {_remotePath: SftpStatusCode.permissionDenied},
              },
            },
          );
          final destination = File('${server.root.path}/downloaded.bin');
          await destination.writeAsString('keep previous contents');

          await expectLater(
            server.client.download(_remotePath, destination.path),
            throwsA(_status(SftpStatusCode.permissionDenied)),
          );

          expect(await destination.readAsString(), 'keep previous contents');
          expect(await _events(server, 'read'), isEmpty);
          await _expectClosed(server);
        },
      );

      test(
        'a local open failure closes the remote handle before any read',
        () async {
          final server = await fixture();
          final destination = '${server.root.path}/missing/downloaded.bin';

          await expectLater(
            server.client.download(_remotePath, destination),
            throwsA(isA<FileSystemException>()),
          );

          expect(await _events(server, 'read'), isEmpty);
          await _expectClosed(server);
        },
      );

      test(
        'a local write failure stops reads and progress, then closes both handles',
        () async {
          final server = await fixture();
          final failure = FileSystemException('simulated disk full');
          final output = _OutputHandle(writeError: failure);
          final progress = <int>[];

          await expectLater(
            _withOutput(
              server,
              output,
              onProgress: (received, _) => progress.add(received),
            ),
            throwsA(same(failure)),
          );

          expect(progress, isEmpty);
          expect(output.closeCalls, 1);
          await _expectReadBudget(server, _chunkSize);
          await _expectClosed(server);
        },
      );

      test('a local close failure still closes the remote file', () async {
        final server = await fixture(size: 11);
        final failure = FileSystemException('simulated local close failure');
        final output = _OutputHandle(closeError: failure);

        await expectLater(_withOutput(server, output), throwsA(same(failure)));

        expect(output.bytes, _bytes(11));
        expect(output.closeCalls, 1);
        await _expectClosed(server);
      });

      test('an unfinished local write prevents early progress', () async {
        final server = await fixture();
        final gate = Completer<void>();
        final output = _OutputHandle(writeGate: gate.future);
        final progress = <int>[];
        final download = _withOutput(
          server,
          output,
          onProgress: (received, _) => progress.add(received),
        );

        await output.firstWrite.future.timeout(const Duration(seconds: 5));
        try {
          expect(progress, isEmpty);
          expect(output.bytes, isEmpty);
        } finally {
          gate.complete();
          await download;
        }

        expect(output.bytes, _bytes(2 * _chunkSize + 17));
        expect(output.closeCalls, 1);
        await _expectClosed(server);
      });

      test(
        'progress errors survive failures while closing both file handles',
        () async {
          final server = await fixture(
            faults: {
              'status': {
                'close': {_remotePath: SftpStatusCode.failure},
              },
            },
          );
          final failure = StateError('progress consumer failed');
          final output = _OutputHandle(
            closeError: FileSystemException('local close failed'),
          );

          await expectLater(
            _withOutput(server, output, onProgress: (_, __) => throw failure),
            throwsA(same(failure)),
          );

          expect(output.closeCalls, 1);
          await _expectReadBudget(server, _chunkSize);
          await _expectClosed(server);
        },
      );

      for (final method in [
        'download',
        'downloadBytes',
        'downloadBytesBounded',
      ]) {
        test('$method preserves a read error when CLOSE also fails', () async {
          final server = await fixture(
            faults: {
              'status': {
                'read': {_remotePath: SftpStatusCode.permissionDenied},
                'close': {_remotePath: SftpStatusCode.failure},
              },
            },
          );

          await expectLater(
            _readVia(method, server),
            throwsA(_status(SftpStatusCode.permissionDenied)),
          );

          await _expectClosed(server);
        });

        test(
          '$method reports a CLOSE failure after a successful read',
          () async {
            final server = await fixture(
              size: 11,
              faults: {
                'status': {
                  'close': {_remotePath: SftpStatusCode.failure},
                },
              },
            );

            await expectLater(
              _readVia(method, server),
              throwsA(_status(SftpStatusCode.failure)),
            );

            await _expectClosed(server);
          },
        );
      }

      test(
        'bounded download rejects known oversize files without reading',
        () async {
          final server = await fixture(size: _chunkSize + 1);

          await expectLater(
            server.client.downloadBytesBounded(
              _remotePath,
              maxBytes: _chunkSize,
            ),
            throwsA(isA<CliDownloadLimitException>()),
          );

          expect(await _events(server, 'read'), isEmpty);
          await _expectClosed(server);
        },
      );

      test(
        'bounded download preserves FSTAT errors when CLOSE also fails',
        () async {
          final server = await fixture(
            faults: {
              'status': {
                'fstat': {_remotePath: SftpStatusCode.permissionDenied},
                'close': {_remotePath: SftpStatusCode.failure},
              },
            },
          );

          await expectLater(
            server.client.downloadBytesBounded(
              _remotePath,
              maxBytes: 3 * _chunkSize,
            ),
            throwsA(_status(SftpStatusCode.permissionDenied)),
          );

          expect(await _events(server, 'read'), isEmpty);
          await _expectClosed(server);
        },
      );

      for (final advertisedSize in [null, 0]) {
        test(
          'bounded download counts actual bytes when FSTAT size is $advertisedSize',
          () async {
            final server = await fixture(
              size: _chunkSize + 17,
              faults: {
                'fstat_attrs': {
                  _remotePath: {'size': advertisedSize},
                },
              },
            );

            await expectLater(
              server.client.downloadBytesBounded(
                _remotePath,
                maxBytes: _chunkSize,
              ),
              throwsA(isA<CliDownloadLimitException>()),
            );

            await _expectReadBudget(server, _chunkSize + 1);
            await _expectClosed(server);
          },
        );
      }

      test(
        'bounded download accepts the exact limit and performs only an EOF probe',
        () async {
          final server = await fixture(size: _chunkSize);

          final bytes = await server.client.downloadBytesBounded(
            _remotePath,
            maxBytes: _chunkSize,
          );

          expect(bytes, _bytes(_chunkSize));
          await _expectReadBudget(server, _chunkSize + 1);
          await _expectClosed(server);
        },
      );

      test(
        'bounded download preserves its size-limit error when CLOSE fails',
        () async {
          final server = await fixture(
            faults: {
              'status': {
                'close': {_remotePath: SftpStatusCode.failure},
              },
            },
          );

          await expectLater(
            server.client.downloadBytesBounded(_remotePath, maxBytes: 1),
            throwsA(
              isA<CliDownloadLimitException>().having(
                (error) => error.maxBytes,
                'maxBytes',
                1,
              ),
            ),
          );

          expect(await _events(server, 'read'), isEmpty);
          await _expectClosed(server);
        },
      );

      test(
        'bounded download handles an empty file without leaking its handle',
        () async {
          final server = await fixture(size: 0);

          expect(
            await server.client.downloadBytesBounded(_remotePath, maxBytes: 1),
            isEmpty,
          );

          await _expectClosed(server);
        },
      );

      test('upload preserves its write error when CLOSE also fails', () async {
        final server = await fixture(
          allowWrite: true,
          faults: {
            'status': {
              'write': {_remotePath: SftpStatusCode.permissionDenied},
              'close': {_remotePath: SftpStatusCode.failure},
            },
          },
        );
        final progress = <int>[];

        await expectLater(
          server.client.upload(
            [1, 2, 3],
            'source.bin',
            '/',
            onProgress: (sent, _) => progress.add(sent),
          ),
          throwsA(_status(SftpStatusCode.permissionDenied)),
        );

        expect(progress, isEmpty);
        await _expectClosed(server);
      });

      test('upload reports a CLOSE failure after confirmed writes', () async {
        final server = await fixture(
          allowWrite: true,
          faults: {
            'status': {
              'close': {_remotePath: SftpStatusCode.failure},
            },
          },
        );

        await expectLater(
          server.client.upload([1, 2, 3], 'source.bin', '/'),
          throwsA(_status(SftpStatusCode.failure)),
        );

        expect(await File('${server.root.path}$_remotePath').readAsBytes(), [
          1,
          2,
          3,
        ]);
        await _expectClosed(server);
      });
    },
    skip: python == null
        ? 'Set CRISPER_SFTP_PYTHON to a Python with paramiko'
        : Platform.isWindows
        ? 'The loopback fixture requires native POSIX paths'
        : false,
    timeout: const Timeout(Duration(seconds: 30)),
  );
}

List<int> _bytes(int length) =>
    List<int>.generate(length, (index) => index % 251);

Matcher _status(int code) =>
    isA<SftpStatusError>().having((error) => error.code, 'status', code);

Future<List<Map<String, dynamic>>> _events(
  SftpFixture server,
  String operation,
) async => (await server.readEvents())
    .where(
      (event) =>
          event['operation'] == operation && event['path'] == _remotePath,
    )
    .toList();

Future<void> _expectClosed(SftpFixture server) async {
  final opened = await _events(server, 'open');
  final closed = await _events(server, 'close');
  expect(opened, hasLength(1));
  expect(
    closed,
    hasLength(1),
    reason: 'Remote CLOSE must happen before adapter.dispose',
  );
  expect(closed.single['handle'], opened.single['handle']);
}

Future<void> _expectReadBudget(SftpFixture server, int requestedBytes) async {
  final reads = await _events(server, 'read');
  expect(reads, isNotEmpty);
  var offset = 0;
  for (final read in reads) {
    expect(read['offset'], offset);
    offset += read['length'] as int;
    expect(offset, lessThanOrEqualTo(requestedBytes));
  }
  expect(offset, requestedBytes);
}

Future<void> _readVia(String method, SftpFixture server) async {
  switch (method) {
    case 'download':
      await server.client.download(
        _remotePath,
        '${server.root.path}/downloaded.bin',
      );
    case 'downloadBytes':
      await server.client.downloadBytes(_remotePath);
    case 'downloadBytesBounded':
      await server.client.downloadBytesBounded(
        _remotePath,
        maxBytes: 3 * _chunkSize,
      );
    default:
      throw ArgumentError.value(method, 'method');
  }
}

Future<void> _withOutput(
  SftpFixture server,
  _OutputHandle output, {
  void Function(int, int)? onProgress,
}) {
  final path = '${server.root.path}/controlled-output.bin';
  return IOOverrides.runZoned(
    () => server.client.download(_remotePath, path, onProgress: onProgress),
    createFile: (requestedPath) {
      if (requestedPath != path) {
        throw StateError('Unexpected local file: $requestedPath');
      }
      return _OutputFile(output);
    },
  );
}

/// A controlled destination supports both buffered sinks and direct writes.
/// Sink writes may queue; direct writes finish only when the gate is released.
/// This lets the test assert behavior without prescribing which API is used.
class _OutputFile implements File {
  _OutputFile(this.output);
  final _OutputHandle output;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    expect(mode, FileMode.write);
    return output;
  }

  @override
  IOSink openWrite({
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
  }) => _BufferedOutput(output);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected local file operation: ${invocation.memberName}',
  );
}

class _OutputHandle implements RandomAccessFile {
  _OutputHandle({this.writeError, this.closeError, this.writeGate});
  final Object? writeError;
  final Object? closeError;
  final Future<void>? writeGate;
  final firstWrite = Completer<void>();
  final bytes = <int>[];
  int closeCalls = 0;

  void markWriteStarted() {
    if (!firstWrite.isCompleted) firstWrite.complete();
  }

  @override
  Future<RandomAccessFile> writeFrom(
    List<int> buffer, [
    int start = 0,
    int? end,
  ]) async {
    markWriteStarted();
    await writeGate;
    if (writeError != null) throw writeError!;
    bytes.addAll(buffer.sublist(start, end));
    return this;
  }

  @override
  Future<void> close() async {
    closeCalls++;
    if (closeError != null) throw closeError!;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected local handle operation: ${invocation.memberName}',
  );
}

class _BufferedOutput implements IOSink {
  _BufferedOutput(this.output);
  final _OutputHandle output;
  final chunks = <List<int>>[];

  @override
  void add(List<int> data) {
    chunks.add(List<int>.of(data));
    output.markWriteStarted();
  }

  @override
  Future<void> close() async {
    try {
      for (final chunk in chunks) {
        await output.writeFrom(chunk);
      }
    } finally {
      await output.close();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected sink operation: ${invocation.memberName}',
  );
}
