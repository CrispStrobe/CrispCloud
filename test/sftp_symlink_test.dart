// Regression tests for #294 using a disposable, loopback-only SFTP server.
// CI supplies CRISPER_SFTP_PYTHON with paramiko; no external host is required.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:crisp_cloud/services/sftp_client_adapter.dart';
import 'package:crisp_cloud/services/sftp_config_service.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final python = Platform.environment['CRISPER_SFTP_PYTHON'];

  Future<_SftpFixture> fixture({bool allowRemove = false}) async {
    final server = await _SftpFixture.start(python!, allowRemove: allowRemove);
    addTearDown(server.close);
    return server;
  }

  group(
    'SFTP symbolic links',
    () {
      test(
        'relative, absolute and chained directory links can be entered',
        () async {
          final server = await fixture();
          await Directory('${server.root.path}/target/subfolder')
              .create(recursive: true);
          await File('${server.root.path}/target/readme.txt')
              .writeAsString('linked directory content');
          final links = {
            'relative-dir': 'target',
            'absolute-dir': '${server.root.path}/target',
            'chained-dir': 'relative-dir',
          };
          for (final link in links.entries) {
            await Link('${server.root.path}/${link.key}').create(link.value);
          }

          final listing = await server.client.listPath('/');
          final target = _entry(listing, 'folders', 'target');
          expect(target['isSymlink'], isNot(true));
          expect(target['symlinkTarget'], isNull);
          for (final link in links.entries) {
            final path = '/${link.key}';
            final entry = _entry(listing, 'folders', link.key);
            expect(entry['type'], 'folder');
            expect(entry['isSymlink'], isTrue);
            expect(entry['symlinkTarget'], link.value);
            expect(entry['path'], path);
            expect(entry['uuid'], path);
            expect(entry['modificationTime'], target['modificationTime']);

            final children = await server.client.listPath(path);
            final file = _entry(children, 'files', 'readme.txt');
            expect(file['path'], '$path/readme.txt');
            expect(file['uuid'], '$path/readme.txt');
            expect(file['isSymlink'], isNot(true));
            expect(
              _entry(children, 'folders', 'subfolder')['path'],
              '$path/subfolder',
            );
            expect(
              await server.client.downloadFileBytes('$path/readme.txt'),
              utf8.encode('linked directory content'),
            );

            final resolved = await server.client.resolvePath(path);
            expect(resolved, isNotNull);
            expect(resolved!['type'], 'folder');
            expect(resolved['isSymlink'], isTrue);
            expect(resolved['symlinkTarget'], link.value);
            expect(resolved['path'], path);
            expect(resolved['uuid'], path);
            expect(resolved['updatedAt'], target['modificationTime']);
          }
        },
      );

      test(
        'relative link targets are resolved from their containing directory',
        () async {
          final server = await fixture();
          await Directory('${server.root.path}/target').create();
          await Directory('${server.root.path}/shortcuts').create();
          await File('${server.root.path}/target/book.txt')
              .writeAsString('parent-relative link');
          await Link('${server.root.path}/shortcuts/books').create('../target');

          final listing = await server.client.listPath('/shortcuts');
          final link = _entry(listing, 'folders', 'books');
          expect(link['symlinkTarget'], '../target');
          expect(link['path'], '/shortcuts/books');
          expect(link['isSymlink'], isTrue);
          final children = await server.client.listPath('/shortcuts/books');
          expect(
            _entry(children, 'files', 'book.txt')['path'],
            '/shortcuts/books/book.txt',
          );
          expect(
            await server.client.downloadFileBytes('/shortcuts/books/book.txt'),
            utf8.encode('parent-relative link'),
          );
        },
      );

      test(
        'file links retain their identity and use target size and timestamp',
        () async {
          final server = await fixture();
          final payload = List<int>.generate(4099, (index) => index % 251);
          final modified = DateTime.utc(2020, 3, 4, 5, 6, 7);
          final target = File('${server.root.path}/target.bin');
          await target.writeAsBytes(payload);
          await target.setLastModified(modified);
          await Link('${server.root.path}/download.bin').create('target.bin');

          final listing = await server.client.listPath('/');
          final entry = _entry(listing, 'files', 'download.bin');
          expect(entry['type'], 'file');
          expect(entry['isSymlink'], isTrue);
          expect(entry['symlinkTarget'], 'target.bin');
          expect(entry['path'], '/download.bin');
          expect(entry['uuid'], '/download.bin');
          expect(entry['size'], payload.length);
          expect(
            DateTime.parse(entry['modificationTime'] as String).toUtc(),
            modified,
          );
          expect(
            _entry(listing, 'files', 'target.bin')['isSymlink'],
            isNot(true),
          );
          expect(
            await server.client.downloadFileBytes('/download.bin'),
            payload,
          );

          final resolved = await server.client.resolvePath('/download.bin');
          expect(resolved, isNotNull);
          expect(resolved!['type'], 'file');
          expect(resolved['isSymlink'], isTrue);
          expect(resolved['symlinkTarget'], 'target.bin');
          expect(resolved['path'], '/download.bin');
          expect(resolved['uuid'], '/download.bin');
          expect(resolved['size'], payload.length);
          expect(
            DateTime.parse(resolved['updatedAt'] as String).toUtc(),
            modified,
          );
        },
      );

      test('dangling, denied and cyclic targets do not break a directory listing', () async {
        final server = await fixture();
        final outside = await Directory.systemTemp.createTemp(
          'crispcloud_sftp_symlink_outside_',
        );
        addTearDown(() => outside.delete(recursive: true));
        await File('${outside.path}/secret.txt')
            .writeAsString('outside fixture');
        await File('${server.root.path}/healthy.txt')
            .writeAsString('still usable');
        await Directory('${server.root.path}/healthy-folder').create();
        final links = {
          'dangling': 'missing-target',
          // The fixture denies following targets outside its root regardless of
          // the operating-system user's permissions (including CI running root).
          'denied': outside.path,
          'cycle-a': 'cycle-b',
          'cycle-b': 'cycle-a',
          'self-cycle': 'self-cycle',
        };
        for (final link in links.entries) {
          await Link('${server.root.path}/${link.key}').create(link.value);
        }

        final listing = await server.client.listPath('/');
        expect(_entry(listing, 'folders', 'healthy-folder')['type'], 'folder');
        expect(
          _entry(listing, 'files', 'healthy.txt')['isSymlink'],
          isNot(true),
        );
        for (final link in links.entries) {
          final entry = _entry(listing, 'files', link.key);
          expect(entry['type'], 'file');
          expect(entry['isSymlink'], isTrue);
          expect(entry['symlinkTarget'], link.value);
          expect(entry['path'], '/${link.key}');
          final resolved = await server.client.resolvePath('/${link.key}');
          expect(resolved, isNotNull);
          expect(resolved!['type'], 'file');
          expect(resolved['isSymlink'], isTrue);
          expect(resolved['symlinkTarget'], link.value);
        }
        expect(
          await server.client.downloadFileBytes('/healthy.txt'),
          utf8.encode('still usable'),
        );
      });

      test(
        'deleting directory, file, dangling and cyclic links only unlinks them',
        () async {
          final server = await fixture(allowRemove: true);
          await Directory('${server.root.path}/keep').create();
          await File('${server.root.path}/keep/child.txt')
              .writeAsString('keep directory contents');
          await File('${server.root.path}/keep.txt').writeAsString('keep file');
          final links = {
            'directory-link': 'keep',
            'file-link': 'keep.txt',
            'dangling-link': 'absent',
            'cyclic-link': 'cyclic-link',
          };
          for (final link in links.entries) {
            await Link('${server.root.path}/${link.key}').create(link.value);
          }
          for (final name in links.keys) {
            await server.client.deletePath('/$name');
            expect(
              await FileSystemEntity.type(
                '${server.root.path}/$name',
                followLinks: false,
              ),
              FileSystemEntityType.notFound,
            );
          }
          expect(
            await File('${server.root.path}/keep/child.txt').readAsString(),
            'keep directory contents',
          );
          expect(
            await File('${server.root.path}/keep.txt').readAsString(),
            'keep file',
          );
        },
      );

      test(
        'recursive deletion does not enter links outside the deleted tree',
        () async {
          final server = await fixture(allowRemove: true);
          await Directory('${server.root.path}/keep/nested')
              .create(recursive: true);
          await File('${server.root.path}/keep/nested/precious.txt')
              .writeAsString('must survive recursive deletion');
          await Directory('${server.root.path}/trash/sub')
              .create(recursive: true);
          await File('${server.root.path}/trash/sub/discard.txt')
              .writeAsString('discard');
          await Link('${server.root.path}/trash/linked-keep').create('../keep');
          await Link('${server.root.path}/trash/sub/linked-keep')
              .create('../../keep');

          await server.client.deletePath('/trash');

          expect(
            await Directory('${server.root.path}/trash').exists(),
            isFalse,
          );
          expect(
            await File('${server.root.path}/keep/nested/precious.txt')
                .readAsString(),
            'must survive recursive deletion',
          );
        },
      );

      test(
        'exact-source checks still reject symlink leaves and parent components',
        () async {
          final server = await fixture();
          await Directory('${server.root.path}/target').create();
          await File('${server.root.path}/target/book.txt')
              .writeAsString('exact source');
          await Link('${server.root.path}/file-link').create('target/book.txt');
          await Link('${server.root.path}/directory-link').create('target');

          final exact = await server.client.statExactSource('/target/book.txt');
          expect(exact, isNotNull);
          expect(exact!['type'], 'file');
          expect(exact['isSymlink'], isNot(true));
          await expectLater(
            server.client.statExactSource('/file-link'),
            throwsA(isA<StateError>()),
          );
          await expectLater(
            server.client.statExactSource('/directory-link/book.txt'),
            throwsA(isA<StateError>()),
          );
        },
      );

      test(
        'the fixture keeps deletion disabled unless explicitly enabled',
        () async {
          final server = await fixture();
          await File('${server.root.path}/keep.txt').writeAsString('read only');
          await Directory('${server.root.path}/keep-directory').create();
          for (final path in ['/keep.txt', '/keep-directory']) {
            await expectLater(
              server.client.deletePath(path),
              throwsA(
                isA<SftpStatusError>().having(
                  (error) => error.code,
                  'code',
                  SftpStatusCode.permissionDenied,
                ),
              ),
            );
          }
          expect(
            await File('${server.root.path}/keep.txt').readAsString(),
            'read only',
          );
          expect(
            await Directory('${server.root.path}/keep-directory').exists(),
            isTrue,
          );
        },
      );
    },
    skip: python == null
        ? 'Set CRISPER_SFTP_PYTHON to a Python with paramiko'
        : Platform.isWindows
        ? 'The loopback fixture requires native POSIX symbolic links'
        : false,
    timeout: const Timeout(Duration(seconds: 60)),
  );
}

Map<String, dynamic> _entry(
  Map<String, dynamic> listing,
  String kind,
  String name,
) {
  final entries = (listing[kind] as List).cast<Map<String, dynamic>>();
  return entries.singleWhere((entry) => entry['name'] == name);
}

class _SftpFixture {
  _SftpFixture._(this.root)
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

  static Future<_SftpFixture> start(
    String python, {
    required bool allowRemove,
  }) async {
    final server = _SftpFixture._(
      await Directory.systemTemp.createTemp('crispcloud_sftp_symlink_'),
    );
    try {
      final process = await Process.start(python, [
        'test/support/sftp_fixture.py',
        server.root.path,
        'password',
        if (allowRemove) '--allow-remove',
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
