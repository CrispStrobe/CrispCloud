import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/widgets/file_link_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('folder symlinks and hard-linked files have distinct badges', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Row(
          children: [
            FileLinkBadge(
              file: FileItem(name: 'folder', isFolder: true, isSymlink: true),
              child: const Icon(Icons.folder),
            ),
            FileLinkBadge(
              file: FileItem(name: 'alias', isFolder: false, isHardLink: true),
              child: const Icon(Icons.insert_drive_file),
            ),
            FileLinkBadge(
              file: FileItem(name: 'plain', isFolder: false),
              child: const Icon(Icons.insert_drive_file),
            ),
          ],
        ),
      ),
    );
    expect(find.byIcon(Icons.link), findsOneWidget);
    expect(find.byIcon(Icons.join_inner), findsOneWidget);
    expect(find.byTooltip('Symlink'), findsOneWidget);
    expect(find.byTooltip('Hard link'), findsOneWidget);
  });
}
