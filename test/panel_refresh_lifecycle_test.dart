import 'dart:async';
import 'dart:io';

import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ListingGate {
  final entered = Completer<void>();
  final release = Completer<void>();
}

class _Local extends Fake implements LocalFileService {
  @override
  String currentPath = '/';

  @override
  String? get grantedBasePath => '/';

  @override
  Future<String> getInitialPath() async => currentPath;

  @override
  Future<String> getSafeFallbackDirectory() async => '/';

  int refreshCalls = 0;
  final listedPaths = <String>[];
  _ListingGate? nextListing;

  @override
  Future<void> refresh() async => refreshCalls++;

  @override
  Future<List<FileSystemEntity>?> listDirectory(String path) async {
    listedPaths.add(path);
    final gate = nextListing;
    nextListing = null;
    if (gate != null) {
      gate.entered.complete();
      await gate.release.future;
    }
    return [];
  }
}

class _RealLocal extends _Local implements LocalDirectorySnapshotReader {
  _RealLocal(this.root) {
    currentPath = root;
  }

  final String root;

  @override
  String? get grantedBasePath => root;

  @override
  Future<String> getInitialPath() async => root;

  @override
  Future<String> getSafeFallbackDirectory() async => root;

  @override
  Future<bool> hasAccessToPath(String path) async => true;

  @override
  Future<bool> ensureAccess(String path) async => true;

  @override
  Future<String?> requestDirectoryAccess({String? initialDirectory}) async =>
      initialDirectory ?? root;

  @override
  Future<List<FileSystemEntity>?> listDirectory(String path) async {
    interactiveReads++;
    final directory = Directory(path);
    if (!await directory.exists()) return <FileSystemEntity>[];
    return directory.list().toList();
  }

  _ListingGate? nextSnapshot;
  bool denySnapshot = false;
  int interactiveReads = 0;

  @override
  Future<List<FileSystemEntity>?> listDirectorySnapshot(String path) async {
    if (denySnapshot) {
      throw PathAccessException(path, const OSError('Access denied', 13));
    }
    final gate = nextSnapshot;
    nextSnapshot = null;
    if (gate != null) {
      gate.entered.complete();
      await gate.release.future;
    }
    return Directory(path).list(followLinks: false).toList();
  }
}

class _Cloud extends Fake implements CloudStorageClient {
  @override
  String? get userId => null;

  @override
  String? get bucketId => null;
}

class _Auth extends ChangeNotifier implements AuthNotifier {
  @override
  final client = _Cloud();

  @override
  bool get isConnected => false;

  @override
  String? get userEmail => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Local local;
  late ProviderContainer container;
  late PanelNotifier panel;
  var disposed = false;

