// lib/widgets/drive_bar.dart
//
// DC-style drive/volume bar — compact row of buttons above the file list.
// On macOS: queries mounted volumes; Linux: /proc/mounts; Windows: drive letters.
// On remote panels: shows bookmarks.

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/panel_side.dart';
import '../providers/local_drives_provider.dart';
import '../providers/providers.dart';
import 'bookmark_actions.dart';
import '../l10n/file_panel_strings.dart';

export '../providers/local_drives_provider.dart';

class DriveBar extends ConsumerWidget {
  final PanelSide side;

  const DriveBar({super.key, required this.side});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (kIsWeb) return const SizedBox.shrink();

    final panel = ref.watch(panelProvider(side));
    final currentPath = panel.currentPath;
    final theme = Theme.of(context);
    final storage = bookmarkStorage(panel);
    if (storage == null) return const SizedBox.shrink();

    // Remote panel: show bookmarks
    if (!storage.isLocal) {
      final bookmarksNotifier = ref.watch(bookmarksProvider);
      final bookmarks = bookmarksNotifier.bookmarks;
      if (bookmarks.isEmpty) return const SizedBox.shrink();
      return _DriveBarRow(
        entries: bookmarks
            .map(
              (b) => DriveEntry(
                path: b.path,
                label: b.name,
                icon: Icons.bookmark,
                bookmark: b,
              ),
            )
            .toList(),
        currentPath: currentPath,
        onTap: (entry) =>
            openBookmark(context, ref, entry.bookmark!, side: side),
        theme: theme,
      );
    }

    // Local panel: show drives/volumes
    final drives = ref.watch(drivesProvider);
    return drives.when(
      loading: () => const SizedBox(height: 22),
      error: (_, __) => const SizedBox.shrink(),
      data: (entries) => _DriveBarRow(
        entries: entries,
        currentPath: currentPath,
        onTap: (entry) => panel.navigateToPath(entry.path),
        theme: theme,
      ),
    );
  }
}

class _DriveBarRow extends StatelessWidget {
  final List<DriveEntry> entries;
  final String currentPath;
  final void Function(DriveEntry) onTap;
  final ThemeData theme;

  const _DriveBarRow({
    required this.entries,
    required this.currentPath,
    required this.onTap,
    required this.theme,
  });

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) return const SizedBox.shrink();
    return Container(
      height: 22,
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        itemCount: entries.length,
        separatorBuilder: (_, __) => const SizedBox(width: 2),
        itemBuilder: (_, i) {
          final entry = entries[i];
          final isActive = currentPath.startsWith(entry.path);
          return Tooltip(
            message: entry.path,
            child: GestureDetector(
              onTap: () => onTap(entry),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: isActive
                      ? theme.colorScheme.primary
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(3),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      entry.icon,
                      size: 12,
                      color: isActive
                          ? theme.colorScheme.onPrimary
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      entry.isHome
                          ? FilePanelStrings(context).text('home')
                          : entry.label,
                      style: TextStyle(
                        fontSize: 11,
                        color: isActive
                            ? theme.colorScheme.onPrimary
                            : theme.colorScheme.onSurfaceVariant,
                        fontWeight: isActive
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
