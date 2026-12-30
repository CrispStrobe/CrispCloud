import 'package:crisp_cloud/widgets/document_print_scope.dart';

import 'dart:ui' show AppExitResponse;

import 'package:crisp_cloud/widgets/editor_workspace.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/code_editor_menu.dart';
import 'package:crisp_cloud/services/panel_source_service.dart';
import 'package:crisp_cloud/providers/panel_source_provider.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/services/crisp_office_launcher.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/widgets/file_editor_dialog.dart';
import 'package:crisp_cloud/widgets/office_editor_dialog.dart';
import 'package:crisp_cloud/widgets/code_editor_find_panel.dart';
import 'package:crisp_cloud/widgets/csv_spreadsheet_import_dialog.dart';
import 'package:crisp_cloud/widgets/hex_editor_dialog.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madedit2_hex/madedit2_hex.dart';
import 'package:re_editor/re_editor.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/workflow_fake_client.dart';
import '../support/workspace_fixture.dart' show WorkspaceTestAuth;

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
  Future<bool> hasAccessToPath(String path) async => true;
  @override
  Future<List<FileSystemEntity>?> listDirectory(String path) async => [];
  @override
  Future<void> refresh() async {}
}

/// Uploads replace object IDs; moving a staged object preserves its ID.
class _Cloud extends WorkflowFakeClient {
  final ids = <String, String>{};
  int _nextId = 0;
  String account = 'account-a';
  Completer<void>? uploadStarted;
  Completer<void>? uploadGate;
  Completer<void>? downloadStarted;
  Completer<void>? downloadGate;

  @override
  String get userId => account;

  @override
  void put(String path, List<int> bytes, {DateTime? date}) {
    super.put(path, bytes, date: date);
    ids[path] = 'object-${++_nextId}';
  }

  @override
  Future<Map<String, dynamic>> listPath(String path) async {
    final result = await super.listPath(path);
    for (final item in result['files'] as List) {
      (item as Map)['uuid'] = ids[item['path']];
    }
    return result;
  }

  @override
  Future<Map<String, dynamic>?> resolvePath(String path) async {
    if (directories.contains(path)) return {'path': path, 'type': 'folder'};
    final bytes = files[path];
    return bytes == null
        ? null
        : {'path': path, 'uuid': ids[path], 'size': bytes.length};
  }

  @override
  Future<Uint8List> downloadFileBytes(
    String path, {
    Function(int, int)? onProgress,
  }) async {
    if (downloadStarted?.isCompleted == false) downloadStarted!.complete();
    await downloadGate?.future;
    return super.downloadFileBytes(path, onProgress: onProgress);
  }

  @override
  Future<void> uploadFile(
    List<int> bytes,
    String name,
    String targetPath, {
    Function(int, int)? onProgress,
  }) async {
    if (uploadStarted?.isCompleted == false) uploadStarted!.complete();
    await uploadGate?.future;
    await super.uploadFile(bytes, name, targetPath, onProgress: onProgress);
  }

  @override
  Future<void> movePath(String sourcePath, String targetPath) async {
    files[targetPath] = files.remove(sourcePath)!;
    modified[targetPath] = modified.remove(sourcePath)!;
    ids[targetPath] = ids.remove(sourcePath)!;
  }
}

class _Fixture {
  _Fixture(this.container, this.cloud, this.original, this.closed);
  final ProviderContainer container;
  final _Cloud cloud;
  final FileItem original;
  final Completer<void> closed;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() complete, {
  bool settle = true,
}) async {
  final elapsed = Stopwatch()..start();
  do {
    await tester.pump(const Duration(milliseconds: 20));
    // Keep widget frames and their cursor timers in FakeAsync. Only let the
    // native spool's I/O callbacks progress outside that clock.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    if (elapsed.elapsed > const Duration(seconds: 30)) {
      throw TimeoutException('Editor transition did not finish.');
    }
  } while (!complete());
  if (settle) await tester.pumpAndSettle();
}

Future<T> _pumpUntilComplete<T>(WidgetTester tester, Future<T> future) async {
  var complete = false;
  late T result;
  Object? failure;
  StackTrace? failureStack;
  unawaited(
    future.then<void>(
      (value) {
        result = value;
        complete = true;
      },
      onError: (Object error, StackTrace stack) {
        failure = error;
        failureStack = stack;
        complete = true;
      },
    ),
  );
  await _pumpUntil(tester, () => complete);
  if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
  return result;
}

