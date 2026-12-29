import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/models/storage_reference.dart';
import 'package:crisp_cloud/models/transfer_job.dart';
import 'package:crisp_cloud/providers/core_providers.dart';
import 'package:crisp_cloud/providers/transfer_provider.dart';
import 'package:crisp_cloud/services/audit_service.dart';
import 'package:crisp_cloud/services/file_operation_service.dart';
import 'package:crisp_cloud/services/storage_transfer_contract.dart';
import 'package:crisp_cloud/services/read_only_operation_backend.dart';
import 'package:crisp_cloud/services/transfer_journal.dart';
import 'package:crisp_cloud/services/transfer_journal_storage.dart';
import 'package:crisp_cloud/services/transfer_resource_claims.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryBackend extends FileOperationBackend {
  _MemoryBackend(
    this.account, {
    p.Context? paths,
    this.caseSensitivity = StorageCaseSensitivity.sensitive,
  }) : paths = paths ?? p.posix;

  final String account;
  @override
  final p.Context paths;
  final StorageCaseSensitivity caseSensitivity;
  final bytes = <String, List<int>>{};
  final times = <String, DateTime>{};
  final internxtFileIds = <String, String>{};
  final directories = <String>{'/', '/target', '/other'};
  final unknownSizes = <String>{};
  final writeGates = <String, Completer<void>>{};
  final writeStarts = <String, Completer<void>>{};
  bool current = true;
  int writes = 0;
  int deletes = 0;
  int reads = 0;
  int _revision = 0;

  @override
  StorageReference get storageReference =>
      StorageReference(kind: 'remote', provider: 'memory', accountKey: account);
  @override
  Object get identity => storageReference.id;
  @override
  String get persistentStorageId => storageReference.id;
  @override
  String get label => account;
  @override
  bool get canRecover => true;
  @override
  bool get isCurrent => current;
  @override
  bool get supportsStagedVerification => true;
  @override
  StorageTransferCapabilities get capabilities =>
      StorageTransferCapabilities(caseSensitivity: caseSensitivity);

  void file(String path, String text) {
    bytes[path] = utf8.encode(text);
    times[path] = DateTime.utc(2026).add(Duration(seconds: _revision++));
    var parent = paths.dirname(path);
    while (directories.add(parent)) {
      final next = paths.dirname(parent);
      if (next == parent) break;
      parent = next;
    }
  }

  Completer<void> blockWrite(String path) {
    writeStarts[path] = Completer<void>();
    return writeGates[path] = Completer<void>();
  }

  Future<void> writing(String path) =>
      writeStarts.putIfAbsent(path, Completer<void>.new).future;

  @override
  Future<FileItem?> stat(String path) async {
    if (!current) throw StateError('Account disconnected');
    if (directories.contains(path)) {
      return FileItem(
        name: paths.basename(path),
        path: path,
        isFolder: true,
        isSymlink: false,
      );
    }
    final content = bytes[path];
    return content == null
        ? null
        : FileItem(
            name: paths.basename(path),
            path: path,
            uuid: path,
            isFolder: false,
            isSymlink: false,
            size: unknownSizes.contains(path) ? null : content.length,
            updatedAt: times[path],
            metadata: {
              if (internxtFileIds[path] case final String id)
                'internxtFileId': id,
            },
          );
  }

  @override
  Future<List<FileItem>> list(String path) async => [
    for (final candidate in {...directories, ...bytes.keys})
      if (candidate != path && paths.dirname(candidate) == path)
        (await stat(candidate))!,
  ];

  @override
  Future<void> createDirectory(String path) async => directories.add(path);

  @override
  Stream<List<int>> readFile(FileItem file) async* {
    if (!current) throw StateError('Account disconnected');
    reads++;
    yield List<int>.of(bytes[file.path]!);
  }

  @override
  Future<void> writeFile(
    String path,
    Stream<List<int>> data,
    int? length, {
    required bool replace,
  }) => writePreparedFile(path, data, length, replace: replace);

  @override
  Future<void> writePreparedFile(
    String path,
    Stream<List<int>> data,
    int? length, {
    required bool replace,
    Future<void> Function(FileItem)? verifyStaged,
    Future<void> Function(Map<String, dynamic>)? checkpoint,
  }) async {
    writes++;
    final started = writeStarts.putIfAbsent(path, Completer<void>.new);
    if (!started.isCompleted) started.complete();
    await writeGates[path]?.future;
    final staged = paths.join(paths.dirname(path), '.stage-${_revision++}');
    await checkpoint?.call({'phase': 'staging', 'stagedPath': staged});
    bytes[staged] = [];
    times[staged] = DateTime.utc(2026).add(Duration(seconds: _revision++));
    await for (final chunk in data) {
      bytes[staged]!.addAll(chunk);
    }
    if (length != null && bytes[staged]!.length != length) {
      throw StateError('Length mismatch');
    }
    await verifyStaged?.call((await stat(staged))!);
    await checkpoint?.call({'phase': 'committing', 'stagedPath': staged});
    if (!replace && bytes.containsKey(path)) {
      throw StateError('Destination occupied');
    }
    bytes[path] = bytes.remove(staged)!;
    times[path] = times.remove(staged)!;
    await checkpoint?.call({'phase': 'committed', 'destination': path});
  }

  @override
  Future<void> deleteFile(FileItem file) async {
    deletes++;
    bytes.remove(file.path);
    times.remove(file.path);
  }

  @override
  Future<void> deleteEmptyDirectory(String path) async {
    if ((await list(path)).isNotEmpty) throw StateError('Directory not empty');
    directories.remove(path);
  }
}

/// Same-account peer that publishes moves with an exclusive native rename, the
/// way a local volume does within one filesystem.
class _NativeMemoryBackend extends _MemoryBackend {
  _NativeMemoryBackend(super.account);

  int moves = 0;

  @override
  StorageReference get storageReference => StorageReference(
    kind: 'local',
    provider: 'memory',
    accountKey: account,
  );

  @override
  Future<bool> moveNoReplace(FileItem file, String destination) async {
    if (await stat(destination) != null) {
      throw StateError('Destination occupied');
    }
    moves++;
    bytes[destination] = bytes.remove(file.path)!;
    times[destination] = times.remove(file.path)!;
    return true;
  }
}

class _BackupBackend extends _MemoryBackend {
  _BackupBackend(super.account);

  int backupReads = 0;
  int moves = 0;
  Completer<void>? backupReadStarted;
  Completer<void>? backupReadGate;

  @override
  Stream<List<int>> readFile(FileItem file) async* {
    if (file.path == '/target/backup') {
      backupReads++;
      if (backupReadStarted case final started? when !started.isCompleted) {
        started.complete();
      }
      await backupReadGate?.future;
    }
    yield* super.readFile(file);
  }

  @override
  Future<bool> moveNoReplace(FileItem file, String destination) async {
    if (await stat(destination) != null) {
      throw StateError('Destination occupied');
    }
    moves++;
    bytes[destination] = bytes.remove(file.path)!;
    times[destination] = times.remove(file.path)!;
    return true;
  }
}

class _JournalGate extends MemoryTransferJournalStorage {
  bool Function(Map<String, dynamic>)? _predicate;
  Completer<void>? entered;
  Completer<void>? release;

  void block(bool Function(Map<String, dynamic>) predicate) {
    _predicate = predicate;
    entered = Completer<void>();
    release = Completer<void>();
  }

  @override
  Future<void> append(String line) async {
    if (_predicate?.call(decodeTransferEvent(line)) == true) {
      _predicate = null;
      entered!.complete();
      await release!.future;
    }
    await super.append(line);
  }
}

/// Delay admission of a queue-settings write, leaving unrelated checkpoints
/// available. An active job can finish while the requested schedule is saving.
class _QueueUpdateGate extends TransferJournal {
  _QueueUpdateGate(super.storage);
  bool holdNextUpdate = false;
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> updateQueue(
    String id, {
    int? priority,
    int? queueOrder,
    DateTime? scheduledAt,
    bool clearScheduledAt = false,
  }) async {
    if (holdNextUpdate) {
      holdNextUpdate = false;
      entered.complete();
      await release.future;
    }
    await super.updateQueue(
      id,
      priority: priority,
      queueOrder: queueOrder,
      scheduledAt: scheduledAt,
      clearScheduledAt: clearScheduledAt,
    );
  }
}

