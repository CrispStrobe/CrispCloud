import 'dart:convert';

import 'package:crisp_cloud/models/file_search_query.dart';
import 'package:crisp_cloud/services/file_operation_backend.dart';
import 'package:crisp_cloud/services/recursive_search_service.dart';
import 'package:crisp_cloud/services/storage_scan_backend.dart';
import 'package:crisp_cloud/services/storage_scan_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/workflow_fake_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SFTP listing consumers', () {
    test(
      'operation rows retain alias identity and target attributes',
      () async {
        final client = _SftpListingClient();
        final backend = CloudOperationBackend(client, isCurrent: () => true);

        final items = await backend.list('/docs');
        final directoryLink = items.singleWhere((item) => item.name == 'cycle');
        expect(directoryLink.path, '/docs/cycle');
        expect(directoryLink.uuid, '/docs/cycle');
        expect(directoryLink.isFolder, isTrue);
        expect(directoryLink.isSymlink, isTrue);
        expect(directoryLink.symlinkTarget, '../docs');
        expect(directoryLink.updatedAt, _SftpListingClient.modifiedAt);

        final fileLink = items.singleWhere((item) => item.name == 'alias.txt');
        expect(fileLink.path, '/docs/alias.txt');
        expect(fileLink.uuid, '/docs/alias.txt');
        expect(fileLink.isFolder, isFalse);
        expect(fileLink.isSymlink, isTrue);
        expect(fileLink.symlinkTarget, 'regular.txt');
        expect(fileLink.size, 999);
        expect(fileLink.updatedAt, _SftpListingClient.modifiedAt);
        expect(client.listed, ['/docs']);
        expect(client.downloads, isEmpty);
      },
    );

    test('exact mutation paths still reject a symbolic-link parent', () async {
      final client = _SftpListingClient();
      final backend = CloudOperationBackend(client, isCurrent: () => true);

      final link = await backend.stat('/docs/cycle');
      expect(link?.isFolder, isTrue);
      expect(link?.isSymlink, isTrue);
      client.listed.clear();

      await expectLater(
        backend.stat('/docs/cycle/regular.txt'),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('Cloud parent is not a regular directory'),
          ),
        ),
      );
      expect(client.listed, isNot(contains('/docs/cycle')));
      expect(client.downloads, isEmpty);
    });

    test('recursive content search skips directory and file aliases', () async {
      final client = _SftpListingClient();
      final result = await RecursiveSearchService().search(
        CloudOperationBackend(client, isCurrent: () => true),
        const FileSearchQuery(namePattern: '*.txt', contentPattern: 'needle'),
        currentDirectory: '/docs',
      );

      expect(result.errors, isEmpty);
      expect(
        result.matches.map((match) => match.file.path),
        unorderedEquals(['/docs/regular.txt', '/docs/sub/nested.txt']),
      );
      expect(
        client.downloads,
        unorderedEquals(['/docs/regular.txt', '/docs/sub/nested.txt']),
      );
      expect(client.listed, unorderedEquals(['/docs', '/docs/sub']));
    });

    test(
      'storage scan counts real data once and does not enter aliases',
      () async {
        final client = _SftpListingClient();
        final result = await const StorageScanService().scan(
          CloudStorageScanBackend(client, isCurrent: () => true),
          '/docs',
        );

        expect(result.isComplete, isTrue);
        expect(result.issues, isEmpty);
        expect(result.root.fileCount, 2);
        expect(result.root.folderCount, 1);
        expect(result.root.skippedLinkCount, 3);
        expect(
          result.root.bytes,
          client.files.values.fold<int>(
            0,
            (total, bytes) => total + bytes.length,
          ),
        );
        expect(client.listed, isNot(contains('/docs/cycle')));
        expect(client.listed, isNot(contains('/docs/outside')));
        expect(client.downloads, isEmpty);
        expect(client.writes, isEmpty);
      },
    );

    test('storage scan rejects a directory alias as its root', () async {
      final client = _SftpListingClient();
      final result = await const StorageScanService().scan(
        CloudStorageScanBackend(client, isCurrent: () => true),
        '/docs/cycle',
      );

      expect(result.isComplete, isFalse);
      expect(result.issues.single.code, StorageScanIssueCode.rootUnavailable);
      expect(client.listed, ['/docs']);
      expect(client.downloads, isEmpty);
      expect(client.writes, isEmpty);
    });
  });
}

/// Reproduces the SFTP adapter's folder/file maps, including followed target
/// attributes and the original link flag. Unexpected traversal fails loudly.
class _SftpListingClient extends WorkflowFakeClient {
  _SftpListingClient() {
    put('/docs/regular.txt', utf8.encode('needle in the original'));
    put('/docs/sub/nested.txt', utf8.encode('another needle'));
  }

  static final modifiedAt = DateTime.utc(2026, 12, 23, 12);
  final List<String> listed = [];

  @override
  String get providerName => 'SFTP';

  @override
  Future<Map<String, dynamic>> listPath(String path) async {
    listed.add(path);
    if (path == '/docs/cycle' || path == '/docs/outside') {
      throw StateError('A recursive operation followed a symbolic link.');
    }
    final inherited = await super.listPath(path);
    final folders = <Map<String, dynamic>>[
      for (final item in inherited['folders'] as List)
        Map<String, dynamic>.from(item as Map),
    ];
    final files = <Map<String, dynamic>>[
      for (final item in inherited['files'] as List)
        Map<String, dynamic>.from(item as Map),
    ];
    if (path == '/docs') {
      folders.addAll([
        _link('/docs/cycle', '../docs', folder: true),
        _link('/docs/outside', '/elsewhere', folder: true),
      ]);
      files.add(_link('/docs/alias.txt', 'regular.txt', folder: false));
    }
    return {'folders': folders, 'files': files};
  }

  Map<String, dynamic> _link(
    String path,
    String target, {
    required bool folder,
  }) => {
    'name': p.posix.basename(path),
    'uuid': path,
    'path': path,
    'type': folder ? 'folder' : 'file',
    'isSymlink': true,
    'symlinkTarget': target,
    'size': 999,
    'modificationTime': modifiedAt.toIso8601String(),
  };
}
