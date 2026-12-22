import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' as win32;

import '../models/file_item.dart';
import '../models/storage_analysis.dart';
import 'native_system_io.dart';

typedef PanelMetadataBatch = ({
  List<FileItem?> rows,
  int nativeRows,
  int fallbackRows,
  int targetReads,
});

/// A directory-sized unit of work keeps synchronous metadata calls away from
/// the UI isolate. The caller holds its security scope until this completes.
/// Using a worker avoids a round trip through Dart's async I/O scheduler for
/// every type/stat check. No file contents or provider credentials are passed.
Future<StorageScanDirectory> readNativeStorageScanDirectory(String path) =>
    Isolate.run(() => _readDirectory(path));

/// One metadata worker for one scan. Only paths and metadata cross the isolate
/// boundary; the caller keeps platform access scopes on the originating isolate.
/// Closing drains submitted reads before stopping the worker, so an access scope
/// is never released while its filesystem operation is still running.
class NativeStorageScanWorker {
  NativeStorageScanWorker._() {
    _events.listen(_onEvent);
  }

  final ReceivePort _events = ReceivePort();
  final Completer<SendPort?> _ready = Completer<SendPort?>();
  final Completer<void> _exited = Completer<void>();
  final Map<int, Completer<Object>> _pending = {};
  Isolate? _isolate;
  SendPort? _commands;
  Object? _failure;
  StackTrace? _failureStack;
  int _nextRequest = 0;
  bool _closing = false;
  Future<void>? _closeFuture;

  static Future<NativeStorageScanWorker> start() async {
    final worker = NativeStorageScanWorker._();
    try {
      worker._isolate = await Isolate.spawn<SendPort>(
        _runStorageScanWorker,
        worker._events.sendPort,
        onError: worker._events.sendPort,
        onExit: worker._events.sendPort,
        errorsAreFatal: true,
        debugName: 'Storage metadata scan',
      );
      // A failed startup completes with null instead of an unhandled error
      // while Isolate.spawn itself is still being awaited.
      if (await worker._ready.future == null) {
        Error.throwWithStackTrace(
          worker._failure ?? StateError('The metadata worker could not start.'),
          worker._failureStack ?? StackTrace.current,
        );
      }
      return worker;
    } catch (_) {
      worker._isolate?.kill(priority: Isolate.immediate);
      worker._events.close();
      rethrow;
    }
  }

  Future<StorageScanDirectory> readDirectory(String path) => _read(path);

  Future<PanelMetadataBatch> readPanelMetadata(List<(String, String?)> rows) =>
      _read(rows);

  Future<T> _read<T>(Object input) async {
    if (_closing || _exited.isCompleted || _failure != null) {
      return Future.error(StateError('The metadata worker is closed.'));
    }
    final id = _nextRequest++;
    final result = Completer<Object>();
    _pending[id] = result;
    _commands!.send((id, input));
    return await result.future as T;
  }

  Future<void> close() => _closeFuture ??= _shutdown();

  Future<void> _shutdown() async {
    _closing = true;
    // Retain any caller's original read error while still finishing cleanup.
    await Future.wait(
      _pending.values.map(
        (pending) => pending.future.then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {},
        ),
      ),
    );
    if (_exited.isCompleted) return;
    _commands!.send(null);
    await _exited.future;
  }

  void _onEvent(dynamic message) {
    if (message is SendPort) {
      _commands = message;
      if (!_ready.isCompleted) _ready.complete(message);
    } else if (message case (
      final int id,
      final Object? result,
      final String? error,
      final String? stack,
    )) {
      final pending = _pending.remove(id);
      if (pending == null) return;
      if (result != null) {
        pending.complete(result);
      } else {
        pending.completeError(
          RemoteError(error ?? 'Could not read the directory.', stack ?? ''),
        );
      }
    } else if (message is List && message.length == 2) {
      _fail(
        RemoteError(message[0].toString(), message[1].toString()),
        StackTrace.fromString(message[1].toString()),
      );
    } else if (message == null) {
      if (!_closing || _pending.isNotEmpty || !_ready.isCompleted) {
        _fail(StateError('The metadata worker exited unexpectedly.'));
      }
      if (!_ready.isCompleted) _ready.complete(null);
      if (!_exited.isCompleted) _exited.complete();
      _events.close();
    }
  }

  void _fail(Object error, [StackTrace? stack]) {
    _failure ??= error;
    _failureStack ??= stack ?? StackTrace.current;
    if (!_ready.isCompleted) _ready.complete(null);
    for (final pending in _pending.values) {
      pending.completeError(_failure!, _failureStack);
    }
    _pending.clear();
  }
}

