import 'package:flutter/material.dart';
import 'package:quds_office_engine/quds_office_engine.dart';

import '../l10n/office_language.dart';

/// What the menu of a filter was closed with: the values to hide, or how to
/// sort.
typedef SheetFilterChoice = ({Set<String>? hidden, bool? ascending});

/// Shows the values of a filtered column below or above [anchor], the cell of
/// its header. [values] have the text that the cells show.
Future<SheetFilterChoice?> showSheetFilterMenu(
  BuildContext context, {
  required Rect anchor,
  required String title,
  required List<({String value, String label})> values,
  required Set<String> hidden,
  required OfficeUiLanguage language,
}) => showGeneralDialog<SheetFilterChoice>(
  context: context,
  barrierDismissible: true,
  barrierLabel: language.label('Close', 'إغلاق'),
  barrierColor: Colors.transparent,
  transitionDuration: Duration.zero,
  pageBuilder: (context, _, _) => Directionality(
    textDirection: language.isArabic ? TextDirection.rtl : TextDirection.ltr,
    child: CustomSingleChildLayout(
      delegate: _BesideCell(anchor, MediaQuery.viewInsetsOf(context).bottom),
      child: _FilterMenu(
        title: title,
        values: values,
        hidden: hidden,
        language: language,
      ),
    ),
  ),
);

class _BesideCell extends SingleChildLayoutDelegate {
  const _BesideCell(this.anchor, this.keyboard);

  final Rect anchor;
  final double keyboard;

  static const _margin = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        maxWidth: (constraints.maxWidth - 2 * _margin).clamp(0, 280),
        maxHeight: (constraints.maxHeight - keyboard - 2 * _margin).clamp(
          0,
          420,
        ),
      );

  @override
  Offset getPositionForChild(Size size, Size child) {
    double within(double at, double room) =>
        at.clamp(_margin, room < _margin ? _margin : room);
    final bottom = size.height - keyboard - _margin;
    final below = anchor.bottom + 2;
    return Offset(
      within(anchor.right - child.width, size.width - child.width - _margin),
      below + child.height <= bottom
          ? below
          : anchor.top - 2 - child.height >= _margin
          ? anchor.top - 2 - child.height
          : within(bottom - child.height, bottom),
    );
  }

  @override
  bool shouldRelayout(_BesideCell old) =>
      old.anchor != anchor || old.keyboard != keyboard;
}

class _FilterMenu extends StatefulWidget {
  const _FilterMenu({
    required this.title,
    required this.values,
    required this.hidden,
    required this.language,
  });

  final String title;
  final List<({String value, String label})> values;
  final Set<String> hidden;
  final OfficeUiLanguage language;

  @override
  State<_FilterMenu> createState() => _FilterMenuState();
}

class _FilterMenuState extends State<_FilterMenu> {
  final _search = TextEditingController();

  /// The values without a tick. A search begins with ticks for all it finds.
  late Set<String> _off = {...widget.hidden};
  late List<({String value, String label})> _shown = widget.values;

  bool get _searching => _search.text.trim().isNotEmpty;

  String _s(String english, String arabic) =>
      widget.language.label(english, arabic);

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _find(String text) {
    final query = text.trim();
    setState(() {
      _off = query.isEmpty ? {...widget.hidden} : {};
      _shown = query.isEmpty
          ? widget.values
          : [
              for (final value in widget.values)
                if (OfficeFind.contains(value.label, query)) value,
            ];
    });
  }

  bool get _any => _shown.any((value) => !_off.contains(value.value));

  void _apply() {
    if (!_any) return;
    final shown = {
      for (final value in _shown)
        if (!_off.contains(value.value)) value.value,
    };
    Navigator.of(context).pop((
      hidden: {
        for (final value in widget.values)
          if (!shown.contains(value.value)) value.value,
      },
      ascending: null,
    ));
  }

  Widget _sort(IconData icon, String label, {required bool ascending}) =>
      ListTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        leading: Icon(icon, size: 18),
        title: Text(label),
        onTap: () =>
            Navigator.of(context).pop((hidden: null, ascending: ascending)),
      );

  Widget _tick({
    Key? key,
    required String label,
    required bool? value,
    required ValueChanged<bool> onChanged,
  }) => CheckboxListTile(
    key: key,
    dense: true,
    visualDensity: VisualDensity.compact,
    controlAffinity: ListTileControlAffinity.leading,
    tristate: value == null,
    value: value,
    title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    onChanged: (_) => onChanged(value != true),
  );

  @override
  Widget build(BuildContext context) {
    final on = _shown.where((value) => !_off.contains(value.value)).length;
    final touch = switch (Theme.of(context).platform) {
      TargetPlatform.android || TargetPlatform.iOS => true,
      _ => false,
    };
    return Material(
      key: const ValueKey('sheet-filter-menu'),
      elevation: 8,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: Semantics(
        namesRoute: true,
        scopesRoute: true,
        explicitChildNodes: true,
        label: _s('Filter', 'تصفية'),
        child: ListTileTheme.merge(
          minTileHeight: touch ? 44 : 30,
          minVerticalPadding: 0,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.title.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                  child: Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
              _sort(
                Icons.arrow_downward,
                _s('Sort ascending', 'فرز تصاعدي'),
                ascending: true,
              ),
              _sort(
                Icons.arrow_upward,
                _s('Sort descending', 'فرز تنازلي'),
                ascending: false,
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: TextField(
                  key: const ValueKey('sheet-filter-search'),
                  controller: _search,
                  autofocus: true,
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search, size: 18),
                    hintText: _s('Search', 'بحث'),
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: _find,
                  onSubmitted: (_) => _apply(),
                ),
              ),
              Flexible(
                child: _shown.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(_s('Nothing found', 'لا توجد نتائج')),
                      )
                    : ListView.builder(
                        shrinkWrap: _shown.length < 20,
                        itemCount: _shown.length + 1,
                        itemBuilder: (context, index) {
                          if (index == 0) {
                            return _tick(
                              key: const ValueKey('sheet-filter-all'),
                              label: _searching
                                  ? _s('All that was found', 'كل النتائج')
                                  : _s('Select all', 'تحديد الكل'),
                              value: on == 0
                                  ? false
                                  : on == _shown.length
                                  ? true
                                  : null,
                              onChanged: (all) => setState(
                                () => _off = all
                                    ? {}
                                    : {for (final value in _shown) value.value},
                              ),
                            );
                          }
                          final item = _shown[index - 1];
                          return _tick(
                            label: item.value.isEmpty
                                ? _s('(Blank)', '(فارغ)')
                                : item.label,
                            value: !_off.contains(item.value),
                            onChanged: (on) => setState(
                              () => on
                                  ? _off.remove(item.value)
                                  : _off.add(item.value),
                            ),
                          );
                        },
                      ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.all(8),
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(_s('Cancel', 'إلغاء')),
                    ),
                    FilledButton(
                      onPressed: _any ? _apply : null,
                      child: Text(_s('Apply', 'تطبيق')),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
