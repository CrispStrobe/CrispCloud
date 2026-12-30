import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/panel_side.dart';
import '../providers/core_providers.dart' show activePanelProvider;
import 'document_menus.dart';
import 'document_print_scope.dart';

final viewerPaneWorkspaceProvider = ChangeNotifierProvider(
  (_) => ViewerPaneWorkspace(),
);

/// A viewer captures its original source. Its display position never chooses
/// which account is used for reading or for handing a file over to an editor.
class PaneViewerRequest {
  const PaneViewerRequest({
    required this.identity,
    required this.title,
    required this.sourceLabel,
    required this.isCurrent,
    required this.builder,
    this.onRecentResult,
  });

  final Object identity;
  final String title;
  final String sourceLabel;
  final bool Function() isCurrent;
  final WidgetBuilder builder;
  final Future<void> Function(Object?)? onRecentResult;
}

class PaneViewer {
  PaneViewer(this.request);

  final PaneViewerRequest request;
  final _key = GlobalKey();
  final _focus = FocusScopeNode(debugLabel: 'Pinned file viewer');
  final _navigator = GlobalKey<NavigatorState>();
  final _closed = Completer<Object?>();
  bool _finished = false;
}

/// Left and right are positions. Viewers can move without changing their source.
class ViewerPaneWorkspace extends ChangeNotifier {
  final _sessions = <PaneViewer>[];
  final _recent = <PaneViewerRequest>[];
  final _docked = <PanelSide, PaneViewer>{};
  bool Function()? hostIsCurrent;
  PaneViewer? focused;

  bool get available => hostIsCurrent?.call() == true;
  bool get hasDocked => _docked.isNotEmpty;
  bool get viewerOwnsFocus {
    final node = FocusManager.instance.primaryFocus;
    return focused != null ||
        _docked.values.any(
          (viewer) =>
              node == viewer._focus ||
              (node?.ancestors.contains(viewer._focus) ?? false),
        );
  }

  PanelSide? positionOf(PaneViewer viewer) {
    for (final entry in _docked.entries) {
      if (identical(entry.value, viewer)) return entry.key;
    }
    return null;
  }

  Future<Object?> open(PaneViewerRequest request, {PanelSide? destination}) {
    if (!request.isCurrent()) return Future.value();
    final index = _sessions.indexWhere(
      (viewer) =>
          viewer.request.identity == request.identity &&
          viewer.request.isCurrent(),
    );
    final viewer = index < 0 ? PaneViewer(request) : _sessions[index];
    if (index < 0) _sessions.add(viewer);
    _remember(viewer.request);
    if (destination == null) {
      focused = viewer;
      _pruneParked();
      notifyListeners();
    } else {
      pin(viewer, destination);
    }
    return viewer._closed.future;
  }

  Future<void> reopen(
    PaneViewerRequest request, {
    PanelSide? destination,
  }) async {
    final wasOpen = _sessions.any(
      (viewer) =>
          viewer.request.identity == request.identity &&
          viewer.request.isCurrent(),
    );
    final result = await open(request, destination: destination);
    if (!wasOpen && request.isCurrent()) {
      await request.onRecentResult?.call(result);
    }
  }

  void _pruneParked() {
    final parked = _sessions
        .where(
          (viewer) =>
              !identical(focused, viewer) &&
              positionOf(viewer) == null &&
              !_recent.contains(viewer.request),
        )
        .toList();
    for (final viewer in parked) {
      _remove(viewer, null);
    }
  }

  void _remember(PaneViewerRequest request) {
    _recent.removeWhere((entry) => entry.identity == request.identity);
    _recent.insert(0, request);
    if (_recent.length > 12) _recent.removeLast();
  }

  void pin(PaneViewer viewer, PanelSide side) {
    final former = positionOf(viewer);
    final displaced = _docked[side];
    if (former != null) _docked.remove(former);
    if (former != null && former != side && displaced != null) {
      _docked[former] = displaced;
    }
    _docked[side] = viewer;
    focused = null;
    _remember(viewer.request);
    _pruneParked();
    notifyListeners();
  }

  void toggleFocus(PaneViewer viewer) {
    focused = identical(focused, viewer) ? null : viewer;
    notifyListeners();
  }

