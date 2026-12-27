/// Append-only, flushed storage. The journal writes intent before mutations.
abstract class TransferJournalStorage {
  Future<List<String>> readLines();

  /// True only when the last read ended in a native record without a newline.
  /// Transactional stores always return complete records.
  bool get hasUnterminatedTail;
  Future<void> append(String line);
  Future<void> rewrite(List<String> lines);
}

class MemoryTransferJournalStorage implements TransferJournalStorage {
  final List<String> lines = [];
  @override
  bool get hasUnterminatedTail => false;
  @override
  Future<List<String>> readLines() async => List.of(lines);
  @override
  Future<void> append(String line) async => lines.add(line);
  @override
  Future<void> rewrite(List<String> values) async {
    lines
      ..clear()
      ..addAll(values);
  }
}
