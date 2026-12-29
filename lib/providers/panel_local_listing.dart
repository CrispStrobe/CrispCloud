part of 'panel_provider.dart';

extension _LocalListing on PanelNotifier {
  // --- Internal loading ---
  Future<void> _initializeLocalPath() async {
    var generation = _listingGeneration;
    bool isCurrent() => !_isDisposed && generation == _listingGeneration;
    try {
      final initialPath = await _localFileService.getInitialPath();
      if (!isCurrent()) return;
      // A restored root tab or the default field is not browseable on iPad.
      // Keep an actual restored tab path, but adopt the service's safe start.
      final activePath = activeTab?.path;
      if (activePath == null || activePath == '/' || activePath.isEmpty) {
        _localPath = initialPath;
      }
      if (!kIsWeb &&
          Platform.isMacOS &&
          _localFileService.grantedBasePath == null &&
          await missingMacVolume(_localPath) == null) {
        if (!isCurrent()) return;
        _ref
            .read(errorProvider)
            .addError(
              'Please select a base directory to grant access (e.g., your home folder)',
              code: PanelErrorCode.selectBase,
            );
        final initialDirectory = await _localFileService
            .getSafeFallbackDirectory();
        if (!isCurrent()) return;
        final grantedPath = await _localFileService.requestDirectoryAccess(
          initialDirectory: initialDirectory,
        );
        if (!isCurrent()) return;
        if (grantedPath != null) {
          _localPath = grantedPath;
          _ref.read(errorProvider).clearErrors();
        } else {
          final fallback = await _localFileService.getSafeFallbackDirectory();
          if (!isCurrent()) return;
          _localPath = fallback;
          _ref.read(errorProvider).clearErrors();
          _ref
              .read(errorProvider)
              .addError(
                'Access cancelled. Using fallback directory.',
                code: PanelErrorCode.accessCancelled,
              );
        }
      }
      final loading = _loadLocalFiles();
      generation = _listingGeneration;
      await loading;
      if (!isCurrent()) return;
      _pushHistory(currentPath);
      _syncTabPath();
      _publishPanelChange();
    } catch (e) {
      if (!isCurrent()) return;
      PanelNotifier._log.warn('operation failed', e);
      final String fallback;
      try {
        fallback = await _localFileService.getSafeFallbackDirectory();
      } catch (_) {
        if (!isCurrent()) return;
        rethrow;
      }
      if (!isCurrent()) return;
      _localPath = fallback;
      _ref.read(errorProvider).addError(e.toString(), cause: e);
      _publishPanelChange();
    }
  }

  Future<void> _loadLocalFiles({
    bool fallbackOnMissing = true,
    bool Function()? sourceIsCurrent,
    bool allowAccessRequests = true,
    List<FileSystemEntity>? directorySnapshot,
  }) {
    final load = _loadLocalFilesNow(
      fallbackOnMissing: fallbackOnMissing,
      sourceIsCurrent: sourceIsCurrent,
      allowAccessRequests: allowAccessRequests,
      directorySnapshot: directorySnapshot,
    );
    _localLoad = load;
    return load.whenComplete(() {
      if (identical(_localLoad, load)) _localLoad = null;
    });
  }

  /// Wait until the newest local load, including any it was replaced by, has
  /// settled. Its own caller reports its failure; this only waits for it.
  Future<void> _settleLocalLoads() async {
    for (var load = _localLoad; load != null; load = _localLoad) {
      try {
        await load;
      } catch (_) {}
      if (_isDisposed || identical(load, _localLoad)) return;
    }
  }

