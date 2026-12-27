// widgets/file_selection_bar.dart

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../models/file_item.dart';
import '../models/panel_side.dart';
import '../providers/providers.dart';
import '../utils/formatters.dart' show formatBytes;
import '../services/file_operation_service.dart';
import 'file_operation_dialog.dart';
import 'file_operation_quick_start.dart';
import 'file_context_menu.dart'
    show showCopyDialog, showMoveDialog, confirmDelete;

class FileSelectionBar extends ConsumerWidget {
  final PanelSide side;
  final Set<FileItem> selection;

  const FileSelectionBar({
    super.key,
    required this.side,
    required this.selection,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final panel = ref.watch(panelProvider(side));
    final otherSide = side == PanelSide.local
        ? PanelSide.remote
        : PanelSide.local;
    final target = ref.watch(panelProvider(otherSide));
    final review = panel.showingSearchResults || panel.isFlatView;
    final source = panel.directorySource;
    final destination = target.directorySource;
    final canCopy =
        (review || panel.hasVerifiedDirectoryListing) &&
        target.hasVerifiedDirectoryListing;

    final totalSize = selection.fold<int>(
      0,
      (sum, file) => sum + (file.size ?? 0),
    );
    final files = selection.toList();
    final theme = Theme.of(context);
    final strings =
        AppLocalizations.of(context) ??
        lookupAppLocalizations(const Locale('en'));

    Widget responsiveButton({
      required IconData icon,
      required String label,
      required String tooltip,
      required VoidCallback onPressed,
      required bool showLabel,
    }) {
      if (showLabel) {
        return TextButton.icon(
          icon: Icon(icon, size: 18),
          label: Text(label),
          onPressed: onPressed,
          style: TextButton.styleFrom(
            foregroundColor: theme.colorScheme.onSecondaryContainer,
          ),
        );
      } else {
        return IconButton(
          icon: Icon(icon, size: 20),
          tooltip: tooltip,
          color: theme.colorScheme.onSecondaryContainer,
          onPressed: onPressed,
        );
      }
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      color: theme.colorScheme.secondaryContainer,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final bool showLabels = MediaQuery.of(context).size.width > 600;
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.check_circle,
                  size: 20,
                  color: theme.colorScheme.onSecondaryContainer,
                ),
                const SizedBox(width: 8),
                Text(
                  strings.nSelected(selection.length),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: theme.colorScheme.onSecondaryContainer,
                  ),
                ),
                if (totalSize > 0) ...[
                  const SizedBox(width: 8),
                  Text(
                    '• ${formatBytes(totalSize)}',
                    style: TextStyle(
                      color: theme.colorScheme.onSecondaryContainer,
                    ),
                  ),
                ],
                const SizedBox(width: 16),

                if (canCopy &&
                    destination != null &&
                    (review ||
                        (source != null &&
                            source.isLocal != destination.isLocal)))
                  responsiveButton(
                    icon: destination.isLocal ? Icons.download : Icons.upload,
                    label: destination.isLocal
                        ? strings.download
                        : strings.upload,
                    tooltip: destination.isLocal
                        ? strings.download
                        : strings.upload,
                    showLabel: showLabels,
                    onPressed: () => review
                        ? showFileOperationDialog(
                            context,
                            ref,
                            side,
                            files,
                            kind: FileOperationKind.copy,
                          )
                        : startFileOperationDirect(
                            context,
                            ref,
                            side,
                            files,
                            kind: FileOperationKind.copy,
                          ),
                  ),

                const SizedBox(width: 8),

                IconButton(
                  icon: const Icon(Icons.content_copy, size: 20),
                  tooltip: AppLocalizations.of(context)!.copyTo,
                  color: theme.colorScheme.onSecondaryContainer,
                  onPressed: () => panel.showingSearchResults
                      ? showFileOperationDialog(
                          context,
                          ref,
                          side,
                          files,
                          kind: FileOperationKind.copy,
                        )
                      : showCopyDialog(context, ref, side, files),
                ),
                IconButton(
                  icon: const Icon(Icons.drive_file_move, size: 20),
                  tooltip: AppLocalizations.of(context)!.moveTo,
                  color: theme.colorScheme.onSecondaryContainer,
                  onPressed: () => panel.showingSearchResults
                      ? showFileOperationDialog(
                          context,
                          ref,
                          side,
                          files,
                          kind: FileOperationKind.move,
                        )
                      : showMoveDialog(context, ref, side, files),
                ),
                IconButton(
                  icon: const Icon(Icons.delete, size: 20),
                  tooltip: AppLocalizations.of(context)!.delete,
                  color: theme.colorScheme.onSecondaryContainer,
                  onPressed: () => confirmDelete(context, ref, side, files),
                ),

                const SizedBox(width: 16),
                responsiveButton(
                  icon: Icons.clear,
                  label: strings.clear,
                  tooltip: strings.clearSelection,
                  showLabel: showLabels,
                  onPressed: () => panel.clearSelection(),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
