part of 'transfer_provider.dart';

extension _SavedTransferProgress on TransferNotifier {
  void _reconcileIntegrityProgress() {
    final jobs = _journal.jobs.where(isIntegrityTransferJob).toList();
    final currentIds = jobs.map((job) => job.id).toSet();
    _operations.removeWhere(
      (operation) =>
          _integrityProgressIds.contains(operation.id) ||
          currentIds.contains(operation.id),
    );
    _integrityProgressIds.retainAll(currentIds);
    for (final job in jobs) {
      if (!job.isFinished) _integrityProgressIds.add(job.id);
      if (isJobLive(job.id)) continue;
      if (job.needsReview ||
          job.isFinished && _integrityProgressIds.contains(job.id)) {
        _operations.add(_savedProgress(job));
      }
    }
  }

  Future<void> _refreshBackgroundRecovery() async {
    await ready;
    if (_disposed) return;
    await _importBackgroundRecovery();
    notifyListeners();
  }

  Future<void> _importBackgroundRecovery({bool addProgress = true}) async {
    try {
      final result = await importBackgroundTransferJournals(_journal);
      for (final warning in result.warnings) {
        if (!_journal.warnings.contains(warning)) {
          _journal.warnings.add(warning);
        }
      }
      if (addProgress && !_disposed) {
        for (final job in _journal.jobs.where((job) => job.needsReview)) {
          if (isIntegrityTransferJob(job) || isJobLive(job.id)) continue;
          if (!_operations.any((operation) => operation.id == job.id)) {
            _operations.add(_savedProgress(job));
          }
        }
        _reconcileIntegrityProgress();
      }
    } catch (error) {
      final warning =
          'Background transfer history could not be imported: $error';
      if (!_journal.warnings.contains(warning)) _journal.warnings.add(warning);
      TransferNotifier._log.warn(
        'Background transfer recovery retained its journal',
        error,
      );
    }
  }

  OperationProgress _savedProgress(TransferJobRecord job) {
    if (isIntegrityTransferJob(job)) return _savedIntegrityProgress(job);
    if (isArchiveTransferJob(job)) {
      final header = job.entries.firstOrNull;
      final state = header?.recovery['archivePublication'];
      final bytes = state is Map ? state['packedBytes'] : null;
      final complete = job.status == TransferJobStatus.completed;
      return OperationProgress(
        id: job.id,
        type: OperationType.archive,
        sourcePath: job.sourceLabel,
        targetPath: header?.destination ?? job.targetDirectory,
        fileName: header?.recovery['name'] as String? ?? 'Saved archive',
        totalBytes: bytes is int ? bytes : 0,
        currentBytes: complete && bytes is int ? bytes : 0,
        status: complete ? OperationStatus.completed : OperationStatus.failed,
        errorMessage: complete
            ? null
            : job.displayMessage ?? transferStatusLabel(job.status),
      );
    }
    final files = job.entries
        .map(
          (entry) => FileProgress(
            name: entry.source.name,
            path: entry.source.path!,
            size: entry.source.isFolder ? 0 : entry.source.size ?? 0,
            isComplete: const [
              FileOperationOutcome.copied,
              FileOperationOutcome.moved,
              FileOperationOutcome.directoryCreated,
            ].contains(entry.outcome),
            error:
                const [
                  FileOperationOutcome.failed,
                  FileOperationOutcome.metadataFailed,
                ].contains(entry.outcome)
                ? entry.message
                : null,
            statusLabel: entry.outcome == FileOperationOutcome.needsDecision
                ? 'Waiting for a conflict decision'
                : entry.outcome.name,
          ),
        )
        .toList();
    final complete = job.status == TransferJobStatus.completed;
    final waiting = job.status == TransferJobStatus.waitingForDecision;
    return OperationProgress(
      id: job.id,
      type: job.options.kind == FileOperationKind.move
          ? OperationType.move
          : OperationType.copy,
      sourcePath: job.sourceLabel,
      targetPath: job.targetDirectory,
      fileName: '${files.length} saved items',
      files: files,
      totalBytes: files.fold(0, (sum, file) => sum + file.size),
      currentBytes: files
          .where((file) => file.isComplete)
          .fold(0, (sum, file) => sum + file.size),
      status: complete
          ? OperationStatus.completed
          : waiting
          ? OperationStatus.waitingForDecision
          : OperationStatus.failed,
      errorMessage: complete || waiting
          ? null
          : job.displayMessage ?? transferStatusLabel(job.status),
    );
  }

  OperationProgress _savedIntegrityProgress(TransferJobRecord job) {
    final header = job.entries.firstOrNull;
    final splitting = header?.recovery['integrityKind'] == 'split';
    final entries = splitting ? job.entries.skip(1) : job.entries.take(1);
    final files = entries.map((entry) {
      final rawSize = splitting
          ? entry.recovery['partSize']
          : entry.recovery['totalBytes'];
      return FileProgress(
        name: p.basename(entry.destination),
        path: entry.destination,
        size: rawSize is int ? rawSize : 0,
        isComplete: entry.recovery['confirmed'] is Map,
        statusLabel: entry.phase,
      );
    }).toList();
    final completed = job.isFinished;
    return OperationProgress(
      id: job.id,
      type: OperationType.copy,
      sourcePath: job.sourceLabel,
      targetPath: job.targetDirectory,
      fileName: header?.source.name ?? job.targetDirectory,
      files: files,
      totalBytes: files.fold(0, (sum, file) => sum + file.size),
      currentBytes: files
          .where((file) => file.isComplete)
          .fold(0, (sum, file) => sum + file.size),
      status: completed ? OperationStatus.completed : OperationStatus.failed,
      errorMessage: completed
          ? null
          : job.displayMessage ?? transferStatusLabel(job.status),
    );
  }
}
