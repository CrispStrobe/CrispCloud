part of 'file_browser_screen.dart';

extension _BrowserPlatformMenus on _FileBrowserScreenState {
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
}