  void disposeContainer() {
    if (disposed) return;
    disposed = true;
    container.dispose();
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    disposed = false;
    local = _Local();
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith((_) => _Auth()),
        localFileServiceProvider.overrideWithValue(local),
      ],
    );
    panel = container.read(panelProvider(PanelSide.local));
    await panel.refresh();
  });

  tearDown(disposeContainer);

  test('queued refresh stops after the panel is disposed', () async {
    final gate = _ListingGate();
    local.nextListing = gate;
    final activeRefresh = panel.refresh();
    await gate.entered.future;

    // The first listing owns the lock, so this request cannot start until the
    // gate is released. Disposal must be checked again when it gets the lock.
    final queuedRefresh = panel.refresh();
    final completion = expectLater(
      Future.wait([activeRefresh, queuedRefresh]),
      completes,
    );
    final listingsBeforeDisposal = List.of(local.listedPaths);
    final refreshesBeforeDisposal = local.refreshCalls;
    disposeContainer();
    gate.release.complete();

    await completion;
    expect(local.listedPaths, listingsBeforeDisposal);
    expect(local.refreshCalls, refreshesBeforeDisposal);
  });

  test('refresh called after disposal completes without I/O', () async {
    final listingsBeforeDisposal = List.of(local.listedPaths);
    final refreshesBeforeDisposal = local.refreshCalls;
    disposeContainer();

    await expectLater(panel.refresh(), completes);

    expect(local.listedPaths, listingsBeforeDisposal);
    expect(local.refreshCalls, refreshesBeforeDisposal);
  });

  test('closing an active tab leaves no unhandled refresh after disposal', () async {
    final originalTab = panel.activeTabId;
    panel.addTab(path: '/second');
    await panel.refresh();
    final closingTab = panel.activeTabId;

    final gate = _ListingGate();
    local.nextListing = gate;
    final activeRefresh = panel.refresh();
    await gate.entered.future;
    final uncaught = <Object>[];

    // closeTab -> selectTab intentionally starts an unawaited refresh. Keep
    // that request's asynchronous errors observable without relying on timing.
    runZonedGuarded<void>(
      () => panel.closeTab(closingTab),
      (error, _) => uncaught.add(error),
    );
    expect(panel.activeTabId, originalTab);
    expect(panel.tabs, hasLength(1));
    final listingsBeforeDisposal = List.of(local.listedPaths);
    final refreshesBeforeDisposal = local.refreshCalls;
    disposeContainer();
    gate.release.complete();

    await activeRefresh;
    // Drain queued lock continuations and their unhandled-error callbacks.
    await Future<void>.delayed(Duration.zero);

    expect(uncaught, isEmpty);
    expect(local.listedPaths, listingsBeforeDisposal);
    expect(local.refreshCalls, refreshesBeforeDisposal);
  });

  group('noninteractive change checks', () {
    late Directory root;
    late _RealLocal service;
    late PanelNotifier pane;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('crisp-snapshot-');
      addTearDown(() => root.delete(recursive: true));
      service = _RealLocal(root.path);
      final scope = ProviderContainer(
        overrides: [
          authProvider.overrideWith((_) => _Auth()),
          localFileServiceProvider.overrideWithValue(service),
        ],
      );
      addTearDown(scope.dispose);
      pane = scope.read(panelProvider(PanelSide.local));
      await File('${root.path}/existing').writeAsString('a');
      await pane.navigateToPath(root.path);
    });

    test(
      'denied snapshot does not fall back to interactive enumeration',
      () async {
        final reads = service.interactiveReads;
        service.denySnapshot = true;
        expect(await pane.refreshIfChanged(), isFalse);
        expect(service.interactiveReads, reads);
        expect(pane.hasVerifiedDirectoryListing, isTrue);
      },
    );

    test('metadata change refreshes from the captured snapshot', () async {
      final reads = service.interactiveReads;
      await File('${root.path}/existing').writeAsString('updated');
      expect(await pane.refreshIfChanged(), isTrue);
      expect(pane.files!.singleWhere((e) => e.name == 'existing').size, 7);
      expect(service.interactiveReads, reads);
      expect(await pane.refreshIfChanged(), isFalse);
    });

    test('late snapshot cannot refresh the newly opened folder', () async {
      final other = await Directory('${root.path}/next').create();
      final gate = _ListingGate();
      service.nextSnapshot = gate;
      final checking = pane.refreshIfChanged();
      await gate.entered.future;
      await pane.navigateToPath(other.path);
      final reads = service.interactiveReads;
      final origin = pane.captureCurrentOrigin();
      gate.release.complete();
      expect(await checking, isFalse);
      expect(pane.currentPath, other.path);
      expect(pane.captureCurrentOrigin(), same(origin));
      expect(service.interactiveReads, reads);
    });
  });

  test(
    'refreshIfChanged ignores unchanged files and follows disk changes',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'crispcloud-watch-',
      );
      addTearDown(() => directory.delete(recursive: true));
      await File('${directory.path}/one.txt').writeAsString('one');

      final realLocal = _RealLocal(directory.path);
      final realContainer = ProviderContainer(
        overrides: [
          authProvider.overrideWith((_) => _Auth()),
          localFileServiceProvider.overrideWithValue(realLocal),
        ],
      );
      addTearDown(realContainer.dispose);
      final realPanel = realContainer.read(panelProvider(PanelSide.local));
      await realPanel.navigateToPath(directory.path);
      expect(
        realPanel.displayedFiles?.any((file) => file.name == 'one.txt'),
        isTrue,
      );

      var notifications = 0;
      realPanel.addListener(() => notifications++);
      // Let the directory watcher settle before measuring the unchanged case.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      notifications = 0;
      expect(await realPanel.refreshIfChanged(), isFalse);
      expect(notifications, 0);

      await File('${directory.path}/two.txt').writeAsString('two');
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (realPanel.displayedFiles?.any((file) => file.name == 'two.txt') !=
          true) {
        if (DateTime.now().isAfter(deadline)) {
          fail('The directory watcher did not publish two.txt.');
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(notifications, greaterThan(0));
    },
  );

  test('refreshIfChanged handles a removed local directory', () async {
    final directory = await Directory.systemTemp.createTemp(
      'crispcloud-removed-',
    );
    await File('${directory.path}/one.txt').writeAsString('one');
    final realLocal = _RealLocal(directory.path);
    final realContainer = ProviderContainer(
      overrides: [
        authProvider.overrideWith((_) => _Auth()),
        localFileServiceProvider.overrideWithValue(realLocal),
      ],
    );
    addTearDown(realContainer.dispose);
    final realPanel = realContainer.read(panelProvider(PanelSide.local));
    await realPanel.navigateToPath(directory.path);
    expect(
      realPanel.displayedFiles?.any((file) => file.name == 'one.txt'),
      isTrue,
    );

    await directory.delete(recursive: true);
    await realPanel.refreshIfChanged();
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (realPanel.displayedFiles?.any((file) => file.name == 'one.txt') ==
        true) {
      if (DateTime.now().isAfter(deadline)) {
        fail('The removed directory left a stale listing.');
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  });

  test('polling fallback follows disk changes without an OS watcher', () async {
    final oldForce = PanelNotifier.debugForceLocalPolling;
    final oldInterval = PanelNotifier.debugLocalPollInterval;
    PanelNotifier.debugForceLocalPolling = true;
    PanelNotifier.debugLocalPollInterval = const Duration(milliseconds: 50);
    addTearDown(() {
      PanelNotifier.debugForceLocalPolling = oldForce;
      PanelNotifier.debugLocalPollInterval = oldInterval;
    });

    final directory = await Directory.systemTemp.createTemp('crispcloud-poll-');
    addTearDown(() => directory.delete(recursive: true));
    await File('${directory.path}/one.txt').writeAsString('one');

    final realLocal = _RealLocal(directory.path);
    final realContainer = ProviderContainer(
      overrides: [
        authProvider.overrideWith((_) => _Auth()),
        localFileServiceProvider.overrideWithValue(realLocal),
      ],
    );
    addTearDown(realContainer.dispose);
    final realPanel = realContainer.read(panelProvider(PanelSide.local));
    await realPanel.navigateToPath(directory.path);
    expect(
      realPanel.displayedFiles?.any((file) => file.name == 'one.txt'),
      isTrue,
    );

    await File('${directory.path}/two.txt').writeAsString('two');
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (realPanel.displayedFiles?.any((file) => file.name == 'two.txt') !=
        true) {
      if (DateTime.now().isAfter(deadline)) {
        fail('The polling fallback did not publish two.txt.');
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  });
}
