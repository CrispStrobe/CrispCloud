import 'dart:convert';

enum BrowserMenuNodeKind { submenu, command, separator }

/// Menu identity is independent of translated labels and shortcut bindings.
/// User-command entries contain references, never executable definitions.
class BrowserMenuNode {
  BrowserMenuNode({
    required this.id,
    required this.kind,
    this.label,
    this.labelKey,
    this.commandId,
    List<BrowserMenuNode> children = const [],
  }) : children = List.unmodifiable(children);

  final String id;
  final BrowserMenuNodeKind kind;
  final String? label, labelKey, commandId;
  final List<BrowserMenuNode> children;

  BrowserMenuNode withChildren(List<BrowserMenuNode> next) => BrowserMenuNode(
    id: id,
    kind: kind,
    label: label,
    labelKey: labelKey,
    commandId: commandId,
    children: next,
  );

  BrowserMenuNode renamed(String title) => BrowserMenuNode(
    id: id,
    kind: kind,
    label: title,
    commandId: commandId,
    children: children,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind.name,
    if (label != null) 'label': label,
    if (labelKey != null) 'labelKey': labelKey,
    if (commandId != null) 'command': commandId,
    if (kind == BrowserMenuNodeKind.submenu)
      'children': children.map((entry) => entry.toJson()).toList(),
  };
}

class BrowserMenuLayout {
  BrowserMenuLayout(List<BrowserMenuNode> menus)
    : menus = List.unmodifiable(menus);
  final List<BrowserMenuNode> menus;
  static const version = 1;
  static const maxBytes = 256 * 1024;
  static const maxNodes = 512;
  static const maxDepth = 5;
  static const maxMenus = 12;
  static const labelKeys = {
    'selection',
    'file',
    'edit',
    'view',
    'go',
    'tools',
    'sort',
    'layout',
    'integrity',
    'lists',
    'mark',
    'commands',
    'network',
    'tabs',
    'favorites',
  };

  /// Unknown command IDs remain data. Only the runtime command registry can
  /// supply callbacks, so imported names never become executable commands.
  factory BrowserMenuLayout.decode(String raw) {
    if (raw.length > maxBytes || utf8.encode(raw).length > maxBytes) {
      throw const FormatException('Menu configuration exceeds the size limit.');
    }
    return BrowserMenuLayout.fromJson(jsonDecode(raw));
  }

  factory BrowserMenuLayout.fromJson(Object? json) {
    if (json is! Map ||
        json['version'] != version ||
        json['menus'] is! List ||
        json.keys.any((key) => key != 'version' && key != 'menus')) {
      throw const FormatException(
        'Invalid menu configuration version or structure.',
      );
    }
    final roots = json['menus'] as List;
    if (roots.length > maxMenus) {
      throw const FormatException('Too many top-level menus.');
    }
    final ids = <String>{};
    final ancestors = Set<Object>.identity();
    var count = 0;
    final validId = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.:-]{0,255}$');
    String? text(Object? value, {required int limit}) {
      if (value == null) return null;
      if (value is! String ||
          value.trim().isEmpty ||
          value.length > limit ||
          value.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
        throw const FormatException('Invalid menu text or identifier.');
      }
      return value;
    }

