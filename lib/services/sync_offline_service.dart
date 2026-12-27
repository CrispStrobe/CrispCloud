import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../models/file_item.dart';
import 'cloud_storage_interface.dart';
import 'file_operation_backend.dart';
import 'file_operation_service.dart';
import 'local_file_service.dart';
import 'sync_database.dart';
import 'sync_engine.dart';
import 'sync_source_binding.dart';
import 'sync_transfer_service.dart';
import 'transfer_journal.dart';
import 'transfer_recovery_service.dart';

/// Offline work retains the exact account/device binding chosen at enqueue.
/// Replay uses captured backends and the same verified stages as reviewed sync.
class SyncOfflineService {
  SyncOfflineService(this.db, {TransferJournal? journal})
    : _transfers = SyncTransferService(db, journal: journal);
  final SyncDatabase db;
  final SyncTransferService _transfers;

  Future<void> enqueue({
    required int pairId,
    required String operation,
    required String path,
    String? targetPath,
  }) async {
    final pair = await db.getPair(pairId);
    SyncSourceBinding.requireLocal(pair);
    _validate(operation, path, targetPath);
    await db.writeForPair(
      pair,
      () => db.enqueueOffline(
        OfflineQueueCompanion.insert(
          pairId: pairId,
          operation: operation,
          path: path,
          targetPath: Value(targetPath),
          sourceBinding: Value(pair.sourceBinding),
        ),
      ),
    );
  }

  /// Replay a snapshot in order. A failed operation protects its paths from
  /// dependent changes, including a delete following an unsuccessful download.
  Future<SyncResult> replayPair(
    SyncPair pair,
    CloudStorageClient client, {
    bool Function()? isCurrent,
  }) async {
    final pending = await db.getPendingOfflineOps(pair.id);
    final blocked = _BlockedPaths();
    var result = const SyncResult(isOfflineReplay: true);
    for (final op in pending) {
      if (isCurrent != null && !isCurrent()) {
        return result + const SyncResult(cancelled: true);
      }
      final paths = [
        op.path,
        if (op.targetPath != null)
          op.operation == 'rename'
              ? p.posix.join(p.posix.dirname(op.path), op.targetPath!)
              : op.targetPath!,
      ];
      try {
        if (paths.any(blocked.contains)) {
          throw StateError('An earlier queued operation on this path failed.');
        }
        result += await execute(op, pair, client, isCurrent: isCurrent);
      } catch (error) {
        // A superseded binding has its own queue. Keep its review warning
        // without blocking newly enqueued work for the current account.
        if (op.sourceBinding != null &&
            op.sourceBinding == pair.sourceBinding) {
          for (final path in paths) {
            blocked.add(path);
          }
          await db.recordOfflineFailure(pair, op, error);
        }
        result += SyncResult(
          errors: 1,
          errorMessages: ['${op.path}: $error'],
          failureDetails: [
            SyncFailureDetail(
              location: op.path,
              cause: error,
              provider: pair.provider,
            ),
          ],
        );
      }
    }
    return result;
  }

  Future<SyncResult> execute(
    OfflineQueueEntry op,
    SyncPair pair,
    CloudStorageClient client, {
    bool Function()? isCurrent,
  }) async {
    final binding = SyncSourceBinding.require(pair, client);
    if (op.pairId != pair.id || op.sourceBinding != pair.sourceBinding) {
      throw StateError(
        'This queued operation belongs to an earlier or unverified account binding. Review and enqueue it again.',
      );
    }
    _validate(op.operation, op.path, op.targetPath);
    await db.assertOfflinePending(pair, op);
    bool current() =>
        (isCurrent?.call() ?? true) && binding.matches(pair, client);
    void check() {
      if (!current()) {
        throw StateError('The offline operation account changed.');
      }
    }

    final local = LocalOperationBackend(LocalFileService(), isCurrent: current);
    final remote = CloudOperationBackend(client, isCurrent: current);
    final control = SyncOperationControl(check);
    try {
      final result = await _apply(op, pair, local, remote, control);
      await db.completeOffline(pair, op, control.check);
      return result;
    } on FileOperationCancelled {
      control.check();
      rethrow;
    } finally {
      control.dispose();
    }
  }