Future<_Fixture> _open(
  WidgetTester tester, {
  bool hex = false,
  bool workspace = false,
  String filename = 'note.txt',
  bool waitForReady = true,
  _Cloud? cloud,
  List<Override> extraOverrides = const <Override>[],
  ValueNotifier<bool>? showOpener,
}) async {
  SharedPreferences.setMockInitialValues({});
  final client = cloud ?? (_Cloud()..put('/$filename', utf8.encode('one')));
  final container = ProviderContainer(
    overrides: [
      ...extraOverrides,
      authProvider.overrideWith((_) => WorkspaceTestAuth(client)),
      localFileServiceProvider.overrideWithValue(_Local()),
    ],
  );
  addTearDown(container.dispose);
  final panel = container.read(panelProvider(PanelSide.remote));
  // Browser tab restoration is asynchronous and refreshes the initial listing.
  // Let it finish before capturing the exact row that authorizes the editor.
  await _pumpUntil(
    tester,
    () => panel.tabs.isNotEmpty && !panel.isLoading,
    settle: false,
  );
  await panel.refresh();
  final file = panel.files!.singleWhere((file) => file.name == filename);
  final closed = Completer<void>();
  final opener = Consumer(
    builder: (context, ref, _) => TextButton(
      onPressed: () async {
        final openedFile = workspace
            ? panel.files!.singleWhere((item) => item.name == filename)
            : file;
        if (hex) {
          await showHexEditorDialog(context, ref, openedFile, PanelSide.remote);
        } else {
          await showFileEditorDialog(
            context,
            ref,
            openedFile,
            PanelSide.remote,
          );
        }
        if (!closed.isCompleted) closed.complete();
      },
      child: const Text('Open fixture'),
    ),
  );
  final browser = Scaffold(
    body: showOpener == null
        ? opener
        : ValueListenableBuilder<bool>(
            valueListenable: showOpener,
            builder: (_, visible, child) =>
                visible ? child! : const SizedBox.shrink(),
            child: opener,
          ),
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: workspace ? EditorWorkspaceHost(child: browser) : browser,
      ),
    ),
  );
  expect(
    panel.originForOperation(file),
    isNotNull,
    reason: 'Open the verified row after initial tab restoration has settled.',
  );
  await tester.tap(find.text('Open fixture'));
  if (waitForReady) {
    await _pumpUntil(
      tester,
      () => find.byType(hex ? HexEditor : CodeEditor).evaluate().isNotEmpty,
    );
  } else {
    await tester.pump();
  }
  return _Fixture(container, client, file, closed);
}

CodeLineEditingController _textController(WidgetTester tester) =>
    tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!;

HexEditorController _hexController(WidgetTester tester) =>
    tester.widget<HexEditor>(find.byType(HexEditor)).controller;

