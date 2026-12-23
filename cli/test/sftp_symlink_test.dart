import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:test/test.dart';

import 'support/sftp_fixture.dart';

void main() {
  final python = Platform.environment['CRISPER_SFTP_PYTHON'];

  Future<SftpFixture> fixture({
    bool allowRemove = false,
    bool allowWrite = false,
    Map<String, Object?> faults = const {},
  }) async {
    final server = await SftpFixture.start(
      python!,
      allowRemove: allowRemove,
      allowWrite: allowWrite,
      faults: faults,
    );
    addTearDown(server.close);
    return server;
  }

  group(
    'CLI SFTP loopback regressions',
    () {
      test('directory links retain their aliases and can be listed', () async {
        final server = await fixture();
        await Directory('${server.root.path}/target').create();
        await Directory('${server.root.path}/shortcuts').create();
        await File(
          '${server.root.path}/target/book.txt',
        ).writeAsString('through a directory link');
        final links = {
          'relative': '../target',
          'absolute': '${server.root.path}/target',
          'chained': 'relative',
        };
        for (final entry in links.entries) {
          await Link(
            '${server.root.path}/shortcuts/${entry.key}',
          ).create(entry.value);
        }

        final listing = await server.client.list('/shortcuts');
        for (final link in links.entries) {
          final item = listing.singleWhere((item) => item.name == link.key);
          final path = '/shortcuts/${link.key}';
          expect(item.isDirectory, isTrue);
          expect(item.path, path);
          expect(item.toJson()['isSymlink'], isTrue);
          expect(item.toJson()['symlinkTarget'], link.value);
          final children = await server.client.list(path);
          expect(children.single.path, '$path/book.txt');
          expect(
            await server.client.downloadBytes(children.single.path),
            utf8.encode('through a directory link'),
          );
          final resolved = await server.client.stat('$path///');
          expect(resolved, isNotNull);
          expect(resolved!.path, path);
          expect(resolved.isDirectory, isTrue);
          expect(resolved.toJson()['isSymlink'], isTrue);
          expect(resolved.toJson()['symlinkTarget'], link.value);
        }
      });

      test(
        'file links use target size and keep link metadata in stat',
        () async {
          final server = await fixture();
          final bytes = List<int>.generate(4099, (index) => index % 251);
          final target = File('${server.root.path}/target.bin');
          final modified = DateTime.utc(2020, 3, 4, 5, 6, 7);
          await target.writeAsBytes(bytes);
          await target.setLastModified(modified);
          await Link('${server.root.path}/alias.bin').create('target.bin');

          final listing = await server.client.list('/');
          final item = listing.singleWhere((item) => item.name == 'alias.bin');
          expect(item.isDirectory, isFalse);
          expect(item.size, bytes.length);
          expect(DateTime.parse(item.modifiedAt!).toUtc(), modified);
          expect(item.toJson()['isSymlink'], isTrue);
          expect(item.toJson()['symlinkTarget'], 'target.bin');
          final resolved = await server.client.stat('/alias.bin');
          expect(resolved, isNotNull);
          expect(resolved!.toJson(), item.toJson());
          expect(await server.client.downloadBytes('/alias.bin'), bytes);
        },
      );

      test(
        'dangling and cyclic links remain visible without hiding siblings',
        () async {
          final server = await fixture();
          await File(
            '${server.root.path}/ordinary.txt',
          ).writeAsString('healthy');
          final links = {'dangling': 'absent', 'cycle': 'cycle'};
          for (final link in links.entries) {
            await Link('${server.root.path}/${link.key}').create(link.value);
          }
          final listing = await server.client.list('/');
          expect(listing.any((item) => item.name == 'ordinary.txt'), isTrue);
          for (final link in links.entries) {
            final item = listing.singleWhere((item) => item.name == link.key);
            expect(item.isDirectory, isFalse);
            expect(item.toJson()['isSymlink'], isTrue);
            expect(item.toJson()['symlinkTarget'], link.value);
            final resolved = await server.client.stat('/${link.key}');
            expect(resolved, isNotNull);
            expect(resolved!.toJson()['isSymlink'], isTrue);
          }
          expect(await server.client.stat('/missing'), isNull);
        },
      );

      test(
        'unsupported READLINK does not hide a browsable directory link',
        () async {
          final server = await fixture(
            faults: {
              'status': {
                'readlink': {'*': SftpStatusCode.opUnsupported},
              },
            },
          );
          await Directory('${server.root.path}/target').create();
          await Link('${server.root.path}/alias').create('target');
          final listing = await server.client.list('/');
          final item = listing.singleWhere((item) => item.name == 'alias');
          expect(item.isDirectory, isTrue);
          expect(item.toJson()['isSymlink'], isTrue);
          expect(item.toJson().containsKey('symlinkTarget'), isFalse);
          expect(await server.client.list('/alias'), isEmpty);
        },
      );

      test(
        'sparse READDIR attributes recover folders and symbolic links',
        () async {
          final server = await fixture(
            faults: {
              'readdir_attrs': {
                '/folder': {'mode': null},
                '/alias': {'mode': null},
                '/permissions-only': {'mode': 493},
                '/ordinary.txt': {'mode': null, 'size': null},
              },
            },
          );
          await Directory('${server.root.path}/folder').create();
          await Directory('${server.root.path}/permissions-only').create();
          await Link('${server.root.path}/alias').create('folder');
          await File(
            '${server.root.path}/ordinary.txt',
          ).writeAsString('healthy');

          final listing = await server.client.list('/');
          for (final name in ['folder', 'alias', 'permissions-only']) {
            expect(
              listing.singleWhere((item) => item.name == name).isDirectory,
              isTrue,
            );
          }
          final alias = listing.singleWhere((item) => item.name == 'alias');
          expect(alias.toJson()['isSymlink'], isTrue);
          expect(alias.toJson()['symlinkTarget'], 'folder');
          final ordinary = listing.singleWhere(
            (item) => item.name == 'ordinary.txt',
          );
          expect(ordinary.isDirectory, isFalse);
          expect(ordinary.size, 7);
        },
      );

      test(
        'stat preserves permission errors instead of claiming absence',
        () async {
          final server = await fixture(
            faults: {
              'status': {
                'stat': {'/denied': SftpStatusCode.permissionDenied},
                'lstat': {'/denied': SftpStatusCode.permissionDenied},
              },
            },
          );
          await expectLater(
            server.client.stat('/denied'),
            throwsA(_status(SftpStatusCode.permissionDenied)),
          );
        },
      );

      for (final code in [
        SftpStatusCode.badMessage,
        SftpStatusCode.noConnection,
        SftpStatusCode.connectionLost,
      ]) {
        test(
          'target STAT protocol/session status $code fails the listing',
          () async {
            final server = await fixture(
              faults: {
                'status': {
                  'stat': {'/alias': code},
                },
              },
            );
            await Directory('${server.root.path}/target').create();
            await Link('${server.root.path}/alias').create('target');
            await expectLater(server.client.list('/'), throwsA(_status(code)));
          },
        );
      }

      for (final suffix in ['', '/', '///']) {
        test(
          'delete unlinks a directory alias with suffix "$suffix"',
          () async {
            final server = await fixture(allowRemove: true);
            await Directory('${server.root.path}/keep').create();
            await File(
              '${server.root.path}/keep/precious.txt',
            ).writeAsString('must survive');
            await Link('${server.root.path}/alias').create('keep');

            await server.client.delete('/alias$suffix');

            expect(
              await FileSystemEntity.type(
                '${server.root.path}/alias',
                followLinks: false,
              ),
              FileSystemEntityType.notFound,
            );
            expect(
              await File(
                '${server.root.path}/keep/precious.txt',
              ).readAsString(),
              'must survive',
            );
          },
        );
      }

      test(
        'recursive delete removes nested aliases without entering their targets',
        () async {
          final server = await fixture(allowRemove: true);
          await Directory('${server.root.path}/keep').create();
          await File(
            '${server.root.path}/keep/precious.txt',
          ).writeAsString('must survive');
          await Directory(
            '${server.root.path}/trash/sub',
          ).create(recursive: true);
          await File(
            '${server.root.path}/trash/sub/discard.txt',
          ).writeAsString('discard');
          await Link(
            '${server.root.path}/trash/sub/alias',
          ).create('../../keep');
          await server.client.delete('/trash');
          expect(
            await Directory('${server.root.path}/trash').exists(),
            isFalse,
          );
          expect(
            await File('${server.root.path}/keep/precious.txt').readAsString(),
            'must survive',
          );
        },
      );

      test(
        'recursive delete rechecks sparse and stale READDIR entry types',
        () async {
          final server = await fixture(
            allowRemove: true,
            faults: {
              'readdir_attrs': {
                '/trash/nested': {'mode': null},
                '/trash/alias': {'mode': 16877},
              },
            },
          );
          await Directory('${server.root.path}/keep').create();
          await File(
            '${server.root.path}/keep/precious.txt',
          ).writeAsString('must survive');
          await Directory(
            '${server.root.path}/trash/nested',
          ).create(recursive: true);
          await File(
            '${server.root.path}/trash/nested/discard.txt',
          ).writeAsString('discard');
          await Link('${server.root.path}/trash/alias').create('../keep');

          await server.client.delete('/trash');

          expect(
            await Directory('${server.root.path}/trash').exists(),
            isFalse,
          );
          expect(
            await File('${server.root.path}/keep/precious.txt').readAsString(),
            'must survive',
          );
        },
      );

      test(
        'malformed READDIR names fail before any sibling is removed',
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
          await File(
            '${server.root.path}/trash/child.txt',
          ).writeAsString('child survives');
          await File(
            '${server.root.path}/keep.txt',
          ).writeAsString('outside survives');

          await expectLater(
            server.client.list('/trash'),
            throwsFormatException,
          );
          await expectLater(
            server.client.delete('/trash'),
            throwsFormatException,
          );

          expect(
            await File('${server.root.path}/trash/child.txt').readAsString(),
            'child survives',
          );
          expect(
            await File('${server.root.path}/keep.txt').readAsString(),
            'outside survives',
          );
        },
      );

      test(
        'mkdir creates and accepts ordinary directories but rejects collisions',
        () async {
          final server = await fixture(allowWrite: true);
          await server.client.createDirectory('/new');
          expect(await Directory('${server.root.path}/new').exists(), isTrue);
          await server.client.createDirectory('/new/');
          await File('${server.root.path}/file').writeAsString('keep');
          await Link('${server.root.path}/alias').create('new');
          for (final path in ['/file', '/alias', '/missing/child']) {
            await expectLater(
              server.client.createDirectory(path),
              throwsA(isA<SftpStatusError>()),
            );
          }
          expect(await File('${server.root.path}/file').readAsString(), 'keep');
        },
      );

      test('mkdir does not hide permission failures', () async {
        final server = await fixture();
        await expectLater(
          server.client.createDirectory('/denied'),
          throwsA(_status(SftpStatusCode.permissionDenied)),
        );
        expect(await Directory('${server.root.path}/denied').exists(), isFalse);
      });

      test(
        'multi-chunk upload preserves every byte and reports cumulative progress',
        () async {
          final server = await fixture(allowWrite: true);
          final bytes = List<int>.generate(
            3 * 32768 + 17,
            (index) => index % 251,
          );
          final progress = <(int, int)>[];
          await server.client.upload(
            bytes,
            'uploaded.bin',
            '/',
            onProgress: (sent, total) => progress.add((sent, total)),
          );
          expect(
            await File('${server.root.path}/uploaded.bin').length(),
            bytes.length,
          );
          expect(
            await File('${server.root.path}/uploaded.bin').readAsBytes(),
            bytes,
          );
          expect(await server.client.downloadBytes('/uploaded.bin'), bytes);
          expect(progress, [
            (32768, bytes.length),
            (65536, bytes.length),
            (98304, bytes.length),
            (bytes.length, bytes.length),
          ]);
        },
      );

      test(
        'empty and boundary uploads replace the previous file without stale bytes',
        () async {
          final server = await fixture(allowWrite: true);
          for (final size in [32769, 32768, 1, 0]) {
            final bytes = List<int>.generate(
              size,
              (index) => (index + size) % 251,
            );
            await server.client.upload(bytes, 'overwrite.bin', '/');
            expect(
              await File('${server.root.path}/overwrite.bin').readAsBytes(),
              bytes,
            );
          }
        },
      );

      test(
        'a rejected write raises its error and does not report successful progress',
        () async {
          final server = await fixture(
            allowWrite: true,
            faults: {
              'status': {
                'write': {'/denied.bin': SftpStatusCode.permissionDenied},
              },
            },
          );
          final progress = <int>[];
          await expectLater(
            server.client.upload(
              [1, 2, 3],
              'denied.bin',
              '/',
              onProgress: (sent, _) => progress.add(sent),
            ),
            throwsA(_status(SftpStatusCode.permissionDenied)),
          );
          expect(progress, isEmpty);
        },
      );
    },
    skip: python == null
        ? 'Set CRISPER_SFTP_PYTHON to a Python with paramiko'
        : Platform.isWindows
        ? 'The loopback fixture requires native POSIX symbolic links'
        : false,
  );
}

Matcher _status(int code) =>
    isA<SftpStatusError>().having((error) => error.code, 'status', code);
