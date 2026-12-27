part of 'panel_provider.dart';

extension _CollectionPaging on PanelNotifier {
  Future<List<FileItem>> _prepareCollectionFiles(
    Iterable<FileItem> files, {
    int? reuseRequest,
  }) async {
    final requested = files.toList();
    if (!isPagedCollection || requested.isEmpty) return requested;
    if (_collectionBusy && reuseRequest == null) {
      throw StateError('Wait for the collection to finish loading.');
    }
    final session = _collectionMarks!;
    final tab = _activeTabId;
    final generation = _listingGeneration;
    if (reuseRequest == null) {
      final issued = Set<FileItem>.identity()
        ..addAll(_selection)
        ..addAll(_files ?? const []);
      if (requested.any(
        (file) =>
            !issued.contains(file) &&
            !(_preparedCollectionRows[file]?.call() ?? false),
      )) {
        throw StateError(
          'The requested collection rows belong to an older view. Select their current originals again.',
        );
      }
    }
    await flushCollectionMarks();
    if (_isDisposed ||
        !identical(session, _collectionMarks) ||
        tab != _activeTabId ||
        generation != _listingGeneration) {
      throw StateError(
        'The collection view changed while preparing the operation.',
      );
    }
    final manifest = session.manifest;
    final request = reuseRequest ?? ++_collectionRequest;
    bool current() =>
        !_isDisposed &&
        identical(session, _collectionMarks) &&
        request == _collectionRequest &&
        tab == _activeTabId &&
        generation == _listingGeneration &&
        _ref
                .read(fileCollectionStoreProvider)
                .get(manifest.summary.id)
                ?.revision ==
            manifest.summary.revision;
    final wanted = {for (final file in requested) collectionRowKey(file)};
    final pages = <int>{};
    for (final key in wanted) {
      final page = session.rowPages[key];
      if (page == null) {
        throw StateError(
          'A requested row does not belong to this captured collection.',
        );
      }
      pages.add(page);
    }
    final origins = <String, PanelFileOrigin>{};
    final backends = <String, FileOperationBackend>{};
    FileOperationBackend? resolve(StorageReference storage, String path) {
      if (backends.containsKey(storage.id)) return backends[storage.id];
      final origin = resolveStorageReference(storage, path);
      if (origin == null) return null;
      origins[storage.id] = origin;
      return backends[storage.id] = fileOperationBackend(
        source: origin.source,
        local: _localFileService,
        isCurrent: () => current() && origin.isCurrent,
      );
    }

    final resolved = <String, FileItem>{};
    _collectionBusy = true;
    _collectionProgress = '0 / ${wanted.length}';
    _publishPanelChange();
    try {
      for (final index in pages) {
        if (!current()) {
          throw StateError(
            'The collection changed while preparing the operation.',
          );
        }
        final page = await _ref
            .read(fileCollectionStoreProvider)
            .loadPage(
              manifest.summary.id,
              index,
              revision: manifest.summary.revision,
            );
        final subset = page.collection.copyWith(
          entries: page.collection.entries
              .where((entry) => wanted.contains(entry.key))
              .toList(),
        );
        final refreshed = await const FileCollectionService().refresh(
          subset,
          resolve,
          isCancelled: () => !current(),
          onProgress: (done, _) {
            if (current()) {
              _collectionProgress =
                  '${resolved.length + done} / ${wanted.length}';
              _publishPanelChange();
            }
          },
        );
        for (final entry in refreshed.collection.entries) {
          if (!refreshed.verifiedKeys.contains(entry.key)) {
            throw StateError(
              'Cannot use "${entry.reference.path}": ${entry.detail ?? 'refresh the original source or review its replacement.'}',
            );
          }
          resolved[entry.key] = entry.file;
        }
      }
      if (!current() ||
          resolved.length != wanted.length ||
          origins.values.any((origin) => !origin.isCurrent)) {
        throw StateError(
          'The complete marked selection could not be verified. Reload its original sources.',
        );
      }
      final result = [
        for (final file in requested) resolved[collectionRowKey(file)]!,
      ];
      for (final file in result) {
        final origin = origins[file.storageId]!;
        final paths = origin.source.isLocal && !kIsWeb ? p.context : p.posix;
        _fileOrigins[file] = PanelNotifier._originAt(
          origin,
          paths.dirname(file.path!),
        );
        _preparedCollectionRows[file] = current;
      }
      return result;
    } finally {
      if (reuseRequest == null &&
          !_isDisposed &&
          request == _collectionRequest) {
        _collectionBusy = false;
        _collectionProgress = '';
        _publishPanelChange();
      }
    }
  }

  PanelFileOrigin? _resolveCollectionDirectory(
    StorageReference storage,
    String memberPath, {
    CollectionSearch? search,
  }) {
    final paths = storage.isLocal && !kIsWeb ? p.context : p.posix;
    final previous = _fileListOrigin;
    final directory = search?.storage == storage
        ? search!.directory
        : previous?.storageReference == storage
        ? previous!.source.currentPath
        : paths.dirname(memberPath);
    return resolveStorageReference(storage, directory);
  }

