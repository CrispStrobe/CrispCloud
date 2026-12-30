import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/storage_reference.dart';
import '../providers/core_providers.dart' show showDualPanelProvider;
import '../services/code_editor_menu.dart';
import '../services/document_workspace_session.dart';
import 'document_menus.dart';
import 'document_print_scope.dart';

/// Object IDs can change after upload. The storage namespace and captured path
/// identify a tab, independently of the pane that happened to open it.
typedef EditorTabKey = ({StorageReference storage, String path});

final editorWorkspaceProvider = ChangeNotifierProvider<EditorWorkspace>((ref) {
  return EditorWorkspace();
});

class EditorWorkspace extends ChangeNotifier {
  final List<EditorWorkspaceTab> _tabs = [];
  final Map<StorageReference, int> _sourceNumbers = {};
  List<EditorWorkspaceTab> get tabs => List.unmodifiable(_tabs);
  EditorWorkspaceTab? active;
  bool Function()? _hostIsCurrent;

  bool get canOpenInTabs => _hostIsCurrent?.call() == true;

  Future<void> open({
    required FileReference reference,
    required String title,
    required String sourceLabel,
    required Future<void> Function(BuildContext) run,
  }) {
    final key = (storage: reference.storage, path: reference.path);
    for (final tab in _tabs) {
      if (tab.identity == key) {
        select(tab);
        return tab.closed.future;
      }
    }
    final number = _sourceNumbers.putIfAbsent(
      reference.storage,
      () => _sourceNumbers.length + 1,
    );
    final tab = EditorWorkspaceTab._(key, title, '$sourceLabel #$number', run);
    _tabs.add(tab);
    select(tab);
    return tab.closed.future;
  }

  void select(EditorWorkspaceTab? tab) {
    if (active?.status.value.closing == true) return;
    if (tab != null && !_tabs.contains(tab)) return;
    if (identical(active, tab)) return;
    final focused = FocusManager.instance.primaryFocus;
    if (active != null &&
        focused != null &&
        focused.ancestors.contains(active!.focus)) {
      active!.lastFocus = focused;
    }
    active = tab;
    notifyListeners();
  }

  void _detach() {
    _hostIsCurrent = null;
    active = null;
    final tabs = List.of(_tabs);
    _tabs.clear();
    for (final tab in tabs) {
      if (!tab.closed.isCompleted) tab.closed.complete();
    }
  }

  void _finished(EditorWorkspaceTab tab, [Object? error, StackTrace? stack]) {
    final index = _tabs.indexOf(tab);
    if (index < 0) return;
    _tabs.removeAt(index);
    if (identical(active, tab)) {
      active = _tabs.isEmpty ? null : _tabs[index.clamp(0, _tabs.length - 1)];
    }
    notifyListeners();
    if (error == null) {
      tab.closed.complete();
    } else {
      tab.closed.completeError(error, stack);
    }
  }
}

class EditorWorkspaceTab {
  EditorWorkspaceTab._(this.identity, this.title, this.sourceLabel, this.run);
  final EditorTabKey identity;
  final String title;
  final String sourceLabel;
  final Future<void> Function(BuildContext) run;
  final closed = Completer<void>();
  final navigator = GlobalKey<NavigatorState>();
  final focus = FocusScopeNode(debugLabel: 'Editor tab');
  final labelKey = GlobalKey();
  FocusNode? lastFocus;
  final status = ValueNotifier<({bool dirty, bool busy, bool closing})>((
    dirty: false,
    busy: false,
    closing: false,
  ));
}

class EditorTabScope extends InheritedWidget {
  const EditorTabScope({super.key, required this.tab, required super.child});
  final EditorWorkspaceTab tab;

  static void report(
    BuildContext context, {
    required bool dirty,
    required bool busy,
    required bool closing,
  }) {
    final scope = context.getInheritedWidgetOfExactType<EditorTabScope>();
    if (scope == null) return;
    // Editors report during build; update the tab strip after this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted) {
        scope.tab.status.value = (dirty: dirty, busy: busy, closing: closing);
      }
    });
  }

  @override
  bool updateShouldNotify(EditorTabScope oldWidget) => tab != oldWidget.tab;
}

