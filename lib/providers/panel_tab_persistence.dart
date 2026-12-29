part of 'panel_provider.dart';

extension _TabPersistence on PanelNotifier {
  /// Rewrites the legacy 78 px date width inside a saved tab view.
  ///
  /// Returns true when the snapshot changed, so the caller can persist it.
  bool _migrateSavedTabWidths(Map<String, dynamic> tab) {
    final view = tab['view'];
    if (view is! Map) return false;
    final widths = view['widths'];
    if (widths is! Map) return false;
    final date = widths['date'];
    if (date is! num || date.toDouble() != legacyDateColumnWidth) return false;
    widths['date'] = defaultDateColumnWidth;
    return true;
  }

  /// Restore tabs from SharedPreferences. Falls back to single default tab.
  Future<void> _restoreTabs() async {
    // Skip persistence in test environments to avoid pending timer assertions
    if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
      _initFirstTab();
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      // Saved tab snapshots can still carry the old 78 px date column. Rewrite
      // them once so the absolute date+time default stays readable.
      final tabWidthKey = '${_tabStorageKey}_date_width_v2';
      final tabWidthsMigrated = prefs.getBool(tabWidthKey) ?? false;
      var tabWidthsChanged = false;
      final closedRaw = prefs.getString(_closedTabStorageKey);
      if (closedRaw != null) {
        try {
          final savedClosed = json.decode(closedRaw) as List;
          for (final value
              in savedClosed.reversed
                  .take(PanelNotifier.maxClosedTabs)
                  .toList()
                  .reversed) {
            try {
              final entry = Map<String, dynamic>.from(value as Map);
              final tabJson = Map<String, dynamic>.from(entry['tab'] as Map);
              if (!tabWidthsMigrated && _migrateSavedTabWidths(tabJson)) {
                entry['tab'] = tabJson;
                tabWidthsChanged = true;
              }
              final tab = PanelTab.fromJson(_nextTabId(), tabJson);
              if (tab.storage == null && tab.collectionId == null) continue;
              _closedTabs.add(
                _ClosedPanelTab(tab: tab, index: entry['index'] as int? ?? 0),
              );
            } on Object {
              // Retain usable recovery entries if one saved entry is invalid.
            }
          }
        } on Object {
          // Invalid recovery data must not prevent normal tabs from opening.
        }
      }
      final raw = prefs.getString(_tabStorageKey);
      if (raw != null) {
        final List<dynamic> list = json.decode(raw);
        if (list.isNotEmpty) {
          _tabs.clear();
          for (final item in list) {
            final id = _nextTabId();
            var path = (item['path'] as String?) ?? '/';
            if (PanelNotifier._isArchiveVirtualPath(path)) {
              // Old tab saved while browsing an archive: fall back to the
              // real parent path (or home) instead of a virtual path.
              final archive = path.split(':/').first;
              path = archive.contains('/')
                  ? archive.substring(0, archive.lastIndexOf('/'))
                  : (Platform.environment['HOME'] ?? '/');
              if (path.isEmpty) path = '/';
            }
            if (!kIsWeb &&
                (Platform.isIOS || Platform.isAndroid) &&
                (path == '/' || path.isEmpty)) {
              path = await _localFileService.getSafeFallbackDirectory();
            }
            final tabJson = Map<String, dynamic>.from(item as Map)
              ..['path'] = path;
            if (!tabWidthsMigrated && _migrateSavedTabWidths(tabJson)) {
              tabWidthsChanged = true;
            }
            final restored = PanelTab.fromJson(id, tabJson);
            if (restored.storage == null &&
                restored.collectionId == null &&
                !restored.isCloudSetup) {
              restored.storage = const StorageReference(
                kind: 'remote',
                provider: 'Original source',
                accountKey: 'legacy-unscoped-tab',
              );
            }
            _tabs.add(restored);
          }
          final savedActiveIdx = prefs.getInt('${_tabStorageKey}_active') ?? 0;
          _activeTabId = _tabs[savedActiveIdx.clamp(0, _tabs.length - 1)].id;

          // Sync local path to restored tab
          if (side == PanelSide.local) {
            final tab = activeTab;
            if (tab != null) _localPath = tab.path;
          } else {
            final tab = activeTab;
            if (tab != null) _remotePath = tab.path;
          }
          _publishPanelChange();
          // The original storage of an old tab is unknown. Windows opens a
          // separate recoverable Home/cloud-setup tab without overwriting it.
          if (!(_windowsDesktop &&
              activeTab?.storage?.accountKey == 'legacy-unscoped-tab')) {
            await _restoreSelectedTab();
          }
          if (tabWidthsChanged || !tabWidthsMigrated) {
            await prefs.setBool(tabWidthKey, true);
            if (tabWidthsChanged) unawaited(_saveTabs(force: true));
          }
          return;
        }
      }
    } catch (e) {
      PanelNotifier._log.warn('Tab restore failed', e);
    }
    _initFirstTab();
    if (side == PanelSide.remote && !_windowsDesktop) {
      final auth = _ref.read(authProvider);
      if (auth.isConnected &&
          auth.client.isAuthenticated &&
          !_sourceWasSelected) {
        await openRemoteAccount(
          RemotePanelSource(
            providerName: auth.providerName,
            client: auth.client,
            path: auth.client.rootPath,
          ),
        );
        return;
      }
      if (!kIsWeb && !auth.isConnected) {
        _remotePath = Platform.environment['HOME'] ?? '/';
        final tab = activeTab;
        if (tab != null) tab.path = _remotePath;
      }
      refresh();
    }
  }

  /// Persist current tabs to SharedPreferences.
  Future<void> _saveTabs({
    bool force = false,
    bool rethrowErrors = false,
  }) async {
    _captureTabView();
    _viewSaveDebounce?.cancel();
    if (!force && !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    await _tabSaveLock.synchronized(() async {
      if (_isDisposed) return;
      try {
        _rememberFileListTab();
        for (final tab in List.of(_tabs)) {
          final snapshot = _fileListTabs[tab.id];
          if (snapshot == null) continue;
          if (snapshot.collectionPageIndex != null) {
            tab.collectionId = snapshot.collectionId;
            continue;
          }
          final existingId = snapshot.collectionId ?? tab.collectionId;
          final id = existingId ?? const Uuid().v4();
          try {
            final store = _ref.read(fileCollectionStoreProvider);
            final revision = existingId == null
                ? null
                : store.get(id)?.revision;
            if (existingId != null && revision == null) continue;
            final collection = _collectionSnapshot(
              id: id,
              name: snapshot.title,
              files: snapshot.files,
              selection: snapshot.selection,
              search: snapshot.search,
            );
            await store.save(
              collection,
              expectedRevision: revision,
              isCancelled: () =>
                  _isDisposed || !identical(_fileListTabs[tab.id], snapshot),
            );
            if (_isDisposed) return;
            if (!identical(_fileListTabs[tab.id], snapshot)) continue;
            tab.collectionId = id;
            if (tab.id == _activeTabId && _showingSearchResults) {
              _collectionId = id;
            }
            _fileListTabs[tab.id] = _FileListSnapshot(
              files: const [],
              title: snapshot.title,
              origin: snapshot.origin,
              selection: const {},
              cursor: null,
              collectionId: id,
              search: snapshot.search,
              collectionPageIndex: 0,
            );
          } catch (error) {
            PanelNotifier._log.warn(
              'Could not persist unverified list tab',
              error,
            );
            if (rethrowErrors) rethrow;
          }
        }
        for (final closed in List.of(_closedTabs)) {
          final snapshot = closed.fileList;
          if (snapshot == null || snapshot.collectionId != null) continue;
          try {
            final id = const Uuid().v4();
            final collection = _collectionSnapshot(
              id: id,
              name: snapshot.title,
              files: snapshot.files,
              selection: snapshot.selection,
              search: snapshot.search,
            );
            await _ref
                .read(fileCollectionStoreProvider)
                .save(
                  collection,
                  isCancelled: () =>
                      _isDisposed || !_closedTabs.contains(closed),
                );
            if (_isDisposed) return;
            if (!_closedTabs.contains(closed)) continue;
            closed.tab.collectionId = id;
            closed.fileList = _FileListSnapshot(
              files: const [],
              title: snapshot.title,
              origin: snapshot.origin,
              selection: const {},
              cursor: null,
              collectionId: id,
              search: snapshot.search,
              collectionPageIndex: 0,
            );
          } catch (error) {
            PanelNotifier._log.warn(
              'Could not persist a closed file-list tab',
              error,
            );
            if (rethrowErrors) rethrow;
          }
        }
        final prefs = await SharedPreferences.getInstance();
        final list = _tabs.map((t) => t.toJson()).toList();
        final saved = await prefs.setString(_tabStorageKey, json.encode(list));
        final savedActive = await prefs.setInt(
          '${_tabStorageKey}_active',
          _tabs
              .indexWhere((t) => t.id == _activeTabId)
              .clamp(0, _tabs.length - 1),
        );
        final savedClosed = await prefs.setString(
          _closedTabStorageKey,
          json.encode([
            for (final closed in _closedTabs)
              if (closed.fileList == null ||
                  closed.fileList!.collectionId != null)
                {'tab': closed.tab.toJson(), 'index': closed.index},
          ]),
        );
        if (!saved || !savedActive || !savedClosed) {
          throw StateError('The tab configuration could not be saved.');
        }
      } catch (e) {
        PanelNotifier._log.warn('Tab save failed', e);
        if (rethrowErrors) rethrow;
      }
    });
  }

  Future<void> _restoreSelectedTab({
    PanelFileOrigin? capturedOrigin,
    bool allowAccessRequests = true,
    bool Function()? canContinue,
    bool requireAvailable = false,
  }) async {
    final tab = activeTab;
    final revision = _navigationRevision;
    bool stillSelected() =>
        !_isDisposed &&
        tab != null &&
        _activeTabId == tab.id &&
        (canContinue?.call() ?? true) &&
        (capturedOrigin?.isCurrent ?? true);
    if (!stillSelected()) {
      if (requireAvailable) {
        throw StateError('The tab request is no longer current.');
      }
      return;
    }
    final target = tab!;
    final savedView = target.view;
    _applyTabView(savedView);
    try {
      if (target.collectionId != null) {
        bool currentCollection() =>
            stillSelected() && _navigationRevision == revision;
        await openCollection(
          target.collectionId!,
          canContinue: currentCollection,
        );
        if (!currentCollection() || _collectionId != target.collectionId) {
          if (requireAvailable) {
            throw StateError('The saved collection could not be opened.');
          }
          return;
        }
        if (savedView != null) {
          _applyTabView(savedView);
          _sortFiles();
          _captureTabView();
          _publishPanelChange();
          await _saveTabs();
        }
        return;
      }
      if (target.isCloudSetup && _windowsDesktop) {
        await _showWindowsCloudSetup();
        return;
      }
      final storage = target.storage;
      if (storage == null) {
        if (requireAvailable) {
          throw StateError('The saved tab has no storage account.');
        }
        await refresh();
        return;
      }
      final origin =
          capturedOrigin ??
          (requireAvailable
              ? null
              : resolveStorageReference(storage, target.path));
      if (origin == null ||
          !origin.isCurrent ||
          origin.storageReference != storage) {
        if (requireAvailable) {
          throw StateError('The saved tab\'s original source is unavailable.');
        }
        _pendingTabStorage = storage;
        _files = [];
        _isLoading = false;
        _selection.clear();
        _currentDirectoryOrigin = null;
        _listingGeneration++;
        _verifiedListingGeneration = -1;
        _ref
            .read(errorProvider)
            .addError(
              storage.accountKey == 'legacy-unscoped-tab'
                  ? 'Choose a source for the older saved tab "${target.label}". Its previous format did not identify the account.'
                  : 'Reconnect ${storage.provider} for the saved tab "${target.label}". Its original account is unavailable.',
            );
        _publishPanelChange();
        return;
      }
      _pendingTabStorage = null;
      final requestedPath = target.path;
      final expectedPath = origin.source.isLocal
          ? _normaliseLocalPath(requestedPath)
          : requestedPath;
      await navigateToPath(
        requestedPath,
        origin: origin,
        recordHistory: false,
        bypassTabLock: true,
        allowAccessRequests: allowAccessRequests,
        canContinue: () =>
            stillSelected() &&
            origin.isCurrent &&
            _navigationRevision >= revision &&
            _navigationRevision <= revision + 1,
      );
      if (!stillSelected() || _navigationRevision != revision + 1) {
        if (requireAvailable) {
          throw StateError('The tab request is no longer current.');
        }
        return;
      }
      if (requireAvailable &&
          (!hasVerifiedDirectoryListing ||
              currentPath != expectedPath ||
              _currentDirectoryOrigin?.storageReference != storage ||
              !PanelNotifier._sameFileSource(
                _currentDirectoryOrigin!.source,
                origin.source.withPath(expectedPath),
              ))) {
        throw StateError(
          directoryListingError?.message ??
              'The saved folder could not be opened.',
        );
      }
      _pushHistory(currentPath);
    } catch (error) {
      if (requireAvailable) rethrow;
      if (!_isDisposed) {
        _ref.read(errorProvider).addError('Could not reopen tab: $error');
      }
    }
  }
}
