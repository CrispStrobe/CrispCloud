part of 'internal_viewer_dialog.dart';

extension _ViewerPdf on _InternalViewerDialogState {
  // -------------------------------------------------------------------------
  // PDF pages + text layer
  // -------------------------------------------------------------------------

  Widget _buildPdfBody(ThemeData theme) {
    if (_pdfShowText) return _buildPdfTextView(theme);
    if (_pdfController case final native?) {
      return PdfPagePanel(
        key: _nativePdfKey,
        controller: native,
        document: _pdfDoc,
      );
    }
    if (_pdfBackend != null &&
        _pdfBackend != PdfViewerBackend.native &&
        _fullData != null) {
      return KeyedSubtree(
        key: ValueKey(_pdfBackend),
        child: PdfRendererView(
          key: _pdfRendererKey,
          bytes: _fullData!,
          backend: _pdfBackend!,
          onOpenFailure: _tryPdfFallback,
          onCompatibility: () => _choosePdfBackend(PdfViewerBackend.native),
        ),
      );
    }
    return Center(
      child: Text(
        context.commanderTr("Rendering PDF…"),
        style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
      ),
    );
  }

  Widget _buildPdfTextView(ThemeData theme) {
    final style = TextStyle(color: theme.colorScheme.onSurfaceVariant);
    if (_pdfTextLoading) {
      return Center(
        child: Text(
          context.commanderTr("Extracting text layer…"),
          style: style,
        ),
      );
    }
    final error = _pdfTextError;
    if (error != null) return _messagePane(error, theme);
    final text = _pdfText;
    if (text == null) {
      return Center(
        child: Text(
          context.commanderTr("Extracting text layer…"),
          style: style,
        ),
      );
    }
    final capped = text.length > _kRichRenderCap
        ? text.substring(0, _kRichRenderCap)
        : text;
    return SelectionArea(
      child: SingleChildScrollView(
        controller: _vScroll,
        padding: const EdgeInsets.all(12),
        child: SelectableText(
          capped,
          style: monoTextStyle(
            12.5 * _zoom,
            theme.colorScheme.onSurface,
          ).copyWith(height: 1.5),
        ),
      ),
    );
  }

  Future<void> _loadPdfText() async {
    if (_pdfTextLoading) return;
    final prepareToken = _prepareToken;
    final loadToken = _loadToken;
    bool current() =>
        mounted && prepareToken == _prepareToken && loadToken == _loadToken;
    _updateView(() {
      _pdfTextLoading = true;
      _pdfTextError = null;
    });
    try {
      final data = await _ensureFullData();
      if (!current()) return;
      final text = await _pdfTextService.extractText(data);
      if (!current()) return;
      _updateView(() {
        _pdfTextLoading = false;
        if (text.trim().isEmpty) {
          _pdfTextError = InternalViewerStrings(context).text('pdfNoText');
        } else {
          _pdfText = text;
        }
      });
    } catch (e) {
      if (!current()) return;
      _updateView(() {
        _pdfTextLoading = false;
        _pdfTextError = InternalViewerStrings(context)
            .withNumber('pdfError', localizedNativePreviewError(context, e));
      });
    }
  }
}
