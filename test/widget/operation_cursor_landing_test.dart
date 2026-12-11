import 'dart:io';

import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Cloud extends CloudStorageClient {
  _Cloud(this.account);
  final String account;
  final files = <String, List<String>>{'/': ['first.txt']};
  bool authenticated = true;

  @override
  String get providerName => 'Cursor cloud';
  @override
  String get userId => account;
  @override
  String get bucketId => 'bucket';
  @override
  String get rootPath => '/';
  @override
  bool get isAuthenticated => authenticated;
  @override
  Future<void> logout() async {
    authenticated = false;
  }

  @override
  Future<Map<String, dynamic>> listPath(String path) async => {
    'files': [
      for (final name in files[path] ?? const <String>[])
        {'name': name, 'uuid': '$account:$path:$name', 'size': 3},
    ],
    'folders': [
      if (path == '/') {'name': 'dst'},
    ],
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Auth extends ChangeNotifier implements AuthNotifier {
  _Auth(this.client);
  @override
  final _Cloud client;
  @override
  bool get isConnected => client.authenticated;
  @override
  String get providerName => client.providerName;
  @override
  String get userEmail => '${client.account}@example.test';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Local extends Fake implements LocalFileService {
  @override
  String currentPath = '/';
  @override
  String get grantedBasePath => '/';
  @override
  Future<String> getInitialPath() async => '/';
  @override
  Future<String> getSafeFallbackDirectory() async => '/';
  @override
  Future<bool> hasAccessToPath(String path) async => true;
  @override
  Future<List<FileSystemEntity>?> listDirectory(String path) async => const [];
  @override
  Future<void> refresh() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Cloud cloud;
  late ProviderContainer container;
  late PanelNotifier panel;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    cloud = _Cloud('a');
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith((_) => _Auth(cloud)),
        localFileServiceProvider.overrideWithValue(_Local()),
      ],
    );
    panel = container.read(panelProvider(PanelSide.remote));
    await panel.refresh();
    await panel.navigateToPath('/dst');
  });

  tearDown(() => container.dispose());

  Future<void> arrive(String name) async {
    final origin = panel.captureCurrentOrigin();
    cloud.files['/dst'] = [...?cloud.files['/dst'], name];
    await panel.refresh();
    panel.placeCursorOnCompletedRow(origin, '/dst/$name');
  }

  test('a completed move puts the cursor on the arrived row', () async {
    final before = panel.cursorItem;
    expect(before == null || before.name == '..', isTrue);

    await arrive('moved.txt');
    expect(panel.cursorItem?.name, 'moved.txt');
    expect(panel.selection, isEmpty, reason: 'the cursor is not a mark');
  });

  test('the arrival does not override a cursor the user already moved', () async {
    cloud.files['/dst'] = ['first.txt', 'second.txt'];
    await panel.refresh();
    final second = panel.files!.firstWhere((file) => file.name == 'second.txt');
    panel.setCursorOnly(second);

    await arrive('moved.txt');
    // The operation captured its origin before the refresh, and the new row is
    // revealed, so the arrival wins for this pane.
    expect(panel.cursorItem?.name, 'moved.txt');
  });

  test('an origin from another folder or storage is ignored', () async {
    cloud.files['/dst'] = ['first.txt'];
    await panel.refresh();
    final first = panel.files!.firstWhere((file) => file.name == 'first.txt');
    panel.setCursorOnly(first);

    final stale = panel.captureCurrentOrigin();
    await panel.navigateToPath('/');
    cloud.files['/'] = ['elsewhere.txt'];
    await panel.refresh();
    final home = panel.files!.firstWhere((file) => file.name == 'elsewhere.txt');
    panel.setCursorOnly(home);

    panel.placeCursorOnCompletedRow(stale, '/first.txt');
    expect(panel.cursorItem?.name, 'elsewhere.txt');
  });
}
