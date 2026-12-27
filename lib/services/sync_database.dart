// lib/services/sync_database.dart
//
// SQLite database for sync metadata using drift.
// Stores sync pairs (local ↔ remote mappings) and per-file sync state
// (hash, modification time, sync status) for change detection and
// conflict resolution.
//
// Uses drift's "manager" API with typed tables for compile-time safety.

import 'package:drift/drift.dart';

import 'sync_database_connection.dart';

part 'sync_database.g.dart';

// --- Enums stored as text ---

/// How to resolve conflicts when both sides changed.
enum ConflictPolicy { newestWins, localWins, remoteWins, keepBoth, manual }

/// Current sync status of a file entry.
enum SyncStatus {
  synced,
  localModified,
  remoteModified,
  conflict,
  pendingUpload,
  pendingDownload,
  error,
  placeholder,
}

/// Direction of sync.
enum SyncDirection { twoWay, uploadOnly, downloadOnly }

/// The saved configuration that authorizes a plan or a watched change.
/// Renames and timestamp updates preserve the existing work.
extension SyncPairSettings on SyncPair {
  bool hasSameSyncSettings(SyncPair pair) =>
      id == pair.id &&
      sourceBinding == pair.sourceBinding &&
      localPath == pair.localPath &&
      remotePath == pair.remotePath &&
      provider == pair.provider &&
      enabled == pair.enabled &&
      direction == pair.direction &&
      conflictPolicy == pair.conflictPolicy &&
      includePatterns == pair.includePatterns &&
      excludePatterns == pair.excludePatterns &&
      usePlaceholders == pair.usePlaceholders;
}

// --- Tables ---

/// A sync pair defines a mapping between a local folder and a remote folder.
class SyncPairs extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withLength(min: 1, max: 255)();
  TextColumn get localPath => text()();
  TextColumn get remotePath => text()();
  TextColumn get provider => text()(); // CloudProvider.name
  /// Versioned local installation + remote account/root references. Legacy
  /// rows remain unbound until the user explicitly reviews their sources.
  TextColumn get sourceBinding => text().nullable()();
  TextColumn get conflictPolicy =>
      text().withDefault(const Constant('newestWins'))();
  TextColumn get direction => text().withDefault(const Constant('twoWay'))();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  DateTimeColumn get lastSyncAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  /// Comma-separated glob patterns to include (empty = include all).
  /// Example: "*.dart,*.yaml,lib/**"
  TextColumn get includePatterns => text().withDefault(const Constant(''))();

  /// Comma-separated glob patterns to exclude.
  /// Example: ".git/**,*.tmp,node_modules/**"
  TextColumn get excludePatterns => text().withDefault(const Constant(''))();

  /// When true, new remote files are created as lightweight placeholders
  /// instead of being fully downloaded. Users can hydrate on demand.
  BoolColumn get usePlaceholders =>
      boolean().withDefault(const Constant(false))();
}

/// Per-file sync state within a sync pair.
class SyncEntries extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get pairId => integer().references(SyncPairs, #id)();
  TextColumn get relativePath => text()(); // relative to sync pair root
  TextColumn get localHash => text().nullable()(); // MD5 or SHA-256
  TextColumn get remoteHash => text().nullable()();
  DateTimeColumn get localModified => dateTime().nullable()();
  DateTimeColumn get remoteModified => dateTime().nullable()();
  IntColumn get localSize => integer().withDefault(const Constant(0))();
  IntColumn get remoteSize => integer().withDefault(const Constant(0))();
  TextColumn get status => text().withDefault(const Constant('synced'))();
  TextColumn get error => text().nullable()();
  BoolColumn get isFolder => boolean().withDefault(const Constant(false))();
  DateTimeColumn get lastSyncAt => dateTime().nullable()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {pairId, relativePath},
  ];
}

