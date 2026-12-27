import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/models/transfer_job.dart';
import 'package:crisp_cloud/services/file_operation_backend.dart';
import 'package:crisp_cloud/services/file_operation_service.dart';
import 'package:crisp_cloud/services/transfer_journal.dart';
import 'package:crisp_cloud/services/transfer_journal_storage.dart';
import 'package:crisp_cloud/services/transfer_journal_storage_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/workflow_fake_client.dart';

FileOperationPlan _plan() {
  final backend = CloudOperationBackend(
    WorkflowFakeClient(),
    isCurrent: () => true,
  );
  return FileOperationPlan(
    source: backend,
    destination: backend,
    targetDirectory: '/out',
    options: const FileOperationOptions(),
    entries: [
      FileOperationEntry(
        FileItem(name: 'a', path: '/a', isFolder: false),
        '/out/a',
      ),
    ],
    errors: const [],
  );
}

class _ControlledStorage extends MemoryTransferJournalStorage {
  final opening = Completer<void>();
  Completer<void>? releaseWrite;
  bool loseReply = false;

  @override
  Future<List<String>> readLines() async {
    await opening.future;
    return super.readLines();
  }

  @override
  Future<void> append(String line) async {
    await releaseWrite?.future;
    await super.append(line);
    if (loseReply) throw StateError('Lost acknowledgement');
  }
}

