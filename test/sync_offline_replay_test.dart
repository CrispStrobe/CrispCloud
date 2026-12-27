import 'dart:io';

import 'package:crisp_cloud/providers/auth_provider.dart';
import 'package:crisp_cloud/providers/sync_provider.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/sync_database.dart';
import 'package:crisp_cloud/services/sync_offline_service.dart';
import 'package:crisp_cloud/services/transfer_journal.dart';
import 'package:crisp_cloud/services/transfer_journal_storage.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/sync_checkpoint_journal.dart';
import 'support/sync_test_binding.dart';
import 'support/workflow_fake_client.dart';

class _Client extends WorkflowFakeClient {
  Future<void> Function()? afterDelete;
  int listings = 0;

  @override
  Future<void> deletePath(String path) async {
    await super.deletePath(path);
    await afterDelete?.call();
  }

  @override
  Future<Map<String, dynamic>> listPath(String path) {
    listings++;
    return super.listPath(path);
  }
}

class _Auth extends ChangeNotifier implements AuthNotifier {
  _Auth(this.client);
  @override
  _Client client;
  @override
  CloudProvider get currentProvider => CloudProvider.sftp;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory local;
  late SyncDatabase db;
  late SyncPair pair;
  late _Client client;
  late SyncCheckpointJournal journal;
  late SyncOfflineService offline;

  setUp(() async {
    local = await Directory.systemTemp.createTemp('crisp-offline-');
    addTearDown(() => local.delete(recursive: true));
    db = SyncDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    client = _Client()..directories.add('/docs');
    final id = await db.insertPair(
      SyncPairsCompanion.insert(
        name: 'Reports',
        localPath: local.path,
        remotePath: '/docs',
        provider: 'sftp',
      ),
    );
    pair = await bindTestPair(db, await db.getPair(id), client);
    journal = SyncCheckpointJournal(MemoryTransferJournalStorage());
    offline = SyncOfflineService(db, journal: journal);
  });

  Future<void> queue(String op, String path, [String? target]) => offline
      .enqueue(pairId: pair.id, operation: op, path: path, targetPath: target);

  Future<List<OfflineQueueEntry>> pending() => db.getPendingOfflineOps(pair.id);

  SyncNotifier notifier(_Auth auth) {
    final container = ProviderContainer(
      overrides: [
        authProvider.overrideWith((_) => auth),
        transferJournalProvider.overrideWithValue(journal),
        syncProvider.overrideWith((ref) => SyncNotifier.forTesting(ref, db)),
      ],
    );
    addTearDown(container.dispose);
    return container.read(syncProvider);
  }

  test(
    'a failed download protects the cloud source while a sibling proceeds',
    () async {
      final sync = notifier(_Auth(client));
      client.put('/docs/a', 'cloud'.codeUnits);
      client.put('/docs/b', 'other'.codeUnits);
      final file = await File(p.join(local.path, 'a')).writeAsString('local');
      await queue('download', 'a');
      await queue('delete', 'a');
      await queue('delete', 'b');
      final time = (await pending()).first.createdAt;
      await db
          .update(db.offlineQueue)
          .write(OfflineQueueCompanion(createdAt: Value(time)));
      await file.setLastModified(time.add(const Duration(seconds: 10)));
      final result = await sync.replayOfflineQueue();
      expect(result.errors, 2);
      expect(result.failureDetails.last.cause, isA<StateError>());
      expect(result.replayed, 1);
      expect(result.deletedRemote, 1);
      expect(sync.isSyncing, isFalse);
      expect(sync.lastResult, same(result));
      expect(client.files.keys, ['/docs/a']);
      expect(await file.readAsString(), 'local');
      expect((await pending()).map((op) => op.operation), [
        'download',
        'delete',
      ]);
      expect((await pending()).last.error, contains('earlier'));

      await file.delete();
      final retry = await sync.replayOfflineQueue();
      expect(retry.errors, 0, reason: retry.errorMessages.join(', '));
      expect(retry.replayed, 2);
      expect(await file.readAsString(), 'cloud');
      expect(client.files, isEmpty);
      expect(await pending(), isEmpty);
    },
  );

  test('rename and move failures protect ancestors, descendants and chained targets', () async {
    client.put('/docs/dir/new', [1]);
    client.put('/docs/keep/file', [2]);
    client.put('/docs/dir/newer', [3]);
    await queue('rename', 'dir/missing', 'new');
    await queue('move', 'dir/NEW', 'keep');
    await queue('delete', 'keep/file');
    await queue('delete', 'dir/newer');
    await queue('delete', 'dir');
    final result = await offline.replayPair(pair, client);
    expect(result.replayed, 1);
    expect(result.errors, 4);
    expect(
      (await pending()).skip(1).every((op) => op.error!.contains('earlier')),
      isTrue,
    );
    expect(
      client.files.keys,
      unorderedEquals(['/docs/dir/new', '/docs/keep/file']),
    );
  });

