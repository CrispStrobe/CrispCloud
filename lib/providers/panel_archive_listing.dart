part of 'panel_provider.dart';

extension _ArchiveListing on PanelNotifier {
  bool _isCurrentArchiveRow(FileItem file) =>
      _archiveFrames.isNotEmpty &&
      _archiveFrames.last.session.isCurrent &&
      (_files?.any((row) => identical(row, file)) ?? false);

  Future<void> _enterNestedArchive(FileItem file) async {
    if (!_isCurrentArchiveRow(file) ||
        file.isFolder ||
        file.path == null ||
        !ArchiveService.isArchive(file.name)) {
      return;
    }
    if (_archiveFrames.length >= kArchiveNestingLimit) {
      _ref
          .read(errorProvider)
          .addError('Archive nesting is limited to 8 levels.');
      return;
    }
    final parent = _archiveFrames.last;
    final generation = ++_listingGeneration;
    _isLoading = true;
    _publishPanelChange();
    ArchiveBrowserSession? opened;
    try {
      opened = await ArchiveBrowserSession.open(
        parent.session.backend,
        file.copyWith(path: '/${file.path}'),
        maxInputBytes: kArchiveReadLimit,
        isCancelled: () => _isDisposed || generation != _listingGeneration,
      );
      if (_isDisposed ||
          generation != _listingGeneration ||
          !identical(_archiveFrames.lastOrNull, parent) ||
          !parent.session.isCurrent) {
        return;
      }
      final source = const PanelSourceService().enterArchive(
        file.path!,
        parent.source,
      );
      _archiveFrames.add(
        _ArchivePanelFrame(opened, source, returnCursor: file.path),
      );
      opened = null;
      _archiveSource = source;
      await _loadArchiveFiles();
    } catch (error) {
      if (_isDisposed || generation != _listingGeneration) return;
      _isLoading = false;
      _ref.read(errorProvider).addError('Cannot open nested archive: $error');
      _publishPanelChange();
    } finally {
      await opened?.close();
    }
  }

  Future<void> _navigateArchive(String innerPath) async {
    if (_archiveFrames.isEmpty) return;
    final frame = _archiveFrames.last;
    final directory = frame.session.index.directoryPath(innerPath);
    frame.source = frame.source.withPath(
      directory.isEmpty ? '' : '$directory/',
    );
    _archiveSource = frame.source;
    await _loadArchiveFiles();
  }

  Future<void> _loadArchiveFiles({String? cursorPath}) async {
    ++_listingGeneration;
    if (_archiveFrames.isEmpty) return;
    try {
      captureArchiveOrigin();
      final frame = _archiveFrames.last;
      // Navigation belongs to the pane, not the archive member namespace.
      // Keep a parent row even at the archive root (including empty archives)
      // so Enter/double-click can leave this frame just like Backspace does.
      _files = [
        FileItem(name: '..', path: '..', isFolder: true),
        ...frame.session.list(frame.source.innerPath),
      ];
      _selection.clear();
      _lastSelected = null;
      _itemToScrollTo = null;
      _cursorIndex = 0;
      _sortFiles();
      if (cursorPath != null) {
        final index =
            displayedFiles?.indexWhere((row) => row.path == cursorPath) ?? -1;
        if (index >= 0) {
          _cursorIndex = index;
          _itemToScrollTo = displayedFiles![index];
        }
      }
    } catch (error) {
      _files = [];
      _ref.read(errorProvider).addError('Failed to read archive: $error');
    }
    _isLoading = false;
    if (!_isDisposed) _publishPanelChange();
  }

  /// Refresh the physical snapshot and reopen the same nested route, so edits
  /// committed from the workspace are visible instead of relisting stale bytes.
  Future<void> _reloadArchiveFiles() async {
    if (_archiveFrames.isEmpty) return;
    final oldFrames = List<_ArchivePanelFrame>.of(_archiveFrames);
    final origin = _archiveOrigin!;
    final cursorPath = cursorItem?.path;
    final generation = ++_listingGeneration;
    final fresh = <_ArchivePanelFrame>[];
    _isLoading = true;
    _publishPanelChange();
    try {
      if (!origin.isCurrent) {
        throw StateError('The archive source account changed.');
      }
      var backend = oldFrames.first.session.source;
      for (var i = 0; i < oldFrames.length; i++) {
        final previous = oldFrames[i];
        final file = await backend.stat(previous.session.file.path!);
        if (file == null) throw StateError('The archive was removed.');
        final session = await ArchiveBrowserSession.open(
          backend,
          file,
          maxInputBytes: i == 0 ? kArchiveBrowseInputLimit : kArchiveReadLimit,
          isCancelled: () => _isDisposed || generation != _listingGeneration,
        );
        fresh.add(
          _ArchivePanelFrame(
            session,
            previous.source,
            returnCursor: previous.returnCursor,
          ),
        );
        session.index.directoryPath(previous.source.innerPath);
        backend = session.backend;
      }
      if (_isDisposed ||
          generation != _listingGeneration ||
          !origin.isCurrent) {
        return;
      }
      _clearArchiveState();
      _archiveFrames.addAll(fresh);
      fresh.clear();
      _archiveOrigin = origin;
      _archiveSource = _archiveFrames.last.source;
      await _loadArchiveFiles(cursorPath: cursorPath);
    } catch (error) {
      if (_isDisposed || generation != _listingGeneration) return;
      _files = [];
      _selection.clear();
      _isLoading = false;
      _ref
          .read(errorProvider)
          .addError(
            'Failed to reload archive: $error',
            code: error is ArchivePasswordRequiredException
                ? PanelErrorCode.archivePassword
                : PanelErrorCode.archiveRead,
            arguments: {'error': error},
          );
      _publishPanelChange();
    } finally {
      for (final frame in fresh.reversed) {
        await frame.session.close();
      }
    }
  }
}
