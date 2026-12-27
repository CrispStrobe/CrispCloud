import 'dart:async';
import 'dart:typed_data';

import 'package:crisp_cloud/models/operation_progress.dart';
import 'package:crisp_cloud/providers/multi_cloud_provider.dart';
import 'package:crisp_cloud/providers/transfer_provider.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/workflow_fake_client.dart';

class _Client extends WorkflowFakeClient {
  _Client(this.userId);
  @override
  String userId;
  Completer<void>? gate;
  final reading = Completer<void>();

  @override
  Future<Uint8List> downloadFileBytes(
    String remotePath, {
    Function(int, int)? onProgress,
  }) async {
    if (!reading.isCompleted) reading.complete();
    await gate?.future;
    if (remotePath.endsWith('bad.txt')) throw Exception('fixture failure');
    return super.downloadFileBytes(remotePath);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderContainer container;
  late MultiCloudNotifier notifier;
  late TransferNotifier queue;
  late _Client source, target;
  void register(_Client client) => notifier.addConnection(
    id: client.userId,
    label: client.userId,
    provider: CloudProvider.sftp,
    client: client,
  );
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    container = ProviderContainer();
    addTearDown(container.dispose);
    notifier = container.read(multiCloudProvider);
    queue = container.read(transferProvider);
    await queue.ready;
    register(source = _Client('from'));
    register(target = _Client('to'));
  });
  Future<void> start({void Function()? onEmpty}) =>
      notifier.transferBetweenClouds(
        source: notifier.getConnection('from')!,
        sourcePath: '/',
        target: notifier.getConnection('to')!,
        targetPath: '/',
        onEmpty: onEmpty,
      );
  test(
    'mixed cross-cloud batch keeps the successful file and failure details',
    () async {
      source.put('/good.txt', [1, 2, 3]);
      source.put('/bad.txt', [4]);
      await start();
      final result = notifier.activeTransfer!;
      expect(result.status, OperationStatus.failed);
      expect(result.errorMessage, '1 of 2 files failed');
      expect(result.errorCode, TransferErrorCode.someFilesFailed);
      expect(result.files!.first.isComplete, isTrue);
      expect(result.files!.last.error, contains('fixture failure'));
      expect(result.files!.last.errorCause, isA<Exception>());
      expect(target.files.keys, ['/good.txt']);
      expect(target.files['/good.txt'], [1, 2, 3]);
    },
  );

  test(
    'successful cross-cloud batch uses the shared paused queue and journal',
    () async {
      await queue.setQueuePaused(true);
      source.put('/good.txt', [1, 2, 3]);
      final admitted = Completer<void>();
      notifier.addListener(() {
        if (notifier.activeTransfer != null && !admitted.isCompleted) {
          admitted.complete();
        }
      });
      final transfer = start();
      await admitted.future.timeout(const Duration(seconds: 5));
      expect(target.writes, isEmpty);
      expect(queue.operations.single, same(notifier.activeTransfer));
      expect(queue.savedJobs.single.ready, isTrue);
      await queue.setQueuePaused(false);
      await transfer;
      expect(notifier.activeTransfer!.status, OperationStatus.completed);
      expect(notifier.activeTransfer!.errorMessage, isNull);
      expect(target.files.keys, ['/good.txt']);
      expect(queue.savedJobs.single.isFinished, isTrue);
    },
  );

  test('notifier stays busy until queued transfers settle and notifies once on completion', () async {
    source.put('/good.txt', [1, 2, 3]);
    source.gate = Completer<void>();
    var completedNotifications = 0;
    notifier.addListener(() {
      if (!notifier.isTransferring && notifier.activeTransfer != null) {
        completedNotifications++;
      }
    });
    final transfer = start();
    await source.reading.future.timeout(const Duration(seconds: 5));
    expect(notifier.isTransferring, isTrue);
    expect(notifier.activeTransfer!.status, OperationStatus.inProgress);
    source.gate!.complete();
    await transfer;
    expect(notifier.isTransferring, isFalse);
    expect(notifier.activeTransfer!.status, OperationStatus.completed);
    expect(completedNotifications, 1);
  });

  test(
    'empty transfer reports no files and cancellation retains destination',
    () async {
      var empty = false;
      await start(onEmpty: () => empty = true);
      expect(empty, isTrue);
      expect(queue.operations, isEmpty);
      expect(notifier.isTransferring, isFalse);
      source.put('/good.txt', [1, 2, 3]);
      source.gate = Completer<void>();
      final transfer = start();
      await source.reading.future.timeout(const Duration(seconds: 5));
      queue.cancelOperation(notifier.activeTransfer!.id);
      expect(notifier.isTransferring, isTrue);
      source.gate!.complete();
      await transfer;
      expect(notifier.isTransferring, isFalse);
      expect(notifier.activeTransfer!.errorCode, TransferErrorCode.cancelled);
      expect(target.files, isEmpty);
    },
  );

  test('folders copy recursively and cannot become regular files', () async {
    source.put('/photos/trip/a.jpg', [7, 8, 9]);
    source.directories.add('/empty');
    await start();
    expect(notifier.activeTransfer!.status, OperationStatus.completed);
    expect(
      target.directories,
      containsAll(['/empty', '/photos', '/photos/trip']),
    );
    expect(target.files.keys, ['/photos/trip/a.jpg']);
    expect(target.files['/photos/trip/a.jpg'], [7, 8, 9]);
    expect(source.downloads, isNot(contains('/photos')));
  });

  test('a listener cannot redirect a transfer when it starts', () async {
    source.put('/good.txt', [1, 2, 3]);
    notifier.addListener(() {
      if (notifier.isTransferring) target.userId = 'replacement';
    });
    Object? failure;
    await notifier.transferBetweenClouds(
      source: notifier.getConnection('from')!,
      sourcePath: '/',
      target: notifier.getConnection('to')!,
      targetPath: '/',
      onFailure: (error) => failure = error,
    );
    expect(failure, isA<StateError>());
    expect(queue.savedJobs, isEmpty);
    expect(source.downloads, isEmpty);
    expect(target.writes, isEmpty);
    expect(notifier.isTransferring, isFalse);
  });

  test('a connection replaced during a copy cannot receive bytes', () async {
    source.put('/good.txt', [1, 2, 3]);
    source.gate = Completer<void>();
    final transfer = start();
    await source.reading.future.timeout(const Duration(seconds: 5));
    final replacement = _Client('to');
    register(replacement);
    source.gate!.complete();
    await transfer;
    expect(notifier.activeTransfer!.status, OperationStatus.failed);
    expect(target.writes, isEmpty);
    expect(replacement.writes, isEmpty);
  });
}
