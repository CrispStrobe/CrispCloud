import 'dart:async';

import 'package:crisp_link_safety/crisp_link_safety.dart';
import 'package:crisp_link_safety_flutter/crisp_link_safety_flutter.dart';
import 'package:crisp_link_safety_flutter/src/feed.dart';
import 'package:crisp_link_safety_flutter/src/storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryStore implements SnapshotStore {
  final values = <String, String>{};
  bool refuseWrites = false;
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    if (refuseWrites) throw StateError('storage full');
    values[key] = value;
  }

  @override
  Future<void> remove(String key) async => values.remove(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const feed = ThreatFeed.phishDestroy;
  late _MemoryStore store;
  late DateTime now;
  late String body;
  late int fetches;
  late LinkSafetyController controller;
  LinkSafetyController makeController() => LinkSafetyController(
    storage: store,
    clock: () => now,
    fetch: (source, previous, time) async {
      fetches++;
      return FeedSnapshot.parse(source, body, time, null);
    },
  );
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = _MemoryStore();
    now = DateTime.utc(2030);
    fetches = 0;
    body = '["one.example"]';
    controller = makeController();
  });
  tearDown(() => controller.dispose());
  LinkVerdict check(String host) => controller.assess('https://$host/').verdict;

  test(
    'nothing downloads by default or on click, opt-in survives restart',
    () async {
      await controller.start();
      expect(check('one.example'), LinkVerdict.noKnownIndicators);
      expect(fetches, 0);
      await controller.update(feed);
      expect(check('one.example'), LinkVerdict.knownThreat);
      expect(check('sub.one.example'), LinkVerdict.noKnownIndicators);
      final restarted = makeController();
      await restarted.load();
      expect(
        restarted.assess('https://one.example').verdict,
        LinkVerdict.knownThreat,
      );
      restarted.dispose();
      expect(fetches, 1);
      body = '["two.example"]';
      await controller.update(feed);
      expect(check('one.example'), LinkVerdict.noKnownIndicators);
      expect(check('two.example'), LinkVerdict.knownThreat);
      await controller.remove(feed);
      expect(store.values, isEmpty);
      await controller.resume();
      expect(check('two.example'), LinkVerdict.noKnownIndicators);
      expect(fetches, 2);
    },
  );

  test(
    'rejected or unwritable data preserves last usable copy; age is enforced',
    () async {
      await controller.update(feed);
      final saved = store.values[feed.name];
      body = '<html>temporarily unavailable</html>';
      await controller.update(feed);
      expect(controller.failed(feed), isTrue);
      expect(store.values[feed.name], saved);
      body = '["two.example"]';
      store.refuseWrites = true;
      await controller.update(feed);
      expect(store.values[feed.name], saved);
      expect(check('one.example'), LinkVerdict.knownThreat);
      now = now.add(feed.expiresAfter);
      expect(controller.expired(feed), isTrue);
      expect(check('one.example'), LinkVerdict.noKnownIndicators);
    },
  );

  test(
    'installed feed auto-refreshes on resume, opt-out prevents refresh',
    () async {
      await controller.update(feed);
      now = now.add(feed.refreshAfter);
      body = '["two.example"]';
      await controller.resume();
      expect(check('two.example'), LinkVerdict.knownThreat);
      await controller.setEnabled(false);
      now = now.add(feed.refreshAfter);
      await controller.resume();
      expect(fetches, 2);
      final restarted = makeController();
      await restarted.load();
      expect(restarted.enabled, isFalse);
      restarted.dispose();
    },
  );

  test('CERT entries match children at DNS label boundaries only', () {
    final s = FeedSnapshot.parse(
      ThreatFeed.certPolska,
      'listed.example\r\n',
      now,
      '"rev"',
    );
    final loaded = FeedSnapshot.decode(ThreatFeed.certPolska, s.encode());
    final c = LinkSafetyChecker(datasets: [loaded.data]);
    expect(
      c.check('https://child.listed.example').verdict,
      LinkVerdict.knownThreat,
    );
    expect(
      c.check('https://unlisted.example').verdict,
      LinkVerdict.noKnownIndicators,
    );
    expect(loaded.etag, '"rev"');
    expect(
      () => FeedSnapshot.parse(feed, '[]', now, null),
      throwsFormatException,
    );
  });

  test(
    'concurrent commands cannot commit an update after acknowledged removal',
    () async {
      final pending = Completer<FeedSnapshot>();
      final delayed = LinkSafetyController(
        storage: store,
        fetch: (_, _, _) => pending.future,
      );
      await delayed.load();
      final work = delayed.update(feed);
      await Future<void>.delayed(Duration.zero);
      expect(delayed.busy(feed), isTrue);
      final second = delayed.update(feed);
      final deletion = delayed.remove(feed);
      pending.complete(FeedSnapshot.parse(feed, body, now, null));
      await Future.wait([work, second, deletion]);
      expect(store.values, isEmpty);
      delayed.dispose();
    },
  );

  testWidgets('Downloads installs, replaces and removes a list', (
    tester,
  ) async {
    await controller.load();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LinkSafetyDownloadsPanel(
              controller: controller,
              languageCode: 'en',
            ),
          ),
        ),
      ),
    );
    expect(find.text('Built-in protection'), findsOneWidget);
    await tester.tap(find.text('Download').first);
    await tester.pumpAndSettle();
    expect(check('one.example'), LinkVerdict.knownThreat);
    expect(find.text('Update'), findsOneWidget);
    body = '["two.example"]';
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(check('one.example'), LinkVerdict.noKnownIndicators);
    expect(check('two.example'), LinkVerdict.knownThreat);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.text('Update'), findsNothing);
    expect(check('two.example'), LinkVerdict.noKnownIndicators);
  });

  testWidgets(
    'warning dismisses without approval and requires an explicit override',
    (tester) async {
      await controller.load();
      Uri? approved;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                child: const Text('Tap'),
                onPressed: () async {
                  approved = await LinkSafetyGuard.approve(
                    context,
                    'https://target.example/path',
                    displayedText: 'https://different.example',
                    controller: controller,
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Tap'));
      await tester.pumpAndSettle();
      expect(find.text('target.example'), findsOneWidget);
      expect(find.text('different.example'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(approved, isNull);
      await tester.tap(find.text('Tap'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open anyway'));
      await tester.pumpAndSettle();
      expect(approved.toString(), 'https://target.example/path');
      expect(fetches, 0);
    },
  );
}
