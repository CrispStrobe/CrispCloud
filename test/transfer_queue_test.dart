import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:crisp_cloud/services/transfer_queue.dart';
import 'package:crisp_cloud/models/operation_progress.dart';
import 'package:crisp_storage/crisp_storage.dart' as storage;

OperationProgress _makeOp(String id) => OperationProgress(
      id: id,
      type: OperationType.upload,
      sourcePath: '/local/$id',
      targetPath: '/remote/$id',
      fileName: id,
      totalBytes: 100,
    );

void main() {
  group('Transfer scheduler file slots', () {
    test('leases count toward every provider and the global limit', () async {
      final changes = <(int, int)>[];
      late final storage.TransferScheduler<OperationProgress> queue;
      queue = storage.TransferScheduler(
        maxConcurrent: 4,
        onChanged: () => changes.add((queue.usedSlots, queue.slotsFor('copy'))),
      );
      addTearDown(queue.dispose);
      queue.setProviderLimit('source', 2);
      queue.setProviderLimit('destination', 3);
      final finish = Completer<void>();
      final operation = _makeOp('copy');
      queue.enqueue(
        storage.ScheduledTransfer(
          id: 'copy',
          providerNames: {'source', 'destination'},
          operation: operation,
          execute: () => finish.future,
        ),
      );

      expect(queue.slotsFor('missing'), 0);
      expect(changes.last, (1, 1));
      final releaseFirst = queue.tryBorrowSlot('copy')!;
      expect(changes.last, (2, 2));
      expect(queue.tryBorrowSlot('copy'), isNull);
      queue.setProviderLimit('source', 4);
      final releaseSecond = queue.tryBorrowSlot('copy')!;
      expect(changes.last, (3, 3));
      expect(queue.tryBorrowSlot('copy'), isNull);
      queue.setProviderLimit('destination', 4);
      final releaseThird = queue.tryBorrowSlot('copy')!;
      expect(changes.last, (4, 4));
      expect(queue.tryBorrowSlot('copy'), isNull);

      queue.setMaxConcurrent(2);
      expect(queue.usedSlots, 4);
      queue.pause();
      releaseFirst();
      releaseSecond();
      releaseThird();
      expect(changes.last, (1, 1));
      final notifications = changes.length;
      releaseFirst();
      expect(changes, hasLength(notifications));
      expect(queue.tryBorrowSlot('copy'), isNull);
      queue.resume();
      operation.pause();
      expect(queue.tryBorrowSlot('copy'), isNull);
      operation.resume();
      queue.setProviderRateLimit('source', minDelayMs: 1);
      expect(queue.tryBorrowSlot('copy'), isNull);
      queue.setProviderRateLimit('source', minDelayMs: 0);
      queue.tryBorrowSlot('copy')!();
      finish.complete();
      await Future<void>.delayed(Duration.zero);
      expect(changes.last, (0, 0));
    });

    test(
      'cancelled and finalized leases cannot release a replacement',
      () async {
        final queue = storage.TransferScheduler<OperationProgress>(
          maxConcurrent: 4,
        );
        addTearDown(queue.dispose);
        final finish = Completer<void>();
        final finalizing = Completer<Object?>();
        final journal = Completer<void>();
        queue.enqueue(
          storage.ScheduledTransfer(
            id: 'copy',
            operation: _makeOp('original'),
            execute: () => finish.future,
            onDone: (error) {
              finalizing.complete(error);
              return journal.future;
            },
          ),
        );
        final stale = queue.tryBorrowSlot('copy')!;
        final release = queue.tryBorrowSlot('copy')!;
        queue.cancel('copy');
        expect(queue.tryBorrowSlot('copy'), isNull);
        finish.complete();
        expect(await finalizing.future, isA<storage.TransferCancelled>());
        expect(queue.usedSlots, 3);
        release();
        expect(queue.slotsFor('copy'), 2);
        journal.complete();
        await Future<void>.delayed(Duration.zero);
        expect(queue.slotsFor('copy'), 0);

        final replacement = Completer<void>();
        queue.enqueue(
          storage.ScheduledTransfer(
            id: 'copy',
            operation: _makeOp('replacement'),
            execute: () => replacement.future,
          ),
        );
        final releaseReplacement = queue.tryBorrowSlot('copy')!;
        stale();
        release();
        expect(queue.slotsFor('copy'), 2);
        releaseReplacement();
        replacement.complete();
        await Future<void>.delayed(Duration.zero);
        expect(queue.usedSlots, 0);
      },
    );

    test(
      'paused and provider-limited batches do not block other borrowers',
      () async {
        final queue = TransferQueue(maxConcurrent: 2);
        addTearDown(queue.dispose);
        final finish = Completer<void>();
        final first = _makeOp('first');
        for (final operation in [first, _makeOp('second')]) {
          queue.enqueue(
            TransferTask(
              id: operation.id,
              operation: operation,
              providerName: operation.id,
              execute: () => finish.future,
            ),
          );
        }
        final wakes = <String>[];
        final stopFirst = queue.watchBorrowSlot(
          'first',
          () => wakes.add('first'),
        );
        final stopSecond = queue.watchBorrowSlot(
          'second',
          () => wakes.add('second'),
        );
        first.pause();
        queue.setMaxConcurrent(3);
        expect(wakes, ['second']);
        stopSecond();
        final release = queue.tryBorrowSlot('second')!;
        queue.setProviderLimit('first', 1);
        first.resume();
        queue.refresh();
        release();
        await Future<void>.delayed(Duration.zero);
        expect(wakes, ['second']);
        final nextRelease = queue.tryBorrowSlot('second')!;
        queue.setProviderLimit('first', 2);
        nextRelease();
        expect(wakes.last, 'first');
        expect(queue.tryBorrowSlot('second'), isNull);
        stopFirst();
        queue.tryBorrowSlot('first')!();
        finish.complete();
        await Future<void>.delayed(Duration.zero);
        expect(queue.usedSlots, 0);
      },
    );

    test('a woken batch can withdraw without stranding a free slot', () async {
      final queue = TransferQueue(maxConcurrent: 2);
      addTearDown(queue.dispose);
      final finish = Completer<void>();
      for (final id in ['a', 'b']) {
        queue.enqueue(
          TransferTask(
            id: id,
            operation: _makeOp(id),
            execute: () => finish.future,
          ),
        );
      }
      final wakes = <String>[];
      final withdraw = queue.watchBorrowSlot('a', () => wakes.add('a'));
      final stop = queue.watchBorrowSlot('b', () => wakes.add('b'));
      queue.setMaxConcurrent(3);
      expect(wakes, ['a']);
      withdraw();
      withdraw();
      await Future<void>.delayed(Duration.zero);
      expect(wakes, ['a', 'b']);
      stop();
      final release = queue.tryBorrowSlot('b')!;
      expect(queue.usedSlots, 3);
      release();
      finish.complete();
      await Future<void>.delayed(Duration.zero);
      expect(queue.usedSlots, 0);
    });

    test('alternate names remain reserved through finalization', () async {
      final queue = TransferQueue(maxConcurrent: 3);
      addTearDown(queue.dispose);
      TransferResourceClaim output(String name) => TransferResourceClaim(
        namespace: 'account',
        pathSegments: ['folder', name],
        write: true,
      );
      final finish = Completer<void>();
      final finalizing = Completer<void>();
      final commit = Completer<void>();
      queue.enqueue(
        TransferTask(
          id: 'owner',
          operation: _makeOp('owner'),
          resourceClaims: [output('original')],
          execute: () => finish.future,
          onDone: (_) {
            finalizing.complete();
            return commit.future;
          },
        ),
      );
      expect(queue.tryReserveNewPath('owner', output('original')), isFalse);
      expect(queue.tryReserveNewPath('owner', output('first')), isTrue);
      expect(queue.tryReserveNewPath('owner', output('second')), isTrue);
      expect(queue.tryReserveNewPath('owner', output('first')), isFalse);
      finish.complete();
      await finalizing.future;
      expect(queue.tryReserveNewPath('owner', output('late')), isFalse);
      final started = <String>[];
      for (final name in ['first', 'second', 'late']) {
        queue.enqueue(
          TransferTask(
            id: name,
            operation: _makeOp(name),
            resourceClaims: [output(name)],
            execute: () async => started.add(name),
          ),
        );
      }
      await Future<void>.delayed(Duration.zero);
      expect(started, ['late']);
      expect(queue.blockedReason('first'), 'Path busy');
      expect(queue.blockedReason('second'), 'Path busy');
      commit.complete();
      await Future<void>.delayed(Duration.zero);
      expect(started, ['late', 'first', 'second']);
      expect(queue.usedSlots, 0);
    });

    test('releasing leases dispatches ready work in queue order', () async {
      final queue = storage.TransferScheduler<OperationProgress>(
        maxConcurrent: 3,
      );
      addTearDown(queue.dispose);
      final finish = Completer<void>();
      queue.enqueue(
        storage.ScheduledTransfer(
          id: 'owner',
          operation: _makeOp('owner'),
          execute: () => finish.future,
        ),
      );
      final releaseFirst = queue.tryBorrowSlot('owner')!;
      final releaseSecond = queue.tryBorrowSlot('owner')!;
      final order = <String>[];
      void Function()? competingLease;
      queue.enqueue(
        storage.ScheduledTransfer(
          id: 'low',
          operation: _makeOp('low'),
          execute: () {
            order.add('low');
            return finish.future;
          },
        ),
      );
      queue.enqueue(
        storage.ScheduledTransfer(
          id: 'high',
          priority: 10,
          operation: _makeOp('high'),
          execute: () {
            order.add('high');
            // Return a second lease while the dispatch loop is still admitting
            // this task. Low must receive that slot before High can borrow it.
            releaseSecond();
            competingLease = queue.tryBorrowSlot('high');
            return finish.future;
          },
        ),
      );
      expect(queue.pendingCount, 2);

      releaseFirst();
      expect(order, ['high', 'low']);
      expect(competingLease, isNull);
      expect(queue.usedSlots, 3);
      expect(queue.slotsFor('owner'), 1);
      finish.complete();
      await Future<void>.delayed(Duration.zero);
      expect(queue.usedSlots, 0);
    });
  });

  group('TransferQueue', () {
    test('a borrowed file slot observes global and provider limits', () async {
      final queue = TransferQueue(maxConcurrent: 2);
      addTearDown(queue.dispose);
      queue.setProviderLimit('nas', 1);
      final finish = Completer<void>();
      final started = Completer<void>();
      queue.enqueue(TransferTask(
        id: 'copy',
        providerNames: {'nas'},
        operation: _makeOp('copy'),
        execute: () async {
          started.complete();
          await finish.future;
        },
      ));
      await started.future;
      expect(queue.tryBorrowSlot('copy'), isNull);
      queue.setProviderLimit('nas', 2);
      final release = queue.tryBorrowSlot('copy')!;
      expect(queue.tryBorrowSlot('copy'), isNull);
      final other = Completer<void>();
      queue.enqueue(TransferTask(
        id: 'other',
        operation: _makeOp('other'),
        execute: () async { other.complete(); },
      ));
      expect(queue.pendingCount, 1);
      release();
      await other.future;
      finish.complete();
    });

    test('executes tasks up to maxConcurrent', () async {
      final queue = TransferQueue(maxConcurrent: 2);
      final order = <String>[];
      final c1 = Completer<void>();
      final c2 = Completer<void>();
      final c3 = Completer<void>();

      queue.enqueue(TransferTask(
        id: 'a',
        operation: _makeOp('a'),
        execute: () async {
          order.add('a-start');
          await c1.future;
          order.add('a-end');
        },
      ));
      queue.enqueue(TransferTask(
        id: 'b',
        operation: _makeOp('b'),
        execute: () async {
          order.add('b-start');
          await c2.future;
          order.add('b-end');
        },
      ));
      queue.enqueue(TransferTask(
        id: 'c',
        operation: _makeOp('c'),
        execute: () async {
          order.add('c-start');
          await c3.future;
          order.add('c-end');
        },
      ));

      await Future.delayed(Duration.zero);

      expect(queue.activeCount, 2);
      expect(queue.pendingCount, 1);
      expect(order, ['a-start', 'b-start']);

      c1.complete();
      await Future.delayed(Duration.zero);
      await Future.delayed(Duration.zero);

      expect(order, contains('c-start'));

      c2.complete();
      c3.complete();
      await Future.delayed(const Duration(milliseconds: 50));

      expect(queue.activeCount, 0);
      expect(queue.completedCount, 3);
      queue.dispose();
    });

    test('cancels all tasks', () async {
      final queue = TransferQueue(maxConcurrent: 1);
      final neverCompletes = Completer<void>();

      final op = _makeOp('x');
      queue.enqueue(TransferTask(
        id: 'x',
        operation: op,
        execute: () => neverCompletes.future,
      ));

      final op2 = _makeOp('y');
      queue.enqueue(TransferTask(
        id: 'y',
        operation: op2,
        execute: () async {},
      ));

      queue.cancelAll();

      expect(op.isCancelled, isTrue);
      expect(op2.isCancelled, isTrue);
      expect(queue.pendingCount, 0);
      queue.dispose();
    });

    test('retries on transient error then succeeds', () async {
      final queue = TransferQueue(
        maxConcurrent: 1,
        maxRetries: 2,
        retryBaseDelay: const Duration(milliseconds: 10),
      );
      int attempts = 0;
      Object? lastError = 'sentinel';

      queue.enqueue(TransferTask(
        id: 'retry',
        operation: _makeOp('retry'),
        execute: () async {
          attempts++;
          if (attempts < 2) throw Exception('connection timeout');
        },
        onDone: (e) => lastError = e,
      ));

      await Future.delayed(const Duration(milliseconds: 200));

      expect(attempts, 2);
      expect(lastError, isNull); // succeeded on second attempt
      queue.dispose();
    });

    test('fails after max retries', () async {
      final queue = TransferQueue(
        maxConcurrent: 1,
        maxRetries: 2,
        retryBaseDelay: const Duration(milliseconds: 10),
      );
      Object? lastError;

      queue.enqueue(TransferTask(
        id: 'fail',
        operation: _makeOp('fail'),
        execute: () async => throw Exception('connection timeout'),
        onDone: (e) => lastError = e,
      ));

      await Future.delayed(const Duration(milliseconds: 500));

      expect(lastError, isNotNull);
      queue.dispose();
    });

    test('does not retry non-transient errors', () async {
      final queue = TransferQueue(
        maxConcurrent: 1,
        maxRetries: 3,
        retryBaseDelay: const Duration(milliseconds: 10),
      );
      int attempts = 0;

      queue.enqueue(TransferTask(
        id: 'perm',
        operation: _makeOp('perm'),
        execute: () async {
          attempts++;
          throw Exception('permission denied');
        },
        onDone: (e) {},
      ));

      await Future.delayed(const Duration(milliseconds: 100));

      expect(attempts, 1);
      queue.dispose();
    });

    test('clearCompleted removes finished tasks', () async {
      final queue = TransferQueue(maxConcurrent: 3);

      queue.enqueue(TransferTask(
        id: 'done',
        operation: _makeOp('done'),
        execute: () async {},
      ));

      await Future.delayed(const Duration(milliseconds: 50));

      expect(queue.completedCount, 1);
      queue.clearCompleted();
      expect(queue.completedCount, 0);
      queue.dispose();
    });

    test('onDone fires with null on success', () async {
      final queue = TransferQueue(maxConcurrent: 1);
      Object? receivedError = 'sentinel';

      queue.enqueue(TransferTask(
        id: 'ok',
        operation: _makeOp('ok'),
        execute: () async {},
        onDone: (e) => receivedError = e,
      ));

      await Future.delayed(const Duration(milliseconds: 50));

      expect(receivedError, isNull);
      queue.dispose();
    });

    test('onDone fires with error on failure', () async {
      final queue = TransferQueue(maxConcurrent: 1, maxRetries: 0);
      Object? receivedError;

      queue.enqueue(TransferTask(
        id: 'err',
        operation: _makeOp('err'),
        execute: () async => throw Exception('boom'),
        onDone: (e) => receivedError = e,
      ));

      await Future.delayed(const Duration(milliseconds: 50));

      expect(receivedError, isNotNull);
      expect(receivedError.toString(), contains('boom'));
      queue.dispose();
    });
  });
}
