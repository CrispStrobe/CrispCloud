import 'dart:async';
import 'dart:io';

import 'package:crisp_cloud/providers/auth_provider.dart';
import 'package:crisp_cloud/providers/sync_provider.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/sync_database.dart';
import 'package:crisp_cloud/services/sync_engine.dart';
import 'package:crisp_cloud/services/sync_watcher.dart';
import 'package:crisp_cloud/services/transfer_journal.dart';
import 'package:crisp_cloud/services/transfer_journal_storage_io.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/watcher.dart';

class _ConnectedAccount extends ChangeNotifier implements AuthNotifier {
  _ConnectedAccount(this.client);
  @override
  final CloudStorageClient client;
  @override
  CloudProvider get currentProvider =>
      CloudProvider.values.byName(client.providerName.toLowerCase());
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Wait for the operating system watcher's readiness barrier before writing.
/// No manual sync or synthetic file event is used to trigger the transfer.
void liveSyncWatch(
  CloudStorageClient Function() client,
  String Function() remotePath,
) {
  test(
    'creating a nested file automatically uploads it through the sync provider',
    () async {
      final root = await Directory.systemTemp.createTemp('crisp-watch-live-');
      addTearDown(() => root.delete(recursive: true));
      final local = await Directory('${root.path}/local').create();
      final nested = await Directory('${local.path}/nested').create();
      final remote = '${remotePath()}/watched';
      final account = _ConnectedAccount(client());
      await account.client.createFolderPath(remote);
      await account.client.createFolderPath('$remote/nested');
      final db = SyncDatabase.forTesting(
        NativeDatabase(File('${root.path}/sync.sqlite')),
      );
      final journal = TransferJournal(
        NativeTransferJournalStorage(
          file: () async => File('${root.path}/watch.jsonl'),
        ),
      );
      addTearDown(journal.closeWrites);
      late DirectoryWatcher native;
      final watcher = SyncWatcherService(
        debounceDelay: const Duration(milliseconds: 350),
        events: (path) {
          native = DirectoryWatcher(path);
          return native.events.map((event) => event.path);
        },
      );
      final container = ProviderContainer(
        overrides: [
          authProvider.overrideWith((_) => account),
          transferJournalProvider.overrideWithValue(journal),
          syncProvider.overrideWith(
            (ref) => SyncNotifier.forTesting(ref, db, watcher: watcher),
          ),
        ],
      );
      addTearDown(container.dispose);
      final sync = container.read(syncProvider);
      await sync.addPair(
        name: 'Watched folder',
        localPath: local.path,
        remotePath: remote,
        provider: account.currentProvider.name,
        direction: SyncDirection.uploadOnly,
      );
      final completed = Completer<SyncResult>();
      sync.addListener(() {
        final result = sync.lastResult;
        if (!sync.isSyncing && result != null && !completed.isCompleted) {
          completed.complete(result);
        }
      });
      sync.enableWatch();
      expect(sync.watcherCount, 1);
      await native.ready;
      const contents = 'changed in a watched directory';
      await File('${nested.path}/report.txt')
          .writeAsString(contents, flush: true);
      final result = await completed.future;
      sync.disableWatch();
      expect(sync.watcherCount, 0);
      expect(result.errors, 0, reason: result.errorMessages.join(', '));
      expect(result.uploaded, 1);
      expect(journal.jobs.single.isFinished, isTrue);
      expect(
        await account.client.downloadFileBytes('$remote/nested/report.txt'),
        contents.codeUnits,
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