/// Keep the file manager and every editor mounted. A nested Navigator gives
/// each tab its existing guarded pop/switch flow without closing other tabs.
class EditorWorkspaceHost extends ConsumerStatefulWidget {
  const EditorWorkspaceHost({super.key, required this.child});
  final Widget child;
  @override
  ConsumerState<EditorWorkspaceHost> createState() =>
      _EditorWorkspaceHostState();
}

class _EditorWorkspaceHostState extends ConsumerState<EditorWorkspaceHost> {
  late final EditorWorkspace _workspace;
  late final ProviderContainer _root;
  final Map<EditorWorkspaceTab, ProviderContainer> _containers = {};
  final Map<EditorWorkspaceTab, List<ProviderSubscription<Object?>>>
  _subscriptions = {};
  bool _publishScheduled = false;
  late final AppLifecycleListener _lifecycle;
  bool _exiting = false;
  bool _focusEditor = false;
  final _browserFocus = FocusScopeNode(debugLabel: 'File manager');
  EditorWorkspaceTab? _lastActive;
  FocusNode? _browserLastFocus;
  ModalRoute<dynamic>? _hostRoute;
  CodeEditorMenuActions? _publishedCode;
  DocumentMenuActions? _publishedDocument;
  DocumentPrintAction? _publishedPrint;
  DocumentWorkspaceSession? _publishedWorkspace;

  @override
  void initState() {
    super.initState();
    _workspace = ref.read(editorWorkspaceProvider)
      .._hostIsCurrent = () => _hostRoute?.isCurrent ?? true;
    _root = ProviderScope.containerOf(context, listen: false);
    _workspace.addListener(_schedulePublish);
    _lifecycle = AppLifecycleListener(onExitRequested: _requestExit);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _hostRoute = ModalRoute.of(context);
    if (_containers.isNotEmpty && _hostRoute?.isCurrent != false) {
      _schedulePublish();
    }
  }

  ProviderContainer _container(EditorWorkspaceTab tab) {
    return _containers.putIfAbsent(tab, () {
      final container = ProviderContainer(
        parent: _root,
        overrides: [
          codeEditorMenuProvider.overrideWith((ref) => null),
          documentMenuProvider.overrideWith((ref) => null),
          documentPrintProvider.overrideWith((ref) => null),
          documentWorkspaceSessionProvider.overrideWith((ref) => null),
        ],
      );
      _subscriptions[tab] = [
        for (final provider in [
          codeEditorMenuProvider,
          documentMenuProvider,
          documentPrintProvider,
          documentWorkspaceSessionProvider,
        ])
          container.listen<Object?>(provider, (_, _) {
            if (identical(_workspace.active, tab)) _schedulePublish();
          }),
      ];
      return container;
    });
  }

