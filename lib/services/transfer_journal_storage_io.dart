import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'transfer_journal_storage.dart';

TransferJournalStorage createTransferJournalStorage() =>
    Platform.environment.containsKey('FLUTTER_TEST')
    ? MemoryTransferJournalStorage()
    : NativeTransferJournalStorage();

/// Appends are flushed individually; complete log rewrites are installed only
/// after their replacement is durable. A previous log remains recoverable.
class NativeTransferJournalStorage implements TransferJournalStorage {
  NativeTransferJournalStorage({Future<File> Function()? file})
    : _file = file ?? _defaultFile;
  final Future<File> Function() _file;
  bool _unterminated = false;
  @override
  bool get hasUnterminatedTail => _unterminated;
  static Future<File> _defaultFile() async => File(
    p.join(
      (await getApplicationSupportDirectory()).path,
      'transfer_jobs',
      'journal.jsonl',
    ),
  );

  Future<bool> _regularFileExists(File file) async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return false;
    if (type != FileSystemEntityType.file) {
      throw FileSystemException('Expected a regular journal file', file.path);
    }
    return true;
  }

  // Keep the old file in place until the entire replacement is flushed.
  // A crash during backup recovery must never expose a partial primary log.
  Future<void> _install(
    File destination,
    Future<void> Function(RandomAccessFile) write,
  ) async {
    final staging = await destination.parent.createTemp('.journal-');
    try {
      final pending = File(p.join(staging.path, 'pending'));
      final handle = await pending.open(mode: FileMode.write);
      try {
        await write(handle);
        await handle.flush();
      } finally {
        await handle.close();
      }
      await pending.rename(destination.path);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  Future<void> _copy(File source, File destination) =>
      _install(destination, (handle) async {
        await for (final bytes in source.openRead()) {
          await handle.writeFrom(bytes);
        }
      });

  Future<File> _recoverFile() async {
    final file = await _file();
    final previous = File('${file.path}.previous');
    if (!await _regularFileExists(file) && await _regularFileExists(previous)) {
      await _copy(previous, file);
    }
    return file;
  }

  @override
  Future<List<String>> readLines() async {
    final file = await _recoverFile();
    _unterminated = false;
    if (!await file.exists()) return [];
    return file
        .openRead()
        .map((bytes) {
          if (bytes.isNotEmpty) {
            _unterminated = bytes.last != 10 && bytes.last != 13;
          }
          return bytes;
        })
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .toList();
  }

  @override
  Future<void> append(String line) async {
    final file = await _recoverFile();
    await file.parent.create(recursive: true);
    final handle = await file.open(mode: FileMode.append);
    try {
      final length = await handle.length();
      if (length > 0) {
        await handle.setPosition(length - 1);
        final lastByte = await handle.readByte();
        // A complete checksummed record can survive a crash without its last
        // newline. Preserve that accepted record instead of joining the next
        // event to it and turning both into a corrupt tail on the next load.
        if (lastByte != 10) await handle.writeByte(10);
      }
      await handle.writeString('$line\n');
      await handle.flush();
    } finally {
      await handle.close();
    }
  }

  @override
  Future<void> rewrite(List<String> lines) async {
    final file = await _recoverFile();
    await file.parent.create(recursive: true);
    if (await file.exists()) {
      final previous = File('${file.path}.previous');
      await _regularFileExists(previous);
      await _copy(file, previous);
    }
    await _install(file, (handle) async {
      for (final line in lines) {
        await handle.writeString('$line\n');
      }
    });
  }
}
