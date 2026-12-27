import 'dart:async';
import 'dart:io';

import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/services/file_operation_options.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/services/local_file_service_native.dart';
import 'package:crisp_cloud/services/rename_batch_store.dart';
import 'package:crisp_cloud/widgets/file_operation_quick_start.dart';
import 'package:crisp_cloud/widgets/file_selection_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/workspace_fixture.dart';
import '../support/workflow_fake_client.dart';

// Read real temporary files without prompting for a platform directory grant.
class _FixtureLocal extends DesktopFileService {
  _FixtureLocal(String initial) {
    currentPath = initial;
  }

  @override
  String get grantedBasePath => currentPath;

  @override
  Future<String> getInitialPath() async => currentPath;
}

// Queue completion precedes the final pane refresh. Keep the fixture alive
// until the local listing has published its replacement metadata.
Future<void> _waitForRefresh(
  PanelNotifier pane,
  PanelFileOrigin previous,
) async {
  final done = Completer<void>();
  void check() {
    if (!done.isCompleted &&
        !pane.isLoading &&
        pane.hasVerifiedDirectoryListing &&
        !identical(pane.captureCurrentOrigin(), previous)) {
      done.complete();
    }
  }

  pane.addListener(check);
  try {
    check();
    await done.future.timeout(const Duration(seconds: 10));
  } finally {
    pane.removeListener(check);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory left;
  late Directory right;
  late LocalFileService local;
  late ProviderContainer container;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    left = await Directory.systemTemp.createTemp('move_cursor_left_');
    right = await Directory.systemTemp.createTemp('move_cursor_right_');
    await File(p.join(left.path, 'a.txt')).writeAsString('payload');
    local = _FixtureLocal(left.path);
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(
          (_) => WorkspaceTestAuth(WorkflowFakeClient()),
        ),
        localFileServiceProvider.overrideWithValue(local),
        renameBatchStoreProvider.overrideWithValue(MemoryRenameBatchStore()),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    for (final dir in [left, right]) {
      if (await dir.exists()) await dir.delete(recursive: true);
    }
  });

  testWidgets('an F6 move leaves the cursor bar on the arrived file', (
    tester,
  ) async {
    final sourcePanel = container.read(panelProvider(PanelSide.local));
    final targetPanel = container.read(panelProvider(PanelSide.remote));
    await tester.runAsync(() async {
      await sourcePanel.navigateToPath(left.path);
      await targetPanel.navigateToPath(
        right.path,
        origin: targetPanel.captureLocalClipboardOrigin(right.path),
      );
    });

    late BuildContext hostContext;
    late WidgetRef hostRef;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Consumer(
            builder: (context, ref, _) {
              hostContext = context;
              hostRef = ref;
              return const Scaffold(body: SizedBox.shrink());
            },
          ),
        ),
      ),
    );

    final source = File(p.join(left.path, 'a.txt'));
    final target = File(p.join(right.path, 'a.txt'));
    await tester.runAsync(() async {
      final file = sourcePanel.files!.firstWhere(
        (file) => file.name == 'a.txt',
      );
      sourcePanel.setCursorOnly(file);
      unawaited(
        startFileOperationDirect(hostContext, hostRef, PanelSide.local, [
          file,
        ], kind: FileOperationKind.move),
      );
      for (var pass = 0; pass < 400; pass++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        if (target.existsSync() && !source.existsSync()) break;
      }
      expect(target.existsSync(), isTrue);
      expect(source.existsSync(), isFalse);
      // The queue refreshes both panes and reveals the arrived row afterwards.
      for (var pass = 0; pass < 400; pass++) {
        if (targetPanel.cursorItem?.name == 'a.txt') break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump();

    expect(targetPanel.cursorItem?.name, 'a.txt');
    expect(targetPanel.selection, isEmpty, reason: 'the cursor is not a mark');
    expect(
      sourcePanel.cursorItem?.name,
      isNot('a.txt'),
      reason: 'the moved row is gone from the source pane',
    );
  });

  Future<void> mountSelection(WidgetTester tester, FileItem row) =>
      tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: FileSelectionBar(side: PanelSide.remote, selection: {row}),
            ),
          ),
        ),
      );

  testWidgets('selection bar uploads a folder after swapping panes', (
    tester,
  ) async {
    final localPane = container.read(panelProvider(PanelSide.remote));
    final cloudPane = container.read(panelProvider(PanelSide.local));
    final cloud = container.read(authProvider).client as WorkflowFakeClient;
    late TransferNotifier queue;
    await tester.runAsync(() async {
      final folder = await Directory(p.join(left.path, 'folder')).create();
      await File(p.join(folder.path, 'a.txt')).writeAsString('payload');
      await cloudPane.navigateToPath(left.path);
      await localPane.refresh();
      expect(await cloudPane.swapViewWith(localPane), isTrue);
      queue = container.read(transferProvider);
      await queue.ready;
    });
    final folder = localPane.files!.singleWhere(
      (file) => file.name == 'folder',
    );
    await mountSelection(tester, folder);
    expect(find.byIcon(Icons.download), findsNothing);
    await tester.runAsync(() async {
      final previous = localPane.captureCurrentOrigin();
      await tester.tap(find.byIcon(Icons.upload));
      await _waitForRefresh(localPane, previous);
      for (var i = 0; i < 500 && cloudPane.cursorItem?.name != 'folder'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump();
    expect(queue.savedJobs.single.isFinished, isTrue);
    expect(cloud.files['/folder/a.txt'], 'payload'.codeUnits);
    expect(cloudPane.cursorItem?.name, 'folder');
  });

  testWidgets(
    'selection bar downloads use the journal and leave a conflicting file untouched',
    (tester) async {
      final remote = container.read(panelProvider(PanelSide.remote));
      final target = container.read(panelProvider(PanelSide.local));
      late TransferNotifier queue;
      final cloud = container.read(authProvider).client as WorkflowFakeClient;
      cloud.put('/a.txt', [1, 2, 3]);
      await tester.runAsync(() async {
        await target.navigateToPath(left.path);
        await remote.refresh();
        queue = container.read(transferProvider);
        await queue.ready;
      });
      final row = remote.files!.firstWhere((file) => file.name == 'a.txt');
      await mountSelection(tester, row);
      await tester.runAsync(() async {
        await tester.tap(find.byIcon(Icons.download));
        for (var i = 0; i < 300 && queue.operations.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(queue.savedJobs.single.ready, isTrue);
      });
      // Admission precedes the asynchronous destination check. Allow real
      // filesystem I/O to finish between frames until the prompt appears.
      for (
        var i = 0;
        i < 200 && find.byType(AlertDialog).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(File(p.join(left.path, 'a.txt')).readAsStringSync(), 'payload');
      final previous = target.captureCurrentOrigin();
      await tester.tap(find.text('Cancel operation'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await _waitForRefresh(target, previous);
      });
      expect(queue.operations.single.isCancelled, isTrue);
      expect(File(p.join(left.path, 'a.txt')).readAsStringSync(), 'payload');
    },
  );
}
