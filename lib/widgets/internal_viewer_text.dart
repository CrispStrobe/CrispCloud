part of 'internal_viewer_dialog.dart';

extension _ViewerText on _InternalViewerDialogState {
  Widget _buildTextBody(ThemeData theme) {
    final source = _source!;
    if (_usesWindowedText) {
      return SelectionArea(
        child: StreamingSafeView(
          source: source,
          rawText: true,
          encoding:
              _encodingOverride ??
              (!_isStreamed ? _encoding : null) ??
              viewerSourceEncoding(source),
          fontScale: _zoom,
          controller: _vScroll,
          matchStart: _isByteSearch ? _matchHighlightStart : null,
          matchEnd: _isByteSearch ? _matchHighlightEnd : null,
          scrollToByte: _streamScrollTo,
          scrollRequest: _streamScrollRequest,
          wordWrap: _wordWrap,
        ),
      );
    }

    final text = _ensureText();
    final language = _hlLanguage;
    if (language != null && text.length <= _kHighlightMaxChars) {
      final highlighted = HighlightView(
        text,
        language: language,
        theme: syntaxHighlightTheme(dark: theme.brightness == Brightness.dark),
        padding: const EdgeInsets.all(8),
        textStyle: monoTextStyle(
          13.0 * _zoom,
          theme.colorScheme.onSurface,
        ).copyWith(height: 1.45),
      );
      return SelectionArea(
        child: SingleChildScrollView(
          controller: _vScroll,
          child: _wordWrap
              ? SizedBox(width: double.infinity, child: highlighted)
              : SingleChildScrollView(
                  key: const ValueKey('viewer-code-horizontal-scroll'),
                  scrollDirection: Axis.horizontal,
                  child: highlighted,
                ),
        ),
      );
    }

    final lines = _displayLines ?? text.split('\n');
    final span = _textMatchSpan();
    if (language != null && text.length <= kVirtualSyntaxMaxChars) {
      return SelectionArea(
        child: SyntaxLineView(
          text: text,
          language: language,
          lines: lines,
          fontScale: _zoom,
          controller: _vScroll,
          activeMatchLine: span?.line,
          activeMatchLocal: span == null ? null : (span.start, span.end),
        ),
      );
    }

    return SelectionArea(
      child: MonoLineListView(
        lines: lines,
        fontScale: _zoom,
        controller: _vScroll,
        activeMatchLine: span?.line,
        activeMatchLocal: span == null ? null : (span.start, span.end),
      ),
    );
  }

  Widget _buildSafeBody(bool binary, ThemeData theme) {
    final source = _source!;
    if (source.isStreamed) {
      return SelectionArea(
        child: StreamingSafeView(
          source: source,
          binaryMode: binary,
          fontScale: _zoom,
          controller: _vScroll,
          matchStart: _isByteSearch ? _matchHighlightStart : null,
          matchEnd: _isByteSearch ? _matchHighlightEnd : null,
          scrollToByte: _streamScrollTo,
          scrollRequest: _streamScrollRequest,
        ),
      );
    }

    _ensureSafeText(binary);
    final lines = _safeLines ?? const <String>[];
    final span = _safeMatchSpan(binary);
    return SelectionArea(
      child: MonoLineListView(
        lines: lines,
        fontScale: _zoom,
        controller: _vScroll,
        activeMatchLine: span?.line,
        activeMatchLocal: span == null ? null : (span.start, span.end),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // HTML rendering / XML tree (with source views)
  // -------------------------------------------------------------------------

  Widget _buildHtmlBody(ThemeData theme) {
    final source = _source!;
    if (source.isStreamed) {
      return StreamingSafeView(
        source: source,
        rawText: true,
        fontScale: _zoom,
        controller: _vScroll,
      );
    }
    final text = _ensureText();
    if (!_htmlRendered || text.length > _kRichRenderCap) {
      return _buildMarkupSource(text);
    }
    return SelectionArea(
      child: SingleChildScrollView(
        controller: _vScroll,
        padding: const EdgeInsets.all(12),
        child: HtmlWidget(
          text,
          factoryBuilder: () => PreviewHtmlWidgetFactory(context),
          textStyle: TextStyle(fontSize: 13 * _zoom, height: 1.45),
          onTapUrl: (_) => true,
        ),
      ),
    );
  }

  Widget _buildPreviewSearchBody() {
    final span = _textMatchSpan();
    return SelectionArea(
      child: MonoLineListView(
        lines: _previewLines ?? const [],
        fontScale: _zoom,
        controller: _vScroll,
        activeMatchLine: span?.line,
        activeMatchLocal: span == null ? null : (span.start, span.end),
      ),
    );
  }

  Widget _buildXmlBody(ThemeData theme) {
    if (_xmlTools) {
      if (_xmlToolsError case final error?) return _messagePane(error, theme);
      final data = _documentPreviewBytes;
      if (data == null) return const Center(child: CircularProgressIndicator());
      return _documentPreview(data, DocumentPreviewKind.xml, theme);
    }
    final source = _source!;
    if (source.isStreamed || !_xmlTree) {
      if (source.isStreamed) {
        return StreamingSafeView(
          source: source,
          rawText: true,
          encoding: viewerSourceEncoding(source, override: _encodingOverride),
          fontScale: _zoom,
          controller: _vScroll,
        );
      }
      return _buildMarkupSource(_ensureText());
    }
    final text = _ensureText();
    final capped = text.length > _kRichRenderCap
        ? text.substring(0, _kRichRenderCap)
        : text;
    return XmlTreeView(
      xml: capped,
      fontSize: 12.5 * _zoom,
      scrollController: _vScroll,
    );
  }

  Widget _buildMarkupSource(String text) {
    final theme = Theme.of(context);
    if (text.length <= _kHighlightMaxChars) {
      return SelectionArea(
        child: SingleChildScrollView(
          controller: _vScroll,
          child: SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HighlightView(
                  text,
                  language: 'xml',
                  theme: syntaxHighlightTheme(
                    dark: theme.brightness == Brightness.dark,
                  ),
                  padding: const EdgeInsets.all(8),
                  textStyle: monoTextStyle(
                    13 * _zoom,
                    theme.colorScheme.onSurface,
                  ).copyWith(height: 1.45),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return MonoLineListView(
      lines: text.split('\n'),
      fontScale: _zoom,
      controller: _vScroll,
    );
  }
}
