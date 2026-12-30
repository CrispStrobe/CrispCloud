# Independent text/hex editor sessions (#307)

Review date: 2026-12-30. CrispCloud baseline:
`9bcf85e28fbb987882bc20688d627d7d59d3ac8b`.

## Workflow and choice

[cbertelli's comment](https://github.com/CrispStrobe/CrispCloud/issues/307#issuecomment-8165514812)
asks to keep one file open while browsing for, copying from and editing another.
Editor placement must not imply which account owns a file.

| Approach | Benefits | Costs / boundaries | Decision |
| --- | --- | --- | --- |
| Shared tabs + File manager | Independent buffers; browsing remains available; consistent on desktop, mobile and web | One visible editor; retained controllers use memory | Implement for text/hex |
| Floating window with tabs | Side-by-side files and multiple monitors; separate-tool identity | Native lifecycle, account capabilities across engines, menus and unsaved-work handling need qualification | Follow-up |
| Editors inside Commander panes | Side-by-side in one window | Must honor pane ownership or it misrepresents storage | Do not use here |

Choose **Focus this editor** in the tab strip to hide the other editor tabs.
**Show all editor tabs** brings the strip back. Ctrl+Tab and Ctrl+Shift+Tab
cycle open editors. The focused title shows the file name and its source.

**File manager** returns to the last file pane layout with the editors still
open. On a wide window, use **File manager layout** to return directly to
**One pane** or **Two panes**. Select an editor tab to resume its buffer.
The close button runs the active editor's confirmation flow.

## Viewer panes

Select a file and press **F3**. Open the pin menu beside Close in the viewer’s
toolbar and choose **Pin to left pane** or **Pin to right pane**. Open a second
file from the other pane and pin it to see both viewers together on a wide
window. On narrow screens, use the existing pane selector to switch sides.

From the same pin menu, use **Swap pinned viewers** to exchange positions. **Focus viewer** gives one
file the full content area, and **Restore split view** brings back both panes.
**Show folder** brings the folder back for that pane. **Recent files** reopens
a previously viewed file in the current slot. The history shows each file's
original storage source and lasts for the current browser session. EPUB files
open in the dedicated editor with its save and close controls.

## CrispOffice source reviewed

CrispOffice HEAD and the existing CrispCloud vendor pin both resolve to
`300b9577322be8593208eac6dce2bde45f568d20` at the time of this feature review.

In `packages/quds_office_editor/example/lib/`:

- `studio_document_session.dart` owns controller, writable path, access grant,
  dirty state and document identity.
- `suite_workspace.dart` retains open-document lists and per-controller undo,
  caret and viewport, and runs guarded close on the selected document.
- `studio_document_tabs.dart` supplies scrolling document chrome and dirty
  indications; `studio_window.dart` protects the standalone desktop window.

Reuse this ownership pattern rather than importing the example application.
Its local-path/grant model cannot replace CrispCloud's cloud-account binding.
CrispCloud's `multi_window_service.dart` supports iPadOS scenes; it is not a
portable desktop editor-window implementation. Writer, Sheet, Slides, PDF and
the external CrispOffice launcher keep their existing entry points.

## Invariants

1. Capture target, backend, identity guard and activity before opening. Pane
   navigation and refresh cannot recapture or redirect an existing session.
2. Deduplicate by `StorageReference` (including root/namespace) and captured path.
   Uploads can replace object IDs; identical paths on different accounts remain
   separate tabs.
3. A mounted Navigator per tab retains controller, find state, selection, scroll
   and undo. Text/hex handoffs retain the checked stat of the captured path and
   the original backend identity.
4. Per-tab menu/print/close providers project only active commands to the app.
   Queued old menu callbacks recheck availability. Hidden subtrees cannot take
   keyboard focus. Controllers and save coordinators are never shared.
5. Background autosave retains existing timing and captured targets. Conflict,
   disconnect and relogin guards remain in the storage layer.
6. The strip invokes PopScope rather than removing tabs directly. Cancellable
   Flutter exit requests visit all tabs and stop on cancelled/failed close.
   Forced termination and browser refresh are not crash recovery; unsaved
   buffers are not persisted.
7. Refresh/cache invalidation belongs to the completed session and its original
   account, even after the user browses elsewhere.

## Focused acceptance

The new `test/widget/editor_workspace_test.dart` checks tab identity, retained
buffers, keyboard cycling, overlapping account-specific save callbacks, command
ownership and guarded close.
`test/captured_file_target_test.dart` also exercises overlapping writes to the
same path on two accounts, completing in reverse order. The existing
`test/widget/editor_handoff_test.dart` adds:

- two same-provider accounts with `/note.txt`, independent edits and overlapping
  uploads completed in reverse order;
- reopen after upload replaces IDs and refresh replaces rows;
- controller/caret/undo retention and rejection of stale menu callbacks;
- dirty close cancellation and explicit discard isolated from another tab;
- a disconnected account retaining its buffer while the other account saves;
- the existing text/hex handoff regression through a tab Navigator;
- cancellation of application exit with two dirty documents, and root-document
  print ownership while a background tab changes.

Local review: **39 distinct tests passed** using Flutter's test engine without
native build hooks: 20 workspace/storage/save tests plus all 19 text/hex handoff
and routing tests. This includes reverse-order two-account writes, disconnected
background edits, cancellation of application exit and root-document menu ownership.
The normal native run stopped before tests because Cargo is unavailable. These
results do not replace native builds or live-account acceptance. Targeted analysis
of all eight changed Dart files completed with zero diagnostics.

```sh
flutter test --no-pub test/widget/editor_workspace_test.dart test/widget/editor_handoff_test.dart test/captured_file_target_test.dart test/editor_save_coordinator_test.dart test/widget/document_workspace_session_test.dart
flutter analyze --no-fatal-infos lib/widgets/editor_workspace.dart lib/widgets/file_editor_dialog.dart lib/widgets/hex_editor_dialog.dart lib/services/document_workspace_session.dart lib/screens/file_browser_screen.dart test/widget/editor_handoff_test.dart test/widget/editor_workspace_test.dart test/captured_file_target_test.dart
```

The new cases use the existing text/hex CI suite: two focused files added to each of three existing test lists and one path filter,
with no new job, workflow or platform matrix. Before release, exercise a native
build with keyboard-only navigation,
narrow windows and large text; cancel exit with two dirty documents; then repeat
overlapping writes, disconnect/relogin and external conflicts against two
disposable connected accounts. Synthetic tests are not live-account, installed
native or signed release acceptance.

No issue comment, branch push, PR, hosted CI dispatch or release publication was
authorized for this local review.
