import '../l10n/commander_strings.dart';
import '../l10n/archive_creation_strings.dart';
import '../services/archive_creation_service.dart';
import 'archive_creation_dialog.dart';
import 'archive_batch_actions.dart';
import '../l10n/archive_batch_integrity_strings.dart';
import '../l10n/archive_zip_recovery_strings.dart';
import '../l10n/archive_png_carving_strings.dart';
import 'archive_zip_recovery_actions.dart';
import 'archive_png_carving_actions.dart';
import '../l10n/archive_batch_extraction_strings.dart';
import '../l10n/file_conversion_strings.dart';
import 'file_conversion_dialog.dart';
import 'file_delete_dialog.dart';
import 'dialog_text_controller.dart';
import 'directory_selection_actions.dart';
// widgets/file_context_menu.dart

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:universal_html/html.dart' as html;
import 'package:url_launcher/url_launcher.dart';

import 'dart:io';

import 'package:share_plus/share_plus.dart';

import '../l10n/app_localizations.dart';
import '../l10n/image_editor_strings.dart';
import '../l10n/pdf_editor_strings.dart';
import '../l10n/pdf_operations_strings.dart';
import '../l10n/file_operations_strings.dart';
import '../l10n/storage_analyzer_strings.dart';
import '../models/file_item.dart';
import '../models/panel_side.dart';
import '../l10n/workspace_ux_strings.dart';
import '../providers/focus_area_provider.dart';
import '../screens/keyboard_shortcuts.dart' show executeBrowserShortcut;
import '../screens/screen_dialogs.dart' show viewSelectedFile;
import '../services/keyboard_shortcut_service.dart';
import '../providers/providers.dart';
import '../services/archive_service.dart';
import '../services/checksum_service.dart'
    show ChecksumService, ChecksumAlgorithm;
import '../services/file_operation_backend.dart';
import '../services/file_bytes_loader.dart';
import '../services/panel_source_service.dart';
import '../services/viewer_spool.dart';
import 'file_origin_actions.dart';
import 'command_extension_actions.dart';
import '../services/cloud_storage_interface.dart'
    show CloudStorageClientCapabilities;
import '../services/image_edit_session.dart' show isImageEditorFileName;
import '../services/link_service.dart';
import '../services/secure_wipe_service.dart';
import '../services/log_service.dart';
import '../services/crisp_office_launcher.dart';
import 'legacy_word_conversion_action.dart';
import '../services/sftp_client_adapter.dart';
import '../services/share_service.dart';
import '../utils/file_editability.dart';
import '../utils/formatters.dart' show formatBytes, formatDateFull;

import 'package:path/path.dart' as p;

import 'batch_rename_dialog.dart' show showBatchRenameDialog;
import 'file_operation_dialog.dart';
import 'file_operation_quick_start.dart';
import 'file_name_dialog.dart';
import 'file_clipboard_actions.dart';
import 'archive_workspace_dialog.dart';
import 'archive_endpoint_actions.dart';
import '../l10n/archive_endpoint_strings.dart';
import '../l10n/archive_transfer_strings.dart';
import 'integrity_dialogs.dart';
import 'integrity_recovery_dialog.dart';
import '../services/file_operation_service.dart';
import 'diff_viewer_dialog.dart' show showDiffViewerDialog;
import 'external_comparison_menu_action.dart';
import 'external_editing_actions.dart';
import 'hex_editor_dialog.dart' show showHexEditorDialog;
import 'editor_chooser_dialog.dart' show showEditorChooser;
import 'file_editor_dialog.dart' show showFileEditorDialog;
import 'pdf_editor_dialog.dart' show isPdfFileName;
import 'pdf_operations_dialog.dart';
import 'share_link_dialog.dart' show showShareLinkDialog;
import 'permissions_dialog.dart' show showPermissionsDialog;
import 'file_attributes_dialog.dart';
import 'version_history_dialog.dart' show showVersionHistoryDialog;
import 'storage_analyzer_dialog.dart' show showFolderSizeDialog;

const _log = Log('FileContextMenu');

/// Opens an actual local file on Enter. The caller handles folders and
/// virtual files using the navigation behavior of its view.
bool openLocalFileOnEnter(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  FileItem file,
) {
  final panel = ref.read(panelProvider(side));
  if (kIsWeb || file.isFolder || panel.isInArchive) return false;
  // Archives follow the same navigation path as folders. Double-click already
  // calls navigateInto/enterArchive; Enter must not hand them to the OS.
  if (ArchiveService.isArchive(file.name) || panel.isWindowsShortcut(file)) {
    return false;
  }
  final origin = panel.originForOperation(file);
  if (origin == null || origin.source is! LocalPanelSource) return false;
  unawaited(
    openListedFileWithSystemEditor(context, ref, file, sourceOrigin: origin),
  );
  return true;
}

Future<void> openListedFileWithSystemEditor(
  BuildContext context,
  WidgetRef ref,
  FileItem file, {
  PanelFileOrigin? sourceOrigin,
}) async {
  try {
    if (kIsWeb) throw UnsupportedError('System editor not available');
    final origin = captureFileActionOrigin(
      ref,
      file,
      sourceOrigin: sourceOrigin,
    );
    await withNativeFileAction(ref, origin, [requireFilePath(file)], () async {
      if (context.mounted) await openWithSystemEditor(context, file.path!);
    });
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$error')));
    }
  }
}

/// Open a local file with the OS default application via a file:// URI.
Future<void> openWithSystemEditor(BuildContext context, String path) async {
  try {
    final uri = Uri.file(path);
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _log.warn('Cannot launch file URI: $uri');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.commanderTr("No system editor found for this file type"),
            ),
          ),
        );
      }
    }
  } catch (e) {
    _log.error('Failed to open with system editor: $e');
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.commanderTr("Failed to open file: {0}", [e])),
        ),
      );
    }
  }
}

