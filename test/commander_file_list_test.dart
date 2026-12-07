import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';

import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/providers/panel_source_provider.dart';
import 'package:crisp_cloud/providers/focus_area_provider.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/screens/keyboard_shortcuts.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/file_selection_pattern.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/services/native_file_drag.dart';
import 'package:crisp_cloud/services/native_file_operations.dart';
import 'package:crisp_cloud/providers/toolbar_provider.dart'
    show panelViewModeProvider;
import 'package:crisp_cloud/services/panel_view_mode_service.dart';
import 'package:crisp_cloud/services/multi_rename_service.dart';
import 'package:crisp_cloud/services/native_file_primitives.dart';
import 'package:crisp_cloud/services/panel_source_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:crisp_cloud/widgets/folder_drop_target.dart';
import 'package:flutter/services.dart';
import 'package:crisp_cloud/widgets/file_list_view.dart';
import 'package:crisp_cloud/widgets/file_collections_dialog.dart';
import 'package:crisp_cloud/models/panel_tab.dart';
import 'package:crisp_cloud/models/storage_reference.dart';
import 'package:crisp_cloud/models/file_search_query.dart';
import 'package:crisp_cloud/widgets/pattern_selection_dialog.dart';
import 'package:crisp_cloud/widgets/file_list_dialog.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Cloud extends Fake implements CloudStorageClient {
  _Cloud({this.account = 'account-a'});
  final String account;
  @override
  String get providerName => 'Test cloud';
  @override
  String? get userId => account;
  @override
  String? get bucketId => 'bucket-a';
  @override
  String get rootPath => '/';
  bool authenticated = true;
  bool stringSizes = false;
  @override
  bool get isAuthenticated => authenticated;
  final paths = <String>[];
  final folders = <String, List<String>>{};
  final listings = <String, List<String>>{
    '/': ['a.txt', 'b.txt'],
    '/one': ['same.txt'],
    '/two': ['same.txt'],
  };
  Completer<void>? delay;
  Completer<Uint8List>? pendingDownload;
  Completer<void>? downloadStarted;
  final downloads = <String>[];
  Uint8List archiveBytes = Uint8List.fromList(
    ZipEncoder().encode(
      Archive()..addFile(ArchiveFile('hello.txt', 5, [72, 101, 108, 108, 111])),
    ),
  );

  @override
  Future<Uint8List> downloadFileBytes(
    String remotePath, {
    Function(int, int)? onProgress,
  }) async {
    downloads.add(remotePath);
    return pendingDownload == null
        ? archiveBytes
        : await pendingDownload!.future;
  }

  @override
  Stream<List<int>> downloadStream(
    String remotePath, {
    Function(int, int)? onProgress,
  }) async* {
    downloads.add(remotePath);
    downloadStarted?.complete();
    yield pendingDownload == null
        ? archiveBytes
        : await pendingDownload!.future;
  }

  @override
  Future<Map<String, dynamic>> listPath(String path) async {
    paths.add(path);
    await delay?.future;
    return {
      'files': [
        for (final name in listings[path] ?? const <String>[])
          {
            'name': name,
            'size': stringSizes
                ? '${name == 'archive.zip' ? archiveBytes.length : 10}'
                : (name == 'archive.zip' ? archiveBytes.length : 10),
          },
      ],
      'folders': [
        for (final name in folders[path] ?? const <String>[]) {'name': name},
      ],
    };
  }
}

class _Auth extends ChangeNotifier implements AuthNotifier {
  _Auth(this.client);
  @override
  final _Cloud client;
  @override
  bool isConnected = true;
  @override
  String? userEmail = 'a@example.test';
  @override
  String get providerName => client.providerName;
  void connection(bool connected) {
    isConnected = connected;
    client.authenticated = connected;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Local extends Fake
    implements LocalFileService, ScopedLocalFileOperations {
  @override
  String currentPath = '/';
  String? directory;
  Completer<String>? initialPath;
  final paths = <String>[];
  Future<void> Function()? onRefresh;
  Future<void> Function(String)? onListDirectory;
  @override
  String? get grantedBasePath => directory ?? '/';
  @override
  Future<String> getInitialPath() async =>
      initialPath == null ? directory ?? '/' : await initialPath!.future;
  @override
  Future<String> getSafeFallbackDirectory() async => directory ?? '/';
  @override
  Future<bool> hasAccessToPath(String path) async => true;
  @override
  Future<List<FileSystemEntity>?> listDirectory(String path) async {
    paths.add(path);
    await onListDirectory?.call(path);
    return directory == null
        ? []
        : Directory(path).list(followLinks: false).toList();
  }

  @override
  Future<void> refresh() async {
    await onRefresh?.call();
  }

  Future<void> Function(String)? onAccess;
  void Function(String)? onAccessEnded;
  @override
  Future<T> withFileOperationAccess<T>(
    String path,
    Future<T> Function() operation,
  ) async {
    await onAccess?.call(path);
    try {
      return await operation();
    } finally {
      onAccessEnded?.call(path);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Cloud cloud;
  late _Auth auth;
  late _Local local;
  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    cloud = _Cloud();
    auth = _Auth(cloud);
    local = _Local();
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith((_) => auth),
        localFileServiceProvider.overrideWithValue(local),
      ],
    );
  });

  tearDown(() => container.dispose());

  FileItem item(String path) =>
      FileItem(name: path.split('/').last, path: path, isFolder: false);

  Future<PanelNotifier> remote() async {
    final panel = container.read(panelProvider(PanelSide.remote));
    await panel.refresh();
    return panel;
  }

  Future<PanelNotifier> readyLocalPanel() async {
    final panel = container.read(panelProvider(PanelSide.local));
    final ready = Completer<void>();
    void check() {
      if (ready.isCompleted || panel.isLoading || panel.files == null) return;
      try {
        panel.captureCurrentOrigin();
        ready.complete();
      } on StateError {
        // The constructor's initial directory listing still owns the request.
      }
    }

    panel.addListener(check);
    try {
      check();
      await ready.future.timeout(const Duration(seconds: 10));
    } finally {
      panel.removeListener(check);
    }
    return panel;
  }

  test('remote refreshIfChanged skips unchanged and follows additions', () async {
    final panel = await remote();
    expect(
      panel.displayedFiles?.map((file) => file.name),
      containsAll(['a.txt', 'b.txt']),
    );

    var notifications = 0;
    panel.addListener(() => notifications++);

    expect(await panel.refreshIfChanged(), isFalse);
    expect(notifications, 0);

    // Equivalent metadata serialized as strings must not look like a change.
    cloud.stringSizes = true;
    expect(await panel.refreshIfChanged(), isFalse);
    expect(notifications, 0);

    cloud.listings['/'] = ['a.txt', 'b.txt', 'c.txt'];
    expect(await panel.refreshIfChanged(), isTrue);
    expect(notifications, greaterThan(0));
    expect(
      panel.displayedFiles?.any((file) => file.name == 'c.txt'),
      isTrue,
    );
  });

  test('an explicit local refresh takes priority over pending startup', () async {
    local.initialPath = Completer<String>();
    final preparationStarted = Completer<void>();
    final releasePreparation = Completer<void>();
    local.onRefresh = () {
      preparationStarted.complete();
      return releasePreparation.future;
    };
    addTearDown(() {
      if (!local.initialPath!.isCompleted) local.initialPath!.complete('/');
      if (!releasePreparation.isCompleted) releasePreparation.complete();
    });
    final panel = container.read(panelProvider(PanelSide.local));
    final refreshing = panel.refresh();
    await preparationStarted.future;

    // Release the older startup read while the explicit refresh is preparing.
    // It must not issue a competing directory listing or complete this request.
    local.initialPath!.complete('/');
    await Future<void>.delayed(Duration.zero);
    expect(local.paths, isEmpty);

    releasePreparation.complete();
    await refreshing;
    expect(local.paths, ['/']);
    expect(panel.files, isNotNull);
    expect(panel.isLoading, isFalse);
    expect(panel.captureCurrentOrigin().source, isA<LocalPanelSource>());
  });

