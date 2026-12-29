import 'dart:async';

import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/services/panel_source_service.dart';
import 'package:crisp_cloud/services/remote_start_folder.dart';
import 'package:crisp_cloud/services/storage_identity.dart';
import 'package:crisp_cloud/widgets/remote_start_folder_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/workflow_fake_client.dart';
import 'support/workspace_fixture.dart';

class _Client extends WorkflowFakeClient implements RemoteHomeDirectory {
  _Client([this.account = 'alice']);
  String? account;
  @override
  String? get userId => account;
  final requests = <String>[];
  Completer<String>? hold;
  @override
  Future<String> loginDirectory() async =>
      hold?.future ?? Future.value('/users/alice');
  @override
  Future<Map<String, dynamic>> listPath(String path) {
    requests.add(path);
    if (path == '/gone') throw StateError('Folder unavailable');
    return super.listPath(path);
  }

  RemotePanelSource get source => RemotePanelSource(
    client: this,
    providerName: providerName,
    path: rootPath,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Client client;
  late ProviderContainer container;
  late PanelNotifier panel;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    client = _Client()..put('/users/alice/hello.txt', [1]);
    container = ProviderContainer(
      overrides: [authProvider.overrideWith((_) => WorkspaceTestAuth(client))],
    );
    panel = container.read(panelProvider(PanelSide.remote));
  });
  tearDown(() => container.dispose());

  test(
    'only normalized absolute folders within the storage root are allowed',
    () {
      for (final path in [
        '',
        'relative',
        '/other',
        '/rooted',
        '/root/../etc',
        '/root/.',
        '/root//dir',
        '/root/a:/b',
        '/root/\u0000',
      ]) {
        expect(
          RemoteStartFolder.validPath(path, '/root'),
          isFalse,
          reason: path,
        );
      }
      expect(RemoteStartFolder.validPath('/root/日 本', '/root'), isTrue);
      expect(RemoteStartFolder.validPath('/', '/'), isTrue);
    },
  );

  test(
    'server home opens directly while ordinary cloud storage starts at root',
    () async {
      await panel.openRemoteAccount(client.source);
      expect(client.requests, ['/users/alice']);
      expect(panel.currentPath, '/users/alice');
      expect(panel.files!.last.name, 'hello.txt');
      expect(
        (await RemoteStartFolder.read(WorkflowFakeClient())).mode,
        RemoteStartMode.root,
      );
      expect(
        (await SharedPreferences.getInstance()).getKeys().where(
          (k) => k.startsWith('remote_start_folder'),
        ),
        isEmpty,
      );
    },
  );

  test(
    'last location survives a new session and is scoped to the exact account',
    () async {
      final ref = storageReferenceForClient(client);
      await const RemoteStartFolder(
        RemoteStartMode.last,
        path: '/work',
      ).save(ref);
      await panel.openRemoteAccount(client.source);
      await panel.navigateToPath('/work/subfolder');
      expect((await RemoteStartFolder.read(_Client())).path, '/work/subfolder');
      await panel.navigateBack();
      expect((await RemoteStartFolder.read(_Client())).path, '/work');
      await panel.navigateForward();
      expect((await RemoteStartFolder.read(_Client())).path, '/work/subfolder');
      expect((await RemoteStartFolder.read(_Client('bob'))).path, isNull);
      await const RemoteStartFolder(RemoteStartMode.root).save(ref);
      await panel.openRemoteAccount(client.source);
      expect(panel.currentPath, '/');
      expect((await RemoteStartFolder.read(client)).path, isNull);
    },
  );

  test(
    'missing custom folder falls back without replacing the preference',
    () async {
      await const RemoteStartFolder(
        RemoteStartMode.custom,
        path: '/gone',
      ).save(storageReferenceForClient(client));
      await panel.openRemoteAccount(client.source);
      expect(client.requests, ['/gone', '/']);
      expect(panel.hasVerifiedDirectoryListing, isTrue);
      expect(panel.currentPath, '/');
      expect((await RemoteStartFolder.read(client)).path, '/gone');
    },
  );

  test(
    'disconnected, replaced and anonymous sessions cannot reuse a saved path',
    () async {
      final anonymous = _Client(null);
      await expectLater(
        const RemoteStartFolder(
          RemoteStartMode.last,
          path: '/',
        ).save(storageReferenceForClient(anonymous)),
        throwsFormatException,
      );
      client.hold = Completer<String>();
      final open = panel.openRemoteAccount(client.source);
      await Future<void>.delayed(Duration.zero);
      client.account = 'bob';
      client.hold!.complete('/users/alice');
      await open;
      expect(client.requests, isEmpty);
      client.current = false;
      await panel.openRemoteAccount(client.source);
      expect(client.requests, isEmpty);
    },
  );

  test('slow home lookup never takes over a newer navigation', () async {
    client.hold = Completer<String>();
    final open = panel.openRemoteAccount(client.source);
    await Future<void>.delayed(Duration.zero);
    await panel.navigateToPath('/chosen');
    client.hold!.complete('/late');
    await open;
    expect(client.requests, ['/chosen']);
    expect(panel.currentPath, '/chosen');
  });

  testWidgets('start folder dialog validates and saves the custom path', (
    tester,
  ) async {
    await panel.openRemoteAccount(client.source);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showRemoteStartFolderDialog(
                context,
                panel.captureCurrentOrigin(),
              ),
              child: const Text('Choose'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Choose'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Specific folder'));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('custom-start-folder'));
    await tester.enterText(field, '../outside');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid path.'), findsOneWidget);
    await tester.enterText(field, '/custom');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect((await RemoteStartFolder.read(client)).path, '/custom');
    expect(find.byType(AlertDialog), findsNothing);
  });
}