void _showResultListContextMenu(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  List<FileItem> files,
  Offset position,
) {
  final panel = ref.read(panelProvider(side));
  final folder = files.length == 1 && files.single.isFolder
      ? files.single
      : null;
  final folderOrigin = folder == null ? null : panel.originForFile(folder);
  var verified = true;
  try {
    panel.captureOperationGroups(files);
  } catch (_) {
    verified = false;
  }
  if (panel.isPagedCollection && !panel.collectionBusy) verified = true;
  final sourceSession = panel.captureOperationSession();
  final sourceNavigation = panel.navigationIntentRevision;
  final otherSide = side == PanelSide.local
      ? PanelSide.remote
      : PanelSide.local;
  final otherPanel = ref.read(panelProvider(otherSide));
  final archiveWasTarget = otherPanel.isInArchive;
  CapturedArchiveImportDestination? archiveDestination;
  PanelFileOrigin? ordinaryDestination;
  try {
    if (archiveWasTarget) {
      archiveDestination = CapturedArchiveImportDestination.capture(
        ref,
        otherSide,
      );
    } else {
      ordinaryDestination = otherPanel.captureCurrentOrigin();
    }
  } catch (_) {}
  bool sourceReviewCurrent() =>
      sourceSession() && panel.navigationIntentRevision == sourceNavigation;
  Future<void> transfer(FileOperationKind kind) async {
    if (archiveWasTarget) {
      final captured = archiveDestination;
      if (captured == null) {
        throw StateError(archiveEndpointText(context, 'unavailable'));
      }
      await showCapturedArchiveImport(
        context,
        ref,
        sourceSide: side,
        files: files,
        destination: captured,
        moveSources: kind == FileOperationKind.move,
        isReviewCurrent: sourceReviewCurrent,
      );
    } else {
      if (ordinaryDestination == null && otherPanel.isInArchive) {
        throw StateError(archiveEndpointText(context, 'unavailable'));
      }
      await showFileOperationDialog(
        context,
        ref,
        side,
        files,
        kind: kind,
        destinationOrigin: ordinaryDestination,
        destinationPath: ordinaryDestination?.source.currentPath,
        isReviewCurrent: sourceReviewCurrent,
      );
    }
  }

  final externalComparison = ExternalComparisonMenuAction.capture(
    context,
    ref,
    side,
    files,
  );
  final externalEditing = ExternalEditingMenuAction.capture(
    context,
    ref,
    side,
    files,
  );
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  PopupMenuItem<void> command(
    String label,
    IconData icon,
    FutureOr<void> Function() action, {
    bool requiresSource = true,
  }) => PopupMenuItem<void>(
    enabled: !requiresSource || verified,
    child: Row(
      children: [
        Icon(icon, size: 18),
        const SizedBox(width: 10),
        Expanded(child: Text(label)),
      ],
    ),
    onTap: () => Future<void>.delayed(Duration.zero, () async {
      if (!context.mounted) {
        return;
      }
      try {
        if (requiresSource) files = await panel.prepareOperationFiles(files);
        if (!context.mounted) return;
        await action();
      } catch (error) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(error.toString())));
        }
      }
    }),
  );
  showMenu<void>(
    popUpAnimationStyle: AnimationStyle.noAnimation,
    context: context,
    position: RelativeRect.fromRect(
      Rect.fromLTWH(position.dx, position.dy, 0, 0),
      Offset.zero & overlay.size,
    ),
    items: [
      if (externalComparison != null) externalComparison.buildItem(),
      if (externalEditing != null) externalEditing.buildItem(),
      if (folder != null && panel.canLaunchApplication(folder)) ...[
        command(
          context.commanderTr('Launch application'),
          Icons.play_arrow,
          () => panel.launchApplication(folder),
          requiresSource: false,
        ),
        command(
          context.commanderTr('Browse package contents'),
          Icons.folder_open,
          () => panel.navigateInto(folder, browseApplicationBundle: true),
          requiresSource: false,
        ),
      ],
      if (folder != null && panel.folderSizeFor(folder)?.isActive == true)
        command(
          StorageAnalyzerStrings(context).text('cancel'),
          Icons.stop_circle_outlined,
          () => panel.cancelFolderSize(folder),
          // Cancelling addresses this exact in-flight row. Preparing a saved
          // collection row could replace it and leave the original scan running.
          requiresSource: false,
        ),
      if (folder != null &&
          folder.path != null &&
          folder.isSymlink != true &&
          folderOrigin != null &&
          folderOrigin.isCurrent &&
          (folderOrigin.source is LocalPanelSource ||
              folderOrigin.source is RemotePanelSource))
        command(
          context.commanderTr("Calculate Size"),
          Icons.data_usage,
          () => showFolderSizeDialog(context, ref, folder, folderOrigin),
          // The verified row and its source were captured with the menu. Later
          // selection, tab, or pane changes must not choose a different endpoint.
          requiresSource: false,
        ),
      command(
        context.commanderTr("Copy files to clipboard"),
        Icons.content_copy,
        () => copyFilesToClipboard(context, ref, side, items: files),
      ),
      command(
        context.commanderTr("Cut files to clipboard"),
        Icons.content_cut,
        () => copyFilesToClipboard(context, ref, side, cut: true, items: files),
      ),
      if (files.length == 1 &&
          !files.single.isFolder &&
          ArchiveService.isArchive(files.single.name))
        command(
          context.commanderTr("Manage archive…"),
          Icons.archive_outlined,
          () => showArchiveWorkspaceDialog(context, ref, side, files.single),
        ),
      if (files.every((file) => !file.isFolder && file.path != null)) ...[
        command(
          context.commanderTr("Checksums…"),
          Icons.fingerprint,
          () => showChecksumToolsDialog(context, ref, side, files),
        ),
        command(
          context.commanderTr("Split/combine recovery…"),
          Icons.restore,
          () => showIntegrityRecoveryDialog(context, ref),
        ),
        if (files.every((file) => isChecksumManifest(file.name)))
          command(
            context.commanderTr("Verify checksum file"),
            Icons.verified,
            () => showChecksumToolsDialog(
              context,
              ref,
              side,
              files,
              verifyInitially: true,
            ),
          ),
        if (files.length == 1)
          command(
            context.commanderTr("Split file with integrity manifest…"),
            Icons.call_split,
            () => showSplitFileDialog(context, ref, side, files.single),
          ),
        if (files.every((file) => isSplitPartOrManifest(file.name)))
          command(
            context.commanderTr("Verify and combine parts…"),
            Icons.merge_type,
            () => showCombinePartsDialog(context, ref, side, files),
          ),
      ],
      if (files.length == 1)
        command(
          context.commanderTr("Open containing folder"),
          Icons.folder_open,
          () => panel.openContainingFolder(files.single),
        ),
      command(
        context.commanderTr("Copy with options…"),
        Icons.copy,
        () => transfer(FileOperationKind.copy),
      ),
      command(
        context.commanderTr("Move with options…"),
        Icons.drive_file_move,
        () => transfer(FileOperationKind.move),
      ),
      command(
        context.commanderTr("Multi-Rename…"),
        Icons.drive_file_rename_outline,
        () => showBatchRenameDialog(
          context,
          ref,
          side,
          (panel.displayedFiles ?? const <FileItem>[])
              .where(files.contains)
              .toList(),
        ),
      ),
      command(
        context.commanderTr("Change attributes…"),
        Icons.tune,
        () => showFileAttributesDialog(context, ref, side, files),
      ),
      ...buildCommandExtensionMenuItems<void>(context, ref, side, files),
      const PopupMenuDivider(),
      command(
        context.commanderTr("Remove from list (keep files)"),
        Icons.playlist_remove,
        () => panel.removeFromFileList(files),
        requiresSource: false,
      ),
      command(
        context.commanderTr("Delete files…"),
        Icons.delete_outline,
        () => confirmDelete(context, ref, side, files),
      ),
    ],
  ).whenComplete(() {
    externalComparison?.menuClosed();
    externalEditing?.menuClosed();
  });
}

Future<void> _showArchiveMemberTransferMenu(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  List<FileItem> files,
  Offset position,
) async {
  try {
    final opposite = side == PanelSide.local
        ? PanelSide.remote
        : PanelSide.local;
    // Freeze both locations and member rows before opening the popup. A later
    // selection or a replacement archive cannot substitute different inputs.
    final source = CapturedArchiveCopySource.capture(ref, side, files);
    final destination = CapturedArchiveImportDestination.capture(ref, opposite);
    final sourceStorage = source.location.backend.storageReference;
    final destinationStorage = destination.backend.storageReference;
    final canReviewMove =
        !kIsWeb &&
        source.location.backend is LocalOperationBackend &&
        destination.backend is LocalOperationBackend &&
        source.location.location.nestedMembers.isEmpty &&
        destination.location.nestedMembers.isEmpty &&
        sourceStorage?.persistent == true &&
        destinationStorage?.persistent == true &&
        sourceStorage == destinationStorage;
    final action = await showMenu<String>(
      popUpAnimationStyle: AnimationStyle.noAnimation,
      context: context,
      position: RelativeRect.fromLTRB(position.dx, position.dy, 0, 0),
      items: [
        PopupMenuItem(
          value: 'copy',
          child: Text(archiveEndpointText(context, 'copyToArchive')),
        ),
        if (canReviewMove)
          PopupMenuItem(
            value: 'move',
            child: Text(archiveTransferText(context, 'toArchive')),
          ),
        PopupMenuItem(
          value: 'workspace',
          child: Text(archiveEndpointText(context, 'workspaceTitle')),
        ),
      ],
    );
    if (action == null || !context.mounted) return;
    if (!source.isCurrent || !destination.isCurrent) {
      throw StateError(archiveEndpointText(context, 'sourceChanged'));
    }
    if (action == 'copy' || action == 'move') {
      await showCapturedArchiveCopy(
        context,
        ref,
        source: source,
        destination: destination,
        moveSources: action == 'move',
      );
    } else {
      await showCurrentArchiveWorkspaceDialog(
        context,
        ref,
        side,
        focusedMember: files.length == 1 ? files.single : null,
      );
    }
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$error')));
    }
  }
}

/// Blocks of the file menu in display order. Entries are collected wherever
/// their conditions are evaluated and grouped only when the menu opens.
enum _MenuSection {
  open,
  edit,
  transfer,
  clipboard,
  manage,
  archive,
  compare,
  tools,
  share,
  properties,
  danger,
  extensions,
}

class _ContextMenuItems {
  final _sections = <_MenuSection, List<PopupMenuEntry<dynamic>>>{};
  _MenuSection section = _MenuSection.open;

  void add(PopupMenuEntry<dynamic> entry) =>
      _sections.putIfAbsent(section, () => []).add(entry);
  void addAll(Iterable<PopupMenuEntry<dynamic>> entries) =>
      entries.forEach(add);

  List<PopupMenuEntry<dynamic>> build() {
    final result = <PopupMenuEntry<dynamic>>[];
    for (final section in _MenuSection.values) {
      final entries = _sections[section];
      if (entries == null) continue;
      if (result.isNotEmpty && entries.first is! PopupMenuDivider) {
        result.add(const PopupMenuDivider());
      }
      result.addAll(entries);
    }
    return result;
  }
}

Widget _contextMenuRow(
  BuildContext context,
  IconData icon,
  String label, {
  String? hint,
  bool danger = false,
}) {
  final theme = Theme.of(context);
  final color = danger ? theme.colorScheme.error : null;
  return Row(
    children: [
      Icon(icon, size: 20, color: color),
      const SizedBox(width: 8),
      Expanded(
        child: Text(label, style: danger ? TextStyle(color: color) : null),
      ),
      if (hint != null && hint.isNotEmpty) ...[
        const SizedBox(width: 24),
        Text(
          hint,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        // Keeps the hint clear of a long menu's scrollbar.
        const SizedBox(width: 8),
      ],
    ],
  );
}

void _activatePane(WidgetRef ref, PanelSide side) {
  ref.read(activePanelProvider.notifier).state = side;
  ref.read(focusAreaProvider.notifier).state = side == PanelSide.local
      ? FocusArea.local
      : FocusArea.remote;
}

/// Commands shared with the keyboard act on the active pane's cursor.
void _activateRow(WidgetRef ref, PanelSide side, FileItem file) {
  _activatePane(ref, side);
  ref.read(panelProvider(side)).setCursorOnly(file);
}

/// The menu of the folder itself: free space below the files, an empty folder
/// or the ".." row.
void showPanelFolderContextMenu(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  Offset position,
) {
  final panel = ref.read(panelProvider(side));
  final shortcuts = ref.read(keyboardShortcutServiceProvider);
  final labels = WorkspaceUxStrings(context);
  final writable = !panel.isInArchive && !panel.showingSearchResults;
  final folderPath = panel.currentPath;
  PopupMenuItem<void> command(IconData icon, ShortcutAction action) =>
      PopupMenuItem<void>(
        child: _contextMenuRow(
          context,
          icon,
          action == ShortcutAction.findPattern
              ? context.commanderTr('Select group…')
              : labels.action(action),
          hint: shortcuts.browserDisplay(action),
        ),
        onTap: () => Future<void>.delayed(Duration.zero, () {
          if (!context.mounted) return;
          _activatePane(ref, side);
          executeBrowserShortcut(context, ref, action);
        }),
      );
  unawaited(
    showMenu<void>(
      popUpAnimationStyle: AnimationStyle.noAnimation,
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx + 1,
        position.dy + 1,
      ),
      items: [
        command(Icons.arrow_upward, ShortcutAction.up),
        command(Icons.refresh, ShortcutAction.refresh),
        const PopupMenuDivider(),
        if (writable) ...[
          command(Icons.content_paste, ShortcutAction.paste),
          command(Icons.create_new_folder_outlined, ShortcutAction.newFolder),
          command(Icons.note_add_outlined, ShortcutAction.newTextFile),
          const PopupMenuDivider(),
        ],
        command(Icons.select_all, ShortcutAction.selectAll),
        command(Icons.rule, ShortcutAction.findPattern),
        const PopupMenuDivider(),
        PopupMenuItem<void>(
          onTap: () => Clipboard.setData(ClipboardData(text: folderPath)),
          child: _contextMenuRow(
            context,
            Icons.content_copy,
            context.commanderTr('Copy path(s)'),
          ),
        ),
        command(Icons.search, ShortcutAction.search),
        command(Icons.data_usage, ShortcutAction.calculateFolderSizes),
        command(Icons.star_border, ShortcutAction.pathFavorites),
      ],
    ),
  );
}

