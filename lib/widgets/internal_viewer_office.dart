part of 'internal_viewer_dialog.dart';

extension _ViewerOffice on _InternalViewerDialogState {
  // -------------------------------------------------------------------------
  // Office documents (formatted Markdown / table / text / raw XML)
  // -------------------------------------------------------------------------

  Future<void> _openInstalledOfficePreview() async {
    if (_installedOfficePreviewOpening) return;
    final token = _prepareToken;
    final loadToken = _loadToken;
    bool current() =>
        mounted && token == _prepareToken && loadToken == _loadToken;
    final sourceName = _expansionName ?? _viewName;
    _updateView(() => _installedOfficePreviewOpening = true);
    try {
      final bytes = await _ensureFullData();
      if (!mounted || !current()) return;
      await showInstalledOfficePreviewDialog(
        context,
        sourceName: sourceName,
        bytes: bytes,
        discover: ref.read(installedOfficeDiscoveryProvider),
        convert: ref.read(installedOfficeConversionProvider),
        onPreviewPdf: (pdf, name) async {
          if (!current()) return;
          await showInternalViewer(
            context,
            file: FileItem(name: name, isFolder: false, size: pdf.length),
            side: widget.side,
            bytesOverride: pdf,
            displayName: name,
          );
        },
      );
    } catch (error) {
      if (mounted && current()) {
        _showSnack(localizedFileBytesError(context, error));
      }
    } finally {
      if (mounted) _updateView(() => _installedOfficePreviewOpening = false);
    }
  }

  Future<void> _openSystemPreview() async {
    final token = _loadToken;
    try {
      final data = await _ensureFullData();
      if (!mounted || token != _loadToken) return;
      await _systemPreviewService.show(data, _viewName);
    } catch (e) {
      if (!mounted) return;
      _showSnack(
        InternalViewerStrings(
          context,
        ).withNumber('previewError', localizedNativePreviewError(context, e)),
      );
    }
  }

  Future<void> _loadOfficePages() async {
    if (_officePdfLoading ||
        _officePdfController != null ||
        _officePageController != null) {
      return;
    }
    final token = _prepareToken;
    final loadToken = _loadToken;
    bool current() =>
        mounted && token == _prepareToken && loadToken == _loadToken;
    _updateView(() {
      _officePdfLoading = true;
      _officePdfError = null;
    });
    try {
      final data = await _ensureFullData();
      if (!current()) return;
      final pages = await loadOfficePagePreview(
        data,
        filename: _expansionName ?? _viewName,
        local: _origin?.source.isLocal ?? false,
      );
      if (!current()) {
        pages?.dispose();
        return;
      }
      if (pages != null) {
        _updateView(() {
          _officePageController = pages;
          _officePdfLoading = false;
        });
        return;
      }
      final result = await convertOfficeToPdfResult(data);
      if (!current()) return;
      final document = await openNativePdfData(result.bytes);
      if (!current()) {
        unawaited(document.close());
        return;
      }
      final previousController = _officePdfController;
      final previousDoc = _officePdfDoc;
      _officePdfDoc = document;
      _officePdfFonts = result.fonts;
      _officePdfController = PdfController(document: Future.value(document));
      previousController?.dispose();
      if (previousDoc != null) unawaited(previousDoc.close());
      _updateView(() => _officePdfLoading = false);
    } catch (e) {
      if (!current()) return;
      _updateView(() {
        _officePdfLoading = false;
        _officePdfError = localizedOfficePdfError(context, e);
      });
    }
  }