    BrowserMenuNode node(Object? value, int depth) {
      if (depth > maxDepth || ++count > maxNodes) {
        throw const FormatException(
          'Menu configuration exceeds its depth or entry limit.',
        );
      }
      if (value is! Map || !ancestors.add(value)) {
        throw const FormatException('Invalid or cyclic menu entry.');
      }
      try {
        if (value.keys.any(
          (key) => !const {
            'id',
            'kind',
            'label',
            'labelKey',
            'command',
            'children',
          }.contains(key),
        )) {
          throw const FormatException('Unsupported menu entry fields.');
        }
        final id = text(value['id'], limit: 96);
        if (id == null || !validId.hasMatch(id) || !ids.add(id)) {
          throw const FormatException(
            'Invalid or duplicate menu entry identity.',
          );
        }
        final kind = BrowserMenuNodeKind.values
            .where((kind) => kind.name == value['kind'])
            .firstOrNull;
        if (kind == null) {
          throw const FormatException('Unsupported menu entry kind.');
        }
        final label = text(value['label'], limit: 80);
        final key = text(value['labelKey'], limit: 32);
        final command = text(value['command'], limit: 256);
        final children = value['children'];
        if (depth == 0 && kind != BrowserMenuNodeKind.submenu) {
          throw const FormatException('A top-level entry must be a submenu.');
        }
        switch (kind) {
          case BrowserMenuNodeKind.submenu:
            if ((label == null) == (key == null) ||
                key != null && !labelKeys.contains(key) ||
                command != null ||
                children is! List) {
              throw const FormatException('Invalid submenu label or children.');
            }
          case BrowserMenuNodeKind.command:
            if (command == null ||
                !validId.hasMatch(command) ||
                label != null ||
                key != null ||
                children != null) {
              throw const FormatException('Invalid command reference.');
            }
          case BrowserMenuNodeKind.separator:
            if (label != null ||
                key != null ||
                command != null ||
                children != null) {
              throw const FormatException(
                'A separator cannot contain actions.',
              );
            }
        }
        return BrowserMenuNode(
          id: id,
          kind: kind,
          label: label,
          labelKey: key,
          commandId: command,
          children: children == null
              ? const []
              : [for (final child in children as List) node(child, depth + 1)],
        );
      } finally {
        ancestors.remove(value);
      }
    }

