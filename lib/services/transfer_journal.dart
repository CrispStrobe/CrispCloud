import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/transfer_job.dart';
import '../utils/async_lock.dart';
import 'file_operation_service.dart';
import 'transfer_journal_storage.dart';
import 'transfer_journal_storage_web.dart'
    if (dart.library.io) 'transfer_journal_storage_io.dart'
    as platform;

/// Small append-only entry checkpoints avoid rewriting a large plan after
/// every file. Loading replays exactly the records flushed before interruption.
class TransferJournal {
  TransferJournal(this.storage, {this.beforeTailRepair});
  final TransferJournalStorage storage;

  /// A background importer must durably flag the run for review before the
  /// damaged tail disappears from the primary log.
  final Future<void> Function()? beforeTailRepair;
  final AsyncLock _lock = AsyncLock();
  final Map<String, TransferJobRecord> _jobs = {};
  final Set<String> _imported = {};
  final List<String> warnings = [];
  Future<void>? _initializing;
  int _sequence = 0;
  bool _writesClosed = false;
  int _pendingWrites = 0;
  Completer<void>? _writesDrained;
  bool _reloadAfterFailure = false;
  final Set<String> _activeOperations = {};

  bool isOperationActive(String id) => _activeOperations.contains(id);

  /// Admit one owner before its first await. Operation-specific recovery uses
  /// this gate across service instances sharing the foreground journal.
  Future<T> runExclusiveOperation<T>(
    String id,
    Future<T> Function() operation,
  ) {
    if (!_activeOperations.add(id)) {
      return Future<T>.error(StateError('This operation is already active.'));
    }
    return Future<T>.sync(operation).whenComplete(() {
      _activeOperations.remove(id);
    });
  }

  List<TransferJobRecord> get jobs =>
      _jobs.values.toList()..sort((a, b) => b.created.compareTo(a.created));
  TransferJobRecord? job(String id) => _jobs[id];
  Future<void> initialize() => _initializing ??= _load();
  Future<void> flushPending() => _pendingWrites == 0
      ? Future<void>.value()
      : (_writesDrained ??= Completer<void>()).future;

  /// Stop accepting writes synchronously and wait for every admitted mutation,
  /// including calls still awaiting initialization or their place in the lock.
  /// A leased writer must finish this before releasing its OS lease.
  Future<void> closeWrites() {
    _writesClosed = true;
    return flushPending();
  }

  Future<T> _mutate<T>(Future<T> Function() action) {
    if (_writesClosed) {
      return Future<T>.error(StateError('The transfer journal has closed.'));
    }
    // Admission happens before the first await. A lock sentinel alone could
    // overtake a public method that is still awaiting initialize().
    _pendingWrites++;
    return Future<T>.sync(() async {
      await initialize();
      return _lock.synchronized(() async {
        if (_reloadAfterFailure) {
          // An append/replace can reach disk before its acknowledgement fails.
          // Reconcile the actual log before allocating another sequence or
          // retrying an import, preserving statuses of live foreground jobs.
          await _load(
            liveJobs: {
              for (final job in _jobs.values)
                if (_activeStatus(job.status)) job.id,
            },
          );
          _reloadAfterFailure = false;
        }
        try {
          return await action();
        } catch (_) {
          _reloadAfterFailure = true;
          rethrow;
        }
      });
    }).whenComplete(() {
      _pendingWrites--;
      if (_pendingWrites == 0) {
        _writesDrained?.complete();
        _writesDrained = null;
      }
    });
  }

  static bool _activeStatus(TransferJobStatus status) => const [
    TransferJobStatus.running,
    TransferJobStatus.queued,
    TransferJobStatus.paused,
  ].contains(status);