  test('a late delete reply cannot clear the rebind warning', () async {
    client.put('/docs/a', [1]);
    await queue('delete', 'a');
    client.afterDelete = () async {
      await bindTestPair(db, pair, client);
    };
    final result = await offline.replayPair(pair, client);
    expect(client.files, isEmpty);
    expect(result.replayed, 0);
    expect(result.errors, 1);
    expect((await pending()).single.error, contains('rebound'));
  });

  test('an old binding never blocks fresh work at the same path', () async {
    client.put('/docs/a', [1]);
    await queue('delete', 'a');
    pair = await bindTestPair(db, pair, client);
    final warning = (await pending()).single.error;
    await queue('delete', 'a');
    final result = await offline.replayPair(pair, client);
    expect(result.errors, 1);
    expect(result.replayed, 1);
    expect(client.files, isEmpty);
    expect((await pending()).single.error, warning);
  });

  test('a connection switch stops replay before the next operation', () async {
    final auth = _Auth(client);
    final sync = notifier(auth);
    client.put('/docs/a', [1]);
    client.put('/docs/b', [2]);
    await queue('delete', 'a');
    await queue('delete', 'b');
    client.afterDelete = () async {
      auth.client = _Client()..put('/docs/b', [3]);
    };
    final result = await sync.replayOfflineQueue();
    expect(result.cancelled, isTrue);
    expect(result.replayed, 0);
    expect(client.files['/docs/b'], [2]);
    expect(auth.client.files['/docs/b'], [3]);
    expect(await pending(), hasLength(2));
  });

  test(
    'changed or completed rows are rejected before contacting storage',
    () async {
      await queue('delete', 'a');
      final op = (await pending()).single;
      await expectLater(
        offline.execute(op.copyWith(path: 'b'), pair, client),
        throwsStateError,
      );
      await db.markOfflineCompleted(op.id);
      await expectLater(offline.execute(op, pair, client), throwsStateError);
      expect(client.listings, 0);
    },
  );

  test('queue changes during the commit checkpoint stop publication', () async {
    await File(p.join(local.path, 'a')).writeAsString('text');
    await queue('upload', 'a');
    final op = (await pending()).single;
    journal
      ..phase = 'committing'
      ..onCheckpoint = () => db.markOfflineCompleted(op.id);
    final result = await offline.replayPair(pair, client);
    expect(journal.onCheckpoint, isNull);
    expect(result.errors, 1);
    expect(client.files, isEmpty);
    expect((await db.select(db.offlineQueue).getSingle()).error, isNull);
  });

  for (final operation in ['upload', 'download']) {
    test(
      'a completed $operation is reconciled without a second write',
      () async {
        final file = await File(p.join(local.path, 'a')).writeAsString('same');
        await queue(operation, 'a');
        final time = (await pending()).single.createdAt.add(
          const Duration(seconds: 5),
        );
        await file.setLastModified(time);
        client.put('/docs/a', 'same'.codeUnits, date: time);
        final result = await offline.replayPair(pair, client);
        expect(result.errors, 0);
        expect(result.replayed, 1);
        expect(result.uploaded + result.downloaded, 0);
        expect(client.downloads, ['/docs/a']);
        expect(client.writes, isEmpty);
        expect(journal.jobs, isEmpty);
        expect(await pending(), isEmpty);
      },
    );
  }

  for (final operation in ['upload', 'delete']) {
    test(
      'a same-second timestamp cannot authorize an offline $operation',
      () async {
        await File(p.join(local.path, 'a')).writeAsString('mine');
        await queue(operation, 'a');
        client.put(
          '/docs/a',
          'safe'.codeUnits,
          date: (await pending()).single.createdAt,
        );
        final result = await offline.replayPair(pair, client);
        expect(result.errors, 1);
        expect(client.files['/docs/a'], 'safe'.codeUnits);
        expect(journal.jobs, isEmpty);
      },
    );
  }

  test(
    'a conservative case match cannot delete a different cloud item',
    () async {
      client.put('/docs/Report', [1]);
      await queue('delete', 'report');
      final result = await offline.replayPair(pair, client);
      expect(result.errors, 1);
      expect(client.files['/docs/Report'], [1]);
    },
  );
}
