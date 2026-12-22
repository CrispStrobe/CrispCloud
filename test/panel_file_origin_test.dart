import 'dart:async';
import 'dart:io';

import 'support/workflow_fake_client.dart';

import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/providers/panel_source_provider.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/services/panel_source_service.dart';
import 'package:crisp_cloud/services/remote_directory_listings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Local extends Fake implements LocalFileService {
  List<FileSystemEntity> entries = [];
  @override
  String currentPath = '/tmp';
  @override
  String? get grantedBasePath => '/tmp';
  @override
  Future<String> getInitialPath() async => currentPath;
  @override
  Future<String> getSafeFallbackDirectory() async => currentPath;
  @override
  Future<List<FileSystemEntity>?> listDirectory(String path) async => entries;
  @override
  Future<void> refresh() async {}
}

class _Cloud extends Fake implements CloudStorageClient {
  _Cloud(this.providerName, {this.accountId = 'account-a'});
  final String accountId;
  @override
  final String providerName;
  @override
  String? get userId => accountId;
  @override
  String? get bucketId => 'bucket-a';
  @override
  String get rootPath => '/';
  bool authenticated = true;
  @override
  bool get isAuthenticated => authenticated;
  @override
  Future<void> logout() async {
    authenticated = false;
  }

  Completer<Map<String, dynamic>>? pending;
  Completer<void>? pendingCreate;
  final paths = <String>[];
  final created = <String>[];
  List<String> get createdPaths => created;

  static Map<String, dynamic> get listing => {
    'folders': <Map<String, dynamic>>[],
    'files': [
      {'name': 'sample.pdf', 'size': 500, 'uuid': 'pdf-id'},
    ],
  };

  @override
  Future<Map<String, dynamic>> listPath(String path) async {
    paths.add(path);
    if (pending != null) return await pending!.future;
    // Folders created through this fake appear in their parent's listing.
    final parent = path.endsWith('/') ? path : '$path/';
    return {
      'folders': [
        for (final folder in created)
          if (folder.startsWith(parent) &&
              !folder.substring(parent.length).contains('/'))
            {'name': folder.substring(parent.length)},
      ],
      'files': listing['files'],
    };
  }

  @override
  Future<void> createFolderPath(String path) async {
    created.add(path);
    await pendingCreate?.future;
  }
}

class _WritableCloud extends _Cloud with CloudTransferOperations {
  _WritableCloud(super.providerName, {super.accountId});
  final deletedEmptyPaths = <String>[];

  @override
  StorageTransferCapabilities get transferCapabilities =>
      const StorageTransferCapabilities(deleteEmptyDirectory: true);

  @override
  Future<void> deleteDirectoryIfEmpty(String path) async {
    deletedEmptyPaths.add(path);
  }
}

class _Auth extends ChangeNotifier implements AuthNotifier {
  _Auth(this.client);
  @override
  CloudStorageClient client;
  @override
  bool isConnected = true;
  @override
  String? userEmail = 'account-a@example.test';
  @override
  String get providerName => client.providerName;

