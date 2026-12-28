import 'package:crisp_storage/crisp_storage.dart' show TransferCancelled;
// lib/providers/transfer_provider.dart
//
// Reviewed file and archive jobs share dispatch, progress and recovery.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/file_item.dart';
import '../models/archive_endpoint.dart';
import '../models/archive_job.dart';
import '../models/archive_operation.dart';
import '../models/operation_progress.dart';
import '../models/transfer_job.dart';
import '../models/transfer_queue_summary.dart';
import '../models/panel_side.dart';
import '../services/audit_service.dart';
import '../services/archive_creation_service.dart';
import '../services/archive_creation_batch.dart';
import '../services/archive_zip_recovery_workflow.dart';
import '../services/archive_zip_recovery_service.dart';
import '../services/archive_png_carving_service.dart';
import '../services/archive_png_carving_workflow.dart';
import '../services/archive_job_recovery_service.dart';
import '../services/archive_workspace.dart';
import '../services/file_operation_service.dart';
import '../services/panel_source_service.dart';
import '../services/remote_directory_listings.dart';
import '../services/transfer_queue.dart';
import '../services/transfer_journal.dart';
import '../services/background_transfer_journal.dart';
import '../services/transfer_recovery_service.dart';
import '../services/transfer_resource_claims.dart';
import '../services/storage_transfer_contract.dart';
import '../models/integrity_recovery.dart';
import '../services/log_service.dart';
import '../utils/async_lock.dart';
import 'core_providers.dart';
import 'panel_provider.dart';
import 'transfer_bandwidth_provider.dart';

part 'transfer_saved_progress.dart';
part 'transfer_archive_execution.dart';
part 'transfer_file_execution.dart';

class TransferNotifier extends ChangeNotifier {
  static const _log = Log('TransferNotifier');
  final Ref _ref;
  bool _disposed = false;
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  late final TransferQueue _queue;
  final List<OperationProgress> _operations = [];
  final Map<String, FileOperationControl> _fileOperationControls = {};
  final Map<String, StreamSubscription<void>> _controlSubscriptions = {};
  final Map<String, ArchiveOperationHandle<Object?>> _archiveHandles = {};
  final Map<String, ArchiveWorkspace> _archiveWorkspaces = {};
  final Map<String, Set<FileOperationEntry>> _unknownFileSizes = {};
  final Set<String> _integrityProgressIds = {};
  final AsyncLock _queueConfiguration = AsyncLock();
  List<TransferTask> _pendingTasks = const [];
  final Map<String, TransferTask> _firstPendingTask = {};
  final Map<String, OperationProgress> _activeOperations = {};
  bool _queueUserPaused = false;
  int _dispatchHolds = 0;
  int _cancelAllEpoch = 0;

  late final TransferJournal _journal;
  late final Future<void> ready;
  String? recoveryError;
  Future<void>? _backgroundRefresh;

  TransferNotifier(this._ref) {
    _journal = _ref.read(transferJournalProvider);
    final bandwidth = _ref.read(transferBandwidthProvider);
    _queue = TransferQueue(
      bandwidth: bandwidth.allocator,
      bandwidthReady: () => bandwidth.ready,
    );
    _queue.addListener(_queueChanged);
    ready = _restore();
  }

  void _queueChanged() {
    _pendingTasks = _queue.pendingTasks;
    _firstPendingTask.clear();
    for (final task in _pendingTasks) {
      _firstPendingTask.putIfAbsent(task.operation.id, () => task);
    }
    _activeOperations.clear();
    for (final task in _queue.activeTasks) {
      _activeOperations[task.operation.id] = task.operation;
    }
    notifyListeners();
  }

  List<OperationProgress> get operations => List.unmodifiable(_operations);
  List<TransferJobRecord> get savedJobs => _journal.jobs;
  List<String> get recoveryWarnings => List.unmodifiable(_journal.warnings);
  TransferJobRecord? savedJob(String id) => _journal.job(id);
  bool get hasActiveOperations => _operations.any(
    (op) => op.isActive || op.isCancelled && isJobLive(op.id),
  );
  bool isJobLive(String id) =>
      _fileOperationControls.containsKey(id) ||
      _journal.isOperationActive(id) ||
      _firstPendingTask.containsKey(id) ||
      _activeOperations.containsKey(id);
  int get maxConcurrent => _queue.maxConcurrent;
  int get usedSlots => _queue.usedSlots;
  int slotsFor(String taskId) => _queue.slotsFor(taskId);
  bool get queuePaused => _queueUserPaused;
  int get queuedCount => queuedIds.length;

  /// Queue controls operate on user-visible jobs in scheduler order.
  List<String> get queuedIds {
    return [
      ..._firstPendingTask.keys.where(
        (id) => !_activeOperations.containsKey(id),
      ),
    ];
  }

  bool isQueued(String id) =>
      !_activeOperations.containsKey(id) && _firstPendingTask.containsKey(id);

  bool isRunning(String id) {
    final operation = _activeOperations[id];
    return operation != null && operation.isActive && !operation.isPaused;
  }

  int priorityOf(String id) =>
      _journal.job(id)?.priority ?? _firstPendingTask[id]?.priority ?? 0;

  String? queueBlockedReason(String id) {
    if (!isQueued(id)) return null;
    if (_dispatchHolds > 0 && !_queueUserPaused) {
      return 'Saving queue changes';
    }
    final task = _firstPendingTask[id];
    return task == null ? null : _queue.blockedReason(task.id);
  }