    return BrowserMenuLayout([for (final value in roots) node(value, 0)]);
  }

  Map<String, Object> toJson() => {
    'version': version,
    'menus': menus.map((menu) => menu.toJson()).toList(),
  };

  String encode() {
    // Also validates programmatically constructed layouts before persistence.
    final checked = BrowserMenuLayout.fromJson(toJson());
    final raw = const JsonEncoder.withIndent('  ').convert(checked.toJson());
    if (raw.length > maxBytes || utf8.encode(raw).length > maxBytes) {
      throw const FormatException('Menu configuration exceeds the size limit.');
    }
    return raw;
  }

  Iterable<BrowserMenuNode> get nodes sync* {
    Iterable<BrowserMenuNode> walk(List<BrowserMenuNode> entries) sync* {
      for (final entry in entries) {
        yield entry;
        yield* walk(entry.children);
      }
    }

    yield* walk(menus);
  }

  BrowserMenuNode? find(String id) =>
      nodes.where((node) => node.id == id).firstOrNull;

  BrowserMenuLayout updateChildren(String? parent, List<BrowserMenuNode> next) {
    if (parent == null) return BrowserMenuLayout(next);
    List<BrowserMenuNode> update(List<BrowserMenuNode> entries) => [
      for (final entry in entries)
        if (entry.id == parent)
          entry.withChildren(next)
        else if (entry.kind == BrowserMenuNodeKind.submenu)
          entry.withChildren(update(entry.children))
        else
          entry,
    ];
    if (find(parent)?.kind != BrowserMenuNodeKind.submenu) {
      throw const FormatException('The parent menu is unavailable.');
    }
    return BrowserMenuLayout(update(menus));
  }

  /// One-time upgrade for existing custom menus; keeps every user node and ID.
  BrowserMenuLayout withDocumentCommands() {
    final existing = nodes.map((e) => e.commandId).toSet();
    final used = nodes.map((e) => e.id).toSet();
    String fresh(String base) {
      var id = base;
      var n = 0;
      while (used.contains(id)) {
        id = '$base-${++n}';
      }
      used.add(id);
      return id;
    }

    final additions = <BrowserMenuNode>[
      for (final command in [
        'workflow:newDocument',
        'workflow:recentDocuments',
        'workflow:convertDocument',
      ])
        if (!existing.contains(command))
          BrowserMenuNode(
            id: fresh('documents-${command.split(':').last}'),
            kind: BrowserMenuNodeKind.command,
            commandId: command,
          ),
    ];
    if (additions.isEmpty) return this;
    final index = menus.indexWhere((e) => e.labelKey == 'file');
    if (index >= 0) {
      final updated = menus.toList();
      updated[index] = menus[index].withChildren([
        ...additions,
        ...menus[index].children,
      ]);
      return BrowserMenuLayout(updated);
    }
    return this; // Completely custom layouts retain their chosen top-level menus.
  }

  /// One-time upgrade adding "Print file list…" to a saved layout: after
  /// Properties when present, otherwise at the end of the File menu.
  BrowserMenuLayout withPrintFileListCommand() {
    const command = 'workflow:printFileList';
    if (nodes.any((e) => e.commandId == command)) return this;
    final used = nodes.map((e) => e.id).toSet();
    var id = 'print-file-list';
    for (var n = 1; used.contains(id); n++) {
      id = 'print-file-list-$n';
    }
    final node = BrowserMenuNode(
      id: id,
      kind: BrowserMenuNodeKind.command,
      commandId: command,
    );
    var inserted = false;
    List<BrowserMenuNode> afterProperties(List<BrowserMenuNode> entries) {
      final out = <BrowserMenuNode>[];
      for (final entry in entries) {
        out.add(
          entry.kind == BrowserMenuNodeKind.submenu
              ? entry.withChildren(afterProperties(entry.children))
              : entry,
        );
        if (!inserted && entry.commandId == 'workflow:properties') {
          out.add(node);
          inserted = true;
        }
      }
      return out;
    }

    final updated = afterProperties(menus);
    if (inserted) return BrowserMenuLayout(updated);
    final index = menus.indexWhere((e) => e.labelKey == 'file');
    if (index < 0) return this;
    return BrowserMenuLayout(
      menus.toList()
        ..[index] = menus[index].withChildren([...menus[index].children, node]),
    );
  }

  /// One-time upgrade adding Share to a saved layout: after Properties when
  /// present, otherwise at the end of the File menu.
  BrowserMenuLayout withShareCommand() {
    const command = 'workflow:share';
    if (nodes.any((e) => e.commandId == command)) return this;
    final used = nodes.map((e) => e.id).toSet();
    var id = 'share-selection';
    for (var n = 1; used.contains(id); n++) {
      id = 'share-selection-$n';
    }
    final node = BrowserMenuNode(
      id: id,
      kind: BrowserMenuNodeKind.command,
      commandId: command,
    );
    var inserted = false;
    List<BrowserMenuNode> afterProperties(List<BrowserMenuNode> entries) {
      final out = <BrowserMenuNode>[];
      for (final entry in entries) {
        out.add(
          entry.kind == BrowserMenuNodeKind.submenu
              ? entry.withChildren(afterProperties(entry.children))
              : entry,
        );
        if (!inserted && entry.commandId == 'workflow:properties') {
          out.add(node);
          inserted = true;
        }
      }
      return out;
    }

    final updated = afterProperties(menus);
    if (inserted) return BrowserMenuLayout(updated);
    final index = menus.indexWhere((e) => e.labelKey == 'file');
    if (index < 0) return this;
    return BrowserMenuLayout(
      menus.toList()
        ..[index] = menus[index].withChildren([...menus[index].children, node]),
    );
  }

  /// One-time upgrade adding Clear selection and direct ZIP/7z packing to a
  /// saved layout without disturbing the user's existing groups.
  BrowserMenuLayout withSelectionAndPackCommands() {
    final used = nodes.map((e) => e.id).toSet();
    String fresh(String base) {
      var id = base;
      for (var n = 1; used.contains(id); n++) {
        id = '$base-$n';
      }
      used.add(id);
      return id;
    }

    BrowserMenuNode command(String id) => BrowserMenuNode(
      id: fresh(id.replaceAll(':', '-')),
      kind: BrowserMenuNodeKind.command,
      commandId: id,
    );
    var updated = menus;
    final selectionIndex = updated.indexWhere(
      (e) => e.id == 'selection-submenu',
    );
    if (selectionIndex >= 0 &&
        !updated[selectionIndex].children.any(
          (e) => e.commandId == 'workflow:clearSelection',
        )) {
      final selection = updated[selectionIndex];
      updated = updated.toList()
        ..[selectionIndex] = selection.withChildren([
          command('workflow:clearSelection'),
          ...selection.children,
        ]);
    }
    final fileIndex = updated.indexWhere((e) => e.labelKey == 'file');
    if (fileIndex >= 0) {
      final file = updated[fileIndex];
      final additions = <BrowserMenuNode>[
        for (final id in [
          'workflow:archiveCreateZip',
          'workflow:archiveCreate7z',
        ])
          if (!file.children.any((e) => e.commandId == id)) command(id),
      ];
      if (additions.isNotEmpty) {
        updated = updated.toList()
          ..[fileIndex] = file.withChildren([...file.children, ...additions]);
      }
    }
    return identical(updated, menus) ? this : BrowserMenuLayout(updated);
  }

  /// One-time upgrade giving a saved layout the Mark and Commands menus known
  /// from Double Commander. Existing menus and their entries stay as they are.
  BrowserMenuLayout withCommanderMenus() {
    final file = menus.indexWhere((e) => e.labelKey == 'file');
    if (file < 0) return this;
    final used = nodes.map((e) => e.id).toSet();
    BrowserMenuNode fresh(BrowserMenuNode node) {
      var id = 'commander-${node.id}';
      for (var n = 1; !used.add(id); n++) {
        id = 'commander-${node.id}-$n';
      }
      return BrowserMenuNode(
        id: id,
        kind: node.kind,
        label: node.label,
        labelKey: node.labelKey,
        commandId: node.commandId,
        children: node.children.map(fresh).toList(),
      );
    }

    final additions = [
      for (final menu in BrowserMenuLayout.defaults().menus)
        if (const {'mark', 'commands'}.contains(menu.labelKey) &&
            !menus.any((e) => e.labelKey == menu.labelKey))
          fresh(menu),
    ];
    if (additions.isEmpty || menus.length + additions.length > maxMenus) {
      return this;
    }
    return BrowserMenuLayout(menus.toList()..insertAll(file + 1, additions));
  }

  /// Top-level menus and their order follow Double Commander: Files, Mark,
  /// Commands, Network, Tabs, Favorites, View, Tools.
  factory BrowserMenuLayout.defaults() {
    var serial = 0;
    BrowserMenuNode command(String id) => BrowserMenuNode(
      id: 'default-${serial++}',
      kind: BrowserMenuNodeKind.command,
      commandId: id,
    );
    BrowserMenuNode separator() => BrowserMenuNode(
      id: 'default-${serial++}',
      kind: BrowserMenuNodeKind.separator,
    );
    BrowserMenuNode group(String key, List<BrowserMenuNode> children) =>
        BrowserMenuNode(
          id: 'group-$key',
          kind: BrowserMenuNodeKind.submenu,
          labelKey: key,
          children: children,
        );
    List<BrowserMenuNode> actions(List<String> ids) =>
        ids.map((id) => command('action:$id')).toList();
    List<BrowserMenuNode> workflows(List<String> ids) =>
        ids.map((id) => command('workflow:$id')).toList();
    return BrowserMenuLayout([
      group('file', [
        ...actions(['preview', 'edit']),
        ...workflows(['editWith', 'externalEdit']),
        separator(),
        ...actions([
          'copyWithOptions',
          'moveWithOptions',
          'copySameFolder',
          'rename',
          'multiRename',
          'newFolder',
          'newTextFile',
          'delete',
          'deletePermanently',
        ]),
        separator(),
        ...actions(['undo', 'copy', 'cut', 'paste']),
        separator(),
        ...actions(['packFiles']),
        ...workflows([
          'archiveCreateZip',
          'archiveCreate7z',
          'archiveExtract',
          'archiveTest',
        ]),
        separator(),
        ...workflows(['compareSelectedBytes', 'externalCompare']),
        separator(),
        ...workflows(['attributes', 'properties']),
        ...actions(['calculateOccupiedSpace', 'linkToOtherPanel']),
        group('integrity', workflows(['checksums', 'split', 'combine'])),
        separator(),
        ...workflows(['share', 'printFileList']),
        separator(),
        ...workflows(['newDocument', 'recentDocuments', 'convertDocument']),
      ]),
      group('mark', [
        ...actions(['findPattern']),
        ...workflows(['deselectPattern']),
        ...actions(['selectAll']),
        ...workflows(['clearSelection', 'invertSelection']),
        separator(),
        ...actions(['selectSameExtension', 'deselectSameExtension']),
        ...workflows(['sameName', 'sameParent']),
        separator(),
        ...workflows(['rememberSelection']),
        ...actions(['restoreSelection']),
        ...workflows(['loadSelection']),
        separator(),
        ...workflows(['copyNames', 'copyFullPaths']),
        separator(),
        ...workflows(['compareDirectories']),
      ]),
      group('commands', [
        ...actions(['search']),
        ...workflows(['findPattern']),
        ...actions(['filter']),
        ...workflows(['duplicates']),
        separator(),
        ...workflows(['sync', 'compareFolders', 'synchronizedBrowsing']),
        separator(),
        ...workflows(['swapPanels']),
        ...actions(['mirrorToOtherPanel', 'switchPanel', 'directoryHistory']),
        group('go', [
          ...actions(['back', 'forward', 'up']),
          ...workflows(['home', 'root']),
          ...actions(['goToFolder']),
        ]),
        separator(),
        ...actions(['calculateFolderSizes']),
        ...workflows(['storageAnalyzer', 'batchAnalyzer']),
        separator(),
        ...workflows(['gatherSelection', 'gatheringStack']),
        group('lists', workflows(['importList', 'exportList', 'collections'])),
        separator(),
        ...actions(['commandPalette', 'commandEntry']),
        ...workflows(['terminal']),
      ]),
      group('network', [
        ...actions(['connect']),
        ...workflows(['multiCloud', 'mount']),
        separator(),
        ...actions(['leftSourcePicker', 'rightSourcePicker']),
      ]),
      group('tabs', [
        ...actions(['newTab', 'openInNewTab', 'openInOtherNewTab']),
        separator(),
        ...actions(['closeTab', 'closeAllTabs', 'reopenClosedTab']),
        separator(),
        ...actions(['nextTab', 'prevTab', 'tabList']),
        separator(),
        ...workflows(['workspaces']),
      ]),
      group('favorites', [
        ...actions(['pathFavorites', 'bookmark']),
      ]),
      group('view', [
        ...actions(['togglePreview', 'toggleTreeView']),
        ...workflows(['dualPanel', 'topToolbar']),
        group(
          'layout',
          workflows([
            'brief',
            'full',
            'tree',
            'list',
            'grid',
            'tiles',
            'gallery',
            'column',
          ]),
        ),
        group('sort', [
          ...actions([
            'sortByName',
            'sortBySize',
            'sortByDate',
            'sortByExtension',
          ]),
          ...workflows(['reverseSort']),
        ]),
        ...actions(['toggleHidden']),
        ...workflows(['flat', 'columns']),
        separator(),
        ...actions(['refresh']),
        ...workflows(['refreshAll']),
      ]),
      group('tools', [
        ...workflows(['customCommands', 'extensions', 'catalogues']),
        separator(),
        ...workflows(['externalComparisonTools', 'externalEditingSessions']),
        separator(),
        ...workflows([
          'archiveJobs',
          'archiveRecovery',
          'archiveZipRecovery',
          'archivePngCarving',
        ]),
        separator(),
        ...workflows(['shortcuts', 'keys', 'audit', 'syslog']),
      ]),
    ]);
  }
}
