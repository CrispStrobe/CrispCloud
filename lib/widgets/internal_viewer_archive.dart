part of 'internal_viewer_dialog.dart';

extension _ViewerArchiveList on _InternalViewerDialogState {
  Widget _buildArchiveList(ThemeData theme) {
    final files = _archiveMembers;
    if (files == null) {
      return Center(
        child: Text(
          context.commanderTr("Opening archive…"),
          style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
        ),
      );
    }
    final list = files.isEmpty
        ? _messagePane(
            InternalViewerStrings(context).text('emptyArchive'),
            theme,
          )
        : ListView.builder(
            controller: _vScroll,
            itemCount: files.length,
            itemBuilder: (context, index) {
              final member = files[index];
              final isFile = member.isFile;
              return ListTile(
                dense: true,
                leading: Icon(
                  isFile
                      ? Icons.insert_drive_file_outlined
                      : Icons.folder_outlined,
                  size: 18,
                ),
                title: Row(
                  children: [
                    Expanded(
                      child: Text(
                        member.name,
                        style: const TextStyle(fontSize: 13),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (member.isEncrypted)
                      Icon(
                        Icons.lock_outline,
                        size: 14,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    if (member.pathEscapedRoot)
                      Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: Tooltip(
                          message: context.commanderTr(
                            "Path escaped the archive root (sanitized)",
                          ),
                          child: Icon(
                            Icons.warning_amber_rounded,
                            size: 14,
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ),
                  ],
                ),
                trailing: isFile
                    ? Text(
                        formatBytes(member.size),
                        style: TextStyle(
                          fontSize: 11,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      )
                    : null,
                enabled: isFile && !member.isSpecial && !member.pathEscapedRoot,
                onTap: isFile && !member.isSpecial && !member.pathEscapedRoot
                    ? () => unawaited(_openArchiveMember(member))
                    : null,
              );
            },
          );
    final notices = _archive?.notices ?? const <String>[];
    return Column(
      children: [
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Wrap(
              alignment: WrapAlignment.end,
              children: [
                if (isVeraCryptViewerName(_expansionName ?? _viewName))
                  TextButton.icon(
                    key: const ValueKey('veracrypt-lock'),
                    // Changing mode revokes borrowed reads immediately and
                    // closes the archive/key owner through the normal cleanup.
                    onPressed: () => _selectMode(ViewerMode.binary),
                    icon: const Icon(Icons.lock_outline),
                    label: Text(veraCryptText(context, 'Lock container')),
                  ),
                TextButton.icon(
                  key: const ValueKey('test-archive'),
                  onPressed: () => unawaited(_testArchiveIntegrity()),
                  icon: const Icon(Icons.fact_check_outlined),
                  label: Text(archiveIntegrityText(context, 'Test archive')),
                ),
              ],
            ),
          ),
        ),
        if (notices.isNotEmpty)
          ExpansionTile(
            key: const ValueKey('archive-format-notices'),
            leading: const Icon(Icons.info_outline),
            title: Text(context.commanderTr('Container details')),
            initiallyExpanded: notices.any(
              (notice) =>
                  notice.contains('unavailable') ||
                  notice.contains('No supported filesystem'),
            ),
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 160),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text(
                    notices.join('\n\n'),
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ),
        Expanded(child: list),
      ],
    );
  }
}
