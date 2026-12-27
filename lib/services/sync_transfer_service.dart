import 'dart:async';

import 'package:uuid/uuid.dart';

import '../models/file_item.dart';
import '../models/transfer_job.dart';
import 'file_operation_service.dart';
import 'sync_database.dart';
import 'transfer_journal.dart';
import 'transfer_recovery_service.dart';

/// Interrupt stalled provider reads and retain the original reason, even if
/// an account reconnects before the stream delivers its cancellation.
class SyncOperationControl extends FileOperationControl {
  SyncOperationControl(this._validate) {
    _timer = Timer.periodic(const Duration(milliseconds: 50), (timer) {
      try {
        check();
      } catch (_) {
        // check() already cancelled the stream. Report the error to the
        // operation that owns it, never to the timer's zone.
        timer.cancel();
      }
    });
  }

  final void Function() _validate;
  late final Timer _timer;
  Object? _stoppedBy;

  void check() {
    if (_stoppedBy != null) throw _stoppedBy!;
    try {
      _validate();
    } catch (error) {
      _stoppedBy = error;
      cancel();
      rethrow;
    }
  }

  @override
  Future<void> checkpoint() async {
    check();
    await super.checkpoint();
    check();
  }

  void dispose() => _timer.cancel();
}

/// A sync copy uses the same bounded, staged backend writes as F5/F6, while
/// retaining the contents reviewed by the sync plan until the commit boundary.
class SyncTransferService {
  const SyncTransferService(this.db, {this.journal});
  final SyncDatabase db;
  final TransferJournal? journal;

  Future<FileItem> copy({
    required SyncPair pair,
    required FileOperationBackend source,
    required FileItem file,
    required FileOperationBackend destination,
    required String destinationPath,
    required FileItem? expectedDestination,
    required FileOperationControl control,
    required void Function() check,
    OfflineQueueEntry? queuedOperation,
    String? expectedSourceHash,
    String? expectedDestinationHash,
  }) async {
    Future<void> checkSavedWork() => queuedOperation == null
        ? db.assertPairUnchanged(pair)
        : db.assertOfflinePending(pair, queuedOperation);

    check();
    await _validateVersion(source, file.path!, file);
    await _validateVersion(destination, destinationPath, expectedDestination);
    final sourceHash = await transferDigest(source, file, control);
    if (expectedSourceHash != null && sourceHash != expectedSourceHash) {
      throw StateError(
        'The reviewed sync source contents changed. Compare again.',
      );
    }
    final destinationHash = expectedDestination == null
        ? null
        : expectedDestinationHash ??
              await transferDigest(destination, expectedDestination, control);
    Future<void> validateDestination() async {
      check();
      await _validateVersion(destination, destinationPath, expectedDestination);
      if (expectedDestination != null &&
          await transferDigest(destination, expectedDestination, control) !=
              destinationHash) {
        throw StateError(
          'The reviewed sync destination contents changed. Compare again.',
        );
      }
    }

    await validateDestination();
    final plan = await const FileOperationService().prepare(
      files: [file],
      source: source,
      destination: destination,
      targetDirectory: destination.paths.dirname(destinationPath),
      options: FileOperationOptions(
        destinationName: destination.paths.basename(destinationPath),
        recursive: false,
        fileConflict: expectedDestination == null
            ? FileConflictPolicy.ask
            : FileConflictPolicy.replace,
        verifyContents: true,
        preferNative: false,
        copyMethod: FileCopyMethod.stream,
      ),
      control: control,
    );
    if (!plan.canExecute || plan.entries.length != 1) {
      throw StateError(
        plan.errors.isEmpty
            ? 'The sync copy cannot be prepared.'
            : plan.errors.join('\n'),
      );
    }
    final entry = plan.entries.single;
    entry.recovery = {
      'sourceSha256': sourceHash,
      if (destinationHash != null) 'backupSha256': destinationHash,
    };
    final id = const Uuid().v4();
    await checkSavedWork();
    check();
    if (journal != null) {
      await journal!.create(id, plan);
      await journal!.setStatus(id, TransferJobStatus.running);
    }
    var originalBackedUp = false;
    try {
      await const FileOperationService().execute(
        plan,
        control: control,
        checkpoint: (item, phase) async {
          item.recovery = {
            ...?item.recovery,
            'phase': phase,
            if (const ['writing', 'backingUp', 'committing'].contains(phase))
              'lastMutationPhase': phase,
          };
          // Record completion/recovery evidence even after cancellation. A
          // backend must remain free to restore its verified original backup.
          if (const [
            'committed',
            'restoringBackup',
            'restoreCopied',
          ].contains(phase)) {
            await journal?.checkpoint(id, 0, item, phase);
            return;
          }
          if (phase == 'backedUp') originalBackedUp = true;
          if (!const ['failed', 'cancelled', 'complete'].contains(phase)) {
            await control.checkpoint();
            check();
          }
          if (const [
            'writing',
            'staged',
            'backingUp',
            'committing',
          ].contains(phase)) {
            await _validateVersion(source, file.path!, file);
            final copiedHash = item.recovery?['contentSha256'];
            if (copiedHash != null && copiedHash != sourceHash) {
              throw StateError(
                'The sync source changed while copying. The destination was not replaced.',
              );
            }
            if (!originalBackedUp) await validateDestination();
          }
          if (phase == 'verified') {
            final written = await destination.stat(destinationPath);
            if (written == null) {
              throw StateError('The completed sync copy is missing.');
            }
            item.recovery = {
              ...?item.recovery,
              'destinationSnapshot': transferFileJson(written),
              'dataVerified': true,
            };
          }
          await journal?.checkpoint(id, 0, item, phase);
          // A staged upload, digest or journal flush may outlive the reviewed
          // settings. Recheck before any forward change to a public path.
          if (const [
            'creatingParent',
            'writing',
            'uploading',
            'backingUp',
            'backupCopied',
            'committing',
          ].contains(phase)) {
            await checkSavedWork();
            check();
          }
        },
      );
      await journal?.saveEntries(id, plan.entries);
      if (!entry.completed) {
        if (control.isCancelled ||
            entry.outcome == FileOperationOutcome.cancelled) {
          throw const FileOperationCancelled();
        }
        if (entry.errorCause != null) throw entry.errorCause!;
        throw StateError(entry.message ?? 'The sync copy did not complete.');
      }
      final written = await destination.stat(destinationPath);
      if (written == null || written.isFolder) {
        throw StateError('The completed sync copy is unavailable.');
      }
      await journal?.setStatus(id, TransferJobStatus.completed);
      return written;
    } catch (error) {
      await journal?.setStatus(
        id,
        control.isCancelled || error is FileOperationCancelled
            ? TransferJobStatus.cancelled
            : TransferJobStatus.failed,
        message: error.toString(),
      );
      rethrow;
    }
  }

  Future<void> _validateVersion(
    FileOperationBackend backend,
    String path,
    FileItem? expected,
  ) async {
    final actual = await backend.stat(path);
    if (!backend.isCurrent ||
        (expected == null
            ? actual != null
            : actual == null || !sameTransferVersion(expected, actual))) {
      throw StateError('A reviewed sync file changed: $path. Compare again.');
    }
  }
}
