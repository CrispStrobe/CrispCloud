import 'package:flutter/material.dart';

import '../l10n/file_operations_strings.dart';
import '../models/file_item.dart';

class FileLinkBadge extends StatelessWidget {
  const FileLinkBadge({
    super.key,
    required this.file,
    required this.child,
    this.size = 14,
  });

  final FileItem file;
  final Widget child;
  final double size;

  @override
  Widget build(BuildContext context) {
    final symlink = file.isSymlink == true;
    if (!symlink && !file.isHardLink) return child;
    final colors = Theme.of(context).colorScheme;
    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.passthrough,
      children: [
        child,
        PositionedDirectional(
          bottom: 0,
          end: 0,
          child: Tooltip(
            message: FileOperationsStrings(context)
                .text(symlink ? 'symlink' : 'hardlink'),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(
                symlink ? Icons.link : Icons.join_inner,
                size: size,
                color: colors.onSecondaryContainer,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