  Future<void> _load({Set<String> liveJobs = const {}}) async {
    final lines = await storage.readLines();
    // Keep the last known state visible until the entire log is accepted.
    final jobs = <String, TransferJobRecord>{};
    final imported = <String>{};
    var sequence = 0;
    for (var i = 0; i < lines.length; i++) {
      final Object? envelope;
      try {
        envelope = jsonDecode(lines[i]);
      } on FormatException {
        // Only a torn outer JSON record is repairable. A complete checkpoint
        // with an unknown schema, checksum error or gap must stay untouched.
        if (i != lines.length - 1 || !storage.hasUnterminatedTail) rethrow;
        await beforeTailRepair?.call();
        await storage.rewrite(lines.sublist(0, i));
        warnings.add(
          'An incomplete last checkpoint was retained in the previous journal.',
        );
        break;
      }
      final event = _decodeEnvelope(envelope);
      if (event['sequence'] != sequence + 1) {
        throw const FormatException(
          'Transfer journal event sequence is inconsistent.',
        );
      }
      _prepareEvent(event, jobs, imported)();
      sequence++;
    }
    _jobs
      ..clear()
      ..addAll(jobs);
    _imported
      ..clear()
      ..addAll(imported);
    _sequence = sequence;
    // A prior process cannot still be running these closures. Review and bind
    // real accounts before resuming; startup never starts destructive work.
    for (final job in _jobs.values) {
      if (job.ready && job.entries.length != job.expectedEntries) {
        job.ready = false;
        job.status = TransferJobStatus.failed;
        job.message =
            'The saved plan is incomplete. Retained entries require review.';
        warnings.add('Transfer ${job.id} is missing saved plan entries.');
      }
      if (_activeStatus(job.status) && !liveJobs.contains(job.id)) {
        job.status = TransferJobStatus.interrupted;
        job.message = 'Interrupted. Review the saved plan to resume.';
      }
    }
  }

  Future<void> _append(Map<String, dynamic> values) async {
    final event = {'version': 1, 'sequence': _sequence + 1, ...values};
    final commit = _prepareEvent(event, _jobs, _imported);
    await storage.append(encodeTransferEvent(event));
    commit();
    _sequence++;
  }

  /// Validate before writing. The returned change is applied only once the
  /// storage acknowledges the append, using the same rules as startup replay.
  static void Function() _prepareEvent(
    Map<String, dynamic> event,
    Map<String, TransferJobRecord> jobs,
    Set<String> imported,
  ) {
    if (event['version'] != 1) {
      throw const FormatException('Unsupported transfer journal version.');
    }
    final id = event['id'] as String;
    TransferJobRecord requireJob() =>
        jobs[id] ??
        (throw const FormatException('Transfer header is missing.'));

    switch (event['kind']) {
      case 'header':
        if (jobs.containsKey(id)) {
          throw const FormatException('Duplicate transfer identifier.');
        }
        final record = TransferJobRecord.fromHeaderJson(
          Map<String, dynamic>.from(event['job'] as Map),
        );
        if (record.id != id) {
          throw const FormatException('Mismatched transfer identifier.');
        }
        return () => jobs[id] = record;
      case 'entries':
        final job = requireJob();
        var count = job.entries.length;
        final entries = <TransferEntryRecord>[];
        for (final value in event['entries'] as List) {
          final entry = TransferEntryRecord.fromJson(
            Map<String, dynamic>.from(value as Map),
          );
          if (entry.index > count || entry.index >= job.expectedEntries) {
            throw const FormatException(
              'Transfer entries are incomplete or out of order.',
            );
          }
          if (entry.index == count) count++;
          entries.add(entry);
        }
        return () {
          for (final entry in entries) {
            if (entry.index == job.entries.length) {
              job.entries.add(entry);
            } else {
              job.entries[entry.index] = entry;
            }
          }
        };
      case 'state':
        final job = requireJob();
        final status = TransferJobStatus.values.byName(
          event['status'] as String,
        );
        final updated = DateTime.parse(event['updated'] as String);
        final message = event['message'] as String?;
        final priority = event['priority'] as int?;
        final queueOrder = event['queueOrder'] as int?;
        final ready = event['ready'] == true;
        if (ready && job.entries.length != job.expectedEntries) {
          throw const FormatException(
            'The persisted transfer plan is incomplete.',
          );
        }
        return () {
          job.status = status;
          job.updated = updated;
          job.message = message;
          job.priority = priority ?? job.priority;
          job.queueOrder = queueOrder ?? job.queueOrder;
          if (ready) job.ready = true;
        };
      case 'queue':
        final job = requireJob();
        final priority = event['priority'] as int?;
        final queueOrder = event['queueOrder'] as int?;
        final scheduledAt = event['scheduledAt'] == null
            ? null
            : DateTime.parse(event['scheduledAt'] as String).toUtc();
        return () {
          job.priority = priority ?? job.priority;
          job.queueOrder = queueOrder ?? job.queueOrder;
          if (event.containsKey('scheduledAt')) job.scheduledAt = scheduledAt;
        };
      case 'options':
        final job = requireJob();
        final options = FileOperationOptions.fromJson(
          Map<String, dynamic>.from(event['options'] as Map),
        );
        return () => job.options = options;
      case 'dismiss':
        return () {
          jobs.remove(id);
          // A receipt can fail after the final import state was flushed.
          // Dismissal must still prevent rediscovery after compaction.
          if (RegExp(r'^bg_[a-f0-9]{64}$').hasMatch(id)) imported.add(id);
        };
      case 'imported':
        return () => imported.add(id);
      default:
        throw const FormatException('Unknown transfer journal event.');
    }
  }

