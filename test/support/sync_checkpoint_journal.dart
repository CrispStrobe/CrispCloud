import 'package:crisp_cloud/services/file_operation_service.dart';
import 'package:crisp_cloud/services/transfer_journal.dart';

/// Change the saved sync settings after persistence and before the backend
/// continues. The same timing is used with in-memory and native journals.
class SyncCheckpointJournal extends TransferJournal {
  SyncCheckpointJournal(super.storage);
  String? phase;
  Future<void> Function()? onCheckpoint;

  @override
  Future<void> checkpoint(
    String id,
    int index,
    FileOperationEntry entry,
    String phase,
  ) async {
    await super.checkpoint(id, index, entry, phase);
    if (phase != this.phase) return;
    final action = onCheckpoint;
    onCheckpoint = null;
    await action?.call();
  }
}
