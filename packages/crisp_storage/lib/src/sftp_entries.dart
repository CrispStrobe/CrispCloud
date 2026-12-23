import 'package:dartssh2/dartssh2.dart';
import 'package:path/path.dart' as p;

/// A browsable entry keeps the alias identity even when its attributes describe
/// a symbolic link's target. Recursive operations must use LSTAT separately.
class SftpBrowsableEntry {
  const SftpBrowsableEntry({
    required this.attrs,
    required this.isSymlink,
    this.symlinkTarget,
  });

  final SftpFileAttrs attrs;
  final bool isSymlink;
  final String? symlinkTarget;
}

bool _optionalMetadataFailure(SftpStatusError error) =>
    error.code == SftpStatusCode.noSuchFile ||
    error.code == SftpStatusCode.permissionDenied ||
    error.code == SftpStatusCode.failure ||
    error.code == SftpStatusCode.opUnsupported;

/// Resolve optional target metadata without hiding transport/protocol failures.
/// READDIR attributes may omit the file type, so recover it with LSTAT first.
Future<SftpBrowsableEntry> readSftpBrowsableEntry(
  SftpClient client,
  String path,
  SftpFileAttrs attrs,
) async {
  var entryAttrs = attrs;
  if (entryAttrs.type == null || entryAttrs.type == SftpFileType.unknown) {
    try {
      entryAttrs = await client.stat(path, followLink: false);
    } on SftpStatusError catch (error) {
      if (!_optionalMetadataFailure(error)) rethrow;
      // The entry can disappear or become inaccessible after READDIR.
    }
  }

  var displayAttrs = entryAttrs;
  String? target;
  if (entryAttrs.isSymbolicLink) {
    try {
      displayAttrs = await client.stat(path);
    } on SftpStatusError catch (error) {
      if (!_optionalMetadataFailure(error)) rethrow;
      // Keep dangling, inaccessible and cyclic links visible.
    }
    try {
      target = await client.readlink(path);
    } on SftpStatusError catch (error) {
      if (!_optionalMetadataFailure(error)) rethrow;
      // READLINK is optional metadata; some servers do not implement it.
    }
  }

  return SftpBrowsableEntry(
    attrs: displayAttrs,
    isSymlink: entryAttrs.isSymbolicLink,
    symlinkTarget: target,
  );
}

/// Join a server-supplied filename only if it is one POSIX path component.
/// Backslashes are valid POSIX filename characters, not path separators.
String sftpChildPath(String parent, String name) {
  if (name.isEmpty ||
      name == '.' ||
      name == '..' ||
      name.contains('/') ||
      name.contains('\u0000')) {
    throw FormatException('Invalid SFTP directory entry name', name);
  }
  return p.posix.join(parent, name);
}

/// Remove trailing separators before inspecting a link itself. Do not normalize
/// embedded `..`: its meaning depends on any symbolic links in the parent path.
String sftpEntryPath(String path) {
  if (path.isEmpty || path.contains('\u0000')) {
    throw ArgumentError.value(path, 'path', 'Invalid SFTP entry path');
  }
  var end = path.length;
  while (end > 1 && path.codeUnitAt(end - 1) == 47) {
    end--;
  }
  return path.substring(0, end);
}

/// Destructive operations must name an entry, never a root or a dot component.
String sftpDeletionPath(String path) {
  final entry = sftpEntryPath(path);
  final name = p.posix.basename(entry);
  if (entry == '/' || name == '.' || name == '..') {
    throw ArgumentError.value(path, 'path', 'Cannot delete a root or dot path');
  }
  return entry;
}

/// SFTP v3 reports an already-existing directory as generic failure. Suppress
/// that error only after LSTAT proves the entry is an ordinary directory.
Future<void> createSftpDirectory(SftpClient client, String path) async {
  final entry = sftpEntryPath(path);
  try {
    await client.mkdir(entry);
  } on SftpStatusError catch (error, stack) {
    if (error.code != SftpStatusCode.failure) rethrow;
    try {
      if ((await client.stat(entry, followLink: false)).isDirectory) return;
    } on SftpStatusError catch (statError) {
      if (statError.code != SftpStatusCode.noSuchFile) rethrow;
    }
    Error.throwWithStackTrace(error, stack);
  }
}