  void _schedulePublish() {
    if (_workspace.active == null) _focusEditor = false;
    if (_lastActive == null && _workspace.active != null) {
      final focused = FocusManager.instance.primaryFocus;
      if (focused != null && focused.ancestors.contains(_browserFocus)) {
        _browserLastFocus = focused;
      }
    }
    if (_publishScheduled) return;
    _publishScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _publishScheduled = false;
      // A root dialog or another editor (e.g. CSV import into Office) owns
      // the application commands until it returns to this workspace.
      if (!mounted || _hostRoute?.isCurrent == false) return;
      final active = _containers[_workspace.active];
      final tab = _workspace.active;
      if (!identical(_lastActive, tab)) {
        _lastActive = tab;
        final previousFocus = tab == null ? _browserLastFocus : tab.lastFocus;
        if (previousFocus?.context?.mounted == true &&
            previousFocus!.canRequestFocus) {
          previousFocus.requestFocus();
        } else {
          (tab?.focus ?? _browserFocus).requestFocus();
        }
        final label = tab?.labelKey.currentContext;
        if (label != null) {
          unawaited(Scrollable.ensureVisible(label));
        }
      }
      bool available() =>
          mounted &&
          (_hostRoute?.isCurrent ?? true) &&
          identical(_workspace.active, tab) &&
          tab != null;
      final code = active?.read(codeEditorMenuProvider);
      _root.read(codeEditorMenuProvider.notifier).state = _publishedCode =
          code == null
          ? null
          : CodeEditorMenuActions(
              perform: (action) {
                if (available()) code.dispatch(action);
              },
              canSave: code.canSave,
              canUndo: code.canUndo,
              canRedo: code.canRedo,
              hasSelection: code.hasSelection,
              canReload: code.canReload,
              canHighlight: code.canHighlight,
              busy: code.busy,
            );
      final document = active?.read(documentMenuProvider);
      List<DocumentMenuCommand> guarded(List<DocumentMenuCommand> commands) => [
        for (final command in commands)
          DocumentMenuCommand(
            label: command.label,
            shortcut: command.shortcut,
            onSelected: command.onSelected == null
                ? null
                : () {
                    if (available()) command.onSelected!();
                  },
          ),
      ];
      _root.read(documentMenuProvider.notifier).state = _publishedDocument =
          document == null
          ? null
          : DocumentMenuActions(
              title: document.title,
              file: guarded(document.file),
              edit: guarded(document.edit),
              view: guarded(document.view),
              close: document.close == null
                  ? null
                  : () {
                      if (available()) document.close!();
                    },
            );
      final printing = active?.read(documentPrintProvider);
      _root.read(documentPrintProvider.notifier).state = _publishedPrint =
          printing == null
          ? null
          : DocumentPrintAction(
              run: () async {
                if (available()) await printing.run();
              },
              isEnabled: () => available() && printing.isEnabled(),
              close: () {
                if (available()) printing.close();
              },
            );
      _root
          .read(documentWorkspaceSessionProvider.notifier)
          .state = _publishedWorkspace = active
          ?.read(documentWorkspaceSessionProvider)
          ?.withAvailabilityGuard(available);
      for (final tab in _containers.keys.toList()) {
        if (_workspace.tabs.contains(tab)) continue;
        for (final subscription in _subscriptions.remove(tab)!) {
          subscription.close();
        }
        _containers.remove(tab)!.dispose();
        tab.status.dispose();
        tab.focus.dispose();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _select(EditorWorkspaceTab? tab) {
    _workspace.select(tab);
  }

  void _showFiles({bool? dualPane}) {
    if (_workspace.active?.status.value.closing == true) return;
    if (dualPane != null) {
      ref.read(showDualPanelProvider.notifier).state = dualPane;
    }
    _select(null);
  }

  void _toggleEditorFocus() {
    setState(() => _focusEditor = !_focusEditor);
    if (_focusEditor) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _focusEditor) return;
      final label = _workspace.active?.labelKey.currentContext;
      if (label != null) unawaited(Scrollable.ensureVisible(label));
    });
  }

  Future<void> _closeActive() async {
    // maybePop runs the editor's PopScope, including save/discard/cancel and
    // in-flight write protection. Never remove a tab directly from the strip.
    await _workspace.active?.navigator.currentState?.maybePop();
  }

  Future<AppExitResponse> _requestExit() async {
    if (_workspace.tabs.isEmpty) return AppExitResponse.exit;
    if (_exiting || _hostRoute?.isCurrent == false) {
      return AppExitResponse.cancel;
    }
    _exiting = true;
    try {
      for (final tab in _workspace.tabs) {
        _select(tab);
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return AppExitResponse.cancel;
        final session = _containers[tab]?.read(
          documentWorkspaceSessionProvider,
        );
        if (session == null || !await session.close()) {
          return AppExitResponse.cancel;
        }
        await tab.closed.future;
      }
      return AppExitResponse.exit;
    } finally {
      _exiting = false;
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _browserFocus.dispose();
    _workspace._detach();
    _workspace.removeListener(_schedulePublish);
    scheduleMicrotask(() {
      try {
        if (identical(_root.read(codeEditorMenuProvider), _publishedCode)) {
          _root.read(codeEditorMenuProvider.notifier).state = null;
        }
        if (identical(_root.read(documentMenuProvider), _publishedDocument)) {
          _root.read(documentMenuProvider.notifier).state = null;
        }
        if (identical(_root.read(documentPrintProvider), _publishedPrint)) {
          _root.read(documentPrintProvider.notifier).state = null;
        }
        if (identical(
          _root.read(documentWorkspaceSessionProvider),
          _publishedWorkspace,
        )) {
          _root.read(documentWorkspaceSessionProvider.notifier).state = null;
        }
      } catch (_) {
        // The application container may already have been disposed.
      }
    });
    for (final subscriptions in _subscriptions.values) {
      for (final subscription in subscriptions) {
        subscription.close();
      }
    }
    for (final entry in _containers.entries) {
      entry.value.dispose();
      entry.key.status.dispose();
      entry.key.focus.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final workspace = ref.watch(editorWorkspaceProvider);
    final tabs = workspace.tabs;
    final active = workspace.active;
    final german = Localizations.localeOf(context).languageCode == 'de';
    void cycle(int step) {
      if (active == null) return;
      final index = tabs.indexOf(active);
      _select(tabs[(index + step) % tabs.length]);
    }

    return PopScope(
      canPop: tabs.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || tabs.isEmpty) return;
        if (active == null) {
          _select(tabs.last);
        } else {
          unawaited(_closeActive());
        }
      },
      child: CallbackShortcuts(
        bindings: {
          if (active != null) ...{
            const SingleActivator(LogicalKeyboardKey.tab, control: true): () =>
                cycle(1),
            const SingleActivator(
              LogicalKeyboardKey.tab,
              control: true,
              shift: true,
            ): () =>
                cycle(-1),
          },
        },
        child: Column(
          children: [
            if (tabs.isNotEmpty)
              _buildTabBar(context, tabs, active, german: german),
            Expanded(
              child: Stack(
                children: [
                  _visible(
                    active == null,
                    FocusScope(node: _browserFocus, child: widget.child),
                  ),
                  for (final tab in tabs)
                    _visible(
                      identical(active, tab),
                      UncontrolledProviderScope(
                        container: _container(tab),
                        child: FocusScope(
                          node: tab.focus,
                          child: EditorTabScope(
                            tab: tab,
                            child: Navigator(
                              key: tab.navigator,
                              onGenerateRoute: (_) => MaterialPageRoute<void>(
                                builder: (_) => _SessionRunner(
                                  tab: tab,
                                  workspace: workspace,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      key: ValueKey(tab.identity),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabBar(
    BuildContext context,
    List<EditorWorkspaceTab> tabs,
    EditorWorkspaceTab? active, {
    required bool german,
  }) {
    String label(String english, String deutsch) => german ? deutsch : english;
    final dualPane = ref.watch(showDualPanelProvider);
    final wide = MediaQuery.sizeOf(context).width > 800;
    final focused = _focusEditor && active != null;
    final colors = Theme.of(context).colorScheme;
    final filesLabel = label('File manager', 'Dateimanager');
    return Material(
      color: colors.surfaceContainer,
      child: SafeArea(
        bottom: false,
        child: Row(
          children: [
            Tooltip(
              message: active == null
                  ? filesLabel
                  : label('Back to files', 'Zurück zu Dateien'),
              child: wide
                  ? TextButton.icon(
                      key: const ValueKey('editor-file-manager'),
                      onPressed: active == null ? null : () => _showFiles(),
                      icon: Icon(
                        active == null ? Icons.folder_open : Icons.arrow_back,
                      ),
                      label: Text(filesLabel),
                    )
                  : IconButton(
                      key: const ValueKey('editor-file-manager'),
                      onPressed: active == null ? null : () => _showFiles(),
                      icon: Icon(
                        active == null ? Icons.folder_open : Icons.arrow_back,
                      ),
                    ),
            ),
            if (wide)
              PopupMenuButton<bool>(
                key: const ValueKey('editor-file-layout'),
                icon: Icon(dualPane ? Icons.view_column : Icons.crop_square),
                tooltip: label('File manager layout', 'Dateimanager-Layout'),
                onSelected: (dual) => _showFiles(dualPane: dual),
                itemBuilder: (_) => [
                  CheckedPopupMenuItem(
                    value: false,
                    checked: !dualPane,
                    child: Text(label('One pane', 'Ein Dateifenster')),
                  ),
                  CheckedPopupMenuItem(
                    value: true,
                    checked: dualPane,
                    child: Text(label('Two panes', 'Zwei Dateifenster')),
                  ),
                ],
              ),
            Expanded(
              child: focused
                  ? _focusedTitle(active)
                  : SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final tab in tabs) _tabChip(tab, active),
                        ],
                      ),
                    ),
            ),
            if (active != null)
              IconButton(
                key: const ValueKey('editor-focus-tab'),
                tooltip: focused
                    ? label('Show all editor tabs', 'Alle Editor-Tabs anzeigen')
                    : label('Focus this editor', 'Diesen Editor fokussieren'),
                icon: Icon(focused ? Icons.fullscreen_exit : Icons.fullscreen),
                isSelected: focused,
                onPressed: _toggleEditorFocus,
              ),
            IconButton(
              key: const ValueKey('editor-close-tab'),
              tooltip: label('Close active editor', 'Aktiven Editor schließen'),
              onPressed: active == null
                  ? null
                  : () => unawaited(_closeActive()),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      ),
    );
  }

  Widget _focusedTitle(EditorWorkspaceTab tab) => ValueListenableBuilder(
    valueListenable: tab.status,
    builder: (context, status, _) => Tooltip(
      message: '${tab.sourceLabel}\n${tab.identity.path}',
      child: Text(
        '${status.busy ? '… ' : ''}${status.dirty ? '* ' : ''}${tab.title} · ${tab.sourceLabel}',
        key: tab.labelKey,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    ),
  );

  Widget _tabChip(
    EditorWorkspaceTab tab,
    EditorWorkspaceTab? active,
  ) => ValueListenableBuilder(
    valueListenable: tab.status,
    builder: (context, status, _) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: Tooltip(
        message: '${tab.title}\n${tab.sourceLabel}\n${tab.identity.path}',
        child: ChoiceChip(
          key: ObjectKey(tab),
          selected: identical(active, tab),
          onSelected: (_) => _select(tab),
          label: ConstrainedBox(
            key: tab.labelKey,
            constraints: const BoxConstraints(maxWidth: 260),
            child: Text(
              '${status.busy ? '… ' : ''}${status.dirty ? '* ' : ''}${tab.sourceLabel} · ${tab.title}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ),
    ),
  );

  Widget _visible(bool visible, Widget child, {Key? key}) => Offstage(
    key: key,
    offstage: !visible,
    child: TickerMode(
      enabled: visible,
      child: ExcludeFocus(excluding: !visible, child: child),
    ),
  );
}

class _SessionRunner extends StatefulWidget {
  const _SessionRunner({required this.tab, required this.workspace});
  final EditorWorkspaceTab tab;
  final EditorWorkspace workspace;
  @override
  State<_SessionRunner> createState() => _SessionRunnerState();
}

class _SessionRunnerState extends State<_SessionRunner> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      try {
        await widget.tab.run(context);
        if (mounted) widget.workspace._finished(widget.tab);
      } catch (error, stack) {
        if (mounted) widget.workspace._finished(widget.tab, error, stack);
      }
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