class _AuditGate extends AuditService {
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> log(AuditEntry entry) async {
    if (!entered.isCompleted) entered.complete();
    await release.future;
  }
}

class _ParallelBackend extends _MemoryBackend {
  _ParallelBackend(super.account, {super.paths});

  @override
  bool get supportsConcurrentReads => true;
  @override
  bool get supportsConcurrentWrites => true;
}

Future<FileOperationPlan> _plan(
  _MemoryBackend source,
  _MemoryBackend destination, {
  List<String>? selected,
  String target = '/target',
  FileOperationOptions options = const FileOperationOptions(),
}) async => const FileOperationService().prepare(
  source: source,
  destination: destination,
  targetDirectory: target,
  files: [
    for (final path in selected ?? source.bytes.keys.toList())
      (await source.stat(path))!,
  ],
  options: options,
);

Future<FileOperationPlan> _temporaryDrop(
  _ParallelBackend source,
  _ParallelBackend target,
  List<String> selected,
) async => const FileOperationService().prepare(
  source: ReadOnlyOperationBackend(source, isAvailable: () => true),
  destination: target,
  files: [for (final path in selected) (await source.stat(path))!],
  targetDirectory: '/target',
  options: const FileOperationOptions(),
);

Future<TransferNotifier> _notifier(
  TransferJournal journal, {
  AuditService? audit,
}) async {
  final container = ProviderContainer(
    overrides: [
      transferJournalProvider.overrideWithValue(journal),
      if (audit != null) auditServiceProvider.overrideWithValue(audit),
    ],
  );
  addTearDown(container.dispose);
  final notifier = container.read(transferProvider);
  await notifier.ready;
  return notifier;
}

