import 'dart:async';
import 'dart:io';

import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/services/file_operation_options.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/services/rename_batch_store.dart';
import 'package:crisp_cloud/widgets/file_operation_quick_start.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/workspace_fixture.dart';
import '../support/workflow_fake_client.dart';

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
    local = LocalFileService()..currentPath = left.path;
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
        startFileOperationDirect(
          hostContext,
          hostRef,
          PanelSide.local,
          [file],
          kind: FileOperationKind.move,
        ),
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
}
