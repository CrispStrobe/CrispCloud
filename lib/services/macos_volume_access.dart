import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'native_file_operations.dart';

/// Returns the missing volume root for a path in macOS's mount namespace.
/// A mounted volume can be inaccessible until the user grants access.
Future<String?> missingMacVolume(String path) async {
  if (kIsWeb || !Platform.isMacOS) return null;
  final parts = p.posix.split(p.posix.normalize(path));
  if (parts.length < 3 || parts[0] != '/' || parts[1] != 'Volumes') {
    return null;
  }
  final root = p.posix.joinAll(parts.take(3));
  final mounted = await const NativeFileOperations().mountedVolumePaths(
    includeHidden: true,
  );
  if (mounted?.any((volume) => p.posix.normalize(volume) == root) ?? false) {
    return null;
  }
  try {
    final resolved = await Directory(root).resolveSymbolicLinks();
    return missingMountRoot(root, resolved, mounted);
  } on PathNotFoundException {
    return root;
  } on FileSystemException {
    // A denied lookup alone is ambiguous without the mount table.
    return mounted == null ? null : root;
  }
}

/// A plain directory can survive an unmount. The startup disk alias resolves
/// to / and aliases of attached drives resolve to their actual mount point.
@visibleForTesting
String? missingMountRoot(String root, String resolved, List<String>? mounted) {
  if (mounted == null || resolved == '/') return null;
  return mounted.any((volume) => p.posix.normalize(volume) == resolved)
      ? null
      : root;
}
