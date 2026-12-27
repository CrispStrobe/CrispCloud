part of 'internal_viewer_dialog.dart';

extension _ViewerSearch on _InternalViewerDialogState {
  // ---------------------------------------------------------------------------
  // Search
  // ---------------------------------------------------------------------------

  void _resetSearchResults({bool cancel = true}) {
    if (cancel) {
      _searchGeneration++;
      _searchDebounce?.cancel();
    }
    _searching = false;
    _matches = const [];
    _matchEnds = const [];
    _matchIndex = -1;
    _matchBase = 0;
    _totalMatches = 0;
    _nextSearchOffset = null;
    _nextTextOffset = null;
    _searchNote = null;
    _matchHighlightStart = null;
    _matchHighlightEnd = null;
    _structureHighlightStart = null;
    _structureHighlightEnd = null;
    _isByteSearch = false;
    _searchBytes = null;
    _cachedSafeMatchIndex = null;
    _cachedSafeMatchBinary = null;
    _cachedSafeMatchOffset = null;
  }

  void _toggleSearch() {
    _resetSearchResults();
    if (_searchOpen) {
      _searchDebounce?.cancel();
      _updateView(() {
        _searchOpen = false;
        _searchController.clear();
      });
      _viewerFocus.requestFocus();
      return;
    }
    _updateView(() => _searchOpen = true);
    if (_mode != ViewerMode.text &&
        _mode != ViewerMode.ascii &&
        _mode != ViewerMode.binary &&
        _mode != ViewerMode.hex &&
        !_usesExtractedTextSearch) {
      _selectMode(ViewerMode.text);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _updateView(() {
      _resetSearchResults();
      if (_usesWindowedText && !_usesExtractedTextSearch && value.isNotEmpty) {
        _searchNote = 'Press Enter to scan the file';
      }
    });
    if ((_usesWindowedText && !_usesExtractedTextSearch) || value.isEmpty) {
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _runSearch(value);
    });
  }

  void _onSearchSubmitted(String value) {
    _searchDebounce?.cancel();
    _runSearch(value);
  }

  Future<bool> _preparePreviewSearch() {
    final owner = _mode == ViewerMode.email ? _emailMessage : _officeDoc;
    if (owner == null) return Future.value(false);
    final locale = Localizations.localeOf(context);
    if (!identical(owner, _previewSearchOwner) ||
        locale != _previewSearchLocale) {
      _previewSearchSource?.dispose();
      _previewSearchSource = null;
      _previewSearchPreparation = null;
      _previewSearchLimited = false;
      _previewSearchLimitShown = false;
      _previewLines = null;
      _previewLineStarts = null;
      _previewSearchOwner = owner;
      _previewSearchLocale = locale;
    }
    if (_previewSearchSource != null) return Future.value(true);
    return _previewSearchPreparation ??= _buildPreviewSearch(
      owner,
      locale,
      _prepareToken,
    );
  }

  Future<bool> _buildPreviewSearch(
    Object owner,
    Locale locale,
    int token,
  ) async {
    final text = owner is EmailMessageDocument
        ? owner.searchText
        : _localizedOfficeText(owner as OfficeDocument);
    // Count before splitting or UTF-8 encoding. A small message containing
    // millions of newlines must not allocate two huge line-index arrays just
    // because the user opened its formatted preview.
    var lines = 1;
    var encodedSize = 0;
    for (var index = 0; index < text.length; index++) {
      final unit = text.codeUnitAt(index);
      if (unit == 10) lines++;
      if (unit < 0x80) {
        encodedSize++;
      } else if (unit < 0x800) {
        encodedSize += 2;
      } else if (unit >= 0xd800 &&
          unit <= 0xdbff &&
          index + 1 < text.length &&
          text.codeUnitAt(index + 1) >= 0xdc00 &&
          text.codeUnitAt(index + 1) <= 0xdfff) {
        encodedSize += 4;
        index++;
      } else {
        encodedSize += 3;
      }
      if (lines > _kPreviewSearchMaxLines ||
          encodedSize > _kPreviewSearchMaxUtf8Bytes) {
        _previewSearchLimited = true;
        return false;
      }
    }
    final source = ViewBytesSource.memory(
      Uint8List.fromList(utf8.encode(text)),
    );
    await source.open();
    if (!mounted ||
        token != _prepareToken ||
        !identical(owner, _previewSearchOwner) ||
        locale != _previewSearchLocale) {
      source.dispose();
      return false;
    }
    _updateView(() {
      _previewSearchSource = source;
      _previewLines = _InternalViewerDialogState._splitDisplayLines(text);
      _previewLineStarts = _InternalViewerDialogState._lineStartsOf(text);
    });
    return true;
  }