  Future<void> _displayCollectionWindow(
    CollectionQueryWindow window, {
    required bool Function() cancelled,
  }) async {
    final page = FileCollectionPage(
      manifest: window.manifest,
      index: 0,
      collection: FileCollection(
        id: window.manifest.summary.id,
        name: window.manifest.summary.name,
        entries: window.rows.map((row) => row.entry).toList(),
        selectedKeys: window.rows
            .where(
              (row) => _collectionMarks!.desired.containsKey(row.entry.key),
            )
            .map((row) => row.entry.key)
            .toSet(),
        search: window.manifest.search,
      ),
    );
    final origins = <String, PanelFileOrigin>{};
    final backends = <String, FileOperationBackend>{};
    FileOperationBackend? resolve(StorageReference storage, String path) {
      if (backends.containsKey(storage.id)) return backends[storage.id];
      final origin = _resolveCollectionDirectory(
        storage,
        path,
        search: window.manifest.search,
      );
      if (origin == null) return null;
      origins[storage.id] = origin;
      return backends[storage.id] = fileOperationBackend(
        source: origin.source,
        local: _localFileService,
        isCurrent: () => !cancelled() && origin.isCurrent,
      );
    }

    final refreshed = await const FileCollectionService().refresh(
      page.collection,
      resolve,
      isCancelled: cancelled,
      onProgress: (done, total) {
        if (!cancelled()) {
          _collectionProgress = '$done / $total';
          _publishPanelChange();
        }
      },
    );
    if (cancelled()) return;
    final selected = _selection
        .map(PanelNotifier._compactCollectionMark)
        .toList();
    final filter = _filterQuery;
    final typeahead = _isTypeahead;
    final mode = _typeaheadMode;
    _suppressCollectionMarks = true;
    _applyingCollectionWindow = true;
    try {
      _collectionWindow = window;
      showSearchResults(
        refreshed.collection.entries
            .map(
              (entry) => entry.file.copyWith(
                metadata: {
                  ...?entry.file.metadata,
                  'collectionState': entry.state.name,
                  if (entry.detail != null) 'collectionDetail': entry.detail,
                  'collectionReplacement': entry.replacement,
                },
              ),
            )
            .toList(),
        collection: refreshed.collection,
        page: FileCollectionPage(
          manifest: page.manifest,
          index: page.index,
          collection: refreshed.collection,
        ),
        originForFile: (file) =>
            refreshed.verifiedKeys.contains(collectionRowKey(file))
            ? origins[file.storageId]
            : null,
      );
      if (page.summary.sourceCount > 1) _fileListOrigin = null;
      final marks = _collectionMarks!;
      for (final row in window.rows) {
        marks.rowPages[row.entry.key] = row.pageIndex;
      }
      _selection
        ..clear()
        ..addAll(selected);
      for (final file in _files ?? const <FileItem>[]) {
        if (marks.desired.containsKey(collectionRowKey(file))) {
          _selection.add(file);
        }
      }
      _filterQuery = filter;
      _isTypeahead = typeahead;
      _typeaheadMode = mode;
      _resetCursor();
    } finally {
      _suppressCollectionMarks = false;
      _applyingCollectionWindow = false;
    }
    _rememberFileListTab();
    _publishPanelChange();
  }

  bool Function(FileItem) _collectionFilter() {
    if (!_isFiltering) return (_) => true;
    final settings = _ref.read(quickSearchSettingsProvider);
    final query = settings.caseSensitive
        ? _filterQuery
        : _filterQuery.toLowerCase();
    return (file) => _matchesQuickSearch(file, query, settings);
  }

  Future<CollectionQueryWindow> _readCollectionWindow(
    FileCollectionManifest manifest,
    int index, {
    required bool Function() cancelled,
  }) async {
    final store = _ref.read(fileCollectionStoreProvider);
    final compare = _fileSortComparator();
    final matches = _collectionFilter();
    final projection = _collectionProjection;
    Future<CollectionQueryWindow> scan({
      FileCollectionEntry? after,
      FileCollectionEntry? before,
      bool last = false,
    }) => FileCollectionQuery().run(
      store,
      manifest,
      compare: compare,
      matches: matches,
      matchesEntry: projection?.matches,
      compareEntry: projection?.compare,
      after: after,
      before: before,
      last: last,
      isCancelled: cancelled,
      onProgress: (done, total) {
        if (!cancelled()) {
          _collectionProgress = '$done / $total';
          _publishPanelChange();
        }
      },
    );
    final current = _collectionWindow;
    if (index > 0 &&
        current != null &&
        current.manifest.summary.id == manifest.summary.id &&
        current.rows.isNotEmpty) {
      if (index == current.pageCount - 1) return scan(last: true);
      if (index == current.index + 1) {
        return scan(after: current.rows.last.entry);
      }
      if (index == current.index - 1) {
        return scan(before: current.rows.first.entry);
      }
    }
    var window = await scan();
    if (index >= window.pageCount - 1 && index > 0) return scan(last: true);
    for (
      var position = 0;
      position < index && window.rows.isNotEmpty;
      position++
    ) {
      window = await scan(after: window.rows.last.entry);
    }
    return window;
  }

