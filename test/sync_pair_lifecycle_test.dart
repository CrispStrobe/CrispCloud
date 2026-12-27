import 'dart:async';
import 'dart:io';

import 'package:crisp_cloud/models/transfer_job.dart';
import 'package:crisp_cloud/services/background_sync_service.dart';
import 'package:crisp_cloud/services/background_transfer_journal.dart';
import 'package:crisp_cloud/services/placeholder_service.dart';
import 'package:crisp_cloud/services/sync_database.dart';
import 'package:crisp_cloud/services/sync_engine.dart';
import 'package:crisp_cloud/services/sync_offline_service.dart';
import 'package:crisp_cloud/services/transfer_journal.dart';
import 'package:crisp_cloud/services/transfer_journal_storage.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/sync_checkpoint_journal.dart';
import 'support/sync_test_binding.dart';
import 'support/workflow_fake_client.dart';

class _Cloud extends WorkflowFakeClient {
  Stream<List<int>>? stalled;
  Future<void> Function()? onRead;
  Object? failure;

  @override
  Stream<List<int>> downloadStream(
    String path, {
    Function(int, int)? onProgress,
  }) async* {
    final callback = onRead;
    onRead = null;
    await callback?.call();
    yield* stalled ?? super.downloadStream(path);
  }

  @override
  Future<void> uploadStream(
    Stream<List<int>> dataStream,
    int length,
    String fileName,
    String targetPath, {
    Function(int, int)? onProgress,
  }) async {
    if (failure != null) throw failure!;
    await super.uploadStream(dataStream, length, fileName, targetPath);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late SyncDatabase db;
  late _Cloud cloud;
  late SyncPair pair;
  late MemoryTransferJournalStorage store;
  late SyncCheckpointJournal journal;
  late SyncEngine engine;
  late File local;
  const remote = '/docs/a.txt';

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sync-lifecycle-');
    addTearDown(() => root.delete(recursive: true));
    db = SyncDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    cloud = _Cloud()..directories.add('/docs');
    final id = await db.insertPair(
      SyncPairsCompanion.insert(
        name: 'Upload',
        localPath: root.path,
        remotePath: '/docs',
        provider: 'sftp',
        conflictPolicy: const Value('manual'),
      ),
    );
    pair = await bindTestPair(db, await db.getPair(id), cloud);
    local = File(p.join(root.path, 'a.txt'));
    store = MemoryTransferJournalStorage();
    journal = SyncCheckpointJournal(store);
    engine = SyncEngine(db, journal: journal);
  });

  Future<void> edit(SyncPairsCompanion changes) async {
    await (db.update(
      db.syncPairs,
    )..where((t) => t.id.equals(pair.id))).write(changes);
  }

  Future<void> rebind() async {
    final refreshed = await bindTestPair(db, pair, cloud);
    expect(refreshed.sourceBinding, isNot(pair.sourceBinding));
  }

  for (final (label, change) in [
    ('direction', const SyncPairsCompanion(direction: Value('downloadOnly'))),
    ('disabled schedule', const SyncPairsCompanion(enabled: Value(false))),
    (
      'conflict policy',
      const SyncPairsCompanion(conflictPolicy: Value('remoteWins')),
    ),
    (
      'exclude filter',
      const SyncPairsCompanion(excludePatterns: Value('*.txt')),
    ),
    (
      'include filter',
      const SyncPairsCompanion(includePatterns: Value('*.bin')),
    ),
    (
      'placeholder policy',
      const SyncPairsCompanion(usePlaceholders: Value(true)),
    ),
    ('provider', const SyncPairsCompanion(provider: Value('webdav'))),
  ]) {
    test('a change to $label invalidates a reviewed plan', () async {
      await local.writeAsString('local');
      final plan = await engine.planPair(pair, cloud);
      await edit(change);
      final result = await engine.executePlan(plan);
      expect(result.errors, 1);
      expect(result.failureDetails.single.cause, isA<StateError>());
      expect(cloud.writes, isEmpty);
      expect(journal.jobs, isEmpty);
      expect(await db.getEntriesForPair(pair.id), isEmpty);
      expect((await db.getPair(pair.id)).lastSyncAt, isNull);
    });
  }

  for (final (label, change) in [
    ('direction', const SyncPairsCompanion(direction: Value('unknown'))),
    ('policy', const SyncPairsCompanion(conflictPolicy: Value('unknown'))),
  ]) {
    test('an unsupported $label stops sync before any writes', () async {
      await local.writeAsString('local');
      await edit(change);
      final saved = await db.getPair(pair.id);
      await expectLater(engine.syncPair(saved, cloud), throwsArgumentError);
      expect(cloud.writes, isEmpty);
      expect(journal.jobs, isEmpty);
      expect((await db.getPair(pair.id)).lastSyncAt, isNull);
    });
  }

  test('renaming a pair preserves the reviewed transfer', () async {
    await local.writeAsString('local');
    final plan = await engine.planPair(pair, cloud);
    await edit(const SyncPairsCompanion(name: Value('New name')));
    final result = await engine.executePlan(plan);
    expect(result.uploaded, 1);
    expect(cloud.files[remote], 'local'.codeUnits);
    expect((await db.getPair(pair.id)).name, 'New name');
  });

  for (final phase in ['uploading', 'backingUp', 'committing', 'committed']) {
    test('rebind at $phase never populates the new baseline', () async {
      await local.writeAsString('local');
      cloud.put(remote, 'older'.codeUnits);
      final plan = await engine.planPair(pair, cloud);
      journal
        ..phase = phase
        ..onCheckpoint = rebind;
      final result = await engine.executePlan(
        plan,
        decisions: {'a.txt': SyncActionType.upload},
      );
      expect(journal.onCheckpoint, isNull);
      expect(result.errors, 1);
      expect(result.cancelled, isFalse);
      expect(await db.getEntriesForPair(pair.id), isEmpty);
      expect((await db.getPair(pair.id)).lastSyncAt, isNull);
      expect(cloud.files.keys, [remote]);
      final published = phase == 'committed';
      expect(cloud.files[remote], (published ? 'local' : 'older').codeUnits);
      expect(
        journal.jobs.single.status,
        published ? TransferJobStatus.completed : TransferJobStatus.failed,
      );
    });
  }

  test('an offline delete checks the pair again after digest reads', () async {
    cloud.put(remote, 'original'.codeUnits);
    final offline = SyncOfflineService(db, journal: journal);
    await offline.enqueue(pairId: pair.id, operation: 'delete', path: 'a.txt');
    final queued = (await db.getPendingOfflineOps(pair.id)).single;
    cloud.onRead = rebind;
    await expectLater(offline.execute(queued, pair, cloud), throwsStateError);
    expect(cloud.files[remote], 'original'.codeUnits);
    expect((await db.getPendingOfflineOps(pair.id)).single.completed, isFalse);
  });

  test('a stalled offline read surfaces a failed account check', () async {
    cloud.put(remote, 'original'.codeUnits);
    final offline = SyncOfflineService(db, journal: journal);
    await offline.enqueue(pairId: pair.id, operation: 'delete', path: 'a.txt');
    final queued = (await db.getPendingOfflineOps(pair.id)).single;
    final failure = StateError('Account disconnected');
    var disconnected = false;
    final stalled = StreamController<List<int>>(
      onListen: () => disconnected = true,
    );
    cloud.stalled = stalled.stream;
    await expectLater(
      offline
          .execute(
            queued,
            pair,
            cloud,
            isCurrent: () {
              if (disconnected) throw failure;
              return true;
            },
          )
          .timeout(const Duration(seconds: 5)),
      throwsA(same(failure)),
    );
    await stalled.close();
    expect(cloud.files[remote], 'original'.codeUnits);
    expect((await db.getPendingOfflineOps(pair.id)).single.completed, isFalse);
  });

  test('automatic eviction only frees files for enabled pairs', () async {
    await local.writeAsString('local');
    expect((await engine.syncPair(pair, cloud)).uploaded, 1);
    await local.setLastAccessed(
      DateTime.now().subtract(const Duration(days: 45)),
    );
    await edit(
      const SyncPairsCompanion(
        usePlaceholders: Value(true),
        enabled: Value(false),
      ),
    );
    final placeholders = PlaceholderService(db, journal: journal);
    expect(await placeholders.autoEvict(1, db, client: cloud), 0);
    expect(await local.exists(), isTrue);
    await edit(const SyncPairsCompanion(enabled: Value(true)));
    expect(await placeholders.autoEvict(1, db, client: cloud), 1);
    expect(await local.exists(), isFalse);
    expect(await placeholders.isFilePlaceholder(pair.id, 'a.txt'), isTrue);
    expect(cloud.files[remote], 'local'.codeUnits);
  });

  test('a rebind at local publication retains the placeholder', () async {
    cloud.put(remote, 'original'.codeUnits);
    final placeholders = PlaceholderService(db, journal: journal);
    await placeholders.createPlaceholder(
      pairId: pair.id,
      localBasePath: root.path,
      relativePath: 'a.txt',
      remotePath: remote,
      provider: pair.provider,
      sizeBytes: 8,
    );
    final stub = File(PlaceholderService.placeholderName(local.path));
    final original = await stub.readAsString();
    journal
      ..phase = 'committing'
      ..onCheckpoint = rebind;
    await expectLater(
      placeholders.hydrate(
        pairId: pair.id,
        localBasePath: root.path,
        relativePath: 'a.txt',
        client: cloud,
      ),
      throwsStateError,
    );
    expect(journal.onCheckpoint, isNull);
    expect(await local.exists(), isFalse);
    expect(await stub.readAsString(), original);
    expect(await db.getEntriesForPair(pair.id), isEmpty);
  });

  test(
    'lost authentication interrupts a stalled read and reports failure',
    () async {
      cloud.put(remote, 'original'.codeUnits);
      final plan = await engine.planPair(pair, cloud);
      final stalled = StreamController<List<int>>(
        onListen: () => cloud.current = false,
      );
      cloud.stalled = stalled.stream;
      final result = await engine
          .executePlan(plan)
          .timeout(const Duration(seconds: 5));
      await stalled.close();
      expect(result.cancelled, isFalse);
      expect(result.errors, 1);
      expect(result.errorMessages.single, contains('source changed'));
      expect(await local.exists(), isFalse);
      expect((await db.getPair(pair.id)).lastSyncAt, isNull);
    },
  );

  test(
    'an upload failure retains the provider cause and one terminal state',
    () async {
      await local.writeAsString('local');
      final failure = cloud.failure = Exception('fixture upload refused');
      final result = await engine.syncPair(pair, cloud);
      expect(result.failureDetails.single.cause, same(failure));
      expect(journal.jobs.single.status, TransferJobStatus.failed);
      expect(
        store.lines
            .map(decodeTransferEvent)
            .where((e) => e['kind'] == 'state' && e['status'] == 'failed'),
        hasLength(1),
      );
    },
  );

  test(
    'a failed background journal close is reported to the scheduler',
    () async {
      final notices = <int>[];
      final succeeded = await BackgroundSyncService.executeBackgroundTask(
        databaseFactory: () => db,
        clientFactory: (_) async => cloud,
        journalFactory: () async => BackgroundTransferJournalRun(
          journal: journal,
          directoryPath: root.path,
          close: () async => throw StateError('Cannot drain journal'),
        ),
        notificationSender: ({
          required id,
          required title,
          required body,
          required channelId,
          required channelName,
        }) async => notices.add(id),
      );
      expect(succeeded, isFalse);
      expect(notices, [1002]);
      expect(cloud.current, isFalse);
    },
  );
}