  Future<void> _runSearch(
    String raw, {
    int startOffset = 0,
    int startTextOffset = 0,
    int skipMatches = 0,
    int matchBase = 0,
    bool selectLast = false,
  }) async {
    if (!mounted) return;
    _searchDebounce?.cancel();
    final generation = ++_searchGeneration;
    final previewMode = _usesExtractedTextSearch;
    final textMode = _mode == ViewerMode.text || previewMode;
    // Spaces and strings beginning with "0x" remain literal in Text mode.
    final query =
        _mode == ViewerMode.hex ||
            (!textMode && raw.trimLeft().toLowerCase().startsWith('0x'))
        ? raw.trim()
        : raw;
    _updateView(() => _resetSearchResults(cancel: false));
    if (query.isEmpty) return;
    // Office preparation reruns the query once its extracted document exists.
    // Never report matches from the binary container as document-text hits.
    if (_mode == ViewerMode.office && !previewMode) return;
    if (previewMode && !await _preparePreviewSearch()) {
      if (!mounted || generation != _searchGeneration) return;
      if (_previewSearchLimited) {
        final note = _mode == ViewerMode.email
            ? EmailViewerStrings(context).text('searchLimit')
            : OfficePreviewStrings(Localizations.localeOf(context)).searchLimit;
        _updateView(() => _searchNote = note);
        if (!_previewSearchLimitShown) {
          _previewSearchLimitShown = true;
          _showSnack(note);
        }
      }
      return;
    }
    if (!mounted || generation != _searchGeneration) return;
    final source = previewMode ? _previewSearchSource : _source;
    if (source == null) return;
    try {
      String? encoding;
      if (previewMode) {
        encoding = 'utf8';
      } else if (textMode) {
        if (!source.isStreamed) _ensureText();
        encoding =
            _encodingOverride ??
            (!source.isStreamed ? _encoding : null) ??
            viewerSourceEncoding(source);
      }
      final pattern = textMode ? null : _patternFor(query);
      _updateView(() {
        _isByteSearch = !textMode || (!previewMode && _usesWindowedText);
        _searchBytes = pattern;
        _searching = true;
        _searchBytesScanned = startOffset;
      });
      bool cancelled() =>
          !mounted ||
          generation != _searchGeneration ||
          !identical(previewMode ? _previewSearchSource : _source, source);
      void checkSource() {
        if (_origin?.isCurrent == false) {
          throw StateError('The viewed source is unavailable.');
        }
      }

      void progress(int bytes, int total) {
        if (!cancelled()) _updateView(() => _searchBytesScanned = bytes);
      }

      final result = textMode
          ? await searchViewerText(
              source,
              query,
              encoding: encoding!,
              caseSensitive: _matchCase,
              skipBom: _encodingOverride == null,
              maximumOffsets: _kSearchMaxMatches,
              startOffset: startOffset,
              startTextOffset: startTextOffset,
              skipMatches: skipMatches,
              isCancelled: cancelled,
              checkSource: checkSource,
              onProgress: progress,
            )
          : await searchViewerBytes(
              source,
              pattern!,
              maximumOffsets: _kSearchMaxMatches,
              startOffset: startOffset,
              skipMatches: skipMatches,
              isCancelled: cancelled,
              checkSource: checkSource,
              onProgress: progress,
            );
      if (cancelled()) return;
      final characterOffsets = textMode && (previewMode || !_usesWindowedText);
      final found = characterOffsets ? result.textOffsets : result.offsets;
      final ends = characterOffsets ? result.textEndOffsets : result.endOffsets;
      final total = startOffset == 0
          ? result.totalMatches
          : matchBase + result.totalMatches;
      _updateView(() {
        _matches = found;
        _matchEnds = ends;
        _matchIndex = found.isEmpty
            ? -1
            : selectLast
            ? found.length - 1
            : 0;
        _matchBase = matchBase;
        _totalMatches = total;
        _nextSearchOffset = result.nextOffset;
        _nextTextOffset = result.nextTextOffset;
        _searchNote = total > found.length && found.isNotEmpty
            ? context.commanderTr("Showing matches {0}–{1} of {2}", [
                matchBase + 1,
                matchBase + found.length,
                total,
              ])
            : previewMode && _mode == ViewerMode.office
            ? OfficePreviewStrings(Localizations.localeOf(context))
                  .searchedPreview
            : context.commanderTr("Searched entire file ({0})", [
                formatBytes(source.size),
              ]);
      });
      if (_matchIndex >= 0) _navigateToMatch();
    } on ViewerSearchCancelled {
      // The action that invalidated this scan has already cleared its results.
    } catch (error) {
      if (mounted && generation == _searchGeneration) {
        _updateView(() {
          _resetSearchResults(cancel: false);
          _searchNote = '$error';
        });
      }
    } finally {
      if (mounted && generation == _searchGeneration) {
        _updateView(() => _searching = false);
      }
    }
  }

