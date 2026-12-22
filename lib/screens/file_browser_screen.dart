import 'package:crisp_link_safety_flutter/crisp_link_safety_flutter.dart';

import '../widgets/external_open_handler.dart';
import '../widgets/document_print_scope.dart';
import '../widgets/document_menus.dart';
import '../widgets/share_actions.dart';
import '../services/document_printing.dart' show printPdfSnapshot, textPrintPdf;
import '../services/file_list_printing.dart';
import '../widgets/new_document_dialog.dart';
import '../services/document_workspace_session.dart';
import '../widgets/document_conversion_dialog.dart';
import '../widgets/document_history_dialog.dart';
import '../l10n/document_workspace_strings.dart';
// screens/file_browser_screen.dart
//
// Main scaffold and layout for the two-panel file browser.
// Keyboard handling, dialogs, and about dialog are in separate files.

import '../l10n/ebook_strings.dart';
import '../widgets/ebook_library_actions.dart';
import '../widgets/directory_selection_actions.dart';
import '../l10n/commander_strings.dart';
import '../l10n/terminal_strings.dart';

import 'dart:async';

import '../l10n/pdf_workspace_strings.dart';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../models/panel_side.dart';
import '../models/file_item.dart';
import '../providers/finder_location_provider.dart';
import '../services/finder_location_service.dart';
import '../providers/status_notice_provider.dart';
import '../providers/providers.dart';
import '../providers/panel_source_provider.dart'
    show fkeyBarVisibleProvider, swapPanelSources;
import '../providers/toolbar_provider.dart' show panelViewModeProvider;
import '../services/platform_diagnostics_service.dart';
import '../services/mac_browser_toolbar.dart';
import '../services/crash_reporting_service.dart' show CrashReport;
import '../services/panel_view_mode_service.dart' show PanelViewMode;
import '../services/panel_source_service.dart';
import '../services/code_editor_menu.dart';
import '../services/office_editor_menu.dart';
import '../services/image_editor_menu.dart';
import '../services/media_editor_menu.dart';
import '../services/pdf_editor_menu.dart';
import '../services/ebook_editor_menu.dart';
import '../services/terminal_menu.dart';
import '../widgets/code_editor_menus.dart';
import '../widgets/image_editor_menus.dart';
import '../widgets/media_editor_menus.dart';
import '../widgets/pdf_editor_menus.dart';
import '../widgets/ebook_editor_menus.dart';
import '../widgets/audit_log_dialog.dart';
import '../widgets/log_viewer_dialog.dart';
import '../widgets/file_panel.dart';
import '../widgets/file_view_selector.dart';
import '../l10n/gallery_strings.dart';
import '../widgets/fkey_bar.dart';
import '../services/fkey_action_service.dart' show FKeyAction;
import '../widgets/operations_panel.dart';
import '../widgets/panel_source_selector.dart';
import '../widgets/panel_splitter.dart';
import '../widgets/preview_pane.dart';
import '../widgets/settings_dialog.dart' show showSettingsDialog;
import '../widgets/search_dialogs.dart' show showFindDialog;
import '../widgets/pattern_selection_dialog.dart';
import '../widgets/file_attributes_dialog.dart';
import '../widgets/file_list_dialog.dart';
import '../widgets/file_collections_dialog.dart';
import '../widgets/rename_history_dialog.dart';
import '../widgets/trash_history_dialog.dart';
import '../widgets/transfer_history_dialog.dart';
import '../widgets/integrity_dialogs.dart';
import '../widgets/integrity_recovery_dialog.dart';
import '../widgets/archive_endpoint_actions.dart';
import '../l10n/archive_endpoint_strings.dart';
import '../l10n/archive_creation_strings.dart';
import '../services/archive_creation_service.dart';
import '../l10n/archive_job_strings.dart';
import '../widgets/archive_creation_dialog.dart';
import '../widgets/archive_jobs_dialog.dart';
import '../widgets/archive_batch_actions.dart';
import '../l10n/archive_batch_integrity_strings.dart';
import '../l10n/archive_zip_recovery_strings.dart';
import '../l10n/archive_png_carving_strings.dart';
import '../widgets/archive_zip_recovery_actions.dart';
import '../widgets/archive_png_carving_actions.dart';
import '../l10n/archive_batch_extraction_strings.dart';
import '../widgets/directory_comparison_dialog.dart';
import '../widgets/diff_viewer_dialog.dart' show showDiffViewerDialog;
import '../widgets/file_context_menu.dart' show showPropertiesDialog;
import '../widgets/status_bar.dart';
import '../widgets/duplicate_finder_dialog.dart';
import '../widgets/storage_analyzer_dialog.dart';
import '../widgets/catalogue_actions.dart';
import '../l10n/catalogue_strings.dart';
import '../widgets/storage_scan_batch_dialog.dart';
import '../l10n/storage_analyzer_strings.dart';
import '../widgets/key_management_dialog.dart';
import '../widgets/multi_cloud_dialog.dart';
import '../widgets/mount_dialog.dart';
import '../widgets/sync_dialog.dart';
import '../widgets/tree_sidebar.dart';
import '../l10n/browser_drawer_strings.dart';
import '../l10n/app_localizations.dart';
import '../l10n/image_editor_strings.dart';
import '../l10n/office_editor_strings.dart';
import '../widgets/lock_screen.dart';
import '../widgets/workspace_dialog.dart';
import '../widgets/file_view_editor_dialog.dart';
import '../widgets/custom_command_dialog.dart';
import '../widgets/command_entry_dialog.dart';
import '../l10n/command_entry_strings.dart';
import '../widgets/gathering_stack_dialog.dart';
import '../l10n/gathering_stack_strings.dart';
import '../widgets/external_comparison_dialog.dart';
import '../l10n/external_comparison_strings.dart';
import '../l10n/external_editing_strings.dart';
import '../widgets/external_editing_actions.dart';
import '../services/command_entry_service.dart' show NativeCommandEntryHost;
import '../widgets/help_guide_dialog.dart';
import '../l10n/help_guide_strings.dart';
import '../widgets/extensions_dialog.dart';
import '../l10n/extension_translations.dart';
import '../widgets/terminal_panel.dart';
import '../providers/focus_area_provider.dart';
import '../main.dart' show appLockServiceProvider;
import '../services/windows_integration_service.dart';
import 'about_dialog.dart';
import 'keyboard_shortcuts.dart';
import 'screen_dialogs.dart';
import '../services/log_service.dart';
import '../services/keyboard_shortcut_service.dart';
import '../services/browser_menu_shortcut.dart';
import '../l10n/synchronized_browsing_strings.dart';
import '../providers/synchronized_browsing_provider.dart';
import '../widgets/synchronized_browsing_controls.dart';
import '../l10n/browser_menu_strings.dart';
import '../l10n/workspace_ux_strings.dart';
import '../providers/browser_menu_provider.dart';
import '../providers/custom_command_provider.dart';
import '../widgets/browser_menu_editor.dart';
import '../widgets/configurable_browser_menu.dart';
import '../widgets/stable_platform_menu_bar.dart';
import '../widgets/windows_platform_menu_bar.dart';

class FileBrowserScreen extends ConsumerStatefulWidget {
  const FileBrowserScreen({super.key});

  @override
  ConsumerState<FileBrowserScreen> createState() => _FileBrowserScreenState();
}

class _FileBrowserScreenState extends ConsumerState<FileBrowserScreen> {
  static const _log = Log('FileBrowser');
  bool _textInputFocused = false;
  late final AppLifecycleListener _linkSafetyLifecycle;
  late final MacBrowserToolbar _nativeToolbar;
  bool _nativeToolbarReady = false;

  ExternalOpenListener? _externalOpen;