/// Members of an archive with a normal folder in the other pane.
void _showArchiveMemberMenu(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  List<FileItem> files,
  Offset position,
) {
  final panel = ref.read(panelProvider(side));
  final shortcuts = ref.read(keyboardShortcutServiceProvider);
  final single = files.length == 1 ? files.single : null;
  PopupMenuItem<void> command(
    IconData icon,
    String label,
    VoidCallback perform, {
    ShortcutAction? action,
    String? hint,
  }) => PopupMenuItem<void>(
    child: _contextMenuRow(
      context,
      icon,
      label,
      hint: action == null ? hint : shortcuts.browserDisplay(action),
    ),
    onTap: () => Future<void>.delayed(Duration.zero, () {
      if (context.mounted && panel.isInArchive) perform();
    }),
  );
  void workspace([ArchiveWorkspaceAction? action]) => unawaited(
    action == null
        ? showCurrentArchiveWorkspaceDialog(
            context,
            ref,
            side,
            focusedMember: single,
          )
        : showCurrentArchiveWorkspaceDialog(context, ref, side, action: action),
  );
  final l = AppLocalizations.of(context)!;
  unawaited(
    showMenu<void>(
      popUpAnimationStyle: AnimationStyle.noAnimation,
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx + 1,
        position.dy + 1,
      ),
      items: [
        if (single != null && single.isFolder)
          command(
            Icons.folder_open,
            l.open,
            () => unawaited(panel.navigateInto(single)),
            hint: 'Enter',
          ),
        if (single != null && !single.isFolder)
          command(Icons.visibility_outlined, l.preview, () {
            _activateRow(ref, side, single);
            viewSelectedFile(context, ref);
          }, action: ShortcutAction.preview),
        if (single != null) const PopupMenuDivider(),
        command(
          Icons.content_copy,
          context.commanderTr("Copy to...{0}", [
            files.length > 1 ? ' (${files.length})' : '',
          ]),
          () => workspace(ArchiveWorkspaceAction.copyOut),
          action: ShortcutAction.copyWithOptions,
        ),
        command(
          Icons.drive_file_move,
          context.commanderTr("Move to...{0}", [
            files.length > 1 ? ' (${files.length})' : '',
          ]),
          () => workspace(ArchiveWorkspaceAction.moveOut),
          action: ShortcutAction.moveWithOptions,
        ),
        const PopupMenuDivider(),
        command(
          Icons.badge_outlined,
          context.commanderTr("Copy name(s)"),
          () => Clipboard.setData(
            ClipboardData(text: files.map((file) => file.name).join('\n')),
          ),
          hint: 'Ctrl+Shift+X',
        ),
        const PopupMenuDivider(),
        command(
          Icons.archive_outlined,
          context.commanderTr("Manage archive…"),
          workspace,
        ),
      ],
    ),
  );
}