  void _scheduleCollectionQuery() {
    if (!isPagedCollection || _applyingCollectionWindow) return;
    _collectionQueryRevision++;
    _collectionRequest++;
    _collectionBusy = false;
    _collectionQueryTimer?.cancel();
    _collectionQueryTimer = Timer(const Duration(milliseconds: 150), () {
      unawaited(
        reloadCollectionQuery().catchError((Object error) {
          if (!_isDisposed) {
            _collectionLoadError = '$error';
            _publishPanelChange();
          }
        }),
      );
    });
  }

  void _checkReviewedReplacementResult(
    FileCollection page,
    CollectionRefreshResult result,
    CollectionReplacementReview? review,
  ) {
    if (review == null) return;
    final expected = page.entries
        .map((entry) => entry.key)
        .where(review._replacements.containsKey);
    if (!result.verifiedKeys.containsAll(expected)) {
      throw StateError(
        'A replacement changed after review. Refresh the collection and review it again.',
      );
    }
  }

  Future<void> _refreshPagedCollection({
    required bool rerunSearch,
    required bool acceptReplacements,
    Set<String>? acceptedReplacementKeys,
    CollectionReplacementReview? review,
  }) async {
    final session = _collectionMarks!;
    final tab = _activeTabId;
    final generation = _listingGeneration;
    await flushCollectionMarks();
    if (_isDisposed ||
        !identical(session, _collectionMarks) ||
        tab != _activeTabId ||
        generation != _listingGeneration) {
      throw StateError('The collection changed. Refresh it again.');
    }
    if (review != null && !review._isCurrent(true)) {
      throw StateError(
        'The collection changed. Review its replacement items again.',
      );
    }
    final store = _ref.read(fileCollectionStoreProvider);
    final id = session.manifest.summary.id;
    final pageIndex = collectionPageIndex;
    final request = ++_collectionRequest;
    bool cancelled() =>
        _isDisposed ||
        request != _collectionRequest ||
        !identical(session, _collectionMarks) ||
        (review != null && !review._isCurrent(false));
    _collectionBusy = true;
    _collectionLoadError = null;
    _collectionProgress = '';
    _publishPanelChange();
    final backends = <String, FileOperationBackend>{};
    FileOperationBackend? resolve(StorageReference storage, String path) {
      if (backends.containsKey(storage.id)) return backends[storage.id];
      final origin = review == null
          ? _resolveCollectionDirectory(
              storage,
              path,
              search: session.manifest.search,
            )
          : review._origins[storage];
      if (origin == null) return null;
      return backends[storage.id] = fileOperationBackend(
        source: origin.source,
        local: _localFileService,
        isCurrent: () => !cancelled() && origin.isCurrent,
      );
    }

    try {
      const service = FileCollectionService();
      if (rerunSearch) {
        final metadata = FileCollection(
          id: id,
          name: _fileListTitle,
          entries: const [],
          selectedKeys: session.desired.keys.toSet(),
          search: session.manifest.search,
        );
        final result = await service.rerun(
          metadata,
          resolve,
          isCancelled: cancelled,
          onProgress: (scanned, _) {
            if (!cancelled()) {
              _collectionProgress = '$scanned';
              _publishPanelChange();
            }
          },
        );
        if (cancelled()) return;
        await store.save(
          result.collection,
          expectedRevision: session.manifest.summary.revision,
          isCancelled: cancelled,
        );
      } else {
        var complete = 0;
        await store.transform(
          id,
          (page) async {
            final inspected = review == null
                ? page
                : page.copyWith(
                    entries: page.entries
                        .where(
                          (entry) =>
                              review._replacements.containsKey(entry.key),
                        )
                        .toList(),
                  );
            if (review != null && inspected.entries.isEmpty) return page;
            final result = await service.refresh(
              inspected,
              resolve,
              isCancelled: cancelled,
              acceptReplacements: acceptReplacements,
              acceptedReplacementKeys: acceptedReplacementKeys,
              reviewedReplacements: review?._replacements ?? const {},
              onProgress: (done, _) {
                if (!cancelled()) {
                  _collectionProgress =
                      '${complete + done} / ${session.manifest.summary.itemCount}';
                  _publishPanelChange();
                }
              },
            );
            _checkReviewedReplacementResult(inspected, result, review);
            complete += page.entries.length;
            if (review == null) return result.collection;
            final replacements = {
              for (final entry in result.collection.entries) entry.key: entry,
            };
            return page.copyWith(
              entries: [
                for (final entry in page.entries)
                  replacements[entry.key] ?? entry,
              ],
            );
          },
          isCancelled: cancelled,
          expectedRevision: session.manifest.summary.revision,
        );
      }
      if (cancelled()) return;
      // The committed revision is authoritative; old page/mark identities must
      // not be used to save again while reopening it.
      _collectionMarks = null;
      _collectionPage = null;
      await openCollection(id, pageIndex: pageIndex);
    } catch (error) {
      if (!cancelled()) _collectionLoadError = '$error';
      rethrow;
    } finally {
      if (!cancelled()) {
        _collectionBusy = false;
        _collectionProgress = '';
        _publishPanelChange();
      }
    }
  }
}
