part of 'internal_viewer_dialog.dart';

extension _ViewerToolbar on _InternalViewerDialogState {
  Widget _buildToolbar(ThemeData theme) {
    final extraModes =
        <ViewerMode>[
          ViewerMode.markdown,
          ViewerMode.html,
          ViewerMode.xml,
          ViewerMode.pdf,
          ViewerMode.media,
          ViewerMode.lyrics,
          ViewerMode.font,
          ViewerMode.model3d,
          ViewerMode.csv,
          ViewerMode.office,
          ViewerMode.email,
          ViewerMode.archive,
        ].where(
          (mode) =>
              mode == _autoMode ||
              (mode == ViewerMode.archive &&
                  _viewName.toLowerCase().endsWith('.exe')),
        );

    return Container(
      height: math.max(48, MediaQuery.textScalerOf(context).scale(16) + 40),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                children: [
                  _modeChip('Auto', null),
                  _modeChip(
                    InternalViewerStrings(context).text('text'),
                    ViewerMode.text,
                  ),
                  _modeChip('ASCII', ViewerMode.ascii),
                  _modeChip(
                    InternalViewerStrings(context).text('binary'),
                    ViewerMode.binary,
                  ),
                  _modeChip('Hex', ViewerMode.hex),
                  if (_canWrapText)
                    IconButton(
                      key: const ValueKey('viewer-word-wrap'),
                      tooltip: CodeDocumentUiStrings(context).text('wrap'),
                      icon: const Icon(Icons.wrap_text, size: 20),
                      isSelected: _wordWrap,
                      onPressed: _toggleWordWrap,
                    ),
                  if (_mode == ViewerMode.hex)
                    IconButton(
                      key: const ValueKey('viewer-binary-structure'),
                      tooltip: BinaryStructureStrings(context).text('inspect'),
                      icon: const Icon(Icons.account_tree_outlined, size: 20),
                      onPressed: _inspectingStructure
                          ? null
                          : () => unawaited(_showBinaryStructure()),
                    ),
                  if (_mode == ViewerMode.hex)
                    IconButton(
                      key: const ValueKey('viewer-partition-structure'),
                      tooltip: DiskPartitionStrings(context).text('inspect'),
                      icon: const Icon(Icons.storage_outlined, size: 20),
                      onPressed: _inspectingStructure
                          ? null
                          : () => unawaited(_showDiskPartitions()),
                    ),
                  if (_autoMode == ViewerMode.image &&
                      !_imageDecodeFailed &&
                      (_source?.size ?? 0) > 0 &&
                      (_source?.size ?? 0) <= kViewerFullDataCap)
                    _modeChip(
                      InternalViewerStrings(context).text('image'),
                      ViewerMode.image,
                    ),
                  for (final mode in extraModes)
                    _modeChip(_modeLabelOf(mode), mode),
                  if (supportsSpreadsheetTextImport(_viewName) &&
                      widget.bytesOverride == null)
                    ActionChip(
                      key: const ValueKey('viewer-import-spreadsheet'),
                      avatar: const Icon(Icons.table_chart_outlined, size: 18),
                      label: Text(
                        CsvSpreadsheetStrings(context).text('action'),
                      ),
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

                  if (_mode == ViewerMode.pdf) _pdfViewToggle(),
                  if (_mode == ViewerMode.html) _htmlViewToggle(),
                  if (_mode == ViewerMode.xml) _xmlViewToggle(),
                  if (_mode == ViewerMode.office) _officeViewToggle(),
                  if (_mode == ViewerMode.office &&
                      supportsInstalledOfficePreview &&
                      isInstalledOfficePreviewFileName(
                        _expansionName ?? _viewName,
                      ))
                    IconButton(
                      key: const ValueKey('viewer-installed-office-preview'),
                      tooltip: InstalledOfficePreviewStrings(
                        Localizations.localeOf(context),
                      ).text('title'),
                      icon: const Icon(
                        Icons.desktop_windows_outlined,
                        size: 18,
                      ),
                      onPressed: _installedOfficePreviewOpening
                          ? null
                          : () => unawaited(_openInstalledOfficePreview()),
                      visualDensity: VisualDensity.compact,
                    ),
                  if (_mode == ViewerMode.office &&
                      _systemPreviewService.isSupported)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: IconButton(
                        tooltip: context.commanderTr(
                          "Open in system preview (Quick Look)",
                        ),
                        icon: const Icon(Icons.open_in_new, size: 18),
                        onPressed: () => unawaited(_openSystemPreview()),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (_searchOpen) _inlineSearch(theme),
        ],
      ),
    );
  }

  Widget _modeChip(String label, ViewerMode? mode) {
    final selected = mode == null ? _mode == _autoMode : _mode == mode;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 8),
      child: ChoiceChip(
        label: Text(
          context.commanderTr(label),
          style: const TextStyle(fontSize: 12),
        ),
        selected: selected,
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        onSelected: (_) => _selectMode(mode ?? _autoMode),
      ),
    );
  }

  ButtonStyle get _compactButtonStyle => const ButtonStyle(
    visualDensity: VisualDensity.compact,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8)),
    textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 12)),
  );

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

  Widget _pdfViewToggle() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SegmentedButton<bool>(
            style: _compactButtonStyle,
            segments: [
              ButtonSegment(
                value: false,
                label: Text(context.commanderTr("Pages")),
              ),
              ButtonSegment(
                value: true,
                label: Text(context.commanderTr("Text")),
              ),
            ],
            selected: {_pdfShowText},
            onSelectionChanged: (selection) {
              final showText = selection.first;
              _updateView(() => _pdfShowText = showText);
              if (showText &&
                  _pdfText == null &&
                  !_pdfTextLoading &&
                  _pdfTextError == null) {
                unawaited(_loadPdfText());
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _htmlViewToggle() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: SegmentedButton<bool>(
        style: _compactButtonStyle,
        segments: [
          ButtonSegment(
            value: true,
            label: Text(context.commanderTr("Rendered")),
          ),
          ButtonSegment(
            value: false,
            label: Text(context.commanderTr("Source")),
          ),
        ],
        selected: {_htmlRendered},
        onSelectionChanged: (selection) =>
            _updateView(() => _htmlRendered = selection.first),
      ),
    );
  }

  Widget _xmlViewToggle() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: SegmentedButton<String>(
        style: _compactButtonStyle,
        segments: [
          ButtonSegment(
            value: 'tree',
            label: Text(context.commanderTr("Tree")),
          ),
          ButtonSegment(
            value: 'source',
            label: Text(context.commanderTr("Source")),
          ),
          ButtonSegment(
            value: 'tools',
            label: Text(DocumentViewerStrings(context).text('xmlTools')),
          ),
        ],
        selected: {
          _xmlTools
              ? 'tools'
              : _xmlTree
              ? 'tree'
              : 'source',
        },
        onSelectionChanged: (selection) {
          final value = selection.first;
          _updateView(() {
            _xmlTools = value == 'tools';
            _xmlTree = value == 'tree';
          });
          if (_xmlTools) unawaited(_loadXmlTools());
        },
      ),
    );
  }

  Widget _officeViewToggle() {
    if (_documentPreviewBytes != null) {
      if (_browserDocumentKind != DocumentPreviewKind.ppt) {
        return const SizedBox.shrink();
      }
      final strings = DocumentViewerStrings(context);
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: SegmentedButton<bool>(
          style: _compactButtonStyle,
          segments: [
            ButtonSegment(value: false, label: Text(strings.text('preview'))),
            if (_browserDocumentKind == DocumentPreviewKind.ppt)
              ButtonSegment(
                value: true,
                label: Text(strings.text('nativeText')),
              ),
          ],
          selected: {_documentTextFallback},
          onSelectionChanged: (selection) {
            _resetSearchResults();
            _updateView(() {
              _documentTextFallback = selection.first;
              if (!_documentTextFallback) {
                _legacyPptExplicitPreview = true;
                _viewNote = null;
              }
            });
            if (_documentTextFallback) {
              if (_officeDoc == null) {
                unawaited(_loadNativePpt());
              } else if (_searchOpen && _searchController.text.isNotEmpty) {
                unawaited(_runSearch(_searchController.text));
              }
            }
          },
        ),
      );
    }
    if (_sheetController != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: SegmentedButton<bool>(
          style: _compactButtonStyle,
          segments: [
            const ButtonSegment(value: false, label: Text('Grid')),
            ButtonSegment(
              value: true,
              label: Text(_isLegacyExcelName ? 'Legacy' : 'Table'),
            ),
          ],
          selected: {_legacySpreadsheet},
          onSelectionChanged: (selection) {
            final legacy = selection.first;
            if (legacy) {
              unawaited(_showLegacySpreadsheet());
            } else {
              _updateView(() {
                _legacySpreadsheet = false;
                _officeView = _OfficeView.grid;
              });
              if (_sheetController == null) {
                unawaited(_prepareForMode(_mode, ++_prepareToken));
              }
            }
          },
        ),
      );
    }
    final document = _officeDoc;
    if (document == null) return const SizedBox.shrink();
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
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: SegmentedButton<_OfficeView>(
        style: _compactButtonStyle,
        segments: [
          for (final option in options)
            ButtonSegment(
              value: option,
              label: Text(context.commanderTr(_officeViewLabel(option))),
            ),
        ],
        selected: {_officeView},
        onSelectionChanged: (selection) {
          final view = selection.first;
          _updateView(() => _officeView = view);
          if (view == _OfficeView.pages) unawaited(_loadOfficePages());
        },
      ),
    );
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