  void connection(bool connected) {
    isConnected = connected;
    if (client is _Cloud) (client as _Cloud).authenticated = connected;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Cloud actual;
  late _Local local;
  late _Auth auth;
  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    actual = _Cloud('Actual provider');
    local = _Local();
    auth = _Auth(actual);
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith((_) => auth),
        localFileServiceProvider.overrideWithValue(local),
      ],
    );
  });

  tearDown(() => container.dispose());

  test(
    'a retained primary remains in its pane when another cloud connects',
    () async {
      final right = container.read(panelProvider(PanelSide.remote));
      await right.refresh();
      await right.navigateToPath('/kept-folder');
      final registry = container.read(multiCloudProvider);
      registry.addConnection(
        id: 'retained',
        label: 'First cloud',
        provider: CloudProvider.nextcloud,
        client: actual,
      );
      final second = _Cloud('Second cloud', accountId: 'account-b');
      auth.client = second;
      auth.notifyListeners();
      await Future<void>.delayed(Duration.zero);
      await right.refresh();
      expect(right.currentPath, '/kept-folder');
      expect(
        (right.captureCurrentOrigin().source as RemotePanelSource).client,
        same(actual),
      );
      final left = container.read(panelProvider(PanelSide.local));
      container
          .read(panelSourceProvider(PanelSide.local).notifier)
          .setSource(
            RemotePanelSource(
              providerName: second.providerName,
              client: second,
              path: '/second',
            ),
          );
      await Future<void>.delayed(Duration.zero);
      await left.refresh();
      await right.createFolder('first-only');
      await left.createFolder('second-only');
      expect(actual.created, ['/kept-folder/first-only']);
      expect(second.created, ['/second/second-only']);
      final origin = right.captureCurrentOrigin();
      registry.addConnection(
        id: 'third',
        label: 'Third cloud',
        provider: CloudProvider.s3,
        client: _Cloud('Third', accountId: 'account-c'),
      );
      expect(
        origin.isCurrent,
        isTrue,
        reason: 'An unrelated connection cannot revoke this pane',
      );
      await registry.removeConnection('retained');
      expect(origin.isCurrent, isFalse);
      actual.authenticated = true;
      registry.addConnection(
        id: 'retained',
        label: 'First cloud',
        provider: CloudProvider.nextcloud,
        client: actual,
      );
      expect(
        origin.isCurrent,
        isFalse,
        reason:
            'Removing and readding a session must not revive old capabilities',
      );
    },
  );

  test(
    'legacy copy and move use staged queue operations on their captured cloud',
    () async {
      final memory = WorkflowFakeClient()..put('/source.txt', [1, 2, 3]);
      memory.directories.addAll(['/copied', '/moved']);
      final scoped = ProviderContainer(
        overrides: [
          authProvider.overrideWith((_) => _Auth(memory)),
          localFileServiceProvider.overrideWithValue(local),
        ],
      );
      addTearDown(scoped.dispose);
      final panel = scoped.read(panelProvider(PanelSide.remote));
      await panel.refresh();
      await panel.copyFiles([
        panel.files!.firstWhere((file) => file.name == 'source.txt'),
      ], '/copied');
      expect(memory.files['/copied/source.txt'], [1, 2, 3]);
      expect(memory.files['/source.txt'], [1, 2, 3]);
      expect(scoped.read(transferProvider).savedJobs, hasLength(1));
      await panel.moveFiles([
        panel.files!.firstWhere((file) => file.name == 'source.txt'),
      ], '/moved');
      expect(memory.files['/moved/source.txt'], [1, 2, 3]);
      expect(memory.files.containsKey('/source.txt'), isFalse);
      expect(scoped.read(transferProvider).savedJobs, hasLength(2));
    },
  );

  test(
    'create folder uses the verified remote listing despite a local label',
    () async {
      final panel = container.read(panelProvider(PanelSide.remote));
      await panel.refresh();
      await panel.createFolder(' new folder ');
      expect(actual.created, ['/ new folder ']);
    },
  );

  test('a new folder becomes the cursor row in its parent', () async {
    final panel = container.read(panelProvider(PanelSide.remote));
    await panel.refresh();
    await panel.createFolder('fresh');
    expect(actual.created, ['/fresh']);
    expect(panel.cursorItem?.name, 'fresh');
  });

  test(
    'create folder in the left pane targets its registered account',
    () async {
      final panel = container.read(panelProvider(PanelSide.local));
      await Future<void>.delayed(Duration.zero);
      final other = _Cloud('Secondary provider', accountId: 'other-account');
      final registry = container.read(multiCloudProvider);
      registry.addConnection(
        id: 'secondary',
        label: 'Second',
        provider: CloudProvider.s3,
        client: other,
      );
      container
          .read(panelSourceProvider(PanelSide.local).notifier)
          .setSource(
            RemotePanelSource(
              providerName: other.providerName,
              client: other,
              path: '/documents',
            ),
          );
      await Future<void>.delayed(Duration.zero);
      await panel.refresh();
      await panel.createFolder('created');
      expect(other.created, ['/documents/created']);
      expect(actual.created, isEmpty);
    },
  );

  test(
    'disconnect during new-folder lookup cannot mutate the new account',
    () async {
      final panel = container.read(panelProvider(PanelSide.remote));
      await panel.refresh();
      actual.pending = Completer<Map<String, dynamic>>();
      final operation = panel.createFolder('created');
      await Future<void>.delayed(Duration.zero);
      auth.connection(false);
      auth.connection(true);
      actual.pending!.complete(_Cloud.listing);
      await operation;
      expect(actual.created, isEmpty);
    },
  );

  test('new-folder names cannot escape the captured parent', () async {
    final panel = container.read(panelProvider(PanelSide.remote));
    await panel.refresh();
    for (final name in [
      '',
      '.',
      '..',
      '../outside',
      'nested/name',
      r'nested\name',
    ]) {
      await panel.createFolder(name);
    }
    expect(actual.created, isEmpty);
  });

  test(
    'legacy copy and move reject replacement objects before any operation',
    () async {
      final panel = container.read(panelProvider(PanelSide.remote));
      await panel.refresh();
      final unverified = panel.files!.single.copyWith();
      await panel.copyFiles([unverified], '/target');
      await panel.moveFiles([unverified], '/target');
      expect(actual.created, isEmpty);
      expect(container.read(transferProvider).operations, isEmpty);
    },
  );

  test(
    'native metadata publication records the exact local file origin',
    () async {
      final directory = await Directory.systemTemp.createTemp('pdf-origin-');
      addTearDown(() => directory.delete(recursive: true));
      final file = await File('${directory.path}/sample.pdf')
          .writeAsString('pdf');
      local.entries = [file];
      final panel = container.read(panelProvider(PanelSide.local));
      await panel.refresh();
      final listed = panel.files!.firstWhere((item) => !item.isFolder);
      expect(listed.path, file.path);
      expect(panel.originForFile(listed)!.source, isA<LocalPanelSource>());
      panel.toggleSelection(listed);
      await panel.refresh();
      final refreshed = panel.files!.firstWhere((item) => !item.isFolder);
      expect(refreshed, isNot(same(listed)));
      expect(panel.selection.single, same(refreshed));
      expect(panel.originForFile(panel.selection.single), isNotNull);
      expect(panel.originForFile(listed), isNull);
    },
  );

  test(
    'sorting during local stat preserves metadata and selected row identity',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'panel-stat-order-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final first = await File('${directory.path}/a.txt').writeAsString('a');
      final second = await File('${directory.path}/b.txt').writeAsString('bbb');
      local.entries = [first, second];
      final panel = container.read(panelProvider(PanelSide.local));
      var startedSort = false;
      void reorder() {
        if (startedSort || !panel.isLoading) return;
        final rows = panel.files?.where((item) => !item.isFolder).toList();
        if (rows == null ||
            rows.length != 2 ||
            rows.any((item) => item.size != null)) {
          return;
        }
        startedSort = true;
        scheduleMicrotask(() {
          panel.toggleSelection(rows.first);
          panel.toggleSortOrder();
        });
      }

      panel.addListener(reorder);
      try {
        await panel.refresh();
        expect(startedSort, isTrue);
        final rows = panel.files!.where((item) => !item.isFolder).toList();
        expect(rows.map((item) => item.name), ['b.txt', 'a.txt']);
        expect(rows.map((item) => item.size), [3, 1]);
        expect(panel.selection.single, same(rows.last));
        expect(panel.originForFile(rows.last), isNotNull);
      } finally {
        panel.removeListener(reorder);
      }
    },
  );

  test(
    'default local dropdown does not relabel an actual remote listing',
    () async {
      final panel = container.read(panelProvider(PanelSide.remote));
      expect(
        container.read(panelSourceProvider(PanelSide.remote)),
        isA<LocalPanelSource>(),
      );
      await panel.refresh();
      final file = panel.files!.single;
      final origin = panel.originForFile(file)!;
      expect(origin.source, isA<RemotePanelSource>());
      expect((origin.source as RemotePanelSource).client, same(actual));
      expect(origin.source.currentPath, '/');
      expect(origin.isCurrent, isTrue);
      expect(panel.originForFile(file.copyWith()), isNull);
    },
  );

  for (final side in PanelSide.values) {
    test(
      'remote origin in ${side.name} pane belongs to the selected account',
      () async {
        final panel = container.read(panelProvider(side));
        await Future<void>.delayed(Duration.zero);
        final other = _Cloud('Dropdown provider', accountId: 'account-b');
        container
            .read(multiCloudProvider)
            .addConnection(
              id: 'dropdown',
              label: other.providerName,
              provider: CloudProvider.nextcloud,
              client: other,
            );
        container
            .read(panelSourceProvider(side).notifier)
            .setSource(
              RemotePanelSource(
                providerName: other.providerName,
                client: other,
                path: '/documents',
              ),
            );
        await panel.refresh();
        final file = panel.files!.firstWhere((file) => !file.isFolder);
        final origin = panel.originForFile(file)!;
        expect((origin.source as RemotePanelSource).client, same(other));
        expect(origin.source.currentPath, '/documents');
        expect(other.paths.last, '/documents');
        expect(actual.paths, isNot(contains('/documents')));
      },
    );
  }

  test(
    'disconnect invalidates captured origin even after the same login returns',
    () async {
      final panel = container.read(panelProvider(PanelSide.remote));
      await panel.refresh();
      final file = panel.files!.single;
      final origin = panel.originForFile(file)!;
      auth.connection(false);
      auth.connection(true);
      expect(origin.isCurrent, isFalse);
      expect(panel.originForFile(file), isNull);
    },
  );

  test(
    'refresh rebinds preview selection to the fresh verified file object',
    () async {
      final panel = container.read(panelProvider(PanelSide.remote));
      await panel.refresh();
      final old = panel.files!.single;
      panel.toggleSelection(old);
      panel.setCursorToItem(old);
      await panel.refresh();
      final current = panel.files!.single;
      expect(current, isNot(same(old)));
      expect(panel.selection.single, same(current));
      expect(panel.lastSelected, same(current));
      expect(panel.itemToScrollTo, same(current));
      expect(panel.originForFile(panel.selection.single), isNotNull);
      expect(panel.originForFile(old), isNull);
    },
  );

  test(
    'same identifiers after reconnect do not inherit old selection',
    () async {
      final panel = container.read(panelProvider(PanelSide.remote));
      container
          .read(panelSourceProvider(PanelSide.remote).notifier)
          .setSource(
            RemotePanelSource(
              providerName: actual.providerName,
              client: actual,
              path: actual.rootPath,
            ),
          );
      await panel.refresh();
      final old = panel.files!.single;
      panel.toggleSelection(old);
      auth.connection(false);
      auth.connection(true);
      await panel.refresh();
      expect(panel.files!.single.uuid, old.uuid);
      expect(panel.selection, isEmpty);
      expect(panel.lastSelected, isNull);
      expect(panel.originForFile(old), isNull);
      expect(panel.originForFile(panel.files!.single), isNotNull);
    },
  );

  test(
    'same identifiers in another directory do not inherit selection',
    () async {
      final panel = container.read(panelProvider(PanelSide.remote));
      await panel.refresh();
      final old = panel.files!.single;
      panel.toggleSelection(old);
      container
          .read(panelSourceProvider(PanelSide.remote).notifier)
          .setSource(
            RemotePanelSource(
              providerName: actual.providerName,
              client: actual,
              path: '/elsewhere',
            ),
          );
      await Future<void>.delayed(Duration.zero);
      expect(
        panel.files!.where((file) => !file.isFolder).single.uuid,
        old.uuid,
      );
      expect(panel.selection, isEmpty);
      expect(panel.lastSelected, isNull);
      expect(panel.originForFile(old), isNull);
    },
  );

  test(
    'account changes during listing cannot publish an editable result',
    () async {
      final request = Completer<Map<String, dynamic>>();
      actual.pending = request;
      final panel = container.read(panelProvider(PanelSide.remote));
      final loading = panel.refresh();
      await Future<void>.delayed(Duration.zero);
      auth.connection(false);
      auth.connection(true);
      request.complete(_Cloud.listing);
      await loading;
      expect(panel.files ?? [], isEmpty);
    },
  );

  test(
    'a stale remote response cannot replace a newer local listing',
    () async {
      final request = Completer<Map<String, dynamic>>();
      actual.pending = request;
      final panel = container.read(panelProvider(PanelSide.remote));
      final loading = panel.refresh();
      await Future<void>.delayed(Duration.zero);
      container
          .read(panelSourceProvider(PanelSide.remote).notifier)
          .setSource(const LocalPanelSource('/tmp'));
      await Future<void>.delayed(Duration.zero);
      request.complete(_Cloud.listing);
      await loading;
      expect(panel.files!.any((file) => file.name == 'sample.pdf'), isFalse);
    },
  );

  test(
    'unverified account-scoped cache entries stay uneditable after failure',
    () async {
      final cached = FileItem(
        name: 'sample.pdf',
        isFolder: false,
        uuid: 'pdf-id',
      );
      container.read(directoryCacheProvider).put(
        RemoteDirectoryListings.forClient(actual).cacheKey('/'),
        [cached],
      );
      final request = Completer<Map<String, dynamic>>();
      actual.pending = request;
      final panel = container.read(panelProvider(PanelSide.remote));
      final loading = panel.refresh();
      await Future<void>.delayed(Duration.zero);
      expect(panel.files!.single, same(cached));
      expect(panel.originForFile(cached), isNull);
      request.completeError(StateError('offline'));
      await loading;
      expect(panel.originForFile(cached), isNull);
    },
  );

  test(
    'search results cannot inherit a verified identity from a listing',
    () async {
      final panel = container.read(panelProvider(PanelSide.remote));
      await panel.refresh();
      final file = panel.files!.single;
      expect(panel.originForFile(file), isNotNull);
      panel.showSearchResults([file]);
      expect(panel.originForFile(file), isNull);
    },
  );

  test('metadata replacement preserves the exact listed file origin', () async {
    final panel = container.read(panelProvider(PanelSide.remote));
    await panel.refresh();
    final original = panel.files!.single;
    final origin = panel.originForFile(original);
    panel.toggleSelection(original);
    panel.setFilter('sample');
    final filtered = panel.filteredFiles!;
    expect(panel.filteredFiles, same(filtered));
    panel.updateItemCalculatedSize(original, 1234);
    final replacement = panel.files!.single;
    expect(replacement, isNot(same(original)));
    expect(panel.originForFile(replacement), same(origin));
    expect(panel.originForFile(original), isNull);
    expect(panel.selection.single, same(replacement));
    expect(panel.lastSelected, same(replacement));
    expect(panel.filteredFiles, same(filtered));
    expect(filtered.single, same(replacement));
  });

  test(
    'a same-length listing edit invalidates the filter projection',
    () async {
      final panel = container.read(panelProvider(PanelSide.remote));
      await panel.refresh();
      panel.setFilter('sample');
      final filtered = panel.filteredFiles!;
      expect(filtered.single.name, 'sample.pdf');

      panel.files![0] = panel.files!.single.copyWith(name: 'other.pdf');
      expect(panel.filteredFiles, isEmpty);
      expect(panel.filteredFiles, isNot(same(filtered)));
    },
  );

  test(
    'large filters publish only the newest query and preserve row identity',
    () async {
      final panel = container.read(panelProvider(PanelSide.remote));
      await panel.refresh();
      final alpha = FileItem(
        name: 'alpha.txt',
        path: '/alpha.txt',
        isFolder: false,
      );
      final beta = FileItem(
        name: 'beta.txt',
        path: '/beta.txt',
        isFolder: false,
      );
      panel.showSearchResults([
        alpha,
        beta,
        for (var index = 0; index < 8200; index++)
          FileItem(name: 'file-$index', path: '/file-$index', isFolder: false),
      ]);
      final listedBeta = panel.files!.firstWhere(
        (file) => file.name == beta.name,
      );
      final matched = Completer<void>();
      void observe() {
        final matches = panel.filteredFiles;
        if (!matched.isCompleted &&
            matches?.length == 1 &&
            identical(matches!.single, listedBeta))
          matched.complete();
      }

      panel.addListener(observe);
      try {
        panel.setFilter('alpha');
        panel.setFilter('beta');
        await matched.future.timeout(const Duration(seconds: 10));
        expect(panel.filteredFiles!.single, same(listedBeta));
      } finally {
        panel.removeListener(observe);
      }
    },
  );

  test(
    'registered secondary account drives listings and exact saved references',
    () async {
      final other = _Cloud(actual.providerName, accountId: 'account-b');
      final registry = container.read(multiCloudProvider);
      registry.addConnection(
        id: 'second',
        label: 'Same provider, second account',
        provider: CloudProvider.s3,
        client: other,
      );
      final panel = container.read(panelProvider(PanelSide.remote));
      await panel.refresh();
      final original = panel.captureCurrentOrigin();
      container
          .read(panelSourceProvider(PanelSide.remote).notifier)
          .setSource(
            RemotePanelSource(
              providerName: other.providerName,
              client: other,
              path: '/other',
            ),
          );
      await Future<void>.delayed(Duration.zero);
      await panel.refresh();
      final source = panel.captureCurrentOrigin();
      expect((source.source as RemotePanelSource).client, same(other));
      expect(other.paths.last, '/other');
      expect(source.storageReference, isNot(original.storageReference));
      final resolved = panel.resolveStorageReference(
        original.storageReference,
        '/saved',
      );
      expect((resolved!.source as RemotePanelSource).client, same(actual));
      await panel.navigateToPath('/saved', origin: resolved);
      expect(
        (panel.captureCurrentOrigin().source as RemotePanelSource).client,
        same(actual),
      );
      expect(actual.paths.last, '/saved');
    },
  );

  for (final side in PanelSide.values) {
    test(
      'new folder and undo keep the captured secondary account in ${side.name} pane',
      () async {
        final other = _WritableCloud(
          actual.providerName,
          accountId: 'account-b',
        );
        container
            .read(multiCloudProvider)
            .addConnection(
              id: 'second',
              label: 'Second account',
              provider: CloudProvider.s3,
              client: other,
            );
        final panel = container.read(panelProvider(side));
        await Future<void>.delayed(Duration.zero);
        container
            .read(panelSourceProvider(side).notifier)
            .setSource(
              RemotePanelSource(
                providerName: other.providerName,
                client: other,
                path: '/documents',
              ),
            );
        await Future<void>.delayed(Duration.zero);
        await panel.refresh();
        final original = panel.captureCurrentOrigin();

        other.pendingCreate = Completer<void>();
        final pending = panel.createFolder('new-folder');
        await Future<void>.delayed(Duration.zero);
        expect(other.createdPaths, ['/documents/new-folder']);
        expect(actual.createdPaths, isEmpty);
        container
            .read(panelSourceProvider(side).notifier)
            .setSource(
              RemotePanelSource(
                providerName: actual.providerName,
                client: actual,
                path: '/elsewhere',
              ),
            );
        await Future<void>.delayed(Duration.zero);
        await panel.refresh();
        other.pendingCreate!.complete();
        await pending;

        final history = container.read(actionHistoryProvider);
        final action = history.lastAction!;
        expect(action.originalPath, '/documents/new-folder');
        expect(action.metadata['storage'], original.storageReference.toJson());
        expect(history.canUndo(action), isTrue);
        final fallbackDeletes = <String>[];
        final undone = await history.undo(
          action.id,
          UndoContext(remoteDelete: (path) async => fallbackDeletes.add(path)),
        );
        expect(undone.success, isTrue);
        expect(other.deletedEmptyPaths, ['/documents/new-folder']);
        expect(fallbackDeletes, isEmpty);
        expect(actual.createdPaths, isEmpty);
      },
    );
  }

  test(
    'new folder rejects virtual lists without mutating their source',
    () async {
      final panel = container.read(panelProvider(PanelSide.remote));
      await panel.refresh();
      panel.showSearchResults(
        panel.files!,
        origin: panel.captureCurrentOrigin(),
      );
      await panel.createFolder('not-a-list-item');
      expect(actual.createdPaths, isEmpty);
      expect(container.read(actionHistoryProvider).history, isEmpty);
      expect(
        container.read(errorProvider).lastError,
        contains('real directory'),
      );
    },
  );

  test('new folder undo requires safe empty-directory deletion', () async {
    final panel = container.read(panelProvider(PanelSide.remote));
    await panel.refresh();
    await panel.createFolder('new-folder');
    expect(actual.createdPaths, ['/new-folder']);
    final history = container.read(actionHistoryProvider);
    final action = history.lastAction!;
    expect(history.canUndo(action), isFalse);
    final fallbackDeletes = <String>[];
    final result = await history.undo(
      action.id,
      UndoContext(remoteDelete: (path) async => fallbackDeletes.add(path)),
    );
    expect(result.success, isFalse);
    expect(fallbackDeletes, isEmpty);
  });

  test('secondary sessions work without primary login and old origins stay invalid after reconnect', () async {
    final other = _Cloud('Secondary', accountId: 'account-b');
    final registry = container.read(multiCloudProvider);
    registry.addConnection(
      id: 'second',
      label: 'Second',
      provider: CloudProvider.s3,
      client: other,
    );
    final panel = container.read(panelProvider(PanelSide.remote));
    await panel.refresh();
    auth.connection(false);
    container
        .read(panelSourceProvider(PanelSide.remote).notifier)
        .setSource(
          RemotePanelSource(
            providerName: other.providerName,
            client: other,
            path: '/',
          ),
        );
    await Future<void>.delayed(Duration.zero);
    await panel.refresh();
    final origin = panel.captureCurrentOrigin();
    expect(origin.isCurrent, isTrue);
    await registry.removeConnection('second');
    expect(origin.isCurrent, isFalse);
    expect(panel.resolveStorageReference(origin.storageReference, '/'), isNull);
    other.authenticated = true;
    registry.addConnection(
      id: 'second',
      label: 'Second',
      provider: CloudProvider.s3,
      client: other,
    );
    expect(origin.isCurrent, isFalse);
    expect(
      panel.resolveStorageReference(origin.storageReference, '/')!.isCurrent,
      isTrue,
    );
  });
}