  TransferQueueSummary get queueSummary {
    final now = DateTime.now();
    final pending = <String, List<TransferTask>>{};
    for (final task in _pendingTasks) {
      pending.putIfAbsent(task.operation.id, () => []).add(task);
    }
    var running = 0;
    var queued = 0;
    var scheduled = 0;
    var paused = 0;
    var waiting = 0;
    var failed = 0;
    var interrupted = 0;
    var completed = 0;
    var cancelling = 0;
    var cancelled = 0;
    var totalBytes = 0;
    var transferredBytes = 0;
    var bytesPerSecond = 0.0;
    var hasUnknownSize = false;
    var metadataMoveItems = 0;
    var movedMetadataItems = 0;
    for (final operation in _operations) {
      final saved = _journal.job(operation.id);
      final live = isJobLive(operation.id);
      if (operation.isCancelled ||
          !live && saved?.status == TransferJobStatus.cancelled) {
        if (live) {
          cancelling++;
        } else {
          cancelled++;
        }
        continue;
      }
      if (operation.isWaitingForDecision) {
        waiting++;
        continue;
      }
      if (operation.status == OperationStatus.completed) {
        completed++;
        continue;
      }
      if (operation.status == OperationStatus.failed) {
        if (saved?.status == TransferJobStatus.interrupted) {
          interrupted++;
        } else {
          failed++;
        }
        continue;
      }
      if (operation.isPaused) {
        paused++;
      } else if (_activeOperations.containsKey(operation.id)) {
        running++;
        final speed = operation.currentSpeed;
        if (speed.isFinite && speed > 0) bytesPerSecond += speed;
      } else {
        final tasks = pending[operation.id] ?? const <TransferTask>[];
        if (tasks.isNotEmpty &&
            tasks.every((task) => task.notBefore?.isAfter(now) == true)) {
          scheduled++;
        } else {
          queued++;
        }
      }
      final total = operation.totalBytes < 0 ? 0 : operation.totalBytes;
      metadataMoveItems += operation.metadataMoveItems;
      movedMetadataItems += operation.movedMetadataItems;
      final current = operation.currentBytes < 0 ? 0 : operation.currentBytes;
      totalBytes += total;
      transferredBytes += total > 0 && current > total ? total : current;
      final unknown = _unknownFileSizes[operation.id];
      if (unknown != null) {
        hasUnknownSize = hasUnknownSize || unknown.isNotEmpty;
      } else if (saved != null) {
        hasUnknownSize =
            hasUnknownSize ||
            saved.entries.any(
              (entry) =>
                  !entry.source.isFolder &&
                  entry.source.size == null &&
                  entry.outcome != FileOperationOutcome.filtered &&
                  entry.outcome != FileOperationOutcome.skipped,
            );
      }
    }
    return TransferQueueSummary(
      running: running,
      queued: queued,
      scheduled: scheduled,
      paused: paused,
      waiting: waiting,
      failed: failed,
      interrupted: interrupted,
      completed: completed,
      cancelling: cancelling,
      cancelled: cancelled,
      totalBytes: totalBytes,
      transferredBytes: transferredBytes,
      bytesPerSecond: bytesPerSecond,
      hasUnknownSize: hasUnknownSize,
      metadataMoveItems: metadataMoveItems,
      movedMetadataItems: movedMetadataItems,
    );
  }

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final limit = prefs.getInt('commander_transfer_concurrency') ?? 3;
      _queueUserPaused =
          prefs.getBool('commander_transfer_queue_paused') ?? false;
      _applyDispatchState();
      _queue.setMaxConcurrent(limit.clamp(0, 16));
    } catch (error) {
      _log.warn('Could not load transfer concurrency', error);
    }
    try {
      await _journal.initialize();
      await _importBackgroundRecovery(addProgress: false);
      if (_disposed) return;
      for (final job in _journal.jobs.where((job) => job.needsReview)) {
        if (isIntegrityTransferJob(job) || isJobLive(job.id)) continue;
        _operations.add(_savedProgress(job));
      }
      _reconcileIntegrityProgress();
    } catch (error) {
      recoveryError = 'Saved transfer history could not be read: $error';
      _log.warn('Transfer recovery unavailable', error);
    }
    notifyListeners();
  }

  Future<void> refreshBackgroundRecovery() =>
      _backgroundRefresh ??= _refreshBackgroundRecovery().whenComplete(
        () => _backgroundRefresh = null,
      );

  /// Integrity owns its active progress/cancel UI. Keep only its stopped or
  /// newly completed rows in generic history, without touching queue jobs.
  Future<void> refreshIntegrityHistory() async {
    await ready;
    if (_disposed) return;
    _reconcileIntegrityProgress();
    notifyListeners();
  }

  String? statusLabel(String id) {
    final job = _journal.job(id);
    if (job == null) return null;
    if (isQueued(id)) return 'Queued · priority ${job.priority}';
    return transferStatusLabel(job.status);
  }

  Future<void> setConcurrency(int limit) async {
    if (limit < 0 || limit > 16) throw ArgumentError.value(limit, 'limit');
    await ready;
    await _withDispatchHeld(() async {
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setInt('commander_transfer_concurrency', limit)) {
        throw StateError('Could not save transfer concurrency.');
      }
      _queue.setMaxConcurrent(limit);
    });
  }

  /// Stop admitting new work without changing the user's parallelism setting
  /// or unpausing any job that was paused individually.
  Future<void> setQueuePaused(bool paused) async {
    await ready;
    await _withDispatchHeld(() async {
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setBool('commander_transfer_queue_paused', paused)) {
        throw StateError('Could not save the queue pause setting.');
      }
      _queueUserPaused = paused;
    });
  }

  void _applyDispatchState() {
    if (_disposed) return;
    if (_queueUserPaused || _dispatchHolds > 0) {
      _queue.pause();
    } else {
      _queue.resume();
    }
  }

  /// A job cannot start halfway through saving its schedule or queue policy.
  /// This hold affects dispatch only; active I/O retains its worker and claims.
  /// A counter and the separate user pause flag prevent one concurrent change
  /// from resuming dispatch while another change is still being saved.
  Future<T> _withDispatchHeld<T>(Future<T> Function() action) async {
    if (_disposed) throw StateError('The transfer queue is closed.');
    _dispatchHolds++;
    _applyDispatchState();
    try {
      return await _queueConfiguration.synchronized(() async {
        if (_disposed) throw StateError('The transfer queue is closed.');
        return action();
      });
    } finally {
      _dispatchHolds--;
      _applyDispatchState();
      notifyListeners();
    }
  }

  Future<void> setPriority(String id, int priority) async {
    await ready;
    await _withDispatchHeld(() async {
      if (!isQueued(id)) return;
      final job = _journal.job(id);
      if (job != null) {
        await _journal.updateQueue(id, priority: priority);
      }
      for (final task in _queue.pendingTasks.where(
        (task) => task.operation.id == id,
      )) {
        _queue.setPendingPriority(task.id, priority);
      }
      await _saveQueueOrder();
    });
  }

  Future<void> setScheduledStart(String id, DateTime? notBefore) async {
    await ready;
    await _withDispatchHeld(() async {
      if (!isQueued(id)) {
        throw StateError(
          'This job has already started or finished; its start time cannot be changed.',
        );
      }
      final job = _journal.job(id);
      if (job == null) {
        throw StateError('This transfer does not have a saved plan.');
      }
      final scheduledAt = notBefore?.toUtc();
      await _journal.updateQueue(
        id,
        scheduledAt: scheduledAt,
        clearScheduledAt: scheduledAt == null,
      );
      for (final task in _queue.pendingTasks.where(
        (task) => task.operation.id == id,
      )) {
        _queue.setPendingStart(task.id, scheduledAt);
      }
    });
  }

  Future<void> reorderPending(int oldIndex, int newIndex) async {
    await ready;
    await _withDispatchHeld(() async {
      final ids = queuedIds;
      if (oldIndex < 0 ||
          oldIndex >= ids.length ||
          newIndex < 0 ||
          newIndex > ids.length) {
        return;
      }
      final id = ids.removeAt(oldIndex);
      if (newIndex > oldIndex) newIndex--;
      ids.insert(newIndex, id);
      for (final id in ids.reversed) {
        _movePendingJobFirst(id);
      }
      await _saveQueueOrder();
    });
  }

  Future<void> moveQueuedFirst(String id) async {
    await ready;
    await _withDispatchHeld(() async {
      if (!isQueued(id)) return;
      _movePendingJobFirst(id);
      await _saveQueueOrder();
    });
  }

  Future<void> moveQueuedLast(String id) async {
    await ready;
    await _withDispatchHeld(() async {
      if (!isQueued(id)) return;
      for (final task in _queue.pendingTasks.where(
        (task) => task.operation.id == id,
      )) {
        _queue.movePendingToBottom(task.id);
      }
      await _saveQueueOrder();
    });
  }

  void _movePendingJobFirst(String id) {
    final tasks = _queue.pendingTasks
        .where((task) => task.operation.id == id)
        .toList();
    for (final task in tasks.reversed) {
      _queue.movePendingToTop(task.id);
    }
  }

  Future<void> _saveQueueOrder() async {
    final ids = queuedIds;
    for (var i = 0; i < ids.length; i++) {
      final job = _journal.job(ids[i]);
      if (job != null) {
        await _journal.updateQueue(job.id, queueOrder: i);
      }
    }
    notifyListeners();
  }

  Future<void> dismissSavedJob(String id) async {
    await ready;
    if (isJobLive(id)) {
      throw StateError('Finish or cancel this transfer first.');
    }
    await _journal.runExclusiveOperation(id, () => _journal.dismiss(id));
    await _archiveWorkspaces.remove(id)?.close();
    _archiveHandles.remove(id)?.dispose();
    _operations.removeWhere((operation) => operation.id == id);
    _queue.clearCompleted();
    notifyListeners();
  }

  Future<void> clearSavedCompleted() async {
    await ready;
    for (final job in _journal.jobs.where((job) => job.isFinished)) {
      if (!isJobLive(job.id)) {
        await _journal.runExclusiveOperation(
          job.id,
          () => _journal.dismiss(job.id),
        );
        await _archiveWorkspaces.remove(job.id)?.close();
        _archiveHandles.remove(job.id)?.dispose();
      }
    }
    await _journal.compact();
    _queue.clearCompleted();
    _operations.removeWhere(
      (operation) =>
          operation.status == OperationStatus.completed &&
          !isJobLive(operation.id),
    );
    notifyListeners();
  }

  /// Permanently removes every settled queue row and its saved recovery
  /// history, including failed, cancelled and interrupted jobs. Active jobs
  /// are deliberately left alone; their row must be stopped first. File
  /// contents and any staging or backup copies are never deleted here.
  Future<int> clearQueue() async {
    await ready;
    final settled = <String>{
      for (final operation in _operations)
        if (!isJobLive(operation.id)) operation.id,
      for (final job in _journal.jobs)
        if (!isJobLive(job.id)) job.id,
    };
    if (settled.isEmpty) return 0;

    Object? failure;
    final removed = <String>{};
    for (final id in settled) {
      try {
        if (_journal.job(id) != null) {
          await _journal.runExclusiveOperation(id, () => _journal.dismiss(id));
        }
        await _archiveWorkspaces.remove(id)?.close();
        _archiveHandles.remove(id)?.dispose();
        removed.add(id);
      } catch (error) {
        failure ??= error;
      }
    }
    _operations.removeWhere((operation) => removed.contains(operation.id));
    for (final id in removed) {
      _unknownFileSizes.remove(id);
      _integrityProgressIds.remove(id);
    }
    _queue.clearCompleted();
    try {
      await _journal.compact();
    } catch (error) {
      failure ??= error;
    }
    if (failure != null) {
      recoveryError = 'Some queue entries could not be removed: $failure';
    }
    notifyListeners();
    if (failure != null) {
      throw StateError(recoveryError ?? '$failure');
    }
    return removed.length;
  }

  /// Removes one settled job and its durable recovery record, so it cannot
  /// reappear after a restart. This is the per-row version of [clearQueue].
  Future<void> dismissOperation(String id) async {
    await ready;
    if (isJobLive(id)) {
      throw StateError('Stop this transfer before removing it from the queue.');
    }
    if (_journal.job(id) != null) {
      await dismissSavedJob(id);
      _unknownFileSizes.remove(id);
      _integrityProgressIds.remove(id);
      notifyListeners();
      return;
    }
    _operations.removeWhere((operation) => operation.id == id);
    _unknownFileSizes.remove(id);
    _integrityProgressIds.remove(id);
    _queue.clearCompleted();
    notifyListeners();
  }

  /// Restores a reviewed backup only into a vacant original location. The
  /// rename intent is durable before the storage operation starts. Restoration
  /// holds dispatch and requires existing workers to settle, so its verification
  /// and publication cannot race a different queued transfer.
  Future<void> restoreSavedBackup(
    String id,
    int index,
    FileOperationBackend destination,
    FileOperationControl control,
  ) async {
    await ready;
    await _withDispatchHeld(() async {
      if (_queue.activeCount > 0) {
        throw StateError(
          'Wait for running transfers to finish before restoring a backup.',
        );
      }
      final job = _journal.job(id);
      if (job == null || isJobLive(id)) {
        throw StateError('Transfer is unavailable or active.');
      }
      await _journal.runExclusiveOperation(id, () async {
        final saved = job.entries[index];
        final entry =
            FileOperationEntry(
                saved.source,
                saved.destination,
                existing: saved.existing,
              )
              ..outcome = saved.outcome
              ..message = saved.message
              ..recovery = Map.of(saved.recovery);
        await const TransferRecoveryService().restoreBackup(
          job,
          saved,
          destination,
          control,
          checkpoint: (phase) async {
            entry.recovery = {...?entry.recovery, 'phase': phase};
            if (phase == 'backupRestored') {
              entry.message =
                  'Previous destination restored from verified backup.';
            }
            await _journal.checkpoint(id, index, entry, phase);
          },
        );
      });
    });
    notifyListeners();
  }

  void clearCompletedOperations() {
    _operations.removeWhere(
      (op) => _canHideOperation(op.id) && (op.isComplete || op.isCancelled),
    );
    _queue.clearCompleted();
    notifyListeners();
  }

  /// Hide successful/cancelled rows while keeping failures and conflicts in
  /// view. Saved manifests remain available in history and recovery.
  void clearFinishedOperations() {
    _operations.removeWhere(
      (op) =>
          _canHideOperation(op.id) &&
          (op.status == OperationStatus.completed ||
              op.isCancelled ||
              _journal.job(op.id)?.status == TransferJobStatus.cancelled),
    );
    _queue.clearCompleted();
    notifyListeners();
  }

  bool _canHideOperation(String id) => !isJobLive(id);

  void cancelAllOperations() {
    // Batch admission may still be writing its first durable record, before a
    // live control exists. Such admission must observe Stop all as well.
    _cancelAllEpoch++;
    for (final operation in _operations.where(
      (op) => op.isWaitingForDecision,
    )) {
      unawaited(_cancelWaitingJob(operation.id));
    }
    for (final control in [..._fileOperationControls.values]) {
      control.cancel();
    }
    _queue.cancelAll();
    for (final operation in _operations.where((op) => !op.isComplete)) {
      operation.cancel();
    }
    notifyListeners();
  }

  void removeOperation(String id) {
    if (!_canHideOperation(id)) return;
    _operations.removeWhere((op) => op.id == id);
    // The durable journal owns history. Scheduler closures can retain plans,
    // streams and account clients, so discard their settled cache as well.
    _queue.clearCompleted();
    notifyListeners();
  }

  Future<void> _saveLiveStatus(String id, TransferJobStatus status) async {
    if (_disposed || !_fileOperationControls.containsKey(id)) return;
    try {
      await _journal.setStatus(
        id,
        status,
        onlyIf: const {
          TransferJobStatus.queued,
          TransferJobStatus.running,
          TransferJobStatus.paused,
        },
      );
    } catch (error) {
      recoveryError = 'Could not save the transfer state: $error';
      _fileOperationControls[id]?.cancel();
    }
    notifyListeners();
  }

  void pauseOperation(String operationId) {
    final control = _fileOperationControls[operationId];
    control?.pause();
    for (final operation in _operations.where((op) => op.id == operationId)) {
      operation.pause();
    }
    if (control == null) notifyListeners();
    _queue.refresh();
  }

  void resumeOperation(String operationId) {
    final control = _fileOperationControls[operationId];
    control?.resume();
    for (final operation in _operations.where((op) => op.id == operationId)) {
      operation.resume();
    }
    if (control == null) notifyListeners();
    _queue.refresh();
  }

  void pauseOperations(Iterable<String> ids) {
    for (final id in ids.toSet()) {
      pauseOperation(id);
    }
  }

  void resumeOperations(Iterable<String> ids) {
    for (final id in ids.toSet()) {
      resumeOperation(id);
    }
  }

  void cancelOperations(Iterable<String> ids) {
    for (final id in ids.toSet()) {
      cancelOperation(id);
    }
  }

  void _synchronizeControl(
    String id,
    FileOperationControl control,
    OperationProgress operation,
  ) {
    if (_disposed) return;
    if (control.isCancelled) {
      operation.cancel();
      _queue.cancel(id);
    } else {
      if (control.isPaused) {
        operation.pause();
      } else {
        operation.resume();
      }
      unawaited(
        _saveLiveStatus(
          id,
          control.isPaused
              ? TransferJobStatus.paused
              : isQueued(id)
              ? TransferJobStatus.queued
              : TransferJobStatus.running,
        ),
      );
      _queue.refresh();
    }
    notifyListeners();
  }

  void cancelOperation(String operationId) {
    if (_operations.any(
      (op) => op.id == operationId && op.isWaitingForDecision,
    )) {
      unawaited(_cancelWaitingJob(operationId));
    }
    _fileOperationControls[operationId]?.cancel();
    for (final operation in _operations.where((op) => op.id == operationId)) {
      operation.cancel();
    }
    for (final task in [..._queue.pendingTasks, ..._queue.activeTasks]) {
      if (task.operation.id == operationId) _queue.cancel(task.id);
    }
    notifyListeners();
  }

  Future<void> _cancelWaitingJob(String id) async {
    try {
      await _journal.setStatus(
        id,
        TransferJobStatus.cancelled,
        message: 'Cancelled while waiting for a conflict decision. Saved progress can be reviewed later.',
        onlyIf: const {TransferJobStatus.waitingForDecision},
      );
    } catch (error) {
      recoveryError = 'Could not save the transfer state: $error';
    }
    notifyListeners();
  }

  ArchiveWorkspace? archiveWorkspaceForJob(String id) => _archiveWorkspaces[id];

  Future<void> dismissArchiveJob(String id) => dismissSavedJob(id);

  /// Admit reviewed outputs to the existing archive/transfer scheduler.
  ///
  /// Every recipe and destination is checked before any job is admitted, and
  /// dispatch stays held until every per-job journal write is acknowledged.
  /// Failed admission cancels and settles the pending handles already owned by
  /// this batch before releasing the hold. This is all-or-none live dispatch,
  /// not an atomic multi-record journal transaction: an interrupted/failed
  /// admission can retain history that requires review, never automatic replay.
  Future<List<ArchiveOperationHandle<ArchiveCreationResult>>>
  enqueueArchiveCreationBatch({
    required FileOperationBackend source,
    required FileOperationBackend destination,
    required List<ArchiveCreationBatchItem> items,
    ArchiveCreationService service = const ArchiveCreationService(),
    VoidCallback? onCreated,
    int priority = 0,
    DateTime? notBefore,
  }) async {
    if (items.isEmpty || items.length > 128) {
      throw StateError('Choose between 1 and 128 archive jobs.');
    }
    if (items.fold<int>(0, (count, item) => count + item.files.length) > 5000) {
      throw const ArchiveCreationException(ArchiveCreationError.tooLarge);
    }
    final sourceIdentity = source.identity;
    final destinationIdentity = destination.identity;
    final sourceStorage = source.storageReference;
    final destinationStorage = destination.storageReference;
    final sourceId = source.persistentStorageId;
    final destinationId = destination.persistentStorageId;
    final cancelAllEpoch = _cancelAllEpoch;
    void check() {
      if (_cancelAllEpoch != cancelAllEpoch) {
        throw const FileOperationCancelled();
      }
      if (_disposed ||
          !source.isCurrent ||
          !destination.isCurrent ||
          source.identity != sourceIdentity ||
          destination.identity != destinationIdentity ||
          source.storageReference != sourceStorage ||
          destination.storageReference != destinationStorage ||
          source.persistentStorageId != sourceId ||
          destination.persistentStorageId != destinationId) {
        throw const ArchiveCreationException(
          ArchiveCreationError.sourceUnavailable,
        );
      }
      if (recoveryError != null) throw StateError(recoveryError!);
    }

    check();
    if (!destination.supportsStagedVerification) {
      throw const ArchiveCreationException(
        ArchiveCreationError.invalidDestination,
      );
    }
    final outputs = <String>{};
    final captured =
        <({FileOperationPlan plan, ArchiveCreationOptions options})>[];
    for (final item in items) {
      item.options.validate();
      if (!destination.paths.isAbsolute(item.destinationDirectory) ||
          item.destinationDirectory.contains('\u0000')) {
        throw const ArchiveCreationException(
          ArchiveCreationError.invalidDestination,
        );
      }
      if (item.files.any(
            (file) =>
                file.isSymlink == true ||
                file.isFolder && !item.options.format.supportsDirectories ||
                file.storageId != null && file.storageId != sourceId,
          ) ||
          item.options.format.singlePayload &&
              (item.files.length != 1 || item.files.single.isFolder)) {
        throw const ArchiveCreationException(
          ArchiveCreationError.unsupportedEntry,
        );
      }
      // The shared recipe builder copies each selected row's version witnesses
      // instead of retaining a pane's mutable list or provider metadata map.
      final plan = archiveCreationJobPlan(
        source: source,
        destination: destination,
        files: item.files,
        destinationDirectory: item.destinationDirectory,
        options: item.options,
      );
      var output = destination.destinationPathKey(
        plan.entries.first.destination,
      );
      if (destination.capabilities.caseSensitivity !=
          StorageCaseSensitivity.sensitive) {
        output = output.toLowerCase();
      }
      if (!outputs.add(output)) {
        throw StateError('Two archive jobs have the same destination.');
      }
      captured.add((plan: plan, options: item.options));
    }
    await ready;
    check();
    return _withDispatchHeld(() async {
      check();
      for (final item in captured) {
        final directory = await destination.stat(item.plan.targetDirectory);
        check();
        if (directory == null ||
            !directory.isFolder ||
            directory.isSymlink == true) {
          throw const ArchiveCreationException(
            ArchiveCreationError.invalidDestination,
          );
        }
        final output = item.plan.entries.first.destination;
        if (await destination.stat(output) != null) {
          throw ArchiveCreationException(
            ArchiveCreationError.destinationExists,
            output,
          );
        }
        check();
      }
      final admitted = <ArchiveOperationHandle<ArchiveCreationResult>>[];
      void checkAdmission() {
        check();
        if (admitted.any((handle) => handle.control.isCancelled)) {
          throw const FileOperationCancelled();
        }
      }

      try {
        for (final item in captured) {
          checkAdmission();
          admitted.add(
            await enqueueArchiveCreation(
              source: source,
              destination: destination,
              files: item.plan.entries.map((entry) => entry.source).toList(),
              destinationDirectory: item.plan.targetDirectory,
              options: item.options,
              service: service,
              onCreated: onCreated,
              priority: priority,
              notBefore: notBefore,
            ),
          );
          checkAdmission();
        }
        return List.unmodifiable(admitted);
      } catch (error, stack) {
        for (final handle in admitted) {
          cancelOperation(handle.id);
        }
        await Future.wait(admitted.map((handle) => handle.completion));
        Error.throwWithStackTrace(error, stack);
      }
    });
  }

  /// Runs a reviewed ZIP salvage snapshot through the shared durable queue.
  /// The journal records only the recipe/digests; restart requires a fresh scan.
  Future<ArchiveOperationHandle<ArchiveCreationResult>>
  enqueueArchiveZipRecovery({
    required CapturedArchiveZipRecovery captured,
    required FileOperationBackend destination,
    required String destinationDirectory,
    required String outputName,
    required Set<int> selectedOffsets,
    VoidCallback? onPublished,
  }) async {
    final offsets = Set<int>.unmodifiable(selectedOffsets);
    await ready;
    if (!captured.isCurrent ||
        offsets.isEmpty ||
        !offsets.every(
          (offset) => captured.report.recoverableEntries.any(
            (entry) => entry.offset == offset,
          ),
        )) {
      throw StateError('Review the available ZIP recovery entries first.');
    }
    final plan = archiveCreationJobPlan(
      source: captured.source,
      destination: destination,
      files: [captured.file],
      destinationDirectory: destinationDirectory,
      options: ArchiveCreationOptions(name: outputName),
    );
    plan.entries.first.recovery = {
      'archiveVersion': 1,
      'archiveKind': 'zipRecovery',
      'name': outputName,
      'sourceSha256': captured.report.sourceSha256,
      'sourceBytes': captured.report.sourceBytes,
      'selectedOffsets': offsets.toList()..sort(),
    };
    return _enqueueArchiveJob<ArchiveCreationResult>(
      id: 'archive_zip_recovery_${const Uuid().v4()}',
      plan: plan,
      onPublished: onPublished,
      warning: (result) => result?.publicationWarning,
      execute: (handle) => publishArchiveZipRecovery(
        captured: captured,
        destination: destination,
        destinationDirectory: destinationDirectory,
        outputName: outputName,
        selectedOffsets: offsets,
        control: handle.control,
        onProgress: (progress) {
          handle.zipRecoveryProgress = progress;
          final byteProgress =
              progress.phase == ArchiveZipRecoveryPhase.scanning ||
              progress.phase == ArchiveZipRecoveryPhase.publishing;
          handle.operation
            ..phaseLabel = 'zipRecovery:${progress.phase.name}'
            ..currentFilePath = progress.path
            ..totalBytes = byteProgress ? progress.total : 0;
          handle.operation.updateProgress(
            byteProgress ? progress.completed : 0,
          );
          handle.update();
          notifyListeners();
        },
        onPublicationCheckpoint: (event) async {
          final entry = plan.entries.first;
          entry.recovery = {
            ...?entry.recovery,
            'archivePublication': {
              ...?entry.recovery?['archivePublication']
                  as Map<String, dynamic>?,
              ...event,
            },
          };
          await _journal.checkpoint(
            handle.id,
            0,
            entry,
            event['phase'] as String,
          );
        },
      ),
    );
  }

  /// Runs a reviewed PNG carving snapshot through the shared durable queue.
  /// The journal records only the recipe/digests; restart requires a fresh scan.
  Future<ArchiveOperationHandle<ArchiveCreationResult>>
  enqueueArchivePngCarving({
    required CapturedArchivePngCarving captured,
    required FileOperationBackend destination,
    required String destinationDirectory,
    required String outputName,
    required Set<int> selectedOffsets,
    VoidCallback? onPublished,
  }) async {
    final offsets = Set<int>.unmodifiable(selectedOffsets);
    await ready;
    if (!destination.supportsGuardedStagedPublication) {
      throw UnsupportedError(
        'PNG carving requires guarded native publication.',
      );
    }
    if (!captured.isCurrent ||
        offsets.isEmpty ||
        !offsets.every(
          (offset) => captured.report.recoverableCandidates.any(
            (entry) => entry.offset == offset,
          ),
        )) {
      throw StateError('Review the available PNG carving candidates first.');
    }
    final plan = archiveCreationJobPlan(
      source: captured.source,
      destination: destination,
      files: [captured.file],
      destinationDirectory: destinationDirectory,
      options: ArchiveCreationOptions(name: outputName),
    );
    plan.entries.first.recovery = {
      'archiveVersion': 1,
      'archiveKind': 'pngCarving',
      'name': outputName,
      'sourceSha256': captured.report.sourceSha256,
      'sourceBytes': captured.report.sourceBytes,
      'selectedOffsets': offsets.toList()..sort(),
    };
    return _enqueueArchiveJob<ArchiveCreationResult>(
      id: 'archive_png_carving_${const Uuid().v4()}',
      plan: plan,
      onPublished: onPublished,
      warning: (result) => result?.publicationWarning,
      execute: (handle) => publishArchivePngCarving(
        captured: captured,
        destination: destination,
        destinationDirectory: destinationDirectory,
        outputName: outputName,
        selectedOffsets: offsets,
        control: handle.control,
        onProgress: (progress) {
          handle.pngCarvingProgress = progress;
          final byteProgress =
              progress.phase == ArchivePngCarvingPhase.scanning ||
              progress.phase == ArchivePngCarvingPhase.publishing;
          handle.operation
            ..phaseLabel = 'pngCarving:${progress.phase.name}'
            ..currentFilePath = progress.path
            ..totalBytes = byteProgress ? progress.total : 0;
          handle.operation.updateProgress(
            byteProgress ? progress.completed : 0,
          );
          handle.update();
          notifyListeners();
        },
        onPublicationCheckpoint: (event) async {
          final entry = plan.entries.first;
          entry.recovery = {
            ...?entry.recovery,
            'archivePublication': {
              ...?entry.recovery?['archivePublication']
                  as Map<String, dynamic>?,
              ...event,
            },
          };
          await _journal.checkpoint(
            handle.id,
            0,
            entry,
            event['phase'] as String,
          );
        },
      ),
    );
  }

  Future<ArchiveOperationHandle<ArchiveCreationResult>> enqueueArchiveCreation({
    required FileOperationBackend source,
    required FileOperationBackend destination,
    required List<FileItem> files,
    required String destinationDirectory,
    required ArchiveCreationOptions options,
    ArchiveCreationService service = const ArchiveCreationService(),
    VoidCallback? onCreated,
    int priority = 0,
    DateTime? notBefore,
    String? recoveryJobId,
  }) async {
    await ready;
    final plan = archiveCreationJobPlan(
      source: source,
      destination: destination,
      files: files,
      destinationDirectory: destinationDirectory,
      options: options,
    );
    ArchiveCreationJobDefinition? recovered;
    if (recoveryJobId != null) {
      final saved = _journal.job(recoveryJobId);
      if (saved == null) {
        throw StateError('The saved archive job is unavailable.');
      }
      recovered = ArchiveCreationJobDefinition.fromJob(saved);
      if (recovered.name != options.name ||
          recovered.format != options.format ||
          recovered.compression != options.compression ||
          recovered.encryptNames != options.encryptNames ||
          recovered.passwordRequired != (options.password != null)) {
        throw StateError('Restart must retain the reviewed archive options.');
      }
    }
    return _enqueueArchiveJob<ArchiveCreationResult>(
      id: recoveryJobId ?? 'archive_create_${const Uuid().v4()}',
      plan: plan,
      recoveryJobId: recoveryJobId,
      priority: priority,
      notBefore: notBefore,
      onPublished: onCreated,
      warning: (result) => result?.publicationWarning,
      execute: (handle) async {
        if (recoveryJobId != null) {
          final review = await const ArchiveJobRecoveryService()
              .prepareCreation(
                _journal.job(recoveryJobId)!,
                source: source,
                destination: destination,
                control: handle.control,
              );
          if (review.alreadyPublished) return review.result!;
        }
        final repaint = Stopwatch()..start();
        return service.create(
          source: source,
          destination: destination,
          files: plan.entries.map((entry) => entry.source).toList(),
          destinationDirectory: destinationDirectory,
          options: options,
          control: handle.control,
          background: true,
          expectedSourceManifestSha256: recovered?.sourceManifestSha256,
          isCancelled: () => handle.control.isCancelled,
          onProgress: (progress) {
            final previous = handle.creationProgress;
            handle.creationProgress = progress;
            handle.operation
              ..phaseLabel = 'archive:${progress.phase.name}'
              ..currentFilePath = progress.path
              ..totalBytes = progress.isByteProgress ? progress.total : 0;
            handle.operation.updateProgress(
              progress.isByteProgress ? progress.completed : 0,
            );
            // Keep counters current for polling, but avoid rebuilding every
            // queue listener for each 64 KiB read of a multi-GiB file.
            if (progress.isByteProgress &&
                previous?.phase == progress.phase &&
                previous?.path == progress.path &&
                previous!.completed > 0 &&
                progress.completed > 0 &&
                progress.completed < progress.total &&
                repaint.elapsedMilliseconds < 50) {
              return;
            }
            repaint.reset();
            handle.update();
            notifyListeners();
          },
          onPublicationCheckpoint: (event) async {
            final entry = plan.entries.first;
            entry.recovery = {
              ...?entry.recovery,
              'archivePublication': {
                ...?entry.recovery?['archivePublication']
                    as Map<String, dynamic>?,
                ...event,
              },
            };
            await _journal.checkpoint(
              handle.id,
              0,
              entry,
              event['phase'] as String,
            );
          },
        );
      },
    );
  }

  Future<ArchiveOperationHandle<ArchivePublicationReceipt?>>
  enqueueArchiveWorkspace(
    ArchiveWorkspace workspace, {
    ArchiveWorkspaceReview? reviewed,
    VoidCallback? onSaved,
    int priority = 0,
    DateTime? notBefore,
    String? recoveryJobId,
  }) async {
    await ready;
    if (!workspace.isCurrent || !workspace.canUpdate || !workspace.dirty) {
      throw StateError('Review an editable archive draft before queueing it.');
    }
    final id = recoveryJobId ?? 'archive_workspace_${const Uuid().v4()}';
    if (_archiveWorkspaces.entries.any(
      (entry) =>
          entry.key != id &&
          identical(entry.value.outermost, workspace.outermost),
    )) {
      throw StateError('This archive draft already belongs to another job.');
    }
    if (recoveryJobId != null &&
        !identical(_archiveWorkspaces[id], workspace)) {
      throw StateError(
        'This archive draft is no longer available in this session.',
      );
    }
    final revision = workspace.revision;
    final plan = archiveWorkspaceJobPlan(workspace);
    _archiveWorkspaces[id] = workspace;
    try {
      return await _enqueueArchiveJob<ArchivePublicationReceipt?>(
        id: id,
        plan: plan,
        recoveryJobId: recoveryJobId,
        priority: priority,
        notBefore: notBefore,
        onPublished: onSaved,
        warning: (_) => workspace.lastPublicationWarning,
        execute: (handle) async {
          if (workspace.revision != revision || !workspace.isCurrent) {
            throw StateError('The archive draft changed after it was queued.');
          }
          handle.operation.phaseLabel = 'archive:packing';
          handle.update();
          notifyListeners();
          final candidate =
              reviewed ??
              await workspace.review(control: handle.control, background: true);
          await handle.control.checkpoint();
          return workspace.save(
            reviewed: candidate,
            control: handle.control,
            background: true,
            onPhase: (phase) {
              handle.operation.phaseLabel = 'archivePublication:${phase.name}';
              handle.update();
              notifyListeners();
            },
          );
        },
      );
    } catch (_) {
      if (recoveryJobId == null) _archiveWorkspaces.remove(id);
      rethrow;
    }
  }

  /// Reconcile a verified installed output under the same scheduler claims as
  /// packing. The review is refreshed at dispatch, never trusted indefinitely.
  Future<void> confirmRecoveredArchiveCreation({
    required TransferJobRecord job,
    required ArchiveCreationRecoveryReview review,
    VoidCallback? onCreated,
  }) async {
    if (job.id != review.jobId || !review.alreadyPublished) {
      throw StateError('Review the installed archive before confirming it.');
    }
    final plan = FileOperationPlan(
      source: review.source,
      destination: review.destination,
      targetDirectory: job.targetDirectory,
      options: job.options,
      entries: [
        for (final entry in job.entries)
          FileOperationEntry(entry.source, entry.destination)
            ..recovery = Map.of(entry.recovery),
      ],
      errors: const [],
    );
    await _enqueueArchiveJob<ArchiveCreationResult>(
      id: job.id,
      plan: plan,
      recoveryJobId: job.id,
      onPublished: onCreated,
      execute: (handle) async {
        final fresh = await const ArchiveJobRecoveryService().prepareCreation(
          _journal.job(job.id)!,
          source: review.source,
          destination: review.destination,
          control: handle.control,
        );
        if (!fresh.alreadyPublished) {
          throw StateError('The reviewed archive output is no longer present.');
        }
        return fresh.result!;
      },
    );
  }

  /// The journal is flushed before a queue item can mutate storage. Recovery
  /// reuses the same stable entry indices and never auto-retries a partial job.
  Future<void> runFileOperation(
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
    await ready;
    if (recoveryError != null) throw StateError(recoveryError!);
    if (!plan.canExecute && (recoveryJobId == null || plan.errors.isNotEmpty)) {
      throw StateError('Review a valid operation plan first.');
    }
    if (_disposed) throw StateError('The transfer queue is closed.');
    final id = recoveryJobId ?? 'commander_${const Uuid().v4()}';
    if (isJobLive(id)) throw StateError('This transfer is already queued.');
    // Admission is synchronous, before any plan/journal await. A second
    // recovery cannot replace the live owner's controls or durable entries.
    try {
      await _journal.runExclusiveOperation(
        id,
        () => _runAdmittedFileOperation(
          id,
          plan,
          control: control,
          resolveConflict: resolveConflict,
          resolveDetailedConflict: resolveDetailedConflict,
          onProgress: onProgress,
          onEntryComplete: onEntryComplete,
          onQueued: onQueued,
          onAdmitted: onAdmitted,
          recoveryJobId: recoveryJobId,
          priority: priority,
          notBefore: notBefore,
        ),
      );
    } finally {
      notifyListeners();
    }
  }

  Future<void> refreshExistingPanels() async {
    try {
      final remotePanels = <PanelNotifier>[];
      final localPanels = <PanelNotifier>[];
      final listings = <RemoteDirectoryListings>{};
      for (final side in PanelSide.values) {
        if (_ref.exists(panelProvider(side))) {
          final panel = _ref.read(panelProvider(side));
          if (panel.directorySource case RemotePanelSource(:final client)) {
            remotePanels.add(panel);
            listings.add(RemoteDirectoryListings.forClient(client));
          } else {
            localPanels.add(panel);
          }
        }
      }
      for (final listing in listings) {
        listing.invalidate();
      }
      await Future.wait([
        for (final panel in remotePanels) panel.refresh(),
        // Local panes still share one mutable LocalFileService path.
        () async {
          for (final panel in localPanels) {
            if (_disposed) return;
            await panel.refresh();
          }
        }(),
      ]);
    } catch (error) {
      _log.warn('Refreshing panels after transfer failed', error);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final id in _archiveWorkspaces.keys.toList()) {
      if (!isJobLive(id)) {
        unawaited(_archiveWorkspaces.remove(id)!.close());
      }
    }
    for (final control in [..._fileOperationControls.values]) {
      control.cancel();
    }
    for (final subscription in _controlSubscriptions.values) {
      unawaited(subscription.cancel());
    }
    _controlSubscriptions.clear();
    _queue.dispose();
    _pendingTasks = const [];
    _firstPendingTask.clear();
    _activeOperations.clear();
    super.dispose();
  }
}

final transferProvider = ChangeNotifierProvider<TransferNotifier>((ref) {
  return TransferNotifier(ref);
});
