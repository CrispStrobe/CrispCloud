import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:crisp/adapters/cli_storage_client.dart';
import 'package:crisp/commands/search.dart';
import 'package:crisp/config/cli_config.dart';
import 'package:test/test.dart';

void main() {
  late Directory directory;
  late CliConfig config;
  late StringBuffer output;
  late StringBuffer errors;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('crisp_search_unit_');
    final file = File('${directory.path}/config.json');
    await file.writeAsString(
      jsonEncode({
        'default_provider': 'fixture',
        'providers': {
          'fixture': {'type': 'sftp'},
        },
      }),
    );
    config = CliConfig(path: file.path);
    output = StringBuffer();
    errors = StringBuffer();
  });

  tearDown(() => directory.delete(recursive: true));

  CommandRunner<int> runner(_SearchClient client) =>
      CommandRunner<int>('crisp', 'Search unit test')..addCommand(
        SearchCommand(
          config,
          adapterFactory: (name, settings) {
            expect(name, 'fixture');
            expect(settings['type'], 'sftp');
            return client;
          },
          output: output,
          errorOutput: errors,
        ),
      );

  List<Map<String, dynamic>> results() =>
      (jsonDecode(output.toString()) as List).cast<Map<String, dynamic>>();

  test(
    'recursive search visits ordinary folders but never directory links',
    () async {
      final client = _SearchClient({
        '/': const [
          CliFileItem(name: 'top.txt', path: '/top.txt', isDirectory: false),
          CliFileItem(name: 'folder', path: '/folder', isDirectory: true),
          CliFileItem(
            name: 'linked-folder',
            path: '/linked-folder',
            isDirectory: true,
            isSymlink: true,
            symlinkTarget: '/folder',
          ),
          CliFileItem(
            name: 'file-link.txt',
            path: '/file-link.txt',
            isDirectory: false,
            isSymlink: true,
            symlinkTarget: '/top.txt',
          ),
        ],
        '/folder': const [
          CliFileItem(
            name: 'nested.txt',
            path: '/folder/nested.txt',
            isDirectory: false,
          ),
          CliFileItem(
            name: 'parent',
            path: '/folder/parent',
            isDirectory: true,
            isSymlink: true,
            symlinkTarget: '..',
          ),
        ],
      });

      expect(
        await runner(client).run(['search', '*.txt', '--recursive', '--json']),
        0,
      );
      expect(client.listed, ['/', '/folder']);
      expect(results().map((entry) => entry['path']), [
        '/top.txt',
        '/folder/nested.txt',
        '/file-link.txt',
      ]);
      expect(results().last['isSymlink'], isTrue);
      expect(errors.toString(), isEmpty);
      expect(client.disposed, isTrue);
    },
  );

  test('nonrecursive search lists only its selected directory', () async {
    final client = _SearchClient({
      '/': const [
        CliFileItem(name: 'top.txt', path: '/top.txt', isDirectory: false),
        CliFileItem(name: 'folder', path: '/folder', isDirectory: true),
      ],
    });
    expect(await runner(client).run(['search', '*.txt', '--json']), 0);
    expect(client.listed, ['/']);
    expect(results().single['path'], '/top.txt');
    expect(client.disposed, isTrue);
  });

  test(
    'an explicitly selected link path remains a valid search root',
    () async {
      final client = _SearchClient({
        '/chosen-link': const [
          CliFileItem(
            name: 'book.txt',
            path: '/chosen-link/book.txt',
            isDirectory: false,
          ),
          CliFileItem(
            name: 'self',
            path: '/chosen-link/self',
            isDirectory: true,
            isSymlink: true,
            symlinkTarget: '.',
          ),
        ],
      });
      expect(
        await runner(client).run([
          'search',
          '*.txt',
          '--path',
          '/chosen-link',
          '--recursive',
          '--json',
        ]),
        0,
      );
      expect(client.listed, ['/chosen-link']);
      expect(results().single['path'], '/chosen-link/book.txt');
      expect(client.disposed, isTrue);
    },
  );

  test(
    'dot entries from a provider cannot lead search back to an ancestor',
    () async {
      final client = _SearchClient({
        '/': const [
          CliFileItem(name: '.', path: '/', isDirectory: true),
          CliFileItem(name: '..', path: '/', isDirectory: true),
          CliFileItem(name: 'book.txt', path: '/book.txt', isDirectory: false),
        ],
      });
      expect(
        await runner(client).run(['search', '*', '--recursive', '--json']),
        0,
      );
      expect(client.listed, ['/']);
      expect(results().single['path'], '/book.txt');
    },
  );

  test(
    'a failed directory read fails search and releases its adapter',
    () async {
      final client = _SearchClient({
        '/': const [
          CliFileItem(
            name: 'unavailable',
            path: '/unavailable',
            isDirectory: true,
          ),
        ],
      });
      expect(
        await runner(client).run(['search', '*', '--recursive', '--json']),
        1,
      );
      expect(client.listed, ['/', '/unavailable']);
      expect(output.toString(), isEmpty);
      expect(errors.toString(), contains('Search failed:'));
      expect(client.disposed, isTrue);
    },
  );
}

class _SearchClient implements CliStorageClient {
  _SearchClient(this.directories);

  final Map<String, List<CliFileItem>> directories;
  final listed = <String>[];
  bool disposed = false;

  @override
  String get providerName => 'fixture';

  @override
  Future<List<CliFileItem>> list(String path) async {
    listed.add(path);
    // Fail immediately for an unexpected recursive visit rather than making a
    // loop test depend on a timeout or eventually exhausting the Dart stack.
    if (listed.where((entry) => entry == path).length > 1) {
      throw StateError('Repeated directory traversal: $path');
    }
    final entries = directories[path];
    if (entries == null) throw StateError('Unexpected directory read: $path');
    return entries;
  }

  @override
  Future<void> dispose() async => disposed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected storage operation: ${invocation.memberName}',
  );
}
