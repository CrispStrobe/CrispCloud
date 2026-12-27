part of 'panel_provider.dart';

typedef _FolderSizeKey = ({
  String storage,
  bool local,
  Object endpoint,
  _FolderSizeGrant? grant,
  String path,
  String? uuid,
  DateTime? modified,
});

class _FolderSizeGrant {
  const _FolderSizeGrant(this.token);
  final Object token;

  @override
  bool operator ==(Object other) =>
      other is _FolderSizeGrant && identical(token, other.token);

  @override
  int get hashCode => identityHashCode(token);
}

final _folderSizeEndpoint = Expando<Object>();
final _folderSizeScansProvider = Provider<_FolderSizeScans>(
  (_) => _FolderSizeScans(),
);

class _FolderSizeScans {
  final _running = <_FolderSizeKey, _SharedFolderSizeScan>{};
  final _completed = <_FolderSizeKey, (FolderSizeMeasurement, Duration)>{};
  final _age = Stopwatch()..start();
  static const _cacheLifetime = Duration(seconds: 15);
  static const _cacheCapacity = 256;

  bool get hasCachedMeasurements => _completed.isNotEmpty;

  FolderSizeMeasurement? lookup(_FolderSizeKey key) {
    final entry = _completed.remove(key);
    if (entry == null || _age.elapsed >= entry.$2) return null;
    _completed[key] = entry;
    return entry.$1;
  }

  void invalidate(String storage, [String? path]) {
    if (_completed.isEmpty && _running.isEmpty) return;
    bool matches(_FolderSizeKey key) {
      if (key.storage != storage) return false;
      if (path == null) return true;
      final context = key.local ? p.context : p.posix;
      final changed = context.normalize(path);
      return context.equals(key.path, changed) ||
          context.isWithin(key.path, changed) ||
          context.isWithin(changed, key.path);
    }

    _invalidate(matches);
  }

  void invalidateEndpoint(Object? endpoint) {
    if (endpoint != null) {
      _invalidate((key) => identical(key.endpoint, endpoint));
    }
  }

  void _invalidate(bool Function(_FolderSizeKey) matches) {
    _completed.removeWhere((key, _) => matches(key));
    for (final key in _running.keys.where(matches).toList()) {
      final scan = _running.remove(key)!;
      scan.invalidated = true;
    }
  }

  Future<FolderSizeMeasurement> run(
    _FolderSizeRequest request,
    Future<StorageScanSummary> Function(
      bool Function(),
      void Function(StorageScanProgress),
    )
    scan, {
    required void Function(StorageScanProgress) onProgress,
  }) async {
    final key = request.key;
    final cached = lookup(key);
    if (cached != null) return cached;
    var shared = _running[key];
    if (shared == null || !shared.isCurrent()) {
      final next = _SharedFolderSizeScan()..listeners[request] = onProgress;
      _running[key] = next;
      next.result.complete(_scan(key, next, scan));
      shared = next;
    } else {
      shared.listeners[request] = onProgress;
      if (shared.progress case final progress?) onProgress(progress);
    }
    try {
      return await shared.result.future;
    } finally {
      shared.listeners.remove(request);
    }
  }

  Future<FolderSizeMeasurement> _scan(
    _FolderSizeKey key,
    _SharedFolderSizeScan shared,
    Future<StorageScanSummary> Function(
      bool Function(),
      void Function(StorageScanProgress),
    )
    scan,
  ) async {
    try {
      final result = await scan(shared.isCurrent, shared.publish);
      final phase = result.cancelled || !shared.isCurrent()
          ? FolderSizePhase.cancelled
          : result.isComplete
          ? FolderSizePhase.complete
          : result.issues.any(
              (issue) => issue.code == StorageScanIssueCode.rootUnavailable,
            )
          ? FolderSizePhase.failed
          : FolderSizePhase.partial;
      final measurement = FolderSizeMeasurement(
        phase: phase,
        bytes: result.bytes,
        files: result.fileCount,
        folders: result.folderCount,
        unknownSizes: result.unknownSizeCount,
        skippedLinks: result.skippedLinkCount,
        issueCount: result.issues.length + result.suppressedIssueCount,
        limited: result.limited,
        sourceChanged: result.sourceChanged,
      );
      if (phase == FolderSizePhase.complete) {
        _completed[key] = (measurement, _age.elapsed + _cacheLifetime);
        if (_completed.length > _cacheCapacity) {
          _completed.remove(_completed.keys.first);
        }
      }
      return measurement;
    } finally {
      if (identical(_running[key], shared)) _running.remove(key);
    }
  }
}