void showFileContextMenu(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  FileItem file,
  Offset position,
) {
  _log.debug('file=${file.name} side=${side.name} web=$kIsWeb');
  if (file.name == '..') {
    showPanelFolderContextMenu(context, ref, side, position);
    return;
  }
  final panel = ref.read(panelProvider(side));
  final currentPath = panel.currentPath;
  final selection = panel.selection;

  final files = selection.contains(file) && selection.isNotEmpty
      ? selection.toList()
      : [file];

  if (!selection.contains(file)) {
    panel.clearSelection();
    panel.toggleSelection(file);
  }

  if (panel.showingSearchResults) {
    _showResultListContextMenu(context, ref, side, files, position);
    return;
  }

  if (panel.isInArchive) {
    final opposite = side == PanelSide.local
        ? PanelSide.remote
        : PanelSide.local;
    if (ref.read(panelProvider(opposite)).isInArchive) {
      unawaited(
        _showArchiveMemberTransferMenu(context, ref, side, files, position),
      );
      return;
    }
    _showArchiveMemberMenu(context, ref, side, files, position);
    return;
  }
  final PanelFileOrigin origin;
  try {
    origin = panel.captureOperationOrigin(files);
  } catch (_) {
    _showResultListContextMenu(context, ref, side, files, position);
    return;
  }
  final native =
      !kIsWeb &&
      origin.source is LocalPanelSource &&
      files.every((entry) => entry.path != null);
  final remote = origin.source is RemotePanelSource
      ? origin.source as RemotePanelSource
      : null;
  final oppositeSide = side == PanelSide.local
      ? PanelSide.remote
      : PanelSide.local;
  final oppositePanel = ref.read(panelProvider(oppositeSide));
  final archiveWasTarget = oppositePanel.isInArchive;
  CapturedArchiveImportDestination? archiveDestination;
  PanelFileOrigin? destination;
  try {
    if (archiveWasTarget) {
      archiveDestination = CapturedArchiveImportDestination.capture(
        ref,
        oppositeSide,
      );
    } else {
      destination = oppositePanel.captureCurrentOrigin();
    }
  } catch (_) {}
  bool current() {
    if (origin.isCurrent) {
      return true;
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.commanderTr(
              "The original file account is no longer connected.",
            ),
          ),
        ),
      );
    }
    return false;
  }

  void nativeAction(Iterable<String> paths, Future<void> Function() action) {
    unawaited(() async {
      try {
        await withNativeFileAction(ref, origin, paths, action);
      } catch (error) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('$error')));
        }
      }
    }());
  }

  void transfer(FileOperationKind kind) {
    if (!context.mounted || !current()) {
      return;
    }
    if (archiveWasTarget) {
      final captured = archiveDestination;
      if (captured == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(archiveEndpointText(context, 'unavailable'))),
        );
        return;
      }
      unawaited(
        showCapturedArchiveImport(
          context,
          ref,
          sourceSide: side,
          files: files,
          destination: captured,
          sourceOrigin: origin,
          moveSources: kind == FileOperationKind.move,
        ),
      );
      return;
    }
    if (destination == null && oppositePanel.isInArchive) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(archiveEndpointText(context, 'unavailable'))),
      );
      return;
    }
    showFileOperationDialog(
      context,
      ref,
      side,
      files,
      kind: kind,
      sourceOrigin: origin,
      destinationOrigin: destination,
      destinationPath: destination?.source.currentPath,
    );
  }

  final isMultiSelect = files.length > 1;
  final isSingleFolder = files.length == 1 && files.first.isFolder;
  final externalComparison = ExternalComparisonMenuAction.capture(
    context,
    ref,
    side,
    files,
  );
  final externalEditing = ExternalEditingMenuAction.capture(
    context,
    ref,
    side,
    files,
  );

  // Build items list dynamically
  final items = _ContextMenuItems();
  final shortcuts = ref.read(keyboardShortcutServiceProvider);
  Widget row(
    IconData icon,
    String label, {
    ShortcutAction? action,
    String? hint,
    bool danger = false,
  }) => _contextMenuRow(
    context,
    icon,
    label,
    hint: action == null ? hint : shortcuts.browserDisplay(action),
    danger: danger,
  );

  if (!isMultiSelect && !file.isFolder) {
    items.section = _MenuSection.open;
    items.add(
      PopupMenuItem(
        child: row(
          Icons.visibility_outlined,
          AppLocalizations.of(context)!.preview,
          action: ShortcutAction.preview,
        ),
        onTap: () => Future.delayed(Duration.zero, () {
          if (!context.mounted) return;
          _activateRow(ref, side, file);
          viewSelectedFile(context, ref);
        }),
      ),
    );
  }
  items.section = _MenuSection.compare;
  if (externalComparison != null) items.add(externalComparison.buildItem());
  items.section = _MenuSection.edit;
  if (externalEditing != null) items.add(externalEditing.buildItem());
  items.section = _MenuSection.tools;

  for (final action in pdfOperationsForSelection(files)) {
    items.add(
      PopupMenuItem(
        child: row(action.icon, context.pdfOpTr(action.label)),
        onTap: () => Future.delayed(Duration.zero, () {
          if (context.mounted) {
            showPdfOperationsDialog(context, ref, files, side, action);
          }
        }),
      ),
    );
  }

  items.section = _MenuSection.open;
  // macOS application bundles launch by default; their contents stay browsable.
  if (isSingleFolder) {
    final application = panel.canLaunchApplication(file);
    items.add(
      PopupMenuItem(
        child: row(
          application ? Icons.play_arrow : Icons.folder_open,
          application
              ? context.commanderTr('Launch application')
              : AppLocalizations.of(context)!.open,
        ),
        onTap: () => Future.delayed(
          Duration.zero,
          () => application
              ? panel.launchApplication(file)
              : panel.navigateInto(file),
        ),
      ),
    );
    if (application) {
      items.add(
        PopupMenuItem(
          child: row(
            Icons.folder_open,
            context.commanderTr('Browse package contents'),
          ),
          onTap: () => Future.delayed(
            Duration.zero,
            () => panel.navigateInto(file, browseApplicationBundle: true),
          ),
        ),
      );
    }
  }

  items.section = _MenuSection.edit;
  // Specialized editors and text/code editing for a single file.
  if (!isMultiSelect && !isSingleFolder) {
    // Every file can be opened as text or hex; the chooser lists both.
    items.add(
      PopupMenuItem(
        child: row(
          Icons.tune,
          context.commanderTr('Edit with…'),
          action: ShortcutAction.chooseEditor,
        ),
        onTap: () => Future.delayed(Duration.zero, () {
          if (context.mounted) showEditorChooser(context, ref, file, side);
        }),
      ),
    );
    items.add(
      PopupMenuItem(
        child: row(Icons.hexagon_outlined, context.commanderTr('Edit as Hex')),
        onTap: () => Future.delayed(Duration.zero, () {
          if (context.mounted && current()) {
            showHexEditorDialog(context, ref, file, side);
          }
        }),
      ),
    );
    // Text formats get their own Edit item below; for any other file (for
    // example a certificate saved as .crt) text editing stays one click away.
    // Undecodable bytes are reported, never written back.
    if (!isTextEditableName(file.name)) {
      items.add(
        PopupMenuItem(
          child: row(Icons.code, context.commanderTr('Edit as Text')),
          onTap: () => Future.delayed(Duration.zero, () {
            if (context.mounted && current()) {
              showFileEditorDialog(context, ref, file, side, forceText: true);
            }
          }),
        ),
      );
    }
    final preferExternal = native && ref.read(preferExternalEditorProvider);
    if (isLegacyWordFileName(file.name)) {
      if (native && file.path != null) {
        items.add(
          PopupMenuItem(
            child: row(
              Icons.open_in_new,
              context.commanderTr('Open in CrispOffice'),
            ),
            onTap: () => Future.delayed(Duration.zero, () async {
              if (!context.mounted || !current()) return;
              final opened = await ref
                  .read(crispOfficeLauncherProvider)
                  .open(file.path!);
              if (!opened && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      context.commanderTr('CrispOffice could not be opened'),
                    ),
                  ),
                );
              }
            }),
          ),
        );
      }
      items.add(
        PopupMenuItem(
          child: row(
            Icons.auto_fix_high,
            context.commanderTr('Convert to DOCX…'),
          ),
          onTap: () => Future.delayed(Duration.zero, () {
            if (context.mounted) {
              showLegacyWordConversionForFile(context, ref, file, side);
            }
          }),
        ),
      );
    }
    if (isImageEditorFileName(file.name)) {
      items.add(
        PopupMenuItem(
          child: row(Icons.edit_outlined, context.imageTr('Edit Image')),
          onTap: () => Future.delayed(Duration.zero, () {
            if (context.mounted) {
              showFileEditorDialog(context, ref, file, side);
            }
          }),
        ),
      );
    }
    if (isPdfFileName(file.name)) {
      items.add(
        PopupMenuItem(
          child: row(Icons.edit_document, context.pdfTr('Edit PDF')),
          onTap: () => Future.delayed(Duration.zero, () {
            if (context.mounted) {
              showFileEditorDialog(context, ref, file, side);
            }
          }),
        ),
      );
    }
    if (isTextEditableName(file.name)) {
      // Primary "Edit" action respects the user's editor preference
      items.add(
        PopupMenuItem(
          child: row(
            Icons.edit,
            preferExternal
                ? context.commanderTr("Edit (System Editor)")
                : context.commanderTr("Edit (Built-in)"),
          ),
          onTap: () => Future.delayed(Duration.zero, () {
            if (!context.mounted) {
              return;
            }
            if (preferExternal) {
              if (current()) {
                nativeAction([
                  file.path!,
                ], () => openWithSystemEditor(context, file.path!));
              }
            } else {
              showFileEditorDialog(context, ref, file, side);
            }
          }),
        ),
      );
      // Native applications receive verified local paths only.
      if (native) {
        items.add(
          PopupMenuItem(
            child: row(
              preferExternal ? Icons.edit_note : Icons.open_in_new,
              preferExternal
                  ? context.commanderTr("Edit (Built-in)")
                  : context.commanderTr("Open with System Editor"),
            ),
            onTap: () => Future.delayed(Duration.zero, () {
              if (!context.mounted) {
                return;
              }
              if (preferExternal) {
                showFileEditorDialog(context, ref, file, side);
              } else if (current()) {
                nativeAction([
                  file.path!,
                ], () => openWithSystemEditor(context, file.path!));
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      context.commanderTr("System editor not available"),
                    ),
                  ),
                );
              }
            }),
          ),
        );
      }
    }
  }

  items.section = _MenuSection.open;
  // Open with system default (all local non-folder files — DC-13 file associations)
  if (!isMultiSelect &&
      !isSingleFolder &&
      native &&
      file.path != null &&
      !isTextEditableName(file.name)) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.open_in_new,
          context.commanderTr("Open with System App"),
        ),
        onTap: () => Future.delayed(Duration.zero, () async {
          if (!context.mounted) {
            return;
          }
          if (current()) {
            final panel = ref.read(panelProvider(side));
            if (panel.isWindowsShortcut(file)) {
              await panel.navigateInto(file);
              return;
            }
            nativeAction([
              file.path!,
            ], () => openWithSystemEditor(context, file.path!));
          }
        }),
      ),
    );
  }

  items.section = _MenuSection.compare;
  // Verify copy: compare local file MD5 against same-named file in opposite panel (DC-15)
  if (!isMultiSelect &&
      !isSingleFolder &&
      side == PanelSide.local &&
      file.path != null &&
      !file.isFolder) {
    const oppSide = PanelSide.remote;
    final oppPanel = ref.read(panelProvider(oppSide));
    final oppMatch = (oppPanel.files ?? [])
        .where((f) => f.name == file.name && !f.isFolder)
        .toList();
    if (oppMatch.isNotEmpty) {
      items.add(
        PopupMenuItem(
          child: row(
            Icons.verified,
            context.commanderTr("Verify against other panel"),
          ),
          onTap: () => Future.delayed(Duration.zero, () {
            if (!context.mounted) {
              return;
            }
            _verifyAgainstRemote(context, ref, file, oppMatch.first);
          }),
        ),
      );
    }
  }

  // Compare with opposite panel (single non-folder file, both panels connected)
  if (!isMultiSelect && !isSingleFolder) {
    final oppositeSide = side == PanelSide.local
        ? PanelSide.remote
        : PanelSide.local;
    final oppositePanel = ref.read(panelProvider(oppositeSide));
    // Look for a file with the same name in the opposite panel
    final matchingFile = (oppositePanel.files ?? [])
        .where((f) => f.name == file.name && !f.isFolder)
        .toList();
    if (matchingFile.isNotEmpty) {
      items.add(
        PopupMenuItem(
          child: row(Icons.compare_arrows, context.commanderTr("Compare")),
          onTap: () => Future.delayed(Duration.zero, () {
            if (!context.mounted) {
              return;
            }
            if (side == PanelSide.local) {
              showDiffViewerDialog(
                context,
                ref,
                file,
                matchingFile.first,
                leftSide: PanelSide.local,
                rightSide: PanelSide.remote,
              );
            } else {
              showDiffViewerDialog(
                context,
                ref,
                matchingFile.first,
                file,
                leftSide: PanelSide.local,
                rightSide: PanelSide.remote,
              );
            }
          }),
        ),
      );
    }
  }

  // Binary comparison for exactly two selected files in this pane.
  if (isMultiSelect &&
      files.length == 2 &&
      files.every((candidate) => !candidate.isFolder)) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.compare_arrows,
          context.commanderTr("Compare selected files"),
        ),
        onTap: () => Future<void>.delayed(Duration.zero, () {
          if (!context.mounted) return;
          showDiffViewerDialog(
            context,
            ref,
            files[0],
            files[1],
            leftSide: side,
            rightSide: side,
            startBinary: true,
          );
        }),
      ),
    );
  }

  items.section = _MenuSection.transfer;
  // Upload to Remote
  if (origin.source is LocalPanelSource &&
      destination?.source is RemotePanelSource) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.upload,
          context.commanderTr("Upload{0}", [
            isMultiSelect ? ' (${files.length})' : '',
          ]),
        ),
        onTap: () => Future.delayed(
          Duration.zero,
          () => transfer(FileOperationKind.copy),
        ),
      ),
    );
  }

  // Download to Local
  if (remote != null && destination?.source is LocalPanelSource) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.download,
          context.commanderTr("Download{0}", [
            isMultiSelect ? ' (${files.length})' : '',
          ]),
        ),
        onTap: () => Future.delayed(
          Duration.zero,
          () => transfer(FileOperationKind.copy),
        ),
      ),
    );
  }

  items.section = _MenuSection.share;
  // Share through the system share sheet (local files)
  if (ShareService.isFileSharingSupported && native) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.share,
          context.commanderTr("Share{0}", [
            isMultiSelect ? ' (${files.length})' : '',
          ]),
        ),
        onTap: () => Future.delayed(Duration.zero, () {
          final paths = files
              .where((f) => f.path != null)
              .map((f) => f.path!)
              .toList();
          if (current()) {
            nativeAction(paths, () => ShareService.shareFiles(paths));
          }
        }),
      ),
    );
  }

  // Share through the system share sheet (remote files, downloaded first)
  if (ShareService.isFileSharingSupported &&
      remote != null &&
      !isMultiSelect &&
      !isSingleFolder) {
    final client = remote.client;

    // "Share Link" — only for providers with native share APIs, on mobile
    // (desktop shows its Share Link entry further down).
    if (client.capabilities.nativeShare &&
        (Platform.isAndroid || Platform.isIOS)) {
      items.add(
        PopupMenuItem(
          child: row(Icons.link, AppLocalizations.of(context)!.shareLink),
          onTap: () => Future.delayed(Duration.zero, () async {
            if (!context.mounted) {
              return;
            }
            try {
              showShareLinkDialog(context, ref, file, sourceOrigin: origin);
            } catch (e) {
              _log.warn('operation failed', e);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      context.commanderTr("Share link failed: {0}", [e]),
                    ),
                  ),
                );
              }
            }
          }),
        ),
      );
    }

    // "Share" — download to temp then share the file itself
    items.add(
      PopupMenuItem(
        child: row(Icons.share, context.commanderTr("Share{0}", [''])),
        onTap: () => Future.delayed(Duration.zero, () async {
          if (!context.mounted) {
            return;
          }
          // Show loading snackbar
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Row(
                children: [
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      context.commanderTr("Preparing file for sharing..."),
                    ),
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
              if (!context.mounted) {
                return;
              }
              ScaffoldMessenger.of(context).hideCurrentSnackBar();
              await Share.shareXFiles([XFile(spool.path)]);
            } finally {
              await spool.close();
            }
          } catch (e) {
            _log.warn('operation failed', e);
            if (context.mounted) {
              ScaffoldMessenger.of(context).hideCurrentSnackBar();
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(context.commanderTr("Share failed: {0}", [e])),
                ),
              );
            }
          }
        }),
      ),
    );
  }

  items.section = _MenuSection.clipboard;
  // Menus and keyboard shortcuts share the captured clipboard flow.
  items.addAll([
    PopupMenuItem(
      child: row(
        Icons.content_copy,
        context.commanderTr("Copy files to clipboard"),
        action: ShortcutAction.copy,
      ),
      onTap: () => Future<void>.delayed(Duration.zero, () async {
        if (context.mounted) {
          await copyFilesToClipboard(context, ref, side, items: files);
        }
      }),
    ),
    PopupMenuItem(
      child: row(
        Icons.content_cut,
        context.commanderTr("Cut files to clipboard"),
        action: ShortcutAction.cut,
      ),
      onTap: () => Future<void>.delayed(Duration.zero, () async {
        if (context.mounted) {
          await copyFilesToClipboard(
            context,
            ref,
            side,
            cut: true,
            items: files,
          );
        }
      }),
    ),
    PopupMenuItem(
      child: row(
        Icons.content_paste,
        context.commanderTr("Paste files with options…"),
        action: ShortcutAction.paste,
      ),
      onTap: () => Future<void>.delayed(Duration.zero, () async {
        if (context.mounted) {
          await pasteFilesFromClipboard(context, ref, side);
        }
      }),
    ),
  ]);

  items.section = _MenuSection.transfer;
  // Copy to... / Download (web local)
  if (kIsWeb && origin.source is LocalPanelSource) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.download,
          context.commanderTr("Download{0}", [
            isMultiSelect ? ' (${files.length})' : '',
          ]),
        ),
        onTap: () => Future.delayed(Duration.zero, () {
          if (context.mounted) {
            _downloadFilesOnWeb(context, ref, files, origin);
          }
        }),
      ),
    );
  } else {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.content_copy,
          context.commanderTr("Copy to...{0}", [
            isMultiSelect ? ' (${files.length})' : '',
          ]),
          action: ShortcutAction.copyWithOptions,
        ),
        onTap: () => Future.delayed(Duration.zero, () {
          if (!context.mounted) {
            return;
          }
          transfer(FileOperationKind.copy);
        }),
      ),
    );
  }

  // Move to...
  items.add(
    PopupMenuItem(
      child: row(
        Icons.drive_file_move,
        context.commanderTr("Move to...{0}", [
          isMultiSelect ? ' (${files.length})' : '',
        ]),
        action: ShortcutAction.moveWithOptions,
      ),
      onTap: () => Future.delayed(Duration.zero, () {
        if (!context.mounted) {
          return;
        }
        transfer(FileOperationKind.move);
      }),
    ),
  );

  items.section = _MenuSection.manage;
  // Rename (single item only)
  if (!isMultiSelect) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.edit,
          AppLocalizations.of(context)!.rename,
          action: ShortcutAction.rename,
        ),
        onTap: () => Future.delayed(Duration.zero, () {
          if (!context.mounted) {
            return;
          }
          showRenameDialog(context, ref, side, file);
        }),
      ),
    );
  }

  // Batch rename (multi-select)
  if (isMultiSelect) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.drive_file_rename_outline,
          context.commanderTr("Batch Rename ({0})", [files.length]),
          action: ShortcutAction.multiRename,
        ),
        onTap: () => Future.delayed(Duration.zero, () {
          if (!context.mounted) {
            return;
          }
          showBatchRenameDialog(context, ref, side, files);
        }),
      ),
    );
  }

  items.section = _MenuSection.share;
  // Share link (remote, single file, provider supports sharing — non-mobile or no supportsNativeShare)
  if (remote != null && !isMultiSelect && remote.client.capabilities.sharing) {
    // On mobile with supportsNativeShare, Share Link is already shown above; avoid duplicate
    final isMobileNative =
        !kIsWeb &&
        (Platform.isAndroid || Platform.isIOS) &&
        remote.client.capabilities.nativeShare;
    if (!isMobileNative) {
      items.add(
        PopupMenuItem(
          child: row(Icons.link, AppLocalizations.of(context)!.shareLink),
          onTap: () => Future.delayed(Duration.zero, () {
            if (!context.mounted) {
              return;
            }
            showShareLinkDialog(context, ref, file, sourceOrigin: origin);
          }),
        ),
      );
    }
  }

  // Version history (remote, single file, provider supports versioning)
  if (remote != null &&
      !isMultiSelect &&
      !isSingleFolder &&
      remote.client.capabilities.versioning) {
    items.add(
      PopupMenuItem(
        child: row(Icons.history, context.commanderTr("Version History")),
        onTap: () => Future.delayed(Duration.zero, () {
          if (!context.mounted) {
            return;
          }
          showVersionHistoryDialog(context, ref, file, sourceOrigin: origin);
        }),
      ),
    );
  }

  items.section = _MenuSection.properties;
  items.add(
    PopupMenuItem(
      child: row(Icons.tune, context.commanderTr("Change attributes…")),
      onTap: () => Future.delayed(Duration.zero, () {
        if (context.mounted) {
          showFileAttributesDialog(
            context,
            ref,
            side,
            files,
            sourceOrigin: origin,
          );
        }
      }),
    ),
  );

  // Permissions (SFTP only, single file)
  if (!isMultiSelect && remote != null) {
    if (remote.client is SFTPClientAdapter) {
      items.add(
        PopupMenuItem(
          child: row(Icons.security, context.commanderTr("Permissions")),
          onTap: () => Future.delayed(Duration.zero, () {
            if (!context.mounted) {
              return;
            }
            showPermissionsDialog(context, ref, file, sourceOrigin: origin);
          }),
        ),
      );
    }
  }

  items.section = _MenuSection.archive;
  if (origin.source is LocalPanelSource &&
      isArchiveZipRecoverySelection(files)) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.healing_outlined,
          archiveZipRecoveryText(context, 'Recover ZIP to new file…'),
        ),
        onTap: () => Future<void>.delayed(Duration.zero, () async {
          if (context.mounted) {
            await showArchiveZipRecoveryForSelection(
              context,
              ref,
              side: side,
              files: files,
              sourceOrigin: origin,
            );
          }
        }),
      ),
    );
  }

  if (origin.source is LocalPanelSource &&
      isArchivePngCarvingSelection(files)) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.image_search_outlined,
          archivePngCarvingText(context, 'Recover PNG images to ZIP…'),
        ),
        onTap: () => Future<void>.delayed(Duration.zero, () async {
          if (context.mounted) {
            await showArchivePngCarvingForSelection(
              context,
              ref,
              side: side,
              files: files,
              sourceOrigin: origin,
            );
          }
        }),
      ),
    );
  }

  if (files.isNotEmpty &&
      files.every(
        (selected) =>
            !selected.isFolder &&
            selected.isSymlink != true &&
            ArchiveService.isArchive(selected.name),
      )) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.fact_check_outlined,
          archiveBatchIntegrityText(context, 'Test selected archives'),
          action: ShortcutAction.testArchives,
        ),
        onTap: () => Future<void>.delayed(Duration.zero, () async {
          if (context.mounted) {
            await showArchiveBatchIntegrityForSelection(
              context,
              ref,
              side: side,
              files: files,
              sourceOrigin: origin,
            );
          }
        }),
      ),
    );
    if (!kIsWeb) {
      items.add(
        PopupMenuItem(
          child: row(
            Icons.drive_folder_upload_outlined,
            archiveBatchExtractionText(context, 'Extract selected archives'),
            action: ShortcutAction.unpackFiles,
          ),
          onTap: () => Future<void>.delayed(Duration.zero, () async {
            if (context.mounted) {
              await showArchiveBatchExtractionForSelection(
                context,
                ref,
                side: side,
                files: files,
                sourceOrigin: origin,
              );
            }
          }),
        ),
      );
    }
  }

  if (!isMultiSelect && !file.isFolder && ArchiveService.isArchive(file.name)) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.archive_outlined,
          context.commanderTr("Manage archive…"),
        ),
        onTap: () => Future<void>.delayed(Duration.zero, () async {
          if (context.mounted) {
            await showArchiveWorkspaceDialog(context, ref, side, file);
          }
        }),
      ),
    );
  }

  if (!isMultiSelect &&
      !file.isFolder &&
      file.isSymlink != true &&
      file.path != null &&
      (origin.source is LocalPanelSource ||
          origin.source is RemotePanelSource)) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.transform,
          FileConversionStrings(context).text('Encode / decode file…'),
        ),
        onTap: () => Future<void>.delayed(Duration.zero, () async {
          if (context.mounted) {
            await showFileConversionDialog(
              context,
              ref,
              side,
              file,
              sourceOrigin: origin,
            );
          }
        }),
      ),
    );
  }

  items.section = _MenuSection.archive;
  // Archive operations (local files only, not on web)
  if (native) {
    // Browse archive: show for single archive file
    if (!isMultiSelect &&
        ArchiveService.isArchive(file.name) &&
        file.path != null) {
      items.add(
        PopupMenuItem(
          child: row(
            Icons.folder_zip,
            AppLocalizations.of(context)!.browseArchive,
          ),
          onTap: () => Future.delayed(Duration.zero, () {
            if (current()) {
              ref.read(panelProvider(side)).enterArchive(file);
            }
          }),
        ),
      );
    }
    // Extract: show for single archive file
    if (!isMultiSelect &&
        ArchiveService.isArchive(file.name) &&
        file.path != null) {
      items.add(
        PopupMenuItem(
          child: row(
            Icons.unarchive,
            AppLocalizations.of(context)!.extractHere,
          ),
          onTap: () => Future.delayed(Duration.zero, () async {
            try {
              final dir = p.dirname(file.path!);
              await withNativeFileAction(ref, origin, [
                dir,
              ], () => ArchiveService.extractArchive(file.path!, dir));
              ref.read(panelProvider(side)).refresh();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      context.commanderTr("Archive extracted successfully"),
                    ),
                  ),
                );
              }
            } catch (e) {
              _log.warn('operation failed', e);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      context.commanderTr("Extract failed: {0}", [e]),
                    ),
                  ),
                );
              }
            }
          }),
        ),
      );
    }

    if (files.isNotEmpty && files.every((file) => file.path != null)) {
      for (final (format, label) in <(ArchiveCreationFormat, String)>[
        (ArchiveCreationFormat.zip, 'Compress to ZIP'),
        (ArchiveCreationFormat.sevenZip, 'Compress to 7z'),
      ]) {
        items.add(
          PopupMenuItem(
            child: row(Icons.folder_zip, archiveCreationText(context, label)),
            onTap: () => Future<void>.delayed(Duration.zero, () async {
              if (context.mounted) {
                await showArchiveCreationDialog(
                  context,
                  ref,
                  side,
                  files,
                  sourceOrigin: origin,
                  initialFormat: format,
                  autoStart: true,
                );
              }
            }),
          ),
        );
      }
      items.add(
        PopupMenuItem(
          child: row(
            Icons.archive,
            archiveCreationText(context, 'Create archive…'),
            action: ShortcutAction.packFiles,
          ),
          onTap: () => Future<void>.delayed(Duration.zero, () async {
            if (context.mounted) {
              await showArchiveCreationDialog(
                context,
                ref,
                side,
                files,
                sourceOrigin: origin,
              );
            }
          }),
        ),
      );
    }
  }

  items.section = _MenuSection.properties;
  // Reveal in Finder / Explorer (local files only)
  if (native && file.path != null) {
    final revealLabel = Platform.isMacOS
        ? context.commanderTr("Reveal in Finder")
        : Platform.isWindows
        ? context.commanderTr("Show in Explorer")
        : context.commanderTr("Open containing folder");
    items.add(
      PopupMenuItem(
        child: row(Icons.folder_open, revealLabel),
        onTap: () async {
          try {
            requireCurrentOrigin(origin);
            final dir = file.isFolder ? file.path! : p.dirname(file.path!);
            await launchUrl(
              Uri.file(dir),
              mode: LaunchMode.externalApplication,
            );
          } catch (e) {
            _log.warn('operation failed', e);
          }
        },
      ),
    );
  }

  // Properties / Info
  if (!isMultiSelect) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.info_outline,
          AppLocalizations.of(context)!.properties,
          hint: 'Alt+Enter',
        ),
        onTap: () => Future.delayed(Duration.zero, () {
          if (!context.mounted) {
            return;
          }
          _showPropertiesDialog(context, file);
        }),
      ),
    );
  }

  // Folder measurements use the same captured-source scanner on every backend.
  if (isSingleFolder &&
      file.isSymlink != true &&
      file.path != null &&
      (origin.source is LocalPanelSource ||
          origin.source is RemotePanelSource)) {
    if (panel.folderSizeFor(file)?.isActive == true) {
      items.add(
        PopupMenuItem(
          child: row(
            Icons.stop_circle_outlined,
            StorageAnalyzerStrings(context).text('cancel'),
          ),
          onTap: () => panel.cancelFolderSize(file),
        ),
      );
    }
    items.add(
      PopupMenuItem(
        child: row(
          Icons.data_usage,
          context.commanderTr("Calculate Size"),
          action: ShortcutAction.calculateOccupiedSpace,
        ),
        onTap: () => Future.delayed(Duration.zero, () {
          if (!context.mounted) {
            return;
          }
          if (current()) {
            unawaited(showFolderSizeDialog(context, ref, file, origin));
          }
        }),
      ),
    );
  }

  items.section = _MenuSection.clipboard;
  // Copy names / paths to clipboard
  items.add(
    PopupMenuItem(
      child: row(
        Icons.content_copy,
        context.commanderTr("Copy name(s)"),
        hint: 'Ctrl+Shift+X',
      ),
      onTap: () {
        copyFileNamesOrPaths(files, currentPath: currentPath, namesOnly: true);
      },
    ),
  );
  items.add(
    PopupMenuItem(
      child: row(
        Icons.link,
        context.commanderTr("Copy path(s)"),
        hint: 'Ctrl+Shift+C',
      ),
      onTap: () {
        copyFileNamesOrPaths(files, currentPath: currentPath, namesOnly: false);
      },
    ),
  );

  items.section = _MenuSection.tools;
  // Integrity tools route through the storage account that produced each row.
  if (!panel.isInArchive &&
      files.every((entry) => !entry.isFolder && entry.path != null)) {
    PopupMenuItem<void> integrityCommand(
      String label,
      IconData icon,
      Future<void> Function() action,
    ) => PopupMenuItem<void>(
      child: Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text(context.commanderTr(label))),
        ],
      ),
      onTap: () => Future<void>.delayed(Duration.zero, () async {
        if (context.mounted) {
          await action();
        }
      }),
    );
    items.add(
      integrityCommand(
        'Checksums…',
        Icons.fingerprint,
        () => showChecksumToolsDialog(context, ref, side, files),
      ),
    );
    items.add(
      integrityCommand(
        'Split/combine recovery…',
        Icons.restore,
        () => showIntegrityRecoveryDialog(context, ref),
      ),
    );
    if (files.every((entry) => isChecksumManifest(entry.name))) {
      items.add(
        integrityCommand(
          'Verify checksum file',
          Icons.verified,
          () => showChecksumToolsDialog(
            context,
            ref,
            side,
            files,
            verifyInitially: true,
          ),
        ),
      );
    }
    if (files.length == 1) {
      items.add(
        integrityCommand(
          'Split file with integrity manifest…',
          Icons.call_split,
          () => showSplitFileDialog(context, ref, side, files.single),
        ),
      );
    }
    if (files.every((entry) => isSplitPartOrManifest(entry.name))) {
      items.add(
        integrityCommand(
          'Verify and combine parts…',
          Icons.merge_type,
          () => showCombinePartsDialog(context, ref, side, files),
        ),
      );
    }
  }

  items.section = _MenuSection.manage;
  // Native symbolic and hard links require a captured local file.
  if (native && !isMultiSelect) {
    if (!kIsWeb &&
        (Platform.isMacOS || Platform.isLinux || Platform.isWindows)) {
      items.add(
        PopupMenuItem(
          child: row(Icons.link, context.commanderTr("Create Link...")),
          onTap: () => Future.delayed(Duration.zero, () {
            if (!context.mounted) {
              return;
            }
            _showCreateLinkDialog(context, ref, side, file, origin);
          }),
        ),
      );
    }
  }

  items.section = _MenuSection.danger;
  // Secure wipe (local files, desktop only)
  if (native && (Platform.isMacOS || Platform.isLinux || Platform.isWindows)) {
    items.add(
      PopupMenuItem(
        child: row(
          Icons.delete_forever,
          context.commanderTr("Secure Wipe{0}", [
            isMultiSelect ? ' (${files.length})' : '',
          ]),
          danger: true,
        ),
        onTap: () => Future.delayed(Duration.zero, () {
          if (!context.mounted) {
            return;
          }
          _showSecureWipeDialog(context, ref, side, files, origin);
        }),
      ),
    );
  }

  // Delete
  items.section = _MenuSection.manage;
  items.add(
    PopupMenuItem(
      child: row(
        Icons.delete,
        context.commanderTr("Delete{0}", [
          isMultiSelect ? ' (${files.length})' : '',
        ]),
        danger: true,
        action: ShortcutAction.delete,
      ),
      onTap: () => Future.delayed(Duration.zero, () {
        if (!context.mounted) {
          return;
        }
        confirmDelete(context, ref, side, files);
      }),
    ),
  );

  items.section = _MenuSection.extensions;
  items.addAll(buildCommandExtensionMenuItems(context, ref, side, files));

  showMenu(
    popUpAnimationStyle: AnimationStyle.noAnimation,
    context: context,
    position: RelativeRect.fromLTRB(
      position.dx,
      position.dy,
      position.dx + 1,
      position.dy + 1,
    ),
    items: items.build(),
  ).whenComplete(() {
    externalComparison?.menuClosed();
    externalEditing?.menuClosed();
  });
}

