import 'dart:io';
import 'dart:typed_data';

import 'package:crisp_cloud/models/operation_progress.dart';
import 'package:crisp_cloud/models/transfer_job.dart';
import 'package:crisp_cloud/providers/transfer_provider.dart';
import 'package:crisp_cloud/services/background_transfer_journal.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/file_operation_backend.dart';
import 'package:crisp_cloud/services/file_operation_service.dart';
import 'package:crisp_cloud/services/installation_identity.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/services/sync_database.dart';
import 'package:crisp_cloud/services/sync_engine.dart';
import 'package:crisp_cloud/services/sync_offline_service.dart';
import 'package:crisp_cloud/services/sync_source_binding.dart';
import 'package:crisp_cloud/services/transfer_journal.dart';
import 'package:crisp_cloud/services/transfer_journal_storage_io.dart';
import 'package:crisp_cloud/services/transfer_recovery_service.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'live_sync_watch.dart';
import 'sync_checkpoint_journal.dart';

class _Local extends Fake implements LocalFileService {
  @override
  Future<bool> ensureAccess(String path) async => true;
  @override
  Future<bool> hasAccessToPath(String path) async => true;
}

/// Exercise the same planner, journal and staged publication on each server.
/// Each caller supplies a unique, disposable remote directory.
void liveTransferContract(
  CloudStorageClient Function() client,
  String Function() remotePath,
) {
  setUpAll(() async {
    // Match application startup. A session-only installation intentionally
    // cannot authorize recovery of a previously saved local destination.
    final identity = await InstallationIdentityService.instance.initialize();
    expect(identity.persistent, isTrue);
  });
  liveSyncWatch(client, remotePath);
  test(
    'journaled nested upload and download preserve bytes and empty directories',
    () async {
      final root = await Directory.systemTemp.createTemp('crisp-contract-');
      addTearDown(() => root.delete(recursive: true));
      final tree = await Directory('${root.path}/tree').create();
      await Directory('${tree.path}/empty').create();
      final bytes = Uint8List.fromList(
        List.generate(256 * 1024 + 1, (i) => i % 251),
      );
      await File('${tree.path}/data.bin').writeAsBytes(bytes);
      final output = await Directory('${root.path}/out').create();
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final queue = container.read(transferProvider);
      final remote = CloudOperationBackend(client(), isCurrent: () => true);
      final local = LocalOperationBackend(_Local(), isCurrent: () => true);
      Future<void> copy(
        FileOperationBackend source,
        String path,
        FileOperationBackend target,
        String directory,
      ) async {
        final item = await source.stat(path);
        expect(item?.isFolder, isTrue);
        final plan = await const FileOperationService().prepare(
          files: [item!],
          source: source,
          destination: target,
          targetDirectory: directory,
          options: const FileOperationOptions(verifyContents: true),
        );
        expect(plan.canExecute, isTrue, reason: plan.errors.join(', '));
        await queue.runFileOperation(plan, control: FileOperationControl());
        final job = queue.operations.last;
        expect(job.status, OperationStatus.completed, reason: job.errorMessage);
        expect(queue.savedJob(job.id)!.isFinished, isTrue);
      }

      await copy(local, tree.path, remote, remotePath());
      await copy(remote, '${remotePath()}/tree', local, output.path);
      expect(await File('${output.path}/tree/data.bin').readAsBytes(), bytes);
      expect(await Directory('${output.path}/tree/empty').exists(), isTrue);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('background download survives a torn checkpoint and a closed foreground journal', () async {
    final root = await Directory.systemTemp.createTemp('crisp-import-');
    addTearDown(() => root.delete(recursive: true));
    final runs = '${root.path}/background';
    final output = await Directory('${root.path}/out').create();
    const name = 'background.txt';
    const payload = 'completed before background shutdown';
    await client().uploadFile(payload.codeUnits, name, remotePath());
    final remote = CloudOperationBackend(client(), isCurrent: () => true);
    final item = await remote.stat('${remotePath()}/$name');
    final plan = await const FileOperationService().prepare(
      files: [item!],
      source: remote,
      destination: LocalOperationBackend(_Local(), isCurrent: () => true),
      targetDirectory: output.path,
      options: const FileOperationOptions(verifyContents: true),
    );
    expect(plan.canExecute, isTrue, reason: plan.errors.join(', '));

    final run = await createBackgroundTransferJournalRun(rootPath: runs);
    try {
      await run.journal.create('download', plan);
      await JournaledTransferRunner(run.journal)
          .execute('download', plan, control: FileOperationControl());
      expect(run.journal.jobs.single.status, TransferJobStatus.completed);
    } finally {
      await run.close();
    }

    final source = File('${run.directoryPath}/journal.jsonl');
    await source.writeAsString(
      '{"payload":',
      mode: FileMode.append,
      flush: true,
    );
    final evidence = await source.readAsBytes();
    TransferJournal open() => TransferJournal(
      NativeTransferJournalStorage(
        file: () async => File('${root.path}/foreground.jsonl'),
      ),
    );
    final closed = open();
    await closed.closeWrites();
    final failed = await importBackgroundTransferJournals(
      closed,
      rootPath: runs,
    );
    expect(failed.importedJobs, 0);
    expect(failed.warnings.join(' '), contains('journal has closed'));

    final foreground = open();
    final retry = await importBackgroundTransferJournals(
      foreground,
      rootPath: runs,
    );
    expect(retry.importedJobs, 1);
    expect(retry.warnings.single, contains('retained for review'));
    await foreground.compact();
    await foreground.closeWrites();
    final reopened = open();
    final again = await importBackgroundTransferJournals(
      reopened,
      rootPath: runs,
    );
    expect(again.importedJobs, 0);
    final saved = reopened.jobs.single;
    expect(saved.source, remote.storageReference);
    expect(saved.status, TransferJobStatus.completed);
    expect(saved.entries.single.recovery['dataVerified'], isTrue);
    expect(await File('${output.path}/$name').readAsString(), payload);
    expect(await File('${source.path}.previous').readAsBytes(), evidence);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
    'rebinding a sync pair during replacement restores the server original',
    () async {
      final root = await Directory.systemTemp.createTemp('crisp-rebind-');
      addTearDown(() => root.delete(recursive: true));
      final local = await Directory('${root.path}/local').create();
      final remote = '${remotePath()}/rebind';
      final cloud = client();
      await cloud.createFolderPath(remote);
      const name = 'report.txt';
      await cloud.uploadFile('original'.codeUnits, name, remote);
      await File('${local.path}/$name').writeAsString('replacement');
      final db = SyncDatabase.forTesting(
        NativeDatabase(File('${root.path}/sync.sqlite')),
      );
      addTearDown(db.close);
      String binding() => SyncSourceBinding.capture(
        localPath: local.path,
        remotePath: remote,
        client: cloud,
      ).encode();
      final id = await db.insertPair(
        SyncPairsCompanion.insert(
          name: 'Live sync',
          localPath: local.path,
          remotePath: remote,
          provider: cloud.providerName,
          sourceBinding: Value(binding()),
          conflictPolicy: const Value('manual'),
        ),
      );
      final pair = await db.getPair(id);
      final journal =
          SyncCheckpointJournal(
              NativeTransferJournalStorage(
                file: () async => File('${root.path}/journal.jsonl'),
              ),
            )
            ..phase = 'committing'
            ..onCheckpoint = () => db.rebindPair(id, binding());
      final engine = SyncEngine(db, local: _Local(), journal: journal);
      final plan = await engine.planPair(pair, cloud);
      final result = await engine.executePlan(
        plan,
        decisions: {name: SyncActionType.upload},
      );
      expect(
        journal.onCheckpoint,
        isNull,
        reason: result.errorMessages.join(', '),
      );
      expect(result.errors, 1);
      expect((await db.getPair(id)).sourceBinding, isNot(pair.sourceBinding));
      expect((await db.getPair(id)).lastSyncAt, isNull);
      expect(await db.getEntriesForPair(id), isEmpty);
      expect(journal.jobs.single.status, TransferJobStatus.failed);
      expect(
        await cloud.downloadFileBytes('$remote/$name'),
        'original'.codeUnits,
      );
      expect((await cloud.listPath(remote))['files'], hasLength(1));
      expect(await File('${local.path}/$name').readAsString(), 'replacement');
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('offline download survives a lost SQLite acknowledgement without a second write', () async {
    final root = await Directory.systemTemp.createTemp('crisp-offline-live-');
    addTearDown(() => root.delete(recursive: true));
    final local = await Directory('${root.path}/local').create();
    final cloud = client();
    final remote = remotePath();
    const name = 'offline.txt';
    const payload = 'persisted before acknowledgement';
    await cloud.uploadFile(payload.codeUnits, name, remote);
    SyncDatabase openDb() => SyncDatabase.forTesting(
      NativeDatabase(File('${root.path}/sync.sqlite')),
    );
    TransferJournal openJournal() => TransferJournal(
      NativeTransferJournalStorage(
        file: () async => File('${root.path}/offline.jsonl'),
      ),
    );
    final db = openDb();
    final journal = openJournal();
    late int id;
    try {
      id = await db.insertPair(
        SyncPairsCompanion.insert(
          name: 'Offline',
          localPath: local.path,
          remotePath: remote,
          provider: cloud.providerName,
          sourceBinding: Value(
            SyncSourceBinding.capture(
              localPath: local.path,
              remotePath: remote,
              client: cloud,
            ).encode(),
          ),
        ),
      );
      final offline = SyncOfflineService(db, journal: journal);
      await offline.enqueue(pairId: id, operation: 'download', path: name);
      // The temporary trigger vanishes when this connection closes.
      await db.customStatement('''
          CREATE TEMP TRIGGER interrupt_completion
          BEFORE UPDATE OF completed ON offline_queue WHEN NEW.completed = 1
          BEGIN SELECT RAISE(ABORT, 'interrupted acknowledgement'); END
        ''');
      final result = await offline.replayPair(await db.getPair(id), cloud);
      expect(result.errors, 1);
      expect(
        result.errorMessages.single,
        contains('interrupted acknowledgement'),
      );
      expect(journal.jobs.single.status, TransferJobStatus.completed);
      expect(await db.getPendingOfflineOps(id), hasLength(1));
    } finally {
      await journal.closeWrites();
      await db.close();
    }

    final file = File('${local.path}/$name');
    expect(await file.readAsString(), payload);
    final reopened = openDb();
    addTearDown(reopened.close);
    final recovered = openJournal();
    addTearDown(recovered.closeWrites);
    await recovered.initialize();
    final retry = await SyncOfflineService(
      reopened,
      journal: recovered,
    ).replayPair(await reopened.getPair(id), cloud);
    expect(retry.errors, 0, reason: retry.errorMessages.join(', '));
    expect(retry.replayed, 1);
    expect(retry.downloaded, 0);
    expect(recovered.jobs, hasLength(1));
    expect(await reopened.getPendingOfflineOps(id), isEmpty);
    expect(await file.readAsString(), payload);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('cancelled replacement preserves an existing local file', () async {
    final root = await Directory.systemTemp.createTemp('crisp-cancel-');
    addTearDown(() => root.delete(recursive: true));
    const name = 'cancel.bin';
    final original = await File('${root.path}/$name').writeAsString('original');
    await client().uploadFile(Uint8List(512 * 1024), name, remotePath());
    final remote = CloudOperationBackend(client(), isCurrent: () => true);
    final local = LocalOperationBackend(_Local(), isCurrent: () => true);
    final item = await remote.stat('${remotePath()}/$name');
    final plan = await const FileOperationService().prepare(
      files: [item!],
      source: remote,
      destination: local,
      targetDirectory: root.path,
      options: const FileOperationOptions(
        fileConflict: FileConflictPolicy.replace,
      ),
    );
    expect(plan.canExecute, isTrue, reason: plan.errors.join(', '));
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final queue = container.read(transferProvider);
    final control = FileOperationControl();
    var received = 0;
    await queue.runFileOperation(
      plan,
      control: control,
      onProgress: (_, bytes, __) {
        received = bytes;
        if (bytes > 0) control.cancel();
      },
    );
    expect(received, greaterThan(0));
    final job = queue.operations.single;
    expect(job.isCancelled, isTrue, reason: job.errorMessage);
    expect(queue.savedJob(job.id)!.status, TransferJobStatus.cancelled);
    expect(await original.readAsString(), 'original');
    expect(await root.list().map((entry) => entry.path).toList(), [
      original.path,
    ]);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
    'a deferred conflict survives restart and resumes exactly once',
    () async {
      final root = await Directory.systemTemp.createTemp('crisp-restart-');
      addTearDown(() => root.delete(recursive: true));
      final journalFile = File('${root.path}/journal.jsonl');
      ProviderContainer open() => ProviderContainer(
        overrides: [
          transferJournalProvider.overrideWithValue(
            TransferJournal(
              NativeTransferJournalStorage(file: () async => journalFile),
            ),
          ),
        ],
      );
      const name = 'restart.txt';
      final output = await Directory('${root.path}/out').create();
      final original = await File('${output.path}/$name')
          .writeAsString('original');
      await client().uploadFile('replacement'.codeUnits, name, remotePath());
      final remote = CloudOperationBackend(client(), isCurrent: () => true);
      final local = LocalOperationBackend(_Local(), isCurrent: () => true);
      final item = await remote.stat('${remotePath()}/$name');
      final plan = await const FileOperationService().prepare(
        files: [item!],
        source: remote,
        destination: local,
        targetDirectory: output.path,
        options: const FileOperationOptions(verifyContents: true),
      );
      expect(plan.canExecute, isTrue, reason: plan.errors.join(', '));
      final first = open();
      late String id;
      try {
        final queue = first.read(transferProvider);
        await queue.runFileOperation(plan, control: FileOperationControl());
        final job = queue.savedJobs.single;
        expect(job.status, TransferJobStatus.waitingForDecision);
        id = job.id;
        await first.read(transferJournalProvider).closeWrites();
      } finally {
        first.dispose();
      }
      final second = open();
      addTearDown(second.dispose);
      final restored = second.read(transferProvider);
      await restored.ready;
      expect(restored.recoveryError, isNull);
      expect(restored.operations.single.isWaitingForDecision, isTrue);
      expect(await original.readAsString(), 'original');
      final preview = await const TransferRecoveryService().prepare(
        restored.savedJob(id)!,
        source: CloudOperationBackend(client(), isCurrent: () => true),
        destination: LocalOperationBackend(_Local(), isCurrent: () => true),
        control: FileOperationControl(),
      );
      expect(preview.issues, isEmpty);
      await restored.runFileOperation(
        preview.plan,
        recoveryJobId: id,
        control: FileOperationControl(),
        resolveConflict: (_, __) async => FileConflictDecision.keepBoth,
      );
      expect(restored.savedJobs.single.id, id);
      expect(
        restored.savedJobs.single.status,
        TransferJobStatus.completed,
        reason: restored.operations.single.errorMessage,
      );
      expect(await original.readAsString(), 'original');
      expect(
        await File('${output.path}/restart (1).txt').readAsString(),
        'replacement',
      );
      expect(await output.list().length, 2);
      final replay = TransferJournal(
        NativeTransferJournalStorage(file: () async => journalFile),
      );
      await replay.initialize();
      expect(replay.jobs.single.status, TransferJobStatus.completed);
      expect(replay.warnings, isEmpty);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
