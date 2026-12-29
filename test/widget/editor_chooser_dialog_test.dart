import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/widgets/editor_chooser_dialog.dart';
import 'package:crisp_cloud/widgets/file_context_menu.dart';

import '../support/workspace_fixture.dart';

class _Local extends Fake
    implements LocalFileService, LocalDirectorySnapshotReader {
  _Local(this.grantedBasePath) : currentPath = grantedBasePath;

  @override
  String currentPath;

  @override
  final String grantedBasePath;

  @override
  Future<String> getInitialPath() async => currentPath;

  @override
  Future<String> getSafeFallbackDirectory() async => currentPath;

  @override
  Future<List<FileSystemEntity>?> listDirectory(String directory) =>
      Directory(directory).list(followLinks: false).toList();

  @override
  Future<List<FileSystemEntity>?> listDirectorySnapshot(String directory) =>
      listDirectory(directory);

  @override
  Future<bool> hasAccessToPath(String path) async => true;

  @override
  Future<void> refresh() async {}
}

void main() {
  testWidgets(
    "PDF chooser offers both PDF editors alongside generic fallbacks",
    (tester) async {
      await _expectAllEditors(tester, "sample.pdf", pdf: true);
    },
  );
  for (final name in <String>['Info.plist', 'server.crt', 'blob.bin']) {
    testWidgets('$name offers text, hex and system editors', (tester) async {
      await _expectAllEditors(tester, name);
    });
  }
  testWidgets(
    'native text edit keeps the system preference and the F4 action',
    (tester) async {
      await _expectAllEditors(tester, 'readme.txt', preferSystem: true);
    },
  );
}

Future<void> _expectAllEditors(
  WidgetTester tester,
  String name, {
  bool pdf = false,
  bool preferSystem = false,
}) async {
  final directory = Directory.systemTemp.createTempSync('editor-chooser-');
  addTearDown(() => directory.deleteSync(recursive: true));
  File('${directory.path}/$name').writeAsStringSync('data');
  final harness = (await tester.runAsync(() async {
    final harness = await WorkspaceTestHarness.create(
      extraOverrides: [
        localFileServiceProvider.overrideWithValue(_Local(directory.path)),
      ],
    );
    addTearDown(harness.dispose);
    final panel = harness.container.read(panelProvider(PanelSide.local));
    await panel.navigateToPath(
      directory.path,
      origin: panel.captureLocalClipboardOrigin(directory.path),
    );
    return harness;
  }))!;
  if (preferSystem) {
    await tester.runAsync(() async {
      final preference = harness.container.read(
        preferExternalEditorProvider.notifier,
      );
      await Future<void>.delayed(Duration.zero);
      await preference.setValue(true);
    });
  }
  final panel = harness.container.read(panelProvider(PanelSide.local));
  final file = panel.files!.singleWhere((file) => file.name == name);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: harness.container,
      child: MaterialApp(
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => ElevatedButton(
              onPressed: () {
                if (preferSystem) {
                  showFileContextMenu(
                    context,
                    ref,
                    PanelSide.local,
                    file,
                    const Offset(50, 30),
                  );
                } else {
                  showEditorChooser(context, ref, file, PanelSide.local);
                }
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();

  if (preferSystem) {
    final systemEditor = find.text('Edit (System Editor)');
    final builtIn = find.text('Edit (Built-in)');
    expect(systemEditor, findsOneWidget);
    expect(builtIn, findsOneWidget);
    expect(
      tester.getTopLeft(systemEditor).dy,
      lessThan(tester.getTopLeft(builtIn).dy),
    );
    expect(find.text('F4'), findsOneWidget);
    await tester.tap(find.text('Edit with…'));
    await tester.pumpAndSettle();
  }
  expect(find.text('Edit with…'), findsOneWidget);
  if (pdf) {
    expect(find.text('CrispCloud PDF Editor'), findsOneWidget);
    expect(find.text('CrispOffice PDF editor'), findsOneWidget);
  }
  expect(find.text('Edit as Text'), findsOneWidget);
  expect(find.text('Edit as Hex'), findsOneWidget);
  expect(
    find.text('Edit (System Editor)'),
    preferSystem ? findsNothing : findsOneWidget,
  );

  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}