  Future<void> _loadLocalFilesNow({
    bool fallbackOnMissing = true,
    bool Function()? sourceIsCurrent,
    bool allowAccessRequests = true,
    List<FileSystemEntity>? directorySnapshot,
  }) async {
    if (_showingSearchResults || !(sourceIsCurrent?.call() ?? true)) return;
    final listingTime = Stopwatch()..start();
    final generation = ++_listingGeneration;
    // This loader must never receive an archive's virtual path. If an archive
    // failed to open or a stale tab restored one, leave archive mode first.
    if (_archiveSource != null) {
      final archivePath =
          _archiveFrames.firstOrNull?.source.archivePath ??
          _archiveSource!.archivePath;
      _clearArchiveState();
      if (side == PanelSide.local && archivePath.contains('/')) {
        _localPath = p.dirname(archivePath);
      }
    }
    if (!kIsWeb && PanelNotifier._isArchiveVirtualPath(_localPath)) {
      _localPath = await _localFileService.getSafeFallbackDirectory();
    }
    if (_isDisposed || generation != _listingGeneration) return;
    final listingPath = _localPath;
    if (_localWatch != null && _localWatch!.path != listingPath) {
      _stopLocalWatcher();
    }
    _requestedListingSource = LocalPanelSource(listingPath);
    final origin = _guardLocalGrant(
      PanelFileOrigin._(LocalPanelSource(listingPath), () => !_isDisposed),
      listingPath,
      allowNamespaceRoot: true,
    );
    bool stillCurrent() {
      if (_isDisposed || generation != _listingGeneration) return false;
      if (origin.isCurrent && (sourceIsCurrent?.call() ?? true)) return true;
      // Discard the result without keeping a dead request in a loading state.
      // The owning presentation exposes its unavailable source until refresh.
      _isLoading = false;
      _publishPanelChange();
      return false;
    }

    _beginDirectoryPresentation(generation, origin);
    PanelNotifier._log.debug('_loadLocalFiles: $currentPath (web=$kIsWeb)');
    _isLoading = true;
    _publishPanelChange();
    if (!stillCurrent()) return;

    final dirCache = _ref.read(directoryCacheProvider);
    final cacheKey = DirectoryCacheService.key('local', listingPath);

    // Show the last listing for this folder immediately. It is replaced by
    // the fresh listing below, but makes revisiting large folders instant.
    // Do not stamp origins here: only the fresh directory listing may
    // authorize editing.
    if (!_showingSearchResults) {
      final cached = dirCache.get(cacheKey);
      if (cached != null && cached.isNotEmpty) {
        final prev = cursorItem;
        _files = cached
            .where(
              (file) =>
                  _showHiddenFiles ||
                  !file.name.startsWith('.') ||
                  file.name == '..',
            )
            .toList();
        _sortFiles();
        _resetCursor(preserveItem: prev);
        _publishPanelChange();
      }
    }

    try {
      final missingVolume = await missingMacVolume(listingPath);
      if (!stillCurrent()) return;
      if (missingVolume != null) {
        _stopLocalWatcher();
        _files = [];
        _isLoading = false;
        _directoryListingFailure = AppError(
          'The volume at $missingVolume is unavailable. Reconnect it or open another folder.',
          code: PanelErrorCode.volumeUnavailable,
          arguments: {'path': missingVolume},
        );
        _publishPanelChange();
        return;
      }
      List<FileSystemEntity>? entities;
      try {
        entities =
            directorySnapshot ??
            await (allowAccessRequests
                ? _localFileService.listDirectory(listingPath)
                : _localFileService.listDirectorySnapshot(listingPath));
      } on FileSystemException catch (e) {
        if (!stillCurrent()) return;
        if (!allowAccessRequests ||
            _windowsDesktop ||
            !_isPermissionDenied(e)) {
          rethrow;
        }
        final service = _localFileService;
        if (service is LocalDirectoryGrantPicker) {
          if (_relaunchRequired()) rethrow;
          final granted = await (service as LocalDirectoryGrantPicker)
              .requestDirectoryGrantForPath(listingPath);
          if (!stillCurrent()) return;
          if (granted == null) rethrow;
          final (destination, snapshot) = await _directoryPickerDestination(
            listingPath,
            granted,
          );
          if (!stillCurrent()) return;
          if (destination != listingPath &&
              await _openPickedLocalDirectory(
                destination,
                allowAccessRequests: false,
              )) {
            return;
          }
          if (!stillCurrent()) return;
          if (destination != listingPath) rethrow;
          entities = snapshot ?? await _localFileService.listDirectorySnapshot(listingPath);
        } else {
          final granted = await service.ensureAccess(listingPath);
          if (!stillCurrent()) return;
          if (!granted) rethrow;
          entities = await _localFileService.listDirectory(listingPath);
        }
      }
      if (!stillCurrent()) return;
      if (entities == null) {
        _files = [];
        _isLoading = false;
        _directoryListingFailure = AppError(
          'Local file access is not supported on this platform.',
          code: PanelErrorCode.localUnsupported,
        );
        if (!kIsWeb) {
          _ref
              .read(errorProvider)
              .addError(
                'Local file access is not supported on this platform.',
                code: PanelErrorCode.localUnsupported,
              );
        }
        PanelNotifier._log.warn(
          'listDirectory returned null for "$listingPath"',
        );
        _publishPanelChange();
        return;
      }
      PanelNotifier._log.debug(
        'listDirectory("$listingPath") returned ${entities.length} entities',
      );

      // Start before the potentially long metadata pass. A notification
      // received while this load runs will be checked once it settles.
      _startLocalWatcher(listingPath);
      final enumerationMs = listingTime.elapsedMilliseconds;

      // Reuse metadata from the cached listing while the fresh stat pass runs.
      final cachedByPath = <String, FileItem>{};
      final cached = dirCache.get(cacheKey);
      if (cached != null) {
        for (final item in cached) {
          final path = item.path;
          if (path != null) cachedByPath[path] = item;
        }
      }

      // Prepend ".." parent-dir entry unless we're at root.
      final items = <FileItem>[];
      final parentPath = p.dirname(listingPath);
      if (parentPath != listingPath && listingPath != '/') {
        items.add(FileItem(name: '..', path: parentPath, isFolder: true));
      }

      // On web, stat is synchronous — no need for progressive loading.
      if (kIsWeb) {
        for (final entity in entities) {
          try {
            final name = p.basename(entity.path);
            if (!_showHiddenFiles && name.startsWith('.')) continue;
            final isFolder = entity is Directory;
            int size = 0;
            DateTime updated = DateTime.now();
            if (!isFolder) {
              final meta = _localFileService.getWebMetadata(entity.path);
              size = meta['size'] ?? 0;
              updated = meta['modified'] ?? DateTime.now();
            }
            items.add(
              FileItem(
                name: name,
                path: entity.path,
                isFolder: isFolder,
                size: size,
                updatedAt: updated,
              ),
            );
          } catch (e) {
            PanelNotifier._log.warn('operation failed', e);
            continue;
          }
        }
        final prev = cursorItem;
        _files = items;
        _recordOrigins(items, origin);
        _sortFiles();
        _applyPendingRevealOrReset(origin, preserveItem: prev);
        _isLoading = false;
        _ref.read(errorProvider).clearErrors();
        dirCache.put(cacheKey, _files!);
        _publishPanelChange();
        return;
      }

      // Native: show names immediately, then stat in batches for size/date.
      // Reuse any cached metadata for the same paths so the first paint already
      // has useful sizes/dates even before the stat pass catches up.
      for (final entity in entities) {
        try {
          final name = p.basename(entity.path);
          if (!_showHiddenFiles && name.startsWith('.')) continue;
          final cachedItem = cachedByPath[entity.path];
          if (cachedItem != null) {
            items.add(cachedItem);
          } else {
            // Guess folder vs file from entity type (no stat needed).
            final isFolder = entity is Directory;
            items.add(
              FileItem(
                name: name,
                path: entity.path,
                isFolder: isFolder,
                isSymlink: entity is Link ? true : null,
              ),
            );
          }
        } catch (e) {
          PanelNotifier._log.warn('operation failed', e);
          continue;
        }
      }
      // Show items immediately (possibly with cached size/date). Re-anchor the
      // cursor by path so a finished rename or transfer keeps the marker on the
      // row it acted on instead of on whatever now sits at that index.
      final previousCursor = cursorItem;
      _files = items;
      _recordOrigins(items, origin);
      await _sortLoadedLocalFiles(items, stillCurrent);
      if (!stillCurrent() || !identical(_files, items)) return;
      _applyPendingRevealOrReset(origin, preserveItem: previousCursor);
      _isLoading = true; // still loading metadata
      _metadataPriorityGeneration = generation;
      _metadataPriorityPath = null;
      _ref.read(errorProvider).clearErrors();
      _publishPanelChange();

      final firstRowsMs = listingTime.elapsedMilliseconds;

      // Keep stat targets stable even if the user reorders the visible list
      // while a batch is running. Look up positions only after such a reorder.
      final targets = List<FileItem>.of(items, growable: false);
      final originalOrder = _listingOrderRevision;
      var indexedOrder = originalOrder;
      Map<String?, int>? positions;
      var changedFolderType = false;
      final folderSizeScans = _ref.read(_folderSizeScansProvider);
      const batchSize = 256;
      final cursorBatch =
          (_cursorIndex < 0 ? 0 : _cursorIndex) ~/ batchSize * batchSize;
      final pendingBatches = <int>{
        if (cursorBatch < targets.length) cursorBatch,
        for (var start = 0; start < targets.length; start += batchSize) start,
      };
      Map<String?, int>? targetIndices;
      String? lastPriority;
      NativeStorageScanWorker? worker;
      var batches = 0, nativeRows = 0, fallbackRows = 0, targetReads = 0;
      try {
        while (pendingBatches.isNotEmpty) {
          var batchStart = pendingBatches.first;
          final priority = _metadataPriorityPath;
          if (priority != null && priority != lastPriority) {
            lastPriority = priority;
            final index = targets[batchStart].path == priority
                ? batchStart
                : (targetIndices ??= {
                    for (var i = 0; i < targets.length; i++) targets[i].path: i,
                  })[priority];
            if (index != null) {
              final wanted = index ~/ batchSize * batchSize;
              if (pendingBatches.contains(wanted)) batchStart = wanted;
            }
          }
          pendingBatches.remove(batchStart);
          final end = (batchStart + batchSize).clamp(0, targets.length);
          final batch = [
            for (final item in targets.getRange(batchStart, end))
              (item.name, item.path),
          ];
          if (batch.every((entry) => entry.$1 == '..' || entry.$2 == null)) {
            continue;
          }
          worker ??= await NativeStorageScanWorker.start();
          if (!stillCurrent() || !identical(_files, items)) return;
          final metadata = await worker.readPanelMetadata(batch);
          if (!stillCurrent() || !identical(_files, items)) return;
          batches++;
          nativeRows += metadata.nativeRows;
          fallbackRows += metadata.fallbackRows;
          targetReads += metadata.targetReads;
          // Do not mutate the visible list from delayed stat futures. A newer
          // navigation may own it before a batch finishes.
          if (indexedOrder != _listingOrderRevision) {
            positions = {
              for (var index = 0; index < items.length; index++)
                items[index].path: index,
            };
            indexedOrder = _listingOrderRevision;
          }
          for (var offset = 0; offset < metadata.rows.length; offset++) {
            final updated = metadata.rows[offset];
            if (updated == null) continue;
            final index = positions == null
                ? batchStart + offset
                : positions[updated.path];
            if (index == null ||
                index >= items.length ||
                items[index].path != updated.path) {
              continue;
            }
            final previous = items[index];
            final calculatedSize = previous.calculatedSize;
            final replacement = calculatedSize != null && updated.isFolder
                ? updated.copyWith(calculatedSize: calculatedSize)
                : _restoreFolderSize(folderSizeScans, origin, updated);
            items[index] = replacement;
            _fileOrigins[replacement] = _guardLocalGrant(
              origin,
              replacement.path,
            );
            _updateProjectionSnapshot(previous, replacement);
            final sameType = previous.isFolder == replacement.isFolder;
            if (sameType) {
              _folderSizes[replacement] ??= _folderSizes[previous];
              _selection.replaceSnapshot(previous, replacement);
            } else {
              changedFolderType = true;
              if (identical(_selection.lookup(previous), previous)) {
                _selection.remove(previous);
              }
            }
            if (identical(_lastSelected, previous)) {
              _lastSelected = sameType ? replacement : null;
            }
            if (identical(_itemToScrollTo, previous)) {
              _itemToScrollTo = sameType ? replacement : null;
            }
          }
          _publishPanelChange();
        }
      } finally {
        if (_metadataPriorityGeneration == generation) {
          _metadataPriorityGeneration = null;
          _metadataPriorityPath = null;
        }
        await worker?.close();
      }
      if (!stillCurrent() || !identical(_files, items)) return;

      bool sortsOnMetadata(SortBy? key, String? columnId) {
        final columns = _ref.read(fileColumnsProvider(side));
        for (final column in columns) {
          if (column.id == columnId) {
            return column.kind == FileColumnKind.size ||
                column.kind == FileColumnKind.modified;
          }
        }
        return key == SortBy.size || key == SortBy.date;
      }

      if (changedFolderType ||
          sortsOnMetadata(_sortBy, _sortColumnId) ||
          sortsOnMetadata(_secondarySortBy, _secondarySortColumnId)) {
        await _sortLoadedLocalFiles(items, stillCurrent, preserveCursor: true);
        if (!stillCurrent() || !identical(_files, items)) return;
      }
      _isLoading = false;
      if (!stillCurrent()) return;
      dirCache.put(cacheKey, _withoutFolderSizes(_files!));
      PanelNotifier._log.debug(
        'Local listing metadata: ${entities.length} entries, '
        'enumeration ${enumerationMs}ms, first rows ${firstRowsMs}ms, '
        'complete ${listingTime.elapsedMilliseconds}ms, $batches batches, '
        '$nativeRows single-lookups, $fallbackRows fallback rows, '
        '$targetReads link-target reads',
      );
      // Fire-and-forget free space fetch (result stored in _freeBytes, shown in status bar)
      _updateFreeSpace(listingPath);
      _publishPanelChange();
    } catch (e) {
      if (!stillCurrent()) return;
      PanelNotifier._log.warn('operation failed', e);
      _isLoading = false;
      final windowsFailure =
          !kIsWeb && Platform.isWindows && e is FileSystemException
          ? WindowsFolderFailure.read(listingPath, e)
          : null;
      final description = e.toString();
      final missing =
          e is PathNotFoundException ||
          description.contains('No such file') ||
          description.contains('PathNotFoundException') ||
          description.contains('Not a directory') ||
          description.contains('errno = 20');
      if (fallbackOnMissing && missing) {
        final fallback = await _localFileService.getSafeFallbackDirectory();
        if (!stillCurrent()) return;
        if (fallback != _localPath) {
          _localPath = fallback;
          await _loadLocalFiles(
            fallbackOnMissing: false,
            sourceIsCurrent: sourceIsCurrent,
            allowAccessRequests: allowAccessRequests,
          );
          if (_isDisposed) return;
          _syncTabPath();
          _ref
              .read(errorProvider)
              .addError(
                'Folder not found. Returned to your Home folder.',
                code: PanelErrorCode.homeFallback,
              );
          return;
        }
      }
      if (windowsFailure != null) {
        _files = [];
        final message = windowsFailure.toString();
        _directoryListingFailure = AppError(message, cause: windowsFailure);
        _ref.read(errorProvider).addError(message, cause: windowsFailure);
        _publishPanelChange();
        return;
      }
      if (!kIsWeb &&
          (e is PathAccessException ||
              e.toString().contains('Operation not permitted'))) {
        _files = [];
        if (_relaunchRequired()) {
          // A new grant cannot help: macOS no longer recognises this process.
          _directoryListingFailure = AppError(
            PanelNotifier._relaunchRequiredMessage,
            code: PanelErrorCode.relaunchRequired,
            cause: e,
          );
          _publishPanelChange();
          return;
        }
        _directoryListingFailure = AppError(
          'Permission denied. Use the Browse button to grant access.',
          code: PanelErrorCode.permissionDenied,
          cause: e,
        );
        _ref
            .read(errorProvider)
            .addError(
              'Permission denied. Use the Browse button to grant access.',
              code: PanelErrorCode.permissionDenied,
            );
        _publishPanelChange();
        return;
      }
      _files = [];
      _directoryListingFailure = AppError(e.toString(), cause: e);
      _ref.read(errorProvider).addError(e.toString(), cause: e);
      _publishPanelChange();
    }
  }
}

