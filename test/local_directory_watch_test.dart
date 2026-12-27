import 'dart:async';

import 'package:crisp_cloud/services/local_directory_watch.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const batch = Duration(milliseconds: 350);
  const poll = Duration(seconds: 15);
  late StreamController<String> events;
  late List<String> invalidated;
  late LocalDirectoryWatch watch;
  late int checks;
  Completer<void>? gate;

  setUp(() {
    events = StreamController<String>(sync: true);
    invalidated = [];
    gate = null;
    checks = 0;
    watch = LocalDirectoryWatch(
      path: '/test',
      invalidate: invalidated.add,
      pollInterval: poll,
      check: () async {
        checks++;
        await gate?.future;
      },
    );
  });

  tearDown(() {
    watch.dispose();
    unawaited(events.close());
  });

  testWidgets('a sustained burst cannot starve the first change check', (
    tester,
  ) async {
    watch.start(() => events.stream);
    events.add('first');
    await tester.pump(const Duration(milliseconds: 300));
    events.add('second');
    expect(checks, 0);
    expect(invalidated, ['first', 'second']);
    await tester.pump(const Duration(milliseconds: 50));
    expect(checks, 1);
    await tester.pump(poll);
    expect(checks, 1);
    watch.dispose();
  });

  testWidgets('only one trailing check waits for a busy reader', (
    tester,
  ) async {
    gate = Completer<void>();
    watch.start(() => events.stream);
    for (final name in ['a', 'b', 'c']) {
      events.add(name);
      await tester.pump(batch);
    }
    expect(checks, 1);
    gate!.complete();
    await tester.pump();
    expect(checks, 2);
    events.add('d');
    watch.dispose();
    await tester.pump(poll);
    expect(checks, 2);
  });

  for (final error in [false, true]) {
    testWidgets(
      'stopped notification stream checks immediately and polls (error=$error)',
      (tester) async {
        watch.start(() => events.stream);
        events.add('last');
        if (error) {
          events.addError(StateError('filesystem unavailable'));
        } else {
          unawaited(events.close());
        }
        await tester.pump(batch);
        expect(checks, 1);
        await tester.pump(poll);
        expect(checks, 2);
        watch.dispose();
        await tester.pump(poll);
        expect(checks, 2);
      },
    );
  }
}