  @override
  void initState() {
    super.initState();
    unawaited(LinkSafetyController.instance.start());
    _linkSafetyLifecycle = AppLifecycleListener(
      onResume: () => unawaited(LinkSafetyController.instance.resume()),
      onHide: LinkSafetyController.instance.pause,
    );
    _nativeToolbar = MacBrowserToolbar(_onNativeToolbarAction);
    FocusManager.instance.addListener(_updateMenuFocus);
    // Files from other apps ("Open with", share sheet).
    _externalOpen = ExternalOpenListener(() => context, ref);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _externalOpen!.start();
    });
    // Serve configured Finder locations (macOS File Provider) for this session.
    if (FinderLocationService.isSupported) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(finderLocationProvider);
      });
    }
  }

  void _updateMenuFocus() {
    final focused = browserTextInputHasFocus();
    if (focused == _textInputFocused) return;
    _textInputFocused = focused;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _linkSafetyLifecycle.dispose();
    LinkSafetyController.instance.pause();
    FocusManager.instance.removeListener(_updateMenuFocus);
    _externalOpen?.dispose();
    unawaited(_nativeToolbar.dispose());
    super.dispose();
  }

  bool _browserOwnsInput(BuildContext context, WidgetRef ref) =>
      ModalRoute.of(context)?.isCurrent != false &&
      !browserTextInputHasFocus() &&
      ref.read(focusAreaProvider) != FocusArea.terminal &&
      !ref.read(terminalInputFocusedProvider) &&
      ref.read(officeEditorMenuProvider) == null &&
      ref.read(imageEditorMenuProvider) == null &&
      ref.read(pdfEditorMenuProvider) == null &&
      ref.read(ebookEditorMenuProvider) == null &&
      ref.read(codeEditorMenuProvider) == null &&
      ref.read(mediaEditorMenuProvider) == null &&
      ref.read(documentMenuProvider) == null;

  PlatformMenuItem _browserMenuCommand(
    BuildContext context,
    WidgetRef ref,
    ShortcutAction action,
    String label,
  ) {
    final panel = _activePanel(ref);
    final bindings = ref.read(keyboardShortcutServiceProvider);
    final typeaheadOwnsBackspace =
        action == ShortcutAction.up &&
        panel.isTypeahead &&
        !bindings.isCustomized(action);
    final available =
        _browserOwnsInput(context, ref) &&
        switch (action) {
          ShortcutAction.back => panel.canNavigateBack,
          ShortcutAction.forward => panel.canNavigateForward,
          ShortcutAction.reopenClosedTab => panel.canReopenClosedTab,
          ShortcutAction.commandEntry => commandEntryAvailable(ref),
          ShortcutAction.closeTab =>
            panel.tabs.length > 1 && panel.activeTab?.isProtected != true,
          _ => true,
        };
    return PlatformMenuItem(
      label: label,
      shortcut: available && !typeaheadOwnsBackspace
          ? browserMenuShortcut(
              bindings,
              action,
              macOS: !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS,
            )
          : null,
      onSelected: !available
          ? null
          : () {
              if (_browserOwnsInput(context, ref)) {
                executeBrowserShortcut(context, ref, action);
              }
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    final shortcutBindings = ref.watch(shortcutBindingsProvider);
    final activeSide = ref.watch(activePanelProvider);
    // Menus reflect the same current input and tab ownership as shortcuts.
    // Select only the stable menu-facing state: a preview or background
    // refresh must not rebuild and close an open native menu.
    final localMenuRevision = ref.watch(
      panelProvider(PanelSide.local).select((panel) => panel.menuRevision),
    );
    final remoteMenuRevision = ref.watch(
      panelProvider(PanelSide.remote).select((panel) => panel.menuRevision),
    );
    ref.watch(focusAreaProvider);
    ref.watch(terminalInputFocusedProvider);
    final menuStore = ref.watch(browserMenuStoreProvider);
    final commandService = ref.watch(customToolbarCommandServiceProvider);
    final l = AppLocalizations.of(context)!;
    final OfficeEditorMenuActions? officeEditor = ref.watch(
      officeEditorMenuProvider,
    );
    final ImageEditorMenuActions? imageEditor = ref.watch(
      imageEditorMenuProvider,
    );
    final CodeEditorMenuActions? codeEditor = ref.watch(codeEditorMenuProvider);
    final MediaEditorMenuActions? mediaEditor = ref.watch(
      mediaEditorMenuProvider,
    );
    final PdfEditorMenuActions? pdfEditor = ref.watch(pdfEditorMenuProvider);
    final EbookEditorMenuActions? ebookEditor = ref.watch(
      ebookEditorMenuProvider,
    );
    final TerminalMenuActions? terminal = ref.watch(terminalMenuProvider);
    final DocumentMenuActions? document = ref.watch(documentMenuProvider);
    final printing = ref.watch(documentPrintProvider);
    final workspaceSession = ref.watch(documentWorkspaceSessionProvider);
    final auth = ref.watch(authProvider);
    final showPreview = ref.watch(showPreviewProvider);
    ref.watch(synchronizedBrowsingProvider);
    final menuRevision = <Object?>[
      activeSide.name,
      localMenuRevision,
      remoteMenuRevision,
      identityHashCode(menuStore.layout),
      identityHashCode(officeEditor),
      identityHashCode(imageEditor),
      identityHashCode(pdfEditor),
      identityHashCode(ebookEditor),
      identityHashCode(codeEditor),
      identityHashCode(mediaEditor),
      identityHashCode(terminal),
      identityHashCode(document),
      identityHashCode(printing),
      identityHashCode(workspaceSession),
      Localizations.localeOf(context).languageCode,
      identityHashCode(shortcutBindings),
      identityHashCode(commandService),
      for (final command in commandService.commands)
        '${command.id}:${command.label}',
    ].join('|');
    // layoutPresetProvider kept for persistence but no longer drives layout.
    // Layout is now controlled by showDualPanelProvider + showTreeSidebarProvider.

    final screenSize = MediaQuery.sizeOf(context);
    final isNarrow = screenSize.width <= 800;
    final isIosPhone =
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        screenSize.shortestSide < 600;
    // Platform checks for hiding irrelevant features
    final bool isDesktopPlatform =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.linux);

    final bool showTopToolbar =
        !isDesktopPlatform || ref.watch(topToolbarVisibleProvider);
    final bool isWindowsDesktop =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
    final bool browserMenusVisible =
        officeEditor == null &&
        imageEditor == null &&
        pdfEditor == null &&
        ebookEditor == null &&
        codeEditor == null &&
        mediaEditor == null &&
        terminal == null &&
        document == null;
    _configureNativeToolbar(context, auth, showTopToolbar);
    final scaffold = Scaffold(
      // Windows keeps its application menus even when the optional toolbar is
      // hidden. They share the same row as the primary window actions.
      appBar:
          (isWindowsDesktop && officeEditor == null) ||
              (!isWindowsDesktop && showTopToolbar && !_nativeToolbarReady)
          ? AppBar(
              toolbarHeight: isWindowsDesktop ? 48 : null,
              titleSpacing: isWindowsDesktop ? 8 : 12,
              elevation: isWindowsDesktop ? 0 : null,
              scrolledUnderElevation: isWindowsDesktop ? 0 : null,
              surfaceTintColor: isWindowsDesktop ? Colors.transparent : null,
              leading: isIosPhone && browserMenusVisible
                  ? Builder(
                      builder: (toolbarContext) => ConfigurableBrowserMenu(
                        layout: menuStore.layout,
                        commands: _browserMenuBindings(context, ref),
                        fixedCommands: _fixedBrowserMenuBindings(context, ref),
                        onOpenDrawer: Scaffold.of(toolbarContext).openDrawer,
                      ),
                    )
                  : null,
              title: isWindowsDesktop
                  ? (browserMenusVisible
                        ? ConfigurableBrowserMenu(
                            layout: menuStore.layout,
                            commands: _browserMenuBindings(context, ref),
                            fixedCommands: _fixedBrowserMenuBindings(
                              context,
                              ref,
                            ),
                            inToolbar: true,
                          )
                        : WindowsPlatformMenuBar(
                            menus: _buildWindowsContextMenus(
                              context,
                              ref,
                              officeEditor,
                              imageEditor,
                              pdfEditor,
                              ebookEditor,
                              codeEditor,
                              mediaEditor,
                              terminal,
                            ),
                          ))
                  : isNarrow
                  ? Text(l.appTitle)
                  : null,
              actions: isWindowsDesktop
                  ? _buildWindowsActions(
                      context,
                      auth,
                      isNarrow: isNarrow,
                      showToolbar: showTopToolbar && browserMenusVisible,
                    )
                  : isNarrow || isIosPhone
                  ? _buildNarrowActions(
                      context,
                      auth,
                      compactAccount: isIosPhone,
                    )
                  : _buildWideActions(
                      context,
                      auth,
                      showPreview,
                      isDesktopPlatform,
                    ),
            )
          : null,
      body: Focus(
        autofocus: true,
        onKeyEvent: (node, event) => handleKeyEvent(context, ref, event),
        child: Column(
          children: [
            if (!isWindowsDesktop &&
                !isIosPhone &&
                (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) &&
                browserMenusVisible)
              ConfigurableBrowserMenu(
                layout: menuStore.layout,
                commands: _browserMenuBindings(context, ref),
                fixedCommands: _fixedBrowserMenuBindings(context, ref),
              ),
            const SynchronizedBrowsingStatus(),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isWide = constraints.maxWidth > 800;
                  final dualPanel = ref.watch(showDualPanelProvider);
                  final showTree = ref.watch(showTreeSidebarProvider);
                  final Widget layout;

                  if (!isWide) {
                    layout = _buildSinglePanelLayout(context);
                  } else if (dualPanel) {
                    layout = _buildTwoPanelLayout(context);
                  } else {
                    layout = _buildSingleWideLayout(context);
                  }

                  // Tree sidebar overlaid independently (wide only).
                  if (showTree && isWide) {
                    return Row(
                      children: [
                        const TreeSidebar(),
                        Expanded(child: layout),
                      ],
                    );
                  }
                  return layout;
                },
              ),
            ),
            if (isNarrow)
              const OperationsPanel(autoDismiss: true)
            else if (ref.watch(operationsPanelOpenProvider))
              OperationsPanel(
                onClose: () =>
                    ref.read(operationsPanelOpenProvider.notifier).state =
                        false,
              ),
            // Hiding the viewport must not terminate an interactive process.
            const TerminalPanelHost(),
            FKeyBar(
              onAction: (action) => _handleFKeyAction(context, ref, action),
            ),
            const StatusBar(),
          ],
        ),
      ),
      drawer: isNarrow || isIosPhone ? _buildDrawer(context) : null,
    );

    // macOS: wrap with native menu bar
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
      return StablePlatformMenuBar(
        revision: menuRevision,
        menus: _buildMacMenus(
          context,
          ref,
          officeEditor,
          imageEditor,
          pdfEditor,
          ebookEditor,
          codeEditor,
          mediaEditor,
          terminal,
        ),
        child: scaffold,
      );
    }

    return scaffold;
  }

  PanelNotifier _activePanel(WidgetRef ref) =>
      ref.read(panelProvider(ref.read(activePanelProvider)));

  List<FileItem> _integritySelection(WidgetRef ref) {
    final panel = _activePanel(ref);
    return panel.selection.isNotEmpty
        ? panel.selection.toList()
        : [if (panel.cursorItem case final file?) file];
  }

  /// Resolves the two files a bytewise comparison should open: two files
  /// selected in one pane, or one file from each pane.
  ({
    PanelSide leftSide,
    FileItem leftFile,
    PanelSide rightSide,
    FileItem rightFile,
  })?
  _byteComparisonPair(WidgetRef ref) {
    final activeSide = ref.read(activePanelProvider);
    final active = ref.read(panelProvider(activeSide));
    final selected = active.selection.toList(growable: false);
    if (selected.length == 2 && selected.every((file) => !file.isFolder)) {
      return (
        leftSide: activeSide,
        leftFile: selected[0],
        rightSide: activeSide,
        rightFile: selected[1],
      );
    }
    if (selected.length > 1) return null;

    final FileItem? activeFile;
    if (selected.length == 1) {
      if (selected.single.isFolder) return null;
      activeFile = selected.single;
    } else {
      final cursor = active.cursorItem;
      if (cursor == null || cursor.name == '..' || cursor.isFolder) {
        return null;
      }
      activeFile = cursor;
    }

    final otherSide = activeSide == PanelSide.local
        ? PanelSide.remote
        : PanelSide.local;
    final other = ref.read(panelProvider(otherSide));
    final otherSelected = other.selection.toList(growable: false);
    final FileItem? otherFile;
    if (otherSelected.isNotEmpty) {
      if (otherSelected.length != 1 || otherSelected.single.isFolder) {
        return null;
      }
      otherFile = otherSelected.single;
    } else {
      final cursor = other.cursorItem;
      if (cursor == null || cursor.name == '..' || cursor.isFolder) {
        return null;
      }
      otherFile = cursor;
    }

    return activeSide == PanelSide.local
        ? (
            leftSide: PanelSide.local,
            leftFile: activeFile,
            rightSide: PanelSide.remote,
            rightFile: otherFile,
          )
        : (
            leftSide: PanelSide.local,
            leftFile: otherFile,
            rightSide: PanelSide.remote,
            rightFile: activeFile,
          );
  }

  void _compareSelectedBytes(BuildContext context, WidgetRef ref) {
    final pair = _byteComparisonPair(ref);
    if (pair == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.commanderTr(
              'Select exactly two files in one pane, or one file in each pane.',
            ),
          ),
        ),
      );
      return;
    }
    showDiffViewerDialog(
      context,
      ref,
      pair.leftFile,
      pair.rightFile,
      leftSide: pair.leftSide,
      rightSide: pair.rightSide,
      startBinary: true,
    );
  }

  /// Prints the active panel's visible listing (current filter and sort).
  Future<void> _printFileList(BuildContext context, WidgetRef ref) async {
    final panel = _activePanel(ref);
    final files = panel.displayedFiles;
    if (files == null) return;
    final strings = BrowserMenuStrings(context);
    final path = panel.currentPath;
    try {
      final pdf = await textPrintPdf(
        fileListPrintText(path, files, (
          name: strings.text('fileListName'),
          size: strings.text('fileListSize'),
          modified: strings.text('fileListModified'),
        )),
        path,
      );
      if (!context.mounted) return;
      await printPdfSnapshot(context, pdf, path);
    } catch (error, stack) {
      _log.warn('Could not print the file list', error, stack);
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('${strings.text('printFileList')} $error')),
        );
      }
    }
  }

  Map<String, BrowserMenuCommandBinding> _browserMenuBindings(
    BuildContext context,
    WidgetRef ref,
  ) {
    final commands = <String, BrowserMenuCommandBinding>{};
    final side = ref.read(activePanelProvider);
    final labels = WorkspaceUxStrings(context);
    for (final action in browserShortcutActions) {
      final item = _browserMenuCommand(
        context,
        ref,
        action,
        action == ShortcutAction.findPattern
            ? context.commanderTr('Select group…')
            : labels.action(action),
      );
      final id = 'action:${action.name}';
      commands[id] = BrowserMenuCommandBinding(
        id: id,
        label: item.label,
        onSelected: item.onSelected,
        shortcut: item.shortcut,
      );
    }
    void add(
      String id,
      String label,
      VoidCallback perform, {
      bool Function()? available,
    }) {
      bool enabled() =>
          context.mounted &&
          _browserOwnsInput(context, ref) &&
          (available?.call() ?? true);
      final key = 'workflow:$id';
      commands[key] = BrowserMenuCommandBinding(
        id: key,
        label: label,
        onSelected: !enabled()
            ? null
            : () {
                if (enabled()) perform();
              },
      );
    }

    add(
      'convertDocument',
      documentTr(context, 'Convert existing file…'),
      () => showDocumentConversionDialog(context, ref),
    );
    add(
      'newDocument',
      documentTr(context, 'New…'),
      () => showNewDocumentDialog(context, ref),
    );
    add(
      'recentDocuments',
      documentTr(context, 'Recent files…'),
      () => showDocumentHistoryDialog(context, ref),
    );
    void route(String id, String label, String action) =>
        add(id, label, () => _runOverflowAction(context, action));
    add(
      'editWith',
      context.commanderTr('Edit with…'),
      () => chooseEditorForSelection(context, ref),
    );
    add(
      'copyNames',
      BrowserMenuStrings(context).text('copyNames'),
      () => copySelectionNamesOrPaths(ref, namesOnly: true),
    );
    add(
      'copyFullPaths',
      BrowserMenuStrings(context).text('copyFullPaths'),
      () => copySelectionNamesOrPaths(ref, namesOnly: false),
    );
    add(
      'compareDirectories',
      BrowserMenuStrings(context).text('compareDirectories'),
      () => compareDirectories(ref),
      available: () => canCompareDirectories(ref),
    );
    add('properties', context.commanderTr('Properties'), () {
      final files = _integritySelection(ref);
      if (files.isNotEmpty) showPropertiesDialog(context, files.first);
    }, available: () => _integritySelection(ref).isNotEmpty);
    add(
      'printFileList',
      BrowserMenuStrings(context).text('printFileList'),
      () => unawaited(_printFileList(context, ref)),
      available: () => _activePanel(ref).displayedFiles != null,
    );
    add(
      'share',
      shareLabel(context),
      () => unawaited(shareSelection(context, ref)),
      available: () => canShareSelection(ref),
    );
    add(
      'deselectPattern',
      context.commanderTr('Unselect group…'),
      () => showPatternSelectionDialog(
        context,
        ref,
        ref.read(activePanelProvider),
        initialAction: SelectionAction.deselect,
      ),
    );
    route(
      'sameExtension',
      context.commanderTr('Same extension'),
      'same_extension',
    );
    route(
      'sameName',
      context.commanderTr('Same name (without extension)'),
      'same_name',
    );
    route(
      'sameParent',
      context.commanderTr('Same containing folder'),
      'same_parent',
    );
    route(
      'loadSelection',
      context.commanderTr('Load selection from paths…'),
      'load_selection',
    );
    add(
      'rememberSelection',
      context.commanderTr('Remember Selection'),
      () => _activePanel(ref).rememberSelection(),
    );
    add(
      'invertSelection',
      context.commanderTr('Invert Selection'),
      () => _activePanel(ref).invertSelection(),
    );
    route(
      'attributes',
      context.commanderTr('Change attributes…'),
      'change_attributes',
    );
    route('dualPanel', context.commanderTr('Toggle Dual Panel'), 'dual_panel');
    add(
      'terminal',
      context.commanderTr('Toggle Terminal'),
      () => _runOverflowAction(context, 'terminal'),
      available: () => !kIsWeb,
    );
    add(
      'topToolbar',
      context.commanderTr('Toggle Top Toolbar'),
      () => ref.read(topToolbarVisibleProvider.notifier).toggle(),
    );
    for (final entry in <(String, String, PanelViewMode)>[
      ('brief', context.commanderTr('Brief Rows'), PanelViewMode.brief),
      ('full', context.commanderTr('Full Rows'), PanelViewMode.full),
      ('tree', context.commanderTr('Tree View'), PanelViewMode.tree),
    ]) {
      add(
        entry.$1,
        entry.$2,
        () => ref
            .read(panelViewModeProvider(ref.read(activePanelProvider)).notifier)
            .setMode(entry.$3),
      );
    }
    for (final entry in <(String, String, ViewMode)>[
      ('list', context.commanderTr('List View'), ViewMode.list),
      ('grid', context.commanderTr('Grid View'), ViewMode.grid),
      ('tiles', context.galleryTr('Tiles'), ViewMode.tiles),
      ('gallery', context.galleryTr('Image gallery'), ViewMode.gallery),
      ('column', context.commanderTr('Column View'), ViewMode.column),
    ]) {
      add(
        entry.$1,
        entry.$2,
        () => setFileView(ref, ref.read(activePanelProvider), entry.$3),
      );
    }
    add(
      'reverseSort',
      context.commanderTr('Reverse Sort Order'),
      () => _activePanel(ref).toggleSortOrder(),
    );
    add(
      'flat',
      context.commanderTr('Flat View'),
      () => _activePanel(ref).toggleFlatView(),
    );
    add('refreshAll', context.commanderTr('Refresh All'), () {
      ref.read(panelProvider(PanelSide.local)).refresh();
      ref.read(panelProvider(PanelSide.remote)).refresh();
    });
    for (final home in [true, false]) {
      add(
        home ? 'home' : 'root',
        context.commanderTr(home ? 'Home' : 'Root'),
        () {
          final panel = _activePanel(ref);
          try {
            final origin = panel.isInArchive
                ? panel.captureArchiveOrigin()
                : panel.captureCurrentOrigin();
            if (home) {
              // The pane resolves Home in its *own* local or remote source.
              panel.navigateHome();
              return;
            }
            final path = origin.source.isLocal && !kIsWeb
                ? p.rootPrefix(origin.source.currentPath)
                : origin.storageReference.root;
            panel.navigateToPath(path, origin: origin);
          } catch (error) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text('$error')));
          }
        },
      );
    }
    add(
      'findPattern',
      context.commanderTr('Find by Pattern...'),
      () => showFindDialog(context, ref),
    );
    route(
      'workspaces',
      BrowserMenuStrings(context).text('workspaces'),
      'workspaces',
    );
    route('columns', context.commanderTr('Columns and view'), 'columns');
    route('customCommands', context.commanderTr('Custom commands'), 'commands');
    add(
      'compareSelectedBytes',
      context.commanderTr('Compare by Content (byte-for-byte)…'),
      () => _compareSelectedBytes(context, ref),
      available: () => _byteComparisonPair(ref) != null,
    );
    add(
      'externalCompare',
      ExternalComparisonStrings(context).text('compare'),
      () => showExternalComparisonForSelection(context, ref),
      available: () => const NativeCommandEntryHost().platform != null,
    );
    add(
      'externalComparisonTools',
      ExternalComparisonStrings(context).text('title'),
      () => showExternalComparisonDialog(context, ref),
      available: () => const NativeCommandEntryHost().platform != null,
    );
    add(
      'externalEdit',
      ExternalEditingStrings(context).text('openAction'),
      () => showExternalEditingForSelection(context, ref),
      available: () => const NativeCommandEntryHost().platform != null,
    );
    add(
      'externalEditingSessions',
      ExternalEditingStrings(context).text('title'),
      () => showExternalEditingSessions(context, ref),
      available: () => const NativeCommandEntryHost().platform != null,
    );
    add(
      'archiveRecovery',
      archiveEndpointText(context, 'recoveryTitle'),
      () => showArchiveRecoveryForActiveSource(context, ref),
      available: () => !kIsWeb,
    );
    add(
      'archiveJobs',
      archiveJobText(context, 'Archive jobs'),
      () => showArchiveJobsDialog(context, ref),
      available: () =>
          !kIsWeb &&
          const {
            TargetPlatform.linux,
            TargetPlatform.windows,
            TargetPlatform.macOS,
          }.contains(defaultTargetPlatform),
    );
    add(
      'archiveZipRecovery',
      archiveZipRecoveryText(context, 'Recover ZIP to new file…'),
      () => showArchiveZipRecoveryForSelection(context, ref),
      available: () => canRecoverArchiveZipSelection(ref),
    );
    add(
      'archivePngCarving',
      archivePngCarvingText(context, 'Recover PNG images to ZIP…'),
      () => showArchivePngCarvingForSelection(context, ref),
      available: () => canCarveArchivePngSelection(ref),
    );
    add(
      'archiveTest',
      archiveBatchIntegrityText(context, 'Test selected archives'),
      () => showArchiveBatchIntegrityForSelection(context, ref),
      available: () => canTestArchiveSelection(ref),
    );
    add(
      'archiveExtract',
      archiveBatchExtractionText(context, 'Extract selected archives'),
      () => showArchiveBatchExtractionForSelection(context, ref),
      available: () => canExtractArchiveSelection(ref),
    );
    add(
      'swapPanels',
      AppLocalizations.of(context)!.swapPanels,
      () => unawaited(_swapPanels()),
    );
    add('clearSelection', context.commanderTr('Deselect all'), () {
      ref.read(panelProvider(ref.read(activePanelProvider))).clearSelection();
    }, available: () => _activePanel(ref).selection.isNotEmpty);
    for (final (id, format, label) in <(String, ArchiveCreationFormat, String)>[
      ('archiveCreateZip', ArchiveCreationFormat.zip, 'Compress to ZIP'),
      ('archiveCreate7z', ArchiveCreationFormat.sevenZip, 'Compress to 7z'),
    ]) {
      add(
        id,
        archiveCreationText(context, label),
        () {
          final side = ref.read(activePanelProvider);
          final panel = ref.read(panelProvider(side));
          final files = panel.selection.isNotEmpty
              ? panel.selection.toList()
              : <FileItem>[
                  if (panel.cursorItem case final file? when file.name != '..')
                    file,
                ];
          if (files.isEmpty || kIsWeb || panel.isInArchive) return;
          final origin = panel.captureOperationOrigin(files);
          if (origin.source is! LocalPanelSource || !origin.isCurrent) return;
          unawaited(
            showArchiveCreationDialog(
              context,
              ref,
              side,
              files,
              sourceOrigin: origin,
              initialFormat: format,
              autoStart: true,
            ),
          );
        },
        available: () {
          final panel = _activePanel(ref);
          final hasFiles =
              panel.selection.isNotEmpty ||
              (panel.cursorItem != null && panel.cursorItem!.name != '..');
          return !kIsWeb && !panel.isInArchive && hasFiles;
        },
      );
    }
    add(
      'gatherSelection',
      GatheringStackStrings(context).text('gather'),
      () => addPanelSelectionToGatheringStack(
        context,
        ref,
        ref.read(activePanelProvider),
      ),
      available: () =>
          _activePanel(ref).selection.isNotEmpty &&
          !_activePanel(ref).isInArchive,
    );
    route(
      'gatheringStack',
      GatheringStackStrings(context).text('title'),
      'gathering_stack',
    );
    route('extensions', context.extensionTr('Extensions'), 'extensions');
    route(
      'synchronizedBrowsing',
      SynchronizedBrowsingStrings(
        context,
      ).text(ref.read(synchronizedBrowsingProvider).enabled ? 'stop' : 'start'),
      'synchronized_browsing',
    );
    route(
      'compareFolders',
      context.commanderTr('Compare Folders...'),
      'compare_folders',
    );
    route('sync', context.commanderTr('Sync Manager'), 'sync');
    route('duplicates', context.commanderTr('Find Duplicates'), 'duplicates');
    add(
      'catalogues',
      CatalogueStrings(context).text('Catalogues'),
      () => showCatalogues(context, ref),
    );
    route(
      'storageAnalyzer',
      StorageAnalyzerStrings(context).text('title'),
      'storage_analyzer',
    );
    add(
      'batchAnalyzer',
      StorageAnalyzerStrings(context).text('batchTitle'),
      () => showStorageScanBatchDialog(context, ref),
    );
    route('multiCloud', context.commanderTr('Multi-Cloud...'), 'multi_cloud');
    add(
      'mount',
      context.commanderTr('Mount...'),
      () => showMountDialog(context),
      available: () => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS,
    );
    route(
      'checksums',
      context.commanderTr('Create or Verify Checksums...'),
      'checksums',
    );
    add(
      'split',
      context.commanderTr('Split File...'),
      () => _runOverflowAction(context, 'split_file'),
      available: () => _integritySelection(ref).length == 1,
    );
    route('combine', context.commanderTr('Combine Parts...'), 'combine_parts');
    route(
      'importList',
      context.commanderTr('Import File List...'),
      'import_file_list',
    );
    route(
      'exportList',
      context.commanderTr('Export File List...'),
      'export_file_list',
    );
    route(
      'collections',
      context.commanderTr('File Collections...'),
      'collections',
    );
    route(
      'shortcuts',
      context.commanderTr('Keyboard Shortcuts...'),
      'shortcuts',
    );
    route('audit', context.commanderTr('Audit Log'), 'audit');
    route('syslog', context.commanderTr('System Log'), 'syslog');
    route('keys', context.commanderTr('Key Management'), 'keys');
    for (final command
        in ref.read(customToolbarCommandServiceProvider).commands) {
      final binding = userBrowserMenuCommand(
        context,
        ref,
        side,
        command,
        ownsInput: () => _browserOwnsInput(context, ref),
      );
      commands[binding.id] = binding;
    }
    // Workflow entries that now own a keyboard shortcut show its accelerator.
    final bindings = ref.read(keyboardShortcutServiceProvider);
    for (final (id, action) in const <(String, ShortcutAction)>[
      ('flat', ShortcutAction.flatView),
      ('home', ShortcutAction.goHome),
      ('root', ShortcutAction.goToRoot),
      ('brief', ShortcutAction.viewBrief),
      ('full', ShortcutAction.viewFull),
      ('tree', ShortcutAction.viewTree),
      ('editWith', ShortcutAction.chooseEditor),
      ('archiveTest', ShortcutAction.testArchives),
      ('archiveExtract', ShortcutAction.unpackFiles),
      ('compareDirectories', ShortcutAction.compareDirectories),
      ('clearSelection', ShortcutAction.deselectAll),
      ('terminal', ShortcutAction.terminal),
    ]) {
      final command = commands['workflow:$id'];
      if (command == null) continue;
      commands[command.id] = BrowserMenuCommandBinding(
        id: command.id,
        label: command.label,
        onSelected: command.onSelected,
        shortcut: browserMenuShortcut(
          bindings,
          action,
          macOS: !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS,
        ),
      );
    }
    // Fixed keys handled outside the rebindable service. Native macOS menus
    // would claim them globally, so only the drawn menus show them.
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) {
      for (final (id, shortcut) in const <(String, SingleActivator)>[
        ('deselectPattern', SingleActivator(LogicalKeyboardKey.numpadSubtract)),
        ('invertSelection', SingleActivator(LogicalKeyboardKey.numpadMultiply)),
        ('swapPanels', SingleActivator(LogicalKeyboardKey.keyU, control: true)),
        ('properties', SingleActivator(LogicalKeyboardKey.enter, alt: true)),
        (
          'copyNames',
          SingleActivator(LogicalKeyboardKey.keyX, control: true, shift: true),
        ),
        (
          'copyFullPaths',
          SingleActivator(LogicalKeyboardKey.keyC, control: true, shift: true),
        ),
      ]) {
        final command = commands['workflow:$id'];
        if (command == null) continue;
        commands[command.id] = BrowserMenuCommandBinding(
          id: command.id,
          label: command.label,
          onSelected: command.onSelected,
          shortcut: shortcut,
        );
      }
    }
    return commands;
  }

  List<BrowserMenuCommandBinding> _fixedBrowserMenuBindings(
    BuildContext context,
    WidgetRef ref,
  ) {
    final strings = BrowserMenuStrings(context);
    BrowserMenuCommandBinding fixed(
      String id,
      String label,
      VoidCallback perform,
    ) => BrowserMenuCommandBinding(
      id: id,
      label: label,
      onSelected: () {
        if (context.mounted &&
            (const {
                  'newDocument',
                  'recentDocuments',
                  'convertDocument',
                }.contains(id) ||
                ModalRoute.of(context)?.isCurrent != false)) {
          perform();
        }
      },
    );
    return [
      fixed(
        'newDocument',
        documentTr(context, 'New…'),
        () => showNewDocumentDialog(context, ref),
      ),
      fixed(
        'recentDocuments',
        documentTr(context, 'Recent files…'),
        () => showDocumentHistoryDialog(context, ref),
      ),
      fixed(
        'settings',
        context.commanderTr('Settings...'),
        () => showSettingsDialog(context),
      ),
      fixed(
        'transferRecovery',
        context.commanderTr('Transfer Queue and Recovery...'),
        () => showTransferHistoryDialog(context, ref),
      ),
      fixed(
        'trashRecovery',
        context.commanderTr('Trash History and Restore...'),
        () =>
            showTrashHistoryDialog(context, ref, ref.read(activePanelProvider)),
      ),
      fixed(
        'renameRecovery',
        context.commanderTr('Rename History and Recovery...'),
        () => showRenameHistoryDialog(
          context,
          ref,
          ref.read(activePanelProvider),
        ),
      ),
      fixed(
        'integrityRecovery',
        context.commanderTr('Split/combine recovery…'),
        () => showIntegrityRecoveryDialog(context, ref),
      ),
      fixed(
        'customize',
        strings.text('title'),
        () => showBrowserMenuEditor(
          context,
          ref,
          _browserMenuBindings(context, ref),
        ),
      ),
      fixed(
        'userGuide',
        HelpGuideStrings(context).text('title'),
        () => showUserGuide(context),
      ),
      fixed(
        'reset',
        strings.text('reset'),
        () => showBrowserMenuEditor(
          context,
          ref,
          _browserMenuBindings(context, ref),
          resetDraft: true,
        ),
      ),
    ];
  }

  List<PlatformMenuItem> _documentWorkspaceFileItems(BuildContext context) => [
    if (ref.watch(documentPrintProvider) case final printing?)
      PlatformMenuItem(
        label: printLabel(context),
        shortcut: const SingleActivator(LogicalKeyboardKey.keyP, meta: true),
        onSelected: printing.isEnabled() ? () => printing.run() : null,
      ),
    if (canShareSelection(ref))
      PlatformMenuItem(
        label: shareLabel(context),
        onSelected: () => unawaited(shareSelection(context, ref)),
      ),
    PlatformMenuItem(
      label: documentTr(context, 'New…'),
      shortcut: const SingleActivator(LogicalKeyboardKey.keyN, meta: true),
      onSelected: () => showNewDocumentDialog(context, ref),
    ),
    PlatformMenuItem(
      label: documentTr(context, 'Recent files…'),
      onSelected: () => showDocumentHistoryDialog(context, ref),
    ),
    PlatformMenuItem(
      label: documentTr(context, 'Convert existing file…'),
      onSelected: () => showDocumentConversionDialog(context, ref),
    ),
  ];
  List<PlatformMenuItem> _withDocumentWorkspaceFileMenu(
    BuildContext context,
    List<PlatformMenuItem> menus,
  ) {
    if (menus.isEmpty || menus.first is! PlatformMenu) return menus;
    final file = menus.first as PlatformMenu;
    return [
      PlatformMenu(
        label: file.label,
        menus: [
          PlatformMenuItemGroup(members: _documentWorkspaceFileItems(context)),
          ...file.menus,
        ],
      ),
      ...menus.skip(1),
    ];
  }

  List<PlatformMenuItem> _buildMacMenus(
    BuildContext context,
    WidgetRef ref,
    OfficeEditorMenuActions? editor,
    ImageEditorMenuActions? imageEditor,
    PdfEditorMenuActions? pdfEditor,
    EbookEditorMenuActions? ebookEditor,
    CodeEditorMenuActions? codeEditor,
    MediaEditorMenuActions? mediaEditor,
    TerminalMenuActions? terminal,
  ) {
    ref.watch(documentWorkspaceSessionProvider);
    final printing = ref.watch(documentPrintProvider);
    final document = ref.watch(documentMenuProvider);
    final appMenu = PlatformMenu(
      label: context.commanderTr("CrispCloud"),
      menus: <PlatformMenuItem>[
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            PlatformMenuItem(
              label: imageEditor != null || mediaEditor != null
                  ? context.imageTr('About CrispCloud')
                  : context.commanderTr("About CrispCloud"),
              onSelected: () => showDialog(
                context: context,
                builder: (_) => const AboutAppDialog(),
              ),
            ),
          ],
        ),
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            PlatformMenuItem(
              label: imageEditor != null || mediaEditor != null
                  ? context.imageTr('Settings...')
                  : context.commanderTr("Settings..."),
              shortcut: const SingleActivator(
                LogicalKeyboardKey.comma,
                meta: true,
              ),
              onSelected: () => showSettingsDialog(context),
            ),
          ],
        ),
        // Customize menus, the user guide and the other fixed browser
        // commands stay in the application menu while an editor or terminal
        // owns the menu bar (docs/main-menus.md). Quit stays last.
        PlatformMenuItemGroup(
          members: [
            for (final command in _fixedBrowserMenuBindings(
              context,
              ref,
            ).where((command) => command.id != 'settings'))
              command.platform(),
          ],
        ),
        if (defaultTargetPlatform == TargetPlatform.macOS)
          const PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.quit),
            ],
          ),
      ],
    );

    if (mediaEditor != null) {
      return <PlatformMenuItem>[
        appMenu,
        ..._withDocumentWorkspaceFileMenu(
          context,
          buildMediaEditorPlatformMenus(context, mediaEditor),
        ),
      ];
    }

    if (imageEditor != null) {
      return <PlatformMenuItem>[
        appMenu,
        ..._withDocumentWorkspaceFileMenu(
          context,
          buildImageEditorPlatformMenus(context, imageEditor),
        ),
      ];
    }

    if (ebookEditor != null) {
      return <PlatformMenuItem>[
        appMenu,
        ..._withDocumentWorkspaceFileMenu(
          context,
          buildEbookEditorPlatformMenus(context, ebookEditor),
        ),
      ];
    }

    if (pdfEditor != null) {
      return <PlatformMenuItem>[
        appMenu,
        ..._withDocumentWorkspaceFileMenu(
          context,
          buildPdfEditorPlatformMenus(pdfEditor),
        ),
      ];
    }

    if (codeEditor != null) {
      return <PlatformMenuItem>[
        appMenu,
        ..._withDocumentWorkspaceFileMenu(
          context,
          buildCodeEditorPlatformMenus(codeEditor),
        ),
      ];
    }

    if (document != null) {
      return <PlatformMenuItem>[
        appMenu,
        ...buildDocumentPlatformMenus(
          context,
          actions: document,
          printing: printing,
        ),
      ];
    }

    if (terminal != null && editor == null) {
      return <PlatformMenuItem>[
        appMenu,
        PlatformMenu(
          label: context.terminalTr('Terminal'),
          menus: [
            PlatformMenuItem(
              label: context.terminalTr('Disconnect'),
              onSelected: terminal.canDisconnect
                  ? () => terminal.perform(TerminalMenuAction.disconnect)
                  : null,
            ),
            PlatformMenuItem(
              label: context.terminalTr('Hide terminal'),
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyW,
                meta: true,
              ),
              onSelected: () => terminal.perform(TerminalMenuAction.hide),
            ),
          ],
        ),
        PlatformMenu(
          label: context.terminalTr('Edit'),
          menus: [
            PlatformMenuItem(
              label: context.terminalTr('Copy selection'),
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyC,
                meta: true,
              ),
              onSelected: terminal.canCopy
                  ? () => terminal.perform(TerminalMenuAction.copy)
                  : null,
            ),
            PlatformMenuItem(
              label: context.terminalTr('Paste'),
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyV,
                meta: true,
              ),
              onSelected: terminal.canPaste
                  ? () => terminal.perform(TerminalMenuAction.paste)
                  : null,
            ),
          ],
        ),
      ];
    }

    if (editor == null && printing != null) {
      return [
        appMenu,
        PlatformMenu(
          label: context.commanderTr('File'),
          menus: [
            PlatformMenuItem(
              label: printLabel(context),
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyP,
                meta: true,
              ),
              onSelected: printing.isEnabled() ? () => printing.run() : null,
            ),
            PlatformMenuItem(
              label: context.commanderTr('Close'),
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyW,
                meta: true,
              ),
              onSelected: printing.close,
            ),
          ],
        ),
      ];
    }
    final PanelSide activeSide = ref.read(activePanelProvider);

    final List<PlatformMenuItem> viewMenus = <PlatformMenuItem>[
      if (editor != null)
        PlatformMenuItem(
          label: context.commanderTr("Toggle Reading View"),
          onSelected: () => editor.perform(OfficeEditorAction.readingView),
        ),
      _browserMenuCommand(
        context,
        ref,
        ShortcutAction.togglePreview,
        context.commanderTr("Toggle Preview"),
      ),
      _browserMenuCommand(
        context,
        ref,
        ShortcutAction.toggleTreeView,
        context.commanderTr("Toggle Tree Sidebar"),
      ),
      PlatformMenuItem(
        label: context.commanderTr("Toggle Dual Panel"),
        onSelected: () {
          final current = ref.read(showDualPanelProvider);
          ref.read(showDualPanelProvider.notifier).state = !current;
        },
      ),
      PlatformMenuItem(
        label: context.commanderTr("Toggle Terminal"),
        onSelected: () =>
            setTerminalVisible(ref, !ref.read(showTerminalProvider)),
      ),
      PlatformMenuItem(
        label: context.commanderTr("Toggle Top Toolbar"),
        onSelected: () => ref.read(topToolbarVisibleProvider.notifier).toggle(),
      ),
      if (editor == null)
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            _browserMenuCommand(
              context,
              ref,
              ShortcutAction.viewBrief,
              context.commanderTr("Brief Rows"),
            ),
            _browserMenuCommand(
              context,
              ref,
              ShortcutAction.viewFull,
              context.commanderTr("Full Rows"),
            ),
            _browserMenuCommand(
              context,
              ref,
              ShortcutAction.viewTree,
              context.commanderTr("Tree View"),
            ),
          ],
        ),
      if (editor == null)
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            PlatformMenuItem(
              label: context.commanderTr("List View"),
              onSelected: () => setFileView(ref, activeSide, ViewMode.list),
            ),
            PlatformMenuItem(
              label: context.commanderTr("Grid View"),
              onSelected: () => setFileView(ref, activeSide, ViewMode.grid),
            ),
            PlatformMenuItem(
              label: context.galleryTr('Tiles'),
              onSelected: () => setFileView(ref, activeSide, ViewMode.tiles),
            ),
            PlatformMenuItem(
              label: context.galleryTr('Image gallery'),
              onSelected: () => setFileView(ref, activeSide, ViewMode.gallery),
            ),
            PlatformMenuItem(
              label: context.commanderTr("Column View"),
              onSelected: () => setFileView(ref, activeSide, ViewMode.column),
            ),
          ],
        ),
      if (editor == null)
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            _browserMenuCommand(
              context,
              ref,
              ShortcutAction.sortByName,
              context.commanderTr("Sort by Name"),
            ),
            _browserMenuCommand(
              context,
              ref,
              ShortcutAction.sortBySize,
              context.commanderTr("Sort by Size"),
            ),
            _browserMenuCommand(
              context,
              ref,
              ShortcutAction.sortByDate,
              context.commanderTr("Sort by Date"),
            ),
            _browserMenuCommand(
              context,
              ref,
              ShortcutAction.sortByExtension,
              context.commanderTr("Sort by Extension"),
            ),
            PlatformMenuItem(
              label: context.commanderTr("Reverse Sort Order"),
              onSelected: () => _activePanel(ref).toggleSortOrder(),
            ),
          ],
        ),
      if (editor == null)
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            _browserMenuCommand(
              context,
              ref,
              ShortcutAction.toggleHidden,
              context.commanderTr("Show Hidden Files"),
            ),
            _browserMenuCommand(
              context,
              ref,
              ShortcutAction.flatView,
              context.commanderTr("Flat View"),
            ),
            _browserMenuCommand(
              context,
              ref,
              ShortcutAction.refresh,
              context.commanderTr("Refresh"),
            ),
            PlatformMenuItem(
              label: context.commanderTr("Refresh All"),
              onSelected: () {
                ref.read(panelProvider(PanelSide.local)).refresh();
                ref.read(panelProvider(PanelSide.remote)).refresh();
              },
            ),
          ],
        ),
      PlatformMenuItemGroup(
        members: <PlatformMenuItem>[
          PlatformMenuItem(
            label: context.commanderTr("Compare Folders..."),
            onSelected: () => showDirectoryComparisonDialog(context, ref),
          ),
          PlatformMenuItem(
            label: context.commanderTr("Sync Manager"),
            onSelected: () => showSyncDialog(context),
          ),
          PlatformMenuItem(
            label: context.commanderTr("Find Duplicates"),
            onSelected: () => showDuplicateFinderDialog(context, ref),
          ),
          PlatformMenuItem(
            label: CatalogueStrings(context).text('Catalogues'),
            onSelected: () => showCatalogues(context, ref),
          ),
          PlatformMenuItem(
            label: StorageAnalyzerStrings(context).text('title'),
            onSelected: () => showStorageAnalyzerDialog(context, ref),
          ),
          PlatformMenuItem(
            label: StorageAnalyzerStrings(context).text('batchTitle'),
            onSelected: () => showStorageScanBatchDialog(context, ref),
          ),
        ],
      ),
      PlatformMenuItemGroup(
        members: <PlatformMenuItem>[
          _browserMenuCommand(
            context,
            ref,
            ShortcutAction.commandPalette,
            context.commanderTr("Command Palette"),
          ),
        ],
      ),
    ];

    return <PlatformMenuItem>[
      appMenu,
      if (editor == null) ...[
        ...configuredPlatformMenus(
          ref.read(browserMenuStoreProvider).layout,
          _browserMenuBindings(context, ref),
          BrowserMenuStrings(context),
        ),
      ] else ...[
        PlatformMenu(
          label: context.tr('File'),
          menus: _editorFileMenus(context, editor),
        ),
        PlatformMenu(
          label: context.tr('Edit'),
          menus: _editorEditMenus(context, editor),
        ),
        PlatformMenu(label: context.tr('View'), menus: viewMenus),
        PlatformMenu(
          label: context.tr('Insert'),
          menus: _editorInsertMenus(context, editor),
        ),
        PlatformMenu(
          label: context.tr('Format'),
          menus: _editorFormatMenus(context, editor),
        ),
        PlatformMenu(
          label: context.tr('Tools'),
          menus: _editorToolsMenus(context, editor),
        ),
      ],
      PlatformMenu(
        label: context.tr('Help'),
        menus: <PlatformMenuItem>[
          PlatformMenuItem(
            label: HelpGuideStrings(context).text('title'),
            onSelected: () => showUserGuide(context),
          ),
          PlatformMenuItem(
            label: context.commanderTr("Keyboard Shortcuts..."),
            onSelected: () => showKeyboardShortcutsDialog(context),
          ),
          PlatformMenuItem(
            label: context.commanderTr("About CrispCloud"),
            onSelected: () => showDialog(
              context: context,
              builder: (_) => const AboutAppDialog(),
            ),
          ),
        ],
      ),
    ];
  }

  /// The macOS app menu is a system-global menu; on Windows the contextual
  /// editor/terminal menus belong in the window itself. Keep the actions and
  /// disabled states from the same platform menu registry, but put app-level
  /// commands under Help and omit system-provided macOS-only items.
  List<PlatformMenuItem> _buildWindowsContextMenus(
    BuildContext context,
    WidgetRef ref,
    OfficeEditorMenuActions? editor,
    ImageEditorMenuActions? imageEditor,
    PdfEditorMenuActions? pdfEditor,
    EbookEditorMenuActions? ebookEditor,
    CodeEditorMenuActions? codeEditor,
    MediaEditorMenuActions? mediaEditor,
    TerminalMenuActions? terminal,
  ) {
    final macMenus = _buildMacMenus(
      context,
      ref,
      editor,
      imageEditor,
      pdfEditor,
      ebookEditor,
      codeEditor,
      mediaEditor,
      terminal,
    );
    final helpLabel = context.tr('Help');
    PlatformMenu? existingHelp;
    for (final menu in macMenus.skip(1)) {
      if (menu is PlatformMenu && menu.label == helpLabel) {
        existingHelp = menu;
        break;
      }
    }

    // macOS already adds Help in some contexts. Reuse it instead of showing
    // two Help menus or duplicating About/keyboard shortcut entries.
    final helpItems =
        existingHelp?.menus ??
        <PlatformMenuItem>[
          PlatformMenuItem(
            label: HelpGuideStrings(context).text('title'),
            onSelected: () => showUserGuide(context),
          ),
          PlatformMenuItem(
            label: context.commanderTr('Keyboard Shortcuts...'),
            onSelected: () => showKeyboardShortcutsDialog(context),
          ),
          PlatformMenuItem(
            label: context.commanderTr('About CrispCloud'),
            onSelected: () => showDialog(
              context: context,
              builder: (_) => const AboutAppDialog(),
            ),
          ),
        ];
    return [
      for (final menu in macMenus.skip(1))
        if (!identical(menu, existingHelp)) menu,
      PlatformMenu(
        label: helpLabel,
        menus: [
          ...helpItems,
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: context.commanderTr('Settings...'),
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.comma,
                  meta: true,
                ),
                onSelected: () => showSettingsDialog(context),
              ),
              for (final binding in _fixedBrowserMenuBindings(context, ref))
                if (binding.id != 'settings' && binding.id != 'userGuide')
                  binding.platform(),
            ],
          ),
        ],
      ),
    ];
  }

  PlatformMenuItem _editorItem(
    BuildContext context,
    String label,
    OfficeEditorAction action,
    OfficeEditorMenuActions editor, {
    SingleActivator? shortcut,
  }) {
    return PlatformMenuItem(
      label: context.tr(label),
      shortcut: shortcut,
      onSelected: () => editor.perform(action),
    );
  }

  List<PlatformMenuItem> _editorFileMenus(
    BuildContext context,
    OfficeEditorMenuActions editor,
  ) {
    return <PlatformMenuItem>[
      PlatformMenuItemGroup(members: _documentWorkspaceFileItems(context)),
      _editorItem(
        context,
        'Save',
        OfficeEditorAction.save,
        editor,
        shortcut: const SingleActivator(LogicalKeyboardKey.keyS, meta: true),
      ),
      _editorItem(
        context,
        'Save As',
        OfficeEditorAction.saveAs,
        editor,
        shortcut: const SingleActivator(
          LogicalKeyboardKey.keyS,
          meta: true,
          shift: true,
        ),
      ),
      _editorItem(context, 'Save a copy', OfficeEditorAction.saveCopy, editor),
      if (editor.kind == OfficeEditorKind.sheet)
        _editorItem(
          context,
          'Export as ODS',
          OfficeEditorAction.exportOds,
          editor,
        ),
      if (editor.kind == OfficeEditorKind.word)
        _editorItem(
          context,
          'Export as ODT',
          OfficeEditorAction.exportOdt,
          editor,
        ),
      if (editor.kind == OfficeEditorKind.slides)
        _editorItem(
          context,
          'Export as ODP',
          OfficeEditorAction.exportOdp,
          editor,
        ),
      _editorItem(
        context,
        'Close Editor',
        OfficeEditorAction.close,
        editor,
        shortcut: const SingleActivator(LogicalKeyboardKey.keyW, meta: true),
      ),
    ];
  }

  List<PlatformMenuItem> _editorEditMenus(
    BuildContext context,
    OfficeEditorMenuActions editor,
  ) {
    return <PlatformMenuItem>[
      PlatformMenuItemGroup(
        members: <PlatformMenuItem>[
          _editorItem(
            context,
            'Undo',
            OfficeEditorAction.undo,
            editor,
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyZ,
              meta: true,
            ),
          ),
          _editorItem(
            context,
            'Redo',
            OfficeEditorAction.redo,
            editor,
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyZ,
              meta: true,
              shift: true,
            ),
          ),
        ],
      ),
      PlatformMenuItemGroup(
        members: <PlatformMenuItem>[
          _editorItem(
            context,
            'Cut',
            OfficeEditorAction.cut,
            editor,
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyX,
              meta: true,
            ),
          ),
          _editorItem(
            context,
            'Copy',
            OfficeEditorAction.copy,
            editor,
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyC,
              meta: true,
            ),
          ),
          _editorItem(
            context,
            'Paste',
            OfficeEditorAction.paste,
            editor,
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyV,
              meta: true,
            ),
          ),
          _editorItem(
            context,
            'Select All',
            OfficeEditorAction.selectAll,
            editor,
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyA,
              meta: true,
            ),
          ),
        ],
      ),
      PlatformMenuItemGroup(
        members: <PlatformMenuItem>[
          _editorItem(
            context,
            'Find...',
            OfficeEditorAction.find,
            editor,
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyF,
              meta: true,
            ),
          ),
          _editorItem(
            context,
            'Find and Replace...',
            OfficeEditorAction.replace,
            editor,
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyF,
              meta: true,
              alt: true,
            ),
          ),
        ],
      ),
    ];
  }

  List<PlatformMenuItem> _editorInsertMenus(
    BuildContext context,
    OfficeEditorMenuActions editor,
  ) {
    switch (editor.kind) {
      case OfficeEditorKind.word:
        return <PlatformMenuItem>[
          _editorItem(
            context,
            'Table...',
            OfficeEditorAction.insertTable,
            editor,
          ),
          _editorItem(
            context,
            'Hyperlink...',
            OfficeEditorAction.insertHyperlink,
            editor,
          ),
          _editorItem(
            context,
            'Picture...',
            OfficeEditorAction.insertPicture,
            editor,
          ),
          _editorItem(
            context,
            'Comment...',
            OfficeEditorAction.insertComment,
            editor,
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              _editorItem(
                context,
                'Page Break',
                OfficeEditorAction.pageBreak,
                editor,
              ),
              _editorItem(
                context,
                'Section Break',
                OfficeEditorAction.sectionBreak,
                editor,
              ),
              _editorItem(
                context,
                'Table of Contents',
                OfficeEditorAction.tableOfContents,
                editor,
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              _editorItem(context, 'Header', OfficeEditorAction.header, editor),
              _editorItem(context, 'Footer', OfficeEditorAction.footer, editor),
              _editorItem(
                context,
                'Page Number',
                OfficeEditorAction.pageNumber,
                editor,
              ),
            ],
          ),
          _editorItem(
            context,
            'Watermark...',
            OfficeEditorAction.watermark,
            editor,
          ),
        ];
      case OfficeEditorKind.sheet:
        return <PlatformMenuItem>[
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              _editorItem(
                context,
                'Rows Above',
                OfficeEditorAction.rowsAbove,
                editor,
              ),
              _editorItem(
                context,
                'Rows Below',
                OfficeEditorAction.rowsBelow,
                editor,
              ),
              _editorItem(
                context,
                'Columns Left',
                OfficeEditorAction.columnsLeft,
                editor,
              ),
              _editorItem(
                context,
                'Columns Right',
                OfficeEditorAction.columnsRight,
                editor,
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              _editorItem(
                context,
                'Delete Rows',
                OfficeEditorAction.deleteRows,
                editor,
              ),
              _editorItem(
                context,
                'Delete Columns',
                OfficeEditorAction.deleteColumns,
                editor,
              ),
            ],
          ),
          _editorItem(context, 'Table', OfficeEditorAction.insertTable, editor),
          _editorItem(
            context,
            'Comment...',
            OfficeEditorAction.sheetComment,
            editor,
          ),
        ];
      case OfficeEditorKind.slides:
        return <PlatformMenuItem>[
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              _editorItem(
                context,
                'New Slide',
                OfficeEditorAction.newSlide,
                editor,
              ),
              _editorItem(
                context,
                'Duplicate Slide',
                OfficeEditorAction.duplicateSlide,
                editor,
              ),
              _editorItem(
                context,
                'Delete Slide',
                OfficeEditorAction.deleteSlide,
                editor,
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              _editorItem(
                context,
                'Text Box',
                OfficeEditorAction.textBox,
                editor,
              ),
              _editorItem(
                context,
                'Rectangle',
                OfficeEditorAction.rectangle,
                editor,
              ),
              _editorItem(
                context,
                'Ellipse',
                OfficeEditorAction.ellipse,
                editor,
              ),
              _editorItem(context, 'Line', OfficeEditorAction.line, editor),
            ],
          ),
          _editorItem(
            context,
            'Table...',
            OfficeEditorAction.slideTable,
            editor,
          ),
          _editorItem(
            context,
            'Picture...',
            OfficeEditorAction.slidePicture,
            editor,
          ),
          _editorItem(
            context,
            'Speaker Notes...',
            OfficeEditorAction.speakerNotes,
            editor,
          ),
        ];
      case OfficeEditorKind.unsupported:
        return <PlatformMenuItem>[];
    }
  }

  List<PlatformMenuItem> _editorFormatMenus(
    BuildContext context,
    OfficeEditorMenuActions editor,
  ) {
    switch (editor.kind) {
      case OfficeEditorKind.word:
        return <PlatformMenuItem>[
          _editorItem(context, 'Font...', OfficeEditorAction.font, editor),
          _editorItem(
            context,
            'Paragraph...',
            OfficeEditorAction.paragraph,
            editor,
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              _editorItem(
                context,
                'Bold',
                OfficeEditorAction.bold,
                editor,
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyB,
                  meta: true,
                ),
              ),
              _editorItem(
                context,
                'Italic',
                OfficeEditorAction.italic,
                editor,
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyI,
                  meta: true,
                ),
              ),
              _editorItem(
                context,
                'Underline',
                OfficeEditorAction.underline,
                editor,
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyU,
                  meta: true,
                ),
              ),
            ],
          ),
          _editorItem(
            context,
            'Clear Formatting',
            OfficeEditorAction.clearFormatting,
            editor,
          ),
        ];
      case OfficeEditorKind.sheet:
        return <PlatformMenuItem>[
          _editorItem(
            context,
            'Fill Color...',
            OfficeEditorAction.fillColor,
            editor,
          ),
          _editorItem(
            context,
            'Font Color...',
            OfficeEditorAction.fontColor,
            editor,
          ),
          _editorItem(
            context,
            'Clear Formatting',
            OfficeEditorAction.clearFormatting,
            editor,
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              _editorItem(
                context,
                'Merge and Center',
                OfficeEditorAction.mergeCells,
                editor,
              ),
              _editorItem(
                context,
                'Unmerge',
                OfficeEditorAction.unmergeCells,
                editor,
              ),
            ],
          ),
        ];
      case OfficeEditorKind.slides:
        return <PlatformMenuItem>[
          _editorItem(
            context,
            'Text Color...',
            OfficeEditorAction.textColor,
            editor,
          ),
          _editorItem(
            context,
            'Shape Fill...',
            OfficeEditorAction.fillColor,
            editor,
          ),
          _editorItem(
            context,
            'Background...',
            OfficeEditorAction.background,
            editor,
          ),
        ];
      case OfficeEditorKind.unsupported:
        return <PlatformMenuItem>[];
    }
  }

  List<PlatformMenuItem> _editorToolsMenus(
    BuildContext context,
    OfficeEditorMenuActions editor,
  ) {
    switch (editor.kind) {
      case OfficeEditorKind.word:
        return <PlatformMenuItem>[
          _editorItem(
            context,
            'Word Count...',
            OfficeEditorAction.wordCount,
            editor,
          ),
          _editorItem(
            context,
            'Track Changes',
            OfficeEditorAction.trackChanges,
            editor,
          ),
          _editorItem(
            context,
            'Protect Document',
            OfficeEditorAction.protect,
            editor,
          ),
          _editorItem(
            context,
            'Page Setup...',
            OfficeEditorAction.pageSetup,
            editor,
          ),
        ];
      case OfficeEditorKind.sheet:
        return <PlatformMenuItem>[
          _editorItem(
            context,
            'Sort A to Z',
            OfficeEditorAction.sortAscending,
            editor,
          ),
          _editorItem(
            context,
            'Sort Z to A',
            OfficeEditorAction.sortDescending,
            editor,
          ),
          _editorItem(context, 'Filter', OfficeEditorAction.filter, editor),
          _editorItem(
            context,
            'Clear Filter',
            OfficeEditorAction.clearFilter,
            editor,
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              _editorItem(
                context,
                'Freeze Panes',
                OfficeEditorAction.freezePanes,
                editor,
              ),
              _editorItem(
                context,
                'Protect Sheet',
                OfficeEditorAction.protectSheet,
                editor,
              ),
            ],
          ),
        ];
      case OfficeEditorKind.slides:
        return <PlatformMenuItem>[
          _editorItem(
            context,
            'Transitions',
            OfficeEditorAction.transitions,
            editor,
          ),
          _editorItem(
            context,
            'Animations',
            OfficeEditorAction.animations,
            editor,
          ),
          _editorItem(
            context,
            'Slide Show',
            OfficeEditorAction.slideShow,
            editor,
          ),
          _editorItem(
            context,
            'Speaker Notes...',
            OfficeEditorAction.speakerNotes,
            editor,
          ),
        ];
      case OfficeEditorKind.unsupported:
        return <PlatformMenuItem>[];
    }
  }

  // --- Layout helpers ---

  /// Single panel layout for wide screens (no dual panel).
  Widget _buildSingleWideLayout(BuildContext context) {
    final activePanel = ref.watch(activePanelProvider);
    final focusArea = ref.watch(focusAreaProvider);
    final showPreview = ref.watch(showPreviewProvider);
    final activePanelNotifier = ref.watch(panelProvider(activePanel));
    final previewFile = activePanelNotifier.selection.length == 1
        ? activePanelNotifier.selection.first
        : null;

    final panel = RepaintBoundary(
      child: FilePanel(
        side: activePanel,
        isActive: focusArea.panelSide == activePanel,
        onTap: () {
          ref
              .read(focusAreaProvider.notifier)
              .state = activePanel == PanelSide.local
              ? FocusArea.local
              : FocusArea.remote;
        },
      ),
    );

    return showPreview && previewFile != null
        ? Row(
            children: [
              Expanded(child: panel),
              SizedBox(
                width: 320,
                child: PreviewPane(file: previewFile, side: activePanel),
              ),
            ],
          )
        : panel;
  }

  Widget _buildTwoPanelLayout(BuildContext context) {
    final activePanel = ref.watch(activePanelProvider);
    final focusArea = ref.watch(focusAreaProvider);
    final showPreview = ref.watch(showPreviewProvider);
    final splitRatio = ref.watch(panelSplitRatioProvider);
    final activePanelNotifier = ref.watch(panelProvider(activePanel));

    final previewFile = activePanelNotifier.selection.length == 1
        ? activePanelNotifier.selection.first
        : null;

    return PanelSplitter(
      initialRatio: splitRatio,
      onRatioChanged: (r) =>
          ref.read(panelSplitRatioProvider.notifier).state = r,
      first: RepaintBoundary(
        child: FilePanel(
          side: PanelSide.local,
          isActive: focusArea == FocusArea.local,
          onTap: () {
            ref.read(activePanelProvider.notifier).state = PanelSide.local;
            ref.read(focusAreaProvider.notifier).state = FocusArea.local;
          },
        ),
      ),
      second: RepaintBoundary(
        child: FilePanel(
          side: PanelSide.remote,
          isActive: focusArea == FocusArea.remote,
          onTap: () {
            ref.read(activePanelProvider.notifier).state = PanelSide.remote;
            ref.read(focusAreaProvider.notifier).state = FocusArea.remote;
          },
        ),
      ),
      third: showPreview
          ? PreviewPane(file: previewFile, side: activePanel)
          : null,
    );
  }

  Widget _buildSinglePanelLayout(BuildContext context) {
    final focusArea = ref.watch(focusAreaProvider);
    final activePanel = ref.watch(activePanelProvider);

    void switchTo(PanelSide side) {
      ref.read(activePanelProvider.notifier).state = side;
      ref.read(focusAreaProvider.notifier).state = side == PanelSide.local
          ? FocusArea.local
          : FocusArea.remote;
    }

    return GestureDetector(
      // Swipe left/right to switch panels on mobile
      onHorizontalDragEnd: (details) {
        if (details.primaryVelocity == null) return;
        if (details.primaryVelocity! < -200) {
          // Swipe left → Remote
          switchTo(PanelSide.remote);
        } else if (details.primaryVelocity! > 200) {
          // Swipe right → Local
          switchTo(PanelSide.local);
        }
      },
      child: Column(
        children: [
          // Tab row: left/right tabs use PanelSourceSelector so the source
          // label reflects the actual chosen source, not a hardcoded string.
          Container(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              border: Border(
                bottom: BorderSide(color: Theme.of(context).dividerColor),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: () => switchTo(PanelSide.local),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        vertical: 6,
                        horizontal: 8,
                      ),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: activePanel == PanelSide.local
                                ? Theme.of(context).colorScheme.primary
                                : Colors.transparent,
                            width: 2,
                          ),
                        ),
                      ),
                      child: const PanelSourceSelector(side: PanelSide.local),
                    ),
                  ),
                ),
                Container(
                  width: 1,
                  height: 40,
                  color: Theme.of(context).dividerColor,
                ),
                Expanded(
                  child: InkWell(
                    onTap: () => switchTo(PanelSide.remote),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        vertical: 6,
                        horizontal: 8,
                      ),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: activePanel == PanelSide.remote
                                ? Theme.of(context).colorScheme.primary
                                : Colors.transparent,
                            width: 2,
                          ),
                        ),
                      ),
                      child: const PanelSourceSelector(side: PanelSide.remote),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: RepaintBoundary(
              child: FilePanel(
                side: activePanel,
                isActive: focusArea.panelSide == activePanel,
                onTap: () => switchTo(activePanel),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // --- Responsive AppBar action builders ---

  /// Narrow screens (<=800px): essential buttons + overflow popup.
  /// The drawer already provides full access to all features.
  List<Widget> _buildNarrowActions(
    BuildContext context,
    AuthNotifier auth, {
    required bool compactAccount,
  }) {
    final l = AppLocalizations.of(context)!;
    return [
      IconButton(
        icon: const Icon(Icons.swap_horiz, size: 20),
        tooltip: context.commanderTr("{0} (Ctrl+U)", [l.swapPanels]),
        onPressed: () => _swapPanels(),
      ),
      IconButton(
        icon: const Icon(Icons.settings, size: 20),
        tooltip: context.commanderTr("Settings"),
        onPressed: () => showSettingsDialog(context),
      ),
      _buildOverflowMenu(context, auth),
      const SizedBox(width: 4),
      if (!auth.isConnected)
        TextButton.icon(
          icon: const Icon(Icons.login),
          label: Text(l.connect),
          onPressed: () => showConnectionDialogScreen(context),
        )
      else
        _buildUserMenu(context, auth, compact: compactAccount),
    ];
  }

  /// Keep the Windows app menu visible and leave enough room for its labels.
  /// Less frequent actions remain available from the overflow and View menus.
  List<Widget> _buildWindowsActions(
    BuildContext context,
    AuthNotifier auth, {
    required bool isNarrow,
    required bool showToolbar,
  }) {
    final l = AppLocalizations.of(context)!;
    return [
      if (showToolbar) ...[
        IconButton(
          icon: const Icon(Icons.swap_horiz, size: 20),
          tooltip: context.commanderTr("{0} (Ctrl+U)", [l.swapPanels]),
          onPressed: _swapPanels,
        ),
        if (!isNarrow) ...[
          IconButton(
            icon: Icon(
              ref.watch(showDualPanelProvider)
                  ? Icons.view_column
                  : Icons.web_asset,
              size: 20,
            ),
            tooltip: ref.watch(showDualPanelProvider)
                ? l.singlePanel
                : l.dualPanel,
            onPressed: () => ref.read(showDualPanelProvider.notifier).state =
                !ref.read(showDualPanelProvider),
          ),
          IconButton(
            icon: Icon(
              Icons.account_tree,
              size: 20,
              color: ref.watch(showTreeSidebarProvider)
                  ? Theme.of(context).colorScheme.primary
                  : null,
            ),
            tooltip: ref.watch(showTreeSidebarProvider)
                ? l.hideTreeSidebar
                : l.showTreeSidebar,
            onPressed: () => ref.read(showTreeSidebarProvider.notifier).state =
                !ref.read(showTreeSidebarProvider),
          ),
        ],
        _buildOverflowMenu(context, auth),
      ],
      if (!auth.isConnected)
        TextButton.icon(
          icon: const Icon(Icons.login, size: 18),
          label: Text(l.connect),
          onPressed: () => showConnectionDialogScreen(context),
        )
      else
        _buildUserMenu(context, auth),
      const SizedBox(width: 6),
    ];
  }

  /// Wide screens (>800px): all buttons in a horizontally scrollable row.
  void _configureNativeToolbar(
    BuildContext context,
    AuthNotifier auth,
    bool visible,
  ) {
    if (!_nativeToolbar.supported) return;
    final l = AppLocalizations.of(context)!;
    final active = ModalRoute.of(context)?.isCurrent != false;
    final pdf = ref.watch(pdfEditorMenuProvider);
    if (pdf != null) {
      final specs = <(PdfEditorMenuAction, String, String)>[
        (PdfEditorMenuAction.close, 'Close', 'chevron.left'),
        (PdfEditorMenuAction.undo, 'Undo', 'arrow.uturn.backward'),
        (PdfEditorMenuAction.redo, 'Redo', 'arrow.uturn.forward'),
        (PdfEditorMenuAction.attachNote, 'Attach note', 'text.bubble'),
        (PdfEditorMenuAction.save, 'Save', 'square.and.arrow.down'),
        (
          PdfEditorMenuAction.saveCopy,
          'Save a copy',
          'square.and.arrow.down.on.square',
        ),
        (
          PdfEditorMenuAction.exportCopy,
          'Export a copy',
          'square.and.arrow.up',
        ),
        (PdfEditorMenuAction.print, 'Print…', 'printer'),
      ];
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted || !identical(ref.read(pdfEditorMenuProvider), pdf)) {
          return;
        }
        final ready = await _nativeToolbar.configure(
          title: pdf.title.isEmpty ? l.appTitle : pdf.title,
          visible: true,
          dark: Theme.of(context).brightness == Brightness.dark,
          items: [
            for (final spec in specs)
              {
                'id': 'pdf:${pdf.sessionId}:${spec.$1.name}',
                'label': spec.$1 == PdfEditorMenuAction.print
                    ? printLabel(context)
                    : context.commanderTr(pdfWorkspaceTr(context, spec.$2)),
                'symbol': spec.$3,
                'enabled': pdf.isEnabled(spec.$1),
              },
          ],
        );
        if (mounted &&
            identical(ref.read(pdfEditorMenuProvider), pdf) &&
            ref.read(nativePdfToolbarReadyProvider) != ready) {
          ref.read(nativePdfToolbarReadyProvider.notifier).state = ready;
        }
      });
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          ref.read(pdfEditorMenuProvider) == null &&
          ref.read(nativePdfToolbarReadyProvider)) {
        ref.read(nativePdfToolbarReadyProvider.notifier).state = false;
      }
    });
    final dual = ref.watch(showDualPanelProvider);
    final tree = ref.watch(showTreeSidebarProvider);
    final preview = ref.watch(showPreviewProvider);
    final side = ref.watch(activePanelProvider);
    final view = ref.watch(
      side == PanelSide.local ? localViewModeProvider : remoteViewModeProvider,
    );
    final compact =
        ref.watch(panelViewModeProvider(side)) == PanelViewMode.full;
    Map<String, Object> item(
      String id,
      String label,
      String symbol, [
      bool selected = false,
    ]) => {
      'id': id,
      'label': label,
      'symbol': symbol,
      'selected': selected,
      'enabled': active,
    };
    final items = [
      item('swap', l.swapPanels, 'arrow.left.arrow.right'),
      item(
        'dual',
        dual ? l.singlePanel : l.dualPanel,
        'rectangle.split.2x1',
        dual,
      ),
      item(
        'tree',
        tree ? l.hideTreeSidebar : l.showTreeSidebar,
        'sidebar.left',
        tree,
      ),
      item(
        'list',
        context.commanderTr('List View'),
        'list.bullet',
        view == ViewMode.list,
      ),
      item(
        'grid',
        context.commanderTr('Grid View'),
        'square.grid.2x2',
        view == ViewMode.grid,
      ),
      item(
        'density',
        compact ? l.largeItems : l.compactItems,
        'line.3.horizontal.decrease',
        compact,
      ),
      item('preview', preview ? l.hidePreview : l.showPreview, 'eye', preview),
      item('settings', context.commanderTr('Settings'), 'gearshape'),
      item('more', l.moreActions, 'ellipsis.circle'),
      item(
        'account',
        auth.isConnected
            ? (auth.userEmail ?? context.commanderTr('User'))
            : l.connect,
        auth.isConnected ? 'person.crop.circle' : 'icloud',
      ),
    ];
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || ref.read(pdfEditorMenuProvider) != null) return;
      final ready = await _nativeToolbar.configure(
        title: l.appTitle,
        visible: visible && active,
        dark: Theme.of(context).brightness == Brightness.dark,
        items: items,
      );
      if (mounted && ready != _nativeToolbarReady) {
        setState(() => _nativeToolbarReady = ready);
      }
    });
  }

  Future<void> _showNativeToolbarPopup(PopupMenuButton<String> menu) async {
    final width = MediaQuery.sizeOf(context).width;
    final selected = await showMenu<String>(
      popUpAnimationStyle: AnimationStyle.noAnimation,
      context: context,
      position: RelativeRect.fromLTRB(width, 0, 0, 0),
      items: menu.itemBuilder(context),
    );
    if (mounted && selected != null) menu.onSelected?.call(selected);
  }

  Future<void> _onNativeToolbarAction(String id) async {
    if (!mounted) return;
    if (id.startsWith('pdf:')) {
      final parts = id.split(':');
      final pdf = ref.read(pdfEditorMenuProvider);
      if (parts.length == 3 && pdf != null && parts[1] == pdf.sessionId) {
        for (final action in PdfEditorMenuAction.values) {
          if (action.name == parts[2]) {
            pdf.dispatch(action);
            return;
          }
        }
      }
      return;
    }
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final side = ref.read(activePanelProvider);
    switch (id) {
      case 'swap':
        _swapPanels();
      case 'synchronized':
        toggleSynchronizedBrowsing(ref);
      case 'terminal':
        setTerminalVisible(ref, !ref.read(showTerminalProvider));
      case 'dual':
        _runOverflowAction(context, 'dual_panel');
      case 'tree':
        _runOverflowAction(context, 'tree');
      case 'list':
        setFileView(ref, side, ViewMode.list);
      case 'grid':
        setFileView(ref, side, ViewMode.grid);
      case 'density':
        _runOverflowAction(context, 'density');
      case 'preview':
        _runOverflowAction(context, 'preview');
      case 'settings':
        showSettingsDialog(context);
      case 'more':
        await _showNativeToolbarPopup(
          _buildOverflowMenu(context, ref.read(authProvider)),
        );
      case 'account':
        final auth = ref.read(authProvider);
        if (!auth.isConnected) {
          showConnectionDialogScreen(context);
        } else {
          final userMenu = _buildUserMenu(context, auth);
          if (userMenu is Padding &&
              userMenu.child is PopupMenuButton<String>) {
            await _showNativeToolbarPopup(
              userMenu.child! as PopupMenuButton<String>,
            );
          }
        }
    }
  }

  List<Widget> _buildWideActions(
    BuildContext context,
    AuthNotifier auth,
    bool showPreview,
    bool isDesktopPlatform,
  ) {
    final l = AppLocalizations.of(context)!;
    final toolbarButtons = <Widget>[
      const SizedBox(width: 12),
      Text(
        l.appTitle,
        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w500),
      ),
      const SizedBox(width: 8),
      // Panel swap
      IconButton(
        icon: const Icon(Icons.swap_horiz, size: 20),
        tooltip: context.commanderTr("{0} (Ctrl+U)", [l.swapPanels]),
        onPressed: () => _swapPanels(),
      ),
      // Toggle: dual panel ↔ single panel
      Consumer(
        builder: (ctx, cref, _) {
          final dual = cref.watch(showDualPanelProvider);
          return IconButton(
            icon: Icon(
              dual ? Icons.view_column : Icons.web_asset,
              size: 20,
              color: dual ? Theme.of(ctx).colorScheme.primary : null,
            ),
            tooltip: dual ? l.singlePanel : l.dualPanel,
            onPressed: () =>
                cref.read(showDualPanelProvider.notifier).state = !dual,
          );
        },
      ),
      // Toggle: tree sidebar
      Consumer(
        builder: (ctx, cref, _) {
          final showTree = cref.watch(showTreeSidebarProvider);
          return IconButton(
            icon: Icon(
              Icons.account_tree,
              size: 20,
              color: showTree ? Theme.of(ctx).colorScheme.primary : null,
            ),
            tooltip: showTree ? l.hideTreeSidebar : l.showTreeSidebar,
            onPressed: () =>
                cref.read(showTreeSidebarProvider.notifier).state = !showTree,
          );
        },
      ),
      Consumer(
        builder: (ctx, cref, _) =>
            FileViewSelector(side: cref.watch(activePanelProvider)),
      ),
      // View density: compact ↔ large
      Consumer(
        builder: (ctx, cref, _) {
          final ap = cref.watch(activePanelProvider);
          final mode = cref.watch(panelViewModeProvider(ap));
          final isCompact = mode == PanelViewMode.full;
          return IconButton(
            icon: Icon(
              isCompact ? Icons.density_large : Icons.density_small,
              size: 20,
            ),
            tooltip: isCompact ? l.largeItems : l.compactItems,
            onPressed: () => cref
                .read(panelViewModeProvider(ap).notifier)
                .setMode(isCompact ? PanelViewMode.brief : PanelViewMode.full),
          );
        },
      ),
      // Preview toggle
      Consumer(
        builder: (ctx, cref, _) {
          final preview = cref.watch(showPreviewProvider);
          return IconButton(
            icon: Icon(
              preview ? Icons.visibility : Icons.visibility_off,
              size: 20,
              color: preview ? Theme.of(ctx).colorScheme.primary : null,
            ),
            tooltip: preview ? l.hidePreview : l.showPreview,
            onPressed: () =>
                cref.read(showPreviewProvider.notifier).state = !preview,
          );
        },
      ),
      // Overflow menu (same as narrow)
      IconButton(
        icon: const Icon(Icons.settings, size: 20),
        tooltip: context.commanderTr("Settings"),
        onPressed: () => showSettingsDialog(context),
      ),
    ];

    return [
      Flexible(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(mainAxisSize: MainAxisSize.min, children: toolbarButtons),
        ),
      ),
      // Keep the fallback menu reachable even when the toolbar is scrolled.
      _buildOverflowMenu(context, auth),
      const SizedBox(width: 4),
      if (!auth.isConnected)
        TextButton.icon(
          icon: const Icon(Icons.login),
          label: Text(l.connect),
          onPressed: () => showConnectionDialogScreen(context),
        )
      else
        _buildUserMenu(context, auth),
      const SizedBox(width: 8),
    ];
  }

  void _runOverflowAction(BuildContext context, String value) {
    switch (value) {
      case 'user_guide':
        showUserGuide(context);
      case 'menu_layout':
        showBrowserMenuEditor(context, ref, _browserMenuBindings(context, ref));
      case 'synchronized_browsing':
        toggleSynchronizedBrowsing(ref);
      case 'workspaces':
        showWorkspaceDialog(context, ref, ref.read(activePanelProvider));
      case 'columns':
        showPanelViewDialog(context, ref, ref.read(activePanelProvider));
      case 'commands':
        showCustomCommandsDialog(context, ref, ref.read(activePanelProvider));
      case 'command_entry':
        if (commandEntryAvailable(ref)) showCommandEntryDialog(context, ref);
      case 'share':
        if (canShareSelection(ref)) {
          unawaited(shareSelection(context, ref));
        }
      case 'external_compare':
        if (const NativeCommandEntryHost().platform != null) {
          showExternalComparisonForSelection(context, ref);
        }
      case 'external_comparison_tools':
        if (const NativeCommandEntryHost().platform != null) {
          showExternalComparisonDialog(context, ref);
        }
      case 'external_edit':
        if (const NativeCommandEntryHost().platform != null) {
          showExternalEditingForSelection(context, ref);
        }
      case 'external_editing_sessions':
        if (const NativeCommandEntryHost().platform != null) {
          showExternalEditingSessions(context, ref);
        }
      case 'gather_selection':
        addPanelSelectionToGatheringStack(
          context,
          ref,
          ref.read(activePanelProvider),
        );
      case 'gathering_stack':
        showGatheringStackDialog(
          context,
          ref,
          destinationSide: ref.read(activePanelProvider),
        );
      case 'extensions':
        showExtensionsDialog(context, ref, ref.read(activePanelProvider));
      case 'multi_rename':
        showMultiRenameFromSelection(context, ref);
      case 'change_attributes':
        showFileAttributesFromSelection(context, ref);
      case 'load_selection':
        showFileListDialog(
          context,
          ref,
          ref.read(activePanelProvider),
          selectionMode: true,
        );
      case 'same_extension':
        _activePanel(ref).selectSameExtension();
      case 'same_name':
        _activePanel(ref).selectSameName();
      case 'same_parent':
        _activePanel(ref).selectSameParent();
      case 'pattern_selection':
        showPatternSelectionDialog(context, ref, ref.read(activePanelProvider));
      case 'import_file_list':
        showFileListDialog(
          context,
          ref,
          ref.read(activePanelProvider),
          importMode: true,
        );
      case 'export_file_list':
        showFileListDialog(context, ref, ref.read(activePanelProvider));
      case 'trash_history':
        showTrashHistoryDialog(context, ref, ref.read(activePanelProvider));
      case 'transfer_history':
        showTransferHistoryDialog(context, ref);
      case 'integrity_recovery':
        showIntegrityRecoveryDialog(context, ref);
      case 'archive_recovery':
        if (!kIsWeb) showArchiveRecoveryForActiveSource(context, ref);
      case 'archive_jobs':
        if (!kIsWeb) showArchiveJobsDialog(context, ref);
      case 'checksums':
        showChecksumToolsDialog(
          context,
          ref,
          ref.read(activePanelProvider),
          _integritySelection(ref),
        );
      case 'split_file':
        final files = _integritySelection(ref);
        if (files.length == 1) {
          showSplitFileDialog(
            context,
            ref,
            ref.read(activePanelProvider),
            files.single,
          );
        }
      case 'combine_parts':
        showCombinePartsDialog(
          context,
          ref,
          ref.read(activePanelProvider),
          _integritySelection(ref),
        );
      case 'rename_history':
        showRenameHistoryDialog(context, ref, ref.read(activePanelProvider));
      case 'ebook_library':
        showEbookLibrary(context, ref, ref.read(activePanelProvider));
      case 'collections':
        showFileCollectionsDialog(context, ref, ref.read(activePanelProvider));
      case 'compare_folders':
        showDirectoryComparisonDialog(context, ref);
      case 'copy_options':
        showCopyDialogFromSelection(context, ref);
      case 'move_options':
        showMoveDialogFromSelection(context, ref);
      case 'terminal':
        setTerminalVisible(ref, !ref.read(showTerminalProvider));
      case 'multi_cloud':
        showMultiCloudDialog(context);
      case 'sync':
        showSyncDialog(context);
      case 'mount':
        showMountDialog(context);
      case 'duplicates':
        showDuplicateFinderDialog(context, ref);
      case 'catalogues':
        showCatalogues(context, ref);
      case 'storage_analyzer':
        showStorageAnalyzerDialog(context, ref);
      case 'audit':
        showAuditLogDialog(context);
      case 'syslog':
        showLogViewerDialog(context);
      case 'settings':
        showSettingsDialog(context);
      case 'dual_panel':
        _log.debug('dual_panel toggled → ${!ref.read(showDualPanelProvider)}');
        ref.read(showDualPanelProvider.notifier).state = !ref.read(
          showDualPanelProvider,
        );
      case 'tree':
        _log.debug('tree toggled → ${!ref.read(showTreeSidebarProvider)}');
        ref.read(showTreeSidebarProvider.notifier).state = !ref.read(
          showTreeSidebarProvider,
        );
      case 'gallery':
        setFileView(ref, ref.read(activePanelProvider), ViewMode.gallery);
      case 'tiles':
        setFileView(ref, ref.read(activePanelProvider), ViewMode.tiles);
      case 'grid_toggle':
        final ap = ref.read(activePanelProvider);
        final current = ap == PanelSide.local
            ? ref.read(localViewModeProvider)
            : ref.read(remoteViewModeProvider);
        setFileView(
          ref,
          ap,
          current == ViewMode.grid ? ViewMode.list : ViewMode.grid,
        );
      case 'preview':
        ref.read(showPreviewProvider.notifier).state = !ref.read(
          showPreviewProvider,
        );
      case 'density':
        final ap = ref.read(activePanelProvider);
        final mode = ref.read(panelViewModeProvider(ap));
        ref
            .read(panelViewModeProvider(ap).notifier)
            .setMode(
              mode == PanelViewMode.full
                  ? PanelViewMode.brief
                  : PanelViewMode.full,
            );
      case 'keys':
        showKeyManagementDialog(context, ref);
      case 'shortcuts':
        showKeyboardShortcutsDialog(context);
      case 'about':
        showDialog(
          context: context,
          builder: (context) => const AboutAppDialog(),
        );
    }
  }

  /// Overflow menu for narrow screens — groups secondary actions into a
  /// single "more" button so they remain accessible without cluttering the bar.
  PopupMenuButton<String> _buildOverflowMenu(
    BuildContext context,
    AuthNotifier auth,
  ) {
    final bool isDesktopPlatform =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.linux);

    final l = AppLocalizations.of(context)!;
    return PopupMenuButton<String>(
      popUpAnimationStyle: AnimationStyle.noAnimation,
      icon: const Icon(Icons.more_vert, size: 20),
      tooltip: l.moreActions,
      onSelected: (value) => _runOverflowAction(context, value),
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        PopupMenuItem(
          value: 'gather_selection',
          enabled:
              _activePanel(ref).selection.isNotEmpty &&
              !_activePanel(ref).isInArchive,
          child: _overflowItem(
            Icons.playlist_add,
            GatheringStackStrings(context).text('gather'),
          ),
        ),
        PopupMenuItem(
          value: 'gathering_stack',
          child: _overflowItem(
            Icons.layers_outlined,
            GatheringStackStrings(context).text('title'),
          ),
        ),
        PopupMenuItem(
          value: 'command_entry',
          enabled: commandEntryAvailable(ref),
          child: _overflowItem(
            Icons.terminal,
            CommandEntryStrings(context).text('title'),
          ),
        ),
        PopupMenuItem(
          value: 'share',
          enabled: canShareSelection(ref),
          child: _overflowItem(Icons.share, shareLabel(context)),
        ),
        PopupMenuItem(
          value: 'external_compare',
          enabled: const NativeCommandEntryHost().platform != null,
          child: _overflowItem(
            Icons.compare_arrows,
            ExternalComparisonStrings(context).text('compare'),
          ),
        ),
        PopupMenuItem(
          value: 'external_comparison_tools',
          enabled: const NativeCommandEntryHost().platform != null,
          child: _overflowItem(
            Icons.tune,
            ExternalComparisonStrings(context).text('title'),
          ),
        ),
        PopupMenuItem(
          value: 'external_edit',
          enabled: const NativeCommandEntryHost().platform != null,
          child: _overflowItem(
            Icons.edit_note,
            ExternalEditingStrings(context).text('openAction'),
          ),
        ),
        PopupMenuItem(
          value: 'external_editing_sessions',
          enabled: const NativeCommandEntryHost().platform != null,
          child: _overflowItem(
            Icons.edit_note_outlined,
            ExternalEditingStrings(context).text('title'),
          ),
        ),
        PopupMenuItem(
          value: 'menu_layout',
          child: _overflowItem(
            Icons.menu,
            BrowserMenuStrings(context).text('title'),
          ),
        ),
        PopupMenuItem(
          value: 'multi_rename',
          child: _overflowItem(
            Icons.drive_file_rename_outline,
            context.commanderTr("Multi-Rename (Ctrl+M)"),
          ),
        ),
        PopupMenuItem(
          value: 'trash_history',
          child: _overflowItem(
            Icons.restore_from_trash,
            context.commanderTr("Trash history and restore…"),
          ),
        ),
        PopupMenuItem(
          value: 'rename_history',
          child: _overflowItem(
            Icons.history,
            context.commanderTr("Rename history and recovery…"),
          ),
        ),
        PopupMenuItem(
          value: 'transfer_history',
          child: _overflowItem(
            Icons.pending_actions,
            context.commanderTr("Transfer queue and recovery…"),
          ),
        ),
        PopupMenuItem(
          value: 'checksums',
          child: _overflowItem(
            Icons.verified_outlined,
            context.commanderTr("Create or verify checksums…"),
          ),
        ),
        PopupMenuItem(
          value: 'split_file',
          enabled: _integritySelection(ref).length == 1,
          child: _overflowItem(
            Icons.splitscreen,
            context.commanderTr("Split file…"),
          ),
        ),
        PopupMenuItem(
          value: 'integrity_recovery',
          child: _overflowItem(
            Icons.restore,
            context.commanderTr("Split/combine recovery…"),
          ),
        ),
        PopupMenuItem(
          value: 'archive_recovery',
          enabled: !kIsWeb,
          child: _overflowItem(
            Icons.settings_backup_restore,
            archiveEndpointText(context, 'recoveryTitle'),
          ),
        ),
        if (!kIsWeb &&
            const {
              TargetPlatform.linux,
              TargetPlatform.windows,
              TargetPlatform.macOS,
            }.contains(defaultTargetPlatform))
          PopupMenuItem(
            value: 'archive_jobs',
            child: _overflowItem(
              Icons.inventory_2_outlined,
              archiveJobText(context, 'Archive jobs'),
            ),
          ),
        PopupMenuItem(
          value: 'combine_parts',
          child: _overflowItem(
            Icons.join_inner,
            context.commanderTr("Combine parts…"),
          ),
        ),
        PopupMenuItem(
          value: 'change_attributes',
          child: _overflowItem(
            Icons.tune,
            context.commanderTr("Change attributes…"),
          ),
        ),
        PopupMenuItem(
          value: 'same_extension',
          child: _overflowItem(
            Icons.library_add_check,
            context.commanderTr("Same extension"),
          ),
        ),
        PopupMenuItem(
          value: 'same_name',
          child: _overflowItem(
            Icons.checklist,
            context.commanderTr("Same name (without extension)"),
          ),
        ),
        PopupMenuItem(
          value: 'same_parent',
          child: _overflowItem(
            Icons.folder_copy_outlined,
            context.commanderTr("Same containing folder"),
          ),
        ),
        PopupMenuItem(
          value: 'load_selection',
          child: _overflowItem(
            Icons.playlist_add_check,
            context.commanderTr("Load selection from paths…"),
          ),
        ),
        PopupMenuItem(
          value: 'pattern_selection',
          child: _overflowItem(
            Icons.rule,
            context.commanderTr("Select by wildcard or regex"),
          ),
        ),
        PopupMenuItem(
          value: 'copy_options',
          child: _overflowItem(
            Icons.copy,
            context.commanderTr("Copy with options (F5)"),
          ),
        ),
        PopupMenuItem(
          value: 'move_options',
          child: _overflowItem(
            Icons.drive_file_move,
            context.commanderTr("Move with options (F6)"),
          ),
        ),
        PopupMenuItem(
          value: 'import_file_list',
          child: _overflowItem(
            Icons.playlist_add,
            context.commanderTr("Import file list"),
          ),
        ),
        PopupMenuItem(
          value: 'export_file_list',
          child: _overflowItem(
            Icons.playlist_play,
            context.commanderTr("Export file list"),
          ),
        ),
        PopupMenuItem(
          value: 'synchronized_browsing',
          child: _overflowItem(
            Icons.link,
            SynchronizedBrowsingStrings(context).text(
              ref.read(synchronizedBrowsingProvider).enabled ? 'stop' : 'start',
            ),
          ),
        ),
        PopupMenuItem(
          value: 'workspaces',
          child: _overflowItem(
            Icons.bookmarks_outlined,
            context.commanderTr("Commander workspaces"),
          ),
        ),
        PopupMenuItem(
          value: 'columns',
          child: _overflowItem(
            Icons.view_column_outlined,
            context.commanderTr("Columns and view"),
          ),
        ),
        PopupMenuItem(
          value: 'commands',
          child: _overflowItem(
            Icons.terminal,
            context.commanderTr("Custom commands"),
          ),
        ),
        PopupMenuItem(
          value: 'extensions',
          child: _overflowItem(
            Icons.extension,
            context.extensionTr('Extensions'),
          ),
        ),
        const PopupMenuDivider(),

        PopupMenuItem(
          value: 'terminal',
          child: _overflowItem(
            Icons.terminal,
            ref.read(showTerminalProvider) ? l.hideTerminal : l.showTerminal,
            iconColor: ref.read(showTerminalProvider)
                ? Theme.of(context).colorScheme.primary
                : null,
          ),
        ),
        PopupMenuItem(
          value: 'multi_cloud',
          child: _overflowItem(Icons.cloud_sync, l.multiCloudManager),
        ),
        PopupMenuItem(
          value: 'sync',
          child: _overflowItem(Icons.sync, l.syncManager),
        ),
        PopupMenuItem(
          value: 'compare_folders',
          child: _overflowItem(
            Icons.compare_arrows,
            context.commanderTr("Compare folders…"),
          ),
        ),
        PopupMenuItem(
          value: 'ebook_library',
          child: _overflowItem(
            Icons.library_books_outlined,
            context.ebookTr('Ebook library'),
          ),
        ),
        PopupMenuItem(
          value: 'collections',
          child: _overflowItem(
            Icons.collections_bookmark_outlined,
            context.commanderTr("File collections…"),
          ),
        ),
        if (isDesktopPlatform)
          PopupMenuItem(
            value: 'mount',
            child: _overflowItem(Icons.storage_rounded, l.mountAsDrive),
          ),
        PopupMenuItem(
          value: 'duplicates',
          child: _overflowItem(Icons.find_replace, l.findDuplicates),
        ),
        PopupMenuItem(
          value: 'catalogues',
          child: _overflowItem(
            Icons.inventory_2_outlined,
            CatalogueStrings(context).text('Catalogues'),
          ),
        ),
        PopupMenuItem(
          value: 'storage_analyzer',
          child: _overflowItem(
            Icons.space_dashboard_outlined,
            StorageAnalyzerStrings(context).text('title'),
          ),
        ),
        PopupMenuItem(
          value: 'audit',
          child: _overflowItem(Icons.history, l.auditLog),
        ),
        PopupMenuItem(
          value: 'syslog',
          child: _overflowItem(Icons.terminal, l.systemLog),
        ),
        PopupMenuItem(
          value: 'settings',
          child: _overflowItem(Icons.settings, context.commanderTr("Settings")),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'dual_panel',
          child: _overflowItem(
            ref.read(showDualPanelProvider)
                ? Icons.view_column
                : Icons.web_asset,
            ref.read(showDualPanelProvider) ? l.singlePanel : l.dualPanel,
            iconColor: ref.read(showDualPanelProvider)
                ? Theme.of(context).colorScheme.primary
                : null,
          ),
        ),
        PopupMenuItem(
          value: 'tree',
          child: _overflowItem(
            Icons.account_tree,
            ref.read(showTreeSidebarProvider)
                ? l.hideTreeSidebar
                : l.showTreeSidebar,
            iconColor: ref.read(showTreeSidebarProvider)
                ? Theme.of(context).colorScheme.primary
                : null,
          ),
        ),
        PopupMenuItem(
          value: 'gallery',
          child: _overflowItem(
            Icons.photo_library_outlined,
            context.galleryTr('Image gallery'),
          ),
        ),
        PopupMenuItem(
          value: 'tiles',
          child: _overflowItem(
            Icons.view_module_outlined,
            context.galleryTr('Tiles'),
          ),
        ),
        PopupMenuItem(
          value: 'grid_toggle',
          child: Builder(
            builder: (ctx) {
              final ap = ref.read(activePanelProvider);
              final vm = ap == PanelSide.local
                  ? ref.read(localViewModeProvider)
                  : ref.read(remoteViewModeProvider);
              final isGrid = vm == ViewMode.grid;
              return _overflowItem(
                isGrid ? Icons.view_list : Icons.grid_view,
                isGrid ? l.detailsList : l.gridView,
              );
            },
          ),
        ),
        PopupMenuItem(
          value: 'density',
          child: Builder(
            builder: (ctx) {
              final ap = ref.read(activePanelProvider);
              final mode = ref.read(panelViewModeProvider(ap));
              final isCompact = mode == PanelViewMode.full;
              return _overflowItem(
                isCompact ? Icons.density_large : Icons.density_small,
                isCompact ? l.largeItems : l.compactItems,
              );
            },
          ),
        ),
        PopupMenuItem(
          value: 'preview',
          child: _overflowItem(
            ref.read(showPreviewProvider)
                ? Icons.visibility
                : Icons.visibility_off,
            ref.read(showPreviewProvider) ? l.hidePreview : l.showPreview,
          ),
        ),
        if (auth.isEncryptionEnabled)
          PopupMenuItem(
            value: 'keys',
            child: _overflowItem(
              Icons.key,
              context.commanderTr("Key Management"),
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'shortcuts',
          child: _overflowItem(Icons.keyboard, l.keyboardShortcuts),
        ),
        PopupMenuItem(
          value: 'user_guide',
          child: _overflowItem(
            Icons.help_outline,
            HelpGuideStrings(context).text('title'),
          ),
        ),
        PopupMenuItem(
          value: 'about',
          child: _overflowItem(Icons.info_outline, l.about),
        ),
      ],
    );
  }

  /// Helper for overflow menu items — prevents Row overflow in narrow popups.
  static Widget _overflowItem(IconData icon, String label, {Color? iconColor}) {
    return Row(
      children: [
        Icon(icon, size: 20, color: iconColor),
        const SizedBox(width: 12),
        Expanded(child: Text(label)),
      ],
    );
  }

  /// Exchange the left (local) and right (remote) panel sources.
  /// Called by the AppBar swap button and Ctrl+U.
  Future<void> _swapPanels() async {
    await swapPanelSources(ref);
  }

  void _handleFKeyAction(
    BuildContext context,
    WidgetRef ref,
    FKeyAction action,
  ) {
    _log.debug(
      'action=${action.name} panel=${ref.read(activePanelProvider).name}',
    );
    switch (action) {
      case FKeyAction.view:
        viewSelectedFile(context, ref);
      case FKeyAction.edit:
        editSelectedFile(context, ref);
      case FKeyAction.copy:
        showCopyDialogFromSelection(context, ref);
      case FKeyAction.move:
        showMoveDialogFromSelection(context, ref);
      case FKeyAction.mkdir:
        showCreateFolderDialog(context, ref, ref.read(activePanelProvider));
      case FKeyAction.terminal:
        setTerminalVisible(ref, !ref.read(showTerminalProvider));
      case FKeyAction.delete:
        confirmDeleteSelected(context, ref);
    }
  }

  Widget _buildUserMenu(
    BuildContext context,
    AuthNotifier auth, {
    bool compact = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: PopupMenuButton<String>(
        popUpAnimationStyle: AnimationStyle.noAnimation,
        onSelected: (value) {
          if (value == 'logout') {
            confirmLogoutRiverpod(context, ref);
          }
        },
        itemBuilder: (context) => <PopupMenuEntry<String>>[
          PopupMenuItem<String>(
            enabled: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  auth.userEmail ?? context.commanderTr("User"),
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  context.commanderTr("Logged in"),
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ],
            ),
          ),
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            value: 'logout',
            child: Row(
              children: [
                const Icon(Icons.logout, size: 20),
                const SizedBox(width: 12),
                Text(context.commanderTr("Logout")),
              ],
            ),
          ),
        ],
        icon: compact ? const Icon(Icons.account_circle_outlined) : null,
        tooltip: compact
            ? auth.userEmail ?? context.commanderTr('Connected')
            : null,
        child: compact
            ? null
            : Chip(
                avatar: const Icon(Icons.account_circle, size: 20),
                label: Text(
                  auth.userEmail ?? context.commanderTr("Connected"),
                  style: const TextStyle(fontSize: 13),
                ),
              ),
      ),
    );
  }

  Widget _buildDrawer(BuildContext context) {
    final auth = ref.watch(authProvider);
    final transfers = ref.watch(transferProvider);

    return Drawer(
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          DrawerHeader(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primaryContainer,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.cloud,
                  size: 48,
                  color: Theme.of(context).colorScheme.onPrimaryContainer,
                ),
                const SizedBox(height: 8),
                Text(
                  AppLocalizations.of(context)!.appTitle,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    color: Theme.of(context).colorScheme.onPrimaryContainer,
                  ),
                ),
                if (auth.isConnected) ...[
                  const SizedBox(height: 4),
                  Text(
                    auth.userEmail ?? context.commanderTr("Connected"),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onPrimaryContainer,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (!auth.isConnected)
            ListTile(
              leading: const Icon(Icons.login),
              title: Text(context.commanderTr("Connect to Cloud")),
              onTap: () {
                Navigator.pop(context);
                showConnectionDialogScreen(context);
              },
            )
          else ...[
            ListTile(
              leading: const Icon(Icons.sync_alt),
              title: Text(context.commanderTr("Operations")),
              subtitle: transfers.operations.isEmpty
                  ? Text(context.commanderTr("No active operations"))
                  : Text(
                      context.commanderTr("{0} operation(s)", [
                        transfers.operations.length,
                      ]),
                    ),
              onTap: () {
                Navigator.pop(context);
              },
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.refresh),
              title: Text(context.commanderTr("Refresh All")),
              onTap: () {
                Navigator.pop(context);
                ref.read(panelProvider(PanelSide.local)).refresh();
                ref.read(panelProvider(PanelSide.remote)).refresh();
              },
            ),
            ListTile(
              leading: const Icon(Icons.clear_all),
              title: Text(context.commanderTr("Clear Selections")),
              onTap: () {
                Navigator.pop(context);
                ref.read(panelProvider(PanelSide.local)).clearSelection();
                ref.read(panelProvider(PanelSide.remote)).clearSelection();
              },
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.history),
              title: Text(context.commanderTr("Audit Log")),
              onTap: () {
                Navigator.pop(context);
                showAuditLogDialog(context);
              },
            ),
            ListTile(
              leading: const Icon(Icons.settings),
              title: Text(context.commanderTr("Settings")),
              onTap: () {
                Navigator.pop(context);
                showSettingsDialog(context);
              },
            ),
            // External editor preference
            Consumer(
              builder: (ctx, cref, _) {
                final preferExternal = cref.watch(preferExternalEditorProvider);
                return SwitchListTile(
                  secondary: const Icon(Icons.open_in_new),
                  title: Text(context.commanderTr("Prefer System Editor")),
                  subtitle: Text(
                    preferExternal
                        ? context.commanderTr(
                            "Edit opens with the OS default app",
                          )
                        : context.commanderTr("Edit opens built-in editor"),
                    style: const TextStyle(fontSize: 11),
                  ),
                  value: preferExternal,
                  onChanged: (_) =>
                      cref.read(preferExternalEditorProvider.notifier).toggle(),
                );
              },
            ),
            // Windows Explorer integration (Windows desktop only)
            if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows)
              _WindowsExplorerIntegrationTile(),
            const Divider(),
            // F-Key Bar visibility toggle
            Consumer(
              builder: (ctx, cref, _) {
                final fkeyVisible = cref.watch(fkeyBarVisibleProvider);
                return SwitchListTile(
                  secondary: const Icon(Icons.keyboard_alt_outlined),
                  title: Text(context.commanderTr("F-Key Bar")),
                  subtitle: Text(
                    fkeyVisible
                        ? context.commanderTr("F3–F8 bar is shown")
                        : context.commanderTr("F3–F8 bar is hidden"),
                    style: const TextStyle(fontSize: 11),
                  ),
                  value: fkeyVisible,
                  onChanged: (_) =>
                      cref.read(fkeyBarVisibleProvider.notifier).toggle(),
                );
              },
            ),
            // Selection action bar (touch/tablet mode)
            Consumer(
              builder: (ctx, cref, _) {
                final show = cref.watch(showSelectionBarProvider);
                return SwitchListTile(
                  secondary: const Icon(Icons.checklist),
                  title: Text(context.commanderTr("Selection Bar")),
                  subtitle: Text(
                    show
                        ? context.commanderTr(
                            "Action bar shown when files are selected (touch mode)",
                          )
                        : context.commanderTr(
                            "Hidden — use F-keys / keyboard (DC mode)",
                          ),
                    style: const TextStyle(fontSize: 11),
                  ),
                  value: show,
                  onChanged: (v) =>
                      cref.read(showSelectionBarProvider.notifier).state = v,
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.terminal),
              title: Text(context.commanderTr("Custom commands")),
              subtitle: Text(
                context.commanderTr("Commands use verified local files."),
                style: const TextStyle(fontSize: 11),
              ),
              onTap: () {
                Navigator.pop(context);
                showCustomCommandsDialog(
                  context,
                  ref,
                  ref.read(activePanelProvider),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.keyboard),
              title: Text(context.commanderTr("Keyboard Shortcuts")),
              onTap: () {
                Navigator.pop(context);
                showKeyboardShortcutsDialog(context);
              },
            ),
            ListTile(
              leading: const Icon(Icons.lock_outline),
              title: Text(context.commanderTr("App Lock")),
              onTap: () async {
                Navigator.pop(context);
                final lockService = ref.read(appLockServiceProvider);
                final enabled = await lockService.isEnabled();
                if (!context.mounted) return;
                if (enabled) {
                  // Show options: change or disable
                  final action = await showDialog<String>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: Text(context.commanderTr("App Lock")),
                      content: Text(
                        context.commanderTr("App lock is currently enabled."),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, 'disable'),
                          child: Text(context.commanderTr("Disable")),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, 'change'),
                          child: Text(context.commanderTr("Change Code")),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: Text(context.commanderTr("Cancel")),
                        ),
                      ],
                    ),
                  );
                  if (action == 'disable') {
                    await lockService.disable();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(context.commanderTr("App lock disabled")),
                      ),
                    );
                  } else if (action == 'change') {
                    if (!context.mounted) return;
                    showDialog(
                      context: context,
                      builder: (_) => AppLockSetupDialog(
                        lockService: lockService,
                        isChanging: true,
                      ),
                    );
                  }
                } else {
                  if (!context.mounted) return;
                  showDialog(
                    context: context,
                    builder: (_) =>
                        AppLockSetupDialog(lockService: lockService),
                  );
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: Text(context.commanderTr("About")),
              onTap: () {
                Navigator.pop(context);
                showDialog(
                  context: context,
                  builder: (context) => const AboutAppDialog(),
                );
              },
            ),
            const Divider(),
            ListTile(
              leading: Icon(
                Icons.logout,
                color: Theme.of(context).colorScheme.error,
              ),
              title: Text(
                context.commanderTr("Logout"),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              onTap: () {
                Navigator.pop(context);
                confirmLogoutRiverpod(context, ref);
              },
            ),
          ],
          const Divider(),
          Consumer(
            builder: (ctx, cref, _) {
              final enabled = cref.watch(crashReportingEnabledProvider);
              return SwitchListTile(
                secondary: const Icon(Icons.health_and_safety_outlined),
                title: Text(context.commanderTr("Local Crash Diagnostics")),
                subtitle: Text(
                  enabled
                      ? context.commanderTr(
                          "Stores sanitized crash reports on this device",
                        )
                      : context.commanderTr(
                          "Off — no crash reports are retained",
                        ),
                  style: const TextStyle(fontSize: 11),
                ),
                value: enabled,
                onChanged: (value) => cref
                    .read(crashReportingEnabledProvider.notifier)
                    .setEnabled(value),
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.monitor_heart_outlined),
            title: Text(context.commanderTr("Diagnostics")),
            subtitle: Text(
              context.commanderTr("Review, copy, or clear local crash reports"),
              style: const TextStyle(fontSize: 11),
            ),
            onTap: () {
              Navigator.pop(context);
              _showDiagnosticsDialog(context);
            },
          ),
        ],
      ),
    );
  }

  Future<void> _showDiagnosticsDialog(BuildContext context) async {
    final d = BrowserDrawerStrings(context);
    final service = ref.read(crashReportingServiceProvider);
    final results = await Future.wait([
      service.getRecentReports(20),
      PlatformDiagnostics.collect(),
    ]);
    final reports = results[0] as List<CrashReport>;
    final platformDiagnostics = results[1] as PlatformDiagnostics;
    if (!context.mounted) return;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.commanderTr("Local Diagnostics")),
        content: SizedBox(
          width: 560,
          child: ListView(
            shrinkWrap: true,
            children: [
              Text(
                context.commanderTr("Platform checks"),
                style: Theme.of(dialogContext).textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
              ...platformDiagnostics.displayValues.entries.map(
                (entry) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      SizedBox(width: 150, child: Text(d.text(entry.key))),
                      Expanded(child: Text(d.text(entry.value))),
                    ],
                  ),
                ),
              ),
              const Divider(height: 24),
              Text(
                context.commanderTr("Crash reports"),
                style: Theme.of(dialogContext).textTheme.titleSmall,
              ),
              if (reports.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    context.commanderTr(
                      "No crash reports are stored on this device.",
                    ),
                  ),
                )
              else
                ...reports.map(
                  (report) => ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.error_outline),
                    title: Text(
                      report.errorMessage,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${report.timestamp.toLocal()} · ${report.platformInfo.os}',
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          if (reports.isNotEmpty)
            TextButton.icon(
              onPressed: () async {
                final exported = await service.exportReports();
                await Clipboard.setData(ClipboardData(text: exported));
                if (dialogContext.mounted) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    SnackBar(
                      content: Text(context.commanderTr("Diagnostics copied")),
                    ),
                  );
                }
              },
              icon: const Icon(Icons.copy),
              label: Text(context.commanderTr("Copy")),
            ),
          if (reports.isNotEmpty)
            TextButton.icon(
              onPressed: () async {
                await service.clearReports();
                if (dialogContext.mounted) Navigator.pop(dialogContext);
              },
              icon: const Icon(Icons.delete_outline),
              label: Text(context.commanderTr("Clear")),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(context.commanderTr("Close")),
          ),
        ],
      ),
    );
  }
}