/// Queued operations for offline mode — replayed on reconnect.
@DataClassName('OfflineQueueEntry')
class OfflineQueue extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get pairId => integer().references(SyncPairs, #id)();
  TextColumn get operation =>
      text()(); // upload, download, delete, rename, move
  TextColumn get path => text()();
  TextColumn get targetPath => text().nullable()(); // for move/rename
  /// Exact binding in effect when queued; never inherited after a rebind.
  TextColumn get sourceBinding => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  BoolColumn get completed => boolean().withDefault(const Constant(false))();
  TextColumn get error => text().nullable()();
}

@DriftDatabase(tables: [SyncPairs, SyncEntries, OfflineQueue])
class SyncDatabase extends _$SyncDatabase {
  SyncDatabase() : super(openSyncDatabase());

  /// For testing: inject a custom executor.
  SyncDatabase.forTesting(super.e);

  @override
  int get schemaVersion => 4;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => m.createAll(),
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.addColumn(syncPairs, syncPairs.includePatterns);
        await m.addColumn(syncPairs, syncPairs.excludePatterns);
      }
      if (from < 3) {
        await m.addColumn(syncPairs, syncPairs.usePlaceholders);
      }
      if (from < 4) {
        await m.addColumn(syncPairs, syncPairs.sourceBinding);
        await m.addColumn(offlineQueue, offlineQueue.sourceBinding);
      }
    },
  );

  // --- SyncPair CRUD ---

  Future<List<SyncPair>> getAllPairs() => select(syncPairs).get();

  Future<List<SyncPair>> getEnabledPairs() =>
      (select(syncPairs)..where((t) => t.enabled.equals(true))).get();

  Future<SyncPair> getPair(int id) =>
      (select(syncPairs)..where((t) => t.id.equals(id))).getSingle();

  /// Ignore display names and timestamps. Only settings that affect the
  /// reviewed work, including a new binding to the same account, invalidate it.
  Future<void> assertPairUnchanged(SyncPair pair) async {
    if (!await _pairUnchanged(pair)) {
      throw StateError('The sync pair was rebound or changed. Compare again.');
    }
  }

  Future<bool> _pairUnchanged(SyncPair pair) async {
    final saved = await (select(
      syncPairs,
    )..where((t) => t.id.equals(pair.id))).getSingleOrNull();
    return saved?.hasSameSyncSettings(pair) ?? false;
  }

  /// Keep the check and metadata change in one SQLite transaction. A rebind
  /// must not inherit a baseline or error from a previous run.
  Future<T> writeForPair<T>(SyncPair pair, Future<T> Function() write) =>
      transaction(() async {
        await assertPairUnchanged(pair);
        return write();
      });

  Future<int> upsertReviewedEntry(SyncPair pair, SyncEntriesCompanion entry) {
    if (entry.pairId.value != pair.id) {
      throw ArgumentError('The sync entry belongs to a different pair.');
    }
    return writeForPair(pair, () => upsertEntry(entry));
  }

  Future<int> insertPair(SyncPairsCompanion pair) =>
      into(syncPairs).insert(pair);

  Future<bool> updatePair(SyncPairsCompanion pair) =>
      update(syncPairs).replace(pair);

  Future<int> deletePair(int id) => transaction(() async {
    await (delete(offlineQueue)..where((t) => t.pairId.equals(id))).go();
    await deleteEntriesForPair(id);
    return (delete(syncPairs)..where((t) => t.id.equals(id))).go();
  });

  /// Rebinding discards the old comparison baseline and leaves queued work
  /// visibly blocked under its original token instead of retargeting it.
  Future<void> rebindPair(int id, String sourceBinding) =>
      transaction(() async {
        await deleteEntriesForPair(id);
        await (update(syncPairs)..where((t) => t.id.equals(id))).write(
          SyncPairsCompanion(
            sourceBinding: Value(sourceBinding),
            lastSyncAt: const Value(null),
          ),
        );
        await (update(
          offlineQueue,
        )..where((t) => t.pairId.equals(id) & t.completed.equals(false))).write(
          const OfflineQueueCompanion(
            error: Value(
              'The sync pair was rebound. Review this queued operation and enqueue it again.',
            ),
          ),
        );
      });

  // --- SyncEntry CRUD ---

  Future<List<SyncEntry>> getEntriesForPair(int pairId) =>
      (select(syncEntries)..where((t) => t.pairId.equals(pairId))).get();

  Future<SyncEntry?> getEntry(int pairId, String relativePath) =>
      (select(syncEntries)..where(
            (t) =>
                t.pairId.equals(pairId) & t.relativePath.equals(relativePath),
          ))
          .getSingleOrNull();

  Future<int> upsertEntry(SyncEntriesCompanion entry) =>
      into(syncEntries).insert(
        entry,
        onConflict: DoUpdate(
          (_) => entry,
          target: [syncEntries.pairId, syncEntries.relativePath],
        ),
      );

  Future<int> deleteEntriesForPair(int pairId) =>
      (delete(syncEntries)..where((t) => t.pairId.equals(pairId))).go();

  Future<List<SyncEntry>> getConflicts(int pairId) => (select(
    syncEntries,
  )..where((t) => t.pairId.equals(pairId) & t.status.equals('conflict'))).get();

  Future<List<SyncEntry>> getPendingEntries(int pairId) =>
      (select(syncEntries)..where(
            (t) =>
                t.pairId.equals(pairId) &
                (t.status.equals('pendingUpload') |
                    t.status.equals('pendingDownload') |
                    t.status.equals('localModified') |
                    t.status.equals('remoteModified')),
          ))
          .get();

  // --- Offline Queue ---

  Future<int> enqueueOffline(OfflineQueueCompanion entry) =>
      into(offlineQueue).insert(entry);

  Future<List<OfflineQueueEntry>> getPendingOfflineOps(int pairId) =>
      (select(offlineQueue)
            ..where((t) => t.pairId.equals(pairId) & t.completed.equals(false))
            ..orderBy([
              (t) => OrderingTerm.asc(t.createdAt),
              (t) => OrderingTerm.asc(t.id),
            ]))
          .get();

  Future<bool> _isPending(SyncPair pair, OfflineQueueEntry op) async {
    if (op.completed ||
        op.pairId != pair.id ||
        op.sourceBinding == null ||
        op.sourceBinding != pair.sourceBinding) {
      return false;
    }
    final saved = await (select(
      offlineQueue,
    )..where((t) => t.id.equals(op.id))).getSingleOrNull();
    return saved == op;
  }

  Future<void> assertOfflinePending(SyncPair pair, OfflineQueueEntry op) async {
    await assertPairUnchanged(pair);
    if (!await _isPending(pair, op)) {
      throw StateError('The queued operation changed or is no longer pending.');
    }
  }

  /// Never let a late response replace a rebind warning or revive a completed
  /// operation. Only the exact row read at the start of replay can be settled.
  Future<void> completeOffline(
    SyncPair pair,
    OfflineQueueEntry op,
    void Function() check,
  ) => transaction(() async {
    await assertOfflinePending(pair, op);
    check();
    await markOfflineCompleted(op.id);
  });

  Future<void> recordOfflineFailure(
    SyncPair pair,
    OfflineQueueEntry op,
    Object error,
  ) => transaction(() async {
    if (!await _pairUnchanged(pair) || !await _isPending(pair, op)) return;
    await (update(offlineQueue)..where((t) => t.id.equals(op.id))).write(
      OfflineQueueCompanion(error: Value(error.toString())),
    );
  });

  Future<void> markOfflineCompleted(int id) =>
      (update(offlineQueue)..where((t) => t.id.equals(id))).write(
        const OfflineQueueCompanion(completed: Value(true), error: Value(null)),
      );

  Future<int> clearCompletedOffline() =>
      (delete(offlineQueue)..where((t) => t.completed.equals(true))).go();
}