Future<void> showRenameDialog(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  FileItem file,
) async {
  await showCapturedRenameDialog(context, ref.read(panelProvider(side)), file);
}

/// Download local files on web via browser download.
Future<void> _downloadFilesOnWeb(
  BuildContext context,
  WidgetRef ref,
  List<FileItem> files,
  PanelFileOrigin origin,
) async {
  if (!kIsWeb) {
    return;
  }
  try {
    requireCurrentOrigin(origin);
    if (origin.source is! LocalPanelSource) {
      throw StateError('The original browser folder is unavailable.');
    }
    final backend = fileOperationBackend(
      source: origin.source,
      local: ref.read(localFileServiceProvider),
      isCurrent: () => origin.isCurrent,
    );
    for (final file in files) {
      if (file.isFolder) {
        continue;
      }
      final current = await backend.stat(requireFilePath(file));
      if (current == null || current.isFolder) {
        throw StateError('The original file is unavailable.');
      }
      // The browser Blob fallback necessarily buffers. Larger files use the
      // ordinary Copy dialog and its streaming destination instead.
      final bytes = await readFileBytesBounded(
        backend,
        current,
        maxBytes: 64 * 1024 * 1024,
      );
      requireCurrentOrigin(origin);
      _triggerBrowserDownload(bytes, file.name);
    }
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$error')));
    }
  }
}