void main() {
  test('invalid mutations never append or partially apply a batch', () async {
    final store = MemoryTransferJournalStorage();
    final journal = TransferJournal(store);
    final plan = _plan();
    await journal.create('job', plan);
    final before = List.of(store.lines);
    await expectLater(journal.create('job', plan), throwsFormatException);
    await expectLater(
      journal.updateQueue('missing', priority: 1),
      throwsFormatException,
    );
    await expectLater(
      journal.checkpointMoveBatch('job', [
        (0, plan.entries.single, 'committing'),
        (1, plan.entries.single, 'committing'),
      ]),
      throwsFormatException,
    );
    expect(journal.job('job')!.entries.single.phase, 'pending');
    expect(store.lines, before);
    await journal.updateQueue('job', priority: 4);
    final replay = TransferJournal(store);
    await replay.initialize();
    expect(replay.jobs.single.priority, 4);
    expect(replay.warnings, isEmpty);
  });

  test('flush waits for initialization and each new group of writes', () async {
    final store = _ControlledStorage();
    final journal = TransferJournal(store);
    final first = journal.create('job', _plan());
    var drained = false;
    final flush = journal.flushPending().then((_) => drained = true);
    await Future<void>.delayed(Duration.zero);
    expect(drained, isFalse);
    store.opening.complete();
    await flush;
    expect(journal.job('job')!.ready, isTrue);
    await first;

    store.releaseWrite = Completer<void>();
    final update = journal.updateQueue('job', priority: 7);
    drained = false;
    final next = journal.flushPending().then((_) => drained = true);
    await Future<void>.delayed(Duration.zero);
    expect(drained, isFalse);
    expect(journal.job('job')!.priority, 0);
    store.releaseWrite!.complete();
    await next;
    expect(journal.job('job')!.priority, 7);
    await update;
  });

  test('a failed reload never exposes partially replayed state', () async {
    final store = _ControlledStorage()..opening.complete();
    final journal = TransferJournal(store);
    await journal.create('job', _plan());
    store.loseReply = true;
    await expectLater(
      journal.updateQueue('job', priority: 7),
      throwsStateError,
    );
    store.loseReply = false;
    store.lines.add('{unfinished');
    await expectLater(journal.compact(), throwsFormatException);
    expect(store.lines.last, '{unfinished');
    expect(journal.job('job')!.priority, 0);
    expect(journal.job('job')!.status, TransferJobStatus.queued);
    store.lines.removeLast();
    await journal.compact();
    expect(journal.job('job')!.priority, 7);
    expect(journal.job('job')!.status, TransferJobStatus.queued);
  });

  group('native journal', () {
    late Directory directory;
    late File file;
    late File previous;
    late NativeTransferJournalStorage storage;
    late TransferJournal journal;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('cc-journal-');
      addTearDown(() => directory.delete(recursive: true));
      file = File(p.join(directory.path, 'journal.jsonl'));
      previous = File('${file.path}.previous');
      storage = NativeTransferJournalStorage(file: () async => file);
      journal = TransferJournal(storage);
      await journal.create('job', _plan());
    });

    for (final (label, tail) in [
      ('a terminated invalid record', '{bad\n'),
      ('a broken envelope', '{}'),
      ('a checksum mismatch', '{"payload":"{}","sha256":"bad"}'),
      (
        'a sequence gap',
        encodeTransferEvent({
          'version': 1,
          'sequence': 5,
          'kind': 'dismiss',
          'id': 'job',
        }),
      ),
      (
        'a future version',
        encodeTransferEvent({
          'version': 2,
          'sequence': 4,
          'kind': 'dismiss',
          'id': 'job',
        }),
      ),
      (
        'an unknown event',
        encodeTransferEvent({
          'version': 1,
          'sequence': 4,
          'kind': 'future',
          'id': 'job',
        }),
      ),
    ]) {
      test('preserves $label without publishing a partial job', () async {
        await file.writeAsString(tail, mode: FileMode.append, flush: true);
        final before = await file.readAsBytes();
        final replay = TransferJournal(storage);
        await expectLater(replay.initialize(), throwsFormatException);
        expect(replay.jobs, isEmpty);
        expect(replay.warnings, isEmpty);
        expect(await file.readAsBytes(), before);
        expect(await previous.exists(), isFalse);
      });
    }

    test(
      'a torn multibyte write keeps the original bytes for review',
      () async {
        final valid = await file.readAsBytes();
        await file.writeAsBytes(
          [...utf8.encode('{"payload":"'), 0xe2, 0x82],
          mode: FileMode.append,
          flush: true,
        );
        final before = await file.readAsBytes();
        final replay = TransferJournal(storage);
        await replay.initialize();
        expect(replay.jobs.single.status, TransferJobStatus.interrupted);
        expect(replay.warnings, hasLength(1));
        expect(await previous.readAsBytes(), before);
        expect(await file.readAsBytes(), valid);
        expect(await directory.list().length, 2);
      },
    );

    test(
      'a valid final record without a newline survives the next append',
      () async {
        final bytes = await file.readAsBytes();
        await file.writeAsBytes(
          bytes.sublist(0, bytes.length - 1),
          flush: true,
        );
        final replay = TransferJournal(storage);
        await replay.initialize();
        expect(replay.warnings, isEmpty);
        await replay.updateQueue('job', priority: 13);
        final reopened = TransferJournal(storage);
        await reopened.initialize();
        expect(reopened.jobs.single.priority, 13);
        expect(reopened.jobs.single.ready, isTrue);
        expect(await previous.exists(), isFalse);
      },
    );

    test(
      'an interrupted restore cannot reuse a leftover pending file',
      () async {
        final stale = File('${file.path}.pending');
        await stale.writeAsString('partial');
        final before = await file.readAsBytes();
        await file.rename(previous.path);
        final restored = TransferJournal(storage);
        await restored.initialize();
        expect(restored.jobs.single.ready, isTrue);
        expect(await file.readAsBytes(), before);
        expect(await previous.readAsBytes(), before);
        expect(await stale.readAsString(), 'partial');
        expect(await directory.list().length, 3);
      },
    );

    for (final role in ['primary', 'backup']) {
      test('a substituted $role link leaves external files intact', () async {
        final external = await File(p.join(directory.path, 'external'))
            .writeAsString('keep');
        final primary = role == 'primary';
        if (primary) await file.rename(previous.path);
        await Link(primary ? file.path : previous.path).create(external.path);
        await expectLater(
          journal.compact(),
          throwsA(isA<FileSystemException>()),
        );
        expect(await external.readAsString(), 'keep');
        expect(await (primary ? previous : file).length(), greaterThan(0));
      }, skip: Platform.isWindows);
    }
  });
}
