import 'dart:async';

import 'package:crisp_cloud/providers/core_providers.dart';
import 'package:crisp_cloud/models/storage_reference.dart';
import 'package:crisp_cloud/services/code_editor_menu.dart';
import 'package:crisp_cloud/widgets/editor_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

FileReference reference(
  String account, {
  String root = '/',
  String? objectId,
}) => FileReference(
  storage: StorageReference(
    kind: 'remote',
    provider: 'Test',
    accountKey: account,
    root: root,
  ),
  path: '/same.txt',
  objectId: objectId,
);

class _Editor extends ConsumerStatefulWidget {
  const _Editor(this.name, this.saved);
  final String name;
  final void Function(String) saved;
  @override
  ConsumerState<_Editor> createState() => _EditorState();
}

class _EditorState extends ConsumerState<_Editor> {
  final controller = TextEditingController();
  bool canPop = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(codeEditorMenuProvider.notifier).state = CodeEditorMenuActions(
        perform: (_) => widget.saved(controller.text),
        canSave: true,
        canUndo: false,
        canRedo: false,
        hasSelection: false,
        canReload: false,
        canHighlight: false,
      );
    });
  }

  Future<void> close() async {
    final discard =
        controller.text.isEmpty ||
        await showDialog<bool>(
              context: context,
              builder: (context) => AlertDialog(
                title: Text('Discard ${widget.name}?'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Cancel'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Discard'),
                  ),
                ],
              ),
            ) ==
            true;
    if (!discard || !mounted) return;
    setState(() => canPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.pop(context);
    });
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: canPop,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(close());
    },
    child: Scaffold(body: TextField(controller: controller, autofocus: true)),
  );
}

void main() {
  testWidgets(
    'same paths retain independent buffers, menus and guarded close',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: EditorWorkspaceHost(child: Scaffold(body: Text('Browser'))),
          ),
        ),
      );
      final workspace = container.read(editorWorkspaceProvider);
      final saves = <String, String>{};
      final started = <String>[];
      final gates = {'A': Completer<void>(), 'B': Completer<void>()};
      Future<void> open(String account, {String? objectId}) => workspace.open(
        reference: reference(account, objectId: objectId),
        title: 'same.txt',
        sourceLabel: 'Test',
        run: (context) => Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => _Editor(account, (text) {
              started.add(account);
              unawaited(
                gates[account]!.future.then((_) => saves[account] = text),
              );
            }),
          ),
        ),
      );
      final a = open('A');
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'draft A');
      final stale = container.read(codeEditorMenuProvider)!;
      stale.dispatch(CodeEditorMenuAction.save);
      expect(started, ['A']);
      final b = open('B');
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'draft B');
      expect(workspace.tabs, hasLength(2));
      stale.dispatch(CodeEditorMenuAction.save);
      expect(started, ['A']);
      expect(saves, isEmpty);
      container
          .read(codeEditorMenuProvider)!
          .dispatch(CodeEditorMenuAction.save);
      expect(started, ['A', 'B']);
      expect(saves, isEmpty);
      gates['B']!.complete();
      await tester.pump();
      expect(saves, {'B': 'draft B'});
      gates['A']!.complete();
      await tester.pump();
      expect(saves, {'B': 'draft B', 'A': 'draft A'});
      final duplicate = open('A', objectId: 'replacement-id');
      expect(duplicate, same(a));
      await tester.pumpAndSettle();
      expect(workspace.tabs, hasLength(2));
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'draft A',
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(workspace.active, same(workspace.tabs.last));
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'draft B',
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(workspace.active, same(workspace.tabs.first));
      final focus = find.byKey(const ValueKey('editor-focus-tab'));
      final layout = find.byKey(const ValueKey('editor-file-layout'));
      final files = find.byKey(const ValueKey('editor-file-manager'));
      await tester.tap(focus);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Show all editor tabs'), findsOneWidget);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'draft A',
      );
      expect(workspace.tabs, hasLength(2));
      await tester.tap(focus);
      await tester.pumpAndSettle();
      expect(find.byType(ChoiceChip), findsNWidgets(2));

      await tester.tap(layout);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<bool>, 'One pane'),
      );
      await tester.pumpAndSettle();
      expect(container.read(showDualPanelProvider), isFalse);
      expect(find.text('Browser'), findsOneWidget);
      await tester.tap(find.byKey(ObjectKey(workspace.tabs.last)));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'draft B',
      );
      await tester.tap(focus);
      await tester.pumpAndSettle();
      await tester.tap(layout);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<bool>, 'Two panes'),
      );
      await tester.pumpAndSettle();
      expect(container.read(showDualPanelProvider), isTrue);
      expect(workspace.tabs, hasLength(2));
      expect(find.byType(ChoiceChip), findsNWidgets(2));

      await tester.tap(find.byKey(ObjectKey(workspace.tabs.first)));
      await tester.pumpAndSettle();
      await tester.tap(files);
      await tester.pumpAndSettle();
      expect(find.text('Browser'), findsOneWidget);
      expect(container.read(codeEditorMenuProvider), isNull);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(workspace.active, isNull);
      expect(find.text('Browser'), findsOneWidget);
      await tester.tap(find.byKey(ObjectKey(workspace.tabs.first)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('editor-close-tab')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(workspace.tabs, hasLength(2));
      await tester.tap(find.byKey(const ValueKey('editor-close-tab')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      await a;
      expect(workspace.tabs, hasLength(1));
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'draft B',
      );
      await tester.tap(find.byKey(const ValueKey('editor-close-tab')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      await b;
      expect(workspace.tabs, isEmpty);
      expect(find.text('Browser'), findsOneWidget);
      expect(container.read(codeEditorMenuProvider), isNull);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('storage roots are part of duplicate detection', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: EditorWorkspaceHost(child: Scaffold())),
      ),
    );
    final workspace = container.read(editorWorkspaceProvider);
    for (final root in ['/one', '/two']) {
      unawaited(
        workspace.open(
          reference: reference('A', root: root),
          title: 'same.txt',
          sourceLabel: 'Test',
          run: (context) => Navigator.of(context).push<void>(
            MaterialPageRoute(builder: (_) => _Editor(root, (_) {})),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }
    expect(workspace.tabs, hasLength(2));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