class _SharedFolderSizeScan {
  final listeners = <_FolderSizeRequest, void Function(StorageScanProgress)>{};
  StorageScanProgress? progress;
  final result = Completer<FolderSizeMeasurement>();
  bool invalidated = false;

  bool isCurrent() =>
      !invalidated &&
      listeners.keys.any(
        (request) => !request.cancelled && request.isCurrent(),
      );

  void publish(StorageScanProgress update) {
    progress = update;
    for (final listener in listeners.values.toList()) {
      listener(update);
    }
  }
}

class _FolderSizeRequest {
  _FolderSizeRequest(this.folder, this.origin, this.key, this.isCurrent);
  final FileItem folder;
  final PanelFileOrigin origin;
  final _FolderSizeKey key;
  final bool Function() isCurrent;
  final completed = Completer<FolderSizeMeasurement?>();
  bool cancelled = false;
  bool published = false;
}

extension _FolderSizeQueue on PanelNotifier {
  void _pumpFolderSizeQueue() {
    while (!_isDisposed &&
        _folderSizeQueue.isNotEmpty &&
        _activeFolderSizeRequests.length <
            PanelNotifier.maxConcurrentFolderSizeScans) {
      final request = _folderSizeQueue.removeFirst();
      if (!request.isCurrent() || request.cancelled) {
        _folderSizes[request.folder] =
            (_folderSizes[request.folder] ??
                    const FolderSizeMeasurement(phase: FolderSizePhase.queued))
                .withPhase(FolderSizePhase.cancelled);
        request.completed.complete(null);
        continue;
      }
      _activeFolderSizeRequests.add(request);
      _folderSizes[request.folder] = const FolderSizeMeasurement(
        phase: FolderSizePhase.scanning,
      );
      unawaited(_runFolderSizeScan(request));
    }
  }

  Future<void> _runFolderSizeScan(_FolderSizeRequest request) async {
    FolderSizeMeasurement? measurement;
    Future<void>? publication;
    StorageScanProgress? lastProgress;
    try {
      final origin = request.origin;
      final localSource = origin.source is LocalPanelSource;
      final local = _localFileService;
      final result = await _ref
          .read(_folderSizeScansProvider)
          .run(
            request,
            (isCurrent, onProgress) => const StorageScanService().scanSummary(
              storageScanBackend(
                source: localSource
                    ? LocalPanelSource(request.key.path)
                    : origin.source,
                local: local,
                isCurrent: isCurrent,
              ),
              request.key.path,
              maxEntries: localSource && !kIsWeb
                  ? null
                  : PanelNotifier.maxInlineFolderSizeEntries,
              maxDepth: 128,
              maxIssues: 20,
              isCancelled: () => !isCurrent(),
              onProgress: onProgress,
            ),
            onProgress: (progress) {
              if (!request.isCurrent() || request.cancelled) return;
              final previous = lastProgress;
              if (previous != null &&
                  previous.bytes == progress.bytes &&
                  previous.files == progress.files &&
                  previous.folders == progress.folders) {
                return;
              }
              // Keep the initial scanning transition and every changed total. The
              // inline row does not display the scanner's changing directory path.
              lastProgress = progress;
              _folderSizes[request.folder] = FolderSizeMeasurement(
                phase: FolderSizePhase.scanning,
                bytes: progress.bytes,
                files: progress.files,
                folders: progress.folders,
              );
              _publishPanelChange();
            },
          );
      if (request.isCurrent()) {
        measurement = request.cancelled
            ? (_folderSizes[request.folder] ?? result).withPhase(
                FolderSizePhase.cancelled,
              )
            : result;
        _folderSizes[request.folder] = measurement;
        if (measurement.phase == FolderSizePhase.complete) {
          _pendingFolderSizes[request] = measurement.bytes;
          publication = _scheduleFolderSizePublish();
        } else {
          _publishPanelChange();
        }
      }
    } catch (error) {
      PanelNotifier._log.warn('Folder size scan failed', error);
      if (request.isCurrent()) {
        measurement = const FolderSizeMeasurement(
          phase: FolderSizePhase.failed,
        );
        _folderSizes[request.folder] = measurement;
        _publishPanelChange();
      }
    } finally {
      _activeFolderSizeRequests.remove(request);
      _pumpFolderSizeQueue();
      if (publication != null) {
        try {
          await publication;
        } catch (error) {
          PanelNotifier._log.warn('Folder size publication failed', error);
        }
        if (!request.published) {
          measurement = request.cancelled
              ? measurement?.withPhase(FolderSizePhase.cancelled)
              : null;
        }
      }
      if (measurement == null) {
        _folderSizes[request.folder] =
            (_folderSizes[request.folder] ??
                    const FolderSizeMeasurement(
                      phase: FolderSizePhase.scanning,
                    ))
                .withPhase(FolderSizePhase.cancelled);
      }
      if (!request.completed.isCompleted) {
        request.completed.complete(measurement);
      }
    }
  }

