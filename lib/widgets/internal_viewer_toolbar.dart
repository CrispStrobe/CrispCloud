part of 'internal_viewer_dialog.dart';

extension _ViewerToolbar on _InternalViewerDialogState {
  Widget _viewModeMenu() => PopupMenuButton<VoidCallback>(
    key: const ValueKey('viewer-mode-menu'),
    tooltip: context.commanderTr('View mode'),
    icon: const Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.view_list_outlined, size: 18),
        Icon(Icons.arrow_drop_down, size: 16),
      ],
    ),
    position: PopupMenuPosition.under,
    useRootNavigator: true,
    onSelected: (changeView) => changeView(),
    itemBuilder: (_) {
      final presentations = switch (_mode) {
        ViewerMode.pdf => _pdfViews(),
        ViewerMode.html => _htmlViews(),
        ViewerMode.xml => _xmlViews(),
        ViewerMode.office => _officeViews(),
        _ => const <PopupMenuEntry<VoidCallback>>[],
      };
      return [
        _viewModeOption(null),
        for (final mode in [
          ViewerMode.text,
          ViewerMode.ascii,
          ViewerMode.binary,
          ViewerMode.hex,
          if (_autoMode == ViewerMode.image &&
              !_imageDecodeFailed &&
              (_source?.size ?? 0) > 0 &&
              (_source?.size ?? 0) <= kViewerFullDataCap)
            ViewerMode.image,
          if (_autoMode case final detected?
              when detected != ViewerMode.image &&
                  detected != ViewerMode.text &&
                  detected != ViewerMode.ascii &&
                  detected != ViewerMode.binary &&
                  detected != ViewerMode.hex &&
                  detected != ViewerMode.unsupported)
            detected,
          if (_autoMode != ViewerMode.archive &&
              _viewName.toLowerCase().endsWith('.exe'))
            ViewerMode.archive,
        ])
          _viewModeOption(mode),
        if (presentations.isNotEmpty) ...[
          const PopupMenuDivider(),
          ...presentations,
        ],
      ];
    },
  );

  PopupMenuEntry<VoidCallback> _viewModeOption(ViewerMode? mode) =>
      CheckedPopupMenuItem<VoidCallback>(
        key: ValueKey('viewer-mode-${mode?.name ?? 'auto'}'),
        value: () => _selectMode(mode ?? _autoMode),
        checked: _mode == (mode ?? _autoMode),
        child: Text(
          context.commanderTr(mode == null ? 'Auto' : _modeLabelOf(mode)),
        ),
      );

  PopupMenuEntry<VoidCallback> _viewOption(
    String label,
    bool selected,
    VoidCallback changeView,
  ) => CheckedPopupMenuItem<VoidCallback>(
    value: changeView,
    checked: selected,
    child: Text(label),
  );

  List<Widget> _modeToolbarActions() => [
    if (_canWrapText)
      IconButton(
        key: const ValueKey('viewer-word-wrap'),
        tooltip: CodeDocumentUiStrings(context).text('wrap'),
        icon: const Icon(Icons.wrap_text, size: 20),
        isSelected: _wordWrap,
        onPressed: _toggleWordWrap,
      ),
    if (_mode == ViewerMode.hex) ...[
      IconButton(
        key: const ValueKey('viewer-binary-structure'),
        tooltip: BinaryStructureStrings(context).text('inspect'),
        icon: const Icon(Icons.account_tree_outlined, size: 20),
        onPressed: _inspectingStructure
            ? null
            : () => unawaited(_showBinaryStructure()),
      ),
      IconButton(
        key: const ValueKey('viewer-partition-structure'),
        tooltip: DiskPartitionStrings(context).text('inspect'),
        icon: const Icon(Icons.storage_outlined, size: 20),
        onPressed: _inspectingStructure
            ? null
            : () => unawaited(_showDiskPartitions()),
      ),
    ],
    if (supportsSpreadsheetTextImport(_viewName) &&
        widget.bytesOverride == null)
      IconButton(
        key: const ValueKey('viewer-import-spreadsheet'),
        icon: const Icon(Icons.table_chart_outlined, size: 18),
        tooltip: CsvSpreadsheetStrings(context).text('action'),
        onPressed: () => unawaited(
          showCsvSpreadsheetImportForFile(
            context,
            ref,
            widget.file,
            widget.side,
            origin: _origin,
          ),
        ),
      ),
    if (_mode == ViewerMode.office &&
        supportsInstalledOfficePreview &&
        isInstalledOfficePreviewFileName(_expansionName ?? _viewName))
      IconButton(
        key: const ValueKey('viewer-installed-office-preview'),
        tooltip: InstalledOfficePreviewStrings(Localizations.localeOf(context))
            .text('title'),
        icon: const Icon(Icons.desktop_windows_outlined, size: 18),
        onPressed: _installedOfficePreviewOpening
            ? null
            : () => unawaited(_openInstalledOfficePreview()),
      ),
    if (_mode == ViewerMode.office && _systemPreviewService.isSupported)
      IconButton(
        tooltip: context.commanderTr('Open in system preview (Quick Look)'),
        icon: const Icon(Icons.open_in_new, size: 18),
        onPressed: () => unawaited(_openSystemPreview()),
      ),
  ];

  void _choosePdfBackend(PdfViewerBackend backend) {
    _pdfAttempts.clear();
    _pdfBackend = backend;
    _pdfShowText = false;
    if (_source == null || _loading || _error != null) {
      _reload(preferredMode: ViewerMode.pdf);
    } else {
      _selectMode(ViewerMode.pdf);
    }
  }

  bool _tryPdfFallback(PdfViewerBackend failed, {bool nativeFirst = false}) {
    if (!mounted || _mode != ViewerMode.pdf || _pdfBackend != failed) {
      return false;
    }
    _pdfAttempts.add(failed);
    final next = <PdfViewerBackend>[
      if (nativeFirst) PdfViewerBackend.native,
      if (_preferredPdfFallback case final preferred?) preferred,
      ...PdfViewerBackend.values,
    ].where((backend) => !_pdfAttempts.contains(backend)).firstOrNull;
    if (next == null) return false;
    _log.warn(
      'PDF viewer ${failed.name} could not open the file; trying ${next.name}.',
    );
    _pdfBackend = next;
    _selectMode(ViewerMode.pdf);
    return true;
  }

  Widget _pdfBackendMenu() => PopupMenuButton<PdfViewerBackend>(
    key: const ValueKey('pdf-viewer-backend'),
    popUpAnimationStyle: AnimationStyle.noAnimation,
    initialValue: _pdfBackend,
    itemBuilder: (_) => [
      for (final backend in PdfViewerBackend.values)
        PopupMenuItem(
          value: backend,
          child: Text(context.commanderTr(pdfViewerBackendLabel(backend))),
        ),
    ],
    onSelected: _choosePdfBackend,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            context.commanderTr(
              pdfViewerBackendLabel(_pdfBackend ?? PdfViewerBackend.pdfEditor),
            ),
          ),
          const Icon(Icons.arrow_drop_down),
        ],
      ),
    ),
  );

  List<PopupMenuEntry<VoidCallback>> _pdfViews() => [
    _viewOption(context.commanderTr('Pages'), !_pdfShowText, () {
      _updateView(() => _pdfShowText = false);
    }),
    _viewOption(context.commanderTr('Extracted text'), _pdfShowText, () {
      _updateView(() => _pdfShowText = true);
      if (_pdfText == null && !_pdfTextLoading && _pdfTextError == null) {
        unawaited(_loadPdfText());
      }
    }),
  ];

  List<PopupMenuEntry<VoidCallback>> _htmlViews() => [
    _viewOption(context.commanderTr('Rendered'), _htmlRendered, () {
      _updateView(() => _htmlRendered = true);
    }),
    _viewOption(context.commanderTr('Source'), !_htmlRendered, () {
      _updateView(() => _htmlRendered = false);
    }),
  ];

  List<PopupMenuEntry<VoidCallback>> _xmlViews() => [
    _viewOption(context.commanderTr('Tree'), _xmlTree && !_xmlTools, () {
      _updateView(() {
        _xmlTree = true;
        _xmlTools = false;
      });
    }),
    _viewOption(context.commanderTr('Source'), !_xmlTree && !_xmlTools, () {
      _updateView(() {
        _xmlTree = false;
        _xmlTools = false;
      });
    }),
    _viewOption(DocumentViewerStrings(context).text('xmlTools'), _xmlTools, () {
      _updateView(() {
        _xmlTree = false;
        _xmlTools = true;
      });
      unawaited(_loadXmlTools());
    }),
  ];

  List<PopupMenuEntry<VoidCallback>> _officeViews() {
    if (_documentPreviewBytes != null) {
      if (_browserDocumentKind != DocumentPreviewKind.ppt) return const [];
      final strings = DocumentViewerStrings(context);
      return [
        _viewOption(strings.text('preview'), !_documentTextFallback, () {
          _resetSearchResults();
          _updateView(() {
            _documentTextFallback = false;
            _legacyPptExplicitPreview = true;
            _viewNote = null;
          });
        }),
        _viewOption(strings.text('nativeText'), _documentTextFallback, () {
          _resetSearchResults();
          _updateView(() => _documentTextFallback = true);
          if (_officeDoc == null) {
            unawaited(_loadNativePpt());
          } else if (_searchOpen && _searchController.text.isNotEmpty) {
            unawaited(_runSearch(_searchController.text));
          }
        }),
      ];
    }
    if (_sheetController != null) {
      return [
        _viewOption('Grid', !_legacySpreadsheet, () {
          _updateView(() {
            _legacySpreadsheet = false;
            _officeView = _OfficeView.grid;
          });
        }),
        _viewOption(
          _isLegacyExcelName ? 'Legacy' : 'Table',
          _legacySpreadsheet,
          () {
            unawaited(_showLegacySpreadsheet());
          },
        ),
      ];
    }
    final document = _officeDoc;
    if (document == null) return const [];
    final lowerName = _viewName.toLowerCase();
    final legacyOffice =
        lowerName.endsWith('.ppt') ||
        lowerName.endsWith('.pps') ||
        lowerName.endsWith('.pot') ||
        lowerName.endsWith('.rtf') ||
        lowerName.endsWith('.doc') ||
        lowerName.endsWith('.dot') ||
        lowerName.endsWith('.odt') ||
        lowerName.endsWith('.ods') ||
        lowerName.endsWith('.odp');
    final options = <_OfficeView>[
      if (document.deck != null) _OfficeView.slides,
      if (!legacyOffice &&
          document.notice != OfficePreviewNotice.spreadsheetAddinPreview)
        _OfficeView.pages,
      if (document.kind == OfficeDocumentKind.spreadsheet &&
          (document.csv?.isNotEmpty ?? false))
        _OfficeView.table,
      _OfficeView.formatted,
      _OfficeView.text,
      if (document.rawXml?.isNotEmpty ?? false) _OfficeView.raw,
    ];
    return [
      for (final option in options)
        _viewOption(
          option == _OfficeView.text
              ? context.commanderTr('Extracted text')
              : context.commanderTr(_officeViewLabel(option)),
          _officeView == option,
          () {
            _updateView(() => _officeView = option);
            if (option == _OfficeView.pages) unawaited(_loadOfficePages());
          },
        ),
    ];
  }

  Widget _inlineSearch(ThemeData theme) {
    final textSearch = _mode == ViewerMode.text || _usesExtractedTextSearch;
    final total = _totalMatches;
    final position = _matchIndex >= 0 ? '${_matchBase + _matchIndex + 1}' : '0';
    return SizedBox(
      width: math.min(340, MediaQuery.sizeOf(context).width),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('viewer-search-input'),
                controller: _searchController,
                focusNode: _searchFocus,
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: _mode == ViewerMode.hex
                      ? InternalViewerStrings(context).text('hexHint')
                      : context.commanderTr(
                          textSearch
                              ? "Search text"
                              : "Search text or 0x… bytes",
                        ),
                  border: const OutlineInputBorder(),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                ),
                onChanged: _onSearchChanged,
                onSubmitted: _onSearchSubmitted,
              ),
            ),
            if (textSearch)
              IconButton(
                key: const ValueKey('viewer-match-case'),
                tooltip: context.commanderTr("Match case"),
                isSelected: _matchCase,
                icon: const Icon(Icons.text_fields, size: 18),
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  _updateView(() => _matchCase = !_matchCase);
                  _runSearch(_searchController.text);
                },
              ),
            const SizedBox(width: 4),
            Text(
              '$position/$total',
              style: TextStyle(
                fontSize: 12,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (_searching)
              IconButton(
                tooltip: context.commanderTr("Stop search"),
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                onPressed: () => _updateView(() {
                  _resetSearchResults();
                  _searchNote = context.commanderTr("Search cancelled");
                }),
                visualDensity: VisualDensity.compact,
              ),
            IconButton(
              tooltip: InternalViewerStrings(context).text('previous'),
              icon: const Icon(Icons.keyboard_arrow_up, size: 18),
              onPressed: _searching || _matches.isEmpty
                  ? null
                  : () => _gotoMatch(-1),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            ),
            IconButton(
              tooltip: InternalViewerStrings(context).text('next'),
              icon: const Icon(Icons.keyboard_arrow_down, size: 18),
              onPressed: _searching || _matches.isEmpty
                  ? null
                  : () => _gotoMatch(1),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            ),
            IconButton(
              tooltip: InternalViewerStrings(context).text('closeSearch'),
              icon: const Icon(Icons.close, size: 18),
              onPressed: _toggleSearch,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            ),
          ],
        ),
      ),
    );
  }
}
