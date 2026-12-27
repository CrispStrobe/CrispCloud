@TestOn('browser')
library;

import 'package:crisp_cloud/services/transfer_journal.dart';
import 'package:crisp_cloud/services/transfer_journal_storage_web.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('a malformed IndexedDB record survives failed replay', () async {
    SharedPreferences.setMockInitialValues({});
    final name = 'test-transfer-${DateTime.now().microsecondsSinceEpoch}';
    WebTransferJournalStorage open() =>
        WebTransferJournalStorage(databaseName: name);
    final store = open();
    final first = encodeTransferEvent({
      'version': 1,
      'sequence': 1,
      'kind': 'dismiss',
      'id': 'job',
    });
    await store.append(first);
    await store.append('{"payload":');
    final journal = TransferJournal(open());
    await expectLater(journal.initialize(), throwsFormatException);
    expect(await open().readLines(), [first, '{"payload":']);
    expect(journal.warnings, isEmpty);
  });

  test(
    'unreadable preferences cannot erase or block committed history',
    () async {
      const key = WebTransferJournalStorage.key;
      SharedPreferences.setMockInitialValues({key: 'invalid list'});
      final prefs = await SharedPreferences.getInstance();
      final name = 'test-transfer-${DateTime.now().microsecondsSinceEpoch}';
      WebTransferJournalStorage open() =>
          WebTransferJournalStorage(databaseName: name);

      await expectLater(open().readLines(), throwsFormatException);
      expect(prefs.getString(key), 'invalid list');
      await prefs.setStringList(key, ['restored']);
      final writer = open();
      expect(await writer.readLines(), ['restored']);
      await writer.append('committed');
      await prefs.setString(key, 'invalid list');
      expect(await open().readLines(), ['restored', 'committed']);
      expect(prefs.containsKey(key), isFalse);
    },
  );

  test(
    'migration, append, stale tab and empty compaction are transactional',
    () async {
      const key = WebTransferJournalStorage.key;
      SharedPreferences.setMockInitialValues({
        key: <String>['old', 'second'],
      });
      final name = 'test-transfer-${DateTime.now().microsecondsSinceEpoch}';
      WebTransferJournalStorage open() =>
          WebTransferJournalStorage(databaseName: name);
      final first = open(), stale = open();
      expect(await first.readLines(), ['old', 'second']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(key), isFalse);
      await stale.readLines();
      for (var i = 0; i < 15; i++) {
        await first.append('line $i');
      }
      await expectLater(stale.append('loser'), throwsStateError);
      await expectLater(stale.rewrite([]), throwsStateError);
      expect(await stale.readLines(), [
        'old',
        'second',
        for (var i = 0; i < 15; i++) 'line $i',
      ]);
      await stale.rewrite(['compact']);
      expect(await first.readLines(), ['compact']);
      await first.rewrite([]);
      await prefs.setStringList(key, ['obsolete']);
      expect(await open().readLines(), isEmpty);
    },
  );
}