  Future<SyncResult> _apply(
    OfflineQueueEntry op,
    SyncPair pair,
    LocalOperationBackend local,
    CloudOperationBackend remote,
    SyncOperationControl control,
  ) async {
    final localPath = local.paths.joinAll([
      pair.localPath,
      ...op.path.split('/'),
    ]);
    final remotePath = remote.paths.join(pair.remotePath, op.path);
    final isUpload = op.operation == 'upload';
    if (isUpload || op.operation == 'download') {
      final source = isUpload ? local : remote;
      final destination = isUpload ? remote : local;
      final sourcePath = isUpload ? localPath : remotePath;
      final destinationPath = isUpload ? remotePath : localPath;
      final file = await _exactItem(source, sourcePath);
      if (file == null || file.isFolder || file.isSymlink == true) {
        throw StateError(
          'The queued source file is missing or unsupported: ${op.path}',
        );
      }
      final existing = await _exactItem(destination, destinationPath);
      String? destinationHash;
      if (existing != null &&
          !existing.isFolder &&
          existing.isSymlink != true &&
          existing.size == file.size) {
        // A copy can survive a crash between publication and the SQLite
        // acknowledgement. Accept only a verified match, regardless of age.
        final sourceHash = await transferDigest(source, file, control);
        destinationHash = await transferDigest(destination, existing, control);
        if (sourceHash == destinationHash) {
          final latest = await _exactItem(source, sourcePath);
          if (latest == null || !sameTransferVersion(file, latest)) {
            throw StateError('The queued source changed during verification.');
          }
          return const SyncResult(replayed: 1);
        }
      }
      _unchangedSinceQueued(existing, op);
      await _transfers.copy(
        pair: pair,
        queuedOperation: op,
        source: source,
        file: file,
        destination: destination,
        destinationPath: destinationPath,
        expectedDestination: existing,
        expectedDestinationHash: destinationHash,
        control: control,
        check: control.check,
      );
      return isUpload
          ? const SyncResult(uploaded: 1, replayed: 1)
          : const SyncResult(downloaded: 1, replayed: 1);
    }
    final file = await _exactItem(remote, remotePath);
    if (file == null) {
      if (op.operation == 'delete') return const SyncResult(replayed: 1);
      throw StateError('The queued source no longer exists: ${op.path}');
    }
    _unchangedSinceQueued(file, op);
    final beforeHash = file.isFolder
        ? null
        : await transferDigest(remote, file, control);
    final latest = await _exactItem(remote, remotePath);
    if (latest == null ||
        !sameTransferVersion(file, latest) ||
        (beforeHash != null &&
            await transferDigest(remote, latest, control) != beforeHash)) {
      throw StateError('The queued file changed during replay: ${op.path}');
    }
    if (op.operation == 'delete') {
      await db.assertOfflinePending(pair, op);
      control.check();
      if (file.isFolder) {
        await remote.deleteEmptyDirectory(remotePath);
      } else {
        await remote.deleteFile(latest);
      }
      return const SyncResult(deletedRemote: 1, replayed: 1);
    }
    final target = op.operation == 'rename'
        ? remote.paths.join(remote.paths.dirname(remotePath), op.targetPath!)
        : remote.paths.join(pair.remotePath, op.targetPath!);
    if (!remote.isWithin(pair.remotePath, target) ||
        remote.samePath(remotePath, target)) {
      throw StateError('The queued destination is invalid.');
    }
    if (await remote.stat(target) != null) {
      throw StateError(
        'The queued destination already exists: ${op.targetPath}',
      );
    }
    await db.assertOfflinePending(pair, op);
    control.check();
    if (!await remote.moveNoReplace(latest, target)) {
      throw UnsupportedError(
        'This provider cannot guarantee a no-replace move. Review the operation in the file manager.',
      );
    }
    return const SyncResult(replayed: 1);
  }

  Future<FileItem?> _exactItem(
    FileOperationBackend backend,
    String path,
  ) async {
    final item = await backend.stat(path);
    // Conservative collision lookup can also find a different case variant.
    // That is not evidence that the queued source or destination still exists.
    if (item != null && item.path != path) {
      throw StateError(
        'The queued path no longer matches an exact file: $path',
      );
    }
    return item;
  }

  void _unchangedSinceQueued(FileItem? file, OfflineQueueEntry op) {
    if (file == null) return;
    if (file.isSymlink == true ||
        file.updatedAt == null ||
        // SQLite records whole seconds. A tie cannot rule out a later edit.
        !file.updatedAt!.isBefore(op.createdAt)) {
      throw StateError(
        'Conflict: ${op.path} changed after this operation was queued, or its version cannot be verified. Compare the pair before retrying.',
      );
    }
  }

  void _validate(String operation, String path, String? targetPath) {
    if (!const [
      'upload',
      'download',
      'delete',
      'rename',
      'move',
    ].contains(operation)) {
      throw UnsupportedError('Unknown offline operation: $operation');
    }
    validateSyncRelativePath(path);
    if (operation == 'rename' || operation == 'move') {
      if (targetPath == null) {
        throw const FormatException('A destination is required.');
      }
      validateSyncRelativePath(targetPath);
      if (operation == 'rename' && targetPath.contains('/')) {
        throw const FormatException('A rename needs a filename, not a path.');
      }
    }
  }
}

/// Track exact paths and their ancestors separately so a failure in one
/// directory does not block unrelated siblings. Use conservative case folding
/// because either side of the pair may be case insensitive.
class _BlockedPaths {
  final _paths = <String>{};
  final _ancestors = <String>{};

  Iterable<String> _parents(String path) sync* {
    for (var i = path.indexOf('/'); i >= 0; i = path.indexOf('/', i + 1)) {
      yield path.substring(0, i);
    }
  }

  void add(String path) {
    final key = p.posix.normalize(path).toLowerCase();
    _paths.add(key);
    _ancestors.addAll(_parents(key));
  }

  bool contains(String path) {
    final key = p.posix.normalize(path).toLowerCase();
    return _paths.contains(key) ||
        _ancestors.contains(key) ||
        _parents(key).any(_paths.contains);
  }
}