  void swap() {
    final left = _docked.remove(PanelSide.local);
    final right = _docked.remove(PanelSide.remote);
    if (left != null) _docked[PanelSide.remote] = left;
    if (right != null) _docked[PanelSide.local] = right;
    notifyListeners();
  }

  void showFolder(PaneViewer viewer) {
    final side = positionOf(viewer);
    if (side != null) _docked.remove(side);
    if (identical(focused, viewer)) focused = null;
    _pruneParked();
    notifyListeners();
  }

  void _finish(PaneViewer viewer, Object? result) {
    _remove(viewer, result);
    notifyListeners();
  }

  void _remove(PaneViewer viewer, Object? result) {
    if (viewer._finished) return;
    viewer._finished = true;
    final side = positionOf(viewer);
    if (side != null) _docked.remove(side);
    if (identical(focused, viewer)) focused = null;
    _sessions.remove(viewer);
    viewer._closed.complete(result);
  }

  void _detach() {
    hostIsCurrent = null;
    for (final viewer in _sessions) {
      viewer._finished = true;
      viewer._closed.complete();
    }
    _sessions.clear();
    _docked.clear();
    _recent.clear();
    focused = null;
  }
}

/// Integrates the viewer with the existing file-manager split. Each keyed
/// session has one Navigator, so pinning and focusing retain the rendered file.
class ViewerPaneHost extends ConsumerStatefulWidget {
  const ViewerPaneHost({super.key, required this.files});

  final Widget Function(BuildContext, Widget? left, Widget? right) files;

  @override
  ConsumerState<ViewerPaneHost> createState() => _ViewerPaneHostState();
}

class _ViewerPaneHostState extends ConsumerState<ViewerPaneHost> {
  late final ViewerPaneWorkspace _workspace;
  ModalRoute<dynamic>? _route;

  @override
  void initState() {
    super.initState();
    _workspace = ref.read(viewerPaneWorkspaceProvider);
    _workspace.hostIsCurrent = () => _route?.isCurrent == true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    _workspace._detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final workspace = ref.watch(viewerPaneWorkspaceProvider);
    final focused = workspace.focused;
    final wide = MediaQuery.sizeOf(context).width > 800;
    final active = ref.watch(activePanelProvider);
    final left = focused == null && (wide || active == PanelSide.local)
        ? workspace._docked[PanelSide.local]
        : null;
    final right = focused == null && (wide || active == PanelSide.remote)
        ? workspace._docked[PanelSide.remote]
        : null;
    final placed = <PaneViewer>{};

    Widget? place(PaneViewer? viewer) {
      if (viewer == null) return null;
      placed.add(viewer);
      return _ViewerFrame(
        key: viewer._key,
        viewer: viewer,
        workspace: workspace,
      );
    }

    final files = widget.files(context, place(left), place(right));
    final front = place(focused);
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: focused != null,
          child: ExcludeFocus(
            excluding: focused != null,
            child: TickerMode(
              enabled: focused == null,
              child: Column(
                children: [
                  if (left == null &&
                      right == null &&
                      workspace._recent.isNotEmpty)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: _RecentViewers(workspace: workspace),
                    ),
                  Expanded(child: files),
                ],
              ),
            ),
          ),
        ),
        if (front != null) front,
        for (final viewer in workspace._sessions)
          if (!placed.contains(viewer))
            Offstage(
              offstage: true,
              child: ExcludeFocus(
                child: TickerMode(enabled: false, child: place(viewer)!),
              ),
            ),
      ],
    );
  }
}

class _ViewerFrame extends ConsumerStatefulWidget {
  const _ViewerFrame({
    super.key,
    required this.viewer,
    required this.workspace,
  });

  final PaneViewer viewer;
  final ViewerPaneWorkspace workspace;

  @override
  ConsumerState<_ViewerFrame> createState() => _ViewerFrameState();
}

