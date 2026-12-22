import 'dart:async';
import 'dart:convert';

import 'package:crisp_cloud/services/tmux_control_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm2/xterm.dart';

void main() {
  late _Server server;
  late TmuxControlClient client;

  setUp(() {
    server = _Server();
    client = server.client();
  });
  tearDown(() async {
    await client.close();
    client.dispose();
  });

  test(
    'starts after the unsolicited guard and maps native panes and geometry',
    () async {
      server.addSplit();
      await server.start(client);
      expect(client.ready, isTrue);
      expect(client.windows.single.id, '@0');
      expect(client.windows.single.paneIds, ['%0', '%1']);
      expect(client.activeWindowId, '@0');
      expect(client.activePaneId, '%0');
      expect(client.panes['%1']!.x, 41);
      expect(client.panes['%1']!.width, 39);
      expect(client.panes['%0']!.session.terminal.viewWidth, 40);
      expect(
        client.panes['%0']!.session.terminal.buffer.getText(),
        contains('captured %0'),
      );
      expect(
        client.panes['%1']!.session.terminal.buffer.getText(),
        contains('captured %1'),
      );
      expect(server.commands.first, "display-message -p '#{version}'");
      expect(
        server.commands.where((command) => command.contains('capture-pane')),
        hasLength(6),
      );
    },
  );

  test(
    'snapshot publishes before output in the same transport chunk',
    () async {
      server.afterCapture = ' + fresh';
      await server.start(client);
      expect(
        client.panes['%0']!.session.terminal.buffer.getText().trim(),
        'captured %0 + fresh',
      );
    },
  );

  test(
    'fresh primary screen accepts tmux unset saved cursor coordinates',
    () async {
      server.savedCursor = '4294967295 4294967295';
      await server.start(client);
      expect(client.ready, isTrue);
      expect(
        client.panes['%0']!.session.terminal.buffer.getText(),
        contains('captured %0'),
      );
    },
  );

  test('alternate screen refuses unset saved cursor coordinates', () async {
    server.alternate = true;
    server.savedCursor = '4294967295 4294967295';
    await expectLater(
      server.start(client),
      throwsA(
        predicate(
          (error) =>
              error.toString().contains('Invalid captured terminal state'),
        ),
      ),
    );
    expect(client.isClosed, isTrue);
  });

  test('UTF-8 split between records is independent for every pane', () async {
    server.addSplit();
    await server.start(client);
    server.paneOutput('%0', [0xf0, 0x9f]);
    server.paneOutput('%1', utf8.encode(' second 中 '));
    server.paneOutput('%0', [0x8c, 0x8d]);
    expect(
      client.panes['%0']!.session.terminal.buffer.getText(),
      contains('captured %0🌍'),
    );
    expect(
      client.panes['%1']!.session.terminal.buffer.getText(),
      contains('captured %1 second 中 '),
    );
    expect(
      client.panes['%0']!.session.terminal.buffer.getText(),
      isNot(contains('�')),
    );
  });

  test('control-looking captured lines stay screen content', () async {
    server.captureText = '%output %9 fake\n%begin 1 2 1\n%end 1 3 1';
    server.cursorY = 2;
    server.cursorX = 10;
    await server.start(client);
    expect(client.panes, hasLength(1));
    expect(
      client.panes['%0']!.session.terminal.buffer.getText(),
      contains('%output %9 fake'),
    );
    expect(
      client.panes['%0']!.session.terminal.buffer.getText(),
      contains('%end 1 3 1'),
    );
  });

  test(
    'explicit input is hex encoded while emulator replies are suppressed',
    () async {
      await server.start(client);
      final terminal = client.panes['%0']!.session.terminal;
      server.paneOutput('%0', utf8.encode('\x1b[c\x1b[6n\x1b[?2004h'));
      await _events();
      expect(
        server.commands.where((command) => command.startsWith('send-keys')),
        isEmpty,
      );
      terminal.paste('Grüße; kill-server\n#{}');
      await _events();
      final input = server.inputBytes;
      expect(utf8.decode(input), '\x1b[200~Grüße; kill-server\n#{}\x1b[201~');
      final sent = server.commands.lastWhere(
        (command) => command.startsWith('send-keys'),
      );
      expect(sent, matches(RegExp(r'^send-keys -H -t %0 (?:[0-9a-f]{2} ?)+$')));
      expect(server.commands, isNot(contains('kill-server')));
    },
  );

  test('captured cursor and keyboard modes govern the first input', () async {
    server.version = 'next-3.7';
    server.bracketFlagSupported = true;
    server.cursorMode = true;
    server.bracketMode = true;
    await server.start(client);
    final terminal = client.panes['%0']!.session.terminal;
    terminal.keyInput(TerminalKey.arrowUp);
    terminal.paste('hello');
    await _events();
    expect(utf8.decode(server.inputBytes), '\x1bOA\x1b[200~hello\x1b[201~');
    server.paneOutput('%0', ascii.encode('x'));
    expect(terminal.buffer.getText().trim(), 'captured %0x');
  });

  test(
    'tmux 3.2 missing paste-mode format uses zero and learns live mode',
    () async {
      server.version = '3.2';
      server.bracketMode = true;
      await server.start(client);
      final terminal = client.panes['%0']!.session.terminal;
      terminal.paste('initial');
      await _events();
      expect(utf8.decode(server.inputBytes), 'initial');
      server.inputBytes.clear();
      server.paneOutput('%0', ascii.encode('\x1b[?2004h'));
      terminal.paste('live');
      await _events();
      expect(utf8.decode(server.inputBytes), '\x1b[200~live\x1b[201~');
      server.inputBytes.clear();
      server.panes.single.height = 40;
      server.layout(80, 40);
      await Future<void>.delayed(const Duration(milliseconds: 70));
      terminal.paste('after-resize');
      await _events();
      expect(utf8.decode(server.inputBytes), '\x1b[200~after-resize\x1b[201~');
    },
  );

  test(
    'attaching in the alternate screen preserves the saved primary screen',
    () async {
      server.alternate = true;
      server.captureText = 'editor buffer';
      server.savedCaptureText = 'shell before editor';
      await server.start(client);
      final terminal = client.panes['%0']!.session.terminal;
      expect(terminal.isUsingAltBuffer, isTrue);
      expect(terminal.buffer.getText().trim(), 'editor buffer');
      server.paneOutput('%0', ascii.encode('\x1b[?1049l'));
      expect(terminal.isUsingAltBuffer, isFalse);
      expect(terminal.buffer.getText().trim(), 'shell before editor');
    },
  );

  test(
    'a parser sequence pending at capture is completed by live output',
    () async {
      server.pendingBytes = r'\033[32';
      await server.start(client);
      server.paneOutput('%0', ascii.encode('mgreen\x1b[0m'));
      final terminal = client.panes['%0']!.session.terminal;
      expect(terminal.buffer.getText().trim(), 'captured %0green');
      expect(terminal.buffer.lines[0].getForeground(11), isNot(0));
    },
  );

  test(
    'select, split and create use validated IDs and update server topology',
    () async {
      await server.start(client);
      final original = client.panes['%0']!.session;
      await client.splitPane('%0', horizontal: true);
      expect(client.panes, hasLength(2));
      expect(client.panes['%0']!.session, same(original));
      await client.selectPane('%1');
      expect(client.activePaneId, '%1');
      await client.newWindow();
      expect(client.windows, hasLength(2));
      expect(client.activeWindowId, '@1');
      await client.selectWindow('@0');
      expect(client.activeWindowId, '@0');
      expect(client.activePaneId, '%1');
      await expectLater(
        client.selectPane('%0 ; kill-server'),
        throwsArgumentError,
      );
      await expectLater(client.selectWindow('@900'), throwsArgumentError);
      expect(
        server.commands.any((command) => command.contains('kill-')),
        isFalse,
      );
    },
  );

  test(
    'external topology change reconciles without recreating retained panes',
    () async {
      await server.start(client);
      final first = client.panes['%0']!.session;
      server.addSplit();
      server.notification('%layout-change @0 ignored-layout-format');
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(client.panes, hasLength(2));
      expect(client.panes['%0']!.session, same(first));
      server.panes.removeLast();
      server.panes.first.width = 80;
      server.notification('%layout-change @0 ignored-layout-format');
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(client.panes.keys, ['%0']);
      expect(first.isConnected, isTrue);
    },
  );

  test('resize gates redraw bytes before metadata arrives', () async {
    await server.start(client);
    final terminal = client.panes['%0']!.session.terminal;
    server.panes.single.height = 40;
    server.captureText = '${'\n' * 39}row40';
    server.cursorY = 39;
    server.layout(80, 40);
    server.paneOutput('%0', ascii.encode('\x1b[40;1Hrow40'));
    // This output would clamp to row24 in the old emulator without gating.
    expect(terminal.buffer.getText(), isNot(contains('row40')));
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(client.ready, isTrue);
    expect(terminal.viewHeight, 40);
    final rows = terminal.buffer.getText().split('\n');
    expect(rows[39], 'row40');
    expect(rows[23], isNot(contains('row40')));
  });

  test(
    'typing during a blocked resize capture is retained and delivered',
    () async {
      await server.start(client);
      final terminal = client.panes['%0']!.session.terminal;
      final gate = Completer<void>();
      final entered = Completer<void>();
      server.captureGate = gate;
      server.captureEntered = entered;
      server.panes.single.height = 40;
      server.layout(80, 40);
      await entered.future.timeout(const Duration(seconds: 1));
      terminal.textInput('typed during resize');
      await _events();
      expect(server.inputBytes, isEmpty);
      gate.complete();
      await _events();
      expect(client.ready, isTrue);
      expect(terminal.viewHeight, 40);
      expect(utf8.decode(server.inputBytes), 'typed during resize');
    },
  );

  test('unchanged layout keeps scrollback and streaming output', () async {
    server.addSplit();
    await server.start(client);
    final terminal = client.panes['%0']!.session.terminal;
    server.paneOutput(
      '%0',
      ascii.encode(List.generate(300, (i) => 'history$i\r\n').join()),
    );
    final captureCount = server.commands
        .where((command) => command.startsWith('capture-pane'))
        .length;
    const layout = '0000,80x24,0,0{40x24,0,0,0,39x24,41,0,1}';
    server.notification('%layout-change @0 $layout $layout *');
    server.paneOutput('%0', ascii.encode('still-live'));
    expect(terminal.buffer.getText(), contains('still-live'));
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(terminal.buffer.getText(), contains('history0'));
    expect(
      server.commands.where((command) => command.startsWith('capture-pane')),
      hasLength(captureCount),
    );
  });

  test('new layout during metadata never publishes stale geometry', () async {
    await server.start(client);
    final published = <int>[];
    client.addListener(() => published.add(client.windows.single.height));
    server.panes.single.height = 40;
    server.captureText = '${'\n' * 39}row40';
    server.cursorY = 39;
    server.afterCommand = (command) {
      if (!command.startsWith('list-panes')) return;
      server.afterCommand = null;
      server.panes.single.height = 60;
      server.captureText = '${'\n' * 59}row60';
      server.cursorY = 59;
      server.layout(80, 60);
      server.paneOutput('%0', ascii.encode('\x1b[60;1Hrow60'));
    };
    server.layout(80, 40);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(client.ready, isTrue);
    expect(client.windows.single.height, 60);
    expect(published, isNot(contains(40)));
    expect(
      client.panes['%0']!.session.terminal.buffer.getText().split('\n')[59],
      'row60',
    );
  });

  test(
    'new layout invalidates an in-flight capture before resuming output',
    () async {
      await server.start(client);
      server.panes.single.height = 40;
      server.captureText = '${'\n' * 39}old-snapshot';
      server.cursorY = 39;
      server.afterCommand = (command) {
        if (!command.startsWith('capture-pane -p -e -C -t')) return;
        server.afterCommand = null;
        server.panes.single.height = 60;
        server.captureText = '${'\n' * 59}current-snapshot';
        server.cursorY = 59;
        server.layout(80, 60);
        server.paneOutput('%0', ascii.encode('\x1b[60;1Hcurrent-snapshot'));
      };
      server.layout(80, 40);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(client.ready, isTrue);
      expect(client.windows.single.height, 60);
      final text = client.panes['%0']!.session.terminal.buffer.getText();
      expect(text.split('\n')[59], 'current-snapshot');
      expect(text, isNot(contains('old-snapshot')));
    },
  );

  test(
    'capture dimensions detect a resize after the initial metadata',
    () async {
      server.afterCommand = (command) {
        if (!command.startsWith('list-panes')) return;
        server.afterCommand = null;
        server.panes.single.height = 40;
        server.captureText = '${'\n' * 39}new-size';
        server.cursorY = 39;
      };
      await server.start(client);
      expect(client.ready, isTrue);
      expect(client.windows.single.height, 40);
      expect(
        client.panes['%0']!.session.terminal.buffer.getText().split('\n')[39],
        'new-size',
      );
    },
  );

  test(
    'superseded replacement panes are pruned without releasing visible panes',
    () async {
      void replacePanes(int firstId) {
        server.panes
          ..clear()
          ..addAll(
            List.generate(TmuxControlClient.maximumPanes, (index) {
              return _Pane('%${firstId + index}', '@0', active: index == 0)
                ..height = 1
                ..y = index;
            }),
          );
      }

      server.cursorX = 0;
      server.captureText = '';
      replacePanes(0);
      await server.start(client);
      final visible = client.panes['%0']!.session;
      var firstId = 100;
      var superseded = 0;
      replacePanes(firstId);
      server.afterCommand = (command) {
        if (command != "refresh-client -A '%${firstId + 63}:continue'" ||
            firstId == 400) {
          return;
        }
        expect(visible.isConnected, isTrue);
        firstId += 100;
        superseded++;
        replacePanes(firstId);
        server.notification('%layout-change @0 replacement-layout');
      };
      server.notification('%layout-change @0 replacement-layout');
      await client.selectWindow('@0');
      expect(client.ready, isTrue);
      expect(superseded, 3);
      expect(client.panes, hasLength(64));
      expect(client.panes.containsKey('%400'), isTrue);
      expect(client.panes.containsKey('%0'), isFalse);
      await _events();
      expect(visible.isConnected, isFalse);
    },
  );

  test(
    'capture retains literal backslashes and restored cell colors',
    () async {
      server.captureText = r'\033[31mC:\\tmp\\033\033[0m';
      server.cursorX = 10;
      await server.start(client);
      final terminal = client.panes['%0']!.session.terminal;
      expect(terminal.buffer.getText().trim(), r'C:\tmp\033');
      expect(terminal.buffer.lines[0].getForeground(0), isNot(0));
    },
  );

  test(
    'input queue admission revokes remaining chunks after a stalled reply',
    () async {
      await server.start(client);
      final session = client.panes['%0']!.session;
      server.holdPrefix = 'send-keys';
      server.heldEntered = Completer<void>();
      session.terminal.textInput('a' * 5000);
      await server.heldEntered!.future;
      // Force a later command while the input reply is held. Browser timer
      // clamping can also trigger the refresh timer during _events; its reply
      // must not be mistaken for the earlier stalled input response.
      var selectionCompleted = false;
      final selecting = client.selectPane('%0').then((_) {
        selectionCompleted = true;
      });
      await _events();
      expect(selectionCompleted, isFalse);
      expect(
        server.commands.where((command) => command.startsWith('send-keys')),
        hasLength(1),
      );
      session.terminal.textInput('b' * 12000);
      expect(session.isConnected, isFalse);
      expect(session.error.toString(), contains('Pending terminal input'));
      server.replyToHeld();
      await selecting;
      await _events();
      expect(
        server.commands.where((command) => command.startsWith('send-keys')),
        hasLength(1),
      );
      expect(client.ready, isTrue);
    },
  );

  test(
    'early cleanup errors are observed while source cancellation is pending',
    () async {
      await server.start(client);
      server.cancelGate = Completer<void>();
      server.failClose = true;
      final closing = client.close();
      final expected = expectLater(closing, throwsStateError);
      await _events();
      server.cancelGate!.complete();
      await expected;
      expect(client.error.toString(), contains('cleanup failure'));
      server.failClose = false;
      await client.close();
      expect(server.closeCount, 2);
    },
  );

  test(
    'hook guards cannot consume the pending user command response',
    () async {
      await server.start(client);
      server.injectHook = true;
      await client.selectWindow('@0');
      expect(client.ready, isTrue);
      expect(client.activeWindowId, '@0');
    },
  );

  test('resize coalesces rapid changes and uses client size policy', () async {
    await server.start(client);
    final a = client.resize(100, 30);
    final b = client.resize(120, 36);
    final c = client.resize(140, 42);
    await Future.wait([a, b, c]);
    final resizes = server.commands
        .where((command) => command.startsWith('refresh-client -C'))
        .toList();
    expect(resizes, ['refresh-client -C 80x24', 'refresh-client -C 140x42']);
    expect(client.windows.single.width, 140);
    expect(client.panes['%0']!.session.terminal.viewWidth, 140);
  });

  test(
    'resize retains the original size requested during an in-flight change',
    () async {
      await server.start(client);
      server.deferReplies = true;
      final changing = client.resize(120, 40);
      // Wait for the fake server's state, not a fixed delay: a busy runner
      // can take longer than 100 ms to deliver the command (macOS CI).
      await _until(() => server.panes.single.width == 120);
      expect(server.panes.single.width, 120);
      final intermediate = client.resize(160, 50);
      var restored = false;
      final restoring = client.resize(80, 24).then((_) => restored = true);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(restored, isFalse);
      // An unresolved resize owns the wire; further requests retain only the
      // latest geometry, including one equal to the old completed dimensions.
      expect(
        server.commands.where(
          (command) => command.startsWith('refresh-client -C'),
        ),
        ['refresh-client -C 80x24', 'refresh-client -C 120x40'],
      );
      server.deferReplies = false;
      server.flushReplies();
      await Future.wait([changing, intermediate, restoring]);
      expect(
        server.commands.where(
          (command) => command.startsWith('refresh-client -C'),
        ),
        [
          'refresh-client -C 80x24',
          'refresh-client -C 120x40',
          'refresh-client -C 80x24',
        ],
      );
      expect(client.windows.single.width, 80);
      expect(client.panes['%0']!.session.terminal.viewWidth, 80);
      expect(client.panes['%0']!.session.terminal.viewHeight, 24);
    },
  );

  test(
    'repeated in-flight size waits without issuing another resize',
    () async {
      await server.start(client);
      server.deferReplies = true;
      final first = client.resize(120, 40);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final repeated = client.resize(120, 40);
      server.deferReplies = false;
      server.flushReplies();
      await Future.wait([first, repeated]);
      expect(
        server.commands.where(
          (command) => command.startsWith('refresh-client -C'),
        ),
        ['refresh-client -C 80x24', 'refresh-client -C 120x40'],
      );
      expect(client.windows.single.width, 120);
    },
  );

  test(
    'closing an in-flight resize settles queued geometry without sending it',
    () async {
      await server.start(client);
      server.deferReplies = true;
      final first = client.resize(120, 40);
      final failed = expectLater(first, throwsA(isA<TmuxControlException>()));
      // Resizes wait 80 ms before going out; wait for this one to be in
      // flight rather than a fixed time a busy runner can miss.
      final sent = Stopwatch()..start();
      while (!server.commands.contains('refresh-client -C 120x40') &&
          sent.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final queued = client.resize(80, 24);
      await client.close();
      await Future.wait([failed, queued]);
      server.flushReplies();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(
        server.commands.where(
          (command) => command.startsWith('refresh-client -C'),
        ),
        ['refresh-client -C 80x24', 'refresh-client -C 120x40'],
      );
      expect(client.isClosed, isTrue);
    },
  );

  test('pane captures amortize round trips with bounded synchronous groups', () async {
    server.setPaneRows(20);
    server.afterCommand = (command) {
      if (command.startsWith('list-panes')) {
        server.afterCommand = null;
        server.deferReplies = true;
      }
    };
    final starting = server.start(client);
    await _events();
    expect(client.ready, isFalse);
    expect(client.panes, isEmpty);
    // One pending group captures several panes, but cannot consume the full
    // 256-command budget before a single server reply has returned.
    expect(server.captureWrites, hasLength(1));
    final firstGroup = server.captureWrites.single.split(' ; ');
    expect(
      firstGroup.where((command) => command.contains(':continue')),
      hasLength(8),
    );
    expect(firstGroup, hasLength(56));
    server.flushReplies();
    await _events();
    expect(server.captureWrites, hasLength(2));
    expect(client.panes, isEmpty);
    server.deferReplies = false;
    server.flushReplies();
    await starting;
    // Twenty panes require three capture round trips, not twenty. Each pane
    // remains independent and all are published only when the full view exists.
    expect(server.captureWrites, hasLength(3));
    expect(client.panes, hasLength(20));
    expect(client.ready, isTrue);
    for (final pane in client.panes.values) {
      expect(pane.session.terminal.viewWidth, 80);
      expect(pane.session.terminal.viewHeight, 1);
    }
  });

  test(
    'closing a grouped capture revokes unissued groups and publication',
    () async {
      server.setPaneRows(20);
      server.afterCommand = (command) {
        if (command.startsWith('list-panes')) {
          server.afterCommand = null;
          server.deferReplies = true;
        }
      };
      final starting = server.start(client);
      final failed = expectLater(
        starting,
        throwsA(isA<TmuxControlException>()),
      );
      await _events();
      expect(server.captureWrites, hasLength(1));
      await client.close();
      server.flushReplies();
      await failed;
      expect(client.panes, isEmpty);
      expect(client.isClosed, isTrue);
      expect(server.captureWrites, hasLength(1));
    },
  );

  testWidgets(
    'progressing captures retain per-pane deadlines and queued input budget',
    (tester) async {
      // Futures and stream controllers must belong to this fake-clock zone,
      // rather than the ordinary test fixture created by the shared setUp.
      final server = _Server();
      final client = server.client();
      try {
        server.setPaneRows(8);
        final starting = server.start(client);
        await tester.pump();
        await starting;
        await tester.pump(const Duration(milliseconds: 40));
        server.afterCommand = (command) {
          if (command.startsWith('list-panes')) {
            server.afterCommand = null;
            server.deferReplies = true;
          }
        };
        server.notification('%layout-change @0 recapture-all-panes');
        await tester.pump(const Duration(milliseconds: 40));
        expect(server.deferredReplies, hasLength(56));
        final session = client.panes['%0']!.session;
        session.terminal.textInput('queued behind the snapshot');
        await tester.pump();
        expect(server.deferredReplies, hasLength(57));

        // This fixture's timeout is three seconds. A complete pane arrives
        // every two seconds, so all eight retain their original budget even
        // though the grouped capture takes sixteen seconds overall.
        for (var pane = 0; pane < 8; pane++) {
          await tester.pump(const Duration(seconds: 2));
          expect(client.ready, isTrue, reason: 'waiting for pane $pane');
          server.flushReplies(limit: 7);
          await tester.pump();
        }
        expect(server.deferredReplies, hasLength(1));
        await tester.pump(const Duration(seconds: 2));
        expect(client.ready, isTrue);
        expect(session.isConnected, isTrue);
        server.deferReplies = false;
        server.flushReplies();
        await tester.pump();
        expect(client.error, isNull);
        expect(session.error, isNull);
        expect(utf8.decode(server.inputBytes), 'queued behind the snapshot');
      } finally {
        final closing = client.close();
        await tester.pump();
        await closing;
        client.dispose();
      }
    },
  );

  testWidgets(
    'partial pane replies cannot extend a grouped capture hard deadline',
    (tester) async {
      final server = _Server();
      final client = server.client();
      try {
        server.setPaneRows(8);
        server.afterCommand = (command) {
          if (command.startsWith('list-panes')) {
            server.afterCommand = null;
            server.deferReplies = true;
          }
        };
        final starting = server.start(client);
        final failed = expectLater(
          starting,
          throwsA(isA<TmuxControlException>()),
        );
        await tester.pump();
        expect(server.deferredReplies, hasLength(56));
        await tester.pump(const Duration(seconds: 2));
        server.flushReplies(limit: 1);
        await tester.pump();
        expect(client.isClosed, isFalse);
        // The first pane still has six pending replies. Progress on its first
        // command must not renew the complete pane's three-second hard cap.
        await tester.pump(const Duration(seconds: 1));
        await failed;
        expect(client.isClosed, isTrue);
        expect(client.error.toString(), contains('timed out'));
        expect(client.panes, isEmpty);
        server.flushReplies();
        await tester.pump();
        expect(server.closeCount, 1);
      } finally {
        final closing = client.close();
        await tester.pump();
        await closing;
        client.dispose();
      }
    },
  );

  test('close revokes queued input and keeps read-only pane buffers', () async {
    await server.start(client);
    final session = client.panes['%0']!.session;
    session.terminal.textInput('should be canceled');
    final closing = client.close();
    session.terminal.textInput('late');
    await closing;
    await _events();
    expect(server.closeCount, 1);
    expect(server.inputBytes, isEmpty);
    expect(client.isClosed, isTrue);
    expect(session.terminal.buffer.getText(), contains('captured %0'));
    expect(session.isConnected, isFalse);
    await client.close();
    expect(server.closeCount, 1);
  });

  test(
    'detach sends only the client detach command and preserves remote panes',
    () async {
      await server.start(client);
      await client.detach();
      expect(server.commands.last, 'detach-client');
      expect(server.panes, hasLength(1));
      expect(
        server.commands.any((command) => command.contains('kill-')),
        isFalse,
      );
      expect(await client.done, 0);
    },
  );

  test(
    'unsupported tmux version and malformed metadata fail before publication',
    () async {
      server.version = '3.1c';
      await expectLater(
        server.start(client),
        throwsA(isA<TmuxControlException>()),
      );
      expect(client.ready, isFalse);
      expect(client.panes, isEmpty);
      expect(server.closeCount, 1);
    },
  );

  test(
    'duplicate IDs, overlapping geometry and excessive sizes fail closed',
    () async {
      server.addSplit();
      server.panes.last.x = 0;
      await expectLater(server.start(client), throwsA(isA<Exception>()));
      expect(client.ready, isFalse);
      expect(server.closeCount, 1);
    },
  );

  test('startup cancellation owns late protocol events and does not resurrect panes', () async {
    final starting = client.start();
    final expected = expectLater(
      starting,
      throwsA(isA<TmuxControlException>()),
    );
    await client.close();
    await expected;
    expect(client.panes, isEmpty);
    expect(server.closeCount, 1);
  });

  test(
    'a timed out command closes the stream instead of reusing late replies',
    () async {
      await client.close();
      client.dispose();
      server = _Server();
      client = server.client(commandTimeout: const Duration(milliseconds: 50));
      await server.start(client);
      server.holdPrefix = 'select-window';
      await expectLater(
        client.selectWindow('@0'),
        throwsA(isA<TmuxControlException>()),
      );
      expect(client.isClosed, isTrue);
      expect(server.closeCount, 1);
    },
  );

  test(
    'unknown unbounded output is not retained before pane discovery',
    () async {
      await server.start(client);
      for (var i = 0; i < 100; i++) {
        server.paneOutput('%999', List.filled(2048, 120));
      }
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(client.ready, isTrue);
      expect(client.panes.keys, ['%0']);
      expect(
        client.panes['%0']!.session.terminal.buffer.getText(),
        isNot(contains('xxxx')),
      );
    },
  );

  test(
    'a failed multi-command capture aborts before any later response is reused',
    () async {
      server.failPrefix = 'capture-pane';
      await expectLater(
        server.start(client),
        throwsA(isA<TmuxControlException>()),
      );
      expect(client.ready, isFalse);
      expect(client.isClosed, isTrue);
      expect(server.closeCount, 1);
    },
  );

  test(
    'natural EOF with a partial guard is a visible protocol failure',
    () async {
      await server.start(client);
      server.output.add(ascii.encode('%begin 10 20 1\ntruncated'));
      server.exit.complete(7);
      await server.output.close();
      await client.done;
      expect(client.error.toString(), contains('ended early'));
      expect(client.isClosed, isTrue);
    },
  );
}

Future<void> _events() async {
  for (var i = 0; i < 12; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

class _Pane {
  _Pane(
    this.id,
    this.windowId, {
    this.width = 80,
    this.x = 0,
    this.active = true,
  });
  final String id;
  final String windowId;
  int width, x;
  int height = 24, y = 0;
  bool active;
}

class _Server {
  _Server() {
    output = StreamController<List<int>>(
      sync: true,
      // Avoid StreamSubscription.cancel's root-zone null Future singleton:
      // fake-clock tests need cancellation owned by their current zone.
      onCancel: () => cancelGate?.future ?? Future<void>.value(),
    );
  }
  late final StreamController<List<int>> output;
  final exit = Completer<int?>();
  final commands = <String>[];
  final captureWrites = <String>[];
  final deferredReplies = <List<int>>[];
  bool deferReplies = false;
  final inputBytes = <int>[];
  final panes = [_Pane('%0', '@0')];
  String activeWindow = '@0';
  String version = '3.3a';
  String savedCursor = '0 0';
  String? holdPrefix,
      failPrefix,
      captureText,
      afterCapture,
      savedCaptureText,
      pendingBytes;
  int cursorX = 11, cursorY = 0;
  bool cursorMode = false, bracketMode = false;
  bool bracketFlagSupported = false;
  bool alternate = false;
  int serial = 100;
  int closeCount = 0;
  Completer<void>? cancelGate;
  Completer<void>? captureGate, captureEntered;
  bool failClose = false, injectHook = false;
  int? heldSerial;
  Completer<void>? heldEntered;
  final heldFollowingReplies = <List<int>>[];
  void Function(String)? afterCommand;

  TmuxControlClient client({
    Duration commandTimeout = const Duration(seconds: 3),
  }) => TmuxControlClient(
    output: output.stream,
    write: write,
    close: close,
    exitCode: exit.future,
    commandTimeout: commandTimeout,
  );
  Future<void> start(TmuxControlClient client) async {
    final starting = client.start();
    output.add(
      ascii.encode('%begin 1 99 0\n%end 1 99 0\n%session-changed \$0 work\n'),
    );
    await starting;
  }

  void addSplit() {
    panes.first.width = 40;
    panes.add(_Pane('%1', '@0', width: 39, x: 41, active: false));
  }

  void setPaneRows(int count) {
    cursorX = 0;
    captureText = '';
    panes
      ..clear()
      ..addAll(
        List.generate(count, (index) {
          return _Pane('%$index', '@0', active: index == 0)
            ..height = 1
            ..y = index;
        }),
      );
  }

  void flushReplies({int? limit}) {
    final replies = deferredReplies
        .take(limit ?? deferredReplies.length)
        .toList();
    deferredReplies.removeRange(0, replies.length);
    for (final reply in replies) {
      if (!output.isClosed) output.add(reply);
    }
  }

  void notification(String record) {
    if (!output.isClosed) output.add(utf8.encode('$record\n'));
  }

  void layout(int width, int height) {
    final value = '0000,${width}x$height,0,0,0';
    notification('%layout-change @0 $value $value *');
  }

  void paneOutput(String id, List<int> bytes) {
    final escaped = <int>[];
    for (final byte in bytes) {
      if (byte < 32 || byte == 92) {
        escaped.addAll(
          ascii.encode('\\${byte.toRadixString(8).padLeft(3, '0')}'),
        );
      } else {
        escaped.add(byte);
      }
    }
    if (!output.isClosed) {
      output.add([...ascii.encode('%output $id '), ...escaped, 10]);
    }
  }

  Future<void> close() async {
    closeCount++;
    if (failClose) throw StateError('cleanup failure');
    if (!exit.isCompleted) exit.complete(0);
    if (!output.isClosed) unawaited(output.close());
  }

  Future<void> write(String value) async {
    if (value.startsWith('refresh-client -A')) captureWrites.add(value);
    if (captureGate != null && value.startsWith('refresh-client -A')) {
      final gate = captureGate!;
      captureGate = null;
      captureEntered?.complete();
      await gate.future;
    }
    for (final command in value.trimRight().split(' ; ')) {
      if (output.isClosed) return;
      commands.add(command);
      final number = ++serial;
      if (holdPrefix != null && command.startsWith(holdPrefix!)) {
        heldSerial = number;
        if (heldEntered?.isCompleted == false) heldEntered!.complete();
        return;
      }
      var body = <String>[];
      var failure = false;
      if (failPrefix != null && command.startsWith(failPrefix!)) {
        body = ['forced failure'];
        failure = true;
      } else if (command == "display-message -p '#{version}'") {
        body = [version];
      } else if (command.startsWith('list-windows')) {
        body = panes.map((pane) => pane.windowId).toSet().map((id) {
          final children = panes.where((pane) => pane.windowId == id);
          final active = children.firstWhere((pane) => pane.active);
          final width = children
              .map((pane) => pane.x + pane.width)
              .reduce((a, b) => a > b ? a : b);
          final height = children
              .map((pane) => pane.y + pane.height)
              .reduce((a, b) => a > b ? a : b);
          return '$id ${id.substring(1)} $width $height ${id == activeWindow ? 1 : 0} ${active.id} 0 window ${id.substring(1)}';
        }).toList();
      } else if (command.startsWith('list-panes')) {
        body = panes
            .map(
              (pane) =>
                  '${pane.windowId} ${pane.id} ${pane.width} ${pane.height} ${pane.x} ${pane.y} ${pane.active ? 1 : 0}',
            )
            .toList();
      } else if (command.startsWith('capture-pane')) {
        final id = RegExp(r'-t (%\d+)').firstMatch(command)![1]!;
        final pane = panes.firstWhere((pane) => pane.id == id);
        if (command.contains(' -P ')) {
          body = pendingBytes == null ? [] : [pendingBytes!];
        } else if (command.contains(' -a ')) {
          body = alternate ? (savedCaptureText ?? '').split('\n') : [];
          if (alternate) {
            while (body.length < pane.height) {
              body.add('');
            }
          }
        } else {
          body = (captureText ?? 'captured $id').split('\n');
          while (body.length < pane.height) {
            body.add('');
          }
        }
      } else if (command.startsWith('display-message -p -t')) {
        final id = RegExp(r'-t (%\d+)').firstMatch(command)![1]!;
        final pane = panes.firstWhere((pane) => pane.id == id);
        // Expand the actual requested formats so a missing/unknown field in
        // the command cannot accidentally pass with a hard-coded reply shape.
        final values = <String, String>{
          'cursor_x': '$cursorX',
          'cursor_y': '$cursorY',
          'alternate_on': alternate ? '1' : '0',
          'cursor_flag': '1',
          'keypad_cursor_flag': cursorMode ? '1' : '0',
          'keypad_flag': '0',
          'insert_flag': '0',
          'wrap_flag': '1',
          'origin_flag': '0',
          if (bracketFlagSupported)
            'bracket_paste_flag': bracketMode ? '1' : '0',
          'scroll_region_upper': '0',
          'scroll_region_lower': '${pane.height - 1}',
          'alternate_saved_x': savedCursor.split(' ')[0],
          'alternate_saved_y': savedCursor.split(' ')[1],
          'pane_width': '${pane.width}',
          'pane_height': '${pane.height}',
        };
        final format = command.substring(
          command.indexOf("'") + 1,
          command.lastIndexOf("'"),
        );
        body = [
          format.replaceAllMapped(
            RegExp(r'#\{([^{}]+)\}'),
            (match) => values[match[1]!] ?? '',
          ),
        ];
      } else if (command.startsWith('send-keys')) {
        inputBytes.addAll(
          command
              .split(' ')
              .skip(4)
              .map((value) => int.parse(value, radix: 16)),
        );
      } else if (command.startsWith('select-window')) {
        activeWindow = command.split(' ').last;
      } else if (command.startsWith('select-pane')) {
        final selected = panes.firstWhere(
          (pane) => pane.id == command.split(' ').last,
        );
        for (final pane in panes.where(
          (pane) => pane.windowId == selected.windowId,
        )) {
          pane.active = identical(pane, selected);
        }
      } else if (command.startsWith('split-window')) {
        addSplit();
      } else if (command == 'new-window') {
        activeWindow = '@1';
        panes.add(_Pane('%2', '@1'));
      } else if (command.startsWith('refresh-client -C')) {
        final size = command.split(' ').last.split('x').map(int.parse).toList();
        if (panes.length == 1) {
          panes.first.width = size[0];
          panes.first.height = size[1];
        }
      }
      final response = StringBuffer('%begin 1 $number 1\n');
      for (final line in body) {
        response.writeln(line);
      }
      response.writeln('%${failure ? 'error' : 'end'} 1 $number 1');
      if (command.endsWith(":continue'") && afterCapture != null) {
        final id = RegExp(r'(%\d+):continue').firstMatch(command)![1]!;
        response.writeln('%output $id $afterCapture');
      }
      if (injectHook) {
        injectHook = false;
        output.add(ascii.encode('%begin 1 999 0\nhook output\n%end 1 999 0\n'));
      }
      final encoded = utf8.encode(response.toString());
      if (heldSerial != null) {
        // A later command cannot overtake an earlier blocked response in
        // this ordered control stream, even when a refresh timer fires.
        heldFollowingReplies.add(encoded);
      } else if (deferReplies) {
        deferredReplies.add(encoded);
      } else {
        output.add(encoded);
      }
      afterCommand?.call(command);
      if (failure) return;
    }
  }

  void replyToHeld() {
    final number = heldSerial!;
    output.add(ascii.encode('%begin 1 $number 1\n%end 1 $number 1\n'));
    heldSerial = null;
    holdPrefix = null;
    for (final reply in heldFollowingReplies) {
      if (deferReplies) {
        deferredReplies.add(reply);
      } else {
        output.add(reply);
      }
    }
    heldFollowingReplies.clear();
  }
}

/// Polls [condition] until it holds, failing after [timeout].
Future<void> _until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not reached', timeout);
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