/// Trigger a browser download for [bytes] with the given [filename].
void _triggerBrowserDownload(Uint8List bytes, String filename) {
  // Use universal_html for cross-platform web download.
  final blob = html.Blob([bytes]);
  final url = html.Url.createObjectUrlFromBlob(blob);
  // ignore: unused_local_variable
  final anchor = html.AnchorElement(href: url)
    ..setAttribute('download', filename)
    ..click();
  html.Url.revokeObjectUrl(url);
}

void _showCopyDialog(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  List<FileItem> files,
) {
  showFileOperationDialog(
    context,
    ref,
    side,
    files,
    kind: FileOperationKind.copy,
  );
}

void _showMoveDialog(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  List<FileItem> files,
) {
  showQuickFileOperation(
    context,
    ref,
    side,
    files,
    kind: FileOperationKind.move,
  );
}

void showCopyDialog(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  List<FileItem> files,
) {
  _showCopyDialog(context, ref, side, files);
}

void showMoveDialog(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  List<FileItem> files,
) {
  _showMoveDialog(context, ref, side, files);
}

void confirmDelete(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  List<FileItem> files,
) {
  showFileDeleteDialog(context, ref, side, files);
}

void _showPropertiesDialog(BuildContext context, FileItem file) =>
    showPropertiesDialog(context, file);

