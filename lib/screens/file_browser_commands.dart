part of 'file_browser_screen.dart';

extension _BrowserCommands on _FileBrowserScreenState {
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
      available: () => editorChoiceTarget(_activePanel(ref)) != null,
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
      currentDistribution.isMacAppStore
          ? MountDialogStrings(context).text('finderTitle')
          : context.commanderTr('Mount...'),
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
      if (command == null ||
          (action == ShortcutAction.chooseEditor &&
              (editorChoiceTarget(_activePanel(ref))?.name
                      .toLowerCase()
                      .endsWith('.pdf') ??
                  false))) {
        continue;
      }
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
    commands.removeWhere((key, _) => !browserCommandAllowed(key));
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
}
