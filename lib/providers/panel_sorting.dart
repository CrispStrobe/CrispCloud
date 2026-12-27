part of 'panel_provider.dart';

extension _ListingOrder on PanelNotifier {
  void _sortFiles() {
    if (_files == null || _files!.isEmpty) return;
    if (isPagedCollection &&
        _applyingCollectionWindow &&
        _collectionProjection != null) {
      return;
    }
    if (isPagedCollection && !_applyingCollectionWindow) {
      _scheduleCollectionQuery();
      return;
    }
    _files!.sort(_fileSortComparator());
    _listingOrderChanged();
  }

  _PanelSortSpec _fileSortSpec() {
    final columns = _ref.read(fileColumnsProvider(side));
    FileColumnDefinition? column(String? id) {
      for (final value in columns) {
        if (value.id == id) return value;
      }
      return null;
    }

    return (
      primaryColumn: column(_sortColumnId),
      secondaryColumn: column(_secondarySortColumnId),
      sortBy: _sortBy,
      sortOrder: _sortOrder,
      secondarySortBy: _secondarySortBy,
      secondarySortOrder: _secondarySortOrder,
      sortFoldersLikeFiles: _ref.read(sortFoldersLikeFilesProvider),
      usePathTieBreaker: _showingSearchResults || _isFlatView,
    );
  }

  Comparator<FileItem> _fileSortComparator() => _compareFiles(_fileSortSpec());

  static Comparator<FileItem> _compareFiles(
    _PanelSortSpec spec, {
    Map<FileItem, String>? names,
    Map<FileItem, String>? extensions,
  }) {
    int compareKey(FileItem a, FileItem b, SortBy sortBy) {
      if (sortBy == SortBy.name && names != null) {
        return names[a]!.compareTo(names[b]!);
      }
      if (sortBy == SortBy.extension && extensions != null) {
        if (a.isFolder || b.isFolder) return 0;
        return extensions[a]!.compareTo(extensions[b]!);
      }
      return PanelNotifier.compareSortKey(a, b, sortBy);
    }

    final primarySort = spec.primaryColumn == null
        ? spec.sortBy
        : spec.primaryColumn!.builtInSort;

    return (a, b) {
      // ".." always stays at the top
      if (a.name == '..') return b.name == '..' ? 0 : -1;
      if (b.name == '..') return 1;

      if (a.isFolder && !b.isFolder) return -1;
      if (!a.isFolder && b.isFolder) return 1;
      if (a.isFolder &&
          !spec.sortFoldersLikeFiles &&
          primarySort != SortBy.size) {
        return compareKey(a, b, SortBy.name);
      }

      int comparison =
          spec.primaryColumn?.compare(a, b) ?? compareKey(a, b, spec.sortBy);
      if (spec.sortOrder == SortOrder.descending) comparison = -comparison;

      // Secondary sort key when primary ties
      if (comparison == 0 &&
          (spec.secondarySortBy != null || spec.secondaryColumn != null)) {
        final int secondary =
            spec.secondaryColumn?.compare(a, b) ??
            compareKey(a, b, spec.secondarySortBy!);
        comparison = spec.secondarySortOrder == SortOrder.ascending
            ? secondary
            : -secondary;
      }

      if (comparison == 0 && spec.usePathTieBreaker) {
        comparison = (a.path ?? '').compareTo(b.path ?? '');
        if (spec.sortOrder == SortOrder.descending) comparison = -comparison;
      }
      return comparison;
    };
  }

  static Uint32List _orderedLocalFiles(
    ({List<FileItem> files, _PanelSortSpec spec}) request,
  ) {
    final files = request.files;
    final spec = request.spec;
    final names = Map<FileItem, String>.identity();
    final extensions =
        spec.sortBy == SortBy.extension ||
            spec.secondarySortBy == SortBy.extension
        ? Map<FileItem, String>.identity()
        : null;
    for (final file in files) {
      names[file] = file.name.toLowerCase();
      extensions?[file] = file.extension;
    }
    final order = Uint32List(files.length);
    for (var index = 0; index < order.length; index++) {
      order[index] = index;
    }
    final compare = _compareFiles(spec, names: names, extensions: extensions);
    order.sort((a, b) => compare(files[a], files[b]));
    return order;
  }

  Future<void> _sortLoadedLocalFiles(
    List<FileItem> files,
    bool Function() isCurrent, {
    bool preserveCursor = false,
  }) async {
    void sortSynchronously() {
      final cursor = preserveCursor ? cursorItem : null;
      _sortFiles();
      if (preserveCursor) _resetCursor(preserveItem: cursor);
    }

    if (files.length < PanelNotifier._backgroundSortThreshold) {
      sortSynchronously();
      return;
    }
    final revision = _listingOrderRevision;
    final spec = _fileSortSpec();
    bool canApply() =>
        isCurrent() &&
        identical(_files, files) &&
        revision == _listingOrderRevision &&
        spec == _fileSortSpec();
    await PanelNotifier._listingWorkerLock.synchronized(() async {
      if (!canApply()) return;
      try {
        final order = await compute(_orderedLocalFiles, (
          files: files,
          spec: spec,
        ), debugLabel: 'local-directory-sort');
        if (!canApply()) return;
        // The worker returns positions so each row keeps its original object
        // identity and captured storage origin on the main isolate.
        final cursor = preserveCursor ? cursorItem : null;
        files.setAll(0, [for (final index in order) files[index]]);
        _listingOrderChanged();
        if (preserveCursor) _resetCursor(preserveItem: cursor);
      } catch (error) {
        if (!canApply()) return;
        PanelNotifier._log.warn('Background directory sort failed', error);
        sortSynchronously();
      }
    });
  }

  void _sortUserFiles({bool preserveCursor = false}) {
    final files = _files;
    final origin = _currentDirectoryOrigin;
    if (kIsWeb ||
        files == null ||
        files.length < PanelNotifier._backgroundSortThreshold ||
        _isLoading ||
        !hasVerifiedDirectoryListing ||
        origin?.source.isLocal != true) {
      final cursor = preserveCursor ? cursorItem : null;
      _sortFiles();
      if (preserveCursor) _resetCursor(preserveItem: cursor);
      return;
    }
    final generation = _listingGeneration;
    final directoryOrigin = origin!;
    bool isCurrent() =>
        !_isDisposed &&
        generation == _listingGeneration &&
        directoryOrigin.isCurrent &&
        identical(_files, files);
    _listingOrderChanged();
    unawaited(
      _sortLoadedLocalFiles(
        files,
        isCurrent,
        preserveCursor: preserveCursor,
      ).then((_) {
        if (isCurrent()) _publishPanelChange();
      }),
    );
  }
}
