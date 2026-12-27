part of 'panel_provider.dart';

enum _PanelRowKeyKind { uuid, path, name }

typedef _PanelRowKey = (bool, _PanelRowKeyKind, String);

typedef _PanelSortSpec = ({
  FileColumnDefinition? primaryColumn,
  FileColumnDefinition? secondaryColumn,
  SortBy sortBy,
  SortOrder sortOrder,
  SortBy? secondarySortBy,
  SortOrder secondarySortOrder,
  bool sortFoldersLikeFiles,
  bool usePathTieBreaker,
});

// Preserve the mutable listing view while tracking external row changes.
// Internal metadata updates retain the raw list and adjust its projection.
class _PanelFilesView extends ListBase<FileItem> {
  _PanelFilesView(this._items, this._changed);

  final List<FileItem> _items;
  final void Function() _changed;

  @override
  int get length => _items.length;

  @override
  set length(int value) {
    _changed();
    _items.length = value;
  }

  @override
  FileItem operator [](int index) => _items[index];

  @override
  void operator []=(int index, FileItem value) {
    _changed();
    _items[index] = value;
  }

  @override
  void add(FileItem value) {
    _changed();
    _items.add(value);
  }

  @override
  void replaceRange(int start, int end, Iterable<FileItem> replacements) {
    _changed();
    _items.replaceRange(start, end, replacements);
  }
}

class _PanelFileProjection {
  _PanelFileProjection(this.key, this.length, FileItem? parent, this.matches)
    : _withParent = parent == null ? null : [parent, ...matches];

  final (String, bool, bool) key;
  final int length;
  final List<FileItem> matches;
  final List<FileItem>? _withParent;
  late final List<FileItem> displayed = UnmodifiableListView(
    _withParent ?? matches,
  );
  late final _positions = Map<FileItem, int>.identity()
    ..addEntries(
      matches.asMap().entries.map((entry) => MapEntry(entry.value, entry.key)),
    );

  // Metadata refreshes preserve the filename, so the existing filter still
  // matches at the same position. Keep the latest exact row for operations.
  void replaceSnapshot(FileItem previous, FileItem replacement) {
    final index = _positions.remove(previous);
    if (index == null) return;
    matches[index] = replacement;
    _withParent?[index + 1] = replacement;
    _positions[replacement] = index;
  }
}

List<FileItem> _withoutFolderSizes(List<FileItem> files) =>
    files.any((file) => file.calculatedSize != null)
    ? [
        for (final file in files)
          if (file.calculatedSize != null)
            file.copyWith(clearCalculatedSize: true)
          else
            file,
      ]
    : files;
