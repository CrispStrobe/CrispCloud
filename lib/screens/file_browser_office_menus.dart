part of 'file_browser_screen.dart';

extension _BrowserOfficeMenus on _FileBrowserScreenState {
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
}