/// Public entry point — also callable from keyboard shortcuts (Ctrl+I).
void showPropertiesDialog(BuildContext context, FileItem file) {
  showDialog(
    context: context,
    builder: (context) => _PropertiesDialog(file: file),
  );
}

class _PropertiesDialog extends ConsumerStatefulWidget {
  final FileItem file;
  const _PropertiesDialog({required this.file});

  @override
  ConsumerState<_PropertiesDialog> createState() => _PropertiesDialogState();
}

class _PropertiesDialogState extends ConsumerState<_PropertiesDialog> {
  FileStat? _stat;
  String? _md5;
  bool _computingMd5 = false;
  PanelFileOrigin? _origin;

  @override
  void initState() {
    super.initState();
    final origins = [
      for (final side in PanelSide.values)
        ref.read(panelProvider(side)).originForOperation(widget.file),
    ].whereType<PanelFileOrigin>().toList();
    if (origins.map((origin) => origin.storageId).toSet().length == 1) {
      _origin = origins.first;
    }
    _loadStat();
  }

  Future<void> _loadStat() async {
    if (_origin?.isCurrent == true &&
        _origin!.source.isLocal &&
        widget.file.path != null &&
        !kIsWeb) {
      try {
        final stat = await FileStat.stat(widget.file.path!);
        if (mounted && _origin?.isCurrent == true) {
          setState(() => _stat = stat);
        }
      } catch (e) {
        _log.warn('initState failed', e);
      }
    }
  }

  String _modeString(int mode) {
    final bits = mode & 0x1FF;
    final chars = <String>[];
    for (final shift in [6, 3, 0]) {
      final seg = (bits >> shift) & 7;
      chars.add((seg & 4) != 0 ? 'r' : '-');
      chars.add((seg & 2) != 0 ? 'w' : '-');
      chars.add((seg & 1) != 0 ? 'x' : '-');
    }
    return chars.join();
  }

  Future<void> _computeMd5() async {
    if (widget.file.path == null) {
      return;
    }
    setState(() => _computingMd5 = true);
    try {
      final origin = _origin;
      if (origin == null || !origin.isCurrent) {
        throw StateError('The original file source is unavailable.');
      }
      final backend = fileOperationBackend(
        source: origin.source,
        local: ref.read(localFileServiceProvider),
        isCurrent: () => mounted && origin.isCurrent,
      );
      final hash = await ChecksumService.hashFile(
        backend,
        widget.file,
        ChecksumAlgorithm.md5,
        isCancelled: () => !mounted,
      );
      if (mounted) {
        setState(() {
          _md5 = hash;
          _computingMd5 = false;
        });
      }
    } catch (e) {
      _log.warn('operation failed', e);
      if (mounted) {
        setState(() {
          _md5 = FileOperationsStrings(context).value('failed', e);
          _computingMd5 = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final file = widget.file;
    final canRead = _origin?.isCurrent == true && file.path != null;
    final mimeType = file.isFolder
        ? context.commanderTr("Directory")
        : file.extension.isNotEmpty
        ? context.commanderTr("File ({0})", [file.extension.toUpperCase()])
        : context.commanderTr("File");

    return AlertDialog(
      title: Row(
        children: [
          Icon(
            file.isSymlink == true
                ? Icons.link
                : file.isFolder
                ? Icons.folder
                : Icons.insert_drive_file,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(file.name, overflow: TextOverflow.ellipsis)),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _propertyRow(context, context.commanderTr("Type"), mimeType),
            if (file.isSymlink == true && file.symlinkTarget != null)
              _propertyRow(
                context,
                context.commanderTr("→ Target"),
                file.symlinkTarget!,
                mono: true,
              ),
            if (file.size != null)
              _propertyRow(
                context,
                context.commanderTr("Size"),
                context.commanderTr("{0} ({1} bytes)", [
                  formatBytes(file.size!),
                  file.size,
                ]),
              ),
            if (file.path != null)
              _propertyRow(
                context,
                context.commanderTr("Path"),
                file.path!,
                mono: true,
              ),
            if (file.uuid != null)
              _propertyRow(
                context,
                context.commanderTr("UUID"),
                file.uuid!,
                mono: true,
              ),
            if (file.updatedAt != null)
              _propertyRow(
                context,
                context.commanderTr("Modified"),
                formatDateFull(file.updatedAt!),
              ),
            if (_stat != null) ...[
              _propertyRow(
                context,
                context.commanderTr("Metadata changed"),
                formatDateFull(_stat!.changed),
              ),
              _propertyRow(
                context,
                context.commanderTr("Accessed"),
                formatDateFull(_stat!.accessed),
              ),
              if (!kIsWeb && !Platform.isWindows)
                _propertyRow(
                  context,
                  context.commanderTr("Permissions"),
                  _modeString(_stat!.mode),
                  mono: true,
                ),
            ],
            if (file.metadata != null)
              ...file.metadata!.entries.map(
                (e) => _propertyRow(context, e.key, '${e.value}', mono: true),
              ),
            // Hashing stays bound to the original verified local or cloud source.
            if (canRead && !file.isFolder) ...[
              const Divider(),
              if (_md5 != null)
                _propertyRow(
                  context,
                  context.commanderTr("MD5"),
                  _md5!,
                  mono: true,
                )
              else
                TextButton.icon(
                  onPressed: _computingMd5 ? null : _computeMd5,
                  icon: _computingMd5
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.fingerprint, size: 16),
                  label: Text(context.commanderTr("Compute MD5")),
                ),
            ],
          ],
        ),
      ),
      actions: [
        if (_origin?.isCurrent == true)
          TextButton.icon(
            icon: const Icon(Icons.tune),
            label: Text(context.commanderTr("Change attributes…")),
            onPressed: () async {
              await showFileAttributesDialog(
                context,
                ref,
                ref.read(activePanelProvider),
                [file],
                sourceOrigin: _origin,
              );
              if (mounted) await _loadStat();
            },
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.commanderTr("Close")),
        ),
      ],
    );
  }
}

Widget _propertyRow(
  BuildContext context,
  String label,
  String value, {
  bool mono = false,
}) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.labelMedium
              ?.copyWith(color: Theme.of(context).colorScheme.primary),
        ),
        const SizedBox(height: 4),
        SelectableText(
          value,
          textDirection: mono ? TextDirection.ltr : null,
          style: TextStyle(
            fontFamily: mono ? 'monospace' : null,
            fontSize: mono ? 12 : null,
          ),
        ),
      ],
    ),
  );
}