  test('a right-pane refresh keeps an explicitly selected local source during its first listing', () async {
    final panel = container.read(panelProvider(PanelSide.remote));
    final entered = Completer<void>();
    final release = Completer<void>();
    local.onListDirectory = (_) async {
      if (!entered.isCompleted) entered.complete();
      await release.future;
    };
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    container
        .read(panelSourceProvider(PanelSide.remote).notifier)
        .setSource(const LocalPanelSource('/chosen-local'));
    await entered.future;

    final refreshed = panel.refresh();
    expect(
      cloud.paths,
      isEmpty,
      reason: 'The default primary account must not replace a local choice',
    );
    release.complete();
    await refreshed;

    expect(panel.currentPath, '/chosen-local');
    expect(panel.captureCurrentOrigin().source, isA<LocalPanelSource>());
    expect(cloud.paths, isEmpty);
    expect(local.paths, everyElement('/chosen-local'));
  });

  test(
    'a delayed local refresh cannot replace newer cloud navigation',
    () async {
      final panel = await remote();
      final original = panel.captureCurrentOrigin();
      container
          .read(panelSourceProvider(PanelSide.remote).notifier)
          .setSource(const LocalPanelSource('/local'));
      await panel.refresh();
      final localReads = local.paths.length;
      final started = Completer<void>();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      local.onRefresh = () {
        started.complete();
        return release.future;
      };

      final stale = panel.refresh();
      await started.future;
      await panel.navigateToPath('/two', origin: original);
      release.complete();
      await stale;

      expect(local.paths.length, localReads);
      expect(panel.currentPath, '/two');
      expect(panel.files!.any((file) => file.path == '/two/same.txt'), isTrue);
      expect(
        panel.captureCurrentOrigin().storageReference,
        original.storageReference,
      );
    },
  );

  for (final chooseLocal in [false, true]) {
    test(
      'a new tab captures the ${chooseLocal ? 'explicit local' : 'pending cloud'} source before its first listing completes',
      () async {
        final panel = container.read(panelProvider(PanelSide.remote));
        final release = Completer<void>();
        cloud.delay = release;
        local.onListDirectory = (_) => release.future;
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
        final initial = panel.refresh();
        expect(cloud.paths, ['/']);
        if (chooseLocal) {
          container
              .read(panelSourceProvider(PanelSide.remote).notifier)
              .setSource(const LocalPanelSource('/chosen-local'));
        }

        panel.addTab(path: '/two');

        expect(panel.activeTab!.storage, isNotNull);
        expect(panel.activeTab!.storage!.isLocal, chooseLocal);
        release.complete();
        await initial;
        await panel.refresh();
        expect(panel.currentPath, '/two');
        expect(panel.captureCurrentOrigin().source.isLocal, chooseLocal);
        if (chooseLocal) expect(cloud.paths, isNot(contains('/two')));
      },
    );
  }

  for (final failInitial in [false, true]) {
    test(
      'a delayed initial local ${failInitial ? 'failure' : 'path'} cannot replace a chosen cloud source',
      () async {
        final origin = (await remote()).captureCurrentOrigin();
        local.initialPath = Completer<String>();
        final panel = container.read(panelProvider(PanelSide.local));
        await panel.navigateToPath('/two', origin: origin);
        final reads = local.paths.length;
        if (failInitial) {
          local.initialPath!.completeError(
            StateError('Delayed startup failure'),
          );
        } else {
          local.initialPath!.complete('/');
        }
        await Future<void>.delayed(Duration.zero);

        expect(local.paths.length, reads);
        expect(panel.currentPath, '/two');
        expect(
          panel.files!.any((file) => file.path == '/two/same.txt'),
          isTrue,
        );
        expect(
          panel.captureCurrentOrigin().storageReference,
          origin.storageReference,
        );
      },
    );
  }

  test(
    'path-based cloud providers have distinct full-path selection identities',
    () async {
      final panel = await remote();
      panel.selectAll();
      expect(panel.selection.map((file) => file.path).toSet(), {
        '/a.txt',
        '/b.txt',
      });
      expect(panel.captureCurrentOrigin().source, isA<RemotePanelSource>());
      expect(
        container.read(panelSourceProvider(PanelSide.remote)),
        isA<LocalPanelSource>(),
      );
    },
  );

  test(
    'pattern actions mark visible matches and preserve unmatching marks',
    () async {
      final panel = await remote();
      panel.showSearchResults([
        item('/a.jpg'),
        item('/b.png'),
        item('/thumb.jpg'),
        item('/c.txt'),
      ]);
      panel.applyPatternSelection(FileSelectionPattern('*.jpg;*.png|thumb*'));
      expect(panel.selection.map((file) => file.name).toSet(), {
        'a.jpg',
        'b.png',
      });
      panel.applyPatternSelection(
        FileSelectionPattern('*.png'),
        action: SelectionAction.deselect,
      );
      expect(panel.selection.single.name, 'a.jpg');
      panel.applyPatternSelection(
        FileSelectionPattern('*.jpg'),
        action: SelectionAction.invert,
      );
      expect(panel.selection.single.name, 'thumb.jpg');
      panel.setFilter('b');
      panel.applyPatternSelection(
        FileSelectionPattern('*'),
        action: SelectionAction.replace,
      );
      expect(panel.selection.single.name, 'b.png');
      expect(panel.filterQuery, 'b');
      expect(() => panel.selectByPattern('*|'), throwsFormatException);
      expect(panel.selection.single.name, 'b.png');
    },
  );

  test(
    'unverified same-path objects do not gain operation permission',
    () async {
      final panel = await remote();
      final listed = panel.files!.first;
      expect(panel.captureOperationOrigin([listed]).isCurrent, isTrue);
      expect(
        () => panel.captureOperationOrigin([listed.copyWith()]),
        throwsStateError,
      );
      panel.showSearchResults([listed.copyWith()]);
      expect(
        () => panel.captureOperationOrigin(panel.files!),
        throwsStateError,
      );
    },
  );

  Future<PanelNotifier> selectionPanel() async {
    final panel = await remote();
    panel.showSearchResults([
      for (final name in ['a.txt', 'b.txt', 'c.txt', 'd.txt', 'e.txt'])
        item('/$name'),
    ], origin: panel.captureRemoteSearchOrigin());
    return panel;
  }

  test('plain click anchors Shift ranges and preserves noncontiguous operation marks', () async {
    final panel = await selectionPanel();
    final rows = panel.files!;
    panel.toggleSelection(rows[4], ctrlKey: true);
    panel.setCursorOnly(rows[0]);
    panel.toggleSelection(rows[2], shiftKey: true);
    expect(panel.selection.map((file) => file.name).toSet(), {
      'a.txt',
      'b.txt',
      'c.txt',
      'e.txt',
    });
    expect(panel.lastSelected, same(rows[0]));
    panel.setCursorOnly(rows[3]);
    expect(panel.selection.map((file) => file.name).toSet(), {
      'a.txt',
      'b.txt',
      'c.txt',
      'e.txt',
    });
    expect(panel.cursorItem, same(rows[3]));
    final data = PanelDragData(sourceSide: PanelSide.remote, files: const []);
    data.captureFrom(panel, primary: rows[1]);
    final groups = await data.prepareForDrop();
    expect(
      groups.values.expand((files) => files).map((file) => file.name).toSet(),
      {'a.txt', 'b.txt', 'c.txt', 'e.txt'},
    );
  });

  test('Shift arrows toggle departed rows, including existing marks', () async {
    final panel = await selectionPanel();
    final rows = panel.files!;
    panel.selectVisibleItems(rows.take(3), cursor: rows[1]);
    panel.shiftMoveCursor(1);
    expect(panel.cursorItem, same(rows[2]));
    expect(panel.selection.map((file) => file.name).toSet(), {
      'a.txt',
      'c.txt',
    });
    panel.shiftMoveCursor(1);
    expect(panel.cursorItem, same(rows[3]));
    expect(panel.selection.map((file) => file.name), ['a.txt']);
    panel.shiftMoveCursor(-1);
    expect(panel.cursorItem, same(rows[2]));
    expect(panel.selection.map((file) => file.name).toSet(), {
      'a.txt',
      'd.txt',
    });
    panel.selectVisibleItems([rows.last], cursor: rows.last);
    panel.shiftMoveCursor(1);
    expect(panel.selection, isEmpty);
    expect(panel.cursorItem, same(rows.last));
    panel.toggleSelection(rows.last, ctrlKey: true);
    panel.setFilter('e');
    panel.shiftMoveCursor(-1);
    expect(panel.selection, isEmpty);
    expect(panel.cursorItem, same(rows.last));
  });