  Future<TransferJobRecord> create(
    String id,
    FileOperationPlan plan, {
    int priority = 0,
    DateTime? scheduledAt,
  }) async {
    return _mutate(() async {
      final now = DateTime.now().toUtc();
      final record = TransferJobRecord(
        id: id,
        created: now,
        source: plan.source.storageReference,
        destination: plan.destination.storageReference,
        sourceLabel: plan.source.label,
        destinationLabel: plan.destination.label,
        targetDirectory: plan.targetDirectory,
        options: plan.options,
        protectedDestinationPaths: plan.protectedDestinationPaths,
        expectedEntries: plan.entries.length,
        priority: priority,
        scheduledAt: scheduledAt?.toUtc(),
        queueOrder: now.microsecondsSinceEpoch,
        canRecover:
            plan.source.canRecover &&
            plan.destination.canRecover &&
            plan.source.storageReference != null &&
            plan.destination.storageReference != null,
      );
      await _append({'kind': 'header', 'id': id, 'job': record.toHeaderJson()});
      await _saveEntries(id, plan.entries);
      await _append({
        'kind': 'state',
        'id': id,
        'status': TransferJobStatus.queued.name,
        'updated': now.toIso8601String(),
        'ready': true,
      });
      return _jobs[id]!;
    });
  }

  TransferEntryRecord snapshot(
    FileOperationEntry entry,
    int index, {
    String? phase,
  }) => TransferEntryRecord(
    index: index,
    source: entry.source,
    destination: entry.destination,
    existing: entry.existing,
    outcome: entry.outcome,
    phase: phase ?? entry.recovery?['phase'] as String? ?? entry.outcome.name,
    message: entry.message,
    recovery: Map.of(entry.recovery ?? const {}),
  );

  Future<void> _saveEntries(String id, List<FileOperationEntry> entries) async {
    for (var start = 0; start < entries.length; start += 128) {
      final end = (start + 128).clamp(0, entries.length);
      await _append({
        'kind': 'entries',
        'id': id,
        'entries': [
          for (var i = start; i < end; i++) snapshot(entries[i], i).toJson(),
        ],
      });
    }
  }

  Future<void> saveEntries(String id, List<FileOperationEntry> entries) async {
    return _mutate(() => _saveEntries(id, entries));
  }

