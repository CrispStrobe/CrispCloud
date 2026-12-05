import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/commander_strings.dart';
import 'document_print_scope.dart';

/// One command in a viewer's or editor's desktop menu.
class DocumentMenuCommand {
  const DocumentMenuCommand({
    required this.label,
    this.onSelected,
    this.shortcut,
  });

  final String label;
  final VoidCallback? onSelected;
  final MenuSerializableShortcut? shortcut;

  bool get enabled => onSelected != null;
}

/// A snapshot of the File/Edit/View commands a viewer or editor owns.
///
/// Print and Close are supplied by the enclosing [DocumentPrintScope], so a
/// viewer only lists the commands that are specific to it.
class DocumentMenuActions {
  const DocumentMenuActions({
    this.title = '',
    this.file = const <DocumentMenuCommand>[],
    this.edit = const <DocumentMenuCommand>[],
    this.view = const <DocumentMenuCommand>[],
    this.close,
  });

  final String title;
  final List<DocumentMenuCommand> file;
  final List<DocumentMenuCommand> edit;
  final List<DocumentMenuCommand> view;

  /// Overrides the default route pop with the viewer's guarded close flow.
  final VoidCallback? close;
}

/// Null while the browser itself owns the menus.
final StateProvider<DocumentMenuActions?> documentMenuProvider =
    StateProvider<DocumentMenuActions?>((Ref ref) => null);

/// Builds the native Desktop menus for the document that currently owns the
/// menu bar. The print command stays identical to the toolbar button and
/// Cmd/Ctrl+P, including its enabled state.
List<PlatformMenuItem> buildDocumentPlatformMenus(
  BuildContext context, {
  required DocumentMenuActions actions,
  required DocumentPrintAction? printing,
}) {
  PlatformMenuItem item(DocumentMenuCommand command) => PlatformMenuItem(
    label: command.label,
    shortcut: command.shortcut,
    onSelected: command.onSelected,
  );

  final fileItems = <PlatformMenuItem>[
    if (printing != null)
      PlatformMenuItem(
        label: printLabel(context),
        shortcut: const SingleActivator(LogicalKeyboardKey.keyP, meta: true),
        onSelected: printing.isEnabled() ? () => printing.run() : null,
      ),
    for (final command in actions.file) item(command),
  ];
  final menus = <PlatformMenuItem>[
    if (fileItems.isNotEmpty || printing != null)
      PlatformMenu(
        label: context.commanderTr('File'),
        menus: <PlatformMenuItem>[
          if (fileItems.isNotEmpty) PlatformMenuItemGroup(members: fileItems),
          if (printing != null)
            PlatformMenuItemGroup(
              members: <PlatformMenuItem>[
                PlatformMenuItem(
                  label: context.commanderTr('Close'),
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyW,
                    meta: true,
                  ),
                  onSelected: actions.close ?? printing.close,
                ),
              ],
            ),
        ],
      ),
    if (actions.edit.isNotEmpty)
      PlatformMenu(
        label: context.commanderTr('Edit'),
        menus: <PlatformMenuItem>[
          for (final command in actions.edit) item(command),
        ],
      ),
    if (actions.view.isNotEmpty)
      PlatformMenu(
        label: context.commanderTr('View'),
        menus: <PlatformMenuItem>[
          for (final command in actions.view) item(command),
        ],
      ),
  ];
  return menus;
}

/// Publishes a viewer/editor's command snapshot to the browser menu bar and
/// releases it when the route leaves the tree. Updates are deferred to a
/// post-frame callback so a build never mutates another widget's provider.
class DocumentMenuRegistration {
  ProviderContainer? _container;
  DocumentMenuActions? _published;
  DocumentMenuActions Function()? _next;
  String? _signature;
  bool _scheduled = false;
  bool _disposed = false;

  void attach(BuildContext context) {
    _container ??= ProviderScope.containerOf(context, listen: false);
  }

  void schedule(DocumentMenuActions Function() build) {
    final container = _container;
    if (_disposed || container == null) return;
    final next = build();
    final signature = _signatureOf(next);
    if (signature == _signature) return;
    _signature = signature;
    _next = build;
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (_disposed) return;
      final container = _container;
      final build = _next;
      if (container == null || build == null) return;
      final actions = build();
      _published = actions;
      container.read(documentMenuProvider.notifier).state = actions;
    });
  }

  void detach() {
    final container = _container;
    final published = _published;
    _disposed = true;
    _container = null;
    _next = null;
    _scheduled = false;
    if (container == null || published == null) return;
    // The browser rebuilds from this provider. Clear it after the route has
    // left the tree so native menu events cannot target a disposed viewer.
    scheduleMicrotask(() {
      try {
        if (identical(container.read(documentMenuProvider), published)) {
          container.read(documentMenuProvider.notifier).state = null;
        }
      } catch (_) {
        // The owning provider container may already be disposed.
      }
    });
  }

  static String _signatureOf(DocumentMenuActions actions) => <String>[
    actions.title,
    if (actions.close != null) 'guarded-close',
    for (final commands in <List<DocumentMenuCommand>>[
      actions.file,
      actions.edit,
      actions.view,
    ])
      for (final command in commands)
        '${command.label}\u0000${command.onSelected != null}',
  ].join('\u0001');
}