  Uint8List _patternFor(String query) {
    final wantsHex =
        _mode == ViewerMode.hex || query.toLowerCase().startsWith('0x');
    if (wantsHex) {
      final parsed = InternalViewerService.parseHexPattern(query);
      if (parsed != null) return parsed;
    }
    return Uint8List.fromList(utf8.encode(query));
  }

  void _gotoMatch(int step) {
    if (_searching || _matches.isEmpty) return;
    final next = _matchIndex + step;
    if (next >= 0 && next < _matches.length) {
      _updateView(() => _matchIndex = next);
      _navigateToMatch();
      return;
    }
    if (_totalMatches <= _matches.length) {
      _updateView(() => _matchIndex = next < 0 ? _matches.length - 1 : 0);
      _navigateToMatch();
      return;
    }
    if (step > 0 &&
        _matchBase + _matches.length < _totalMatches &&
        _nextSearchOffset != null) {
      unawaited(
        _runSearch(
          _searchController.text,
          startOffset: _nextSearchOffset!,
          startTextOffset: _nextTextOffset ?? 0,
          matchBase: _matchBase + _matches.length,
        ),
      );
      return;
    }
    // Previous/last pages rescan with a bounded result index instead of keeping
    // every earlier match in memory. Forward pages resume at their exact cursor.
    final base = step > 0
        ? 0
        : _matchBase > 0
        ? (_matchBase - _kSearchMaxMatches).clamp(0, _totalMatches)
        : ((_totalMatches - 1) ~/ _kSearchMaxMatches) * _kSearchMaxMatches;
    unawaited(
      _runSearch(
        _searchController.text,
        skipMatches: base,
        matchBase: base,
        selectLast: step < 0,
      ),
    );
  }

  void _navigateToMatch() {
    if (_matchIndex < 0 || _matchIndex >= _matches.length) return;
    final offset = _matches[_matchIndex];

    if (_isByteSearch) {
      final end = _matchEnds.length > _matchIndex
          ? _matchEnds[_matchIndex]
          : offset + 1;
      _updateView(() {
        _matchHighlightStart = offset;
        _matchHighlightEnd = end;
      });
    } else {
      _updateView(() {
        _matchHighlightStart = null;
        _matchHighlightEnd = null;
      });
    }

    // Hex works over the shared controller for both memory and streamed data.
    if (_mode == ViewerMode.hex) {
      _scrollToRow(offset ~/ _bytesPerLine);
      return;
    }
    if (_usesExtractedTextSearch) {
      final starts = _previewLineStarts;
      if (starts != null) {
        _scrollToRow(
          _InternalViewerDialogState._lineIndexOfOffset(starts, offset),
        );
      }
      return;
    }
    if (_usesWindowedText) {
      _updateView(() {
        _streamScrollTo = offset;
        _streamScrollRequest++;
      });
      return;
    }

    if (_isByteSearch) {
      final binary = _mode == ViewerMode.binary;
      final safeOffset = _safeOffsetForMatch(_matchIndex, binary);
      _ensureSafeText(binary);
      final starts = _safeStarts;
      if (starts == null) return;
      _scrollToRow(
        _InternalViewerDialogState._lineIndexOfOffset(starts, safeOffset),
      );
      return;
    }

    final starts = _lineStarts;
    if (starts == null) return;
    _scrollToRow(_InternalViewerDialogState._lineIndexOfOffset(starts, offset));
  }
}
