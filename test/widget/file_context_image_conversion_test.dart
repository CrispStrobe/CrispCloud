import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/widgets/file_context_menu.dart';
import 'package:crisp_cloud/widgets/gallery_export_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/workspace_fixture.dart';

void main() {
  const actionLabel = 'Kopien konvertieren / skalieren';

  Future<PanelNotifier> openMenu(
    WidgetTester tester, {
    required List<String> selected,
    required String clicked,
  }) async {
    final harness = await WorkspaceTestHarness.create();
    addTearDown(harness.dispose);
    final panel = harness.container.read(panelProvider(PanelSide.remote));
    harness.cloud.put('/first.HEIC', [1]);
    harness.cloud.put('/second.heif', [2]);
    harness.cloud.put('/notes.txt', [3]);
    await panel.refresh();
    FileItem row(String name) =>
        panel.files!.firstWhere((file) => file.name == name);
    for (final name in selected) {
      panel.toggleSelection(row(name), ctrlKey: true);
    }
    expect(panel.selection.map((file) => file.name), unorderedEquals(selected));

    tester.view.physicalSize = const Size(1100, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          locale: const Locale('de'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => showFileContextMenu(
                  context,
                  ref,
                  PanelSide.remote,
                  row(clicked),
                  const Offset(24, 24),
                ),
                child: const Text('Open file menu'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open file menu'));
    await tester.pumpAndSettle();
    return panel;
  }

  final exportAction = find.text(actionLabel);
  final exportDialog = find.byType(GalleryExportDialog);

  testWidgets('a single HEIC file can be converted from the file menu', (
    tester,
  ) async {
    await openMenu(tester, selected: ['second.heif'], clicked: 'first.HEIC');
    await tester.ensureVisible(exportAction);
    await tester.tap(exportAction);
    await tester.pumpAndSettle();
    final dialog = tester.widget<GalleryExportDialog>(exportDialog);
    expect(dialog.requests.single.path, '/first.HEIC');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('the batch uses the HEIC and HEIF rows captured by the menu', (
    tester,
  ) async {
    final panel = await openMenu(
      tester,
      selected: ['first.HEIC', 'second.heif'],
      clicked: 'first.HEIC',
    );
    panel.clearSelection();
    panel.toggleSelection(
      panel.files!.firstWhere((file) => file.name == 'notes.txt'),
    );
    await tester.ensureVisible(exportAction);
    await tester.tap(exportAction);
    await tester.pumpAndSettle();
    final dialog = tester.widget<GalleryExportDialog>(exportDialog);
    expect(
      dialog.requests.map((request) => request.path),
      unorderedEquals(['/first.HEIC', '/second.heif']),
    );
    expect(dialog.requests.every((request) => request.isRemote), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('mixed image and non-image selections hide the action', (
    tester,
  ) async {
    await openMenu(
      tester,
      selected: ['first.HEIC', 'notes.txt'],
      clicked: 'first.HEIC',
    );
    expect(exportAction, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
