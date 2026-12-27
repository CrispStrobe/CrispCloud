// test/sync_watcher_test.dart
//
// Unit tests for SyncWatcherService and PollingWatcherService.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:crisp_cloud/services/sync_watcher.dart';
import 'package:crisp_cloud/services/sync_database.dart';

/// Helper to create a SyncPair for testing.
SyncPair _makePair({required int id, String localPath = '/tmp/sync'}) {
  return SyncPair(
    id: id,
    name: 'pair_$id',
    localPath: localPath,
    remotePath: '/remote/$id',
    provider: 'sftp',
    conflictPolicy: 'newestWins',
    direction: 'twoWay',
    enabled: true,
    includePatterns: '',
    excludePatterns: '',
    usePlaceholders: false,
    createdAt: DateTime(2026, 1, 1),
  );
}

void main() {
  // ---------------------------------------------------------------------------
  // SyncWatcherService
  // ---------------------------------------------------------------------------
  group('SyncWatcherService', () {
    late SyncWatcherService watcher;

    setUp(() {
      watcher = SyncWatcherService(
        debounceDelay: const Duration(milliseconds: 100),
      );
    });

    tearDown(() {
      watcher.dispose();
    });

    test('initial state has no watchers', () {
      expect(watcher.watcherCount, 0);
      expect(watcher.watchedPairIds, isEmpty);
    });

    test('isWatching returns false for unwatched pair', () {
      expect(watcher.isWatching(1), false);
    });

    test('unwatchPair on non-existent pair is a no-op', () {
      // Should not throw
      watcher.unwatchPair(999);
      expect(watcher.watcherCount, 0);
    });

    test('unwatchAll on empty service is a no-op', () {
      watcher.unwatchAll();
      expect(watcher.watcherCount, 0);
    });

    test('dispose clears all watchers', () {
      watcher.dispose();
      expect(watcher.watcherCount, 0);
    });

    test('debounceDelay is configurable', () {
      final w1 = SyncWatcherService(debounceDelay: const Duration(seconds: 10));
      expect(w1.debounceDelay, const Duration(seconds: 10));
      w1.dispose();

      final w2 = SyncWatcherService(
        debounceDelay: const Duration(milliseconds: 500),
      );
      expect(w2.debounceDelay, const Duration(milliseconds: 500));
      w2.dispose();
    });

    test('default debounceDelay is 5 seconds', () {
      final w = SyncWatcherService();
      expect(w.debounceDelay, const Duration(seconds: 5));
      w.dispose();
    });
  });

  group('Queued changes', () {
    const delay = Duration(seconds: 1);
    const poll = Duration(minutes: 5);
    late SyncWatcherService watcher;
    late Map<String, StreamController<String>> sources;
    late List<int> calls;
    late bool available;
    late SyncPair one;
    late SyncPair two;

    setUp(() {
      sources = {};
      calls = [];
      available = true;
      one = _makePair(id: 1, localPath: '/one');
      two = _makePair(id: 2, localPath: '/two');
      watcher = SyncWatcherService(
        debounceDelay: delay,
        pollInterval: poll,
        events: (root) {
          final source = StreamController<String>(sync: true);
          sources[root] = source;
          return source.stream;
        },
      )..canRun = () => available;
    });

    tearDown(() {
      watcher.dispose();
      for (final stream in sources.values) {
        unawaited(stream.close());
      }
    });

    Future<void> changed(int id) async => calls.add(id);
    void edit(SyncPair pair, [String name = 'note.txt']) =>
        sources[pair.localPath]!.add('${pair.localPath}/$name');

    testWidgets('a quiet period coalesces changes and ignores private paths', (
      tester,
    ) async {
      watcher.watchPair(one, changed);
      for (final path in [
        '.crisp-transfer-x.tmp',
        '.git/config',
        'a/file.crispcloud',
      ]) {
        edit(one, path);
      }
      await tester.pump(delay);
      expect(calls, isEmpty);
      edit(one);
      await tester.pump(const Duration(milliseconds: 800));
      edit(one, 'folder/another.txt');
      await tester.pump(const Duration(milliseconds: 800));
      expect(calls, isEmpty);
      await tester.pump(const Duration(milliseconds: 200));
      expect(calls, [1]);
      await tester.pump(delay * 6);
      expect(calls, [1]);
    });

    testWidgets('continuous edits have a bounded wait', (tester) async {
      watcher.watchPair(one, changed);
      for (var i = 0; i < 12; i++) {
        edit(one);
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(calls, [1]);
      watcher.dispose();
    });

    testWidgets('pairs serialize and a busy pair gets one fair follow-up', (
      tester,
    ) async {
      final gate = Completer<void>();
      watcher.watchPair(one, (id) async {
        calls.add(id);
        await gate.future;
      });
      watcher.watchPair(two, changed);
      edit(one);
      await tester.pump(delay);
      for (var i = 0; i < 3; i++) {
        edit(two);
        edit(one);
        await tester.pump(delay);
      }
      expect(calls, [1]);
      gate.complete();
      await tester.pump();
      expect(calls, [1, 2, 1]);
    });

    testWidgets('busy foreground work retains one pending turn per pair', (
      tester,
    ) async {
      available = false;
      watcher.watchPair(one, changed);
      watcher.watchPair(two, changed);
      edit(one);
      edit(two);
      await tester.pump(delay);
      edit(one);
      await tester.pump(delay);
      expect(calls, isEmpty);
      watcher.unwatchPair(2);
      available = true;
      watcher.resume();
      watcher.resume();
      await tester.pump();
      expect(calls, [1]);
    });

    testWidgets(
      'renaming preserves pending changes but changing a root discards them',
      (tester) async {
        available = false;
        watcher.watchPair(one, changed);
        watcher.watchPair(two, changed);
        edit(one);
        edit(two);
        await tester.pump(delay);
        final original = sources['/two']!;
        watcher.watchPair(one.copyWith(name: 'renamed'), changed);
        final replacement = two.copyWith(localPath: '/new');
        watcher.watchPair(replacement, changed);
        expect(original.hasListener, isFalse);
        unawaited(original.close());
        available = true;
        watcher.resume();
        await tester.pump();
        expect(calls, [1]);
        edit(replacement);
        await tester.pump(delay);
        expect(calls, [1, 2]);
      },
    );

    for (final failure in ['error', 'close', 'startup']) {
      testWidgets('notification $failure falls back to polling until stopped', (
        tester,
      ) async {
        if (failure == 'startup') {
          watcher.dispose();
          watcher = SyncWatcherService(
            events: (_) => throw StateError('unavailable'),
          );
        }
        watcher.watchPair(one, changed);
        if (failure == 'error') {
          sources['/one']!.addError(StateError('notification failure'));
        } else if (failure == 'close') {
          unawaited(sources['/one']!.close());
        }
        await tester.pump();
        expect(calls.length, failure == 'startup' ? 0 : 1);
        await tester.pump(poll);
        final count = calls.length;
        expect(count, failure == 'startup' ? 1 : 2);
        watcher.unwatchPair(1);
        await tester.pump(poll);
        expect(calls.length, count);
      });
    }

    testWidgets('a failed callback cannot strand the next pair', (
      tester,
    ) async {
      watcher.watchPair(one, (id) async => throw StateError('not connected'));
      watcher.watchPair(two, changed);
      edit(one);
      edit(two);
      await tester.pump(delay);
      expect(calls, [2]);
    });

    testWidgets('disposal cancels pending, debounced and future watches', (
      tester,
    ) async {
      available = false;
      watcher.watchPair(one, changed);
      watcher.watchPair(two, changed);
      edit(one);
      await tester.pump(delay);
      edit(two);
      watcher.dispose();
      available = true;
      watcher.watchPair(one, changed);
      watcher.resume();
      await tester.pump(poll);
      expect(calls, isEmpty);
      expect(watcher.watcherCount, 0);
    });
  });

  group('PollingWatcherService', () {
    const interval = Duration(minutes: 5);
    late PollingWatcherService poller;
    late List<int> calls;
    setUp(() {
      poller = PollingWatcherService();
      calls = [];
    });
    tearDown(() => poller.dispose());

    testWidgets('deduplicates IDs and stops cleanly', (tester) async {
      expect(poller.interval, interval);
      poller.start([1, 2, 2], (id) async => calls.add(id));
      await tester.pump(interval * 2);
      expect(calls, [1, 2, 1, 2]);
      poller.stop();
      await tester.pump(interval);
      expect(calls, [1, 2, 1, 2]);
    });

    testWidgets('slow callback never overlaps or resumes a retired batch', (
      tester,
    ) async {
      final gate = Completer<void>();
      poller.start([1, 2], (id) async {
        calls.add(id);
        await gate.future;
      });
      await tester.pump(interval * 3);
      poller.start([3], (id) async => calls.add(id));
      await tester.pump(interval);
      expect(calls, [1]);
      gate.complete();
      await tester.pump(interval);
      expect(calls, [1, 3]);
      poller.dispose();
    });

    testWidgets('callback failure does not skip independent pairs', (
      tester,
    ) async {
      poller.start([1, 2], (id) async {
        if (id == 1) throw StateError('pair unavailable');
        calls.add(id);
      });
      await tester.pump(interval);
      expect(calls, [2]);
      poller.start([], (id) async => fail('empty'));
      await tester.pump(interval);
    });

    testWidgets('custom interval and dispose are respected', (tester) async {
      final custom = PollingWatcherService(
        interval: const Duration(seconds: 2),
      );
      custom.start([4], (id) async => calls.add(id));
      await tester.pump(const Duration(seconds: 1));
      expect(calls, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      custom.dispose();
      await tester.pump(interval);
      expect(calls, [4]);
    });
  });
}
