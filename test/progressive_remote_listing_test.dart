import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/providers/panel_source_provider.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/services/panel_source_service.dart';
import 'package:crisp_cloud/services/remote_directory_listings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/workflow_fake_client.dart';
import 'support/workspace_fixture.dart';

class _Read {
  final opened = Completer<void>();
  final closed = Completer<void>();
  late final pages = StreamController<Map<String, dynamic>>(
    onListen: opened.complete,
    onCancel: closed.complete,
  );
  void add(List<String> files, {List<String> folders = const []}) => pages.add({
    'files': [
      for (final name in files) {'name': name, 'size': 1},
    ],
    'folders': [
      for (final name in folders) {'name': name},
    ],
  });
}

class _Cloud extends WorkflowFakeClient
    implements ProgressiveCloudDirectoryReader {
  final waiting = <String, Queue<_Read>>{};
  final calls = <String>[];

  _Read hold(String path) {
    final read = _Read();
    (waiting[path] ??= Queue()).add(read);
    return read;
  }

  @override
  Stream<Map<String, dynamic>> listPathPages(String path) {
    calls.add(path);
    final queued = waiting[path];
    return queued != null && queued.isNotEmpty
        ? queued.removeFirst().pages.stream
        : Stream.fromFuture(listPath(path));
  }
}

class _Local extends Fake implements LocalFileService {
  @override
  String currentPath = '/';
  @override
  String get grantedBasePath => '/';
  @override
  Future<String> getInitialPath() async => '/';
  @override
  Future<String> getSafeFallbackDirectory() async => '/';
  @override
  Future<void> refresh() async {}
  @override
  Future<List<FileSystemEntity>?> listDirectory(String path) async => [];
}

