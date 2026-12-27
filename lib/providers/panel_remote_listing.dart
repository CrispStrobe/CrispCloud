part of 'panel_provider.dart';

extension _RemoteListing on PanelNotifier {
  Future<bool> _refreshRemoteIfChanged() async {
    final path = _remotePath;
    if (_remoteFingerprint == null || _remoteFingerprintPath != path) {
      return false;
    }
    final auth = _ref.read(authProvider);
    final selectedSource = _ref.read(panelSourceProvider(side));
    final selected = selectedSource is RemotePanelSource
        ? selectedSource
        : _remoteSourceForListing();
    final client = selected?.client ?? auth.client;
    final providerName = selected?.providerName ?? auth.providerName;
    if (!_isConnectedClient(client)) return false;
    final origin = _remoteOrigin(client, providerName, path);
    if (!origin.isCurrent || _remoteFingerprintStorage != origin.storageId) {
      return false;
    }
    try {
      final result = await client.listPath(path);
      if (_isDisposed ||
          _showingSearchResults ||
          isInArchive ||
          _isFlatView ||
          !origin.isCurrent ||
          path != _remotePath ||
          !_currentListingIsRemote() ||
          !_isConnectedClient(client)) {
        return false;
      }
      final fingerprint = (RemoteListingFingerprint(
        showHidden: _showHiddenFiles,
      )..addPage(result)).finish();
      if (fingerprint == _remoteFingerprint) return false;
      await refresh();
      return true;
    } catch (_) {
      return false;
    }
  }

  (List<FileItem>, List<FileItem>) _remoteDirectoryRows(
    Map<String, dynamic> result,
    String listingPath,
  ) {
    final folders =
        (result['folders'] as List<dynamic>?)?.map((item) {
          final map = item as Map<String, dynamic>;
          DateTime? folderDate;
          final rawDate =
              map['modificationTime'] ??
              map['lastModified'] ??
              map['timestamp'];
          if (rawDate != null) {
            try {
              if (rawDate is int) {
                folderDate = DateTime.fromMillisecondsSinceEpoch(rawDate);
              } else {
                folderDate = DateTime.parse(rawDate.toString());
              }
            } catch (e) {
              PanelNotifier._log.warn('operation failed', e);
            }
          }
          final meta = Map<String, dynamic>.from(map)
            ..removeWhere(
              (k, _) => const {
                'name',
                'uuid',
                'modificationTime',
                'lastModified',
                'timestamp',
              }.contains(k),
            );
          return FileItem(
            name: map['name'] ?? 'Unknown',
            path: p.posix.join(listingPath, map['name'] ?? 'Unknown'),
            isFolder: true,
            uuid: map['uuid'],
            updatedAt: folderDate,
            isSymlink: map['isSymlink'] == true ? true : null,
            symlinkTarget: map['symlinkTarget']?.toString(),
            metadata: meta.isNotEmpty ? meta : null,
          );
        }).toList() ??
        [];

    final files =
        (result['files'] as List<dynamic>?)?.map((item) {
          final map = item as Map<String, dynamic>;
          final fileName = map['name'] ?? 'Unknown';
          final rawType = map['fileType'] ?? map['type'] ?? '';
          final fileType = rawType.toString().toLowerCase();
          String fullName = fileName;
          if (fileType.isNotEmpty &&
              fileType != 'file' &&
              !fileName.toLowerCase().endsWith('.$fileType')) {
            fullName = '$fileName.$rawType';
          }
          DateTime? fileDate;
          final rawDate = map['modificationTime'] ?? map['lastModified'];
          if (rawDate != null) {
            try {
              if (rawDate is int) {
                fileDate = DateTime.fromMillisecondsSinceEpoch(rawDate);
              } else {
                fileDate = DateTime.parse(rawDate.toString());
              }
            } catch (e) {
              PanelNotifier._log.warn('operation failed', e);
            }
          }
          final meta = Map<String, dynamic>.from(map)
            ..removeWhere(
              (k, _) => const {
                'name',
                'uuid',
                'size',
                'modificationTime',
                'lastModified',
                'fileType',
                'type',
                'timestamp',
              }.contains(k),
            );
          return FileItem(
            name: fullName,
            path: p.posix.join(listingPath, fullName),
            isFolder: false,
            size: map['size'] is int
                ? map['size'] as int
                : int.tryParse(map['size']?.toString() ?? ''),
            uuid: map['uuid'],
            updatedAt: fileDate,
            isSymlink: map['isSymlink'] == true ? true : null,
            isHardLink: map['isHardLink'] == true && map['isSymlink'] != true,
            symlinkTarget: map['symlinkTarget']?.toString(),
            metadata: meta.isNotEmpty ? meta : null,
          );
        }).toList() ??
        [];

    return (folders, files);
  }

