import 'dart:async';
import 'dart:io';

import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/providers/file_clipboard_provider.dart';
import 'package:crisp_cloud/providers/native_file_operations_provider.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/services/native_file_operations.dart';
import 'package:crisp_cloud/widgets/file_clipboard_actions.dart';
import 'package:crisp_cloud/widgets/file_operation_dialog.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Cloud extends Fake implements CloudStorageClient {
  bool fileExists = true;
  Future<void> Function()? beforeList;
  int listCalls = 0;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    onCloudTransfer?.call();
    return super.noSuchMethod(invocation);
  }

  @override
  String get providerName => 'Clipboard test';
  @override
  String? get userId => 'account-a';
  @override
  String? get bucketId => null;
  @override
  String get rootPath => '/';
  @override
  bool isAuthenticated = true;
  @override
  Future<Map<String, dynamic>> listPath(String path) async {
    listCalls++;
    await beforeList?.call();
    return {
      'folders': <Map<String, dynamic>>[],
      'files': [
        if (fileExists)
          {'name': 'file.txt', 'size': 3, 'uuid': '$path/file-id'},
      ],
    };
  }
}

class _Auth extends ChangeNotifier implements AuthNotifier {
  _Auth(this.client);
  @override
  final _Cloud client;
  @override
  bool isConnected = true;
  @override
  String? get userEmail => 'test@example.invalid';
  @override
  String get providerName => client.providerName;
  void disconnect() {
    isConnected = false;
    client.isAuthenticated = false;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The fakes cannot copy bytes. When a transfer first asks the cloud fake for
/// anything it does not implement (the download), this hook runs and the
/// attempt then fails; a test may use it to make the source vanish first, as a
/// completed move would.
void Function()? onCloudTransfer;

class _Local extends Fake implements LocalFileService {
  _Local(this.directory) : currentPath = directory.path;
  final Directory directory;
  @override
  Future<bool> ensureAccess(String path) async => true;
  @override
  String currentPath;
  @override
  String? get grantedBasePath => directory.path;
  @override
  Future<String> getInitialPath() async => directory.path;
  @override
  Future<String> getSafeFallbackDirectory() async => directory.path;
  @override
  Future<List<FileSystemEntity>?> listDirectory(String path) async =>
      directory.list().toList();
  @override
  Future<void> refresh() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderContainer container;
  late _Auth auth;
  late Directory directory;
  String? clipboardText;
  Map<String, Object?>? nativeClipboard;
  const nativeChannel = MethodChannel('test/clipboard');
  const native = NativeFileOperations(channel: nativeChannel);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('clipboard-');
    await File('${directory.path}/local.txt').writeAsString('abc');
    auth = _Auth(_Cloud());
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith((_) => auth),
        localFileServiceProvider.overrideWithValue(_Local(directory)),
        nativeFileOperationsProvider.overrideWithValue(native),
      ],
    );
    clipboardText = null;
    nativeClipboard = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboardText = (call.arguments as Map)['text'] as String?;
          }
          if (call.method == 'Clipboard.getData') {
            return {'text': clipboardText};
          }
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (call) async {
          if (call.method == 'writeClipboard') {
            nativeClipboard = Map<String, Object?>.from(call.arguments as Map);
          }
          if (call.method == 'readClipboard') return nativeClipboard;
          return null;
        });
  });
  tearDown(() async {
    container.dispose();
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, null);
    await directory.delete(recursive: true);
  });

  Future<PanelNotifier> readyLocalPanel() async {
    final panel = container.read(panelProvider(PanelSide.local));
    final ready = Completer<void>();
    void check() {
      if (ready.isCompleted || panel.isLoading || panel.files == null) return;
      try {
        panel.captureCurrentOrigin();
        ready.complete();
      } on StateError {
        // Wait for the constructor's initial verified directory listing.
      }
    }

    panel.addListener(check);
    try {
      check();
      await ready.future.timeout(const Duration(seconds: 10));
    } finally {
      panel.removeListener(check);
    }
    return panel;
  }

  test(
    'clipboard retains original account and path after navigating away',
    () async {
      final panel = container.read(panelProvider(PanelSide.remote));
      await panel.refresh();
      final file = panel.files!.single;
      final clipboard = FileClipboardNotifier();
      await clipboard.capture(panel, [file], native, cut: false);
      await panel.navigateToPath('/other');
      expect(clipboard.selection!.files.single.path, '/file.txt');
      expect(clipboard.selection!.origin.source.currentPath, '/');
      expect(clipboard.selection!.origin.isCurrent, isTrue);
      expect(await clipboard.stillOwnsClipboard(native), isTrue);
      expect(clipboardText, startsWith('crispcloud://file-selection/'));
      expect(clipboardText, isNot(contains('account-a')));
    },
  );

  test('external text replaces the app selection and disconnect invalidates the source', () async {
    final panel = container.read(panelProvider(PanelSide.remote));
    await panel.refresh();
    final clipboard = FileClipboardNotifier();
    await clipboard.capture(panel, panel.files!, native, cut: true);
    expect(clipboard.selection!.cut, isTrue);
    clipboardText = 'different application';
    expect(await clipboard.stillOwnsClipboard(native), isFalse);
    auth.disconnect();
    expect(clipboard.selection!.origin.isCurrent, isFalse);
  });

  test(
    'desktop clipboard uses full native paths and preserves cut intent',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final panel = await readyLocalPanel();
      final files = panel.files!.where((file) => file.name != '..').toList();
      final clipboard = FileClipboardNotifier();
      await clipboard.capture(panel, files, native, cut: true);
      expect(nativeClipboard, {
        'paths': ['${directory.path}/local.txt'],
        'cut': true,
      });
      expect(clipboardText, isNull);
      expect(await clipboard.stillOwnsClipboard(native), isTrue);
      nativeClipboard = {
        'paths': ['/elsewhere/file'],
        'cut': true,
      };
      expect(await clipboard.stillOwnsClipboard(native), isFalse);
    },
  );
  testWidgets('cut cleanup preserves a newer copied selection', (tester) async {
    final originalPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final remote = container.read(panelProvider(PanelSide.remote));
      late PanelNotifier local;
      final clipboard = container.read(fileClipboardProvider);
      await tester.runAsync(() async {
        await remote.refresh();
        local = await readyLocalPanel();
        await clipboard.capture(remote, remote.files!, native, cut: true);
      });
      Future<void>? pendingPaste;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () {
                    pendingPaste = pasteFilesFromClipboard(
                      context,
                      ref,
                      PanelSide.local,
                    );
                  },
                  child: const Text('Paste here'),
                ),
              ),
            ),
          ),
        ),
      );
      // Paste starts the move directly. Once the source has gone, the
      // settled transfer's cleanup checks the cut sources; hold that check
      // while a newer copy replaces the clipboard.
      final checking = Completer<void>();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      onCloudTransfer = () => auth.client.fileExists = false;
      addTearDown(() => onCloudTransfer = null);
      auth.client.beforeList = () async {
        if (auth.client.fileExists) return;
        if (!checking.isCompleted) checking.complete();
        await release.future;
      };
      // The paste chain mixes fake-async continuations with real file IO:
      // alternate frames and short real waits until the check is held.
      Future<void> drive(bool Function() done) async {
        for (var i = 0; i < 400 && !done(); i++) {
          await tester.pump(const Duration(milliseconds: 10));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
        }
      }

      await tester.tap(find.text('Paste here'));
      // Both panes refresh concurrently. Keep the remote listing held, but
      // wait until the local rows can authorize a new clipboard selection.
      await drive(
        () =>
            checking.isCompleted &&
            !local.isLoading &&
            local.hasVerifiedDirectoryListing,
      );
      expect(checking.isCompleted, isTrue);
      expect(local.hasVerifiedDirectoryListing, isTrue);
      expect(find.byType(FileOperationDialog), findsNothing);
      await tester.runAsync(
        () => clipboard.capture(
          local,
          local.files!.where((file) => file.name != '..').toList(),
          native,
          cut: false,
        ),
      );
      final latest = clipboard.selection!;
      final callsBeforeRelease = auth.client.listCalls;
      release.complete();
      // The held listing resumes; let the settled transfer's cleanup finish.
      await drive(() => auth.client.listCalls > callsBeforeRelease);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 10));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
      await pendingPaste;
      await tester.pumpAndSettle();
      expect(clipboard.selection, same(latest));
      expect(clipboard.selection!.cut, isFalse);
      expect(await clipboard.stillOwnsClipboard(native), isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      // The transfer's bandwidth meter stops after a quiet second.
      await tester.pump(const Duration(seconds: 2));
    } finally {
      debugDefaultTargetPlatformOverride = originalPlatform;
    }
  });
  test('mixed collections keep every captured source and reject a disconnected account', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final remote = container.read(panelProvider(PanelSide.remote));
    final local = await readyLocalPanel();
    await remote.refresh();
    final cloudFile = remote.files!.single;
    final localFile = local.files!.singleWhere((file) => file.name != '..');
    final cloudOrigin = remote.captureOperationOrigin([cloudFile]);
    final localOrigin = local.captureOperationOrigin([localFile]);
    remote.showSearchResults(
      [cloudFile, localFile],
      originForFile: (file) =>
          identical(file, cloudFile) ? cloudOrigin : localOrigin,
    );
    final clipboard = FileClipboardNotifier();
    await clipboard.capture(remote, remote.files!, native, cut: true);
    final captured = clipboard.selection!;
    expect(captured.groups.length, 2);
    expect(captured.native, isFalse);
    expect(nativeClipboard, isNull);
    expect(captured.isCurrent, isTrue);
    expect(await clipboard.stillOwnsClipboard(native), isTrue);
    expect(() => captured.groups.clear(), throwsUnsupportedError);
    expect(() => captured.groups.values.first.clear(), throwsUnsupportedError);
    await remote.navigateToPath('/other');
    expect(captured.files.map((file) => file.path).toSet(), {
      '/file.txt',
      '${directory.path}/local.txt',
    });
    auth.disconnect();
    expect(captured.isCurrent, isFalse);
    expect(localOrigin.isCurrent, isTrue);
  });
}