  Widget _buildOfficeBody(ThemeData theme) {
    final sheet = _sheetController;
    if (sheet != null && !_legacySpreadsheet) {
      return QudsSheetEditor(
        controller: sheet,
        config: _InternalViewerDialogState._sheetViewConfig,
      );
    }
    final data = _documentPreviewBytes;
    final kind = _browserDocumentKind;
    if (data != null && kind != null && !_documentTextFallback) {
      return _documentPreview(data, kind, theme);
    }
    if (_documentTextFallback && _nativePptError != null) {
      return _messagePane(_nativePptError!, theme);
    }
    final document = _officeDoc;
    if (_searchOpen && _previewLines != null && _usesExtractedTextSearch) {
      return _buildPreviewSearchBody();
    }
    if (document == null) {
      return Center(
        child: Text(
          context.commanderTr("Preparing document…"),
          style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
        ),
      );
    }
    final content = _buildOfficeContent(document, theme);
    if (!_officeFontFallback || _officeView != _OfficeView.formatted) {
      return content;
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text(
            OfficePdfFontNoticeStrings(Localizations.localeOf(context))
                .text('previewFallback'),
          ),
        ),
        Expanded(child: content),
      ],
    );
  }

  String _officeViewLabel(_OfficeView view) => switch (view) {
    _OfficeView.grid => 'Grid',
    _OfficeView.slides => 'Slides',
    _OfficeView.pages => 'Pages',
    _OfficeView.formatted => 'Formatted',
    _OfficeView.table => 'Table',
    _OfficeView.text => 'Text',
    _OfficeView.raw => 'XML',
  };

  String _localizedOfficeText(OfficeDocument document) {
    final locale = Localizations.localeOf(context);
    final strings = OfficePreviewStrings(locale);
    return strings.headings(
      strings.text(document),
      document.textHeadings,
      locale,
    );
  }

  Widget _buildOfficeContent(OfficeDocument document, ThemeData theme) {
    switch (_officeView) {
      case _OfficeView.grid:
        final sheet = _sheetController;
        if (sheet == null) return _buildOfficeText(document, theme);
        return QudsSheetEditor(
          controller: sheet,
          config: _InternalViewerDialogState._sheetViewConfig,
        );
      case _OfficeView.slides:
        final deck = document.deck;
        if (deck == null) {
          return _buildOfficeText(document, theme);
        }
        return PptxSlideViewer(
          key: _slideViewerKey,
          deck: deck,
          fontScale: _zoom,
        );
      case _OfficeView.pages:
        final pages = _officePageController;
        if (pages is WordEditorController) {
          return QudsWordEditor(
            controller: pages,
            config: pages.config,
            enableLiveProofing: false,
            showReviewStatus: false,
          );
        }
        if (pages is SlideEditorController) {
          return QudsSlideEditor(controller: pages, config: pages.config);
        }
        if (_officePdfLoading) {
          return Center(
            child: Text(
              context.commanderTr("Laying out pages…"),
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
          );
        }
        final error = _officePdfError;
        if (error != null) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    error,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () => unawaited(_loadOfficePages()),
                    child: Text(context.commanderTr("Retry")),
                  ),
                ],
              ),
            ),
          );
        }
        final controller = _officePdfController;
        if (controller == null) {
          return Center(
            child: Text(
              context.commanderTr("Laying out pages…"),
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
          );
        }
        return Column(
          children: [
            if (_officePdfFonts case final report? when report.hasFontNotice)
              OfficePdfFontNotice(report: report),
            Expanded(
              child: PdfPagePanel(
                key: _nativePdfKey,
                controller: controller,
                document: _pdfDoc,
              ),
            ),
          ],
        );
      case _OfficeView.table:
        final csv = document.csv;
        if (csv != null && csv.isNotEmpty) {
          final locale = Localizations.localeOf(context);
          final localized = OfficePreviewStrings(locale)
              .headings(csv, document.csvHeadings, locale);
          return CsvTableView(
            content: localized,
            filename: _viewName,
            scrollController: _vScroll,
          );
        }
        return _buildOfficeText(document, theme);
      case _OfficeView.formatted:
        final safeHtml = OfficePreviewStrings(Localizations.localeOf(context))
            .safeHtml(document);
        if (safeHtml != null && safeHtml.length <= _kRichRenderCap) {
          return SelectionArea(
            child: SingleChildScrollView(
              controller: _vScroll,
              padding: const EdgeInsets.all(12),
              child: HtmlWidget(
                safeHtml,
                factoryBuilder: () => OfficeHtmlWidgetFactory(context),
                textStyle: TextStyle(
                  fontFamily: 'Liberation Sans',
                  fontFamilyFallback: documentFontFallbacks,
                  fontSize: 13 * _zoom,
                  height: 1.45,
                ),
                onTapUrl: (_) => true,
              ),
            ),
          );
        }
        if (safeHtml != null) return _buildOfficeText(document, theme);
        final locale = Localizations.localeOf(context);
        final markdown = OfficePreviewStrings(locale)
            .headings(document.markdown, document.markdownHeadings, locale)
            .trim();
        if (markdown.isEmpty) {
          if (document.plainText.trim().isNotEmpty) {
            return _buildOfficeText(document, theme);
          }
          return _messagePane(
            'No readable content found in this document.',
            theme,
          );
        }
        return Markdown(
          onTapLink: (text, href, _) =>
              openPreviewWebLink(context, href, displayedText: text),
          controller: _vScroll,
          data: markdown,
          selectable: true,
          padding: const EdgeInsets.all(12),
          sizedImageBuilder: (config) {
            if (config.uri.scheme == 'odt-image') {
              final bytes = document.imageRegistry[config.uri.toString()];
              if (bytes != null) {
                final info = document.imageInfo[config.uri.toString()];
                return Image.memory(
                  bytes,
                  width: config.width ?? info?.width,
                  height: config.height ?? info?.height,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => Text(config.alt ?? 'Image'),
                );
              }
              return Text(config.alt ?? 'Image');
            }
            final data = config.uri.data;
            if (data != null) {
              return Image.memory(
                data.contentAsBytes(),
                width: config.width,
                height: config.height,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => Text(config.alt ?? 'Image'),
              );
            }
            return Image.network(
              config.uri.toString(),
              width: config.width,
              height: config.height,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => Text(config.alt ?? 'Image'),
            );
          },
        );
      case _OfficeView.text:
        return _buildOfficeText(document, theme);
      case _OfficeView.raw:
        final raw = document.rawXml;
        if (raw == null || raw.isEmpty) {
          return _messagePane(
            InternalViewerStrings(context).text('noRaw'),
            theme,
          );
        }
        return XmlTreeView(
          xml: raw,
          fontSize: 12.5 * _zoom,
          scrollController: _vScroll,
        );
    }
  }

  Widget _buildOfficeText(OfficeDocument document, ThemeData theme) {
    final full = _localizedOfficeText(document);
    if (full.trim().isEmpty) {
      return _messagePane(InternalViewerStrings(context).text('noText'), theme);
    }
    final text = full.length > _kRichRenderCap
        ? full.substring(0, _kRichRenderCap)
        : full;
    return SelectionArea(
      child: SingleChildScrollView(
        controller: _vScroll,
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (full.length > _kRichRenderCap) ...[
              Text(
                OfficePreviewStrings(Localizations.localeOf(context)).textLimit,
              ),
              const Divider(),
            ],
            SelectableText(
              text,
              style: monoTextStyle(
                13 * _zoom,
                theme.colorScheme.onSurface,
              ).copyWith(height: 1.5),
            ),
          ],
        ),
      ),
    );
  }
}