  Future<void> _loadRemoteFiles({bool Function()? sourceIsCurrent}) async {
    // When the panel is showing search results, skip the normal directory
    // listing unless clearSearchResults() has already reset the flag.
    if (_showingSearchResults || !(sourceIsCurrent?.call() ?? true)) {
      PanelNotifier._log.debug(
        'Skipping _loadRemoteFiles — panel is showing search results',
      );
      return;
    }

    _stopLocalWatcher();
    final previousOrigin = _verifiedListingGeneration == _listingGeneration
        ? _currentDirectoryOrigin
        : null;
    final generation = ++_listingGeneration;
    final auth = _ref.read(authProvider);
    // A disconnected, explicitly selected cloud still owns the panel's
    // placeholder. Never substitute a different authenticated account.
    final selectedSource = _ref.read(panelSourceProvider(side));
    final selected = selectedSource is RemotePanelSource
        ? selectedSource
        : _remoteSourceForListing();
    final client = selected?.client ?? auth.client;
    final providerName = selected?.providerName ?? auth.providerName;
    final listingPath = _remotePath;
    final origin = _remoteOrigin(client, providerName, listingPath);
    bool stillCurrent() {
      if (_isDisposed || generation != _listingGeneration) return false;
      if (origin.isCurrent && (sourceIsCurrent?.call() ?? true)) return true;
      _isLoading = false;
      _publishPanelChange();
      return false;
    }

    final pool = RemoteDirectoryListings.forClient(client);
    final revision = pool.revision;
    final cacheKey = pool.cacheKey(listingPath);
    final progressive = client is ProgressiveCloudDirectoryReader;
    final retainListing =
        previousOrigin != null &&
        PanelNotifier._sameFileSource(previousOrigin.source, origin.source) &&
        _files != null;
    _requestedListingSource = origin.source;
    _beginDirectoryPresentation(generation, origin);
    _isLoading = true;
    _publishPanelChange();
    if (_isDisposed ||
        generation != _listingGeneration ||
        (sourceIsCurrent != null && !stillCurrent())) {
      return;
    }

    StreamIterator<Map<String, dynamic>>? read;
    var published = false;
    try {
      if (!_isConnectedClient(client)) {
        _files = [];
        _isLoading = false;
        _publishPanelChange();
        return;
      }

      final dirCache = _ref.read(directoryCacheProvider);
      final cached = dirCache.get(cacheKey);
      if ((_files == null && cached != null) ||
          (progressive && !retainListing)) {
        final previous = cursorItem;
        _files = cached == null
            ? []
            : [
                for (final item in cached)
                  if (_showHiddenFiles ||
                      !item.name.startsWith('.') ||
                      item.name == '..')
                    item,
              ];
        // Cached rows can be shown at once. They have no authority in this
        // generation, and only the fresh rows below receive an origin.
        _sortFiles();
        _resetCursor(preserveItem: previous);
        if (cached != null) _publishPanelChange();
      }

      final listingTime = Stopwatch()..start();
      Duration? firstRows;
      final fingerprint = RemoteListingFingerprint(
        showHidden: _showHiddenFiles,
      );
      final items = <FileItem>[];
      final seen = <String>{};
      if (listingPath != '/' && listingPath.isNotEmpty) {
        final parent = p.posix.dirname(listingPath);
        items.add(
          FileItem(
            name: '..',
            path: parent.isEmpty ? '/' : parent,
            isFolder: true,
          ),
        );
      }
      final firstRealRow = items.length;
      var publishedRows = firstRealRow;
      var lastPublish = Duration.zero;
      _PanelSortSpec? lastOrder;
      // The private accumulator has a sorted prefix. Published snapshots
      // retain their row objects even if the user reorders the visible list.
      void orderRows() {
        final order = _fileSortSpec();
        final compare = _ListingOrder._compareFiles(order);
        if (order != lastOrder) {
          items.sort(compare);
          lastOrder = order;
          return;
        }
        // Merge from the end so we only need a copy of the new rows.
        final incoming = items.sublist(publishedRows)..sort(compare);
        var old = publishedRows - 1;
        var added = incoming.length - 1;
        var out = items.length - 1;
        while (added >= 0) {
          items[out--] = old >= 0 && compare(items[old], incoming[added]) > 0
              ? items[old--]
              : incoming[added--];
        }
      }

      final scans = _ref.read(_folderSizeScansProvider);
      if (!stillCurrent()) return;
      read = StreamIterator(pool.read(listingPath));
      _remoteRead = read;
      while (await read.moveNext()) {
        if (!stillCurrent()) return;
        if (pool.revision != revision) {
          throw const RemoteListingInvalidated();
        }
        final page = read.current;
        fingerprint.addPage(page);
        final (folders, files) = _remoteDirectoryRows(page, listingPath);
        for (final item in [
          for (final folder in folders)
            _restoreFolderSize(scans, origin, folder),
          ...files,
        ]) {
          if (!_showHiddenFiles && item.name.startsWith('.')) continue;
          if (progressive && !seen.add(item.path!)) continue;
          items.add(item);
          if (published) _fileOrigins[item] = origin;
        }
        final rows = items.length;
        // Show the first page immediately, then grow batches geometrically.
        // On slow connections show new rows even before the batch fills.
        if (progressive &&
            !retainListing &&
            rows > publishedRows &&
            (!published ||
                rows - publishedRows >= publishedRows ~/ 2 ||
                listingTime.elapsed - lastPublish >=
                    const Duration(milliseconds: 250))) {
          final cursor = cursorItem;
          orderRows();
          _files = List.of(items);
          if (!published) {
            _recordOrigins(_files!, origin);
            _partialRemoteListing = () =>
                generation == _listingGeneration &&
                pool.revision == revision &&
                origin.isCurrent;
            published = true;
          }
          _resetCursor(preserveItem: cursor);
          publishedRows = rows;
          lastPublish = listingTime.elapsed;
          firstRows ??= lastPublish;
          _publishPanelChange();
          // A fast producer can keep the microtask queue occupied for the
          // entire directory. Let the event loop render this batch first.
          await Future<void>.delayed(Duration.zero);
          if (!stillCurrent()) return;
        }
      }
      if (!stillCurrent()) return;
      if (pool.revision != revision) {
        throw const RemoteListingInvalidated();
      }
      final cursor = cursorItem;
      if (!published || items.length != publishedRows) {
        orderRows();
        _files = items;
        if (!published) _recordOrigins(items, origin);
      }
      _partialRemoteListing = null;
      _applyPendingRevealOrReset(origin, preserveItem: cursor);
      _ref.read(errorProvider).clearErrors();

      dirCache.put(cacheKey, _withoutFolderSizes(_files!));
      _remoteFingerprint = fingerprint.finish();
      _remoteFingerprintPath = listingPath;
      _remoteFingerprintStorage = origin.storageId;
      PanelNotifier._log.debug(
        'Remote listing metadata: $providerName, '
        '${fingerprint.count} entries, '
        'first usable ${(firstRows ?? listingTime.elapsed).inMilliseconds}ms, '
        'complete ${listingTime.elapsedMilliseconds}ms',
      );

      _isLoading = false;
      _publishPanelChange();
    } catch (error) {
      if (!stillCurrent()) return;
      _partialRemoteListing = null;
      if (published) _verifiedListingGeneration = -1;
      _isLoading = false;
      if (error is RemoteListingInvalidated) {
        refreshDebounced(isCurrent: stillCurrent);
      } else {
        PanelNotifier._log.error('Refresh error', error);
        _files ??= [];
        _directoryListingFailure = AppError(error.toString(), cause: error);
        _ref.read(errorProvider).addError(error.toString(), cause: error);
      }
      _publishPanelChange();
    } finally {
      if (identical(_remoteRead, read)) _remoteRead = null;
      if (read != null) unawaited(read.cancel());
    }
  }
}
