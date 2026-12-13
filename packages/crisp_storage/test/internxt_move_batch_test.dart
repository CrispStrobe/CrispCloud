import 'dart:async';

import 'package:crisp_storage/internxt.dart';
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  test('admission groups are saved before their first move is sent', () async {
    final left = List.generate(
      12,
      (index) => InternxtMoveItem('$index.pdf', uuid: '$index'),
    );
    final right = <InternxtMoveItem>[];
    final recorded = <String>{};
    final groups = <int>[];
    final batch = InternxtMoveBatch(
      resolveFolder: (path) async => path,
      listFolder: (uuid) async => List.of(uuid == '/left' ? left : right),
      moveOnce: (uuid, _) async {
        expect(recorded, contains(uuid));
        right.add(left.removeAt(left.indexWhere((item) => item.uuid == uuid)));
      },
    );
    final result = await batch.run(
      '/left',
      '/right',
      List.of(left),
      concurrency: 8,
      beforeMoves: (items) async {
        groups.add(items.length);
        await Future<void>.delayed(Duration.zero);
        recorded.addAll(items.map((item) => item.uuid!));
        return true;
      },
    );
    expect(groups.first, 8);
    expect(groups.reduce((a, b) => a + b), 12);
    expect(
      result!.every((item) => item.state == InternxtMoveState.moved),
      isTrue,
    );
  });

  test(
    'a resolved folder is listed while the other path is resolving',
    () async {
      const file = InternxtMoveItem('a.pdf', uuid: 'file');
      final left = [file];
      final right = <InternxtMoveItem>[];
      final rightListed = Completer<void>();
      final batch = InternxtMoveBatch(
        resolveFolder: (path) async {
          if (path == '/left') await rightListed.future;
          return path;
        },
        listFolder: (uuid) async {
          if (uuid == '/right' && !rightListed.isCompleted) {
            rightListed.complete();
          }
          return List.of(uuid == '/left' ? left : right);
        },
        moveOnce: (_, _) async => right.add(left.removeLast()),
      );
      final result = await batch
          .run('/left', '/right', [file])
          .timeout(const Duration(seconds: 2));
      expect(result!.single.state, InternxtMoveState.moved);
    },
  );

  test('the HTTP pool spans batches and rejects reuse after disposal', () {
    var creations = 0;
    final pool = InternxtMoveHttpPool(
      createClient: () {
        creations++;
        return MockClient((_) async => fail('No request expected'));
      },
    );
    final session = InternxtTransferSession(
      driveUrl: 'https://drive.example',
      networkUrl: 'https://network.example',
      token: 'token',
      mnemonic: '',
      bucket: '',
      rootFolder: 'root',
      bridgeUser: '',
      userIdForAuth: '',
      checkCurrent: () {},
      moveHttpPool: pool,
    );
    final batch = const InternxtStreamingTransfer().moveBatch(session);
    batch.openTransport!().close();
    batch.openTransport!().close();
    expect(creations, 1);
    pool.close();
    pool.close();
    expect(() => batch.openTransport!(), throwsStateError);
  });

  test(
    'sibling paths share ancestor reads and confirmed snapshots are reused',
    () async {
      final left = [const InternxtMoveItem('a.pdf', uuid: 'file')];
      final right = <InternxtMoveItem>[];
      final reads = <String>[];
      final cache = InternxtMoveDirectoryCache(now: () => DateTime.utc(2026));
      final batch = InternxtMoveBatch(
        rootUuid: 'root',
        cache: cache,
        listFolder: (uuid) async {
          reads.add(uuid);
          return switch (uuid) {
            'root' => [
              const InternxtMoveItem('Docs', uuid: 'docs', folder: true),
            ],
            'docs' => [
              const InternxtMoveItem('Left', uuid: 'left', folder: true),
              const InternxtMoveItem('Right', uuid: 'right', folder: true),
            ],
            'left' => List.of(left),
            'right' => List.of(right),
            _ => throw StateError('Unexpected listing'),
          };
        },
        moveOnce: (uuid, target) async {
          final (from, to) = target == 'right' ? (left, right) : (right, left);
          to.add(from.removeLast());
        },
      );
      final first = await batch.run('/Docs/Left', '/Docs/Right', List.of(left));
      expect(first!.single.state, InternxtMoveState.moved);
      expect(reads, ['root', 'docs', 'left', 'right', 'left', 'right']);
      reads.clear();
      final second = await batch.run(
        '/Docs/Right',
        '/Docs/Left',
        List.of(right),
      );
      expect(second!.single.state, InternxtMoveState.moved);
      expect(reads, ['right', 'left']);
    },
  );

  test(
    'fresh folder IDs skip path walks while expired snapshots are read again',
    () async {
      var now = DateTime.utc(2026);
      const item = InternxtMoveItem('a.pdf', uuid: 'file');
      final cache = InternxtMoveDirectoryCache(now: () => now);
      cache.rememberListing('left', [item], cache.revision);
      cache.rememberListing('right', [], cache.revision);
      final reads = <String>[];
      var moved = false;
      final batch = InternxtMoveBatch(
        rootUuid: 'root',
        cache: cache,
        listFolder: (uuid) async {
          reads.add(uuid);
          if (uuid == 'root')
            fail('Captured folder IDs should bypass path walks');
          return (uuid == 'right') == moved ? [item] : [];
        },
        moveOnce: (_, __) async {
          moved = true;
        },
      );
      now = now.add(const Duration(seconds: 3));
      final result = await batch.run(
        '/Left',
        '/Right',
        [item],
        folderHints: {'/Left': ('left', now), '/Right': ('right', now)},
      );
      expect(result!.single.state, InternxtMoveState.moved);
      expect(reads, ['left', 'right', 'left', 'right']);
    },
  );

  test(
    'folder identities outlive listings and folder mutations clear them',
    () async {
      var now = DateTime.utc(2026);
      final cache = InternxtMoveDirectoryCache(now: () => now);
      const file = InternxtMoveItem('a.pdf', uuid: 'file');
      final left = [file];
      final right = <InternxtMoveItem>[];
      final reads = <String>[];
      final batch = InternxtMoveBatch(
        rootUuid: 'root',
        cache: cache,
        listFolder: (uuid) async {
          reads.add(uuid);
          return switch (uuid) {
            'root' => [
              const InternxtMoveItem('left', uuid: 'left', folder: true),
              const InternxtMoveItem('right', uuid: 'right', folder: true),
            ],
            'left' => List.of(left),
            'right' => List.of(right),
            _ => throw StateError('Unexpected listing'),
          };
        },
        moveOnce: (_, target) async {
          final (from, to) = target == 'right' ? (left, right) : (right, left);
          to.add(from.removeLast());
        },
      );
      final first = await batch.run('/left', '/right', [file]);
      expect(first!.single.state, InternxtMoveState.moved);
      now = now.add(const Duration(seconds: 3));
      reads.clear();
      final reverse = await batch.run('/right', '/left', [file]);
      expect(reverse!.single.state, InternxtMoveState.moved);
      expect(reads, ['right', 'left', 'right', 'left']);

      await cache.withMutation(() async {});
      expect(cache.folderUuid('/left'), isNull);
      expect(cache.folderUuid('/right'), isNull);
      expect(cache.listing('left'), isNull);
    },
  );

  test(
    'a free slot starts the fifth move before the slow first move finishes',
    () async {
      final left = List.generate(
        5,
        (i) => InternxtMoveItem('$i.txt', uuid: '$i'),
      );
      final right = <InternxtMoveItem>[];
      final firstCanFinish = Completer<void>();
      var closed = false;
      final batch = InternxtMoveBatch(
        resolveFolder: (path) async => path,
        listFolder: (_) async => fail('Expected the shared transport'),
        moveOnce: (_, __) async => fail('Expected the shared transport'),
        openTransport: () => (
          listFolder: (path) async {
            expect(closed, isFalse);
            return List.of(path == '/left' ? left : right);
          },
          moveOnce: (id, _) async {
            if (id == '0') await firstCanFinish.future;
            if (id == '4') firstCanFinish.complete();
            final item = left.firstWhere((item) => item.uuid == id);
            left.remove(item);
            right.add(item);
          },
          close: () {
            closed = true;
          },
        ),
      );
      final result = await batch
          .run('/left', '/right', List.of(left))
          .timeout(const Duration(seconds: 2));
      expect(
        result!.every((item) => item.state == InternxtMoveState.moved),
        isTrue,
      );
      expect(closed, isTrue);
    },
  );

  test(
    '206 items use four snapshots and at most eight concurrent requests',
    () async {
      final source = List.generate(
        206,
        (i) => InternxtMoveItem('file-$i.pdf', uuid: 'uuid-$i', size: i + 1),
      );
      final selected = List.of(source);
      final target = <InternxtMoveItem>[];
      var listingReads = 0;
      var activeMoves = 0;
      var peakMoves = 0;
      final calls = <String>[];
      final result = await InternxtMoveBatch(
        resolveFolder: (path) async => path,
        listFolder: (uuid) async {
          listingReads++;
          return List.of(uuid == '/from' ? source : target);
        },
        moveOnce: (uuid, destination) async {
          expect(destination, '/pdf');
          calls.add(uuid);
          activeMoves++;
          if (activeMoves > peakMoves) peakMoves = activeMoves;
          await Future<void>.delayed(Duration.zero);
          final item = source.firstWhere((entry) => entry.uuid == uuid);
          source.remove(item);
          target.add(item);
          activeMoves--;
        },
      ).run('/from', '/pdf', selected);
      expect(listingReads, 4);
      expect(peakMoves, 8);
      expect(calls.toSet(), hasLength(206));
      expect(calls, hasLength(206));
      expect(
        result!.every((entry) => entry.state == InternxtMoveState.moved),
        isTrue,
      );
      expect(source, isEmpty);
    },
  );

  test(
    'preflight collision or changed identity sends zero move requests',
    () async {
      const current = InternxtMoveItem('a.pdf', uuid: 'actual');
      final batch = InternxtMoveBatch(
        resolveFolder: (path) async => path,
        listFolder: (uuid) async => uuid == '/from'
            ? [current]
            : [const InternxtMoveItem('A.PDF', uuid: 'other')],
        moveOnce: (uuid, target) async => fail('Attempted a conflicting move'),
      );
      expect(await batch.run('/from', '/pdf', [current]), isNull);
      expect(
        await batch.run('/from', '/pdf', [
          const InternxtMoveItem('a.pdf', uuid: 'earlier'),
        ]),
        isNull,
      );
    },
  );

  test('lost reply is reconciled by UUID without replay', () async {
    const item = InternxtMoveItem('a.pdf', uuid: 'original');
    var inSource = true;
    var sends = 0;
    final result = await InternxtMoveBatch(
      resolveFolder: (path) async => path,
      listFolder: (uuid) async => (uuid == '/from') == inSource ? [item] : [],
      moveOnce: (uuid, target) async {
        sends++;
        inSource = false;
        throw TimeoutException('Gateway reply lost');
      },
    ).run('/from', '/pdf', [item]);
    expect(sends, 1);
    expect(result!.single.state, InternxtMoveState.moved);
  });

  test('a different UUID at the destination cannot confirm a move', () async {
    const item = InternxtMoveItem('a.pdf', uuid: 'original');
    var sent = 0;
    final result = await InternxtMoveBatch(
      resolveFolder: (path) async => path,
      listFolder: (uuid) async {
        if (uuid == '/from') return [item];
        return sent == 0
            ? []
            : [const InternxtMoveItem('a.pdf', uuid: 'other')];
      },
      moveOnce: (uuid, target) async {
        sent++;
        throw TimeoutException('Gateway reply lost');
      },
    ).run('/from', '/pdf', [item]);
    expect(sent, 1);
    expect(result!.single.state, InternxtMoveState.unconfirmed);
  });

  test(
    'stop-on-error sends no new requests after a failure is observed',
    () async {
      final source = List.generate(
        4,
        (i) => InternxtMoveItem('$i.txt', uuid: '$i'),
      );
      var sent = 0;
      final failure = Completer<void>();
      final result =
          await InternxtMoveBatch(
            resolveFolder: (path) async => path,
            listFolder: (uuid) async => uuid == '/from' ? source : [],
            moveOnce: (uuid, target) async {
              sent++;
              failure.complete();
              throw StateError('Move rejected');
            },
          ).run(
            '/from',
            '/pdf',
            source,
            beforeMove: (item) async {
              if (item.uuid == '1') {
                await failure.future;
                await Future<void>.delayed(Duration.zero);
              }
              return true;
            },
          );
      expect(sent, 1);
      expect(
        result!.where((entry) => entry.state == InternxtMoveState.notStarted),
        hasLength(3),
      );
    },
  );

  test(
    'cancellation reconciles only the requests already dispatched',
    () async {
      final source = List.generate(
        8,
        (i) => InternxtMoveItem('$i.txt', uuid: '$i'),
      );
      final selected = List.of(source);
      final target = <InternxtMoveItem>[];
      var admissions = 0;
      final result =
          await InternxtMoveBatch(
            resolveFolder: (path) async => path,
            listFolder: (uuid) async =>
                List.of(uuid == '/from' ? source : target),
            moveOnce: (uuid, targetUuid) async {
              final item = source.firstWhere((entry) => entry.uuid == uuid);
              source.remove(item);
              target.add(item);
            },
          ).run(
            '/from',
            '/pdf',
            selected,
            beforeMove: (_) async => ++admissions <= 3,
          );
      expect(
        result!.where((entry) => entry.state == InternxtMoveState.moved),
        hasLength(3),
      );
      expect(
        result.where((entry) => entry.state == InternxtMoveState.notStarted),
        hasLength(5),
      );
    },
  );
}
