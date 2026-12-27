import 'dart:async';

import 'package:crisp_cloud/models/operation_progress.dart';
import 'package:crisp_cloud/models/transfer_job.dart';
import 'package:crisp_cloud/providers/transfer_provider.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/file_operation_backend.dart';
import 'package:crisp_cloud/services/file_operation_service.dart';
import 'package:crisp_cloud/services/storage_identity.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/workflow_fake_client.dart';

class _Client extends WorkflowFakeClient with CloudTransferOperations {
  _Client(this.userId);

  @override
  String userId;
  int uploadAttempts = 0;
  bool copied = false;
  bool moved = false;
  Stream<List<int>>? download;

  @override
  StorageTransferCapabilities get transferCapabilities =>
      const StorageTransferCapabilities(
        readRanges: true,
        nativeCopy: true,
        noReplaceCopy: true,
        nativeMove: true,
        atomicMove: true,
        noReplaceMove: true,
      );

  @override
  Stream<List<int>> downloadStream(
    String path, {
    Function(int, int)? onProgress,
  }) => download ?? super.downloadStream(path, onProgress: onProgress);

  @override
  Stream<List<int>> readTransferRange(
    String path,
    int offset, {
    int? length,
    String? expectedVersion,
  }) async* {
    yield files[path]!.sublist(offset, offset + 1);
    userId = 'replacement';
    yield [99];
  }

  @override
  Future<CloudTransferResult> copyToExact(
    String sourcePath,
    String destinationPath, {
    bool replace = false,
    String? expectedSourceVersion,
    String? expectedDestinationVersion,
    TransferCheckpoint? checkpoint,
    void Function(int, int)? onProgress,
  }) async {
    await checkpoint?.call();
    copied = true;
    return CloudTransferResult(path: destinationPath);
  }

  @override
  Future<CloudTransferResult> moveToExact(
    String sourcePath,
    String destinationPath, {
    bool replace = false,
    String? expectedSourceVersion,
    String? expectedDestinationVersion,
    TransferCheckpoint? checkpoint,
  }) async {
    userId = 'replacement';
    await checkpoint?.call();
    moved = true;
    return CloudTransferResult(path: destinationPath);
  }

  @override
  Future<void> uploadStream(
    Stream<List<int>> dataStream,
    int length,
    String fileName,
    String targetPath, {
    Function(int, int)? onProgress,
  }) {
    uploadAttempts++;
    return super.uploadStream(dataStream, length, fileName, targetPath);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Client client;
  late CloudOperationBackend backend;
  setUp(() {
    client = _Client('original')..put('/file.txt', [1, 2, 3]);
    backend = CloudOperationBackend(client, isCurrent: () => true);
  });

  test(
    'recovery retains the reviewed account when a client signs in again',
    () async {
      final original = storageReferenceForClient(client);
      final listing = backend.list('/');
      client.userId = 'replacement';
      await expectLater(listing, throwsStateError);
      expect(backend.isCurrent, isFalse);
      expect(backend.storageReference, original);
      expect(backend.persistentStorageId, original.id);
      final next = CloudOperationBackend(client, isCurrent: () => true);
      expect(next.isCurrent, isTrue);
      expect(next.storageReference, isNot(original));
    },
  );

  test(
    'an empty upload cannot start after an account switch at a checkpoint',
    () async {
      await expectLater(
        backend.writePreparedFile(
          '/empty.txt',
          const Stream<List<int>>.empty(),
          0,
          replace: false,
          checkpoint: (state) async {
            if (state['phase'] == 'uploading') client.userId = 'replacement';
          },
        ),
        throwsStateError,
      );
      expect(client.uploadAttempts, 0);
      expect(client.writes, isEmpty);
    },
  );

  test(
    'cancelling a download closes a provider still waiting for data',
    () async {
      final attached = Completer<void>();
      final pending = StreamController<List<int>>(onListen: attached.complete);
      addTearDown(pending.close);
      client.download = pending.stream;
      final file = (await backend.list('/')).single;
      final subscription = backend.readFile(file).listen((_) {});
      await attached.future;
      await subscription.cancel().timeout(const Duration(seconds: 1));
      expect(pending.hasListener, isFalse);
    },
  );

  test('an empty download checks the account at completion', () async {
    final pending = StreamController<List<int>>();
    client.download = pending.stream;
    final file = (await backend.list('/')).single;
    pending.onListen = () {
      client.userId = 'replacement';
      unawaited(pending.close());
    };
    await expectLater(backend.readFile(file).toList(), throwsStateError);
  });

  test('a resumed download rejects bytes from a replacement account', () async {
    final file = (await backend.list('/')).single;
    await expectLater(
      backend.readRange(file, 1),
      emitsInOrder([
        [2],
        emitsError(isA<StateError>()),
        emitsDone,
      ]),
    );
  });

  test(
    'native copies stop if the account changes during a checkpoint',
    () async {
      final file = (await backend.list('/')).single;
      await expectLater(
        backend.copyNative(
          file,
          '/copy.txt',
          replace: false,
          checkpoint: () async {
            client.userId = 'replacement';
          },
        ),
        throwsStateError,
      );
      expect(client.copied, isFalse);
    },
  );

  test('native moves check the account after provider preparation', () async {
    final file = (await backend.list('/')).single;
    await expectLater(
      backend.moveNoReplace(file, '/moved.txt'),
      throwsStateError,
    );
    expect(client.moved, isFalse);
  });

  group('queue admission', () {
    late TransferNotifier queue;
    late _Client target;
    late FileOperationPlan plan;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      queue = container.read(transferProvider);
      await queue.ready;
      target = _Client('target');
      plan = await const FileOperationService().prepare(
        files: await backend.list('/'),
        source: backend,
        destination: CloudOperationBackend(target, isCurrent: () => true),
        targetDirectory: '/',
      );
      expect(plan.canExecute, isTrue);
    });

    test('a stale plan cannot create a job for the new account', () async {
      client.userId = 'replacement';
      await expectLater(
        queue.runFileOperation(plan, control: FileOperationControl()),
        throwsStateError,
      );
      expect(queue.savedJobs, isEmpty);
      expect(queue.operations, isEmpty);
      expect(client.downloads, isEmpty);
    });

    test(
      'a paused job keeps its original destination and fails before I/O',
      () async {
        final original = storageReferenceForClient(target);
        await queue.setQueuePaused(true);
        final admitted = Completer<void>();
        final run = queue.runFileOperation(
          plan,
          control: FileOperationControl(),
          onAdmitted: (_) => admitted.complete(),
        );
        await admitted.future.timeout(const Duration(seconds: 5));
        target.userId = 'replacement';
        await queue.setQueuePaused(false);
        await run;
        expect(queue.operations.single.status, OperationStatus.failed);
        expect(queue.savedJobs.single.status, TransferJobStatus.failed);
        expect(queue.savedJobs.single.destination, original);
        expect(client.downloads, isEmpty);
        expect(target.uploadAttempts, 0);
      },
    );
  });
}