extension _LocalWatch on PanelNotifier {
  Future<bool> _refreshLocalIfChanged() async {
    final path = _localPath;
    final generation = _listingGeneration;
    final tab = _activeTabId;
    final origin = _currentDirectoryOrigin;
    bool current() =>
        !_isDisposed &&
        generation == _listingGeneration &&
        tab == _activeTabId &&
        path == _localPath &&
        !_showingSearchResults &&
        !isInArchive &&
        !_isFlatView &&
        _pendingTabStorage == null &&
        (origin == null || origin.isCurrent) &&
        !_currentListingIsRemote();

    if (!current()) return false;
    List<FileSystemEntity>? snapshot;
    try {
      snapshot = await _localFileService.listDirectorySnapshot(path);
    } on PathNotFoundException {
      // Re-enter the normal missing-directory handling without opening a picker.
    } on FileSystemException {
      if (await Directory(path).exists()) return false;
    } catch (_) {
      // A legacy service cannot guarantee a noninteractive directory read.
      return false;
    }
    if (!current()) return false;
    if (snapshot != null && !await _localRowsChanged(snapshot, current)) {
      return false;
    }
    if (!current()) return false;
    return _refreshLock.synchronized(() async {
      if (!current()) return false;
      if (origin != null) {
        _ref.read(_folderSizeScansProvider).invalidate(origin.storageId, path);
      }
      await _loadLocalFiles(
        directorySnapshot: snapshot,
        allowAccessRequests: false,
      );
      return true;
    });
  }

