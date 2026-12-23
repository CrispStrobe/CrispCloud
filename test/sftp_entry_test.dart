import 'package:crisp_storage/crisp_storage.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';

final _file = SftpFileAttrs(mode: const SftpFileMode.value(0x81a4), size: 23);
final _directory = SftpFileAttrs(mode: const SftpFileMode.value(0x41ed));
final _link = SftpFileAttrs(mode: const SftpFileMode.value(0xa1ff), size: 7);

void main() {
  group('SFTP entry metadata', () {
    test('ordinary entries need no additional requests', () async {
      for (final attrs in [_file, _directory]) {
        final client = _SftpProbe();
        final entry = await readSftpBrowsableEntry(client, '/plain', attrs);
        expect(entry.attrs, same(attrs));
        expect(entry.isSymlink, isFalse);
        expect(entry.symlinkTarget, isNull);
        expect(client.calls, isEmpty);
      }
    });

    test(
      'target attributes retain alias identity and the raw target',
      () async {
        final client = _SftpProbe()
          ..onStat = (path, follow) async {
            expect(path, '/shortcuts/alias');
            expect(follow, isTrue);
            return _directory;
          }
          ..onReadlink = (_) async => '../target';
        final entry = await readSftpBrowsableEntry(
          client,
          '/shortcuts/alias',
          _link,
        );
        expect(entry.attrs, same(_directory));
        expect(entry.isSymlink, isTrue);
        expect(entry.symlinkTarget, '../target');
        expect(client.calls, [
          'stat:/shortcuts/alias',
          'readlink:/shortcuts/alias',
        ]);
      },
    );

    for (final attrs in [
      SftpFileAttrs(),
      SftpFileAttrs(mode: SftpFileMode()),
    ]) {
      test(
        'missing or unknown READDIR type uses LSTAT: ${attrs.type}',
        () async {
          final client = _SftpProbe()
            ..onStat = (_, follow) async {
              expect(follow, isFalse);
              return _directory;
            };
          final entry = await readSftpBrowsableEntry(client, '/folder', attrs);
          expect(entry.attrs, same(_directory));
          expect(entry.isSymlink, isFalse);
          expect(client.calls, ['lstat:/folder']);
        },
      );
    }

    test('a recovered link type is then followed for display', () async {
      final client = _SftpProbe()
        ..onStat = (_, follow) async {
          return follow ? _file : _link;
        }
        ..onReadlink = (_) async => 'original';
      final entry = await readSftpBrowsableEntry(
        client,
        '/alias',
        SftpFileAttrs(),
      );
      expect(entry.attrs, same(_file));
      expect(entry.isSymlink, isTrue);
      expect(entry.symlinkTarget, 'original');
      expect(client.calls, ['lstat:/alias', 'stat:/alias', 'readlink:/alias']);
    });

    for (final code in [2, 3, 4, 8]) {
      test(
        'unavailable target status $code preserves link and READLINK',
        () async {
          final client = _SftpProbe()
            ..onStat = (_, _) async {
              throw SftpStatusError(code, 'target unavailable');
            }
            ..onReadlink = (_) async => 'missing-or-denied';
          final entry = await readSftpBrowsableEntry(client, '/alias', _link);
          expect(entry.attrs, same(_link));
          expect(entry.isSymlink, isTrue);
          expect(entry.symlinkTarget, 'missing-or-denied');
        },
      );

      test('optional READLINK status $code retains target type', () async {
        final client = _SftpProbe()
          ..onStat = (_, _) async {
            return _directory;
          }
          ..onReadlink = (_) async =>
              throw SftpStatusError(code, 'no target text');
        final entry = await readSftpBrowsableEntry(client, '/alias', _link);
        expect(entry.attrs, same(_directory));
        expect(entry.isSymlink, isTrue);
        expect(entry.symlinkTarget, isNull);
      });

      test('optional LSTAT status $code retains the READDIR entry', () async {
        final attrs = SftpFileAttrs(size: 81);
        final client = _SftpProbe()
          ..onStat = (_, _) async =>
              throw SftpStatusError(code, 'entry changed');
        final entry = await readSftpBrowsableEntry(client, '/unknown', attrs);
        expect(entry.attrs, same(attrs));
        expect(entry.isSymlink, isFalse);
        expect(client.calls, ['lstat:/unknown']);
      });
    }

    for (final failure in <Object>[
      SftpStatusError(SftpStatusCode.badMessage, 'malformed reply'),
      SftpStatusError(SftpStatusCode.noConnection, 'not connected'),
      SftpStatusError(SftpStatusCode.connectionLost, 'disconnected'),
      SftpAbortError('cancelled'),
      StateError('unexpected transport error'),
    ]) {
      for (final operation in ['stat', 'readlink', 'lstat']) {
        test(
          '$operation propagates ${failure.runtimeType}: $failure',
          () async {
            final client = _SftpProbe()
              ..onStat = (_, _) async {
                if (operation != 'readlink') throw failure;
                return _directory;
              }
              ..onReadlink = (_) async => throw failure;
            await expectLater(
              readSftpBrowsableEntry(
                client,
                '/alias',
                operation == 'lstat' ? SftpFileAttrs() : _link,
              ),
              throwsA(same(failure)),
            );
          },
        );
      }
    }
  });

  group('SFTP paths', () {
    test('valid POSIX filenames and alias parent semantics are preserved', () {
      for (final name in [
        'résumé.txt',
        '.hidden',
        'a b',
        "a'b",
        r'a\b',
        'a:1',
      ]) {
        expect(sftpChildPath('/alias/../docs', name), '/alias/../docs/$name');
      }
    });

    for (final name in [
      '',
      '.',
      '..',
      '/',
      '/other',
      '../other',
      'a/b',
      'a\u0000b',
    ]) {
      test('rejects a non-child directory entry: ${name.codeUnits}', () {
        expect(() => sftpChildPath('/selected', name), throwsFormatException);
      });
    }

    test('trailing separators cannot hide a symlink from LSTAT', () {
      expect(sftpEntryPath('/alias///'), '/alias');
      expect(sftpEntryPath('alias/'), 'alias');
      expect(sftpEntryPath('/alias/../file/'), '/alias/../file');
      expect(sftpEntryPath('/'), '/');
      expect(sftpEntryPath('///'), '/');
      expect(sftpDeletionPath('/alias///'), '/alias');
    });

    for (final path in [
      '',
      '/',
      '///',
      '.',
      './',
      '..',
      '../',
      '/dir/.',
      '/dir/../',
      '/a\u0000b',
    ]) {
      test('refuses deletion of an ambiguous/root path: ${path.codeUnits}', () {
        expect(() => sftpDeletionPath(path), throwsArgumentError);
      });
    }
  });

  group('SFTP directory creation', () {
    test('successful creation does not perform an extra STAT', () async {
      final client = _SftpProbe()..onMkdir = (_) async {};
      await createSftpDirectory(client, '/new/');
      expect(client.calls, ['mkdir:/new']);
    });

    test(
      'generic existing-directory failure is idempotent after LSTAT',
      () async {
        final client = _SftpProbe()
          ..onMkdir = (_) async {
            throw SftpStatusError(4, 'exists');
          }
          ..onStat = (_, follow) async {
            expect(follow, isFalse);
            return _directory;
          };
        await createSftpDirectory(client, '/existing/');
        expect(client.calls, ['mkdir:/existing', 'lstat:/existing']);
      },
    );

    for (final attrs in [_file, _link, SftpFileAttrs()]) {
      test('a ${attrs.type} collision is not a successful mkdir', () async {
        final failure = SftpStatusError(4, 'exists but not a directory');
        final client = _SftpProbe()
          ..onMkdir = (_) async {
            throw failure;
          }
          ..onStat = (_, _) async => attrs;
        await expectLater(
          createSftpDirectory(client, '/collision'),
          throwsA(same(failure)),
        );
      });
    }

    test('missing path preserves the original creation failure', () async {
      final failure = SftpStatusError(4, 'quota exceeded');
      final client = _SftpProbe()
        ..onMkdir = (_) async {
          throw failure;
        }
        ..onStat = (_, _) async => throw SftpStatusError(2, 'missing');
      await expectLater(
        createSftpDirectory(client, '/new'),
        throwsA(same(failure)),
      );
    });

    for (final code in [2, 3, 5, 6, 7, 8]) {
      test(
        'mkdir failure $code is not hidden by probing an existing path',
        () async {
          final failure = SftpStatusError(code, 'cannot create');
          final client = _SftpProbe()..onMkdir = (_) async => throw failure;
          await expectLater(
            createSftpDirectory(client, '/new'),
            throwsA(same(failure)),
          );
          expect(client.calls, ['mkdir:/new']);
        },
      );
    }
  });
}

/// A protocol-free client verifies request choices and error propagation.
/// Unexpected requests fail immediately rather than returning dummy metadata.
class _SftpProbe implements SftpClient {
  final List<String> calls = [];
  Future<SftpFileAttrs> Function(String, bool)? onStat;
  Future<String> Function(String)? onReadlink;
  Future<void> Function(String)? onMkdir;

  @override
  Future<SftpFileAttrs> stat(String path, {bool followLink = true}) async {
    calls.add('${followLink ? 'stat' : 'lstat'}:$path');
    if (onStat == null) throw StateError('Unexpected STAT: $path');
    return onStat!(path, followLink);
  }

  @override
  Future<String> readlink(String path) async {
    calls.add('readlink:$path');
    if (onReadlink == null) throw StateError('Unexpected READLINK: $path');
    return onReadlink!(path);
  }

  @override
  Future<void> mkdir(String path, [SftpFileAttrs? attrs]) async {
    calls.add('mkdir:$path');
    if (onMkdir == null) throw StateError('Unexpected MKDIR: $path');
    await onMkdir!(path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected SFTP call: ${invocation.memberName}');
}