class _ViewerFrameState extends ConsumerState<_ViewerFrame> {
  late final ProviderContainer _container;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      _container = ProviderContainer(
        parent: ProviderScope.containerOf(context, listen: false),
        overrides: [
          documentMenuProvider.overrideWith((_) => null),
          documentPrintProvider.overrideWith((_) => null),
        ],
      );
      WidgetsBinding.instance.addPostFrameCallback((_) => _open());
    }
  }

  bool _initialized = false;

  Future<void> _open() async {
    if (!mounted) return;
    final viewer = widget.viewer;
    final result = await viewer._navigator.currentState!.push<Object?>(
      MaterialPageRoute(builder: viewer.request.builder),
    );
    if (mounted) widget.workspace._finish(viewer, result);
  }

  @override
  void dispose() {
    if (_initialized) _container.dispose();
    widget.viewer._focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final workspace = widget.workspace;
    final viewer = widget.viewer;
    final position = workspace.positionOf(viewer);
    final focused = identical(workspace.focused, viewer);
    final german = Localizations.localeOf(context).languageCode == 'de';
    String tr(String en, String de) => german ? de : en;

    return FocusScope(
      node: viewer._focus,
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: Column(
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < 300;
                final controls = Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    PopupMenuButton<PanelSide>(
                      tooltip: tr('Pin viewer to a pane', 'Viewer anheften'),
                      icon: const Icon(Icons.push_pin_outlined),
                      onSelected: (side) {
                        if (MediaQuery.sizeOf(context).width <= 800) {
                          ref.read(activePanelProvider.notifier).state = side;
                        }
                        workspace.pin(viewer, side);
                      },
                      itemBuilder: (_) => [
                        CheckedPopupMenuItem(
                          value: PanelSide.local,
                          checked: position == PanelSide.local,
                          child: Text(tr('Pin to left pane', 'Links anheften')),
                        ),
                        CheckedPopupMenuItem(
                          value: PanelSide.remote,
                          checked: position == PanelSide.remote,
                          child: Text(
                            tr('Pin to right pane', 'Rechts anheften'),
                          ),
                        ),
                      ],
                    ),
                    if (position != null)
                      IconButton(
                        tooltip: focused
                            ? tr(
                                'Restore split view',
                                'Geteilte Ansicht wiederherstellen',
                              )
                            : tr('Focus viewer', 'Viewer fokussieren'),
                        icon: Icon(
                          focused ? Icons.fullscreen_exit : Icons.fullscreen,
                        ),
                        onPressed: () => workspace.toggleFocus(viewer),
                      ),
                    if (workspace.hasDocked)
                      IconButton(
                        tooltip: tr(
                          'Swap pinned viewers',
                          'Angeheftete Viewer tauschen',
                        ),
                        icon: const Icon(Icons.swap_horiz),
                        onPressed: workspace.swap,
                      ),
                    _RecentViewers(workspace: workspace, destination: position),
                    IconButton(
                      tooltip: tr('Show folder', 'Ordner anzeigen'),
                      icon: const Icon(Icons.folder_open_outlined),
                      onPressed: () => workspace.showFolder(viewer),
                    ),
                  ],
                );
                if (compact) {
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: controls,
                  );
                }
                return Row(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: viewer.request.sourceLabel,
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(start: 12),
                          child: Text(
                            switch (position) {
                              PanelSide.local => tr(
                                'Left viewer',
                                'Linker Viewer',
                              ),
                              PanelSide.remote => tr(
                                'Right viewer',
                                'Rechter Viewer',
                              ),
                              null => tr('Viewer', 'Viewer'),
                            },
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ),
                    controls,
                  ],
                );
              },
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(size: constraints.biggest),
                  child: UncontrolledProviderScope(
                    container: _container,
                    child: Navigator(
                      key: viewer._navigator,
                      onGenerateRoute: (_) => MaterialPageRoute<void>(
                        builder: (_) => const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RecentViewers extends StatelessWidget {
  const _RecentViewers({required this.workspace, this.destination});

  final ViewerPaneWorkspace workspace;
  final PanelSide? destination;

  @override
  Widget build(BuildContext context) {
    final german = Localizations.localeOf(context).languageCode == 'de';
    return PopupMenuButton<PaneViewerRequest>(
      tooltip: german ? 'Zuletzt geöffnete Dateien' : 'Recent files',
      icon: const Icon(Icons.history),
      onSelected: (request) {
        unawaited(workspace.reopen(request, destination: destination));
      },
      itemBuilder: (_) => [
        for (final entry in workspace._recent)
          PopupMenuItem(
            value: entry,
            enabled: entry.isCurrent(),
            child: ListTile(
              dense: true,
              title: Text(entry.title, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                entry.sourceLabel,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
      ],
    );
  }
}
