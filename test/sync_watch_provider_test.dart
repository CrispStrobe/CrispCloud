import 'dart:async';

import 'package:crisp_cloud/providers/auth_provider.dart';
import 'package:crisp_cloud/providers/sync_provider.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/sync_database.dart';
import 'package:crisp_cloud/services/sync_engine.dart';
import 'package:crisp_cloud/services/sync_watcher.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sync_test_binding.dart';
import 'support/workflow_fake_client.dart';

class _Auth extends ChangeNotifier implements AuthNotifier {
  @override
  final WorkflowFakeClient client = WorkflowFakeClient();
  @override
  CloudProvider get currentProvider => CloudProvider.sftp;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Engine extends Fake implements SyncEngine {
  final calls = <int>[];
  Completer<void>? gate;

  @override
  Future<SyncResult> syncPair(
    SyncPair pair,
    CloudStorageClient client, {
    bool Function()? isCurrent,
  }) async {
    calls.add(pair.id);
    await gate?.future;
    return const SyncResult();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const delay = Duration(seconds: 1);
  late SyncDatabase db;
  late SyncNotifier sync;
  late ProviderContainer container;
  late _Auth auth;
  late _Engine engine;
  late StreamController<String> events;
  late DateTime clock;
  late int pairId;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    clock = DateTime(2026, 2, 10, 12);
    db = SyncDatabase.forTesting(NativeDatabase.memory());
    auth = _Auth();
    engine = _Engine();
    pairId = await db.insertPair(
      SyncPairsCompanion.insert(
        name: 'Reports',
        localPath: '/local',
        remotePath: '/remote',
        provider: 'sftp',
      ),
    );
    await bindTestPair(db, await db.getPair(pairId), auth.client);
    events = StreamController<String>.broadcast(sync: true);
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith((_) => auth),
        syncProvider.overrideWith(
          (ref) => SyncNotifier.forTesting(
            ref,
            db,
            engine: engine,
            watcher: SyncWatcherService(
              debounceDelay: delay,
              events: (_) => events.stream,
            ),
            now: () => clock,
          ),
        ),
      ],
    );
    sync = container.read(syncProvider);
    await sync.togglePair(pairId, true);
  });
  tearDown(() async {
    container.dispose();
    await events.close();
  });

  void edit() => events.add('/local/report.txt');

  testWidgets('a manual sync retains one follow-up for intervening edits', (
    tester,
  ) async {
    sync.enableWatch();
    final gate = engine.gate = Completer<void>();
    final first = sync.syncOne(pairId);
    await tester.pump();
    expect(engine.calls, [pairId]);
    for (var i = 0; i < 3; i++) {
      edit();
      await tester.pump(delay);
    }
    expect(engine.calls, [pairId]);
    gate.complete();
    await first;
    await tester.pump();
    expect(engine.calls, [pairId, pairId]);
    expect(sync.isSyncing, isFalse);
    sync.disableWatch();
  });

  for (final (label, start, end, hour, wait) in [
    ('daytime', 9, 17, 18, 15),
    ('overnight', 22, 6, 6, 16),
  ]) {
    testWidgets('pending edits wait for the $label window to open', (
      tester,
    ) async {
      clock = DateTime(2026, 2, 10, hour);
      await sync.setSyncHours(start, end);
      sync.enableWatch();
      edit();
      await tester.pump(delay);
      expect(engine.calls, isEmpty);
      final elapsed = Duration(hours: wait);
      clock = clock.add(elapsed);
      await tester.pump(elapsed);
      expect(engine.calls, [pairId]);
      sync.disableWatch();
    });
  }

  testWidgets('relaxing sync hours releases a waiting change immediately', (
    tester,
  ) async {
    await sync.setSyncHours(16, 20);
    sync.enableWatch();
    edit();
    await tester.pump(delay);
    expect(engine.calls, isEmpty);
    await sync.setSyncHours(0, 0);
    await tester.pump();
    expect(engine.calls, [pairId]);
    sync.disableWatch();
  });

  for (final action in [
    'disable',
    'remove',
    'rebind',
    'change account',
    'stop',
  ]) {
    testWidgets('a deferred notification cannot outlive $action', (
      tester,
    ) async {
      await sync.setSyncHours(16, 20);
      sync.enableWatch();
      edit();
      await tester.pump(delay);
      switch (action) {
        case 'disable':
          await sync.togglePair(pairId, false);
        case 'remove':
          await sync.removePair(pairId);
        case 'rebind':
          await sync.rebindPair(pairId);
        case 'change account':
          auth.client.current = false;
        case 'stop':
          sync.disableWatch();
      }
      await sync.setSyncHours(0, 0);
      await tester.pump();
      expect(engine.calls, isEmpty);
      if (action == 'rebind') {
        edit();
        await tester.pump(delay);
        expect(engine.calls, [pairId]);
      }
      sync.disableWatch();
    });
  }

  testWidgets(
    'an external database edit invalidates an already debounced event',
    (tester) async {
      sync.enableWatch();
      edit();
      await db
          .update(db.syncPairs)
          .write(const SyncPairsCompanion(direction: Value('downloadOnly')));
      await tester.pump(delay);
      expect(engine.calls, isEmpty);
      edit();
      await tester.pump(delay);
      expect(engine.calls, [pairId]);
      sync.disableWatch();
    },
  );
}
