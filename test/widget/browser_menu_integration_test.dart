import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';

import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/models/browser_menu_layout.dart';
import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/providers/browser_menu_provider.dart';
import 'package:crisp_cloud/providers/custom_command_provider.dart';
import 'package:crisp_cloud/providers/external_comparison_provider.dart';
import 'package:crisp_cloud/providers/external_remote_editing_provider.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/screens/file_browser_screen.dart';
import 'package:crisp_cloud/widgets/windows_platform_menu_bar.dart';
import 'package:crisp_cloud/screens/screen_dialogs.dart';
import 'package:crisp_cloud/services/distribution_capabilities.dart';
import 'package:crisp_cloud/services/document_fonts.dart';
import 'package:crisp_cloud/services/browser_menu_store.dart';
import 'package:crisp_cloud/services/code_editor_menu.dart';
import 'package:crisp_cloud/services/custom_toolbar_command_service.dart';
import 'package:crisp_cloud/services/external_comparison_service.dart';
import 'package:crisp_cloud/services/external_remote_editing_service.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:crisp_cloud/services/sync_database.dart';
import 'package:crisp_cloud/services/sync_engine.dart';
import 'package:crisp_cloud/services/terminal_menu.dart';
import 'package:crisp_cloud/services/transfer_journal.dart';
import 'package:crisp_cloud/services/transfer_journal_storage.dart';
import 'package:crisp_cloud/providers/status_notice_provider.dart';
import 'package:crisp_cloud/widgets/app_scaffold_messenger.dart';
import 'package:crisp_cloud/widgets/configurable_browser_menu.dart';
import 'package:crisp_cloud/widgets/operations_panel.dart';
import 'package:crisp_cloud/widgets/help_guide_dialog.dart';
import 'package:crisp_cloud/widgets/external_comparison_dialog.dart';
import 'package:crisp_cloud/widgets/external_editing_dialog.dart';
import 'package:crisp_cloud/widgets/drive_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/browser_menu_storage.dart';
import '../support/external_drop_fixture.dart';
import '../support/external_comparison_fixture.dart';
import '../support/external_edit_fakes.dart';

class _Local extends Fake implements LocalFileService {
  @override
  String currentPath = '/landing';
  @override
  String get grantedBasePath => '/landing';
  @override
  Future<String> getInitialPath() async => currentPath;
  @override
  Future<String> getSafeFallbackDirectory() async => currentPath;
  @override
  Future<List<FileSystemEntity>?> listDirectory(String path) async => [];
  @override
  Future<bool> hasAccessToPath(String path) async => true;
  @override
  Future<void> refresh() async {}
}

class _Auth extends DropTestAuth {
  _Auth() : super(DropTestCloud('menu-account'));
  @override
  bool get isEncryptionEnabled => false;
}

class _Sync extends SyncNotifier {
  _Sync(super.ref, super.database) : super.forTesting();
  @override
  bool get isSyncing => false;
  @override
  SyncResult? get lastResult => null;
  @override
  List<SyncPair> get pairs => const [];
  @override
  String? get currentPairName => null;
}