  Future<void> _scheduleFolderSizePublish() {
    if (_folderSizePublication case final pending?) return pending.future;
    final publication = Completer<void>();
    _folderSizePublication = publication;
    final delay = _activeFolderSizeRequests.length > 1
        ? const Duration(milliseconds: 12)
        : Duration.zero;
    _folderSizePublishTimer = Timer(delay, () {
      _folderSizePublication = null;
      _folderSizePublishTimer = null;
      final sizes = Map<FileItem, int>.identity();
      for (final entry in _pendingFolderSizes.entries) {
        final request = entry.key;
        if (!request.cancelled && request.isCurrent()) {
          sizes[request.folder] = entry.value;
          request.published = true;
        }
      }
      _pendingFolderSizes.clear();
      try {
        _publishFolderSizes(sizes);
        publication.complete();
      } catch (error, stack) {
        publication.completeError(error, stack);
      }
    });
    return publication.future;
  }

  void _publishFolderSizes(Map<FileItem, int> sizes) {
    final files = _files;
    if (_isDisposed || files == null || sizes.isEmpty) return;
    if (sizes.length == 1) {
      final entry = sizes.entries.single;
      final index = PanelNotifier._indexOfIdentical(files, entry.key);
      if (index < 0) return;
      _replaceFolderSize(files, index, entry.value);
    } else {
      var changed = false;
      for (var index = 0; index < files.length; index++) {
        final size = sizes[files[index]];
        if (size == null) continue;
        _replaceFolderSize(files, index, size);
        changed = true;
      }
      if (!changed) return;
    }
    final spec = _fileSortSpec();
    final primary = spec.primaryColumn == null
        ? spec.sortBy
        : spec.primaryColumn!.builtInSort;
    final secondary = spec.secondaryColumn == null
        ? spec.secondarySortBy
        : spec.secondaryColumn!.builtInSort;
    if (primary == SortBy.size ||
        (spec.sortFoldersLikeFiles && secondary == SortBy.size)) {
      _sortUserFiles(preserveCursor: true);
    }
    _publishPanelChange();
  }

  void _replaceFolderSize(List<FileItem> files, int index, int size) {
    final item = files[index];
    final replacement = item.copyWith(calculatedSize: size);
    _folderSizes[replacement] = _folderSizes[item];
    _fileOrigins[replacement] = _fileOrigins[item];
    _collectionEntries[replacement] = _collectionEntries[item];
    files[index] = replacement;
    _updateProjectionSnapshot(item, replacement);
    _selection.replaceSnapshot(item, replacement);
    if (identical(_lastSelected, item)) _lastSelected = replacement;
    if (identical(_itemToScrollTo, item)) _itemToScrollTo = replacement;
  }
}
