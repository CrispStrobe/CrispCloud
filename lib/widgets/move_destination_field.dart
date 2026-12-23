import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../l10n/commander_strings.dart';
import '../models/panel_side.dart';
import '../providers/panel_provider.dart';

typedef MoveDestination = ({
  PanelSide side,
  PanelFileOrigin origin,
  String path,
});

/// Uses the two captured listings. Typing in the field does not walk storage
/// or issue directory requests.
class MoveFolderChoices {
  MoveFolderChoices(
    this.currentSide,
    this.origins,
    PanelNotifier Function(PanelSide) panelFor,
  ) {
    for (final (side, origin) in _endpoints) {
      final panel = panelFor(side);
      if (!panel.hasVerifiedDirectoryListing || panel.showingSearchResults) {
        continue;
      }
      final paths = _paths(origin);
      for (final item in panel.files ?? []) {
        final path = item.path;
        if (item.isFolder &&
            item.name != '..' &&
            path != null &&
            paths.equals(paths.dirname(path), origin.source.currentPath)) {
          (_folders[side] ??= []).add((side: side, origin: origin, path: path));
        }
      }
    }
  }

  final PanelSide currentSide;
  final Map<PanelSide, PanelFileOrigin> origins;
  final _folders = <PanelSide, List<MoveDestination>>{};

  Iterable<(PanelSide, PanelFileOrigin)> get _endpoints sync* {
    if (origins[currentSide] case final current?) yield (currentSide, current);
    for (final entry in origins.entries) {
      if (entry.key != currentSide) yield (entry.key, entry.value);
    }
  }

  static p.Context _paths(PanelFileOrigin origin) =>
      origin.source.isLocal && !kIsWeb ? p.context : p.posix;

  Iterable<MoveDestination> complete(String text) sync* {
    final query = text.trim().toLowerCase();
    for (final (side, origin) in _endpoints) {
      if (!origin.isCurrent) continue;
      final paths = _paths(origin);
      yield* (_folders[side] ?? const <MoveDestination>[])
          .where(
            (folder) =>
                (!paths.isAbsolute(text) &&
                    paths
                        .basename(folder.path)
                        .toLowerCase()
                        .startsWith(query)) ||
                (folder.path.toLowerCase().startsWith(query) &&
                    folder.path.toLowerCase() != query),
          )
          .take(8);
    }
  }

  MoveDestination resolve(
    String text, {
    required PanelSide preferred,
    required PanelSide relativeBase,
  }) {
    final preferredOrigin = origins[preferred]!;
    final preferredPaths = _paths(preferredOrigin);
    if (text.trim().isEmpty || preferredPaths.isAbsolute(text)) {
      return (
        side: preferred,
        origin: preferredOrigin,
        path: text.trim().isEmpty
            ? preferredOrigin.source.currentPath
            : preferredPaths.join(preferredOrigin.source.currentPath, text),
      );
    }
    for (final (side, origin) in _endpoints) {
      if (!origin.isCurrent) continue;
      final paths = _paths(origin);
      final first = paths.split(paths.normalize(text)).first;
      final subfolder = paths.join(origin.source.currentPath, first);
      final candidate = paths.join(origin.source.currentPath, text);
      if (_folders[side]?.any(
            (folder) => paths.equals(folder.path, subfolder),
          ) ??
          false) {
        return (side: side, origin: origin, path: candidate);
      }
    }
    final side = origins.containsKey(relativeBase) ? relativeBase : preferred;
    final origin = origins[side]!;
    return (
      side: side,
      origin: origin,
      path: _paths(origin).join(origin.source.currentPath, text),
    );
  }
}

class MoveDestinationField extends StatefulWidget {
  const MoveDestinationField({
    super.key,
    required this.controller,
    required this.choices,
    required this.onSelected,
    required this.onSubmit,
    required this.decoration,
    this.fieldKey,
    this.onChanged,
    this.autofocus = false,
    this.enabled = true,
  });

  final TextEditingController controller;
  final MoveFolderChoices choices;
  final ValueChanged<MoveDestination> onSelected;
  final VoidCallback onSubmit;
  final InputDecoration decoration;
  final Key? fieldKey;
  final ValueChanged<String>? onChanged;
  final bool autofocus;
  final bool enabled;

  @override
  State<MoveDestinationField> createState() => _MoveDestinationFieldState();
}

class _MoveDestinationFieldState extends State<MoveDestinationField> {
  final _focus = FocusNode();
  bool _edited = false;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RawAutocomplete<MoveDestination>(
    focusNode: _focus,
    textEditingController: widget.controller,
    optionsViewOpenDirection: OptionsViewOpenDirection.mostSpace,
    displayStringForOption: (folder) => folder.path,
    optionsBuilder: (value) => widget.enabled
        ? widget.choices.complete(value.text)
        : const <MoveDestination>[],
    onSelected: (folder) {
      setState(() => _edited = false);
      widget.onSelected(folder);
    },
    fieldViewBuilder: (context, controller, focus, acceptCompletion) {
      return ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (_, value, _) => CallbackShortcuts(
          bindings: {
            if (_edited && widget.choices.complete(value.text).isNotEmpty)
              const SingleActivator(LogicalKeyboardKey.tab): acceptCompletion,
            const SingleActivator(LogicalKeyboardKey.enter): widget.onSubmit,
            const SingleActivator(LogicalKeyboardKey.numpadEnter):
                widget.onSubmit,
          },
          child: TextField(
            key: widget.fieldKey,
            controller: controller,
            focusNode: focus,
            autofocus: widget.autofocus,
            enabled: widget.enabled,
            decoration: widget.decoration,
            onChanged: (value) {
              if (!_edited) setState(() => _edited = true);
              widget.onChanged?.call(value);
            },
            onSubmitted: (_) => widget.onSubmit(),
          ),
        ),
      );
    },
    optionsViewBuilder: (context, select, options) => Align(
      alignment: Alignment.topLeft,
      child: Material(
        elevation: 4,
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420, maxHeight: 224),
          child: ListView.builder(
            padding: EdgeInsets.zero,
            shrinkWrap: true,
            itemCount: options.length,
            itemBuilder: (context, index) {
              final folder = options.elementAt(index);
              return ListTile(
                dense: true,
                selected: AutocompleteHighlightedOption.of(context) == index,
                leading: const Icon(Icons.folder_outlined),
                title: Text(
                  folder.path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  context.commanderTr(
                    folder.side == widget.choices.currentSide
                        ? 'This panel'
                        : 'Opposite panel',
                  ),
                ),
                onTap: () => select(folder),
              );
            },
          ),
        ),
      ),
    ),
  );
}