/// Settings drawer tile that toggles Windows Explorer context menu integration.
/// Only rendered on Windows desktop (guarded at the call site as well).
class _WindowsExplorerIntegrationTile extends StatefulWidget {
  @override
  State<_WindowsExplorerIntegrationTile> createState() =>
      _WindowsExplorerIntegrationTileState();
}

class _WindowsExplorerIntegrationTileState
    extends State<_WindowsExplorerIntegrationTile> {
  final _service = WindowsIntegrationService();
  bool _registered = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _checkStatus();
  }

  Future<void> _checkStatus() async {
    final registered = await _service.isContextMenuRegistered();
    if (mounted) {
      setState(() {
        _registered = registered;
        _loading = false;
      });
    }
  }

  Future<void> _toggle(bool enable) async {
    setState(() => _loading = true);
    final success = enable
        ? await _service.registerContextMenu()
        : await _service.unregisterContextMenu();

    if (mounted) {
      setState(() {
        _loading = false;
        if (success) _registered = enable;
      });

      if (!success) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              enable
                  ? context.commanderTr(
                      "Failed to register context menu. Check app permissions.",
                    )
                  : context.commanderTr("Failed to unregister context menu."),
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      secondary: _loading
          ? const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.folder_open),
      title: Text(context.commanderTr("Windows Explorer Integration")),
      subtitle: Text(
        _registered
            ? context.commanderTr("Right-click files to upload to CrispCloud")
            : context.commanderTr(
                "Add \"Upload to CrispCloud\" to Explorer context menu",
              ),
        style: const TextStyle(fontSize: 11),
      ),
      value: _registered,
      onChanged: _loading ? null : _toggle,
    );
  }
}
