import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'storage_trash.dart';

class NativeFileClipboard {
  const NativeFileClipboard({required this.paths, required this.cut});
  final List<String> paths;
  final bool cut;
}

/// Desktop shell integration. Unavailable methods fail without substituting
/// permanent deletion or converting file clipboard data to plain text.
class NativeFileOperations {
  const NativeFileOperations({
    this.channel = const MethodChannel('crispcloud/files'),
  });
  final MethodChannel channel;

  /// Returns after the receiving app accepts the files or the drag is cancelled.
  /// The native drag offers file URLs and copy semantics, never source deletion.
  Future<bool> startFileDrag(List<String> paths) async {
    if (paths.isEmpty) throw ArgumentError('Select files to drag.');
    return await channel.invokeMethod<bool>('startFileDrag', {
          'paths': paths,
        }) ??
        false;
  }

  static bool get supported =>
      !kIsWeb &&
      const [
        TargetPlatform.linux,
        TargetPlatform.macOS,
        TargetPlatform.windows,
      ].contains(defaultTargetPlatform);

  Future<String?> resolveWindowsShortcut(String path) =>
      channel.invokeMethod<String>('resolveShortcut', {'path': path});

  /// macOS mount points, or null if the native inventory is unavailable.
  Future<List<String>?> mountedVolumePaths({bool includeHidden = false}) async {
    try {
      return await channel.invokeListMethod<String>('mountedVolumePaths', {
        'includeHidden': includeHidden,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<TrashReceipt> trash(String path) async {
    final result = await channel.invokeMapMethod<String, dynamic>('trash', {
      'path': path,
    });
    if (result == null) {
      throw StateError('The system did not return a trash receipt.');
    }
    return TrashReceipt.fromJson(result);
  }

  Future<bool> hasNetworkTrashTarget(List<String> paths) async {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.windows ||
        paths.isEmpty) {
      return false;
    }
    return await channel.invokeMethod<bool>('hasNetworkTrashTarget', {
          'paths': paths,
        }) ??
        false;
  }

  Future<void> restore(TrashReceipt receipt) =>
      channel.invokeMethod<void>('restoreTrash', receipt.toJson());

  Future<void> writeClipboard(List<String> paths, {bool cut = false}) async {
    if (paths.isEmpty) throw ArgumentError('Select files to copy.');
    await channel.invokeMethod<void>('writeClipboard', {
      'paths': paths,
      'cut': cut,
    });
  }

  Future<NativeFileClipboard?> readClipboard() async {
    final result = await channel.invokeMapMethod<String, dynamic>(
      'readClipboard',
    );
    if (result == null) return null;
    final paths =
        (result['paths'] as List?)
            ?.whereType<String>()
            .where((p) => p.isNotEmpty)
            .toList() ??
        <String>[];
    return paths.isEmpty
        ? null
        : NativeFileClipboard(paths: paths, cut: result['cut'] == true);
  }
}