void main() {
  late ProviderContainer container;
  late BrowserMenuStore menus;
  late SyncDatabase database;
  late List<DriveEntry> drives;
  setUp(() async {
    drives = const [];
    SharedPreferences.setMockInitialValues({});
    menus = BrowserMenuStore(storage: MemoryBrowserMenuStorage());
    await menus.ready;
    final commands = CustomToolbarCommandService();
    await commands.load();
    database = SyncDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith((_) => _Auth()),
        localFileServiceProvider.overrideWithValue(_Local()),
        secureStorageProvider.overrideWithValue(InMemorySecureStorage()),
        browserMenuStoreProvider.overrideWith((_) => menus),
        customToolbarCommandServiceProvider.overrideWith((_) => commands),
        externalComparisonServiceProvider.overrideWith(
          (_) => ExternalComparisonService(
            host: ComparisonHost(),
            staging: ComparisonMemoryStages(),
          ),
        ),
        externalRemoteEditingServiceProvider.overrideWith(
          (_) => ExternalRemoteEditingService(staging: FakeEditStagingStore()),
        ),
        transferJournalProvider.overrideWithValue(
          TransferJournal(MemoryTransferJournalStorage()),
        ),
        syncProvider.overrideWith((ref) => _Sync(ref, database)),
        drivesProvider.overrideWith((_) async => drives),
      ],
    );
    await container.read(transferProvider).ready;
    await container.read(panelProvider(PanelSide.local)).refresh();
    await container.read(panelProvider(PanelSide.remote)).refresh();
  });
  tearDown(() {
    container.dispose();
  });

  Future<void> mount(
    WidgetTester tester, {
    Size size = const Size(1250, 950),
    TransitionBuilder? builder,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: builder,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const FileBrowserScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('View pins real JPEG and DOC previews side by side', (
    tester,
  ) async {
    await tester.runAsync(DocumentFonts.ensureRegistered);
    final cloud = (container.read(authProvider) as _Auth).client;
    cloud.put('/pane-image.jpg', img.encodeJpg(img.Image(width: 8, height: 8)));
    cloud.put(
      '/pane-document.doc',
      File('test/fixtures/word_native/formatting.doc').readAsBytesSync(),
    );
    final panel = container.read(panelProvider(PanelSide.remote));
    await panel.refresh();
    await mount(tester, size: const Size(1440, 960));

    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    Future<void> open(String name) async {
      await tester.tap(find.text(name));
      // Let the file row resolve its single-tap gesture before opening View.
      await tester.pump(const Duration(milliseconds: 350));
      expect(panel.cursorItem?.name, name);
      expect(container.read(activePanelProvider), PanelSide.remote);
      expect(panel.originForOperation(panel.cursorItem!), isNotNull);
      await tap(find.byKey(const ValueKey('file-action-view')));
      expect(find.byTooltip('Pin viewer to a pane'), findsOneWidget);
    }

    Future<void> choose(String label) async {
      await tap(find.byKey(const ValueKey('viewer-pane-menu')).last);
      await tap(
        find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate(
            (widget) => widget is PopupMenuItem<Object>,
          ),
        ),
      );
    }

    try {
      await open('pane-image.jpg');
      final photo = find.byWidgetPredicate(
        (widget) =>
            widget is Image &&
            widget.image is ResizeImage &&
            (widget.image as ResizeImage).imageProvider is MemoryImage,
      );
      expect(photo, findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byKey(const ValueKey('viewer-pane-menu')),
        ),
        findsOneWidget,
      );
      await choose('Pin to left pane');
      await open('pane-document.doc');
      expect(find.byType(HtmlWidget), findsOneWidget);
      await choose('Pin to right pane');
      expect(photo, findsOneWidget);
      expect(find.byType(HtmlWidget), findsOneWidget);
      expect(
        tester.getCenter(photo).dx,
        lessThan(tester.getCenter(find.byType(HtmlWidget)).dx),
      );
      await choose('Swap pinned viewers');
      expect(
        tester.getCenter(photo).dx,
        greaterThan(tester.getCenter(find.byType(HtmlWidget)).dx),
      );
      await choose('Focus viewer');
      expect(photo, findsOneWidget);
      expect(find.byType(HtmlWidget), findsNothing);
      await choose('Restore split view');
      expect(find.byType(HtmlWidget), findsOneWidget);
      expect(cloud.downloads, ['/pane-image.jpg', '/pane-document.doc']);

      tester.view.physicalSize = const Size(360, 800);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('viewer-pane-menu')), findsOneWidget);
      await choose('Swap pinned viewers');
      expect(find.byKey(const ValueKey('viewer-pane-menu')), findsOneWidget);
      await choose('Focus viewer');
      await choose('Restore split view');
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('Refresh All updates the shared drive inventory', (tester) async {
    await mount(tester);
    expect(await container.read(drivesProvider.future), isEmpty);
    const mounted = DriveEntry(
      path: '/Volumes/New',
      label: 'New',
      icon: Icons.storage,
    );
    drives = const [mounted];
    final menu = tester.widget<ConfigurableBrowserMenu>(
      find.byType(ConfigurableBrowserMenu),
    );
    menu.commands['workflow:refreshAll']!.onSelected!();
    await tester.pumpAndSettle();

    expect(await container.read(drivesProvider.future), [mounted]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('iPhone has one toolbar menu with access to the drawer', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await mount(tester, size: const Size(390, 844));

    final menu = find.byKey(const ValueKey('browser-menu-compact'));
    expect(find.byIcon(Icons.menu), findsOneWidget);
    expect(
      find.descendant(of: find.byType(AppBar), matching: menu),
      findsOneWidget,
    );
    expect(find.byType(DrawerButton), findsNothing);

    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('browser-menu-controls')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('browser-menu-open-drawer')));
    await tester.pumpAndSettle();
    expect(
      tester.state<ScaffoldState>(find.byType(Scaffold).first).isDrawerOpen,
      isTrue,
    );
    // Flutter checks debug overrides before addTearDown callbacks run.
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'every default menu command resolves to the real screen registry',
    (tester) async {
      await mount(tester);
      final widget = tester.widget<ConfigurableBrowserMenu>(
        find.byType(ConfigurableBrowserMenu),
      );
      final unknown = widget.layout.nodes.where(
        (node) =>
            node.commandId != null &&
            browserCommandAllowed(node.commandId) &&
            !widget.commands.containsKey(node.commandId),
      );
      expect(unknown.map((node) => node.commandId), isEmpty);
      expect(
        widget.commands.keys.where((id) => !browserCommandAllowed(id)),
        isEmpty,
      );
      expect(
        widget.fixedCommands.map((entry) => entry.id),
        containsAll([
          'settings',
          'transferRecovery',
          'trashRecovery',
          'renameRecovery',
          'integrityRecovery',
          'customize',
          'reset',
          'userGuide',
        ]),
      );
      final panel = container.read(panelProvider(PanelSide.local));
      final before = panel.tabs.length;
      final captured = widget.commands['action:newTab']!.onSelected!;
      captured();
      await tester.pumpAndSettle();
      expect(panel.tabs.length, before + 1);
      final context = tester.element(find.byType(FileBrowserScreen));
      showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(content: TextField(autofocus: true)),
      );
      await tester.pumpAndSettle();
      captured();
      expect(
        panel.tabs.length,
        before + 1,
        reason: 'An already captured menu callback cannot steal a modal editor key.',
      );
      Navigator.of(tester.element(find.byType(AlertDialog))).pop();
      await tester.pumpAndSettle();
      widget.fixedCommands
          .firstWhere((entry) => entry.id == 'userGuide')
          .onSelected!();
      await tester.pumpAndSettle();
      expect(find.byType(HelpGuideDialog), findsOneWidget);
      expect(
        find.byKey(const ValueKey('help-content-en-getting-started')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('help-close')));
      await tester.pumpAndSettle();
      showKeyboardShortcutsHelp(context);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('keyboard-help-user-guide')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('help-content-en-keyboard-shortcuts')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('help-close')));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(AlertDialog))).pop();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'external comparison routes open settings and preserve modal ownership',
    (tester) async {
      final service = container.read(externalComparisonServiceProvider);
      await service.ready;
      await mount(tester);
      final menu = tester.widget<ConfigurableBrowserMenu>(
        find.byType(ConfigurableBrowserMenu),
      );
      if (!currentDistribution.canUseExternalTools) {
        expect(
          menu.commands.containsKey('workflow:externalComparisonTools'),
          isFalse,
        );
        expect(menu.commands.containsKey('workflow:externalCompare'), isFalse);
        return;
      }
      final openSettings =
          menu.commands['workflow:externalComparisonTools']!.onSelected!;
      openSettings();
      await tester.pumpAndSettle();
      expect(find.byType(ExternalComparisonDialog), findsOneWidget);
      expect(
        tester
            .widget<ExternalComparisonDialog>(
              find.byType(ExternalComparisonDialog),
            )
            .pair,
        isNull,
      );
      openSettings();
      await tester.pumpAndSettle();
      expect(find.byType(ExternalComparisonDialog), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Close').last);
      await tester.pumpAndSettle();
      final refreshed = tester.widget<ConfigurableBrowserMenu>(
        find.byType(ConfigurableBrowserMenu),
      );
      refreshed.commands['workflow:externalCompare']!.onSelected!();
      await tester.pumpAndSettle();
      final dialog = tester.widget<ExternalComparisonDialog>(
        find.byType(ExternalComparisonDialog),
      );
      expect(dialog.pair, isNull);
      expect(dialog.initialError, isA<ExternalComparisonException>());
      expect((service.host as ComparisonHost).launches, isEmpty);
      expect(service.sessions, isEmpty);
    },
  );

  testWidgets(
    'external editing settings own the modal and missing sources cannot stage or publish',
    (tester) async {
      final service = container.read(externalRemoteEditingServiceProvider);
      await mount(tester);
      final menu = tester.widget<ConfigurableBrowserMenu>(
        find.byType(ConfigurableBrowserMenu),
      );
      if (!currentDistribution.canUseExternalTools) {
        expect(
          menu.commands.containsKey('workflow:externalEditingSessions'),
          isFalse,
        );
        expect(menu.commands.containsKey('workflow:externalEdit'), isFalse);
        return;
      }
      final openSettings =
          menu.commands['workflow:externalEditingSessions']!.onSelected!;
      openSettings();
      await tester.pumpAndSettle();
      expect(find.byType(ExternalEditingDialog), findsOneWidget);
      expect(
        tester
            .widget<ExternalEditingDialog>(find.byType(ExternalEditingDialog))
            .source,
        isNull,
      );
      openSettings();
      await tester.pumpAndSettle();
      expect(find.byType(ExternalEditingDialog), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('external-editing-close')));
      await tester.pumpAndSettle();
      final refreshed = tester.widget<ConfigurableBrowserMenu>(
        find.byType(ConfigurableBrowserMenu),
      );
      refreshed.commands['workflow:externalEdit']!.onSelected!();
      await tester.pumpAndSettle();
      final dialog = tester.widget<ExternalEditingDialog>(
        find.byType(ExternalEditingDialog),
      );
      expect(dialog.source, isNull);
      expect(dialog.initialError, isA<ExternalEditException>());
      expect(service.sessions, isEmpty);
      expect((service.staging as FakeEditStagingStore).bundles, isEmpty);
    },
  );

  testWidgets(
    'archive recovery is reachable from an ordinary folder and keeps modal input ownership',
    (tester) async {
      await mount(tester);
      final menu = tester.widget<ConfigurableBrowserMenu>(
        find.byType(ConfigurableBrowserMenu),
      );
      final openRecovery =
          menu.commands['workflow:archiveRecovery']!.onSelected!;
      openRecovery();
      await tester.pumpAndSettle();
      expect(find.text('Archive publication recovery'), findsOneWidget);
      expect(
        find.text('No unfinished archive publication for this account.'),
        findsOneWidget,
      );
      openRecovery();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Close').last);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets('Alt+M, Down, Enter selects a group as in Double Commander', (
    tester,
  ) async {
    await mount(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM, character: 'm');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    final first = find.widgetWithText(MenuItemButton, 'Select group…');
    expect(first, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(first, findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('F10 opens the first main menu', (tester) async {
    await mount(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('browser-menu-entry-default-0')),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('browser-menu-entry-default-0')),
      findsNothing,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('the menu key opens the folder menu in an empty pane', (
    tester,
  ) async {
    await mount(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pumpAndSettle();
    expect(find.text('Select group…'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('text notices use the status bar and keep their action', (
    tester,
  ) async {
    await mount(
      tester,
      builder: (_, child) =>
          AppScaffoldMessenger(useStatusBar: true, child: child!),
    );
    var undone = 0;
    final messenger = ScaffoldMessenger.of(
      tester.element(find.byType(ConfigurableBrowserMenu)),
    );
    messenger.showSnackBar(
      SnackBar(
        content: const Text('Folder "a" created'),
        action: SnackBarAction(label: 'Undo', onPressed: () => undone++),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final notice = find.byKey(const ValueKey('status-notice'));
    expect(
      find.descendant(of: notice, matching: find.text('Folder "a" created')),
      findsOneWidget,
    );
    expect(tester.getSize(find.byType(SnackBar)).height, lessThan(2));
    messenger.showSnackBar(const SnackBar(content: Text('Second')));
    await tester.pumpAndSettle();
    expect(find.text('Folder "a" created'), findsNothing);
    expect(find.text('Second'), findsOneWidget);
    messenger.showSnackBar(
      SnackBar(
        content: const Text('Third'),
        action: SnackBarAction(label: 'Undo', onPressed: () => undone++),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('status-notice-action')));
    await tester.pumpAndSettle();
    expect(undone, 1);
    expect(notice, findsNothing);

    messenger.showSnackBar(const SnackBar(content: Text('Expires')));
    await tester.pumpAndSettle();
    expect(find.text('Expires'), findsOneWidget);
    await tester.pump(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(notice, findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('the queue opens from the status bar and closes with Escape', (
    tester,
  ) async {
    await mount(tester);
    expect(find.byType(OperationsPanel), findsNothing);
    container.read(operationsPanelOpenProvider.notifier).state = true;
    await tester.pumpAndSettle();
    expect(find.byType(OperationsPanel), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(OperationsPanel), findsNothing);
    container.read(operationsPanelOpenProvider.notifier).state = true;
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('status-queue-toggle')));
    await tester.pumpAndSettle();
    expect(find.byType(OperationsPanel), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Windows keeps one menu row when the toolbar is hidden', (
    tester,
  ) async {
    await mount(tester);
    final menu = find.byType(ConfigurableBrowserMenu);
    expect(menu, findsOneWidget);
    expect(tester.widget<ConfigurableBrowserMenu>(menu).inToolbar, isTrue);
    expect(
      find.ancestor(of: menu, matching: find.byType(AppBar)),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('browser-menu-toolbar')), findsOneWidget);
    expect(find.byType(PlatformMenuBar), findsNothing);

    await container.read(topToolbarVisibleProvider.notifier).setVisible(false);
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(ConfigurableBrowserMenu), findsOneWidget);
    expect(find.byKey(const ValueKey('browser-menu-toolbar')), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Windows editor and terminal replace browser menus', (
    tester,
  ) async {
    await mount(tester);
    CodeEditorMenuAction? editorAction;
    container
        .read(codeEditorMenuProvider.notifier)
        .state = CodeEditorMenuActions(
      perform: (action) => editorAction = action,
      canSave: true,
      canUndo: true,
      canRedo: true,
      hasSelection: true,
      canReload: true,
      canHighlight: true,
    );
    await tester.pumpAndSettle();
    expect(find.byType(ConfigurableBrowserMenu), findsNothing);
    expect(find.byType(WindowsPlatformMenuBar), findsOneWidget);
    expect(
      find.byKey(const ValueKey('windows-context-menu-Help')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('windows-context-menu-File')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('windows-context-item-Save')));
    await tester.pumpAndSettle();
    expect(editorAction, CodeEditorMenuAction.save);

    container.read(codeEditorMenuProvider.notifier).state = null;
    TerminalMenuAction? terminalAction;
    container.read(terminalMenuProvider.notifier).state = TerminalMenuActions(
      owner: Object(),
      perform: (action) => terminalAction = action,
      canCopy: true,
      canPaste: true,
      canDisconnect: true,
    );
    await tester.pumpAndSettle();
    expect(find.byType(ConfigurableBrowserMenu), findsNothing);
    await tester.tap(find.byKey(const ValueKey('windows-context-menu-Edit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('windows-context-item-Paste')));
    await tester.pumpAndSettle();
    expect(terminalAction, TerminalMenuAction.paste);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('native Commands update when a viewer opens and closes', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.menu, (_) async => null);
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.menu, null),
    );
    final cloud = (container.read(authProvider) as _Auth).client;
    cloud.put('/preview.txt', [65, 66, 67, 10]);
    await container.read(panelProvider(PanelSide.remote)).refresh();
    await mount(tester);

    bool commandsEnabled() {
      final menus = tester
          .widget<PlatformMenuBar>(find.byType(PlatformMenuBar))
          .menus;
      final commands = menus.whereType<PlatformMenu>().singleWhere(
        (menu) => menu.label == 'Commands',
      );
      return menuEntries(
        commands.menus,
      ).any((item) => item.label == 'Filter files' && item.onSelected != null);
    }

    expect(commandsEnabled(), isTrue);
    await tester.tap(find.text('preview.txt'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const ValueKey('file-action-view')));
    await tester.pumpAndSettle();
    expect(commandsEnabled(), isFalse);
    await tester.tap(find.byTooltip('Close (Esc)'));
    await tester.pumpAndSettle();
    expect(commandsEnabled(), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
    'native code-editor and terminal menus keep ownership over a configured browser layout',
    (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.menu,
        (_) async => null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.menu,
          null,
        ),
      );
      await tester.runAsync(
        () => menus.save(
          BrowserMenuLayout([
            BrowserMenuNode(
              id: 'custom',
              kind: BrowserMenuNodeKind.submenu,
              label: 'Configured browser',
              children: [
                BrowserMenuNode(
                  id: 'copy',
                  kind: BrowserMenuNodeKind.command,
                  commandId: 'action:copy',
                ),
              ],
            ),
          ]),
        ),
      );
      await mount(tester);
      List<PlatformMenuItem> native() =>
          tester.widget<PlatformMenuBar>(find.byType(PlatformMenuBar)).menus;
      expect(
        native().any((menu) => menu.label == 'Configured browser'),
        isTrue,
      );
      CodeEditorMenuAction? editorAction;
      container
          .read(codeEditorMenuProvider.notifier)
          .state = CodeEditorMenuActions(
        perform: (action) => editorAction = action,
        canSave: true,
        canUndo: true,
        canRedo: true,
        hasSelection: true,
        canReload: true,
        canHighlight: true,
      );
      await tester.pumpAndSettle();
      expect(
        native().any((menu) => menu.label == 'Configured browser'),
        isFalse,
      );
      final editorItems = menuEntries(native());
      editorItems.firstWhere((item) => item.label == 'Save').onSelected!();
      expect(editorAction, CodeEditorMenuAction.save);
      expect(
        editorItems.any((item) => item.label == 'Customize menus'),
        isTrue,
      );
      container.read(codeEditorMenuProvider.notifier).state = null;
      TerminalMenuAction? terminalAction;
      container.read(terminalMenuProvider.notifier).state = TerminalMenuActions(
        owner: Object(),
        perform: (action) => terminalAction = action,
        canCopy: true,
        canPaste: true,
        canDisconnect: true,
      );
      await tester.pumpAndSettle();
      expect(
        native().any((menu) => menu.label == 'Configured browser'),
        isFalse,
      );
      menuEntries(native())
          .firstWhere((item) => item.label == 'Paste')
          .onSelected!();
      expect(terminalAction, TerminalMenuAction.paste);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}

Iterable<PlatformMenuItem> menuEntries(List<PlatformMenuItem> entries) sync* {
  for (final entry in entries) {
    yield entry;
    if (entry is PlatformMenu) yield* menuEntries(entry.menus);
    if (entry is PlatformMenuItemGroup) yield* menuEntries(entry.members);
  }
}