void main() {
  if (kIsWeb) {
    final originalReporter = reportTestException;
    reportTestException = (details, description) {
      debugPrintSynchronously(
        'EDITOR_HANDOFF_BROWSER_FAILURE: $description\n'
        '${details.exceptionAsString()}\n${details.stack ?? ''}',
      );
      originalReporter(details, description);
    };
  }

  Future<void> openOtherAccount(
    WidgetTester tester,
    _Fixture fixture,
    _Cloud other,
  ) async {
    await tester.tap(find.byKey(const ValueKey('editor-file-manager')));
    await tester.pumpAndSettle();
    fixture.container
        .read(multiCloudProvider)
        .addConnection(
          id: other.account,
          label: 'Second account',
          provider: CloudProvider.nextcloud,
          client: other,
        );
    fixture.container
        .read(panelSourceProvider(PanelSide.remote).notifier)
        .setSource(
          RemotePanelSource(
            providerName: other.providerName,
            client: other,
            path: '/',
          ),
        );
    final panel = fixture.container.read(panelProvider(PanelSide.remote));
    await _pumpUntilComplete(tester, panel.refresh());
    await tester.tap(find.text('Open fixture'));
    await _pumpUntil(
      tester,
      () => find.byType(CodeEditor).evaluate().isNotEmpty,
    );
  }

  Future<void> selectTab(
    WidgetTester tester,
    EditorWorkspace workspace,
    int index,
  ) async {
    await tester.tap(find.byKey(ObjectKey(workspace.tabs[index])));
    // Background saves may animate indefinitely while their upload is gated.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('workspace retains two account buffers during overlapping saves', (
    tester,
  ) async {
    final fixture = await _open(tester, workspace: true);
    final workspace = fixture.container.read(editorWorkspaceProvider);
    final first = _textController(tester);
    first.text = 'account A edit';
    first.selection = const CodeLineSelection.collapsed(index: 0, offset: 4);
    await tester.pump();
    final other = _Cloud()
      ..account = 'account-b'
      ..put('/note.txt', utf8.encode('other'));
    await openOtherAccount(tester, fixture, other);
    final second = _textController(tester);
    expect(workspace.tabs, hasLength(2));
    expect(identical(first, second), isFalse);
    second.text = 'account B edit';
    await tester.pump();
    final staleMenu = fixture.container.read(codeEditorMenuProvider)!;

    fixture.cloud.uploadStarted = Completer<void>();
    fixture.cloud.uploadGate = Completer<void>();
    other.uploadStarted = Completer<void>();
    other.uploadGate = Completer<void>();
    await selectTab(tester, workspace, 0);
    expect(_textController(tester), same(first));
    expect(first.selection.extentOffset, 4);
    staleMenu.dispatch(CodeEditorMenuAction.save);
    await tester.pump();
    expect(other.uploadStarted!.isCompleted, isFalse);
    fixture.container
        .read(codeEditorMenuProvider)!
        .dispatch(CodeEditorMenuAction.save);
    await _pumpUntil(
      tester,
      () => fixture.cloud.uploadStarted!.isCompleted,
      settle: false,
    );
    await selectTab(tester, workspace, 1);
    fixture.container
        .read(codeEditorMenuProvider)!
        .dispatch(CodeEditorMenuAction.save);
    await _pumpUntil(
      tester,
      () => other.uploadStarted!.isCompleted,
      settle: false,
    );
    // Complete B first while A is still pending. Both targets have the same
    // path and provider name, and both uploads replace their remote object ID.
    other.uploadGate!.complete();
    await _pumpUntil(
      tester,
      () => utf8.decode(other.files['/note.txt']!) == 'account B edit',
      settle: false,
    );
    expect(utf8.decode(fixture.cloud.files['/note.txt']!), 'one');
    fixture.cloud.uploadGate!.complete();
    await _pumpUntil(
      tester,
      () => utf8.decode(fixture.cloud.files['/note.txt']!) == 'account A edit',
    );
    expect(utf8.decode(other.files['/note.txt']!), 'account B edit');
    await tester.tap(find.byKey(const ValueKey('editor-file-manager')));
    await tester.pumpAndSettle();
    expect(fixture.container.read(codeEditorMenuProvider), isNull);
    final panel = fixture.container.read(panelProvider(PanelSide.remote));
    await _pumpUntilComplete(tester, panel.refresh());
    await tester.tap(find.text('Open fixture'));
    await tester.pumpAndSettle();
    expect(workspace.tabs, hasLength(2));
    expect(_textController(tester), same(second));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.takeException(), isNull);
  });

  testWidgets('workspace close cancel and undo stay with their own tab', (
    tester,
  ) async {
    final fixture = await _open(tester, workspace: true);
    final workspace = fixture.container.read(editorWorkspaceProvider);
    final first = _textController(tester);
    first.replaceSelection('A');
    await tester.pump();
    final other = _Cloud()
      ..account = 'account-b'
      ..put('/note.txt', utf8.encode('other'));
    await openOtherAccount(tester, fixture, other);
    final second = _textController(tester);
    second.replaceSelection('B');
    await selectTab(tester, workspace, 0);
    fixture.container
        .read(codeEditorMenuProvider)!
        .dispatch(CodeEditorMenuAction.undo);
    await tester.pumpAndSettle();
    expect(first.text, 'one');
    expect(second.text, contains('B'));
    await selectTab(tester, workspace, 1);
    await tester.tap(find.byKey(const ValueKey('editor-close-tab')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(workspace.tabs, hasLength(2));
    expect(_textController(tester), same(second));
    await tester.tap(find.byKey(const ValueKey('editor-close-tab')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await _pumpUntil(tester, () => workspace.tabs.length == 1);
    expect(_textController(tester), same(first));
    expect(utf8.decode(other.files['/note.txt']!), 'other');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'disconnected background account keeps edits and cannot redirect saves',
    (tester) async {
      final fixture = await _open(tester, workspace: true);
      final workspace = fixture.container.read(editorWorkspaceProvider);
      final first = _textController(tester)..text = 'keep A';
      await tester.pump();
      final other = _Cloud()
        ..account = 'account-b'
        ..put('/note.txt', utf8.encode('other'));
      await openOtherAccount(tester, fixture, other);
      final second = _textController(tester)..text = 'keep B';
      await tester.pump();
      fixture.cloud.current = false;
      await selectTab(tester, workspace, 0);
      fixture.container
          .read(codeEditorMenuProvider)!
          .dispatch(CodeEditorMenuAction.save);
      await _pumpUntil(tester, () => !workspace.tabs.first.status.value.busy);
      expect(first.text, 'keep A');
      expect(workspace.tabs.first.status.value.dirty, isTrue);
      expect(fixture.cloud.writes, isEmpty);
      expect(other.writes, isEmpty);
      await selectTab(tester, workspace, 1);
      expect(_textController(tester), same(second));
      fixture.container
          .read(codeEditorMenuProvider)!
          .dispatch(CodeEditorMenuAction.save);
      await _pumpUntil(
        tester,
        () => utf8.decode(other.files['/note.txt']!) == 'keep B',
      );
      expect(first.text, 'keep A');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('application exit cancellation preserves all dirty tabs', (
    tester,
  ) async {
    final fixture = await _open(tester, workspace: true);
    final workspace = fixture.container.read(editorWorkspaceProvider);
    final first = _textController(tester)..text = 'unsaved A';
    await tester.pump();
    final other = _Cloud()
      ..account = 'account-b'
      ..put('/note.txt', utf8.encode('other'));
    await openOtherAccount(tester, fixture, other);
    final second = _textController(tester)..text = 'unsaved B';
    await tester.pump();
    final exit = tester.binding.handleRequestAppExit();
    await _pumpUntil(tester, () => find.text('Discard').evaluate().isNotEmpty);
    await tester.tap(find.text('Cancel'));
    expect(await _pumpUntilComplete(tester, exit), AppExitResponse.cancel);
    expect(workspace.tabs, hasLength(2));
    expect(first.text, 'unsaved A');
    expect(second.text, 'unsaved B');
    expect(fixture.cloud.writes, isEmpty);
    expect(other.writes, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a file opened from a root modal appears above it', (
    tester,
  ) async {
    final cloud = _Cloud()
      ..put('/note.txt', utf8.encode('First editor'))
      ..put('/other.txt', utf8.encode('Opened from dialog'));
    final fixture = await _open(tester, workspace: true, cloud: cloud);
    final workspace = fixture.container.read(editorWorkspaceProvider);
    final host = tester.element(find.byType(EditorWorkspaceHost));
    final navigator = Navigator.of(host);
    final modal = showDialog<void>(
      context: host,
      builder: (context) => Consumer(
        builder: (context, ref, _) => AlertDialog(
          actions: [
            TextButton(
              onPressed: () async {
                final panel = ref.read(panelProvider(PanelSide.remote));
                final other = panel.files!.singleWhere(
                  (file) => file.name == 'other.txt',
                );
                await showFileEditorDialog(
                  context,
                  ref,
                  other,
                  PanelSide.remote,
                );
              },
              child: const Text('Open from dialog'),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open from dialog'));
    await _pumpUntil(
      tester,
      () => find.byType(CodeEditor).evaluate().isNotEmpty,
    );
    expect(_textController(tester).text, 'Opened from dialog');
    expect(workspace.tabs, hasLength(1));

    navigator.pop();
    await _pumpUntil(
      tester,
      () => find.text('Open from dialog').evaluate().isNotEmpty,
    );
    navigator.pop();
    await _pumpUntilComplete(tester, modal);
    expect(_textController(tester).text, 'First editor');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a root document keeps its print menu during background tab edits',
    (tester) async {
      final fixture = await _open(tester, workspace: true);
      final editor = _textController(tester);
      final host = tester.element(find.byType(EditorWorkspaceHost));
      final navigator = Navigator.of(host);
      var prints = 0;
      final overlay = navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => DocumentPrintScope(
            onPrint: () async {
              prints++;
            },
            child: const Scaffold(body: Text('Root document')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final rootPrint = fixture.container.read(documentPrintProvider);
      editor.text = 'background edit';
      await tester.pumpAndSettle();
      expect(fixture.container.read(documentPrintProvider), same(rootPrint));
      await _pumpUntilComplete(tester, rootPrint!.run());
      expect(prints, 1);
      navigator.pop();
      await _pumpUntilComplete(tester, overlay);
      expect(
        fixture.container.read(documentPrintProvider),
        isNot(same(rootPrint)),
      );
      expect(
        fixture.container.read(documentPrintProvider)!.isEnabled(),
        isTrue,
      );
      expect(fixture.container.read(codeEditorMenuProvider)!.canSave, isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'CSV editor imports the unsaved buffer after its browser opener unmounts',
    (tester) async {
      final showOpener = ValueNotifier(true);
      addTearDown(showOpener.dispose);
      final fixture = await _open(
        tester,
        filename: 'table.csv',
        workspace: true,
        showOpener: showOpener,
      );
      showOpener.value = false;
      await tester.pump();
      expect(find.text('Open fixture', skipOffstage: false), findsNothing);
      const current = 'id,name\n001,current';
      _textController(tester).text = current;
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('editor-import-spreadsheet')));
      await _pumpUntil(
        tester,
        () => find.text('2 rows · 2 columns').evaluate().isNotEmpty,
      );
      expect(find.byType(CsvSpreadsheetImportDialog), findsOneWidget);
      expect(find.text('current'), findsOneWidget);
      expect(utf8.decode(fixture.cloud.files['/table.csv']!), 'one');
      expect(fixture.cloud.writes, isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(_textController(tester).text, current);
      // Remove the route without committing the still-unsaved CSV buffer.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 150));
    },
  );

  testWidgets(
    'text and hex handoffs retain storage after saves replace IDs and rows refresh',
    (tester) async {
      final fixture = await _open(tester, workspace: true);
      final panel = fixture.container.read(panelProvider(PanelSide.remote));
      final originalId = fixture.original.uuid;
      _textController(tester).text = 'two';
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open in Hex Editor'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save and switch'));
      await _pumpUntil(
        tester,
        () => find.byType(HexEditor).evaluate().isNotEmpty,
      );
      expect(utf8.decode(fixture.cloud.files['/note.txt']!), 'two');
      expect(fixture.cloud.ids['/note.txt'], isNot(originalId));
      expect(panel.originForOperation(fixture.original), isNotNull);

      // External refresh replaces rows; the original row remains forbidden
      // for a new capture, while this already captured session stays valid.
      await panel.refresh();
      expect(panel.originForOperation(fixture.original), isNull);
      expect(() => panel.captureFileTarget(fixture.original), throwsStateError);

      await _hexController(tester).writeBytes([0x54]);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open in Text Editor'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save and switch'));
      await _pumpUntil(
        tester,
        () => find.byType(CodeEditor).evaluate().isNotEmpty,
      );
      expect(_textController(tester).text, 'Two');
      expect(utf8.decode(fixture.cloud.files['/note.txt']!), 'Two');
      expect(find.text('Modified'), findsNothing);
      await tester.tap(find.byTooltip('Close'));
      await _pumpUntil(tester, () => fixture.closed.isCompleted);
      expect(find.byType(HexEditor), findsNothing);
      expect(find.byType(CodeEditor), findsNothing);
      expect(
        panel.files!.singleWhere((file) => file.name == 'note.txt').uuid,
        fixture.cloud.ids['/note.txt'],
      );
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a changed account cannot receive the editor handoff', (
    tester,
  ) async {
    final fixture = await _open(tester, hex: true);
    fixture.cloud.account = 'account-b';
    await tester.tap(find.byTooltip('Open in Text Editor'));
    await _pumpUntil(tester, () => fixture.closed.isCompleted);
    expect(find.byType(CodeEditor), findsNothing);
    expect(find.textContaining('storage account changed'), findsOneWidget);
    expect(fixture.cloud.writes, isEmpty);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'hex handoff waits for pending clipboard edits before prompting',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final clipboardStarted = Completer<void>();
      final clipboard = Completer<Map<String, dynamic>?>();
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') {
          clipboardStarted.complete();
          return clipboard.future;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final fixture = await _open(tester, hex: true);
      final controller = _hexController(tester);
      final paste = controller.paste();
      await _pumpUntil(tester, () => clipboardStarted.isCompleted);
      await tester.tap(find.byTooltip('Open in Text Editor'));
      await tester.pump();
      expect(controller.isDirty, isFalse);
      expect(fixture.closed.isCompleted, isFalse);
      expect(find.byType(HexEditor), findsOneWidget);
      expect(find.text('Unsaved binary changes'), findsNothing);
      // Accepted edits finish, but new input cannot append a destructive
      // command behind the handoff's captured idle future.
      await tester.tap(find.byTooltip('Cut bytes'), warnIfMissed: false);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');

      clipboard.complete({'text': '54'});
      await paste.timeout(const Duration(seconds: 10));
      await controller.idle.timeout(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(controller.isDirty, isTrue);
      expect(await _pumpUntilComplete(tester, controller.document.read(0, 3)), [
        0x54,
        0x6e,
        0x65,
      ]);
      expect(find.text('Unsaved binary changes'), findsOneWidget);
      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      expect(find.byType(HexEditor), findsOneWidget);
      expect(fixture.cloud.writes, isEmpty);
      await tester.tap(find.byTooltip('Close hex editor'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await _pumpUntil(tester, () => fixture.closed.isCompleted);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('text close waits for an active upload to settle', (
    tester,
  ) async {
    final fixture = await _open(tester);
    fixture.cloud.uploadStarted = Completer<void>();
    fixture.cloud.uploadGate = Completer<void>();
    _textController(tester).text = 'saved';
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save (Ctrl+S)'));
    await _pumpUntil(
      tester,
      () => fixture.cloud.uploadStarted!.isCompleted,
      settle: false,
    );
    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    expect(fixture.closed.isCompleted, isFalse);
    expect(find.byType(CodeEditor), findsOneWidget);
    expect(find.text('You have unsaved changes. Discard them?'), findsNothing);
    fixture.cloud.uploadGate!.complete();
    await _pumpUntil(tester, () => fixture.closed.isCompleted);
    expect(utf8.decode(fixture.cloud.files['/note.txt']!), 'saved');
    expect(find.byType(CodeEditor), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('a late text load cannot focus or rebuild a closing editor', (
    tester,
  ) async {
    final cloud = _Cloud()
      ..put('/note.txt', utf8.encode('one'))
      ..downloadStarted = Completer<void>()
      ..downloadGate = Completer<void>();
    final fixture = await _open(tester, cloud: cloud, waitForReady: false);
    expect(cloud.downloadStarted!.isCompleted, isTrue);
    final close = find.byTooltip('Close');
    // Loading starts during the route's first frame, before its toolbar is
    // necessarily visible. Wait for the actual close control without settling
    // the loading spinner or releasing the pending download.
    await _pumpUntil(
      tester,
      () => close.hitTestable().evaluate().isNotEmpty,
      settle: false,
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(cloud.downloadGate!.isCompleted, isFalse);
    await tester.tap(close);
    await tester.pump();
    // Complete the download while the departing route is still mounted.
    expect(close, findsOneWidget);
    cloud.downloadGate!.complete();
    await tester.pump();
    expect(find.byType(CodeEditor), findsNothing);
    await _pumpUntil(tester, () => fixture.closed.isCompleted);
    await tester.pump(const Duration(milliseconds: 150));
    expect(cloud.writes, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('F4 opens unknown text files in the code editor', (tester) async {
    final fixture = await _open(
      tester,
      filename: 'Wallabag_catchup_20260918.recipe',
    );
    expect(find.byType(CodeEditor), findsOneWidget);
    expect(find.byType(HexEditor), findsNothing);
    expect(_textController(tester).text, 'one');
    expect(fixture.cloud.writes, isEmpty);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.takeException(), isNull);
  });

  testWidgets('F4 opens a plain ASCII .doc in the code editor', (tester) async {
    var launcherCalls = 0;
    final cloud = _Cloud()
      ..put('/notes.doc', utf8.encode('ASCII notes\nSecond line\n'));
    final fixture = await _open(
      tester,
      filename: 'notes.doc',
      cloud: cloud,
      extraOverrides: [
        crispOfficeLauncherProvider.overrideWithValue(
          CrispOfficeLauncher(
            supported: true,
            run: (_, __) async {
              launcherCalls++;
              return ProcessResult(0, 0, '', '');
            },
          ),
        ),
      ],
    );
    expect(find.byType(CodeEditor), findsOneWidget);
    expect(find.byType(OfficeEditorDialog), findsNothing);
    expect(launcherCalls, 0);
    expect(_textController(tester).text, contains('ASCII notes'));
    expect(fixture.cloud.writes, isEmpty);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.takeException(), isNull);
  });

  testWidgets('F4 keeps unknown binary files in the hex editor', (
    tester,
  ) async {
    final cloud = _Cloud()
      ..put('/capture.dat', <int>[0, 1, 2, 3, 0, 255, 254, 0]);
    await _open(
      tester,
      filename: 'capture.dat',
      cloud: cloud,
      waitForReady: false,
    );
    await _pumpUntil(
      tester,
      () => find.byType(HexEditor).evaluate().isNotEmpty,
    );
    expect(find.byType(HexEditor), findsOneWidget);
    expect(find.byType(CodeEditor), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Ctrl/Cmd+S saves from the code surface', (tester) async {
    final fixture = await _open(tester);
    await tester.tap(find.byType(CodeEditor));
    await tester.pump();
    _textController(tester).text = 'two';
    await tester.pumpAndSettle();
    expect(find.text('Modified'), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump(const Duration(milliseconds: 100));
    await _pumpUntil(tester, () => fixture.cloud.writes.isNotEmpty);
    expect(utf8.decode(fixture.cloud.files['/note.txt']!), 'two');
    expect(find.text('Modified'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Cmd+S saves from the code surface through the fork override', (
    tester,
  ) async {
    final fixture = await _open(tester);
    await tester.tap(find.byType(CodeEditor));
    await tester.pump();
    _textController(tester).text = 'four';
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await _pumpUntil(tester, () => fixture.cloud.writes.isNotEmpty);
    expect(utf8.decode(fixture.cloud.files['/note.txt']!), 'four');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Cmd/Ctrl+S saves while the find panel owns focus', (
    tester,
  ) async {
    final fixture = await _open(tester);
    tester
        .widget<CodeEditor>(find.byType(CodeEditor))
        .focusNode!
        .requestFocus();
    await tester.pump();
    _textController(tester).text = 'three';
    await tester.pumpAndSettle();

    // Open Find and put the query field in the focus chain.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(CodeEditorFindPanel), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byType(CodeEditorFindPanel),
        matching: find.byType(TextField),
      ),
      'three',
    );
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await _pumpUntil(tester, () => fixture.cloud.writes.isNotEmpty);
    expect(utf8.decode(fixture.cloud.files['/note.txt']!), 'three');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Ctrl/Cmd+W closes through the unsaved-changes guard', (
    tester,
  ) async {
    final fixture = await _open(tester);
    _textController(tester).text = 'two';
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(find.text('Discard'), findsOneWidget);
    await tester.tap(find.text('Discard'));
    await _pumpUntil(tester, () => fixture.closed.isCompleted);
    expect(fixture.cloud.writes, isEmpty);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('Alt+Z toggles word wrap and F3 moves through matches', (
    tester,
  ) async {
    await _open(tester);
    final controller = _textController(tester);
    tester
        .widget<CodeEditor>(find.byType(CodeEditor))
        .focusNode!
        .requestFocus();
    controller.text = 'alpha\nbeta\nalpha';
    await tester.pumpAndSettle();
    expect(
      tester.widget<CodeEditor>(find.byType(CodeEditor)).wordWrap,
      isFalse,
    );

    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    expect(tester.widget<CodeEditor>(find.byType(CodeEditor)).wordWrap, isTrue);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    final findController = tester
        .widget<CodeEditor>(find.byType(CodeEditor))
        .findController!;
    await tester.enterText(
      find.descendant(
        of: find.byType(CodeEditorFindPanel),
        matching: find.byType(TextField),
      ),
      'alpha',
    );
    await _pumpUntil(
      tester,
      () => (findController.value?.result?.matches.length ?? 0) == 2,
    );
    final first = findController.value!.result!.index;

    await tester.sendKeyEvent(LogicalKeyboardKey.f3);
    await tester.pumpAndSettle();
    expect(findController.value!.result!.index, isNot(first));

    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}