Future<void> _until(bool Function() condition) async {
  final timeout = Stopwatch()..start();
  while (!condition()) {
    if (timeout.elapsed > const Duration(seconds: 3)) {
      fail('The listing did not publish the expected state.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 4));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Cloud cloud;
  late ProviderContainer container;
  late PanelNotifier left;
  late PanelNotifier right;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    cloud = _Cloud()..put('/work/old.txt', [1]);
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith((_) => WorkspaceTestAuth(cloud)),
        localFileServiceProvider.overrideWithValue(_Local()),
      ],
    );
    left = container.read(panelProvider(PanelSide.local));
    right = container.read(panelProvider(PanelSide.remote));
    for (final side in PanelSide.values) {
      container
          .read(panelSourceProvider(side).notifier)
          .setSource(
            RemotePanelSource(client: cloud, providerName: 'Memory', path: '/'),
          );
    }
    await Future.wait([left.refresh(), right.refresh()]);
  });

  tearDown(() => container.dispose());

  test(
    'two panes share pages and navigating away keeps the other read alive',
    () async {
      final read = cloud.hold('/work');
      final leftNavigation = left.navigateToPath('/work');
      await read.opened.future;
      read.add(['z.txt'], folders: ['new-folder']);
      await _until(() => left.hasPartialDirectoryListing);
      final first = left.files!.singleWhere((row) => row.name == 'z.txt');
      expect(left.originForOperation(first), isNotNull);
      expect(left.captureCurrentOrigin, throwsStateError);

      final rightNavigation = right.navigateToPath('/work');
      await _until(() => right.hasPartialDirectoryListing);
      expect(cloud.calls.where((path) => path == '/work'), ['/work']);
      final selected = right.files!.singleWhere((row) => row.name == 'z.txt');
      right.toggleSelection(selected, ctrlKey: true);
      right.setCursorOnly(selected);

      final folder = left.files!.singleWhere((row) => row.name == 'new-folder');
      await left.navigateInto(folder);
      await leftNavigation;
      expect(left.currentPath, '/work/new-folder');
      expect(read.closed.isCompleted, isFalse);

      read.add(['a.txt']);
      await read.pages.close();
      await rightNavigation;
      expect(right.files!.map((row) => row.name), [
        '..',
        'new-folder',
        'a.txt',
        'z.txt',
      ]);
      expect(right.cursorItem, same(selected));
      expect(right.selection.single, same(selected));
      expect(right.isLoading, isFalse);
      expect(right.captureCurrentOrigin().source.currentPath, '/work');
      expect(left.currentPath, '/work/new-folder');
    },
  );

  test('interleaved pages merge in the current sort order', () async {
    final read = cloud.hold('/work');
    final navigation = right.navigateToPath('/work');
    await read.opened.future;
    read.add(['e', 'b', 'h']);
    await _until(() => right.hasPartialDirectoryListing);
    final original = right.files!.firstWhere((item) => item.name == 'b');
    read.add(['g', 'c', 'a', 'e']);
    await _until(() => right.files?.length == 7);
    expect(right.files!.map((item) => item.name), [
      '..',
      'a',
      'b',
      'c',
      'e',
      'g',
      'h',
    ]);
    right.toggleSortOrder();
    read.add(['d', 'f']);
    await read.pages.close();
    await navigation;
    expect(right.files!.map((item) => item.name), [
      '..',
      'h',
      'g',
      'f',
      'e',
      'd',
      'c',
      'b',
      'a',
    ]);
    expect(right.originForOperation(original), isNotNull);
  });

  test(
    'refresh keeps its complete previous view until the replacement finishes',
    () async {
      await right.navigateToPath('/work');
      final old = right.files!.singleWhere((row) => row.name == 'old.txt');
      right.toggleSelection(old, ctrlKey: true);
      final read = cloud.hold('/work');
      final refresh = right.refresh();
      await read.opened.future;
      read.add(['a.txt']);
      await Future<void>.delayed(Duration.zero);
      expect(right.files, contains(old));
      expect(right.hasPartialDirectoryListing, isFalse);
      expect(right.originForOperation(old), isNull);
      read.add(['old.txt']);
      await read.pages.close();
      await refresh;
      expect(right.files!.map((row) => row.name), ['..', 'a.txt', 'old.txt']);
      expect(right.selection.single.name, 'old.txt');
      expect(right.originForOperation(right.selection.single), isNotNull);
    },
  );

  test('a failed partial listing loses its operation authority', () async {
    final read = cloud.hold('/work');
    final navigation = right.navigateToPath('/work');
    await read.opened.future;
    read.add(['early.txt']);
    await _until(() => right.hasPartialDirectoryListing);
    final row = right.files!.last;
    expect(right.originForOperation(row), isNotNull);
    read.pages.addError(StateError('Permission denied on later page'));
    await navigation;
    expect(right.originForOperation(row), isNull);
    expect(right.hasVerifiedDirectoryListing, isFalse);
    expect(right.directoryListingError, isNotNull);
    await read.pages.close();
  });

  test(
    'invalidating a client cancels its shared read and cache revision',
    () async {
      final listing = RemoteDirectoryListings.forClient(cloud);
      final before = listing.cacheKey('/work');
      final read = cloud.hold('/work');
      final pending = listing.read('/work').drain<void>();
      final checked = expectLater(
        pending,
        throwsA(isA<RemoteListingInvalidated>()),
      );
      await read.opened.future;
      listing.invalidate();
      await checked;
      await read.closed.future;
      expect(listing.cacheKey('/work'), isNot(before));
      expect(await listing.read('/work').single, contains('files'));
      await read.pages.close();
    },
  );

  test(
    'large replay starts a fresh read and invalidation still reaches both',
    () async {
      final pool = RemoteDirectoryListings.forClient(cloud);
      final first = cloud.hold('/large');
      final second = cloud.hold('/large');
      final rows = <String>[];
      final errors = <Object>[];
      final a = pool.read('/large').listen((page) {
        rows.add((page['files'] as List).first['name'] as String);
      }, onError: errors.add);
      await first.opened.future;
      first.add(List.generate(4097, (i) => 'row$i'));
      await _until(() => rows.isNotEmpty);
      final b = pool.read('/large').listen((page) {
        rows.add((page['files'] as List).first['name'] as String);
      }, onError: errors.add);
      await second.opened.future.timeout(const Duration(seconds: 3));
      second.add(['fresh']);
      await _until(() => rows.length == 2);
      expect(rows, ['row0', 'fresh']);
      pool.invalidate();
      await _until(() => errors.length == 2);
      expect(errors, everyElement(isA<RemoteListingInvalidated>()));
      await Future.wait([
        a.cancel(),
        b.cancel(),
        first.pages.close(),
        second.pages.close(),
      ]);
    },
  );
  test(
    'paged fingerprints ignore order and hidden rows and detect changes',
    () {
      String signature(List<List<String>> pages) {
        final result = RemoteListingFingerprint(showHidden: false);
        for (final names in pages) {
          result.addPage({
            'files': [
              for (final name in names) {'name': name, 'size': 5},
            ],
          });
        }
        return result.finish();
      }

      final first = signature([
        ['a', '.hidden'],
        ['b'],
      ]);
      expect(
        first,
        signature([
          ['b', 'a'],
        ]),
      );
      expect(
        first,
        isNot(
          signature([
            ['c', 'a'],
          ]),
        ),
      );
    },
  );
}
