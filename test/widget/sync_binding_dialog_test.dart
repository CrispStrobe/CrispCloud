import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/l10n/sync_recovery_strings.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/sync_database.dart';
import 'package:crisp_cloud/services/sync_engine.dart';
import 'package:crisp_cloud/services/transfer_journal.dart';
import 'package:crisp_cloud/services/transfer_journal_storage.dart';
import 'package:crisp_cloud/widgets/sync_dialog.dart';

import '../support/sync_test_binding.dart';
import '../support/workflow_fake_client.dart';

class _Cloud extends WorkflowFakeClient {
  String account = 'reviewed-account';
  @override
  String? get userId => account;
}

class _Auth extends ChangeNotifier implements AuthNotifier {
  _Auth(this.client);
  @override
  final _Cloud client;
  @override
  CloudProvider get currentProvider => CloudProvider.sftp;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestSync extends SyncNotifier {
  _TestSync(Ref ref, SyncDatabase database) : super.forTesting(ref, database);

  SyncResult? summary;

  @override
  SyncResult? get lastResult => summary ?? super.lastResult;
}

void main() {
  late Directory directory;
  late SyncDatabase database;
  late ProviderContainer container;
  late _Cloud cloud;
  late int pairId;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('sync-bind-ui-');
    database = SyncDatabase.forTesting(NativeDatabase.memory());
    cloud = _Cloud();
    pairId = await database.insertPair(
      SyncPairsCompanion.insert(
        name: 'Legacy pair',
        localPath: directory.path,
        remotePath: '/documents',
        provider: 'sftp',
      ),
    );
    await bindTestPair(database, await database.getPair(pairId), cloud);
    await (database.update(database.syncPairs)
          ..where((t) => t.id.equals(pairId)))
        .write(const SyncPairsCompanion(sourceBinding: Value(null)));
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith((_) => _Auth(cloud)),
        syncProvider.overrideWith((ref) => _TestSync(ref, database)),
        transferJournalProvider.overrideWithValue(
          TransferJournal(MemoryTransferJournalStorage()),
        ),
      ],
    );
    await container.read(syncProvider).togglePair(pairId, true);
  });
  tearDown(() async {
    container.dispose();
    await directory.delete(recursive: true);
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showSyncDialog(context),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  test('sync recovery labels cover every supported locale', () {
    for (final locale in AppLocalizations.supportedLocales) {
      for (final message in SyncRecoveryMessage.values) {
        final translated = message.forLanguage(locale.languageCode);
        expect(translated, isNotEmpty);
        if (locale.languageCode != 'en') {
          expect(translated, isNot(message.forLanguage('en')));
        }
      }
    }
  });

  testWidgets('the sync summary points unresolved conflicts to review', (
    tester,
  ) async {
    final sync = container.read(syncProvider) as _TestSync;
    sync.summary = const SyncResult(conflicts: 2);
    await open(tester);
    expect(
      find.text(SyncRecoveryMessage.conflicts.forLanguage('en')),
      findsOneWidget,
    );
    expect(find.text('Compare and Review'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed offline replay lists the affected paths on demand', (
    tester,
  ) async {
    for (final name in ['report.txt', 'folder/notes.txt']) {
      await database.enqueueOffline(
        OfflineQueueCompanion.insert(
          pairId: pairId,
          operation: 'download',
          path: name,
        ),
      );
    }
    await open(tester);
    await tester.tap(find.text('Replay Offline'));
    await tester.pumpAndSettle();
    expect(find.text('report.txt'), findsNothing);
    final summary = find.descendant(
      of: find.byType(ExpansionTile),
      matching: find.text('Replayed: 0 ops, 2 errors'),
    );
    expect(summary, findsOneWidget);
    await tester.tap(summary);
    await tester.pumpAndSettle();
    expect(find.text('report.txt'), findsOneWidget);
    expect(find.text('folder/notes.txt'), findsOneWidget);
    expect(
      find.text(SyncRecoveryMessage.offlineFailures.forLanguage('en')),
      findsOneWidget,
    );
    expect(find.textContaining('Bad state:'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'legacy pair requires a concrete source review before comparison',
    (tester) async {
      await open(tester);
      final compare = find.ancestor(
        of: find.text('Compare and Review'),
        matching: find.byWidgetPredicate((widget) => widget is TextButton),
      );
      expect(tester.widget<TextButton>(compare).onPressed, isNull);
      await tester.tap(find.text('Bind to connected account'));
      await tester.pumpAndSettle();
      expect(find.textContaining('reviewed-account'), findsOneWidget);
      expect(find.textContaining('/documents'), findsWidgets);
      await tester.tap(find.text('Bind sources'));
      await tester.pumpAndSettle();
      expect((await database.getPair(pairId)).sourceBinding, isNotNull);
      expect(tester.widget<TextButton>(compare).onPressed, isNotNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('account changes during source review cannot rebind the pair', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('Bind to connected account'));
    await tester.pumpAndSettle();
    cloud.account = 'unreviewed-account';
    await tester.tap(find.text('Bind sources'));
    await tester.pumpAndSettle();
    expect((await database.getPair(pairId)).sourceBinding, isNull);
    expect(find.textContaining('changed during review'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
