import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../models/panel_side.dart';
import '../models/workspace_configuration.dart';
import '../services/workspace_store.dart';
import 'core_providers.dart';
import 'file_collection_provider.dart';
import 'panel_provider.dart';

final workspaceStoreProvider = Provider<WorkspaceStore>(
  (ref) => WorkspaceStore(),
);
final workspaceControllerProvider = Provider<WorkspaceController>(
  WorkspaceController.new,
);

class WorkspaceRestoreIssue {
  const WorkspaceRestoreIssue(this.side, this.tab);
  final PanelSide side;
  final WorkspaceTabSnapshot tab;
}

class WorkspaceRestoreBlocked extends StateError {
  WorkspaceRestoreBlocked(this.issues)
    : super('A saved workspace source is unavailable.');
  final List<WorkspaceRestoreIssue> issues;
}

typedef _WorkspaceTarget = ({PanelSide side, WorkspaceTabSnapshot tab});

/// Captures both panes using the same source-bound tab serialization as restart
/// restoration. A named workspace never adopts the currently signed-in account.
class WorkspaceController {
  WorkspaceController(this.ref);
  final Ref ref;

  Future<WorkspacePanelSnapshot> _capture(PanelSide side) async {
    final panel = ref.read(panelProvider(side));
    final saved = await panel.exportTabs();
    return WorkspacePanelSnapshot(
      tabs: saved.map(WorkspaceTabSnapshot.fromJson).toList(),
      activeIndex: panel.tabs
          .indexWhere((tab) => tab.id == panel.activeTabId)
          .clamp(0, saved.length - 1),
    );
  }

  Future<SavedWorkspace> captureGroup(String name, {String? id}) async {
    final left = await _capture(PanelSide.local);
    final right = await _capture(PanelSide.remote);
    return SavedWorkspace(
      id: id ?? const Uuid().v4(),
      name: name,
      left: left,
      right: right,
      layout: WorkspaceLayout(
        dualPanel: ref.read(showDualPanelProvider),
        tree: ref.read(showTreeSidebarProvider),
        preview: ref.read(showPreviewProvider),
        split: ref.read(panelSplitRatioProvider).clamp(0.15, 0.85),
        activeSide: ref.read(activePanelProvider).name,
      ),
    );
  }

  Future<PairedBookmark> capturePair(String name, {String? id}) async {
    final left = await _capture(PanelSide.local);
    final right = await _capture(PanelSide.remote);
    return PairedBookmark(
      id: id ?? const Uuid().v4(),
      name: name,
      left: left.tabs[left.activeIndex],
      right: right.tabs[right.activeIndex],
    );
  }

  List<_WorkspaceTarget> _groupTargets(SavedWorkspace group) => [
    for (final tab in group.left.tabs) (side: PanelSide.local, tab: tab),
    for (final tab in group.right.tabs) (side: PanelSide.remote, tab: tab),
  ];

  Future<List<WorkspaceRestoreIssue>> previewGroup(SavedWorkspace group) async {
    return (await _preflight(_groupTargets(group))).issues;
  }

  Future<({List<WorkspaceRestoreIssue> issues, List<PanelFileOrigin?> origins})>
  _preflight(List<_WorkspaceTarget> targets) async {
    final store = targets.any((target) => target.tab.collectionId != null)
        ? ref.read(fileCollectionStoreProvider)
        : null;
    if (store != null) await store.ready;
    final issues = <WorkspaceRestoreIssue>[];
    final origins = <PanelFileOrigin?>[];
    for (final target in targets) {
      final collection = target.tab.collectionId;
      final panel = ref.read(panelProvider(target.side));
      final origin = collection == null
          ? panel.resolveStorageReference(target.tab.storage!, target.tab.path)
          : null;
      origins.add(origin);
      if (collection == null
          ? origin?.isCurrent != true
          : store!.get(collection) == null) {
        issues.add(WorkspaceRestoreIssue(target.side, target.tab));
      }
    }
    return (issues: issues, origins: origins);
  }

  Future<void> openGroup(
    SavedWorkspace group, {
    bool replace = false,
    bool keepProtected = true,
  }) async {
    final targets = _groupTargets(group);
    final checked = await _preflight(targets);
    if (checked.issues.isNotEmpty) {
      throw WorkspaceRestoreBlocked(checked.issues);
    }

    List<WorkspaceRestoreIssue> disconnected() => [
      for (var i = 0; i < targets.length; i++)
        if (checked.origins[i]?.isCurrent == false)
          WorkspaceRestoreIssue(targets[i].side, targets[i].tab),
    ];
    try {
      for (final (side, snapshot, offset) in [
        (PanelSide.local, group.left, 0),
        (PanelSide.remote, group.right, group.left.tabs.length),
      ]) {
        await ref
            .read(panelProvider(side))
            .restoreTabs(
              snapshot.tabs.map((tab) => tab.toJson()).toList(),
              activeIndex: snapshot.activeIndex,
              replace: replace,
              keepProtected: keepProtected,
              capturedOrigin: checked.origins[offset + snapshot.activeIndex],
              canContinue: () =>
                  checked.origins.every((origin) => origin?.isCurrent != false),
              requireAvailable: true,
            );
      }
    } on StateError {
      final issues = disconnected();
      if (issues.isNotEmpty) throw WorkspaceRestoreBlocked(issues);
      rethrow;
    }
    ref.read(showDualPanelProvider.notifier).state = group.layout.dualPanel;
    ref.read(showTreeSidebarProvider.notifier).state = group.layout.tree;
    ref.read(showPreviewProvider.notifier).state = group.layout.preview;
    ref.read(panelSplitRatioProvider.notifier).state = group.layout.split;
    ref.read(activePanelProvider.notifier).state = PanelSide.values.byName(
      group.layout.activeSide,
    );
  }

  Future<void> openPair(PairedBookmark pair, {bool newTabs = false}) async {
    final checked = await _preflight([
      (side: PanelSide.local, tab: pair.left),
      (side: PanelSide.remote, tab: pair.right),
    ]);
    if (checked.issues.isNotEmpty) {
      throw WorkspaceRestoreBlocked(checked.issues);
    }
    final [left, right] = checked.origins;
    if (left?.isCurrent == false) {
      throw WorkspaceRestoreBlocked([
        WorkspaceRestoreIssue(PanelSide.local, pair.left),
      ]);
    }
    if (right?.isCurrent == false) {
      throw WorkspaceRestoreBlocked([
        WorkspaceRestoreIssue(PanelSide.remote, pair.right),
      ]);
    }
    await ref
        .read(panelProvider(PanelSide.local))
        .openSavedLocation(pair.left.toJson(), newTab: newTabs);
    if (right?.isCurrent == false) {
      throw WorkspaceRestoreBlocked([
        WorkspaceRestoreIssue(PanelSide.remote, pair.right),
      ]);
    }
    await ref
        .read(panelProvider(PanelSide.remote))
        .openSavedLocation(pair.right.toJson(), newTab: newTabs);
    ref.read(showDualPanelProvider.notifier).state = true;
  }
}
