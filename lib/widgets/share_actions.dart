import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../l10n/commander_strings.dart';
import '../l10n/share_link_strings.dart';
import '../models/file_item.dart';
import '../models/panel_side.dart';
import '../providers/providers.dart';
import '../services/cloud_storage_interface.dart';
import '../services/file_operation_backend.dart';
import '../services/panel_source_service.dart';
import '../services/share_service.dart';
import '../services/viewer_spool.dart';
import 'file_origin_actions.dart';
import 'share_link_dialog.dart';

/// The command label shared by the File menu, the compact menus and the
/// overflow button.
String shareLabel(BuildContext context) =>
    ShareLinkStrings(context).text('Share…');

List<FileItem> _shareTargets(Iterable<FileItem> selection, FileItem? cursor) {
  final selected = selection
      .where((file) => file.name != '..')
      .toList(growable: false);
  if (selected.isNotEmpty) return selected;
  if (cursor == null || cursor.name == '..') return const <FileItem>[];
  return <FileItem>[cursor];
}

/// True when the active pane has a local selection to hand to the system
/// share sheet, or a single remote file whose provider can create a link or
/// export a temporary copy.
bool canShareSelection(WidgetRef ref) {
  try {
    final panel = ref.read(panelProvider(ref.read(activePanelProvider)));
    if (panel.isInArchive) return false;
    final files = _shareTargets(panel.selection, panel.cursorItem);
    if (files.isEmpty) return false;
    final origin = panel.captureOperationOrigin(files);
    if (!origin.isCurrent) return false;
    final source = origin.source;
    if (source is LocalPanelSource) {
      return ShareService.isFileSharingSupported &&
          files.every((file) => file.path != null);
    }
    if (source is RemotePanelSource) {
      // A share link addresses one file. Multiple remote files would need a
      // folder link, which is a different operation.
      if (files.length != 1) return false;
      final capabilities = source.client.capabilities;
      return capabilities.sharing || (!kIsWeb && capabilities.nativeShare);
    }
  } catch (_) {
    // A stale collection row or a disconnected account cannot be shared.
  }
  return false;
}

/// Opens the platform share sheet for local files, or the provider's share
/// link dialog / temporary-copy share sheet for a remote file.
Future<void> shareSelection(
  BuildContext context,
  WidgetRef ref, {
  FileItem? file,
  PanelSide? side,
}) async {
  final panelSide = side ?? ref.read(activePanelProvider) ?? PanelSide.local;
  final panel = ref.read(panelProvider(panelSide));
  final files = file == null
      ? _shareTargets(panel.selection, panel.cursorItem)
      : <FileItem>[file];
  if (files.isEmpty) {
    _showError(context, context.commanderTr('Nothing to share.'));
    return;
  }
  try {
    final origin = panel.captureOperationOrigin(files);
    requireCurrentOrigin(origin);
    final source = origin.source;
    if (source is LocalPanelSource) {
      final paths = files
          .map((entry) => entry.path)
          .whereType<String>()
          .toList(growable: false);
      if (paths.isEmpty) {
        throw StateError('The selected file path is unavailable.');
      }
      await withNativeFileAction(
        ref,
        origin,
        paths,
        () => ShareService.shareFiles(paths),
      );
      return;
    }
    if (source is! RemotePanelSource) {
      throw UnsupportedError('This location cannot be shared.');
    }
    final client = source.client;
    final target = files.single;
    final mobileShare =
        !kIsWeb &&
        client.capabilities.nativeShare &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    if (mobileShare) {
      await _shareRemoteCopy(context, client, target, origin);
      return;
    }
    if (client.capabilities.sharing) {
      showShareLinkDialog(context, ref, target, sourceOrigin: origin);
      return;
    }
    if (client.capabilities.nativeShare && !kIsWeb) {
      await _shareRemoteCopy(context, client, target, origin);
      return;
    }
    throw UnsupportedError('${client.providerName} does not support sharing.');
  } catch (error) {
    if (context.mounted) _showError(context, '$error');
  }
}

Future<void> _shareRemoteCopy(
  BuildContext context,
  CloudStorageClient client,
  FileItem file,
  PanelFileOrigin origin,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.showSnackBar(
    SnackBar(
      content: Row(
        children: <Widget>[
          const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(context.commanderTr('Preparing file for sharing...')),
          ),
        ],
      ),
      duration: const Duration(seconds: 30),
    ),
  );
  try {
    requireCurrentOrigin(origin);
    final backend = CloudOperationBackend(
      client,
      isCurrent: () => origin.isCurrent,
    );
    final spool = await createViewerSpool(
      backend,
      file,
      isCancelled: () => !context.mounted,
    );
    try {
      requireCurrentOrigin(origin);
      if (!context.mounted) return;
      messenger?.hideCurrentSnackBar();
      await Share.shareXFiles(<XFile>[XFile(spool.path)]);
    } finally {
      await spool.close();
    }
  } catch (error) {
    if (context.mounted) {
      messenger?.hideCurrentSnackBar();
      _showError(
        context,
        context.commanderTr('Share failed: {0}', <Object?>[error]),
      );
    }
  }
}

void _showError(BuildContext context, String message) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.showSnackBar(SnackBar(content: Text(message)));
}