  Future<void> checkpoint(
    String id,
    int index,
    FileOperationEntry entry,
    String phase,
  ) async {
    return _mutate(
      () => _append({
        'kind': 'entries',
        'id': id,
        'entries': [snapshot(entry, index, phase: phase).toJson()],
      }),
    );
  }

  Future<void> checkpointMoveBatch(
    String id,
    List<(int, FileOperationEntry, String)> changes,
  ) => _mutate(() async {
    for (var start = 0; start < changes.length; start += 128) {
      final end = (start + 128).clamp(0, changes.length);
      await _append({
        'kind': 'entries',
        'id': id,
        'entries': [
          for (final (index, entry, phase) in changes.getRange(start, end))
            snapshot(entry, index, phase: phase).toJson(),
        ],
      });
    }
  });

  Future<void> updateQueue(
    String id, {
    int? priority,
    int? queueOrder,
    DateTime? scheduledAt,
    bool clearScheduledAt = false,
  }) async {
    if (scheduledAt != null && clearScheduledAt) {
      throw ArgumentError('A schedule cannot be set and cleared together.');
    }
    return _mutate(
      () => _append({
        'kind': 'queue',
        'id': id,
        'priority': priority,
        'queueOrder': queueOrder,
        if (scheduledAt != null || clearScheduledAt)
          'scheduledAt': scheduledAt?.toUtc().toIso8601String(),
      }),
    );
  }

  Future<void> saveReviewedOptions(
    String id,
    FileOperationOptions options,
  ) async {
    return _mutate(
      () => _append({'kind': 'options', 'id': id, 'options': options.toJson()}),
    );
  }

  Future<void> setStatus(
    String id,
    TransferJobStatus status, {
    String? message,
    int? priority,
    int? queueOrder,
    Set<TransferJobStatus>? onlyIf,
  }) async {
    return _mutate(() async {
      if (onlyIf != null && !onlyIf.contains(_jobs[id]?.status)) return;
      await _append({
        'kind': 'state',
        'id': id,
        'status': status.name,
        'message': message,
        'priority': priority,
        'queueOrder': queueOrder,
        'updated': DateTime.now().toUtc().toIso8601String(),
      });
    });
  }

  /// A stopped background writer imports through this instance's normal lock
  /// and sequence allocator. Import receipts survive compaction and dismissal,
  /// so rediscovery cannot resurrect dismissed jobs or replace resumed state.
  Future<bool> importRecord(
    TransferJobRecord source, {
    required String importedId,
  }) async {
    if (!RegExp(r'^bg_[a-f0-9]{64}$').hasMatch(importedId)) {
      throw const FormatException('Invalid imported transfer identifier.');
    }
    return _mutate(() async {
      if (_imported.contains(importedId)) return false;
      final existing = _jobs[importedId];
      if (existing != null &&
          (existing.created != source.created ||
              existing.expectedEntries != source.expectedEntries ||
              existing.targetDirectory != source.targetDirectory ||
              jsonEncode(existing.source?.toJson()) !=
                  jsonEncode(source.source?.toJson()) ||
              jsonEncode(existing.destination?.toJson()) !=
                  jsonEncode(source.destination?.toJson()))) {
        throw StateError('A background import conflicts with an existing job.');
      }
      if (existing == null) {
        final header = source.toHeaderJson()
          ..['id'] = importedId
          ..['ready'] = false
          ..['status'] = TransferJobStatus.preparing.name;
        await _append({'kind': 'header', 'id': importedId, 'job': header});
      }
      // A prior import may have flushed its final state before the receipt
      // failed. Never replace progress that could already have been reviewed.
      if (existing?.ready != true) {
        // A stopped run is immutable. A retry may finish an incomplete
        // import, but cannot replace evidence already saved in the foreground.
        final savedCount = existing?.entries.length ?? 0;
        if (existing != null) {
          if (savedCount > source.entries.length ||
              existing.canRecover != source.canRecover ||
              jsonEncode(existing.options.toJson()) !=
                  jsonEncode(source.options.toJson()) ||
              jsonEncode(existing.protectedDestinationPaths) !=
                  jsonEncode(source.protectedDestinationPaths)) {
            throw StateError('The background plan changed during import.');
          }
          for (var i = 0; i < savedCount; i++) {
            if (jsonEncode(existing.entries[i].toJson()) !=
                jsonEncode(source.entries[i].toJson())) {
              throw StateError(
                'Background transfer entry $i changed during import.',
              );
            }
          }
        }
        for (
          var start = savedCount;
          start < source.entries.length;
          start += 128
        ) {
          final end = (start + 128).clamp(0, source.entries.length);
          await _append({
            'kind': 'entries',
            'id': importedId,
            'entries': [
              for (var i = start; i < end; i++) source.entries[i].toJson(),
            ],
          });
        }
        final ready =
            source.ready && source.entries.length == source.expectedEntries;
        final stoppedStatus =
            const [
              TransferJobStatus.running,
              TransferJobStatus.queued,
              TransferJobStatus.paused,
            ].contains(source.status)
            ? TransferJobStatus.interrupted
            : source.status;
        await _append({
          'kind': 'state',
          'id': importedId,
          'status': (ready ? stoppedStatus : TransferJobStatus.failed).name,
          'updated': source.updated.toUtc().toIso8601String(),
          'ready': ready,
          'message': ready ? source.message : 'The background plan was not completely saved. Review retained evidence.',
        });
      }
      await _append({'kind': 'imported', 'id': importedId});
      return true;
    });
  }

