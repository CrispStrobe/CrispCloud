part of 'transfer_provider.dart';

extension _FileExecution on TransferNotifier {
  Future<void> _runAdmittedFileOperation(
    String id,
    FileOperationPlan plan, {
    required FileOperationControl control,
    FileConflictResolver? resolveConflict,
    DetailedFileConflictResolver? resolveDetailedConflict,
    void Function(FileOperationEntry, int, int?)? onProgress,
    void Function(FileOperationEntry)? onEntryComplete,
    VoidCallback? onQueued,
    ValueChanged<OperationProgress>? onAdmitted,
    String? recoveryJobId,
    int priority = 0,
    DateTime? notBefore,
  }) async {
    if (!plan.source.isCurrent || !plan.destination.isCurrent) {
      throw StateError('The storage account changed. Reopen the operation.');
    }
    TransferJobRecord job;
    if (recoveryJobId == null) {
      job = await _journal.create(
        id,
        plan,
        priority: priority,
        scheduledAt: notBefore?.toUtc(),
      );
    } else {
      final saved = _journal.job(id);
      if (saved != null && isArchiveTransferJob(saved)) {
        throw StateError('Use archive recovery for this operation.');
      }
      if (saved != null && isIntegrityTransferJob(saved)) {
        throw StateError('Use Split/combine recovery for this operation.');
      }
      if (saved == null ||
          !saved.ready ||
          saved.entries.length != plan.entries.length ||
          saved.source != plan.source.storageReference ||
          saved.destination != plan.destination.storageReference) {
        throw StateError('The recovery plan does not belong to this transfer.');
      }
      job = saved;
      for (var i = 0; i < saved.entries.length; i++) {
        if (saved.entries[i].source.path != plan.entries[i].source.path) {
          throw StateError('Recovery must retain the original source entries.');
        }
      }
      if (saved.protectedDestinationPaths.any(
        (path) => !plan.protectedDestinationPaths.contains(path),
      )) {
        throw StateError('Recovery must retain protected selected sources.');
      }
      await _journal.saveReviewedOptions(id, plan.options);
      await _journal.saveEntries(id, plan.entries);
      if (notBefore != null) {
        await _journal.updateQueue(id, scheduledAt: notBefore.toUtc());
      }
      await _journal.setStatus(id, TransferJobStatus.queued);
      priority = saved.priority;
    }
    if (_disposed) {
      await _journal.setStatus(
        id,
        TransferJobStatus.cancelled,
        message: 'Cancelled before queue admission. The saved plan can be reviewed later.',
      );
      throw StateError('The transfer queue is closed.');
    }
    _operations.removeWhere((operation) => operation.id == id);
    // A lost response can be reconciled entirely by read-only verification.
    if (!plan.canExecute) {
      await _journal.setStatus(
        id,
        TransferJobStatus.completed,
        message: 'All remaining items reconciled or explicitly excluded.',
      );
      _operations.add(_savedProgress(job));
      for (final entry in plan.entries) {
        onEntryComplete?.call(entry);
      }
      notifyListeners();
      return;
    }
    final metadataOnly = plan.entries
        .where(
          (entry) =>
              entry.existing == null && plan.canMoveEntryIntoDirectory(entry),
        )
        .toSet();
    final rows = {
      for (final entry in plan.entries)
        entry: FileProgress(
          name: entry.source.name,
          path: entry.source.path!,
          size: entry.source.isFolder || metadataOnly.contains(entry)
              ? 0
              : entry.source.size ?? 0,
          isMetadataMove: metadataOnly.contains(entry),
          isComplete: entry.completed,
          statusLabel: entry.outcome == FileOperationOutcome.pending
              ? null
              : entry.outcome.name,
        ),
    };
    final excludedFromTotal = plan.entries
        .where(
          (entry) =>
              entry.outcome == FileOperationOutcome.skipped ||
              entry.outcome == FileOperationOutcome.filtered,
        )
        .toSet();
    final operation = OperationProgress(
      id: id,
      type: plan.options.kind == FileOperationKind.move
          ? OperationType.move
          : OperationType.copy,
      sourcePath: plan.source.label,
      targetPath: plan.targetDirectory,
      fileName: metadataOnly.any((entry) => entry.source.isFolder)
          ? '${plan.entries.length} items'
          : '${plan.fileCount} files',
      totalBytes: rows.entries
          .where((row) => !excludedFromTotal.contains(row.key))
          .fold(0, (sum, row) => sum + row.value.size),
      files: rows.values.toList(),
    );
    final done = Completer<void>();
    final audit = _ref.read(auditServiceProvider);
    _operations.add(operation);
    _fileOperationControls[operation.id] = control;
    _unknownFileSizes[id] = plan.entries
        .where(
          (entry) =>
              !entry.source.isFolder &&
              entry.source.size == null &&
              !metadataOnly.contains(entry) &&
              !excludedFromTotal.contains(entry),
        )
        .toSet();
    _controlSubscriptions[id] = control.changes.listen(
      (_) => _synchronizeControl(id, control, operation),
    );
    if (control.isPaused) operation.pause();
    if (control.isCancelled) operation.cancel();
    notifyListeners();
    var completedBytes = rows.values
        .where((row) => row.isComplete)
        .fold(0, (sum, row) => sum + row.size);
    operation.currentBytes = completedBytes;
    final counted = plan.entries.where((entry) => entry.completed).toSet();
    final transferSizes = {
      for (final entry in plan.entries) entry: rows[entry]!.size,
    };
    final progressBytes = <FileOperationEntry, int>{};
    void reportActivity(FileOperationEntry entry, String phase) {
      operation.currentFilePath = entry.source.path;
      operation.phaseLabel = phase;
      if (plan.options.kind != FileOperationKind.copy ||
          entry.source.isFolder) {
        return;
      }
      operation.activeFiles[rows[entry]!] = (
        phase: phase,
        bytes: progressBytes[entry],
        total: _unknownFileSizes[id]?.contains(entry) == true
            ? null
            : transferSizes[entry],
      );
    }

    final interactive =
        resolveConflict != null || resolveDetailedConflict != null;
    final interactiveFiles =
        interactive &&
        recoveryJobId == null &&
        plan.options.fileConflict == FileConflictPolicy.ask &&
        plan.hasFixedFileTargets;
    var needsDirectory = interactiveFiles && job.canRecover;
    // A native drop cannot be reopened from history. Keep its original
    // file claims and reserve each alternate name before using it instead.
    final reserveAlternates =
        interactiveFiles &&
        !plan.source.canRecover &&
        plan.source.supportsConcurrentReads &&
        plan.source.identity != plan.destination.identity;

    bool reserveAlternate(String path) {
      if (_disposed || control.isCancelled) {
        throw const FileOperationCancelled();
      }
      return _queue.tryReserveNewPath(
        id,
        transferOutputClaim(plan.destination, path),
      );
    }

    // A user could choose a different name. Secure the whole directory before
    // opening that dialog, or leave the job in history for a later decision.
    void reserveForDecision() {
      if (!needsDirectory) return;
      if (!_queue.tryExpandClaims(id, transferResourceClaims(plan))) {
        throw const FileOperationNeedsDecision();
      }
      needsDirectory = false;
    }

    var started = false;
    try {
      _queue.enqueue(
        TransferTask(
          id: id,
          operation: operation,
          providerNames: transferProviderNames(plan),
          resourceClaims: transferResourceClaims(
            plan,
            allowExactAskTargets:
                !interactive || needsDirectory || reserveAlternates,
          ),
          notBefore: job.scheduledAt,
          maxRetries: 0,
          priority: priority,
          execute: () async {
            started = true;
            // The service records failures. Do not return them to the queue's
            // transient-network retry loop after partial destructive work.
            try {
              await JournaledTransferRunner(_journal).execute(
                id,
                plan,
                control: control,
                resolveConflict: resolveConflict == null
                    ? null
                    : (entry, existing) {
                        reserveForDecision();
                        return resolveConflict(entry, existing);
                      },
                resolveDetailedConflict: resolveDetailedConflict == null
                    ? null
                    : (entry, existing) {
                        reserveForDecision();
                        return resolveDetailedConflict(entry, existing);
                      },
                tryReserveAlternate: reserveAlternates
                    ? reserveAlternate
                    : null,
                tryBorrowCopySlot: () => _queue.tryBorrowSlot(id),
                watchCopySlots: (wake) => _queue.watchBorrowSlot(id, wake),
                onPhase: (entry, phase) {
                  reportActivity(entry, _transferPhaseLabel(phase));
                  notifyListeners();
                },
                onProgress: (entry, bytes, total) {
                  progressBytes[entry] = bytes;
                  if (total != null) _unknownFileSizes[id]?.remove(entry);
                  if (total != null && total != transferSizes[entry]) {
                    operation.totalBytes += total - transferSizes[entry]!;
                    transferSizes[entry] = total;
                  }
                  reportActivity(entry, 'Copying');
                  operation.updateProgress(
                    completedBytes +
                        progressBytes.values.fold(0, (a, b) => a + b),
                  );
                  onProgress?.call(entry, bytes, total);
                  notifyListeners();
                },
                onEntryComplete: (entry) {
                  final row = rows[entry]!;
                  if (operation.activeFiles.remove(row) != null &&
                      operation.currentFilePath == row.path) {
                    final next = operation.activeFiles.entries.firstOrNull;
                    operation.currentFilePath = next?.key.path;
                    operation.phaseLabel = next?.value.phase;
                  }
                  row.isComplete = entry.completed;
                  row.error = entry.failed ? entry.message : null;
                  row.errorCause = entry.failed ? entry.errorCause : null;
                  row.statusLabel =
                      entry.outcome == FileOperationOutcome.needsDecision
                      ? 'Waiting for a conflict decision'
                      : entry.outcome.name;
                  if ((entry.outcome == FileOperationOutcome.skipped ||
                          entry.outcome == FileOperationOutcome.filtered) &&
                      excludedFromTotal.add(entry)) {
                    operation.totalBytes -= transferSizes[entry]!;
                    _unknownFileSizes[id]?.remove(entry);
                  }
                  final actual = progressBytes.remove(entry);
                  if (entry.completed &&
                      actual != null &&
                      _unknownFileSizes[id]?.remove(entry) == true) {
                    operation.totalBytes += actual - transferSizes[entry]!;
                    transferSizes[entry] = actual;
                  }
                  if (entry.completed && counted.add(entry)) {
                    completedBytes += transferSizes[entry]!;
                  }
                  operation.currentBytes =
                      completedBytes +
                      progressBytes.values.fold(0, (a, b) => a + b);
                  onEntryComplete?.call(entry);
                  notifyListeners();
                },
              );
              final saved = _journal.job(id);
              final waiting = plan.entries.any(
                (entry) => entry.outcome == FileOperationOutcome.needsDecision,
              );
              if (control.isCancelled) {
                operation.cancel();
              } else if (waiting) {
                // A background conflict stops the service with remaining rows
                // still pending. Never report that partially executed plan as
                // complete, or invite a retry of the already completed rows.
                for (final entry in plan.entries.where(
                  (entry) => entry.outcome == FileOperationOutcome.pending,
                )) {
                  rows[entry]!.statusLabel =
                      'Not started (awaiting conflict decision)';
                }
                operation.waitForDecision();
              } else if (saved?.status == TransferJobStatus.failed) {
                final failed = operation.failedFiles;
                final total = operation.totalFiles;
                if (failed > 0 && failed < total && !plan.options.stopOnError) {
                  operation.fail(
                    '$failed of $total files failed',
                    code: TransferErrorCode.someFilesFailed,
                    arguments: {'failed': failed, 'total': total},
                  );
                } else {
                  operation.fail(
                    saved!.displayMessage ?? 'The transfer failed.',
                  );
                }
              } else {
                operation.status = OperationStatus.completed;
                operation.totalBytes = completedBytes;
                operation.currentBytes = completedBytes;
              }
              operation.currentFilePath = null;
              operation.phaseLabel = null;
              // Audit failures must not turn a verified transfer into a retry.
              try {
                for (final entry in plan.entries) {
                  if (entry.completed) {
                    await audit.logSuccess(
                      operation: entry.outcome == FileOperationOutcome.moved
                          ? AuditOperation.move
                          : AuditOperation.copy,
                      sourcePath: entry.source.path!,
                      targetPath: entry.destination,
                      provider: plan.destination.label,
                      sizeBytes: entry.source.size,
                    );
                  } else if (entry.failed) {
                    await audit.logError(
                      operation: plan.options.kind == FileOperationKind.move
                          ? AuditOperation.move
                          : AuditOperation.copy,
                      sourcePath: entry.source.path!,
                      targetPath: entry.destination,
                      provider: plan.destination.label,
                      error: entry.message ?? 'Operation failed',
                    );
                  }
                }
              } catch (error) {
                TransferNotifier._log.warn(
                  'Transfer audit could not be saved',
                  error,
                );
              }
            } catch (error) {
              operation.fail(error.toString());
              operation.activeFiles.clear();
              operation.currentFilePath = null;
              operation.phaseLabel = null;
            }
          },
          onDone: (error) async {
            try {
              if (!started || operation.isCancelled || control.isCancelled) {
                control.cancel();
                for (final entry in plan.entries.where(
                  (entry) => entry.outcome == FileOperationOutcome.pending,
                )) {
                  entry.outcome = FileOperationOutcome.cancelled;
                  entry.message = 'Cancelled before starting.';
                  rows[entry]!.statusLabel = 'cancelled';
                  onEntryComplete?.call(entry);
                }
                await _journal.saveEntries(id, plan.entries);
                await _journal.setStatus(
                  id,
                  TransferJobStatus.cancelled,
                  message: 'Cancelled. Review the saved transfer to retry unfinished items.',
                );
              }
              if (error != null && error is! TransferCancelled) {
                operation.fail(error.toString());
              }
            } catch (error) {
              recoveryError = 'Could not save transfer completion: $error';
              operation.fail(recoveryError!);
            } finally {
              operation.currentFilePath = null;
              operation.phaseLabel = null;
              operation.activeFiles.clear();
              _unknownFileSizes.remove(id);
              await _controlSubscriptions.remove(id)?.cancel();
              _fileOperationControls.remove(id);
              notifyListeners();
              if (!done.isCompleted) done.complete();
            }
          },
        ),
      );
    } catch (error) {
      _unknownFileSizes.remove(id);
      await _controlSubscriptions.remove(id)?.cancel();
      _fileOperationControls.remove(id);
      operation.fail(error.toString());
      await _journal.setStatus(id, TransferJobStatus.failed, message: '$error');
      rethrow;
    }
    if (control.isPaused) {
      unawaited(_saveLiveStatus(id, TransferJobStatus.paused));
    }
    try {
      onQueued?.call();
      onAdmitted?.call(operation);
    } catch (error) {
      // A dismissed UI observer cannot release job ownership while I/O runs.
      TransferNotifier._log.warn('Transfer queue observer failed', error);
    }
    await done.future;
  }

  String _transferPhaseLabel(String phase) => switch (phase) {
    'creatingParent' || 'writing' => 'Preparing transfer',
    'staging' || 'uploading' => 'Copying',
    'movingIntoDirectory' => 'Moving',
    'allocating' => 'Reserving disk space',
    'backingUp' ||
    'backedUp' ||
    'renamingExisting' => 'Saving existing destination',
    'committing' => 'Publishing copy',
    'committed' ||
    'verified' ||
    'finishingCopy' ||
    'complete' => 'Finishing transfer',
    'metadata' || 'directoryMetadata' => 'Preserving metadata',
    'deletingSource' || 'deletingSourceDirectory' => 'Removing source',
    'needsDecision' => 'Waiting for a conflict decision',
    'cancelled' => 'Cancelling',
    'failed' => 'Failed',
    'metadataFailed' => 'Could not preserve metadata',
    _ => 'Running',
  };
}