void _runStorageScanWorker(SendPort events) {
  final commands = ReceivePort();
  events.send(commands.sendPort);
  commands.listen((dynamic command) {
    if (command == null) {
      commands.close();
      return;
    }
    final (int id, Object input) = command as (int, Object);
    try {
      final result = input is String
          ? _readDirectory(input)
          : _readPanelMetadata(input as List<(String, String?)>);
      events.send((id, result, null, null));
    } catch (error, stack) {
      // A failed directory must not discard healthy siblings or end the scan.
      events.send((id, null, error.toString(), stack.toString()));
    }
  });
}

PanelMetadataBatch _readPanelMetadata(List<(String, String?)> entries) {
  var nativeRows = 0, fallbackRows = 0, targetReads = 0;
  final rows = <FileItem?>[];
  for (final (name, path) in entries) {
    if (name == '..' || path == null) {
      rows.add(null);
      continue;
    }
    try {
      final native = nativeListedMetadata(path);
      if (native != null && native.type != FileSystemEntityType.link) {
        nativeRows++;
        final directory = native.type == FileSystemEntityType.directory;
        rows.add(
          FileItem(
            name: name,
            path: path,
            isFolder: directory,
            size: directory ? null : native.size,
            updatedAt: native.modified,
            isHardLink: !directory && native.links > 1,
          ),
        );
        continue;
      }
      fallbackRows++;
      final stat = FileStat.statSync(path);
      final linkCount =
          Platform.isWindows && stat.type == FileSystemEntityType.file
          ? regularFileLinkCount(path)
          : null;
      final isLink =
          native?.type == FileSystemEntityType.link ||
          (linkCount == null &&
              FileSystemEntity.typeSync(path, followLinks: false) ==
                  FileSystemEntityType.link);
      String? target;
      if (isLink) {
        targetReads++;
        try {
          target = Link(path).targetSync();
        } on FileSystemException {
          // A disappearing or inaccessible link can still carry its badge.
        }
      }
      final directory = stat.type == FileSystemEntityType.directory;
      rows.add(
        FileItem(
          name: name,
          path: path,
          isFolder: directory,
          size: directory ? null : stat.size,
          updatedAt: stat.modified,
          isSymlink: isLink ? true : null,
          isHardLink: !isLink && (linkCount ?? 0) > 1,
          symlinkTarget: target,
        ),
      );
    } on FileSystemException {
      rows.add(null);
    }
  }
  return (
    rows: rows,
    nativeRows: nativeRows,
    fallbackRows: fallbackRows,
    targetReads: targetReads,
  );
}

StorageScanDirectory _readDirectory(String path) {
  // Reject roots replaced by a link before or during the directory read.
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw FileSystemException('The directory is no longer available.', path);
  }
  final windowsListing = Platform.isWindows
      ? _readWindowsDirectory(path)
      : null;
  final listing = windowsListing ?? _readPortableDirectory(path);
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw FileSystemException(
      'The directory changed during enumeration.',
      path,
    );
  }
  return listing;
}