  /// Explicit history maintenance keeps the write-ahead log bounded without
  /// losing any unfinished entry or replacing it with a summary.
  Future<void> compact() async {
    return _mutate(() async {
      var sequence = 0;
      final lines = <String>[];
      void add(Map<String, dynamic> event) {
        lines.add(
          encodeTransferEvent({'version': 1, 'sequence': ++sequence, ...event}),
        );
      }

      for (final job in _jobs.values) {
        add({
          'kind': 'header',
          'id': job.id,
          'job': {...job.toHeaderJson(), 'ready': false},
        });
        for (var start = 0; start < job.entries.length; start += 128) {
          final end = (start + 128).clamp(0, job.entries.length);
          add({
            'kind': 'entries',
            'id': job.id,
            'entries': [
              for (var i = start; i < end; i++) job.entries[i].toJson(),
            ],
          });
        }
        if (job.ready) {
          add({
            'kind': 'state',
            'id': job.id,
            'status': job.status.name,
            'updated': job.updated.toUtc().toIso8601String(),
            'ready': true,
            'message': job.message,
          });
        }
      }
      for (final id in _imported) {
        add({'kind': 'imported', 'id': id});
      }
      await storage.rewrite(lines);
      _sequence = sequence;
    });
  }

  Future<void> dismiss(String id) async {
    return _mutate(() => _append({'kind': 'dismiss', 'id': id}));
  }
}

String encodeTransferEvent(Map<String, dynamic> event) {
  final payload = jsonEncode(event);
  return jsonEncode({
    'payload': payload,
    'sha256': sha256.convert(utf8.encode(payload)).toString(),
  });
}

Map<String, dynamic> decodeTransferEvent(String line) =>
    _decodeEnvelope(jsonDecode(line));

Map<String, dynamic> _decodeEnvelope(Object? envelope) {
  if (envelope is! Map || envelope['payload'] is! String) {
    throw const FormatException('Invalid transfer checkpoint envelope.');
  }
  final payload = envelope['payload'] as String;
  if (envelope['sha256'] != sha256.convert(utf8.encode(payload)).toString()) {
    throw const FormatException('Transfer checkpoint checksum mismatch.');
  }
  return Map<String, dynamic>.from(jsonDecode(payload) as Map);
}

final transferJournalProvider = Provider<TransferJournal>(
  (ref) => TransferJournal(platform.createTransferJournalStorage()),
);