Future<void> _until(
  TransferNotifier notifier,
  bool Function() condition,
) async {
  if (condition()) return;
  final ready = Completer<void>();
  void changed() {
    if (condition() && !ready.isCompleted) ready.complete();
  }

  notifier.addListener(changed);
  try {
    await ready.future.timeout(const Duration(seconds: 5));
  } finally {
    notifier.removeListener(changed);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'Windows sources fill three slots and reuse the first released slot',
    () async {
      final transfers = await _notifier(
        TransferJournal(MemoryTransferJournalStorage()),
      );
      await transfers.setConcurrency(3);
      final windows = p.Context(style: p.Style.windows);
      final source = _ParallelBackend('windows', paths: windows);
      final target = _ParallelBackend('remote');
      final names = ['a', 'b', 'c', 'd'];
      final gates = {
        for (final name in names) name: target.blockWrite('/target/$name'),
      };
      addTearDown(() {
        for (final gate in gates.values) {
          if (!gate.isCompleted) gate.complete();
        }
      });
      for (final name in names) {
        source.file(windows.join(r'C:\Users\Tester\Downloads', name), name);
      }
      final plan = await _plan(source, target);
      final run = transfers.runFileOperation(
        plan,
        control: FileOperationControl(),
      );
      await Future.wait([
        for (final name in names.take(3)) target.writing('/target/$name'),
      ]).timeout(const Duration(seconds: 8));
      final id = transfers.operations.single.id;
      expect(transfers.usedSlots, 3);
      expect(transfers.slotsFor(id), 3);
      expect(target.writes, 3);
      final active = transfers.operations.single.activeFiles;
      expect(
        active.keys.map((row) => row.name),
        unorderedEquals(['a', 'b', 'c']),
      );
      gates['b']!.complete();
      await target.writing('/target/d').timeout(const Duration(seconds: 8));
      expect(transfers.slotsFor(id), 3);
      expect(
        active.keys.map((row) => row.name),
        unorderedEquals(['a', 'c', 'd']),
      );
      for (final gate in gates.values) {
        if (!gate.isCompleted) gate.complete();
      }
      await run;
      expect(transfers.savedJob(id)!.status, TransferJobStatus.completed);
      expect(active, isEmpty);
      expect(transfers.operations.single.currentBytes, 4);
      expect(transfers.operations.single.totalBytes, 4);
      expect(transfers.usedSlots, 0);
      for (final name in names) {
        expect(target.bytes['/target/$name'], utf8.encode(name));
      }
    },
  );

  test('a running batch gains slots after queue and job resume without finishing its first file', () async {
    final transfers = await _notifier(
      TransferJournal(MemoryTransferJournalStorage()),
    );
    await transfers.setConcurrency(1);
    final source = _ParallelBackend('source')
      ..file('/a', 'first')
      ..file('/b', 'second')
      ..file('/c', 'third');
    final target = _ParallelBackend('target');
    final gates = [
      for (final name in ['a', 'b', 'c']) target.blockWrite('/target/$name'),
    ];
    addTearDown(() {
      for (final gate in gates) {
        if (!gate.isCompleted) gate.complete();
      }
    });
    final run = transfers.runFileOperation(
      await _plan(source, target),
      control: FileOperationControl(),
    );
    await target.writing('/target/a');
    final id = transfers.operations.single.id;
    await transfers.setQueuePaused(true);
    await transfers.setConcurrency(2);
    expect(transfers.usedSlots, 1);
    await transfers.setQueuePaused(false);
    await target.writing('/target/b').timeout(const Duration(seconds: 5));
    expect(transfers.slotsFor(id), 2);

    transfers.pauseOperation(id);
    await transfers.setConcurrency(3);
    expect(transfers.usedSlots, 2);
    transfers.resumeOperation(id);
    await target.writing('/target/c').timeout(const Duration(seconds: 5));
    expect(transfers.slotsFor(id), 3);
    expect(target.bytes, isEmpty);
    for (final gate in gates) {
      gate.complete();
    }
    await run;
    expect(transfers.usedSlots, 0);
    expect(target.writes, 3);
  });

  test(
    'two active batches share new slots and take turns on the last slot',
    () async {
      final transfers = await _notifier(
        TransferJournal(MemoryTransferJournalStorage()),
      );
      await transfers.setConcurrency(2);
      final source = _ParallelBackend('source');
      final target = _ParallelBackend('target');
      final gates = <String, Completer<void>>{};
      for (final prefix in ['a', 'b']) {
        for (var index = 1; index <= 4; index++) {
          final name = '$prefix$index';
          source.file('/$name', name);
          gates[name] = target.blockWrite('/target/$name');
        }
      }
      addTearDown(() {
        for (final gate in gates.values) {
          if (!gate.isCompleted) gate.complete();
        }
      });
      Future<void> start(String prefix) async => transfers.runFileOperation(
        await _plan(
          source,
          target,
          selected: [for (var index = 1; index <= 4; index++) '/$prefix$index'],
        ),
        control: FileOperationControl(),
      );
      await transfers.setQueuePaused(true);
      final first = start('a');
      await _until(transfers, () => transfers.queuedCount == 1);
      final second = start('b');
      await _until(transfers, () => transfers.queuedCount == 2);
      final ids = transfers.queuedIds;
      await transfers.setQueuePaused(false);
      await Future.wait([
        target.writing('/target/a1'),
        target.writing('/target/b1'),
      ]);
      await transfers.setConcurrency(4);
      await _until(transfers, () => transfers.usedSlots == 4);
      await Future<void>.delayed(Duration.zero);
      expect(ids.map(transfers.slotsFor), [2, 2]);
      await Future.wait([
        target.writing('/target/a2'),
        target.writing('/target/b2'),
      ]);

      // Retire one slot and leave two long-running files in place. The
      // remaining third slot must serve both batches, even if both are ready.
      await transfers.setConcurrency(3);
      gates['a2']!.complete();
      await _until(transfers, () => transfers.usedSlots == 3);
      gates['b2']!.complete();
      final winner = await Future.any([
        for (final name in ['a3', 'b3'])
          target.writing('/target/$name').then((_) => name),
      ]).timeout(const Duration(seconds: 5));
      expect(target.writes, 5);
      gates[winner]!.complete();
      await Future.wait([
        target.writing('/target/a3'),
        target.writing('/target/b3'),
      ]).timeout(const Duration(seconds: 5));
      expect(target.writes, 6);
      for (final gate in gates.values) {
        if (!gate.isCompleted) gate.complete();
      }
      await Future.wait([first, second]);
      expect(target.writes, 8);
      expect(transfers.usedSlots, 0);
    },
  );

  test(
    'a waiting batch uses the slot freed by another job after queued work',
    () async {
      final transfers = await _notifier(
        TransferJournal(MemoryTransferJournalStorage()),
      );
      await transfers.setConcurrency(2);
      final source = _ParallelBackend('source')
        ..file('/a', 'a')
        ..file('/b', 'b')
        ..file('/c', 'c')
        ..file('/d', 'd');
      final target = _ParallelBackend('target');
      final gates = {
        for (final name in ['a', 'b', 'c', 'd'])
          name: target.blockWrite('/target/$name'),
      };
      addTearDown(() {
        for (final gate in gates.values) {
          if (!gate.isCompleted) gate.complete();
        }
      });
      Future<void> start(List<String> names) async =>
          transfers.runFileOperation(
            await _plan(source, target, selected: names),
            control: FileOperationControl(),
          );
      final first = start(['/a']);
      await target.writing('/target/a');
      final batch = start(['/b', '/c']);
      await target.writing('/target/b');
      final queued = start(['/d']);
      await _until(transfers, () => transfers.queuedCount == 1);

      gates['a']!.complete();
      await target.writing('/target/d').timeout(const Duration(seconds: 5));
      expect(target.writeStarts['/target/c']!.isCompleted, isFalse);
      gates['d']!.complete();
      await target.writing('/target/c').timeout(const Duration(seconds: 5));
      expect(gates['b']!.isCompleted, isFalse);
      expect(transfers.usedSlots, 2);
      gates['b']!.complete();
      gates['c']!.complete();
      await Future.wait([first, batch, queued]);
      expect(target.writes, 4);
      expect(transfers.usedSlots, 0);
    },
  );

  test(
    'separate folder drops share the parent but protect every descendant',
    () async {
      final transfers = await _notifier(
        TransferJournal(MemoryTransferJournalStorage()),
      );
      await transfers.setConcurrency(3);
      final source = _ParallelBackend('source')
        ..file('/alpha/same.bin', 'one')
        ..file('/beta/same.bin', 'two')
        ..file('/other.bin', 'other');
      final target = _ParallelBackend('target');
      final first = await _temporaryDrop(source, target, ['/alpha']);
      final second = await _temporaryDrop(source, target, ['/beta']);
      final gate = target.blockWrite('/target/alpha/same.bin');
      Future<void> start(FileOperationPlan plan) async {
        await transfers.runFileOperation(
          plan,
          control: FileOperationControl(),
          resolveConflict: (_, _) async => fail('Unexpected conflict'),
        );
      }

      final active = start(first);
      try {
        await target
            .writing('/target/alpha/same.bin')
            .timeout(const Duration(seconds: 5));
        final child = await _plan(
          source,
          target,
          selected: ['/other.bin'],
          target: '/target/alpha',
        );
        final waiting = start(child);
        await _until(transfers, () => transfers.queuedCount == 1);
        expect(
          transfers.queueBlockedReason(transfers.queuedIds.single),
          'Path busy',
        );
        await start(second).timeout(const Duration(seconds: 5));
        expect(target.bytes['/target/beta/same.bin'], utf8.encode('two'));
        expect(target.bytes, isNot(contains('/target/alpha/other.bin')));
        gate.complete();
        await waiting;
        expect(target.bytes['/target/alpha/other.bin'], utf8.encode('other'));
      } finally {
        if (!gate.isCompleted) gate.complete();
        await active;
      }
    },
  );

  test(
    'jobs sharing a missing parent wait while other destinations proceed',
    () async {
      final transfers = await _notifier(
        TransferJournal(MemoryTransferJournalStorage()),
      );
      await transfers.setConcurrency(3);
      final source = _ParallelBackend('source')..file('/a', 'content');
      final target = _ParallelBackend('target');
      final first = await _plan(source, target, target: '/target/new/left');
      final sibling = await _plan(source, target, target: '/target/new/right');
      final other = await _plan(source, target, target: '/target/elsewhere');
      expect(first.destinationReservationRoot, '/target/new');
      expect(sibling.destinationReservationRoot, '/target/new');
      expect(other.destinationReservationRoot, '/target/elsewhere');
      final gate = target.blockWrite('/target/new/left/a');
      Future<void> start(FileOperationPlan plan) async {
        await transfers.runFileOperation(plan, control: FileOperationControl());
      }

      final active = start(first);
      try {
        await target
            .writing('/target/new/left/a')
            .timeout(const Duration(seconds: 5));
        final waiting = start(sibling);
        await _until(transfers, () => transfers.queuedCount == 1);
        expect(
          transfers.queueBlockedReason(transfers.queuedIds.single),
          'Path busy',
        );
        await start(other).timeout(const Duration(seconds: 5));
        expect(target.bytes['/target/elsewhere/a'], utf8.encode('content'));
        expect(target.directories, isNot(contains('/target/new/right')));
        gate.complete();
        await waiting;
        expect(target.bytes['/target/new/right/a'], utf8.encode('content'));
      } finally {
        if (!gate.isCompleted) gate.complete();
        await active;
      }
    },
  );

  test(
    'independent queued uploads share a folder while collisions wait',
    () async {
      final transfers = await _notifier(
        TransferJournal(MemoryTransferJournalStorage()),
      );
      await transfers.setConcurrency(3);
      final source = _ParallelBackend('source')
        ..file('/a', 'first')
        ..file('/b', 'second')
        ..file('/c', 'third');
      final target = _ParallelBackend('target');
      final gate = target.blockWrite('/target/a');
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final first = transfers.runFileOperation(
        await _plan(source, target, selected: ['/a']),
        control: FileOperationControl(),
        resolveConflict: (_, _) async => fail('Unexpected conflict'),
      );
      await target.writing('/target/a');
      final same = transfers.runFileOperation(
        await _plan(source, target, selected: ['/a']),
        control: FileOperationControl(),
      );
      await _until(transfers, () => transfers.queuedCount == 1);
      expect(
        transfers.queueBlockedReason(transfers.queuedIds.single),
        'Path busy',
      );
      await transfers
          .runFileOperation(
            await _plan(source, target, selected: ['/b']),
            control: FileOperationControl(),
            resolveConflict: (_, _) async => fail('Unexpected conflict'),
          )
          .timeout(const Duration(seconds: 8));
      expect(target.bytes['/target/b'], utf8.encode('second'));
      expect(target.writes, 2);
      final late = await _plan(source, target, selected: ['/c']);
      target.file('/target/c', 'other');
      await transfers
          .runFileOperation(
            late,
            control: FileOperationControl(),
            resolveConflict: (_, _) async =>
                fail('A sibling still owns its path'),
          )
          .timeout(const Duration(seconds: 8));
      expect(target.bytes['/target/c'], utf8.encode('other'));
      expect(late.entries.single.outcome, FileOperationOutcome.needsDecision);
      gate.complete();
      await Future.wait([first, same]);
      expect(target.bytes['/target/a'], utf8.encode('first'));
      expect(target.writes, 2);
      expect(transfers.queueSummary.waiting, 2);
    },
  );

  test(
    'separate temporary drops share a folder and keep both skips active names',
    () async {
      final transfers = await _notifier(
        TransferJournal(MemoryTransferJournalStorage()),
      );
      await transfers.setConcurrency(3);
      final source = _ParallelBackend('source')
        ..file('/a (1).txt', 'busy')
        ..file('/a.txt', 'new a')
        ..file('/b.txt', 'new b')
        ..file('/a (2).txt', 'queued');
      final target = _ParallelBackend('target');
      final busy = target.blockWrite('/target/a (1).txt');
      final last = target.blockWrite('/target/b (1).txt');
      addTearDown(() {
        if (!busy.isCompleted) busy.complete();
        if (!last.isCompleted) last.complete();
      });
      final first = transfers.runFileOperation(
        await _temporaryDrop(source, target, ['/a (1).txt']),
        control: FileOperationControl(),
        resolveDetailedConflict: (_, _) async => fail('Unexpected conflict'),
      );
      await target.writing('/target/a (1).txt');
      final plan = await _temporaryDrop(source, target, ['/a.txt', '/b.txt']);
      final competing = await _temporaryDrop(source, target, ['/a (2).txt']);
      target.file('/target/a.txt', 'original a');
      target.file('/target/b.txt', 'original b');
      var prompts = 0;
      final second = transfers.runFileOperation(
        plan,
        control: FileOperationControl(),
        resolveDetailedConflict: (_, _) async {
          prompts++;
          return const FileConflictResolution(
            FileConflictDecision.keepBoth,
            applyToAll: true,
          );
        },
      );
      await target
          .writing('/target/b (1).txt')
          .timeout(const Duration(seconds: 5));
      expect(prompts, 1);
      expect(target.bytes['/target/a (2).txt'], utf8.encode('new a'));
      expect(transfers.usedSlots, 2);
      final third = transfers.runFileOperation(
        competing,
        control: FileOperationControl(),
        resolveConflict: (_, _) async => FileConflictDecision.skip,
      );
      await _until(transfers, () => transfers.queuedCount == 1);
      expect(
        transfers.queueBlockedReason(transfers.queuedIds.single),
        'Path busy',
      );
      last.complete();
      await Future.wait([second, third]).timeout(const Duration(seconds: 5));
      expect(competing.entries.single.outcome, FileOperationOutcome.skipped);
      expect(target.bytes['/target/a.txt'], utf8.encode('original a'));
      expect(target.bytes['/target/b.txt'], utf8.encode('original b'));
      expect(target.bytes['/target/b (1).txt'], utf8.encode('new b'));
      expect(target.bytes['/target/a (2).txt'], utf8.encode('new a'));
      busy.complete();
      await first;
      expect(target.bytes['/target/a (1).txt'], utf8.encode('busy'));
      expect(transfers.usedSlots, 0);
    },
  );

  for (final decision in [
    FileConflictDecision.renameSource,
    FileConflictDecision.renameDestination,
  ]) {
    test(
      'a temporary drop cannot take a busy sibling with ${decision.name}',
      () async {
        final transfers = await _notifier(
          TransferJournal(MemoryTransferJournalStorage()),
        );
        await transfers.setConcurrency(2);
        final source = _ParallelBackend('source')
          ..file('/a', 'first')
          ..file('/b', 'second');
        final target = _ParallelBackend('target');
        final gate = target.blockWrite('/target/a');
        addTearDown(() {
          if (!gate.isCompleted) gate.complete();
        });
        final first = transfers.runFileOperation(
          await _temporaryDrop(source, target, ['/a']),
          control: FileOperationControl(),
          resolveConflict: (_, _) async => fail('Unexpected conflict'),
        );
        await target.writing('/target/a');
        final plan = await _temporaryDrop(source, target, ['/b']);
        target.file('/target/b', 'original');
        await transfers
            .runFileOperation(
              plan,
              control: FileOperationControl(),
              resolveDetailedConflict: (_, _) async =>
                  FileConflictResolution(decision, name: 'a'),
            )
            .timeout(const Duration(seconds: 5));
        expect(plan.entries.single.outcome, FileOperationOutcome.failed);
        expect(plan.entries.single.message, contains('already occupied'));
        expect(target.bytes['/target/b'], utf8.encode('original'));
        expect(target.bytes['/target/a'], isNull);
        expect(target.writes, 1);
        gate.complete();
        await first;
        expect(target.bytes['/target/a'], utf8.encode('first'));
      },
    );
  }

  test(
    'an open conflict dialog reserves sibling names until the job finishes',
    () async {
      final transfers = await _notifier(
        TransferJournal(MemoryTransferJournalStorage()),
      );
      await transfers.setConcurrency(3);
      final source = _ParallelBackend('source')
        ..file('/a', 'first')
        ..file('/b', 'second');
      final target = _ParallelBackend('target');
      final plan = await _plan(source, target, selected: ['/a']);
      target.file('/target/a', 'other');
      final opened = Completer<void>();
      final decision = Completer<FileConflictDecision>();
      addTearDown(() {
        if (!decision.isCompleted) decision.complete(FileConflictDecision.skip);
      });
      final first = transfers.runFileOperation(
        plan,
        control: FileOperationControl(),
        resolveConflict: (_, _) {
          opened.complete();
          return decision.future;
        },
      );
      await opened.future.timeout(const Duration(seconds: 8));
      final sibling = transfers.runFileOperation(
        await _plan(source, target, selected: ['/b']),
        control: FileOperationControl(),
      );
      await _until(transfers, () => transfers.queuedCount == 1);
      expect(
        transfers.queueBlockedReason(transfers.queuedIds.single),
        'Path busy',
      );
      expect(target.writes, 0);
      decision.complete(FileConflictDecision.skip);
      await Future.wait([first, sibling]);
      expect(target.bytes['/target/a'], utf8.encode('other'));
      expect(target.bytes['/target/b'], utf8.encode('second'));
    },
  );

  test(
    'keep both reserves sibling counters when a previewed name is taken',
    () async {
      final source = _ParallelBackend('source')
        ..file('/alpha/a.txt', 'one')
        ..file('/beta/a.txt', 'two')
        ..file('/gamma/a.txt', 'three');
      final target = _ParallelBackend('target')
        ..file('/target/a.txt', 'original');
      final plan = await _plan(
        source,
        target,
        options: const FileOperationOptions(
          fileConflict: FileConflictPolicy.keepBoth,
        ),
      );
      expect(plan.entries.map((entry) => entry.destination), [
        '/target/a (1).txt',
        '/target/a (2).txt',
        '/target/a (3).txt',
      ]);
      target.file('/target/a (2).txt', 'late');
      final transfers = await _notifier(
        TransferJournal(MemoryTransferJournalStorage()),
      );
      await transfers.setConcurrency(3);
      await transfers.runFileOperation(plan, control: FileOperationControl());
      expect(target.bytes, {
        '/target/a.txt': utf8.encode('original'),
        '/target/a (1).txt': utf8.encode('one'),
        '/target/a (2).txt': utf8.encode('late'),
        '/target/a (3).txt': utf8.encode('three'),
        '/target/a (4).txt': utf8.encode('two'),
      });
      expect(transfers.usedSlots, 0);
    },
  );

  for (final rebuilt in [true, false]) {
    test(
      rebuilt
          ? 'keep both serializes rebuilt plans'
          : 'keep both respects saved checkpoints',
      () async {
        final source = _ParallelBackend('source')
          ..file('/a', 'one')
          ..file('/b', 'two');
        final target = _ParallelBackend('target')
          ..file('/target/a', 'original')
          ..file('/target/b', 'original');
        final plan = await _plan(
          source,
          target,
          options: const FileOperationOptions(
            fileConflict: FileConflictPolicy.keepBoth,
          ),
        );
        if (!rebuilt) {
          plan.entries.last.recovery!['phase'] = 'prepared';
        }
        var requests = 0;
        await const FileOperationService().execute(
          rebuilt
              ? FileOperationPlan(
                  source: source,
                  destination: target,
                  targetDirectory: plan.targetDirectory,
                  entries: plan.entries,
                  options: plan.options,
                  errors: const [],
                )
              : plan,
          control: FileOperationControl(),
          tryBorrowCopySlot: () {
            requests++;
            return null;
          },
        );
        expect(requests, 0);
        expect(target.bytes['/target/a (1)'], utf8.encode('one'));
        expect(target.bytes['/target/b (1)'], utf8.encode('two'));
      },
    );
  }

  test(
    'skip all and excluded entries keep three independent copies running',
    () async {
      final source = _ParallelBackend('source')
        ..file('/first', 'ask')
        ..file('/a', 'a')
        ..file('/taken', 'skip')
        ..file('/old/sub/untouched', 'skip subtree')
        ..file('/b', 'b')
        ..file('/empty', '')
        ..file('/c', 'c');
      final target = _ParallelBackend('target')
        ..file('/target/first', 'first')
        ..file('/target/taken', 'taken')
        ..file('/target/old/sub/untouched', 'original')
        ..file('/target/c', 'removed after preview');
      final plan = await _plan(
        source,
        target,
        selected: ['/first', '/a', '/taken', '/old', '/b', '/empty', '/c'],
        options: const FileOperationOptions(
          directoryConflict: DirectoryConflictPolicy.skip,
          minimumSize: 1,
        ),
      );
      expect(plan.entries.last.existing, isNotNull);
      target.bytes.remove('/target/c');
      final transfers = await _notifier(
        TransferJournal(MemoryTransferJournalStorage()),
      );
      await transfers.setConcurrency(3);
      final paths = ['/target/a', '/target/b', '/target/c'];
      final gates = paths.map(target.blockWrite).toList();
      final decisions = <String>[];
      final run = transfers.runFileOperation(
        plan,
        control: FileOperationControl(),
        resolveDetailedConflict: (entry, existing) async {
          decisions.add(entry.source.name);
          return const FileConflictResolution(
            FileConflictDecision.skip,
            applyToAll: true,
          );
        },
      );
      try {
        await Future.wait(paths.map(target.writing))
            .timeout(const Duration(seconds: 5));
        expect(transfers.usedSlots, 3);
        expect(decisions, ['first']);
      } finally {
        for (final gate in gates) {
          gate.complete();
        }
        await run;
      }
      expect(transfers.usedSlots, 0);
      expect(target.writes, 3);
      expect(target.bytes['/target/c'], utf8.encode('c'));
      expect(target.bytes['/target/taken'], utf8.encode('taken'));
      expect(
        target.bytes['/target/old/sub/untouched'],
        utf8.encode('original'),
      );
      expect(target.bytes, isNot(contains('/target/empty')));
      expect(transfers.operations.single.totalBytes, 3);
    },
  );

  test(
    'mixed selection overlaps a merge but drains before a file conflict',
    () async {
      final source = _ParallelBackend('source')
        ..file('/loose', 'a')
        ..file('/album/new', 'b')
        ..file('/taken', 'c');
      final target = _ParallelBackend('target')
        ..file('/target/album/keep', 'original')
        ..file('/target/taken', 'occupied');
      final plan = await _plan(
        source,
        target,
        selected: ['/loose', '/album', '/taken'],
      );
      expect(plan.hasIsolatedFolderTargets, isFalse);
      expect(plan.hasFixedFileTargets, isFalse);
      final transfers = await _notifier(
        TransferJournal(MemoryTransferJournalStorage()),
      );
      await transfers.setConcurrency(2);
      final first = target.blockWrite('/target/loose');
      final second = target.blockWrite('/target/album/new');
      final decisions = <String>[];
      final run = transfers.runFileOperation(
        plan,
        control: FileOperationControl(),
        resolveConflict: (entry, existing) async {
          expect(target.bytes['/target/loose'], utf8.encode('a'));
          expect(target.bytes['/target/album/new'], utf8.encode('b'));
          decisions.add(entry.source.name);
          return FileConflictDecision.skip;
        },
      );
      try {
        await Future.wait([
          target.writing('/target/loose'),
          target.writing('/target/album/new'),
        ]).timeout(const Duration(seconds: 5));
        expect(transfers.usedSlots, 2);
        expect(decisions, isEmpty);
      } finally {
        first.complete();
        second.complete();
        await run;
      }
      expect(decisions, ['taken']);
      expect(target.bytes['/target/album/keep'], utf8.encode('original'));
      expect(target.bytes['/target/taken'], utf8.encode('occupied'));
      expect(transfers.usedSlots, 0);
    },
  );

  test(
    'a late folder conflict drains earlier copies and skip protects children',
    () async {
      final source = _ParallelBackend('source')
        ..file('/alpha/a', 'a')
        ..file('/beta/sub/b', 'b')
        ..file('/gamma/c', 'c');
      final target = _ParallelBackend('target');
      final plan = await _plan(
        source,
        target,
        selected: ['/alpha', '/beta', '/gamma'],
        options: const FileOperationOptions(
          directoryConflict: DirectoryConflictPolicy.ask,
        ),
      );
      expect(plan.hasIsolatedFolderTargets, isTrue);
      target.file('/target/beta/existing', 'original');
      final gate = target.blockWrite('/target/alpha/a');
      var leases = 0;
      final decisions = <String>[];
      final run = const FileOperationService().execute(
        plan,
        control: FileOperationControl(),
        tryBorrowCopySlot: () {
          leases++;
          return () => leases--;
        },
        resolveConflict: (entry, existing) async {
          expect(target.bytes['/target/alpha/a'], utf8.encode('a'));
          expect(leases, 0);
          decisions.add(entry.source.name);
          return FileConflictDecision.skip;
        },
      );
      try {
        await target
            .writing('/target/alpha/a')
            .timeout(const Duration(seconds: 5));
        expect(decisions, isEmpty);
      } finally {
        gate.complete();
        await run;
      }
      expect(decisions, ['beta']);
      expect(target.directories, isNot(contains('/target/beta/sub')));
      expect(target.bytes['/target/beta/existing'], utf8.encode('original'));
      expect(target.bytes['/target/gamma/c'], utf8.encode('c'));
      expect(target.writes, 2);
      expect(leases, 0);
    },
  );

  test(
    'late conflicts drain running siblings before asking in plan order',
    () async {
      final source = _ParallelBackend('source')
        ..file('/a', 'a')
        ..file('/b', 'b')
        ..file('/c', 'c')
        ..file('/d', 'd');
      final target = _ParallelBackend('target');
      final plan = await _plan(source, target);
      target.file('/target/b', 'existing b');
      target.file('/target/c', 'existing c');
      final gate = target.blockWrite('/target/a');
      final decisions = <String>[];
      var leases = 0;
      final run = const FileOperationService().execute(
        plan,
        control: FileOperationControl(),
        tryBorrowCopySlot: () {
          if (leases == 2) return null;
          leases++;
          return () {
            leases--;
          };
        },
        resolveConflict: (entry, existing) async {
          expect(target.bytes['/target/a'], utf8.encode('a'));
          expect(leases, 0);
          decisions.add(entry.source.name);
          return FileConflictDecision.skip;
        },
      );
      await target.writing('/target/a');
      expect(decisions, isEmpty);
      gate.complete();
      await run;
      expect(decisions, ['b', 'c']);
      expect(target.bytes['/target/b'], utf8.encode('existing b'));
      expect(target.bytes['/target/c'], utf8.encode('existing c'));
      expect(target.bytes['/target/d'], utf8.encode('d'));
      expect(leases, 0);
    },
  );

  test('serial setting and cancellation never start the next file', () async {
    final transfers = await _notifier(
      TransferJournal(MemoryTransferJournalStorage()),
    );
    await transfers.setConcurrency(1);
    final source = _ParallelBackend('source')
      ..file('/a', 'a')
      ..file('/b', 'b');
    final target = _ParallelBackend('target');
    final gate = target.blockWrite('/target/a');
    final control = FileOperationControl();
    final run = transfers.runFileOperation(
      await _plan(source, target),
      control: control,
    );
    await target.writing('/target/a');
    expect(transfers.usedSlots, 1);
    control.cancel();
    gate.complete();
    await run;
    expect(target.writes, 1);
    expect(transfers.usedSlots, 0);
    expect(
      transfers.savedJob(transfers.operations.single.id)!.status,
      TransferJobStatus.cancelled,
    );
  });

  test(
    'recovery admission and finalization each retain one exclusive owner',
    () async {
      final storage = _JournalGate();
      final journal = TransferJournal(storage);
      final source = _MemoryBackend('source')..file('/source/a', 'payload');
      final destination = _MemoryBackend('destination');
      final plan = await _plan(source, destination);
      await journal.create('recover_once', plan);
      await journal.setStatus('recover_once', TransferJobStatus.interrupted);
      final transfers = await _notifier(journal);
      await transfers.setConcurrency(0);
      storage.block((event) => event['kind'] == 'options');
      final owner = FileOperationControl();
      final run = transfers.runFileOperation(
        plan,
        recoveryJobId: 'recover_once',
        control: owner,
      );
      await storage.entered!.future;
      expect(transfers.isJobLive('recover_once'), isTrue);
      final other = FileOperationControl();
      await expectLater(
        transfers.runFileOperation(
          plan,
          recoveryJobId: 'recover_once',
          control: other,
        ),
        throwsStateError,
      );
      await expectLater(
        transfers.dismissSavedJob('recover_once'),
        throwsStateError,
      );
      expect(destination.writes, 0);
      storage.release!.complete();
      await _until(transfers, () => transfers.isQueued('recover_once'));
      transfers.pauseOperations(['recover_once']);
      expect(owner.isPaused, isTrue);
      expect(other.isPaused, isFalse);
      expect(transfers.operations, hasLength(1));

      storage.block(
        (event) =>
            event['kind'] == 'state' &&
            event['status'] == TransferJobStatus.cancelled.name,
      );
      transfers.cancelOperations(['recover_once']);
      await storage.entered!.future;
      expect(transfers.isJobLive('recover_once'), isTrue);
      expect(transfers.queueSummary.cancelling, 1);
      transfers.removeOperation('recover_once');
      expect(transfers.operations, hasLength(1));
      await expectLater(
        transfers.runFileOperation(
          plan,
          recoveryJobId: 'recover_once',
          control: FileOperationControl(),
        ),
        throwsStateError,
      );
      storage.release!.complete();
      await run;
      expect(transfers.isJobLive('recover_once'), isFalse);
      expect(transfers.queueSummary.cancelled, 1);
      expect(journal.job('recover_once')!.status, TransferJobStatus.cancelled);
      expect(destination.writes, 0);
      expect(source.bytes['/source/a'], utf8.encode('payload'));
    },
  );

  test(
    'queue pause persists separately and preserves individual pauses',
    () async {
      final storage = MemoryTransferJournalStorage();
      final transfers = await _notifier(TransferJournal(storage));
      await transfers.setConcurrency(2);
      await transfers.setQueuePaused(true);
      final source = _MemoryBackend('source')
        ..file('/a', 'first')
        ..file('/b', 'second');
      final destination = _MemoryBackend('destination');
      final firstControl = FileOperationControl();
      final first = transfers.runFileOperation(
        await _plan(source, destination, selected: ['/a']),
        control: firstControl,
      );
      await _until(transfers, () => transfers.queuedCount == 1);
      final firstId = transfers.queuedIds.single;
      final second = transfers.runFileOperation(
        await _plan(source, destination, selected: ['/b'], target: '/other'),
        control: FileOperationControl(),
      );
      await _until(transfers, () => transfers.queuedCount == 2);
      expect(transfers.maxConcurrent, 2);
      expect(destination.writes, 0);
      expect(transfers.queueSummary.queued, 2);
      transfers.pauseOperations([firstId]);
      await transfers.setQueuePaused(false);
      await second;
      expect(firstControl.isPaused, isTrue);
      expect(transfers.queueSummary.paused, 1);
      expect(transfers.queueSummary.completed, 1);
      expect(transfers.queueSummary.totalBytes, 5);
      expect(destination.bytes.containsKey('/target/a'), isFalse);
      transfers.resumeOperations([firstId]);
      await first;
      await transfers.setQueuePaused(true);
      final restarted = await _notifier(TransferJournal(storage));
      expect(restarted.queuePaused, isTrue);
      expect(restarted.maxConcurrent, 2);
      expect(restarted.queuedCount, 0);
      expect(destination.writes, 2);
    },
  );

  test(
    'clearing completed history retains a job until finalization settles',
    () async {
      final journal = TransferJournal(MemoryTransferJournalStorage());
      final audit = _AuditGate();
      final transfers = await _notifier(journal, audit: audit);
      final source = _MemoryBackend('source')..file('/a', 'complete payload');
      final destination = _MemoryBackend('destination');
      final run = transfers.runFileOperation(
        await _plan(source, destination),
        control: FileOperationControl(),
      );
      await audit.entered.future;
      final id = transfers.operations.single.id;
      expect(journal.job(id)!.status, TransferJobStatus.completed);
      expect(transfers.isJobLive(id), isTrue);
      await transfers.clearSavedCompleted();
      transfers.clearFinishedOperations();
      transfers.removeOperation(id);
      expect(transfers.operations, hasLength(1));
      expect(transfers.savedJobs, hasLength(1));
      audit.release.complete();
      await run;
      expect(transfers.isJobLive(id), isFalse);
      await transfers.clearSavedCompleted();
      expect(transfers.operations, isEmpty);
      expect(transfers.savedJobs, isEmpty);
      expect(destination.bytes['/target/a'], utf8.encode('complete payload'));
    },
  );

  test(
    'empty queue durably removes failed, cancelled and completed history',
    () async {
      final storage = MemoryTransferJournalStorage();
      final journal = TransferJournal(storage);
      final source = _MemoryBackend('source')..file('/a', 'payload');
      final destination = _MemoryBackend('destination');
      final plan = await _plan(source, destination);
      await journal.create('failed', plan);
      plan.entries.single
        ..outcome = FileOperationOutcome.failed
        ..message = 'The destination denied write access.';
      await journal.saveEntries('failed', plan.entries);
      await journal.setStatus(
        'failed',
        TransferJobStatus.failed,
        message: 'Some items need review. Completed items are retained.',
      );
      await journal.create('cancelled', plan);
      await journal.setStatus('cancelled', TransferJobStatus.cancelled);
      await journal.create('completed', plan);
      await journal.setStatus('completed', TransferJobStatus.completed);

      final transfers = await _notifier(journal);
      expect(transfers.savedJobs, hasLength(3));
      // Failed and cancelled jobs both remain visible after restart.
      expect(transfers.operations, hasLength(2));
      expect(
        transfers.operations.singleWhere((op) => op.id == 'failed').error,
        'The destination denied write access.',
      );
      expect(await transfers.clearQueue(), 3);
      expect(transfers.savedJobs, isEmpty);
      expect(transfers.operations, isEmpty);

      final restarted = await _notifier(TransferJournal(storage));
      expect(restarted.savedJobs, isEmpty);
      expect(restarted.operations, isEmpty);
    },
  );

  test('backup restoration rejects active workers and holds queued dispatch through verification', () async {
    final journal = TransferJournal(MemoryTransferJournalStorage());
    final source = _MemoryBackend('source')
      ..file('/a', 'new')
      ..file('/b', 'active')
      ..file('/c', 'queued');
    final destination = _BackupBackend('destination')
      ..file('/target/backup', 'previous');
    final recoveryPlan = await _plan(source, destination, selected: ['/a']);
    recoveryPlan.entries.single
      ..outcome = FileOperationOutcome.failed
      ..recovery = {
        'backupPath': '/target/backup',
        'backupSha256': sha256.convert(utf8.encode('previous')).toString(),
      };
    await journal.create('restore', recoveryPlan);
    await journal.setStatus('restore', TransferJobStatus.failed);
    final transfers = await _notifier(journal);
    final writerGate = destination.blockWrite('/other/b');
    final active = transfers.runFileOperation(
      await _plan(source, destination, selected: ['/b'], target: '/other'),
      control: FileOperationControl(),
    );
    await destination.writing('/other/b');
    await expectLater(
      transfers.restoreSavedBackup(
        'restore',
        0,
        destination,
        FileOperationControl(),
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'Wait for running transfers to finish before restoring a backup.',
        ),
      ),
    );
    expect(destination.backupReads, 0);
    expect(destination.moves, 0);
    expect(destination.bytes['/target/backup'], utf8.encode('previous'));
    writerGate.complete();
    await active;

    destination
      ..backupReadStarted = Completer<void>()
      ..backupReadGate = Completer<void>();
    final restore = transfers.restoreSavedBackup(
      'restore',
      0,
      destination,
      FileOperationControl(),
    );
    await destination.backupReadStarted!.future;
    expect(transfers.isJobLive('restore'), isTrue);
    final queued = transfers.runFileOperation(
      await _plan(source, destination, selected: ['/c']),
      control: FileOperationControl(),
    );
    await _until(transfers, () => transfers.queuedCount == 1);
    expect(
      transfers.queueBlockedReason(transfers.queuedIds.single),
      'Saving queue changes',
    );
    expect(destination.writes, 1);
    expect(destination.moves, 0);
    destination.backupReadGate!.complete();
    await Future.wait([restore, queued]);
    expect(destination.moves, 1);
    expect(destination.bytes.containsKey('/target/backup'), isFalse);
    expect(destination.bytes['/target/a'], utf8.encode('previous'));
    expect(destination.bytes['/target/c'], utf8.encode('queued'));
    expect(journal.job('restore')!.entries.single.phase, 'backupRestored');
    expect(transfers.isJobLive('restore'), isFalse);
    expect(transfers.queuePaused, isFalse);
  });

  test('schedule changes hold dispatch until durable and respect concurrent queue pause', () async {
    final journal = _QueueUpdateGate(MemoryTransferJournalStorage());
    final transfers = await _notifier(journal);
    await transfers.setConcurrency(1);
    final source = _MemoryBackend('source')
      ..file('/a', 'first')
      ..file('/b', 'second');
    final destination = _MemoryBackend('destination');
    final gate = destination.blockWrite('/target/a');
    final first = transfers.runFileOperation(
      await _plan(source, destination, selected: ['/a']),
      control: FileOperationControl(),
    );
    await destination.writing('/target/a');
    await expectLater(
      transfers.setScheduledStart(
        transfers.operations.single.id,
        DateTime.now().add(const Duration(hours: 1)),
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('already started or finished'),
        ),
      ),
    );
    final second = transfers.runFileOperation(
      await _plan(source, destination, selected: ['/b'], target: '/other'),
      control: FileOperationControl(),
    );
    await _until(transfers, () => transfers.queuedCount == 1);
    final id = transfers.queuedIds.single;
    final scheduledAt = DateTime.now().toUtc().add(const Duration(hours: 1));
    journal.holdNextUpdate = true;
    final reschedule = transfers.setScheduledStart(id, scheduledAt);
    await journal.entered.future;
    final pause = transfers.setQueuePaused(true);
    gate.complete();
    await first;
    expect(destination.writes, 1);
    expect(transfers.queueBlockedReason(id), 'Saving queue changes');
    journal.release.complete();
    await Future.wait([reschedule, pause]);
    expect(transfers.queuePaused, isTrue);
    expect(journal.job(id)!.scheduledAt, scheduledAt);
    expect(transfers.queueSummary.scheduled, 1);
    await transfers.setScheduledStart(id, null);
    expect(journal.job(id)!.scheduledAt, isNull);
    expect(transfers.queueSummary.queued, 1);
    expect(destination.writes, 1);
    await transfers.setQueuePaused(false);
    await second;
    expect(destination.bytes['/other/b'], utf8.encode('second'));
  });

  test(
    'moving a shared source waits for its reader while disjoint jobs run',
    () async {
      final transfers = await _notifier(
        TransferJournal(MemoryTransferJournalStorage()),
      );
      await transfers.setConcurrency(3);
      final source = _MemoryBackend('source')
        ..file('/a', 'shared')
        ..file('/unrelated', 'independent');
      final firstTarget = _MemoryBackend('copy-target');
      final moveTarget = _MemoryBackend('move-target');
      final otherTarget = _MemoryBackend('other-target');
      final gate = firstTarget.blockWrite('/target/a');
      final first = transfers.runFileOperation(
        await _plan(source, firstTarget, selected: ['/a']),
        control: FileOperationControl(),
      );
      await firstTarget.writing('/target/a');
      final move = transfers.runFileOperation(
        await _plan(
          source,
          moveTarget,
          selected: ['/a'],
          options: const FileOperationOptions(kind: FileOperationKind.move),
        ),
        control: FileOperationControl(),
      );
      await _until(transfers, () => transfers.queuedCount == 1);
      expect(
        transfers.queueBlockedReason(transfers.queuedIds.single),
        'Path busy',
      );
      await transfers.runFileOperation(
        await _plan(source, otherTarget, selected: ['/unrelated']),
        control: FileOperationControl(),
      );
      expect(
        otherTarget.bytes['/target/unrelated'],
        utf8.encode('independent'),
      );
      expect(moveTarget.writes, 0);
      expect(source.deletes, 0);
      gate.complete();
      await Future.wait([first, move]);
      expect(firstTarget.bytes['/target/a'], utf8.encode('shared'));
      expect(moveTarget.bytes['/target/a'], utf8.encode('shared'));
      expect(source.bytes.containsKey('/a'), isFalse);
      expect(source.deletes, 1);
    },
  );

  test('destination directory reservations cover dynamic siblings without blocking other directories', () async {
    final transfers = await _notifier(
      TransferJournal(MemoryTransferJournalStorage()),
    );
    await transfers.setConcurrency(3);
    final source = _MemoryBackend('source')
      ..file('/a', 'first')
      ..file('/b', 'second')
      ..file('/c', 'third');
    final target = _MemoryBackend('target');
    final gate = target.blockWrite('/target/a');
    final first = transfers.runFileOperation(
      await _plan(source, target, selected: ['/a']),
      control: FileOperationControl(),
    );
    await target.writing('/target/a');
    final second = transfers.runFileOperation(
      await _plan(source, target, selected: ['/b']),
      control: FileOperationControl(),
    );
    await _until(transfers, () => transfers.queuedCount == 1);
    expect(
      transfers.queueBlockedReason(transfers.queuedIds.single),
      'Path busy',
    );
    await transfers.runFileOperation(
      await _plan(source, target, selected: ['/c'], target: '/other'),
      control: FileOperationControl(),
    );
    expect(target.bytes['/other/c'], utf8.encode('third'));
    expect(target.bytes.containsKey('/target/b'), isFalse);
    gate.complete();
    await Future.wait([first, second]);
    expect(target.bytes['/target/b'], utf8.encode('second'));
  });

  test('Internxt content identity avoids downloading the source for a recovery hash', () async {
    final transfers = await _notifier(
      TransferJournal(MemoryTransferJournalStorage()),
    );
    final source = _MemoryBackend('source')
      ..file('/a', 'payload')
      ..internxtFileIds['/a'] = 'network-object-a';
    final target = _MemoryBackend('target');
    await transfers.runFileOperation(
      await _plan(source, target),
      control: FileOperationControl(),
    );

    expect(source.reads, 1);
    expect(target.bytes['/target/a'], utf8.encode('payload'));
    final saved = transfers.savedJobs.single.entries.single;
    expect(saved.source.internxtFileId, 'network-object-a');
    expect(saved.recovery['contentSha256'], sha256.convert(utf8.encode('payload')).toString());
  });

  test('Internxt content identity catches a replaced object at the same path and size', () async {
    final transfers = await _notifier(
      TransferJournal(MemoryTransferJournalStorage()),
    );
    final source = _MemoryBackend('source')
      ..file('/a', 'before')
      ..internxtFileIds['/a'] = 'old-network-object';
    final target = _MemoryBackend('target');
    final plan = await _plan(source, target);
    source.bytes['/a'] = utf8.encode('change');
    source.internxtFileIds['/a'] = 'new-network-object';

    await transfers.runFileOperation(plan, control: FileOperationControl());

    expect(source.reads, 0);
    expect(target.writes, 0);
    expect(plan.entries.single.message, contains('Source changed'));
  });

  test('queue summary excludes history and separates waiting, review, pause and schedule', () async {
    final transfers = await _notifier(
      TransferJournal(MemoryTransferJournalStorage()),
    );
    final source = _MemoryBackend('source')
      ..file('/done', 'completed history')
      ..file('/conflict', 'new')
      ..file('/failed', 'changed source')
      ..file('/queued', '12345')
      ..file('/scheduled', '1234567')
      ..file('/paused', '123456789')
      ..file('/unknown', 'unknown bytes');
    final target = _MemoryBackend('target')..file('/target/conflict', 'old');
    await transfers.runFileOperation(
      await _plan(source, target, selected: ['/done']),
      control: FileOperationControl(),
    );
    await transfers.runFileOperation(
      await _plan(source, target, selected: ['/conflict']),
      control: FileOperationControl(),
    );
    final invalid = await _plan(source, target, selected: ['/failed']);
    source.file('/failed', 'modified after review');
    await transfers.runFileOperation(invalid, control: FileOperationControl());
    final failure = invalid.entries.single.message!;
    final failedOperation = transfers.operations.singleWhere(
      (operation) => operation.error == failure,
    );
    expect(transfers.savedJob(failedOperation.id)!.message, failure);
    await transfers.setQueuePaused(true);
    final pending = <Future<void>>[];
    for (final name in ['queued', 'scheduled', 'paused', 'unknown']) {
      if (name == 'unknown') source.unknownSizes.add('/unknown');
      final admitted = Completer<void>();
      pending.add(
        transfers.runFileOperation(
          await _plan(source, target, selected: ['/$name']),
          control: FileOperationControl(),
          notBefore: name == 'scheduled'
              ? DateTime.now().add(const Duration(hours: 1))
              : null,
          onQueued: admitted.complete,
        ),
      );
      await admitted.future;
      if (name == 'paused') {
        transfers.pauseOperations([transfers.queuedIds.last]);
      }
    }
    final summary = transfers.queueSummary;
    expect(summary.totalJobs, 7);
    expect(summary.completed, 1);
    expect(summary.waiting, 1);
    expect(summary.failed, 1);
    expect(summary.queued, 2);
    expect(summary.scheduled, 1);
    expect(summary.paused, 1);
    expect(summary.running, 0);
    expect(summary.totalBytes, 21);
    expect(summary.transferredBytes, 0);
    expect(summary.bytesPerSecond, 0);
    expect(summary.hasUnknownSize, isTrue);
    expect(summary.progress, isNull);
    transfers.clearFinishedOperations();
    expect(transfers.queueSummary.completed, 0);
    expect(transfers.queueSummary.waiting, 1);
    expect(transfers.queueSummary.failed, 1);
    expect(transfers.savedJobs, hasLength(7));
    transfers.cancelOperations(transfers.queuedIds);
    await Future.wait(pending);
    expect(transfers.queueSummary.cancelled, 4);
    expect(transfers.queueSummary.totalBytes, 0);
    expect(transfers.queueSummary.hasLiveJobs, isFalse);
  });

  test('scheduled saved jobs require review after restart and keep their timestamp', () async {
    final storage = MemoryTransferJournalStorage();
    final journal = TransferJournal(storage);
    final source = _MemoryBackend('source')..file('/a', 'saved');
    final target = _MemoryBackend('target');
    final when = DateTime.now().toUtc().add(const Duration(hours: 1));
    await journal.create(
      'scheduled_restart',
      await _plan(source, target),
      priority: 10,
      scheduledAt: when,
    );
    final restarted = await _notifier(TransferJournal(storage));
    expect(restarted.savedJob('scheduled_restart')!.scheduledAt, when);
    expect(restarted.savedJob('scheduled_restart')!.priority, 10);
    expect(
      restarted.savedJob('scheduled_restart')!.status,
      TransferJobStatus.interrupted,
    );
    expect(restarted.queueSummary.interrupted, 1);
    expect(restarted.queueSummary.scheduled, 0);
    expect(restarted.queuedCount, 0);
    expect(target.writes, 0);
  });

  test(
    'claim paths respect account, case, separators and segment boundaries',
    () async {
      FileOperationPlan manual(
        _MemoryBackend source,
        String sourcePath,
        _MemoryBackend destination,
        String target, {
        FileOperationKind kind = FileOperationKind.copy,
        bool folder = false,
      }) => FileOperationPlan(
        source: source,
        destination: destination,
        targetDirectory: target,
        options: FileOperationOptions(kind: kind),
        entries: [
          FileOperationEntry(
            FileItem(
              name: source.paths.basename(sourcePath),
              path: sourcePath,
              isFolder: folder,
            ),
            destination.paths.join(target, 'copy'),
          ),
        ],
        errors: [],
      );
      bool conflicts(FileOperationPlan left, FileOperationPlan right) =>
          transferResourceClaims(left)
              .any((a) => transferResourceClaims(right).any(a.conflictsWith));
      final source = _MemoryBackend('source');
      final otherSource = _MemoryBackend('other-source');
      final a = _MemoryBackend('destination-a');
      final b = _MemoryBackend('destination-b');
      final copy = manual(source, '/photos', a, '/target', folder: true);
      expect(
        conflicts(copy, manual(source, '/photos/a', b, '/target')),
        isFalse,
      );
      expect(
        conflicts(
          copy,
          manual(
            source,
            '/photos/a',
            b,
            '/target',
            kind: FileOperationKind.move,
          ),
        ),
        isTrue,
      );
      expect(
        conflicts(
          copy,
          manual(
            source,
            '/photos-old/a',
            b,
            '/target',
            kind: FileOperationKind.move,
          ),
        ),
        isFalse,
      );
      expect(
        conflicts(
          copy,
          manual(
            otherSource,
            '/photos/a',
            b,
            '/target',
            kind: FileOperationKind.move,
          ),
        ),
        isFalse,
      );
      expect(
        conflicts(
          manual(source, r'/photos\a', a, '/target'),
          manual(
            source,
            '/photos/a',
            b,
            '/target',
            kind: FileOperationKind.move,
          ),
        ),
        isFalse,
      );
      final windows = _MemoryBackend(
        'windows',
        paths: p.windows,
        caseSensitivity: StorageCaseSensitivity.insensitive,
      );
      expect(
        conflicts(
          manual(windows, r'C:\Photos', a, '/target', folder: true),
          manual(
            windows,
            r'c:\photos\a',
            b,
            '/target',
            kind: FileOperationKind.move,
          ),
        ),
        isTrue,
      );
      expect(transferProviderNames(copy), {
        source.persistentStorageId,
        a.persistentStorageId,
      });
    },
  );

  test(
    'a same-storage move renames instead of reading the source first',
    () async {
      // A local volume publishes a move with one atomic rename. Hashing the
      // whole source before that turned a multi-gigabyte move into a full
      // disk read; the journal must not require that digest.
      final storage = _NativeMemoryBackend('local')
        ..file('/source/a.bin', 'payload');
      final transfers = await _notifier(
        TransferJournal(MemoryTransferJournalStorage()),
      );
      final plan = await _plan(
        storage,
        storage,
        selected: ['/source/a.bin'],
        options: const FileOperationOptions(kind: FileOperationKind.move),
      );
      expect(plan.canExecute, isTrue);
      await transfers.runFileOperation(plan, control: FileOperationControl());

      expect(storage.moves, 1);
      expect(
        storage.reads,
        0,
        reason: 'the source is renamed, never read',
      );
      expect(storage.bytes.containsKey('/source/a.bin'), isFalse);
      expect(storage.bytes['/target/a.bin'], isNotNull);
      expect(transfers.queueSummary.completed, 1);
      expect(transfers.queueSummary.failed, 0);
    },
  );

  test(
    'claims retain source-directory cleanup and collapse a large subtree',
    () {
      final source = _MemoryBackend('source');
      final target = _MemoryBackend('target');
      final plan = FileOperationPlan(
        source: source,
        destination: target,
        targetDirectory: '/target',
        options: const FileOperationOptions(kind: FileOperationKind.move),
        entries: [
          FileOperationEntry(
            FileItem(name: 'folder', path: '/source/folder', isFolder: true),
            '/target/folder',
          )..outcome = FileOperationOutcome.directoryCreated,
          for (var i = 0; i < 2000; i++)
            FileOperationEntry(
              FileItem(name: '$i', path: '/source/folder/$i', isFolder: false),
              '/target/folder/$i',
            ),
        ],
        errors: [],
      );
      final claims = transferResourceClaims(plan);
      expect(claims, hasLength(2));
      final sourceClaim = claims.singleWhere(
        (claim) => claim.namespace == source.persistentStorageId,
      );
      expect(sourceClaim.write, isTrue);
      expect(sourceClaim.pathSegments, ['/', 'source', 'folder']);
    },
  );
}