  for (final mode in [PanelViewMode.full, PanelViewMode.brief]) {
    testWidgets(
      'pointer-down modifiers survive release before delayed $mode taps',
      (tester) async {
        final panel = await selectionPanel();
        container.read(activePanelProvider.notifier).state = PanelSide.remote;
        container.read(focusAreaProvider.notifier).state = FocusArea.remote;
        container.read(panelViewModeProvider(PanelSide.remote).notifier).state =
            mode;
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => Focus(
                    onKeyEvent: (node, event) =>
                        handleKeyEvent(context, ref, event),
                    child: FileListView(
                      side: PanelSide.remote,
                      files: ref
                          .watch(panelProvider(PanelSide.remote))
                          .displayedFiles!,
                      scrollController: scroll,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byWidgetPredicate(
            (widget) =>
                (widget is CompactFileTile && widget.file.name == 'a.txt') ||
                (widget is FileListTile && widget.file.name == 'a.txt'),
          ),
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.tap(
          find.byWidgetPredicate(
            (widget) =>
                (widget is CompactFileTile && widget.file.name == 'c.txt') ||
                (widget is FileListTile && widget.file.name == 'c.txt'),
          ),
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump(const Duration(milliseconds: 350));
        expect(panel.selection.map((file) => file.name).toSet(), {
          'a.txt',
          'b.txt',
          'c.txt',
        });
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.tap(
          find.byWidgetPredicate(
            (widget) =>
                (widget is CompactFileTile && widget.file.name == 'e.txt') ||
                (widget is FileListTile && widget.file.name == 'e.txt'),
          ),
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tap(
          find.byWidgetPredicate(
            (widget) =>
                (widget is CompactFileTile && widget.file.name == 'b.txt') ||
                (widget is FileListTile && widget.file.name == 'b.txt'),
          ),
        );
        await tester.pump(const Duration(milliseconds: 350));
        expect(panel.selection.map((file) => file.name).toSet(), {
          'a.txt',
          'b.txt',
          'c.txt',
          'e.txt',
        });
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(panel.cursorItem!.name, 'c.txt');
        expect(panel.selection.map((file) => file.name).toSet(), {
          'a.txt',
          'c.txt',
          'e.txt',
        });
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  for (final mode in [
    QuickSearchMode.jump,
    QuickSearchMode.select,
    QuickSearchMode.filter,
  ]) {
    testWidgets('browser arrows stay within active $mode Find matches', (
      tester,
    ) async {
      final panel = await remote();
      panel.showSearchResults([
        for (final name in ['a-match.txt', 'b.txt', 'c-match.txt', 'd.txt'])
          item('/$name'),
      ], origin: panel.captureRemoteSearchOrigin());
      container.read(activePanelProvider.notifier).state = PanelSide.remote;
      container.read(focusAreaProvider.notifier).state = FocusArea.remote;
      final settings = container.read(quickSearchSettingsProvider.notifier);
      await settings.setMode(mode);
      await settings.setMatchFromStart(false);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => Focus(
                  onKeyEvent: (node, event) =>
                      handleKeyEvent(context, ref, event),
                  child: FileListView(
                    side: PanelSide.remote,
                    files: ref
                        .watch(panelProvider(PanelSide.remote))
                        .displayedFiles!,
                    scrollController: scroll,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      panel.setCursorOnly(panel.files!.first);
      panel.focusList();
      await tester.pump();
      panel.typeaheadAppend('match');
      panel.setCursorToItem(
        panel.files!.firstWhere((file) => file.name == 'a-match.txt'),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(panel.cursorItem!.name, 'c-match.txt');
      expect(panel.filterQuery, 'match');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(
        panel.cursorItem!.name,
        mode == QuickSearchMode.filter ? 'c-match.txt' : 'a-match.txt',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(
        panel.cursorItem!.name,
        mode == QuickSearchMode.filter ? 'a-match.txt' : 'c-match.txt',
      );
      panel.clearTypeahead();
      await tester.pumpWidget(const SizedBox());
    });
  }

  test('native drag offers the whole captured local selection and retains grants until cancellation', () async {
    final directory = await Directory.systemTemp.createTemp(
      'crisp-external-drag-',
    );
    addTearDown(() => directory.delete(recursive: true));
    for (final name in ['a.txt', 'b.txt', 'c.txt']) {
      await File('${directory.path}/$name').writeAsString(name);
    }
    local.directory = directory.path;
    final panel = await readyLocalPanel();
    await panel.navigateToPath(directory.path);
    final rows = panel.files!.where((file) => file.name != '..').toList();
    panel.toggleSelection(rows.first, ctrlKey: true);
    panel.toggleSelection(rows.last, ctrlKey: true);
    final data = PanelDragData(sourceSide: PanelSide.local, files: const []);
    data.captureFrom(panel, primary: rows.first);
    final scopes = <String>{};
    local.onAccess = (path) async {
      scopes.add(path);
    };
    local.onAccessEnded = scopes.remove;
    const channel = MethodChannel('test/crisp-external-file-drag');
    final offered = Completer<MethodCall>();
    final dropped = Completer<bool>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          offered.complete(call);
          return dropped.future;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final pending = startNativeFileDrag(
      data,
      local,
      native: const NativeFileOperations(channel: channel),
    );
    final call = await offered.future;
    expect(call.method, 'startFileDrag');
    final expected = {rows.first.path, rows.last.path};
    expect((call.arguments['paths'] as List).toSet(), expected);
    expect(scopes, expected);
    panel.clearSelection();
    dropped.complete(false);
    expect(await pending, isFalse);
    expect(scopes, isEmpty);
    expect(await File(rows.first.path!).readAsString(), rows.first.name);
    expect(await File(rows.last.path!).readAsString(), rows.last.name);
  });

  for (final platform in [
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  ]) {
    testWidgets(
      'leaving the desktop window hands the full marked selection to $platform',
      (tester) async {
        late Directory directory;
        late PanelNotifier panel;
        late List<FileItem> rows;
        await tester.runAsync(() async {
          directory = await Directory.systemTemp.createTemp(
            'crisp-drag-window-',
          );
          for (final name in ['a.txt', 'b.txt', 'c.txt']) {
            await File('${directory.path}/$name').writeAsString(name);
          }
          local.directory = directory.path;
          panel = await readyLocalPanel();
          await panel.navigateToPath(directory.path);
          rows = panel.files!.where((file) => file.name != '..').toList();
        });
        addTearDown(() => directory.delete(recursive: true));
        panel.toggleSelection(rows.first, ctrlKey: true);
        panel.toggleSelection(rows.last, ctrlKey: true);
        const channel = MethodChannel('crispcloud/files');
        final offered = Completer<MethodCall>();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              offered.complete(call);
              return false;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null),
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: PanelFileDragSource(
                    side: PanelSide.local,
                    file: rows.first,
                    child: const SizedBox(
                      key: ValueKey('external-drag-source'),
                      width: 180,
                      height: 48,
                      child: ColoredBox(
                        color: Colors.blue,
                        child: Text('Drag selection'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final gesture = await tester.startGesture(
          tester.getCenter(find.byKey(const ValueKey('external-drag-source'))),
          kind: PointerDeviceKind.mouse,
        );
        await gesture.moveBy(const Offset(24, 0));
        await tester.pump();
        final payload = tester
            .widget<Draggable<PanelDragData>>(
              find.byType(Draggable<PanelDragData>),
            )
            .data!;
        expect(
          payload.hasCapturedSource,
          isTrue,
          reason: 'The mouse gesture must start the actual Flutter drag.',
        );
        expect(payload.isCurrent, isTrue);
        final width =
            tester.view.physicalSize.width / tester.view.devicePixelRatio;
        await gesture.moveTo(Offset(width + 40, 24));
        await tester.pumpAndSettle();
        expect(
          offered.isCompleted,
          isTrue,
          reason: container.read(errorProvider).errors.join('\n'),
        );
        final call = await offered.future;
        expect(call.method, 'startFileDrag');
        expect((call.arguments['paths'] as List).toSet(), {
          rows.first.path,
          rows.last.path,
        });
        await tester.pump();
        await gesture.up();
        expect(panel.selection.map((file) => file.path).toSet(), {
          rows.first.path,
          rows.last.path,
        });
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  test('select all, invert and shift-click change only visible rows', () async {
    final panel = await remote();
    // Extension filtering uses substring matching; the app defaults to prefix
    // matching, which correctly would not match ".txt" against "a.txt".
    await container
        .read(quickSearchSettingsProvider.notifier)
        .setMatchFromStart(false);
    panel.showSearchResults([
      item('/a.txt'),
      item('/b.png'),
      item('/c.txt'),
      item('/d.png'),
    ], origin: panel.captureRemoteSearchOrigin());
    final rows = {for (final file in panel.files!) file.name: file};
    panel.setFilter('.txt');
    expect(panel.displayedFiles!.map((file) => file.name), ['a.txt', 'c.txt']);
    panel.selectAll();
    expect(panel.selection.map((file) => file.name).toSet(), {
      'a.txt',
      'c.txt',
    });
    panel.clearFilter();
    panel.toggleSelection(rows['b.png']!, ctrlKey: true);
    panel.setFilter('.txt');
    panel.invertSelection();
    expect(panel.selection.single.name, 'b.png');
    panel.clearSelection();
    panel.toggleSelection(rows['a.txt']!);
    panel.toggleSelection(rows['c.txt']!, shiftKey: true);
    expect(panel.selection.map((file) => file.name).toSet(), {
      'a.txt',
      'c.txt',
    });
  });

  test(
    'selection memory resolves fresh rows by original source and path',
    () async {
      final panel = await remote();
      final origin = panel.captureRemoteSearchOrigin();
      panel.showSearchResults([
        item('/one/same.txt'),
        item('/two/same.txt'),
      ], origin: origin);
      panel.applyPatternSelection(
        FileSelectionPattern('/two/*', matchFullPath: true),
      );
      final old = panel.selection.single;
      expect(panel.rememberSelection(), 1);
      panel.showSearchResults([
        item('/one/same.txt'),
        item('/two/same.txt'),
      ], origin: origin);
      expect(panel.restoreSelection(), 1);
      expect(panel.selection.single.path, '/two/same.txt');
      expect(identical(panel.selection.single, old), isFalse);
      expect(
        panel.captureOperationOrigin(panel.selection.toList()).isCurrent,
        isTrue,
      );
      panel.setFilter('no visible matches');
      expect(panel.restorableSelectionCount, 0);
    },
  );

  test(
    'selection memory does not select a replacement object or another account',
    () async {
      final panel = await remote();
      panel.showSearchResults([
        item('/one/same.txt').copyWith(uuid: 'original-object'),
      ], origin: panel.captureRemoteSearchOrigin());
      panel.selectAll();
      expect(panel.rememberSelection(), 1);
      panel.showSearchResults([
        item('/one/same.txt').copyWith(uuid: 'replacement-object'),
      ], origin: panel.captureRemoteSearchOrigin());
      expect(panel.restoreSelection(), 0);
      expect(panel.selection, isEmpty);

      auth.connection(false);
      auth.connection(true);
      panel.showSearchResults([
        item('/one/same.txt').copyWith(uuid: 'original-object'),
      ], origin: panel.captureRemoteSearchOrigin());
      expect(panel.restorableSelectionCount, 0);
      expect(panel.restoreSelection(), 0);
      expect(panel.selection, isEmpty);
    },
  );

  test('selection memories stay with their original tabs', () async {
    final panel = await remote();
    panel.showSearchResults([
      item('/one/same.txt'),
    ], origin: panel.captureRemoteSearchOrigin());
    final firstTab = panel.activeTabId;
    panel.selectAll();
    panel.rememberSelection();
    panel.addTab(path: '/two');
    await panel.refresh();
    expect(panel.rememberedSelectionCount, 0);
    panel.selectAll();
    panel.rememberSelection();
    panel.selectTab(firstTab);
    panel.clearSelection();
    expect(panel.restoreSelection(), 1);
    expect(panel.selection.single.path, '/one/same.txt');
  });

  test(
    'mixed-storage same-path results retain distinct verified account groups',
    () async {
      final remotePanel = await remote();
      final localPanel = await readyLocalPanel();
      final cloudOrigin = remotePanel.captureRemoteSearchOrigin();
      final localOrigin = localPanel.captureCurrentOrigin();
      final cloudFile = item('/one/same.txt');
      final localFile = item('/one/same.txt');
      remotePanel.showSearchResults(
        [cloudFile, localFile],
        originForFile: (file) =>
            identical(file, cloudFile) ? cloudOrigin : localOrigin,
      );
      expect(remotePanel.files!.toSet().length, 2);
      remotePanel.selectAll();
      final groups = remotePanel.captureOperationGroups(
        remotePanel.selection.toList(),
      );
      expect(groups.length, 2);
      expect(groups.keys.map((origin) => origin.storageId).toSet().length, 2);
      expect(
        () => remotePanel.captureOperationOrigin(remotePanel.files!),
        throwsStateError,
      );
      expect(remotePanel.showingSearchResults, isTrue);
    },
  );

  test('verified result rows retain original editor targets and reject copied stale objects', () async {
    final panel = await remote();
    final listed = panel.files!.first;
    panel.showSearchResults([listed]);
    final result = panel.files!.single;
    expect(result.path, '/a.txt');
    expect(panel.captureOperationOrigin([result]).isCurrent, isTrue);
    expect(panel.originForFile(result)!.isCurrent, isTrue);
    expect(panel.originForFile(result.copyWith()), isNull);
    expect(panel.originForFile(listed), isNull);
  });

  test(
    'result snapshot survives refresh and duplicate basenames remain distinct',
    () async {
      final panel = await remote();
      final origin = panel.captureRemoteSearchOrigin();
      panel.showSearchResults([
        item('/one/same.txt'),
        item('/two/same.txt'),
      ], origin: origin);
      final requests = cloud.paths.length;
      panel.selectAll();
      expect(panel.selection.length, 2);
      await panel.refresh();
      expect(cloud.paths.length, requests + 2);
      expect(panel.files!.length, 2);
      expect(panel.exportFileListPaths().split('\n').toSet(), {
        '/one/same.txt',
        '/two/same.txt',
      });
    },
  );

  test(
    'saved collection reopens after restart with marks and missing rows intact',
    () async {
      final panel = await remote();
      panel.showSearchResults([
        item('/one/same.txt'),
        item('/two/same.txt'),
      ], origin: panel.captureRemoteSearchOrigin());
      panel.toggleSelection(panel.files!.first);
      final id = await panel.saveCurrentCollection('Named results');
      container.dispose();
      cloud = _Cloud();
      cloud.listings['/two'] = [];
      auth = _Auth(cloud);
      container = ProviderContainer(
        overrides: [
          authProvider.overrideWith((_) => auth),
          localFileServiceProvider.overrideWithValue(local),
        ],
      );
      final reopened = await remote();
      await reopened.openCollection(id);
      expect(reopened.activeCollectionId, id);
      expect(reopened.files!.length, 2);
      expect(reopened.selection.single.path, '/one/same.txt');
      final missing = reopened.files!.singleWhere(
        (file) => file.path == '/two/same.txt',
      );
      expect(missing.metadata?['collectionState'], 'missing');
      expect(reopened.originForOperation(missing), isNull);
      final ready = reopened.files!.singleWhere(
        (file) => file.path == '/one/same.txt',
      );
      expect(reopened.originForOperation(ready), isNotNull);
    },
  );

  test(
    'reopening a collection never substitutes the currently connected account',
    () async {
      final panel = await remote();
      panel.showSearchResults([
        item('/one/same.txt'),
      ], origin: panel.captureRemoteSearchOrigin());
      final id = await panel.saveCurrentCollection('Original account');
      container.dispose();
      cloud = _Cloud(account: 'different-account');
      auth = _Auth(cloud);
      container = ProviderContainer(
        overrides: [
          authProvider.overrideWith((_) => auth),
          localFileServiceProvider.overrideWithValue(local),
        ],
      );
      final reopened = await remote();
      final before = cloud.paths.length;
      await reopened.openCollection(id);
      expect(cloud.paths.length, before);
      expect(reopened.files!.single.metadata?['collectionState'], 'offline');
      expect(reopened.originForOperation(reopened.files!.single), isNull);
    },
  );

  test(
    'result operations fail closed after disconnect and reconnect',
    () async {
      final panel = await remote();
      panel.showSearchResults([
        item('/one/same.txt'),
      ], origin: panel.captureRemoteSearchOrigin());
      final pinned = panel.captureOperationOrigin(panel.files!);
      auth.connection(false);
      auth.connection(true);
      expect(pinned.isCurrent, isFalse);
      expect(panel.canOperateOnFileList, isFalse);
      expect(
        () => panel.captureOperationOrigin(panel.files!),
        throwsStateError,
      );
    },
  );

  test(
    'operation sibling preview follows the captured source after navigation',
    () async {
      final panel = await remote();
      final origin = panel.captureCurrentOrigin();
      container
          .read(panelSourceProvider(PanelSide.remote).notifier)
          .setSource(const LocalPanelSource('/local'));
      await panel.refresh();

      final siblings = await panel.listOperationDirectory('/two', origin);
      expect(siblings.single.path, '/two/same.txt');
      expect(cloud.paths.last, '/two');
      expect(panel.captureCurrentOrigin().source, isA<LocalPanelSource>());
    },
  );

  test(
    'operation sibling preview rejects an account changed during listing',
    () async {
      final panel = await remote();
      final origin = panel.captureCurrentOrigin();
      cloud.delay = Completer<void>();
      final listing = panel.listOperationDirectory('/one', origin);
      await Future<void>.delayed(Duration.zero);
      auth.connection(false);
      auth.connection(true);
      cloud.delay!.complete();
      await expectLater(listing, throwsStateError);
    },
  );

  test('operation metadata stays source-bound and rejects relative or stale lookups', () async {
    final panel = await remote();
    final origin = panel.captureCurrentOrigin();
    container
        .read(panelSourceProvider(PanelSide.remote).notifier)
        .setSource(const LocalPanelSource('/local'));
    await panel.refresh();

    final info = await panel.operationFileInfo('/a.txt', origin);
    expect(info?.path, '/a.txt');
    expect(info?.size, 10);
    expect(panel.captureCurrentOrigin().source, isA<LocalPanelSource>());
    expect(await panel.operationFileInfo('/missing.txt', origin), isNull);
    expect(await panel.operationPathExists('/missing.txt', origin), isFalse);
    final requests = cloud.paths.length;
    await expectLater(
      panel.operationFileInfo('a.txt', origin),
      throwsFormatException,
    );
    expect(cloud.paths.length, requests);

    cloud.delay = Completer<void>();
    final pending = panel.operationFileInfo('/b.txt', origin);
    await Future<void>.delayed(Duration.zero);
    auth.connection(false);
    auth.connection(true);
    cloud.delay!.complete();
    await expectLater(pending, throwsStateError);
  });

  test(
    'native panel rename cannot replace a target created after preview',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'commander-rename-race-',
      );
      addTearDown(() => root.delete(recursive: true));
      final source = await File('${root.path}/source.txt')
          .writeAsString('source');
      final target = File('${root.path}/target.txt');
      local.directory = root.path;
      final panel = container.read(panelProvider(PanelSide.local));
      await panel.navigateToPath(root.path);
      final file = panel.files!.singleWhere((item) => item.path == source.path);
      local.onAccess = (path) async {
        if (path == source.path) {
          await target.writeAsString('concurrent target');
        }
      };

      await expectLater(
        panel.renameFile(
          file,
          'target.txt',
          refreshAfter: false,
          rethrowErrors: true,
          recordHistory: false,
        ),
        throwsA(isA<MultiRenamePreflightException>()),
      );
      expect(await source.readAsString(), 'source');
      expect(await target.readAsString(), 'concurrent target');
    },
    skip: !supportsNativeExclusiveRename,
  );

  test('remove-from-list never deletes underlying local files', () async {
    final root = await Directory.systemTemp.createTemp('commander-list-');
    addTearDown(() => root.delete(recursive: true));
    await Directory('${root.path}/one').create();
    await Directory('${root.path}/two').create();
    final a = await File('${root.path}/one/same.txt').writeAsString('one');
    final b = await File('${root.path}/two/same.txt').writeAsString('two');
    local.directory = root.path;
    final panel = container.read(panelProvider(PanelSide.local));
    await panel.navigateToPath(root.path);
    final result = await panel.importFileListPaths('${a.path}\n${b.path}');
    expect(result.loaded, 2);
    final row = panel.files!.firstWhere((file) => file.path == a.path);
    panel.removeFromFileList([row]);
    expect(panel.files!.single.path, b.path);
    expect(await a.readAsString(), 'one');
    expect(await b.readAsString(), 'two');
    expect(panel.captureOperationOrigin(panel.files!).isCurrent, isTrue);
  });

  test('import verifies remote paths and reports missing rows', () async {
    final panel = await remote();
    final result = await panel.importFileListPaths(
      '/one/same.txt\n/two/same.txt\n/two/missing.txt',
    );
    expect(result.loaded, 2);
    expect(result.failures.keys, ['/two/missing.txt']);
    expect(panel.files!.map((item) => item.name), ['same.txt', 'same.txt']);
    expect(
      panel.captureOperationOrigin(panel.files!).source,
      isA<RemotePanelSource>(),
    );
  });

  test(
    'account change during import cannot publish an actionable list',
    () async {
      final panel = await remote();
      cloud.delay = Completer<void>();
      final import = panel.importFileListPaths('/one/same.txt');
      await Future<void>.delayed(Duration.zero);
      auth.connection(false);
      auth.connection(true);
      cloud.delay!.complete();
      await expectLater(import, throwsStateError);
      expect(panel.showingSearchResults, isFalse);
    },
  );

  test(
    'list updates are keyed by full source paths, retaining provenance',
    () async {
      final panel = await remote();
      panel.showSearchResults([
        item('/one/same.txt'),
        item('/two/same.txt'),
      ], origin: panel.captureRemoteSearchOrigin());
      panel.applyFileListChanges({'/one/same.txt': item('/one/new.txt')});
      expect(panel.files!.map((item) => item.path).toSet(), {
        '/one/new.txt',
        '/two/same.txt',
      });
      expect(panel.captureOperationOrigin(panel.files!).isCurrent, isTrue);
      panel.applyFileListChanges({'/one/new.txt': null});
      expect(panel.files!.single.path, '/two/same.txt');
    },
  );

  test('completion updates the saved source list without changing same-path rows in another storage', () async {
    final panel = await remote();
    panel.showSearchResults([
      item('/one/same.txt'),
      item('/two/same.txt'),
    ], origin: panel.captureRemoteSearchOrigin());
    panel.selectAll();
    final originalTab = panel.activeTabId;
    final operationOrigin = panel.captureOperationOrigin(panel.files!);
    panel.addTab(path: '/two');
    await panel.refresh();
    container
        .read(panelSourceProvider(PanelSide.remote).notifier)
        .setSource(const LocalPanelSource('/local'));
    await panel.refresh();
    final localOrigin = panel.captureCurrentOrigin();
    expect(localOrigin.source, isA<LocalPanelSource>());
    panel.showSearchResults([
      item('/one/same.txt'),
      item('/two/same.txt'),
    ], origin: localOrigin);
    panel.selectAll();
    final localTab = panel.activeTabId;
    final localRows = List<FileItem>.of(panel.files!);

    expect(operationOrigin.isCurrent, isTrue);
    panel.applyFileListChanges({
      '/one/same.txt': null,
      '/two/same.txt': item('/two/renamed.txt'),
    }, origin: operationOrigin);

    expect(panel.files, localRows);
    expect(panel.selection.length, 2);
    panel.selectTab(originalTab);
    expect(panel.files!.single.path, '/two/renamed.txt');
    expect(panel.selection.single.path, '/two/renamed.txt');
    expect(
      panel.captureOperationOrigin(panel.files!).source,
      isA<RemotePanelSource>(),
    );
    panel.selectTab(localTab);
    expect(panel.files, localRows);
    expect(panel.selection.length, 2);
  });

  test(
    'completion updates an inactive list while a directory tab is active',
    () async {
      final panel = await remote();
      panel.showSearchResults([
        item('/one/same.txt'),
        item('/two/same.txt'),
      ], origin: panel.captureRemoteSearchOrigin());
      final originalTab = panel.activeTabId;
      final operationOrigin = panel.captureOperationOrigin(panel.files!);
      panel.addTab(path: '/two');
      await panel.refresh();
      expect(panel.showingSearchResults, isFalse);
      final activeDirectory = panel.currentPath;
      final directoryRows = List<FileItem>.of(panel.files!);

      panel.applyFileListChanges({
        '/one/same.txt': null,
      }, origin: operationOrigin);

      expect(panel.showingSearchResults, isFalse);
      expect(panel.currentPath, activeDirectory);
      expect(panel.files, directoryRows);
      panel.selectTab(originalTab);
      expect(panel.files!.single.path, '/two/same.txt');
      expect(panel.captureOperationOrigin(panel.files!).isCurrent, isTrue);
    },
  );

  test(
    'captured source updates remain applicable after same-storage navigation',
    () async {
      final panel = await remote();
      panel.showSearchResults([
        item('/one/same.txt'),
      ], origin: panel.captureRemoteSearchOrigin());
      final operationOrigin = panel.captureOperationOrigin(panel.files!);
      await panel.navigateToPath('/two');
      final currentOrigin = panel.captureCurrentOrigin();
      expect(operationOrigin.source.currentPath, '/');
      expect(currentOrigin.source.currentPath, '/two');
      panel.showSearchResults([item('/one/same.txt')], origin: currentOrigin);

      panel.applyFileListChanges({
        '/one/same.txt': item('/one/renamed.txt'),
      }, origin: operationOrigin);

      expect(panel.files!.single.path, '/one/renamed.txt');
      expect(panel.captureOperationOrigin(panel.files!).isCurrent, isTrue);
    },
  );

  test('old-account completion cannot change a new session list on the same client', () async {
    final panel = await remote();
    panel.showSearchResults([
      item('/one/same.txt'),
    ], origin: panel.captureRemoteSearchOrigin());
    final operationOrigin = panel.captureOperationOrigin(panel.files!);
    auth.connection(false);
    auth.connection(true);
    panel.showSearchResults([
      item('/one/same.txt'),
    ], origin: panel.captureRemoteSearchOrigin());

    panel.applyFileListChanges({
      '/one/same.txt': null,
    }, origin: operationOrigin);

    expect(panel.files!.single.path, '/one/same.txt');
    expect(panel.captureOperationOrigin(panel.files!).isCurrent, isTrue);
  });

  test(
    'open containing folder uses the result path and selects that exact file',
    () async {
      final panel = await remote();
      panel.showSearchResults([
        item('/one/same.txt'),
        item('/two/same.txt'),
      ], origin: panel.captureRemoteSearchOrigin());
      await panel.openContainingFolder(
        panel.files!.firstWhere((file) => file.path == '/two/same.txt'),
      );
      expect(panel.showingSearchResults, isFalse);
      expect(cloud.paths.last, '/two');
      expect(panel.currentPath, '/two');
      expect(panel.selection.single.path, '/two/same.txt');
    },
  );

  test(
    'go to path reveals a remote file in its folder and selects it',
    () async {
      cloud.folders['/'] = ['one', 'two'];
      final panel = await remote();
      await panel.navigateToPathOrReveal('/two/same.txt');
      expect(panel.currentPath, '/two');
      expect(panel.selection.single.path, '/two/same.txt');
      expect(panel.cursorItem?.path, '/two/same.txt');
    },
  );

  test('go to path still opens a remote directory', () async {
    cloud.folders['/'] = ['one', 'two'];
    final panel = await remote();
    await panel.navigateToPathOrReveal('/one');
    expect(panel.currentPath, '/one');
  });

  test(
    'go to path reveals a local file in its folder and selects it',
    () async {
      final temp = Directory.systemTemp.createTempSync('goto-reveal');
      addTearDown(() {
        if (temp.existsSync()) temp.deleteSync(recursive: true);
      });
      final file = File('${temp.path}/note.txt')..writeAsStringSync('contents');
      local.directory = temp.path;
      final panel = await readyLocalPanel();
      await panel.navigateToPathOrReveal(file.path);
      expect(panel.currentPath, temp.path);
      expect(panel.selection.single.path, file.path);
      expect(panel.cursorItem?.path, file.path);

      // Finder/browser links arrive as file:// URIs.
      await panel.navigateToPathOrReveal(Uri.file(file.path).toString());
      expect(panel.currentPath, temp.path);
      expect(panel.selection.single.path, file.path);
    },
  );

  test(
    'tabs retain virtual lists and their selection in this session',
    () async {
      final panel = await remote();
      panel.showSearchResults(
        [item('/one/same.txt'), item('/two/same.txt')],
        origin: panel.captureRemoteSearchOrigin(),
        title: 'Search: same',
      );
      final listTab = panel.activeTabId;
      panel.toggleSelection(panel.files!.first);
      panel.addTab(path: '/two');
      await panel.refresh();
      expect(panel.showingSearchResults, isFalse);
      panel.selectTab(listTab);
      expect(panel.showingSearchResults, isTrue);
      expect(panel.fileListTitle, 'Search: same');
      expect(panel.files!.length, 2);
      expect(panel.selection.length, 1);
      expect(panel.captureOperationOrigin(panel.files!).isCurrent, isTrue);
    },
  );

  testWidgets('pattern dialog validates regex and applies visible matches', (
    tester,
  ) async {
    final panel = await remote();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                return TextButton(
                  onPressed: () => showPatternSelectionDialog(
                    context,
                    ref,
                    PanelSide.remote,
                  ),
                  child: const Text('Open selection tool'),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open selection tool'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Regular expression'));
    await tester.enterText(
      find.byKey(const ValueKey('selection-pattern')),
      '[',
    );
    await tester.pump();
    final invalid = tester.widget<FilledButton>(
      find.byKey(const ValueKey('apply-pattern-selection')),
    );
    expect(invalid.onPressed, isNull);
    expect(panel.selection, isEmpty);
    await tester.enterText(
      find.byKey(const ValueKey('selection-pattern')),
      r'^[ab]\.txt$',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('apply-pattern-selection')));
    await tester.pumpAndSettle();
    expect(panel.selection.map((item) => item.path).toSet(), {
      '/a.txt',
      '/b.txt',
    });
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets(
    'F2 renames the compact cursor row and Shift+F6 keeps the extension',
    (tester) async {
      final panel = await remote();
      container.read(activePanelProvider.notifier).state = PanelSide.remote;
      container.read(focusAreaProvider.notifier).state = FocusArea.remote;
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, child) => Focus(
                  autofocus: true,
                  onKeyEvent: (node, event) =>
                      handleKeyEvent(context, ref, event),
                  child: child!,
                ),
                child: FileListView(
                  side: PanelSide.remote,
                  files: panel.files!,
                  scrollController: scroll,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final item = panel.files!.firstWhere((file) => file.name == 'a.txt');
      panel.setCursorOnly(item);
      panel.focusList();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.f2);
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);
      var field = tester.widget<TextField>(find.byType(TextField));
      expect(
        field.controller!.selection,
        const TextSelection(baseOffset: 0, extentOffset: 5),
      );

      panel.cancelRename();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);
      field = tester.widget<TextField>(find.byType(TextField));
      expect(
        field.controller!.selection,
        const TextSelection(baseOffset: 0, extentOffset: 1),
      );

      panel.cancelRename();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('numpad plus opens selection instead of entering quick search', (
    tester,
  ) async {
    final panel = await remote();
    container.read(activePanelProvider.notifier).state = PanelSide.remote;
    container.read(focusAreaProvider.notifier).state = FocusArea.remote;
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => Focus(
                onKeyEvent: (_, event) => handleKeyEvent(context, ref, event),
                child: FileListView(
                  side: PanelSide.remote,
                  files: panel.files!,
                  scrollController: scroll,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    panel.focusList();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadAdd);
    await tester.pumpAndSettle();
    expect(find.text('Select by pattern'), findsOneWidget);
    expect(panel.filterQuery, isEmpty);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadSubtract);
    await tester.pumpAndSettle();
    expect(find.text('Select by pattern'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    panel.clearSelection();
    panel.setCursorOnly(
      panel.files!.firstWhere((item) => item.name == 'a.txt'),
    );
    panel.focusList();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadAdd);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(find.text('Select by pattern'), findsNothing);
    expect(
      panel.selection.map((item) => item.name),
      containsAll(['a.txt', 'b.txt']),
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadSubtract);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(panel.selection, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  for (final language in ['de', 'ar']) {
    testWidgets(
      'pattern selection is keyboard usable at large text in $language',
      (tester) async {
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final panel = await remote();
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: Locale(language),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(1.8)),
                child: child!,
              ),
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => TextButton(
                    onPressed: () => showPatternSelectionDialog(
                      context,
                      ref,
                      PanelSide.remote,
                    ),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.text(
            language == 'de' ? 'Nach Muster auswählen' : 'تحديد حسب النمط',
          ),
          findsOneWidget,
        );
        expect(
          tester
              .widget<SegmentedButton<FilePatternMode>>(
                find.byType(SegmentedButton<FilePatternMode>),
              )
              .direction,
          Axis.vertical,
        );
        final field = find.byKey(const ValueKey('selection-pattern'));
        await tester.ensureVisible(field);
        await tester.enterText(field, 'a.*');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(panel.selection.map((file) => file.path), ['/a.txt']);
        expect(
          find.byKey(const ValueKey('apply-pattern-selection')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  test(
    'remote archives in a left-pane result list use captured cloud storage',
    () async {
      cloud.folders['/'] = ['two'];
      cloud.listings['/two']!.add('archive.zip');
      final panel = container.read(panelProvider(PanelSide.local));
      await Future<void>.delayed(Duration.zero);
      container
          .read(panelSourceProvider(PanelSide.local).notifier)
          .setSource(
            RemotePanelSource(
              providerName: cloud.providerName,
              client: cloud,
              path: '/',
            ),
          );
      await Future<void>.delayed(Duration.zero);
      panel.showSearchResults([
        item('/two/archive.zip'),
      ], origin: panel.captureRemoteSearchOrigin());
      await panel.navigateInto(panel.files!.single);
      expect(cloud.downloads, ['/two/archive.zip']);
      expect(panel.isInArchive, isTrue);
      expect(panel.archiveSource!.parent, isA<RemotePanelSource>());
      // Archive frames start with a '..' row back to the containing folder.
      expect(panel.files!.first.name, '..');
      final member = panel.files!.singleWhere((file) => file.name != '..');
      expect(panel.originForFile(member), isNull);
      expect(
        String.fromCharCodes(await panel.readArchiveMember(member)),
        'Hello',
      );
      panel.exitArchive();
      await Future<void>.delayed(Duration.zero);
      expect(panel.isInArchive, isFalse);
      expect(cloud.paths.last, '/two');
      expect(panel.currentPath, '/two');
    },
  );

  test(
    'account change during archive download cannot publish old-account members',
    () async {
      cloud.folders['/'] = ['two'];
      cloud.listings['/two']!.add('archive.zip');
      final panel = await remote();
      panel.showSearchResults([
        item('/two/archive.zip'),
      ], origin: panel.captureRemoteSearchOrigin());
      cloud.pendingDownload = Completer<Uint8List>();
      cloud.downloadStarted = Completer<void>();
      final opening = panel.enterArchive(panel.files!.single);
      await cloud.downloadStarted!.future;
      auth.connection(false);
      auth.connection(true);
      cloud.pendingDownload!.complete(cloud.archiveBytes);
      await opening;
      expect(panel.isInArchive, isFalse);
      expect(cloud.downloads, ['/two/archive.zip']);
    },
  );

  test('a failed archive open keeps the verified result list usable', () async {
    cloud.folders['/'] = ['two'];
    cloud.listings['/two']!.add('archive.zip');
    cloud.archiveBytes = Uint8List.fromList([1, 2, 3]);
    final panel = await remote();
    panel.showSearchResults([
      item('/two/archive.zip'),
    ], origin: panel.captureRemoteSearchOrigin());
    final row = panel.files!.single;
    await panel.enterArchive(row);
    expect(panel.isInArchive, isFalse);
    expect(panel.showingSearchResults, isTrue);
    expect(identical(panel.files!.single, row), isTrue);
    expect(panel.originForOperation(row)?.isCurrent, isTrue);
  });

  test('refresh follows actual storage in either pane', () async {
    final left = container.read(panelProvider(PanelSide.local));
    await Future<void>.delayed(Duration.zero);
    container
        .read(panelSourceProvider(PanelSide.local).notifier)
        .setSource(
          RemotePanelSource(
            providerName: cloud.providerName,
            client: cloud,
            path: '/two',
          ),
        );
    await Future<void>.delayed(Duration.zero);
    await left.refresh();
    expect(left.captureCurrentOrigin().source, isA<RemotePanelSource>());
    expect(
      left.files!.where((file) => file.name != '..').single.path,
      '/two/same.txt',
    );

    final right = await remote();
    container
        .read(panelSourceProvider(PanelSide.remote).notifier)
        .setSource(const LocalPanelSource('/tmp'));
    await Future<void>.delayed(Duration.zero);
    final requests = cloud.paths.length;
    await right.refresh();
    expect(right.captureCurrentOrigin().source, isA<LocalPanelSource>());
    expect(cloud.paths.length, requests);
    expect(right.currentPath, '/tmp');
  });
  test('saved tab JSON preserves source namespace and collection labels', () {
    const storage = StorageReference(
      kind: 'remote',
      provider: 'Cloud',
      accountKey: 'original-account',
      root: '/',
    );
    final tab = PanelTab(
      id: 'tab-a',
      path: '/same',
      label: 'Review set',
      isPinned: true,
      storage: storage,
      collectionId: 'saved-collection',
    );
    final restored = PanelTab.fromJson('tab-b', tab.toJson());
    expect(restored.storage, storage);
    expect(restored.collectionId, 'saved-collection');
    expect(restored.isPinned, isTrue);
    expect(restored.copyWith().label, 'Review set');
  });

  testWidgets(
    'collections remain scrollable on a narrow screen with large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        await remote();
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.6)),
              child: child!,
            ),
            home: const Scaffold(
              body: FileCollectionsDialog(side: PanelSide.remote),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.byKey(const ValueKey('collection-save')));
      expect(tester.takeException(), isNull);
      expect(find.text('Close'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  test(
    'branch view traverses the captured cloud source and exposes verified rows',
    () async {
      cloud.folders['/'] = ['one', 'two'];
      final panel = await remote();
      final reference = panel.captureCurrentOrigin().storageReference;
      await panel.toggleFlatView();
      expect(panel.isFlatView, isTrue);
      expect(panel.showingSearchResults, isTrue);
      expect(panel.files!.map((file) => file.path).toSet(), {
        '/a.txt',
        '/b.txt',
        '/one/same.txt',
        '/two/same.txt',
      });
      for (final file in panel.files!) {
        expect(panel.originForOperation(file)!.storageReference, reference);
        expect(file.storageId, reference.id);
      }
      expect(panel.canRerunCollectionSearch, isTrue);
      await panel.toggleFlatView();
      expect(panel.isFlatView, isFalse);
      expect(panel.showingSearchResults, isFalse);
      expect(panel.currentPath, '/');
    },
  );

  test('cancelling a branch scan preserves the original listing', () async {
    final panel = await remote();
    final files = panel.files!.toList();
    cloud.delay = Completer<void>();
    final scan = panel.toggleFlatView();
    await Future<void>.delayed(Duration.zero);
    expect(panel.collectionBusy, isTrue);
    panel.cancelCollectionRefresh();
    cloud.delay!.complete();
    await scan;
    expect(panel.showingSearchResults, isFalse);
    expect(panel.files, files);
    expect(panel.collectionBusy, isFalse);
  });

  test('shared criteria combine wildcard, metadata, hidden names and visible scope', () async {
    final panel = await remote();
    final date = DateTime.utc(2026, 1, 2);
    panel.showSearchResults([
      item('/a.txt').copyWith(size: 20, updatedAt: date),
      item('/b.txt').copyWith(size: 10, updatedAt: date),
      item('/c.csv').copyWith(size: 20, updatedAt: date),
      item('/.hidden.txt').copyWith(size: 20, updatedAt: date),
    ], origin: panel.captureRemoteSearchOrigin());
    final criteria = FileSearchQuery(
      includeHidden: false,
      includeFolders: false,
      minSize: 15,
      maxSize: 30,
      modifiedAfter: DateTime.utc(2026),
      extensions: ['txt'],
    );
    expect(panel.applyCriteriaSelection(criteria), 1);
    expect(panel.selection.single.name, 'a.txt');
    expect(
      () => panel.applyCriteriaSelection(const FileSearchQuery(minSize: -1)),
      throwsFormatException,
    );
    expect(panel.selection.single.name, 'a.txt');
    expect(
      () => panel.applyCriteriaSelection(
        const FileSearchQuery(contentPattern: 'needle'),
      ),
      throwsFormatException,
    );
    expect(panel.selection.single.name, 'a.txt');
    panel.setFilter('b');
    expect(
      panel.applyCriteriaSelection(criteria, action: SelectionAction.replace),
      0,
    );
    expect(panel.selection, isEmpty);
  });

  test('same-name and extension actions match verified visible rows, including extensionless names', () async {
    final panel = await remote();
    panel.showSearchResults([
      for (final path in [
        '/one/report.txt',
        '/one/report.pdf',
        '/two/report.TXT',
        '/two/photo.txt',
        '/one/README',
        '/one/.gitignore',
      ])
        item(path),
      FileItem(name: 'folder.txt', path: '/one/folder.txt', isFolder: true),
    ], origin: panel.captureRemoteSearchOrigin());
    final rows = {for (final row in panel.files!) row.path!: row};
    panel.setCursorToItem(rows['/one/report.txt']!);
    expect(panel.selectSameName(), 3);
    expect(
      panel.selection.map((f) => f.path),
      unorderedEquals([
        '/one/report.txt',
        '/one/report.pdf',
        '/two/report.TXT',
      ]),
    );
    expect(panel.selectSameExtension(action: SelectionAction.replace), 3);
    expect(
      panel.selection.map((f) => f.path),
      unorderedEquals(['/one/report.txt', '/two/report.TXT', '/two/photo.txt']),
    );
    expect(
      panel.selectSameExtension(
        caseSensitive: true,
        action: SelectionAction.deselect,
      ),
      2,
    );
    expect(panel.selection.single.path, '/two/report.TXT');
    expect(
      panel.selectSameExtension(
        focused: rows['/one/README'],
        action: SelectionAction.replace,
      ),
      2,
    );
    expect(
      panel.selection.map((f) => f.name),
      unorderedEquals(['README', '.gitignore']),
    );
    panel.setFilter('photo');
    expect(
      panel.selectSameExtension(
        focused: rows['/one/report.txt'],
        action: SelectionAction.replace,
      ),
      1,
    );
    expect(panel.selection.single.path, '/two/photo.txt');
    expect(
      panel.selectSameName(focused: rows['/one/report.txt']!.copyWith()),
      0,
    );
    expect(panel.selection.single.path, '/two/photo.txt');
  });

  test(
    'shared saved exclusions prune directory ancestors in a flat result list',
    () async {
      final panel = await remote();
      panel.showSearchResults([
        for (final path in [
          '/docs/keep/a.txt',
          '/docs/cache/a.txt',
          '/docs/deep/cache/b.txt',
          '/docs/.private/c.txt',
        ])
          item(path),
      ], origin: panel.captureRemoteSearchOrigin());
      const criteria = FileSearchQuery(
        namePattern: '*.txt',
        includeHidden: false,
        excludeDirectories: 'cache',
      );
      expect(panel.matchingCriteriaFiles(criteria).map((f) => f.path), [
        '/docs/keep/a.txt',
      ]);
      expect(panel.applyCriteriaSelection(criteria), 1);
      expect(panel.selection.single.path, '/docs/keep/a.txt');
    },
  );

  test('path-list marks preserve listing, cursor and location and validate before changing marks', () async {
    final panel = await remote();
    final rows = List<FileItem>.of(panel.files!);
    final path = panel.currentPath;
    panel.setCursorToItem(rows.last);
    final cursor = panel.cursorItem;
    final calls = cloud.paths.length;
    final source = panel.pathSelectionSources.single;
    final result = panel.selectPathsFromList(
      'a.txt\n/missing.txt\na.txt',
      source: source,
    );
    expect(result.loaded, 1);
    expect(result.failures.keys, ['/missing.txt']);
    expect(panel.selection.single.path, '/a.txt');
    expect(panel.files, rows);
    expect(identical(panel.cursorItem, cursor), isTrue);
    expect(panel.currentPath, path);
    expect(panel.showingSearchResults, isFalse);
    expect(cloud.paths.length, calls);
    expect(
      () => panel.selectPathsFromList(
        'b.txt\nhttps://example.test/file',
        source: source,
        action: SelectionAction.replace,
      ),
      throwsFormatException,
    );
    expect(panel.selection.single.path, '/a.txt');
    panel.setFilter('b');
    expect(panel.selectPathsFromList('a.txt', source: source).loaded, 0);
    expect(panel.selection.single.path, '/a.txt');
    panel.clearFilter();
    await panel.refresh();
    expect(
      () => panel.selectPathsFromList('b.txt', source: source),
      throwsStateError,
    );
  });

  test('same parent and imported marks never alias another account with the same path', () async {
    final panel = await remote();
    final localPanel = await readyLocalPanel();
    final cloudOrigin = panel.captureRemoteSearchOrigin();
    final localOrigin = localPanel.captureCurrentOrigin();
    final cloudRows = [item('/one/same.txt'), item('/one/other.txt')];
    final localRow = item('/one/same.txt');
    panel.showSearchResults(
      [...cloudRows, localRow],
      originForFile: (row) =>
          identical(row, localRow) ? localOrigin : cloudOrigin,
    );
    final cloudFile = panel.files!.firstWhere(
      (f) => f.storageId == cloudOrigin.storageId,
    );
    expect(panel.selectSameParent(focused: cloudFile), 2);
    expect(
      panel.selection.every((f) => f.storageId == cloudOrigin.storageId),
      isTrue,
    );
    panel.selectAll();
    expect(() => panel.selectPathsFromList('/one/same.txt'), throwsStateError);
    expect(panel.selection, hasLength(3));
    final source = panel.pathSelectionSources.firstWhere(
      (s) => s.origin.storageId == cloudOrigin.storageId,
    );
    panel.selectPathsFromList(
      '/one/same.txt',
      source: source,
      action: SelectionAction.replace,
    );
    expect(panel.selection, hasLength(2));
    expect(panel.selection.every((f) => f.path == '/one/same.txt'), isTrue);
    expect(
      () => localPanel.selectPathsFromList('/one/same.txt', source: source),
      throwsStateError,
    );
    auth.connection(false);
    expect(
      () => panel.selectPathsFromList('/one/same.txt', source: source),
      throwsStateError,
    );
  });

  testWidgets(
    'path-list selection mode applies marks without replacing the panel',
    (tester) async {
      final panel = await remote();
      final original = List<FileItem>.of(panel.files!);
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => showFileListDialog(
                    context,
                    ref,
                    PanelSide.remote,
                    selectionMode: true,
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final input = find.byKey(const ValueKey('import-file-list'));
      await tester.ensureVisible(input);
      await tester.enterText(input, 'a.txt');
      final apply = find.byKey(const ValueKey('file-list-apply'));
      await tester.ensureVisible(apply);
      await tester.tap(apply);
      await tester.pumpAndSettle();
      expect(panel.selection.single.path, '/a.txt');
      expect(panel.files, original);
      expect(panel.showingSearchResults, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
