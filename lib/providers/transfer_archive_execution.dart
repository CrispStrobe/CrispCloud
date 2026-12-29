part of 'transfer_provider.dart';

extension _ArchiveExecution on TransferNotifier {
  Future<ArchiveOperationHandle<T>> _enqueueArchiveJob<T>({
    required String id,
    required FileOperationPlan plan,
    required Future<T> Function(ArchiveOperationHandle<T>) execute,
    String? recoveryJobId,
    int priority = 0,
    DateTime? notBefore,
    VoidCallback? onPublished,
    Object? Function(T?)? warning,
  }) async {
    await ready;
    if (_disposed) throw StateError('The transfer queue is closed.');
    if (recoveryError != null) throw StateError(recoveryError!);
    if (isJobLive(id)) throw StateError('This archive job is already queued.');
    final operation = OperationProgress(
      id: id,
      type: OperationType.archive,
      sourcePath: plan.source.label,
      targetPath: plan.entries.first.destination,
      fileName: plan.entries.first.recovery!['name'] as String,
    );
    final handle = ArchiveOperationHandle<T>(
      id: id,
      operation: operation,
      control: FileOperationControl(),
    );
    final admitted = Completer<ArchiveOperationHandle<T>>();
    // Keep journal ownership until finalization, while returning the durable
    // handle as soon as queue admission succeeds. The view is only an observer.
    unawaited(
      _journal
          .runExclusiveOperation(id, () async {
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
              if (saved == null ||
                  !saved.ready ||
                  !isArchiveTransferJob(saved) ||
                  saved.source != plan.source.storageReference ||
                  saved.destination != plan.destination.storageReference ||
                  saved.targetDirectory != plan.targetDirectory ||
                  saved.entries.length != plan.entries.length ||
                  saved.entries.first.recovery['archiveKind'] !=
                      plan.entries.first.recovery?['archiveKind']) {
                throw StateError(
                  'This archive recovery does not match the original job.',
                );
              }
              for (var i = 0; i < saved.entries.length; i++) {
                if (saved.entries[i].source.path !=
                        plan.entries[i].source.path ||
                    saved.entries[i].destination !=
                        plan.entries[i].destination) {
                  throw StateError(
                    'Archive recovery must retain the original selection and destination.',
                  );
                }
                plan.entries[i] = FileOperationEntry(
                  saved.entries[i].source,
                  saved.entries[i].destination,
                )..recovery = Map.of(saved.entries[i].recovery);
              }
              job = saved;
              priority = saved.priority;
              await _journal.setStatus(id, TransferJobStatus.queued);
              if (notBefore != null) {
                await _journal.updateQueue(id, scheduledAt: notBefore.toUtc());
              }
            }
            if (_disposed) {
              await _journal.setStatus(id, TransferJobStatus.cancelled);
              throw StateError('The transfer queue is closed.');
            }
            _operations.removeWhere((value) => value.id == id);
            _operations.add(operation);
            _archiveHandles.remove(id)?.dispose();
            _archiveHandles[id] = handle;
            _fileOperationControls[id] = handle.control;
            _controlSubscriptions[id] = handle.control.changes.listen((_) {
              _synchronizeControl(id, handle.control, operation);
              handle.update();
            });
            final done = Completer<void>();
            var published = false;
            T? value;
            Object? failure;
            Object? publicationWarning;
            try {
              _queue.enqueue(
                TransferTask(
                  id: id,
                  operation: operation,
                  providerNames: transferProviderNames(plan),
                  resourceClaims: transferResourceClaims(
                    plan,
                    fixedArchiveOutput:
                        recoveryJobId == null &&
                        plan.entries.first.recovery?['archiveKind'] == 'create',
                  ),
                  notBefore: job.scheduledAt,
                  maxRetries: 0,
                  retainCompletedTask: false,
                  priority: priority,
                  execute: () async {
                    await handle.control.checkpoint();
                    await _journal.setStatus(id, TransferJobStatus.running);
                    value = await execute(handle);
                    published = true;
                    publicationWarning = warning?.call(value);
                    operation.completePublished();
                  },
                  onDone: (error) async {
                    try {
                      if (published) {
                        // Publication is authoritative even when Stop or an observer
                        // fails after the exclusive install has already succeeded.
                        operation.completePublished();
                        for (final entry in plan.entries) {
                          entry.outcome = FileOperationOutcome.copied;
                        }
                        await _journal.saveEntries(id, plan.entries);
                        await _journal.setStatus(
                          id,
                          TransferJobStatus.completed,
                          message: publicationWarning == null
                              ? null
                              : '$publicationWarning',
                        );
                      } else {
                        final cancelled =
                            handle.control.isCancelled ||
                            operation.isCancelled ||
                            error is TransferCancelled ||
                            error is FileOperationCancelled;
                        failure = cancelled
                            ? const FileOperationCancelled()
                            : error ??
                                  StateError('Archive work did not complete.');
                        if (cancelled) {
                          operation.cancel();
                        } else {
                          operation.fail('$failure');
                        }
                        await _journal.setStatus(
                          id,
                          cancelled
                              ? TransferJobStatus.cancelled
                              : TransferJobStatus.failed,
                          message: cancelled
                              ? 'Stopped. Review the saved archive job before restarting.'
                              : '$failure',
                        );
                      }
                    } catch (error) {
                      recoveryError =
                          'Could not save archive completion: $error';
                      if (published) {
                        publicationWarning ??= error;
                      } else {
                        failure ??= error;
                        if (!operation.isCancelled) operation.fail('$failure');
                      }
                    } finally {
                      if (published) {
                        try {
                          onPublished?.call();
                        } catch (error) {
                          publicationWarning ??= error;
                          TransferNotifier._log.warn(
                            'Archive completion observer failed',
                            error,
                          );
                        }
                        if (!_disposed) {
                          unawaited(refreshExistingPanels());
                        }
                      }
                      if (published || _disposed) {
                        try {
                          await _archiveWorkspaces.remove(id)?.close();
                        } catch (error) {
                          publicationWarning ??= error;
                        }
                      }
                      await _controlSubscriptions.remove(id)?.cancel();
                      _fileOperationControls.remove(id);
                      operation.currentFilePath = null;
                      operation.phaseLabel = null;
                      if (published && publicationWarning != null) {
                        operation.errorMessage = '$publicationWarning';
                      }
                      handle.settle(
                        result: value,
                        error: failure,
                        publicationWarning: publicationWarning,
                      );
                      notifyListeners();
                      if (!done.isCompleted) done.complete();
                    }
                  },
                ),
              );
              admitted.complete(handle);
              notifyListeners();
              await done.future;
            } catch (error) {
              await _controlSubscriptions.remove(id)?.cancel();
              _fileOperationControls.remove(id);
              operation.fail('$error');
              rethrow;
            }
          })
          .then<void>(
            (_) {
              notifyListeners();
            },
            onError: (Object error, StackTrace stack) {
              handle.settle(error: error);
              if (!admitted.isCompleted) admitted.completeError(error, stack);
              notifyListeners();
            },
          ),
    );
    return admitted.future;
  }
}
