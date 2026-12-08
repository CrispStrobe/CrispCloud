import 'package:flutter/widgets.dart';

/// Keeps the native menu hierarchy stable while a menu is open.
///
/// macOS rebuilds the whole menu bar whenever [PlatformMenuBar] receives a new
/// descendant list. A host rebuild caused by a panel refresh or preview update
/// can therefore close an open menu before the user can choose an item. This
/// wrapper only publishes a new hierarchy when [revision] changes, and defers
/// even those updates until the open menu closes.
class StablePlatformMenuBar extends StatefulWidget {
  const StablePlatformMenuBar({
    super.key,
    required this.menus,
    required this.revision,
    required this.child,
  });

  final List<PlatformMenuItem> menus;
  final String revision;
  final Widget child;

  @override
  State<StablePlatformMenuBar> createState() => _StablePlatformMenuBarState();
}

class _StablePlatformMenuBarState extends State<StablePlatformMenuBar> {
  late List<PlatformMenuItem> _menus;
  List<PlatformMenuItem>? _pending;
  bool _open = false;

  @override
  void initState() {
    super.initState();
    _menus = _wrap(widget.menus);
  }

  @override
  void didUpdateWidget(StablePlatformMenuBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.revision == oldWidget.revision) return;
    final next = _wrap(widget.menus);
    if (_open) {
      _pending = next;
    } else {
      setState(() => _menus = next);
    }
  }

  List<PlatformMenuItem> _wrap(List<PlatformMenuItem> menus) => [
    for (final item in menus)
      if (item is PlatformMenu)
        PlatformMenu(
          label: item.label,
          tooltip: item.tooltip,
          menus: item.menus,
          onOpen: () {
            _open = true;
            item.onOpen?.call();
          },
          onClose: () {
            _open = false;
            item.onClose?.call();
            final pending = _pending;
            if (pending == null) return;
            _pending = null;
            if (mounted) setState(() => _menus = pending);
          },
        )
      else
        item,
  ];

  @override
  Widget build(BuildContext context) =>
      PlatformMenuBar(menus: _menus, child: widget.child);
}