/// Windows returns each child's size and reparse tag in the listing itself.
/// Fall back to Dart for unusual reparse points or unsupported searches.
StorageScanDirectory? _readWindowsDirectory(String path) {
  final prefix = path.endsWith(r'\') ? path : '$path\\';
  return using((arena) {
    final pattern = '$prefix*'.toNativeUtf16(allocator: arena);
    final data = arena<win32.WIN32_FIND_DATA>();
    final handle = win32.FindFirstFileEx(
      pattern,
      win32.FindExInfoBasic,
      data,
      win32.FindExSearchNameMatch,
      nullptr,
      win32.FIND_FIRST_EX_LARGE_FETCH,
    );
    if (handle == win32.INVALID_HANDLE_VALUE) return null;
    final entries = <FileItem>[];
    try {
      do {
        final entry = data.ref;
        final name = entry.cFileName;
        if (name == '.' || name == '..') continue;
        final attributes = entry.dwFileAttributes;
        final reparsePoint =
            attributes & win32.FILE_ATTRIBUTE_REPARSE_POINT != 0;
        // The name-surrogate bit marks redirections such as symlinks and junctions.
        final link = reparsePoint && entry.dwReserved0 & 0x20000000 != 0;
        if (reparsePoint && !link) return null;
        final directory = attributes & win32.FILE_ATTRIBUTE_DIRECTORY != 0;
        final modified = entry.ftLastWriteTime;
        final ticks = (modified.dwHighDateTime << 32) | modified.dwLowDateTime;
        entries.add(
          FileItem(
            name: name,
            path: '$prefix$name',
            isFolder: directory && !link,
            isSymlink: link,
            size: directory || link
                ? null
                : (entry.nFileSizeHigh << 32) | entry.nFileSizeLow,
            updatedAt: link || ticks == 0
                ? null
                : DateTime.fromMicrosecondsSinceEpoch(
                    ticks ~/ 10 - 11644473600000000,
                  ),
          ),
        );
      } while (win32.FindNextFile(handle, data) != 0);
      if (win32.GetLastError() != win32.ERROR_NO_MORE_FILES) return null;
      return StorageScanDirectory(entries: entries);
    } finally {
      win32.FindClose(handle);
    }
  });
}

StorageScanDirectory _readPortableDirectory(String path) {
  final entries = <FileItem>[];
  final issues = <StorageScanIssue>[];
  var complete = true;
  // Keep per-directory errors bounded even before the global diagnostic limit
  // is applied. The summary preserves the fact that more entries failed.
  var suppressed = 0;
  void failed(String entryPath, Object error) {
    complete = false;
    if (issues.length < 20) {
      issues.add(
        StorageScanIssue(
          path: entryPath,
          code: StorageScanIssueCode.invalidEntry,
          message: 'Could not inspect an entry: $error',
        ),
      );
    } else {
      suppressed++;
    }
  }

  // Ordinary POSIX enumeration preserves this already-normalized parent. A
  // direct child component therefore needs no second full-path normalization.
  // Windows aliases, roots, leading double slashes, trailing separators and
  // noncanonical parents keep the original path-library behavior.
  final directChildPrefix =
      !Platform.isWindows &&
          p.context.style == p.Style.posix &&
          p.isAbsolute(path) &&
          path != '/' &&
          !path.startsWith('//') &&
          !path.endsWith('/') &&
          p.normalize(path) == path
      ? '$path/'
      : null;
  for (final entity in Directory(path).listSync(followLinks: false)) {
    var entryPath = entity.path;
    String? name;
    if (directChildPrefix != null && entryPath.startsWith(directChildPrefix)) {
      final component = entryPath.substring(directChildPrefix.length);
      if (component.isNotEmpty &&
          component != '.' &&
          component != '..' &&
          !component.contains('/') &&
          !component.contains(r'\') &&
          !component.contains(':') &&
          !component.contains('\u0000')) {
        name = component;
      }
    }
    if (name == null) {
      entryPath = p.normalize(entryPath);
      name = p.basename(entryPath);
    }
    if (entity is Link) {
      // A disk-usage scan needs to identify links, not resolve their targets.
      entries.add(
        FileItem(name: name, path: entryPath, isFolder: false, isSymlink: true),
      );
      continue;
    }
    final listedType = entity is Directory
        ? FileSystemEntityType.directory
        : FileSystemEntityType.file;
    try {
      final native = nativeListedMetadata(entryPath);
      final portable = native == null ? FileStat.statSync(entryPath) : null;
      // The portable stat follows links and needs one extra type check.
      if ((native?.type ?? portable!.type) != listedType ||
          (native == null &&
              FileSystemEntity.typeSync(entryPath, followLinks: false) !=
                  listedType)) {
        throw FileSystemException(
          'The entry changed while its metadata was read.',
          entryPath,
        );
      }
      entries.add(
        FileItem(
          name: name,
          path: entryPath,
          isFolder: listedType == FileSystemEntityType.directory,
          isSymlink: false,
          size: listedType == FileSystemEntityType.file
              ? native?.size ?? portable!.size
              : null,
          updatedAt: native?.modified ?? portable!.modified,
        ),
      );
    } catch (error) {
      failed(entryPath, error);
      // Keep known names visible, but never invent a size for failed metadata.
      // Unknown folders are rechecked by the reader before descent.
      entries.add(
        FileItem(
          name: name,
          path: entryPath,
          isFolder: listedType == FileSystemEntityType.directory,
        ),
      );
    }
  }
  if (suppressed > 0) {
    issues.add(
      StorageScanIssue(
        path: path,
        code: StorageScanIssueCode.incompleteListing,
        message: '$suppressed additional entries could not be inspected.',
      ),
    );
  }
  return StorageScanDirectory(
    entries: entries,
    issues: issues,
    isComplete: complete,
  );
}