  /// Check membership first. For unchanged names, read the same native
  /// metadata as the listing, including link targets and hard-link badges.
  Future<bool> _localRowsChanged(
    List<FileSystemEntity> snapshot,
    bool Function() current,
  ) async {
    final previous = {
      for (final item in _files ?? const <FileItem>[])
        if (item.name != '..') item.path: item,
    };
    final batch = <(String, String?)>[];
    NativeStorageScanWorker? worker;
    Future<bool> changedBatch() async {
      worker ??= await NativeStorageScanWorker.start();
      if (!current()) return false;
      final metadata = await worker!.readPanelMetadata(batch);
      batch.clear();
      for (final row in metadata.rows) {
        if (row == null) continue;
        final before = previous[row.path];
        if (before == null ||
            before.isFolder != row.isFolder ||
            before.size != row.size ||
            before.updatedAt != row.updatedAt ||
            before.isSymlink != row.isSymlink ||
            before.symlinkTarget != row.symlinkTarget ||
            before.isHardLink != row.isHardLink) {
          return true;
        }
      }
      return false;
    }

    var visible = 0;
    for (final entity in snapshot) {
      if (!_showHiddenFiles && p.basename(entity.path).startsWith('.')) {
        continue;
      }
      if (!previous.containsKey(entity.path)) return true;
      visible++;
    }
    if (previous.length != visible) return true;
    try {
      for (final entry in previous.values) {
        batch.add((entry.name, entry.path));
        if (batch.length == 256) {
          if (await changedBatch()) return true;
          if (!current()) return false;
        }
      }
      return batch.isNotEmpty && await changedBatch();
    } finally {
      await worker?.close();
    }
  }

  void _startLocalWatcher(String path) {
    if (kIsWeb || _localWatch?.path == path) return;
    _stopLocalWatcher();
    final directory = Directory(path);
    if (!directory.existsSync()) return;
    final storage = storageReferenceForSource(LocalPanelSource(path)).id;
    late final LocalDirectoryWatch watch;
    watch = LocalDirectoryWatch(
      path: path,
      pollInterval: PanelNotifier.debugLocalPollInterval,
      invalidate: (changed) {
        _ref.read(_folderSizeScansProvider).invalidate(storage, changed);
      },
      check: () async {
        await _settleLocalLoads();
        if (identical(_localWatch, watch) && _localPath == path) {
          await refreshIfChanged();
        }
      },
    );
    _localWatch = watch;
    watch.start(
      PanelNotifier.debugForceLocalPolling || !FileSystemEntity.isWatchSupported
          ? null
          : () => directory.watch().map((event) => event.path),
    );
  }

  void _stopLocalWatcher() {
    _localWatch?.dispose();
    _localWatch = null;
  }
}
