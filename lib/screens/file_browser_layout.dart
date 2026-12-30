part of 'file_browser_screen.dart';

extension _BrowserLayout on _FileBrowserScreenState {
  // --- Layout helpers ---

  /// Single panel layout for wide screens (no dual panel).
  Widget _buildSingleWideLayout(BuildContext context) {
    final activePanel = ref.watch(activePanelProvider);
    final focusArea = ref.watch(focusAreaProvider);
    final showPreview = ref.watch(showPreviewProvider);
    final activePanelNotifier = ref.watch(panelProvider(activePanel));
    final previewFile = activePanelNotifier.selection.length == 1
        ? activePanelNotifier.selection.first
        : null;

    final panel = RepaintBoundary(
      child: FilePanel(
        side: activePanel,
        isActive: focusArea.panelSide == activePanel,
        onTap: () {
          ref
              .read(focusAreaProvider.notifier)
              .state = activePanel == PanelSide.local
              ? FocusArea.local
              : FocusArea.remote;
        },
      ),
    );

    return showPreview && previewFile != null
        ? Row(
            children: [
              Expanded(child: panel),
              SizedBox(
                width: 320,
                child: PreviewPane(file: previewFile, side: activePanel),
              ),
            ],
          )
        : panel;
  }

  Widget _buildTwoPanelLayout(
    BuildContext context, {
    Widget? left,
    Widget? right,
  }) {
    final activePanel = ref.watch(activePanelProvider);
    final focusArea = ref.watch(focusAreaProvider);
    final showPreview = ref.watch(showPreviewProvider);
    final splitRatio = ref.watch(panelSplitRatioProvider);
    final activePanelNotifier = ref.watch(panelProvider(activePanel));

    final previewFile = activePanelNotifier.selection.length == 1
        ? activePanelNotifier.selection.first
        : null;

    return PanelSplitter(
      initialRatio: splitRatio,
      onRatioChanged: (r) =>
          ref.read(panelSplitRatioProvider.notifier).state = r,
      first:
          left ??
          RepaintBoundary(
            child: FilePanel(
              side: PanelSide.local,
              isActive: focusArea == FocusArea.local,
              onTap: () {
                ref.read(activePanelProvider.notifier).state = PanelSide.local;
                ref.read(focusAreaProvider.notifier).state = FocusArea.local;
              },
            ),
          ),
      second:
          right ??
          RepaintBoundary(
            child: FilePanel(
              side: PanelSide.remote,
              isActive: focusArea == FocusArea.remote,
              onTap: () {
                ref.read(activePanelProvider.notifier).state = PanelSide.remote;
                ref.read(focusAreaProvider.notifier).state = FocusArea.remote;
              },
            ),
          ),
      third: left == null && right == null && showPreview
          ? PreviewPane(file: previewFile, side: activePanel)
          : null,
    );
  }

  Widget _buildSinglePanelLayout(
    BuildContext context, {
    Widget? left,
    Widget? right,
  }) {
    final focusArea = ref.watch(focusAreaProvider);
    final activePanel = ref.watch(activePanelProvider);

    void switchTo(PanelSide side) {
      ref.read(activePanelProvider.notifier).state = side;
      ref.read(focusAreaProvider.notifier).state = side == PanelSide.local
          ? FocusArea.local
          : FocusArea.remote;
    }

    return GestureDetector(
      // Swipe left/right to switch panels on mobile
      onHorizontalDragEnd: (details) {
        if (details.primaryVelocity == null) return;
        if (details.primaryVelocity! < -200) {
          // Swipe left → Remote
          switchTo(PanelSide.remote);
        } else if (details.primaryVelocity! > 200) {
          // Swipe right → Local
          switchTo(PanelSide.local);
        }
      },
      child: Column(
        children: [
          // Tab row: left/right tabs use PanelSourceSelector so the source
          // label reflects the actual chosen source, not a hardcoded string.
          Container(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              border: Border(
                bottom: BorderSide(color: Theme.of(context).dividerColor),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: () => switchTo(PanelSide.local),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        vertical: 6,
                        horizontal: 8,
                      ),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: activePanel == PanelSide.local
                                ? Theme.of(context).colorScheme.primary
                                : Colors.transparent,
                            width: 2,
                          ),
                        ),
                      ),
                      child: const PanelSourceSelector(side: PanelSide.local),
                    ),
                  ),
                ),
                Container(
                  width: 1,
                  height: 40,
                  color: Theme.of(context).dividerColor,
                ),
                Expanded(
                  child: InkWell(
                    onTap: () => switchTo(PanelSide.remote),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        vertical: 6,
                        horizontal: 8,
                      ),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: activePanel == PanelSide.remote
                                ? Theme.of(context).colorScheme.primary
                                : Colors.transparent,
                            width: 2,
                          ),
                        ),
                      ),
                      child: const PanelSourceSelector(side: PanelSide.remote),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child:
                (activePanel == PanelSide.local ? left : right) ??
                RepaintBoundary(
                  child: FilePanel(
                    side: activePanel,
                    isActive: focusArea.panelSide == activePanel,
                    onTap: () => switchTo(activePanel),
                  ),
                ),
          ),
        ],
      ),
    );
  }
}
