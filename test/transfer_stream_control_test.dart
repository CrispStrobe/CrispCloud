import 'dart:async';
import 'dart:io';

import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/models/operation_progress.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_storage/crisp_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:crisp_cloud/services/file_operation_backend.dart';
import 'package:crisp_cloud/services/file_operation_service.dart';

import 'support/workflow_fake_client.dart';

class Files implements LocalFileService {
  @override
  late String currentPath;
  @override
  Future<bool> ensureAccess(String path) async => true;
  Files(String path) {
    currentPath = path;
  }
  @override
  String? get grantedBasePath => currentPath;
  @override
  Future<String> getSafeFallbackDirectory() async => currentPath;
  @override
  Future<bool> hasAccessToPath(String path) async => true;
  @override
  Future<void> refresh() async {}
  @override
  Future<String> getInitialPath() async => currentPath;
  @override
  Future<List<FileSystemEntity>?> listDirectory(String path) async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class Client extends WorkflowFakeClient {
  int produced = 0;
  bool fail = false;
  int? failAfter;
  final closed = Completer<void>();
  @override
  Future<Map<String, dynamic>> listPath(String path) async {
    final listing = await super.listPath(path);
    for (final file in listing['files']) {
      file['etag'] = 'fixture-v1';
    }
    return listing;
  }

  @override
  Stream<List<int>> downloadStream(
    String path, {
    Function(int, int)? onProgress,
  }) async* {
    if (fail && path.endsWith('bad.mp3')) {
      throw const RemoteException('Access denied');
    }
    try {
      for (var i = 0; i < 10; i++) {
        if (produced == failAfter) throw const RemoteException('Interrupted');
        produced++;
        yield List.filled(32768, i);
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    } finally {
      if (!closed.isCompleted) closed.complete();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late ProviderContainer container;
  late Client client;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('crisp_transfer_');
    client = Client();
    container = ProviderContainer();
  });

  Future<FileOperationPlan> planFor(
    List<FileItem> files, {
    bool upload = false,
  }) {
    final local = LocalOperationBackend(
      Files(root.path),
      isCurrent: () => true,
    );
    final cloud = CloudOperationBackend(client, isCurrent: () => true);
    return const FileOperationService().prepare(
      files: files,
      source: upload ? local : cloud,
      destination: upload ? cloud : local,
      targetDirectory: upload ? '/' : root.path,
      options: const FileOperationOptions(
        stopOnError: false,
        fileConflict: FileConflictPolicy.replace,
      ),
    );
  }

  Future<void> copy(List<FileItem> files, {bool upload = false}) async {
    final plan = await planFor(files, upload: upload);
    expect(plan.canExecute, isTrue, reason: plan.errors.join(', '));
    await container
        .read(transferProvider)
        .runFileOperation(plan, control: FileOperationControl());
  }

  tearDown(() async {
    container.dispose();
    await root.delete(recursive: true);
  });
  Future<void> until(bool Function() ready) async {
    final limit = DateTime.now().add(const Duration(seconds: 5));
    while (!ready()) {
      if (DateTime.now().isAfter(limit)) throw StateError('Transfer timed out');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  FileItem file(String name) {
    client.put('/$name', List.filled(327680, 0));
    return FileItem(name: name, path: '/$name', isFolder: false, size: 327680);
  }

  test(
    'pause applies backpressure to the download and resume completes it',
    () async {
      final transfers = container.read(transferProvider);
      var paused = false;
      transfers.addListener(() {
        if (transfers.operations.isNotEmpty &&
            transfers.operations.single.currentBytes > 0 &&
            !paused) {
          paused = true;
          transfers.pauseOperation(transfers.operations.single.id);
        }
      });
      final transfer = copy([file('book.mp3')]);
      await until(() => paused);
      final op = transfers.operations.single;
      final before = op.currentBytes;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(op.currentBytes, before);
      expect(client.produced, lessThanOrEqualTo(2));
      transfers.resumeOperation(op.id);
      await transfer;
      expect(op.status, OperationStatus.completed);
      expect(await File('${root.path}/book.mp3').length(), 327680);
    },
  );
  test('cancel stops the stream before remaining chunks are written', () async {
    final transfers = container.read(transferProvider);
    var cancelled = false;
    transfers.addListener(() {
      if (transfers.operations.isNotEmpty &&
          transfers.operations.single.currentBytes > 0 &&
          !cancelled) {
        cancelled = true;
        transfers.cancelOperation(transfers.operations.single.id);
      }
    });
    await copy([file('book.mp3')]);
    await client.closed.future.timeout(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(transfers.operations.single.isCancelled, isTrue);
    expect(client.produced, lessThan(10));
    expect(await File('${root.path}/book.mp3').exists(), isFalse);
  });
  test('one failed file finishes a mixed batch with a visible error', () async {
    client.fail = true;
    final transfers = container.read(transferProvider);
    await copy([file('good.mp3'), file('bad.mp3')]);
    await until(() => transfers.operations.single.isComplete);
    final op = transfers.operations.single;
    expect(op.status, OperationStatus.failed);
    expect(op.errorMessage, '1 of 2 files failed');
    expect(op.files!.where((f) => f.error != null), hasLength(1));
  });
  test('an upload with a missing path blocks admission and reports the invalid row', () async {
    final missing = FileItem(name: 'missing.txt', isFolder: false);
    final good = File('${root.path}/good.txt')..writeAsStringSync('hello');
    for (final files in [
      [missing],
      [FileItem(name: 'good.txt', path: good.path, isFolder: false), missing],
    ]) {
      final plan = await planFor(files, upload: true);
      expect(plan.canExecute, isFalse);
      expect(
        plan.errors.join(' '),
        contains('No absolute source path for missing.txt'),
      );
      await expectLater(
        container
            .read(transferProvider)
            .runFileOperation(plan, control: FileOperationControl()),
        throwsStateError,
      );
    }
    expect(client.writes, isEmpty);
    expect(container.read(transferProvider).operations, isEmpty);
  });

  test('simultaneous upload batches have independent job membership', () async {
    final a = File('${root.path}/a.txt');
    final b = File('${root.path}/b.txt');
    await a.writeAsString('a');
    await b.writeAsString('b');
    final transfers = container.read(transferProvider);
    await Future.wait([
      copy([
        FileItem(name: 'a.txt', path: a.path, isFolder: false, size: 1),
      ], upload: true),
      copy([
        FileItem(name: 'b.txt', path: b.path, isFolder: false, size: 1),
      ], upload: true),
    ]);
    expect(transfers.operations, hasLength(2));
    expect(
      transfers.operations.map((operation) => operation.id).toSet(),
      hasLength(2),
    );
    await until(
      () => transfers.operations.every((operation) => operation.isComplete),
    );
    expect(client.files.keys, unorderedEquals(['/a.txt', '/b.txt']));
    expect(
      transfers.operations.every(
        (operation) => operation.status == OperationStatus.completed,
      ),
      isTrue,
    );
  });
  test('failed download preserves existing destination', () async {
    final prior = File('${root.path}/bad.mp3');
    await prior.writeAsString('previous contents');
    client.fail = true;
    final transfers = container.read(transferProvider);
    await copy([file('bad.mp3')]);
    await until(() => transfers.operations.single.isComplete);
    expect(transfers.operations.single.status, OperationStatus.failed);
    expect(await prior.readAsString(), 'previous contents');
  });

  test(
    'a mid-stream failure discards staging and preserves the original',
    () async {
      final prior = File('${root.path}/book.mp3');
      await prior.writeAsString('keep me');
      client.failAfter = 4;
      await copy([file('book.mp3')]);
      final op = container.read(transferProvider).operations.single;
      expect(client.produced, 4);
      expect(op.status, OperationStatus.failed);
      expect(await prior.readAsString(), 'keep me');
      expect(await root.list().map((entry) => entry.path).toList(), [
        prior.path,
      ]);
    },
  );
}
