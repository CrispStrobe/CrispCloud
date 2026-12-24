// Live counterpart of sftp_symlink_test.dart (#294): the same symbolic-link
// cases against a real OpenSSH server instead of the paramiko fixture.
//
// Requires SFTP_HOST, SFTP_USER and either SFTP_PASSWORD or
// SFTP_PRIVATE_KEY_FILE (an unencrypted key; SFTP_PORT defaults to 22).
// The account must be allowed to run `ln`, `stat` and `rm` over SSH, because
// the links are made and checked from the shell, independently of the adapter.
// Everything happens under one fresh directory in /tmp, removed afterwards.
//
// Run with: flutter test --tags live test/sftp_symlink_live_test.dart
@Tags(['live'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:crisp_cloud/services/sftp_client_adapter.dart';
import 'package:crisp_cloud/services/sftp_config_service.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final host = Platform.environment['SFTP_HOST'];
  final user = Platform.environment['SFTP_USER'];
  final password = Platform.environment['SFTP_PASSWORD'];
  final keyFile = Platform.environment['SFTP_PRIVATE_KEY_FILE'];
  final port = int.parse(Platform.environment['SFTP_PORT'] ?? '22');

  if (host == null || user == null || (password == null && keyFile == null)) {
    test(
      'SKIPPED: SFTP_HOST, SFTP_USER, and SFTP_PASSWORD or '
      'SFTP_PRIVATE_KEY_FILE not set',
      () {},
      skip: 'Set SFTP env vars to run live tests',
    );
    return;
  }

  late SSHClient shell;
  late SFTPClientAdapter client;
  late Directory configDir;
  String? root;
  var caseNumber = 0;

  String quote(String value) => "'${value.replaceAll("'", r"'\''")}'";

  /// Runs [command] on the server and returns its standard output.
  Future<String> sh(String command) async {
    final session = await shell.execute(command);
    final stdout = StringBuffer();
    final stderr = StringBuffer();
    await Future.wait([
      session.stdout
          .cast<List<int>>()
          .transform(utf8.decoder)
          .forEach(stdout.write),
      session.stderr
          .cast<List<int>>()
          .transform(utf8.decoder)
          .forEach(stderr.write),
    ]);
    await session.done;
    if (session.exitCode != 0) {
      fail('`$command` exited ${session.exitCode}: $stderr');
    }
    return stdout.toString();
  }

  /// Creates a fresh case directory and returns its absolute path.
  Future<String> caseDir() async {
    final dir = '$root/case${caseNumber++}';
    await sh('mkdir -p ${quote(dir)}');
    return dir;
  }

  Future<void> link(String target, String path) =>
      sh('ln -s ${quote(target)} ${quote(path)}');

  Future<void> write(String path, String content) => sh(
    'mkdir -p ${quote(File(path).parent.path)} && '
    'printf %s ${quote(content)} > ${quote(path)}',
  );

  /// The type of [path] without following links: `missing`, `link`,
  /// `directory` or `file`.
  Future<String> kind(String path) async => (await sh(
    'p=${quote(path)}; if [ -L "\$p" ]; then echo link; '
    'elif [ -d "\$p" ]; then echo directory; '
    'elif [ -e "\$p" ]; then echo file; else echo missing; fi',
  )).trim();

  setUpAll(() async {
    configDir = await Directory.systemTemp.createTemp('crispcloud_sftp_live_');
    final key = keyFile == null ? null : await File(keyFile).readAsString();
    shell = SSHClient(
      await SSHSocket.connect(host, port, timeout: const Duration(seconds: 15)),
      username: user,
      onPasswordRequest: password == null ? null : () => password,
      identities: key == null ? null : SSHKeyPair.fromPem(key),
    );
    await shell.authenticated;
    root = (await sh('mktemp -d /tmp/crispcloud_sftp_symlink_live_XXXXXX'))
        .trim();

    SharedPreferences.setMockInitialValues({});
    client = SFTPClientAdapter(
      config: SFTPConfigService(
        configPath: configDir.path,
        secureStorage: InMemorySecureStorage(),
      ),
    );
    // The host is the operator's own test server, reached by address.
    client.confirmHostKey = (_, _) async => true;
    if (key != null) {
      await client.loginWithPrivateKey('$user@$host:$port', key, null);
    } else {
      await client.login('$user@$host:$port', password!);
    }
  });

  tearDownAll(() async {
    try {
      await client.logout();
    } catch (_) {}
    try {
      final dir = root;
      if (dir != null && dir.startsWith('/tmp/crispcloud_sftp_symlink_live_')) {
        await sh('rm -rf ${quote(dir)}');
      }
    } finally {
      shell.close();
      await configDir.delete(recursive: true);
    }
  });

  test(
    'relative, absolute and chained directory links can be entered',
    () async {
      final dir = await caseDir();
      await write('$dir/target/readme.txt', 'linked directory content');
      await sh('mkdir -p ${quote('$dir/target/subfolder')}');
      final links = {
        'relative-dir': 'target',
        'absolute-dir': '$dir/target',
        'chained-dir': 'relative-dir',
      };
      for (final entry in links.entries) {
        await link(entry.value, '$dir/${entry.key}');
      }

      final listing = await client.listPath(dir);
      final target = _entry(listing, 'folders', 'target');
      expect(target['isSymlink'], isNot(true));
      for (final entry in links.entries) {
        final path = '$dir/${entry.key}';
        final item = _entry(listing, 'folders', entry.key);
        expect(item['type'], 'folder');
        expect(item['isSymlink'], isTrue);
        expect(item['symlinkTarget'], entry.value);
        expect(item['path'], path);
        expect(item['uuid'], path);
        expect(item['modificationTime'], target['modificationTime']);

        final children = await client.listPath(path);
        expect(
          _entry(children, 'files', 'readme.txt')['path'],
          '$path/readme.txt',
        );
        expect(
          _entry(children, 'folders', 'subfolder')['path'],
          '$path/subfolder',
        );
        expect(
          await client.downloadFileBytes('$path/readme.txt'),
          utf8.encode('linked directory content'),
        );

        final resolved = await client.resolvePath(path);
        expect(resolved, isNotNull);
        expect(resolved!['type'], 'folder');
        expect(resolved['isSymlink'], isTrue);
        expect(resolved['symlinkTarget'], entry.value);
        expect(resolved['path'], path);
      }
    },
  );

  test(
    'relative link targets are resolved from their containing directory',
    () async {
      final dir = await caseDir();
      await write('$dir/target/book.txt', 'parent-relative link');
      await sh('mkdir -p ${quote('$dir/shortcuts')}');
      await link('../target', '$dir/shortcuts/books');

      final item = _entry(
        await client.listPath('$dir/shortcuts'),
        'folders',
        'books',
      );
      expect(item['symlinkTarget'], '../target');
      expect(item['isSymlink'], isTrue);
      expect(
        await client.downloadFileBytes('$dir/shortcuts/books/book.txt'),
        utf8.encode('parent-relative link'),
      );
    },
  );

  test(
    'file links keep their identity and report the target size and time',
    () async {
      final dir = await caseDir();
      final payload = List<int>.generate(4099, (index) => index % 251);
      final upload = File('${configDir.path}/payload.bin');
      await upload.writeAsBytes(payload);
      await client.uploadFile(await upload.readAsBytes(), 'target.bin', dir);
      await sh('touch -h -d 2020-03-04T05:06:07Z ${quote('$dir/target.bin')}');
      await link('target.bin', '$dir/download.bin');

      final listing = await client.listPath(dir);
      final item = _entry(listing, 'files', 'download.bin');
      expect(item['type'], 'file');
      expect(item['isSymlink'], isTrue);
      expect(item['symlinkTarget'], 'target.bin');
      expect(item['size'], payload.length);
      expect(
        DateTime.parse(item['modificationTime'] as String).toUtc(),
        DateTime.utc(2020, 3, 4, 5, 6, 7),
      );
      expect(_entry(listing, 'files', 'target.bin')['isSymlink'], isNot(true));
      expect(await client.downloadFileBytes('$dir/download.bin'), payload);
    },
  );

  test('dangling and cyclic links do not break a directory listing', () async {
    final dir = await caseDir();
    await write('$dir/healthy.txt', 'still usable');
    final links = {
      'dangling': 'missing-target',
      'cycle-a': 'cycle-b',
      'cycle-b': 'cycle-a',
      'self-cycle': 'self-cycle',
    };
    for (final entry in links.entries) {
      await link(entry.value, '$dir/${entry.key}');
    }

    final listing = await client.listPath(dir);
    for (final entry in links.entries) {
      final item = _entry(listing, 'files', entry.key);
      expect(item['isSymlink'], isTrue);
      expect(item['symlinkTarget'], entry.value);
      final resolved = await client.resolvePath('$dir/${entry.key}');
      expect(resolved, isNotNull);
      expect(resolved!['isSymlink'], isTrue);
    }
    expect(
      await client.downloadFileBytes('$dir/healthy.txt'),
      utf8.encode('still usable'),
    );
  });

  test(
    'deleting directory, file, dangling and cyclic links only unlinks them',
    () async {
      final dir = await caseDir();
      await write('$dir/keep/child.txt', 'keep directory contents');
      await write('$dir/keep.txt', 'keep file');
      final links = {
        'directory-link': 'keep',
        'file-link': 'keep.txt',
        'dangling-link': 'absent',
        'cyclic-link': 'cyclic-link',
      };
      for (final entry in links.entries) {
        await link(entry.value, '$dir/${entry.key}');
      }
      for (final name in links.keys) {
        expect(await kind('$dir/$name'), 'link');
        await client.deletePath('$dir/$name');
        expect(await kind('$dir/$name'), 'missing', reason: name);
      }
      expect(
        await sh('cat ${quote('$dir/keep/child.txt')}'),
        'keep directory contents',
      );
      expect(await sh('cat ${quote('$dir/keep.txt')}'), 'keep file');
    },
  );

  test(
    'recursive deletion does not enter links outside the deleted tree',
    () async {
      final dir = await caseDir();
      await write('$dir/keep/nested/precious.txt', 'must survive');
      await write('$dir/trash/sub/discard.txt', 'discard');
      await link('../keep', '$dir/trash/linked-keep');
      await link('../../keep', '$dir/trash/sub/linked-keep');
      await link('$dir/keep', '$dir/trash/absolute-keep');

      await client.deletePath('$dir/trash');

      expect(await kind('$dir/trash'), 'missing');
      expect(
        await sh('cat ${quote('$dir/keep/nested/precious.txt')}'),
        'must survive',
      );
    },
  );

  test(
    'exact-source checks reject symlink leaves and parent components',
    () async {
      final dir = await caseDir();
      await write('$dir/target/book.txt', 'exact source');
      await link('target/book.txt', '$dir/file-link');
      await link('target', '$dir/directory-link');

      final exact = await client.statExactSource('$dir/target/book.txt');
      expect(exact, isNotNull);
      expect(exact!['type'], 'file');
      await expectLater(
        client.statExactSource('$dir/file-link'),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        client.statExactSource('$dir/directory-link/book.txt'),
        throwsA(isA<StateError>()),
      );
    },
  );

  test('files uploaded through a directory link land in its target', () async {
    final dir = await caseDir();
    await sh('mkdir -p ${quote('$dir/target')}');
    await link('target', '$dir/via-link');

    await client.uploadFile(
      utf8.encode('through the link'),
      'uploaded.txt',
      '$dir/via-link',
    );

    expect(await kind('$dir/via-link'), 'link');
    expect(
      await sh('cat ${quote('$dir/target/uploaded.txt')}'),
      'through the link',
    );
  });
}

Map<String, dynamic> _entry(
  Map<String, dynamic> listing,
  String group,
  String name,
) {
  final entries = (listing[group] as List).cast<Map<String, dynamic>>();
  return entries.singleWhere(
    (entry) => entry['name'] == name,
    orElse: () => fail(
      '$name is not among $group: '
      '${entries.map((entry) => entry['name']).join(', ')}',
    ),
  );
}