void _showCreateLinkDialog(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  FileItem file,
  PanelFileOrigin origin,
) => showCreateLinkDialog(context, ref, side, file, origin);

/// [linkPath] pre-fills the link location (Ctrl+Shift+F5 uses the other pane).
void showCreateLinkDialog(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  FileItem file,
  PanelFileOrigin origin, {
  String? linkPath,
  VoidCallback? onCreated,
}) {
  showDialog(
    context: context,
    builder: (_) => DialogTextController(
      initialText: linkPath ?? (file.path != null ? '${file.path!}_link' : ''),
      builder: (context, controller) {
        bool isSymlink = true;
        return StatefulBuilder(
          builder: (context, setState) => AlertDialog(
            title: Text(context.commanderTr("Create Link")),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(context.commanderTr("Target: {0}", [file.name])),
                const SizedBox(height: 16),
                SegmentedButton<bool>(
                  segments: [
                    ButtonSegment(
                      value: true,
                      label: Text(context.commanderTr("Symlink")),
                    ),
                    ButtonSegment(
                      value: false,
                      label: Text(context.commanderTr("Hard Link")),
                    ),
                  ],
                  selected: {isSymlink},
                  onSelectionChanged: (v) =>
                      setState(() => isSymlink = v.first),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: controller,
                  decoration: InputDecoration(
                    labelText: context.commanderTr("Link path"),
                    border: const OutlineInputBorder(),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(AppLocalizations.of(context)!.cancel),
              ),
              ElevatedButton(
                onPressed: () async {
                  Navigator.pop(context);
                  try {
                    final target = requireFilePath(file);
                    final linkPath = controller.text.trim();
                    if (!p.isAbsolute(linkPath) || linkPath == target) {
                      throw ArgumentError(
                        'Choose a different absolute link path.',
                      );
                    }
                    await withNativeFileAction(
                      ref,
                      origin,
                      [target, p.dirname(linkPath)],
                      () async {
                        if (isSymlink) {
                          await LinkService.createSymlink(target, linkPath);
                        } else {
                          await LinkService.createHardlink(target, linkPath);
                        }
                      },
                    );
                    ref.read(panelProvider(side)).refresh();
                    onCreated?.call();
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            context.commanderTr("{0} created", [
                              isSymlink
                                  ? context.commanderTr("Symlink")
                                  : context.commanderTr("Hard Link"),
                            ]),
                          ),
                        ),
                      );
                    }
                  } catch (e) {
                    _log.warn('operation failed', e);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            context.commanderTr("Link creation failed: {0}", [
                              e,
                            ]),
                          ),
                        ),
                      );
                    }
                  }
                },
                child: Text(context.commanderTr("Create")),
              ),
            ],
          ),
        );
      },
    ),
  );
}

void _showSecureWipeDialog(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  List<FileItem> files,
  PanelFileOrigin origin,
) {
  int passes = 3;

  showDialog(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        icon: Icon(
          Icons.warning,
          color: Theme.of(context).colorScheme.error,
          size: 48,
        ),
        title: Text(context.commanderTr("Secure Wipe")),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              context.commanderTr(
                "This will overwrite {0} item(s) with random data before deletion. This cannot be undone.",
                [files.length],
              ),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<int>(
              initialValue: passes,
              decoration: InputDecoration(
                labelText: context.commanderTr("Overwrite passes"),
                border: const OutlineInputBorder(),
              ),
              items: [
                DropdownMenuItem(
                  value: 1,
                  child: Text(context.commanderTr("1 pass")),
                ),
                DropdownMenuItem(
                  value: 3,
                  child: Text(context.commanderTr("3 passes")),
                ),
                DropdownMenuItem(
                  value: 7,
                  child: Text(context.commanderTr("7 passes")),
                ),
              ],
              onChanged: (v) => setState(() => passes = v!),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(AppLocalizations.of(context)!.cancel),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () async {
              Navigator.pop(context);
              try {
                for (final file in files) {
                  if (file.path == null) {
                    continue;
                  }
                  await withNativeFileAction(
                    ref,
                    origin,
                    [file.path!],
                    () async {
                      if (file.isFolder) {
                        await SecureWipeService.secureWipeDirectory(
                          file.path!,
                          passes: passes,
                        );
                      } else {
                        await SecureWipeService.secureWipe(
                          file.path!,
                          passes: passes,
                        );
                      }
                    },
                  );
                }
                ref.read(panelProvider(side)).refresh();
                ref.read(panelProvider(side)).clearSelection();
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        context.commanderTr("Secure wipe completed"),
                      ),
                    ),
                  );
                }
              } catch (e) {
                _log.warn('operation failed', e);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        context.commanderTr("Secure wipe failed: {0}", [e]),
                      ),
                    ),
                  );
                }
              }
            },
            child: Text(context.commanderTr("Wipe")),
          ),
        ],
      ),
    ),
  );
}

// showSearchDialog, showFindDialog, showSearchResultsDialog moved to search_dialogs.dart

/// DC-15: Compare local file MD5 against a remote file's size (or MD5 if downloadable).
void _verifyAgainstRemote(
  BuildContext context,
  WidgetRef ref,
  FileItem localFile,
  FileItem remoteFile,
) {
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => FutureBuilder<Map<String, dynamic>>(
      future: _computeVerification(localFile, remoteFile, ref),
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return AlertDialog(
            content: Row(
              children: [
                const CircularProgressIndicator(),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(context.commanderTr("Computing checksum…")),
                ),
              ],
            ),
          );
        }
        if (snap.error != null) {
          return AlertDialog(
            title: Text(context.commanderTr("Verify failed")),
            content: Text('${snap.error}'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(context.commanderTr("OK")),
              ),
            ],
          );
        }
        final data = snap.data!;
        final localMd5 = data['localMd5'] as String;
        final remoteMd5 = data['remoteMd5'] as String?;
        final localSize = data['localSize'] as int;
        final remoteSize = data['remoteSize'] as int?;
        final sizeMatch = remoteSize == null || localSize == remoteSize;
        final md5Match = remoteMd5 == null || localMd5 == remoteMd5;
        final allOk = sizeMatch && md5Match;

        return AlertDialog(
          title: Row(
            children: [
              Icon(
                allOk ? Icons.check_circle : Icons.warning,
                color: allOk ? Colors.green : Colors.orange,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  allOk
                      ? context.commanderTr("Files match")
                      : context.commanderTr("Possible mismatch"),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.commanderTr("Left: {0}", [formatBytes(localSize)]),
                style: const TextStyle(fontSize: 13),
              ),
              if (remoteSize != null)
                Text(
                  context.commanderTr("Right: {0}", [formatBytes(remoteSize)]),
                  style: TextStyle(
                    fontSize: 13,
                    color: sizeMatch ? null : Colors.red,
                  ),
                ),
              const SizedBox(height: 8),
              Text(
                context.commanderTr("MD5: {0}…", [localMd5.substring(0, 12)]),
                style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
              ),
              if (remoteMd5 != null)
                Text(
                  context.commanderTr("Right MD5: {0}…", [
                    remoteMd5.substring(0, 12),
                  ]),
                  style: TextStyle(
                    fontSize: 12,
                    fontFamily: 'monospace',
                    color: md5Match ? null : Colors.red,
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(context.commanderTr("Close")),
            ),
          ],
        );
      },
    ),
  );
}

Future<Map<String, dynamic>> _computeVerification(
  FileItem localFile,
  FileItem remoteFile,
  WidgetRef ref,
) async {
  final left = ref
      .read(panelProvider(PanelSide.local))
      .originForOperation(localFile);
  final right = ref
      .read(panelProvider(PanelSide.remote))
      .originForOperation(remoteFile);
  if (left == null || right == null || !left.isCurrent || !right.isCurrent) {
    throw StateError(
      'Refresh both original sources before verifying their contents.',
    );
  }
  final local = ref.read(localFileServiceProvider);
  final leftBackend = fileOperationBackend(
    source: left.source,
    local: local,
    isCurrent: () => left.isCurrent,
  );
  final rightBackend = fileOperationBackend(
    source: right.source,
    local: local,
    isCurrent: () => right.isCurrent,
  );
  final localMd5 = await ChecksumService.hashFile(
    leftBackend,
    localFile,
    ChecksumAlgorithm.md5,
  );
  final remoteMd5 = await ChecksumService.hashFile(
    rightBackend,
    remoteFile,
    ChecksumAlgorithm.md5,
  );
  return {
    'localMd5': localMd5,
    'remoteMd5': remoteMd5,
    'localSize': (await leftBackend.stat(localFile.path!))!.size ?? 0,
    'remoteSize': (await rightBackend.stat(remoteFile.path!))!.size,
  };
}
